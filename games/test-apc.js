// Run: node apc-mini/games/test-apc.js
// Checks the frame-diff / byte format of apc.js against a fake output that records messages.
const assert = require('assert');
const APC = require('./apc.js');

const log = [];
const fake = { name: 'APC mini mk2', send: m => log.push([...m]) };
APC.setOutput(fake);

// 1. First flush after attach sends every pad off (full resync) and every button off, capped per tick.
let total = 0, n;
while ((n = APC.flush()) > 0) total += n;
assert.strictEqual(total, 64 + 16, 'full resync = 64 pads + 16 buttons');
assert(log.every(m => m[2] === 0), 'resync is all-off');
assert(log.slice(0, 64).every((m, i) => m[0] === 0x96 && m[1] === i), 'pads use 0x96 and notes 0..63');
log.length = 0;

// 2. Nothing changed -> nothing sent.
assert.strictEqual(APC.flush(), 0);

// 3. Change two pads -> exactly two messages with the verified bytes.
APC.setPad(0, 5); APC.setPadXY(7, 7, 45);
assert.strictEqual(APC.flush(), 2);
assert.deepStrictEqual(log, [[0x96, 0, 5], [0x96, 63, 45]]);
log.length = 0;

// 4. Setting the same value again, or changing and reverting before a flush, sends nothing.
APC.setPad(0, 5); APC.setPad(10, 21); APC.setPad(10, 0);
assert.strictEqual(APC.flush(), 0);

// 5. Buttons: track note 100+k on 0x90 vel 1 (on) / 2 (blink); scene 112+k.
APC.setButton('track', 3, 1); APC.setButton('scene', 7, 2);
assert.strictEqual(APC.flush(), 2);
assert.deepStrictEqual(log, [[0x90, 103, 1], [0x90, 119, 2]]);
log.length = 0;

// 6. Cap: changing all 64 pads takes three flushes of at most 24 messages (24 + 24 + 16).
for (let i = 0; i < 64; i++) APC.setPad(i, 9);
const counts = []; while ((n = APC.flush()) > 0) counts.push(n);
assert.deepStrictEqual(counts, [24, 24, 16]);
log.length = 0;

// 7. hardClear ignores the diff: 64 pad-offs on 0x96 then 16 button-offs on 0x90.
APC.hardClear();
assert.strictEqual(log.length, 80);
assert(log.slice(0, 64).every((m, i) => m[0] === 0x96 && m[1] === i && m[2] === 0));
assert(log.slice(64).every(m => m[0] === 0x90 && m[2] === 0 && ((m[1] >= 100 && m[1] < 108) || (m[1] >= 112 && m[1] < 120))));

// 8. Input parsing with the assumed numbers.
const ev = [];
APC.onPad = (i, x, y, d) => ev.push(['pad', i, x, y, d]);
APC.onButton = (k, i, d) => ev.push(['btn', k, i, d]);
APC.onFader = (i, v) => ev.push(['fader', i, Math.round(v * 127)]);
APC.onMidiMessage([0x90, 10, 100]);   // pad 10 down -> x=2,y=1
APC.onMidiMessage([0x80, 10, 0]);     // up
APC.onMidiMessage([0x90, 63, 1]); APC.onMidiMessage([0x90, 63, 0]); // vel 0 note-on = up
APC.onMidiMessage([0x90, 101, 127]); APC.onMidiMessage([0x90, 118, 127]); APC.onMidiMessage([0x90, 122, 127]);
APC.onMidiMessage([0xB0, 48, 127]); APC.onMidiMessage([0xB0, 56, 64]); APC.onMidiMessage([0xB0, 57, 64]);
assert.deepStrictEqual(ev, [
  ['pad', 10, 2, 1, true], ['pad', 10, 2, 1, false], ['pad', 63, 7, 7, true], ['pad', 63, 7, 7, false],
  ['btn', 'track', 1, true], ['btn', 'scene', 6, true], ['btn', 'shift', 0, true],
  ['fader', 0, 127], ['fader', 8, 64]]);

APC.setOutput(null);
console.log('apc.js: all checks passed');
