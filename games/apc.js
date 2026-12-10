/* apc.js - shared Web MIDI + on-screen mirror for the APC mini mk2 games.
 * Plain script, no build step. Exposes a single global: APC.
 * Every game works without the device: click pads, use the sliders or keys 1-9 then Up/Down.
 */
(function (root) {
  'use strict';

  // ---------------------------------------------------------------------------
  // MAPPING - every device number lives here, so one edit fixes every game.
  // VERIFIED (2026-11-29): output port name, pad notes 0-63 (0 = bottom-left), colour = note-on
  //   velocity on status 0x96, button LEDs notes 100-107 / 112-119 on status 0x90.
  // UNVERIFIED: that *input* uses the same notes, Shift = 122, faders = CC 48-56.
  // ---------------------------------------------------------------------------
  const MAPPING = {
    outPortName: 'APC mini mk2',        // verified: exactly this, NOT "MIDIOUT2 (APC mini mk2)"
    inPortPattern: /apc/i,              // unverified which input port carries presses; we listen to all matches
    pad:   { base: 0,   count: 64, cols: 8 },   // note = base + y*8 + x ; y = 0 is the bottom row
    track: { base: 100, count: 8 },     // unverified as input; verified as LED output (red)
    scene: { base: 112, count: 8 },     // unverified as input; verified as LED output (green)
    shift: 122,                         // unverified
    fader: { cc: 48, count: 9 },        // unverified: 48-55 track faders, 56 master
    padStatus: 0x96,                    // note-on, channel 7 = full brightness (verified)
    btnStatus: 0x90,                    // note-on, channel 1 for button LEDs (verified)
    btnOff: 0, btnOn: 1, btnBlink: 2,   // verified for track and scene buttons
    maxSendsPerFlush: 24,               // the device is slow to flood
    flushMs: 30
  };

  // ---------------------------------------------------------------------------
  // PALETTE - velocity -> on-screen colour. APPROXIMATE: taken from AKAI's usual 128-colour
  // palette, not yet checked pad by pad on this unit. Screen and device both use these indexes.
  // ---------------------------------------------------------------------------
  const PALETTE = {
    0:  null,        // off
    1:  '#8a8f98',   // dim grey (approx)
    3:  '#f4f4f4',   // white
    5:  '#ff3b30',   // red
    9:  '#ff9500',   // orange
    13: '#ffd60a',   // yellow
    21: '#30d158',   // green
    37: '#32d6e6',   // cyan-ish
    45: '#2f6bff',   // blue
    53: '#c04dff'    // magenta / purple
  };
  const COLOR = { off: 0, white: 3, red: 5, orange: 9, yellow: 13, green: 21, cyan: 37, blue: 45, purple: 53 };
  const COLORS8 = [5, 9, 13, 21, 37, 45, 53, 3];

  const $ = (s, el) => (el || document).querySelector(s);
  const el = (tag, cls, txt) => { const e = document.createElement(tag); if (cls) e.className = cls; if (txt != null) e.textContent = txt; return e; };

  const S = {
    MAPPING, PALETTE, COLOR, COLORS8,
    onPad: null, onButton: null, onFader: null,
    faders: new Array(9).fill(0.5),
    connected: false, statusText: 'Not connected. Click pads or use the sliders, or press Connect MIDI.'
  };

  // --- LED state -------------------------------------------------------------
  const want = new Array(64).fill(0), sent = new Array(64).fill(-1);
  const wantBtn = {}, sentBtn = {};   // keyed by note number
  let output = null, flushTimer = null;
  let padEls = [], trackEls = [], sceneEls = [], faderEls = [], mirrored = false;
  const padDown = new Array(64).fill(false);

  function paintPad(i) {
    if (!mirrored) return;
    const e = padEls[i], c = PALETTE[want[i]];
    e.style.background = c || '';
    e.style.boxShadow = c ? '0 0 10px ' + c : '';
    e.classList.toggle('lit', !!c);
    if (want[i] && !c) e.style.background = '#888';
  }
  function paintBtn(kind, idx) {
    if (!mirrored) return;
    const base = MAPPING[kind].base, v = wantBtn[base + idx] || 0;
    const e = (kind === 'track' ? trackEls : sceneEls)[idx];
    e.classList.toggle('on', v === MAPPING.btnOn);
    e.classList.toggle('blink', v === MAPPING.btnBlink);
  }

  S.setPad = function (i, vel) { if (i < 0 || i > 63) return; vel = vel | 0; if (want[i] !== vel) { want[i] = vel; paintPad(i); } };
  S.setPadXY = function (x, y, vel) { if (x >= 0 && x < 8 && y >= 0 && y < 8) S.setPad(y * 8 + x, vel); };
  S.getPad = i => want[i];
  // On-screen only: a text label on a pad (the device has no display).
  S.setLabel = function (i, text) { if (mirrored && padEls[i]) padEls[i].textContent = text; };
  S.setButton = function (kind, idx, val) {
    if ((kind !== 'track' && kind !== 'scene') || idx < 0 || idx > 7) return;
    const n = MAPPING[kind].base + idx;
    if ((wantBtn[n] || 0) !== val) { wantBtn[n] = val; paintBtn(kind, idx); }
  };
  S.clearAll = function () {
    for (let i = 0; i < 64; i++) S.setPad(i, 0);
    for (let k = 0; k < 8; k++) { S.setButton('track', k, 0); S.setButton('scene', k, 0); }
  };
  S.fillRect = function (x0, y0, x1, y1, vel) { for (let y = y0; y <= y1; y++) for (let x = x0; x <= x1; x++) S.setPadXY(x, y, vel); };

  // Frame diff: send only what changed since the last flush, capped per tick. Returns messages sent.
  S.flush = function () {
    if (!output) return 0;
    let n = 0; const cap = MAPPING.maxSendsPerFlush;
    for (let i = 0; i < 64 && n < cap; i++) {
      if (sent[i] !== want[i]) { output.send([MAPPING.padStatus, MAPPING.pad.base + i, want[i]]); sent[i] = want[i]; n++; }
    }
    for (const kind of ['track', 'scene']) {
      for (let k = 0; k < 8 && n < cap; k++) {
        const note = MAPPING[kind].base + k, w = wantBtn[note] || 0;
        if ((sentBtn[note] == null ? -1 : sentBtn[note]) !== w) { output.send([MAPPING.btnStatus, note, w]); sentBtn[note] = w; n++; }
      }
    }
    return n;
  };
  // Unconditional blackout (used on unload): ignores the diff because the page is going away.
  S.hardClear = function () {
    if (!output) return;
    try {
      for (let i = 0; i < 64; i++) output.send([MAPPING.padStatus, MAPPING.pad.base + i, 0]);
      for (let k = 0; k < 8; k++) { output.send([MAPPING.btnStatus, MAPPING.track.base + k, 0]); output.send([MAPPING.btnStatus, MAPPING.scene.base + k, 0]); }
    } catch (e) { /* port may already be closing */ }
  };
  // Attach an output (real MIDIOutput or a test fake with .send). Forces a full resync.
  S.setOutput = function (o) {
    output = o; sent.fill(-1); for (const k in sentBtn) delete sentBtn[k];
    if (flushTimer) { clearInterval(flushTimer); flushTimer = null; }
    if (output && typeof setInterval === 'function') flushTimer = setInterval(S.flush, MAPPING.flushMs);
  };

  // --- Input dispatch (shared by MIDI, mouse and keyboard) ----------------------------------------
  S._pad = function (i, down) {
    if (padDown[i] === down) return;
    padDown[i] = down;
    if (mirrored) padEls[i].classList.toggle('hit', down);
    if (S.onPad) S.onPad(i, i % 8, (i / 8) | 0, down);
  };
  S._button = function (kind, idx, down) {
    const e = kind === 'track' ? trackEls[idx] : kind === 'scene' ? sceneEls[idx] : null;
    if (e) e.classList.toggle('hit', down);
    if (S.onButton) S.onButton(kind, idx, down);
  };
  S.setFader = function (i, v, fromUI) {
    v = Math.max(0, Math.min(1, v)); S.faders[i] = v;
    if (mirrored && !fromUI) faderEls[i].value = Math.round(v * 127);
    if (S.onFader) S.onFader(i, v);
  };
  S.onMidiMessage = function (data) {
    const s = data[0], d1 = data[1] || 0, d2 = data[2] || 0, type = s & 0xF0;
    if (type === 0x90 || type === 0x80) {
      const down = type === 0x90 && d2 > 0;
      if (d1 >= MAPPING.pad.base && d1 < MAPPING.pad.base + MAPPING.pad.count) S._pad(d1 - MAPPING.pad.base, down);
      else if (d1 >= MAPPING.track.base && d1 < MAPPING.track.base + 8) S._button('track', d1 - MAPPING.track.base, down);
      else if (d1 >= MAPPING.scene.base && d1 < MAPPING.scene.base + 8) S._button('scene', d1 - MAPPING.scene.base, down);
      else if (d1 === MAPPING.shift) S._button('shift', 0, down);
    } else if (type === 0xB0) {
      const k = d1 - MAPPING.fader.cc;
      if (k >= 0 && k < MAPPING.fader.count) S.setFader(k, d2 / 127, false);
    }
  };

  // --- MIDI connection ----------------------------------------------------------------------------
  let access = null, boundIns = [];
  S.onStatus = null;
  function status(t) { S.statusText = t; if (S.onStatus) S.onStatus(t); document.querySelectorAll('[data-apc-status]').forEach(e => { e.textContent = t; }); }
  function bindPorts() {
    boundIns.forEach(p => { p.onmidimessage = null; }); boundIns = [];
    const ins = [...access.inputs.values()].filter(p => MAPPING.inPortPattern.test(p.name));
    ins.forEach(p => { p.onmidimessage = e => S.onMidiMessage(e.data); });
    boundIns = ins;
    const outs = [...access.outputs.values()];
    const out = outs.find(p => p.name === MAPPING.outPortName) || null;   // exact name, never the MIDIOUT2 port
    S.setOutput(out);
    S.connected = !!out;
    document.querySelectorAll('[data-apc-dot]').forEach(e => e.classList.toggle('ok', S.connected));
    status(out ? 'Connected. Out: ' + out.name + ' | In: ' + (ins.map(p => p.name).join(', ') || 'none found')
               : 'MIDI is on, but no output named "' + MAPPING.outPortName + '" was found. Is the APC plugged in and free of other apps?');
  }
  S.connect = async function () {
    S.audio();   // a click is a user gesture, so unlock audio now
    if (!navigator.requestMIDIAccess) { status('This browser has no Web MIDI. Use Chrome or Edge.'); return false; }
    try {
      access = await navigator.requestMIDIAccess({ sysex: false });
      access.onstatechange = bindPorts; bindPorts();
      try { localStorage.setItem('apc.autoconnect', '1'); } catch (e) { /* ignore */ }
      return S.connected;
    } catch (err) { status('MIDI access refused: ' + err.message + '. Try serving over http://localhost (see README).'); return false; }
  };

  // --- Audio helpers (WebAudio) ------------------------------------------------------------------
  let ctx = null, master = null;
  S.audio = function () {
    const AC = root.AudioContext || root.webkitAudioContext;
    if (!AC) return null;
    // Browsers refuse audio before a click or key press; stay silent instead of warning.
    if (!ctx && navigator.userActivation && !navigator.userActivation.hasBeenActive) return null;
    if (!ctx) { ctx = new AC(); master = ctx.createGain(); master.gain.value = 0.5; master.connect(ctx.destination); }
    if (ctx.state === 'suspended') ctx.resume();
    return ctx;
  };
  S.mtof = m => 440 * Math.pow(2, (m - 69) / 12);
  // Play a note: midi number, options {dur, type, gain, delay}. Silent (no throw) if audio is unavailable.
  S.tone = function (midi, o) {
    o = o || {}; const c = S.audio(); if (!c) return;
    const t0 = c.currentTime + (o.delay || 0), dur = o.dur || 0.4, g = c.createGain(), osc = c.createOscillator();
    osc.type = o.type || 'triangle'; osc.frequency.value = S.mtof(midi);
    const peak = o.gain == null ? 0.25 : o.gain;
    g.gain.setValueAtTime(0.0001, t0); g.gain.exponentialRampToValueAtTime(peak, t0 + 0.012);
    g.gain.exponentialRampToValueAtTime(0.0001, t0 + dur);
    osc.connect(g); g.connect(master); osc.start(t0); osc.stop(t0 + dur + 0.05);
  };

  // --- On-screen mirror -----------------------------------------------------------------------------
  const CSS = `
:root{--bg:#EEF1F4;--panel:#FAFBFC;--ink:#152031;--muted:#5A6678;--line:#CBD3DC;--accent:#0D7A6E;--hit:#E3A008;--padoff:#DDE3EA;
  --mono:ui-monospace,"Cascadia Mono",Consolas,monospace;--body:system-ui,"Segoe UI",sans-serif}
@media (prefers-color-scheme: dark){:root{--bg:#0D131A;--panel:#141C26;--ink:#E3E9F0;--muted:#93A0B3;--line:#2A3647;--accent:#35D2BD;--hit:#F5C04A;--padoff:#1B2531;color-scheme:dark}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.5 var(--body);padding:20px max(16px,env(safe-area-inset-left,0px))}
.wrap{max-width:1150px;margin:0 auto;display:flex;flex-direction:column;gap:14px}
h1{margin:0;font-size:26px} h2{margin:0 0 6px;font-size:16px}
a{color:var(--accent)}
.bar,.card{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:12px 14px}
.bar{display:flex;flex-wrap:wrap;gap:8px 14px;align-items:center}
.bar .sp{flex:1}
.cols{display:grid;grid-template-columns:minmax(0,auto) minmax(0,1fr);gap:14px;align-items:start}
@media (max-width:900px){.cols{grid-template-columns:1fr}}
button,select{font:13px var(--body);color:var(--ink);background:var(--bg);border:1px solid var(--line);border-radius:6px;padding:5px 11px;cursor:pointer}
button.primary{background:var(--accent);border-color:var(--accent);color:var(--panel)}
button:disabled{opacity:.5;cursor:default}
label{color:var(--muted);font:12px var(--mono);text-transform:uppercase;letter-spacing:.05em}
.status{font:12px var(--mono);color:var(--muted)}
.dot{display:inline-block;width:10px;height:10px;border-radius:50%;background:var(--line);margin-right:6px;vertical-align:middle}
.dot.ok{background:#30d158}
p.note{margin:6px 0 0;color:var(--muted);font-size:13px}
.big{font:700 34px/1.1 var(--body)} .mono{font-family:var(--mono)}
.stats{display:flex;gap:22px;flex-wrap:wrap;font:13px var(--mono);color:var(--muted)} .stats b{color:var(--ink);font-size:20px;display:block}
/* controller mirror */
.ctl{display:inline-block}
.apc-grid{display:grid;grid-template-columns:repeat(8,1fr) 0.8fr;gap:6px;width:min(560px,92vw)}
.apc-grid .pad{aspect-ratio:1;border-radius:7px;border:1px solid var(--line);background:var(--padoff);cursor:pointer;user-select:none;touch-action:none;transition:background .06s}
.apc-grid .pad{display:flex;align-items:center;justify-content:center;font:600 13px var(--mono);color:var(--muted)}
.apc-grid .pad.lit{border-color:rgba(0,0,0,.28);color:#0b1220}
.apc-grid .pad.hit{outline:3px solid var(--hit);outline-offset:-1px}
.apc-grid .round{border-radius:50%;aspect-ratio:1;border:1px solid var(--line);background:var(--padoff);cursor:pointer;user-select:none;align-self:center}
.apc-grid .round.track.on{background:#ff3b30;box-shadow:0 0 8px #ff3b30}
.apc-grid .round.scene.on{background:#30d158;box-shadow:0 0 8px #30d158}
.apc-grid .round.track.blink{animation:blinkR .7s steps(2) infinite}
.apc-grid .round.scene.blink{animation:blinkG .7s steps(2) infinite}
@keyframes blinkR{50%{background:#ff3b30;box-shadow:0 0 8px #ff3b30}}
@keyframes blinkG{50%{background:#30d158;box-shadow:0 0 8px #30d158}}
.apc-grid .round.hit{outline:3px solid var(--hit)}
.apc-grid .round small{display:none}
.faders{display:flex;gap:8px;margin-top:12px;justify-content:space-between;width:min(560px,92vw)}
.fader{display:flex;flex-direction:column;align-items:center;font:11px var(--mono);color:var(--muted);gap:4px}
.fader input{writing-mode:vertical-lr;direction:rtl;width:22px;height:96px;margin:0;accent-color:var(--accent)}
.fader.sel span{color:var(--hit);font-weight:700}
.legend{font:12px var(--mono);color:var(--muted);margin-top:8px}
`;
  function injectCss() { if (document.getElementById('apc-css')) return; const s = el('style'); s.id = 'apc-css'; s.textContent = CSS; document.head.appendChild(s); }

  // Build the 8x8 pads + scene column + track row + 9 faders inside `container`.
  S.mountGrid = function (container, opts) {
    opts = opts || {};
    injectCss();
    const ctl = el('div', 'ctl'), grid = el('div', 'apc-grid');
    padEls = []; trackEls = []; sceneEls = []; faderEls = [];
    for (let y = 7; y >= 0; y--) {
      for (let x = 0; x < 8; x++) {
        const i = y * 8 + x, p = el('div', 'pad'); p.title = 'pad ' + i + ' (' + x + ',' + y + ')'; p.dataset.i = i; padEls[i] = p; grid.appendChild(p);
      }
      const k = 7 - y, sc = el('div', 'round scene'); sc.title = 'scene button ' + (k + 1) + (opts.sceneLabels && opts.sceneLabels[k] ? ': ' + opts.sceneLabels[k] : ''); sceneEls[k] = sc; grid.appendChild(sc);
    }
    for (let k = 0; k < 8; k++) { const tr = el('div', 'round track'); tr.title = 'track button ' + (k + 1) + (opts.trackLabels && opts.trackLabels[k] ? ': ' + opts.trackLabels[k] : ''); trackEls[k] = tr; grid.appendChild(tr); }
    grid.appendChild(el('div'));
    ctl.appendChild(grid);
    const fd = el('div', 'faders');
    for (let k = 0; k < 9; k++) {
      const f = el('div', 'fader'), r = el('input'); r.type = 'range'; r.min = 0; r.max = 127; r.value = Math.round(S.faders[k] * 127);
      r.addEventListener('input', () => S.setFader(k, r.value / 127, true));
      r.addEventListener('focus', () => selectFader(k));
      f.appendChild(r); f.appendChild(el('span', '', k === 8 ? 'M' : String(k + 1))); fd.appendChild(f); faderEls[k] = r;
      if (opts.faderLabels && opts.faderLabels[k]) f.title = opts.faderLabels[k];
    }
    ctl.appendChild(fd);
    if (opts.legend) ctl.appendChild(el('div', 'legend', opts.legend));
    container.appendChild(ctl);
    mirrored = true;
    // pointer = press
    grid.addEventListener('pointerdown', e => { S.audio(); const t = e.target; if (t.dataset && t.dataset.i != null) { e.preventDefault(); S._pad(+t.dataset.i, true); } else btnEvt(t, true); });
    const release = e => { padDown.forEach((d, i) => { if (d) S._pad(i, false); }); trackEls.concat(sceneEls).forEach(b => b.classList.remove('hit')); if (e && e.target) btnEvt(e.target, false); };
    window.addEventListener('pointerup', release); window.addEventListener('pointercancel', release);
    function btnEvt(t, down) {
      let k = trackEls.indexOf(t); if (k >= 0) return S._button('track', k, down);
      k = sceneEls.indexOf(t); if (k >= 0) S._button('scene', k, down);
    }
    for (let i = 0; i < 64; i++) paintPad(i);
    for (let k = 0; k < 8; k++) { paintBtn('track', k); paintBtn('scene', k); }
  };

  // Keyboard stand-in for faders: 1-9 selects a fader, Up/Down nudge it.
  let selected = 0;
  function selectFader(k) { selected = k; faderEls.forEach((r, j) => r.parentNode.classList.toggle('sel', j === k)); }
  if (typeof document !== 'undefined') document.addEventListener('keydown', e => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (e.key >= '1' && e.key <= '9') { selectFader(+e.key - 1); S.audio(); return; }
    if ((e.key === 'ArrowUp' || e.key === 'ArrowDown') && !(e.target && e.target.type === 'range')) {
      e.preventDefault(); S.setFader(selected, S.faders[selected] + (e.key === 'ArrowUp' ? 0.1 : -0.1), false);
    }
  });

  // Connect button + status line. Auto-reconnects if the user connected before (permission persists).
  S.mountBar = function (container, opts) {
    opts = opts || {};
    injectCss();
    const bar = el('div', 'bar');
    const home = el('a', '', 'All games'); home.href = 'index.html';
    const dot = el('span', 'dot'); dot.setAttribute('data-apc-dot', '');
    const b = el('button', 'primary', 'Connect MIDI'); b.id = 'connect';
    const st = el('span', 'status', S.statusText); st.setAttribute('data-apc-status', '');
    if (opts.home !== false) bar.append(home);
    bar.append(el('span', 'sp'), dot, b, st);
    container.prepend(bar);
    b.addEventListener('click', () => S.connect());
    let auto = false; try { auto = localStorage.getItem('apc.autoconnect') === '1'; } catch (e) { /* ignore */ }
    if (auto && navigator.requestMIDIAccess) S.connect();
    return bar;
  };

  // Hand-off with the shortcut listener (apc-shortcuts.ps1). When this page is served by the
  // listener (port 47800), it asks the listener to step aside while the page is open and visible,
  // renewing every 2 s; the listener takes the pads back about 6 s after the last renewal, or at
  // once when the page is hidden or closed.
  if (typeof location !== 'undefined' && location.port === '47800') {
    const hold = on => { try { fetch('/api/hold', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ on }), keepalive: true }).catch(() => {}); } catch (e) { /* ignore */ } };
    const beat = () => hold(!document.hidden);
    beat(); setInterval(() => { if (!document.hidden) hold(true); }, 2000);
    document.addEventListener('visibilitychange', () => { beat(); if (!document.hidden) { sent.fill(-1); S.flush(); } });
    root.addEventListener('pagehide', () => hold(false));
  }

  // Blackout when the page closes or navigates away.
  root.addEventListener && root.addEventListener('pagehide', () => { S.hardClear(); });
  root.addEventListener && root.addEventListener('beforeunload', () => { S.hardClear(); });

  // Utilities games share.
  S.rand = n => Math.floor(Math.random() * n);
  S.sleep = ms => new Promise(r => setTimeout(r, ms));
  S.NOTE_NAMES = ['C', 'C#', 'D', 'Eb', 'E', 'F', 'F#', 'G', 'Ab', 'A', 'Bb', 'B'];

  root.APC = S;
  if (typeof module !== 'undefined' && module.exports) module.exports = S;
})(typeof window !== 'undefined' ? window : globalThis);
