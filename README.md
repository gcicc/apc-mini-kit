# APC mini kit — soundboard and games

Turns an **AKAI APC mini mk2** into a soundboard and a game pad on a Windows PC.
Nothing to install: it runs on the PowerShell and browser that Windows already has.

## What you need

- Windows 10 or 11
- The APC mini mk2, plugged in by USB
- Google Chrome or Microsoft Edge (the games use the browser's MIDI support)

## Set up (once)

This kit lives on GitHub, and you keep your copy of it with **GitHub Desktop**, a free app.
When Greg adds sounds, games or fixes, one button brings them to your PC.

1. Install GitHub Desktop from **desktop.github.com** and sign in with your GitHub account.
2. In GitHub Desktop: **File → Clone repository**, pick **apc-mini-kit** from the list, and
   leave the folder it suggests (`Documents\GitHub\apc-mini-kit`). Click **Clone**.
   (If the list is empty, open the invitation email from GitHub and click **Accept** first.)
3. Click **Show in Explorer**, then double-click **`start.cmd`** in that folder.
   - If Windows says *"Windows protected your PC"*, click **More info**, then **Run anyway**.
   - A small window starts minimised on the taskbar (that is the listener: leave it running),
     and the pad map opens in your browser.
4. The pads light up. Press one.

Optional: double-click **`start-with-windows.cmd`** so it starts by itself every time the PC
starts. `stop-starting-with-windows.cmd` undoes that.

## Getting Greg's updates

Open GitHub Desktop and click **Fetch origin**. If it then says **Pull origin**, click that
too. Then close the listener window and run `start.cmd` again so it picks up the changes.

If you have changed pads in the editor, GitHub Desktop lists `shortcuts.json` under
**Changes**. That is fine: leave it there. If a Pull ever refuses because of it, ask Greg
(or paste the message into ChatGPT and ask what it means).

## Using it

| Control | What it does |
|---|---|
| Right-hand column, **top button** | Page 1: **Soundboard** (64 clips) |
| Right-hand column, **second button** | Page 2: **Games** |
| Right-hand column, **third button** | Page 3: **Send to Greg** — the same 64 clips, played at Greg's house instead of yours |
| The 9th fader (far right) | Windows volume |
| Any lit pad | Plays its sound or opens its game |

A new sound cuts off the one still playing. The page you are on blinks in the right-hand column.

### Sending sounds to each other

Page 3 has the same clips in the same places as the Soundboard. Press one and it plays out of
Greg's speakers, not yours. When Greg sends you one, it plays here. That works whenever the
listener is running and the PC is online, on whatever page you are on, even with the APC
unplugged.

### Sending from your phone

You can set off a sound from your phone too. A message is just the clip's name in plain words,
such as `giggity`, `pepperidge farm` or `thats what she said`. The first clip whose name
contains those words plays. Start with `@greg` to play it only at Greg's house, or `@rich` for
only yours; with no name, it plays at both.

On an iPhone, make a Shortcut once:

1. Open **Shortcuts**, tap **+**, and add the action **Ask for Input** (type: Text, prompt: *Which sound?*).
2. Add **Get Contents of URL**. URL: `https://ntfy.sh`. Tap the arrow: Method **POST**,
   Request Body **JSON**, and add two text fields:
   - `topic` = the channel name from `remote.json` (the `"topic"` value, starting `apc-`)
   - `message` = `@greg ` followed by the **Provided Input** variable
3. Name the Shortcut **Pester Greg** and add it to the Home Screen.

Tap it, or say *"Hey Siri, Pester Greg"*, then type or say the sound.

The two listeners pass messages through ntfy.sh, a free public relay that needs no account.
The private channel name is in `remote.json`. Delete that file to switch sending off at your
end; put it back to switch it on again. The relay allows about 250 sends a day from each house.

### Soundboard rows (top to bottom)

1. Family Guy and friends (Giggity, Pepperidge Farm, Shut up Meg…)
2. Reaction stings (bad joke, fail, air horn, applause, flag on the play…)
3. Looney Tunes effects
4. Sci-fi effects (thunder, laser, transporter, UFO…)
5. Sitcom transitions by decade
6. Seinfeld transitions
7. Game shows (Price Is Right, Family Feud, Wheel, Jeopardy)
8. Michael Scott (That's what she said…)

The pad map in the browser shows every page; click a pad to see what it does.

### Games (page 2)

| Pad (top row, left to right) | Game |
|---|---|
| 1 | **Pad Guitar** — a playable guitar: fret on the pads, pick or strum, chord shapes built in |
| 2 | **Triad Hunt** — find the chord on a grid of notes |
| 3 | **Hillside Roller** — shape the ground with the faders, roll the ball over coins |
| 4 | **Echo Garden** — repeat a growing sequence of pads (memory game) |
| 5 | **Colour Garden** — a colourful Game of Life you seed with the pads |
| 6 | **Pad Clock** — the time on the pads |
| 7 | **Light Show** — eight colour patterns; pads make ripples |

On the bottom row, the left pad opens the pad map and the right pad opens a page listing all
the games. When a game page opens, the soundboard steps aside and
the game takes over the pads; close the game's browser tab to get the soundboard back.
The first time, click **Connect MIDI** at the top of the game page and **Allow** when the
browser asks; after that the games connect by themselves. Each game page explains its controls.

## Changing pads

The pad map (http://localhost:47800 while the listener runs) is also an editor: click a pad
to change its name, colour or what it does, then **Save**. Your own sounds work too: drop a
`.wav` file into the `sounds` folder and point a pad at `sounds/yourfile.wav`.
Only `.wav` files play.

## If something is wrong

- **Pads stay dark:** check the USB cable, then close the listener window and run `start.cmd` again.
- **Ableton Live:** the APC came with Ableton Live Lite. While Live is open, the listener hands
  the APC over to Live; when Live closes, the soundboard comes back on its own.
- **Something else:** `listener.log` in this folder records everything the listener saw.
  Send it to whoever set this up.

## What is in the folder

| File | What it is |
|---|---|
| `start.cmd` | Starts everything |
| `apc-shortcuts.ps1` | The listener: lights the pads, plays sounds, opens games, serves the pad map |
| `shortcuts.json` | Which pad does what (the editor writes this) |
| `remote.json` | The private channel for sending sounds between the two houses |
| `editor.html` | The pad map / editor page |
| `games/` | The games (plain web pages) |
| `sounds/` | The soundboard clips |
| `midi-probe.html` | A test page that shows every message the APC sends |

The sound clips are short TV and game-show excerpts gathered from 101soundboards.com for
personal fun; they belong to their owners.
