# APC mini games

Four small original browser games for the AKAI APC mini mk2. Each shows the 8x8 grid, the scene and
track buttons and nine faders on screen, so every game also plays with the mouse and keyboard.
No build step and no dependencies: plain HTML plus one shared script.

## Run

Open `index.html` in Chrome or Edge (Firefox has no Web MIDI), click **Connect MIDI** and allow
access. Close any DAW or other app holding the APC first; Windows MIDI ports are usually single-client.
After one successful connect the pages reconnect on their own.

If `file://` refuses MIDI, serve the folder:

```
python -m http.server 8000 --directory apc-mini
```

then open `http://localhost:8000/games/`.

Without the device: click pads, drag the sliders, or press `1`-`9` to pick a fader and Up/Down to move it.

## Files

| File | What it is |
|---|---|
| `apc.js` | Shared module: MIDI connect, LED frame-diff, input callbacks, on-screen mirror, WebAudio tones |
| `index.html` | Hub with Connect button and links |
| `chords.html` | Triad Hunt |
| `terrain.html` | Hillside Roller |
| `echo.html` | Echo Garden |
| `life.html` | Colour Garden |
| `clock.html` | Pad Clock |
| `lights.html` | Light Show |
| `test-apc.js` | `node apc-mini/games/test-apc.js` checks the frame-diff and bytes sent against a fake output |

## The games

- **Triad Hunt** (music). Pads form a Tonnetz: fifths run across, major thirds run up, so a major triad is a small triangle. A chord name appears; press its three notes (any pad with that pitch class counts). Ten rounds, faster is worth more, hints optional. Scene 1 = Start, scene 2 = hints.
- **Hillside Roller** (faders). Faders 1-8 set the height of eight ground columns; a ball sweeps across and lands on each column's height. Hit coins, avoid spikes, reshape the ground behind the ball. The master fader sets the pace and the coin value. Scene 1 = Start.
- **Echo Garden** (memory). Repeat a growing sequence of pads. Colour is the scale degree of a pentatonic scale, position sets the octave; the lit field widens from 3x3 to 8x8 as the sequence grows. One mistake ends the run. Scene 1 = Start.
- **Colour Garden** (sandbox). Plant coloured cells and run a cellular automaton (Life, HighLife, Seeds, Day and Night). Faders: speed, brush colour, spark. Track 1-5: run, step, scatter, clear, wrap. Scene 1-4: rule.
- **Pad Clock** (display). The time on the pads in 3x5 digits, two at a time: hour (orange, always two digits, 09) then minutes (blue), each for about 3 s. A pad above the bottom-right corner shows which half is up; the bottom row fills one pad per 7.5 s. Track 1: 12 / 24 hour (remembered). Fader 1: how long each half shows.
- **Light Show** (eye candy). Eight patterns on scene buttons 1-8: rainbow, rings, spiral, plasma, rain, fireworks, scanner, heartbeat. Track 1: auto-cycle every 15 s (on at start). Fader 1: speed, about 3-12 frames a second (the device redraws about 12 full frames a second). Any pad: a ripple from that pad.

## Device mapping

Every device number lives in the `MAPPING` object at the top of `apc.js`; the velocity-to-colour table is
`PALETTE` just below it. The on-screen mirror draws from the same `PALETTE`, so screen and device agree.

| Item | Status |
|---|---|
| Output port named exactly `APC mini mk2` (not `MIDIOUT2 (APC mini mk2)`) | Verified (README in `apc-mini/`) |
| Pads = notes 0-63, note 0 bottom-left; colour = note-on velocity on status `0x96` | Verified |
| Track buttons 100-107, scene buttons 112-119 lit with note-on on `0x90`, vel 1 = on, 2 = blink | Verified |
| Pads and buttons **send** the same notes (pads 0-63, track 100-107, scene 112-119) | **Unverified** |
| Shift = note 122 | **Unverified** (no game uses it) |
| Faders = CC 48-56 (48-55 track faders, 56 master) | **Unverified** |
| Which input port carries presses | **Unverified**; the page listens on every input whose name contains "APC" |
| Palette velocities: 3 white, 5 red, 9 orange, 13 yellow, 21 green, 37 cyan, 45 blue, 53 purple | **Approximate**, from AKAI's usual palette; not checked pad by pad |

If a press or fader does nothing, run `../midi-probe.html`, read the real numbers from its log, and
correct `MAPPING` in `apc.js` once.

## How the LEDs are sent

`setPad` and `setButton` only change a wanted-state table. A timer flushes the difference against what was
last sent, at most 24 messages every 30 ms, so the slow device is never flooded. Connecting forces a full
resync. Closing or leaving the page sends an unconditional blackout (all pads and buttons off).
