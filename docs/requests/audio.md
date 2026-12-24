# Request: sound effects and music for plugins

Draft for Stencil (not sent; sending is the user's call). Tern 1.0.3, macOS arm64.

## What is missing

No plugin surface can play a sound on demand. A game needs short effects with low trigger latency, a
looping music track with volume and crossfade, and per-bus volume (master, effects, music).

What the manual offers and why it does not fit (searched `tern docs search` for audio, sound, play,
media, notify, webaudio on every surface):

- `cx:notify({ sound = … })` (window half) posts only while Tern is not the active app and plays a
  system sound (`reference/api-window`); a game is the active app.
- The `media` node shows Tern's player with scrubbing and volume, with no play-from-code and no events
  ("Events: none in this version").
- A `web` node could run WebAudio, but a UI bundle cannot put a URL in one, the page goes idle 30 s after
  losing the keyboard, and nothing documents autoplay.
- Live audio (`protocol/live-audio`) is a voice call between machines.

## What Plunge does instead (works, with costs)

A Rust helper process (`helper/`, `docs/engine/helper.md`) shipped inside the plugin, started by the host
half with `tern.process.spawn`, reading one command per line on stdin (`load`, `play`, `music`, `volume`)
and mixing with CoreAudio through `cpal`. Measured headless: bundle → service → helper write about
0.14 ms mean (`longshot/spikes/bridge/FINDINGS.md`); the bundle-side relay adds 0.9 ms p50 / 1.4 ms p95
(`longshot/spikes/runtime/FINDINGS.md`).

Costs of the workaround:
- every plugin author must build and sign a native binary per platform (Plunge verifies only macOS arm64);
- the sound plays on the machine that runs the pane's host half (a remote host, or the Mac behind an
  iPhone viewer), never on the viewer's device;
- children survive block close and plugin reload unless the plugin kills them in `unmount`/`unload`;
- a UI bundle can reach the service only inside an event handler (see `ui-send-outside-events.md`).

## Proposed API

A small audio surface on the window half and the UI bundle (so sound plays where the viewer is):

```luau
ui.sound.load(name: string)                 -- a packaged ogg/wav declared in [ui.<name>] sounds
ui.sound.play(name, { vol = 1, pan = 0, pitch = 1, voice = "id"? }) -> handle
ui.sound.stop(voiceOrHandle)
ui.sound.music(name?, { vol = 1, loop = true, fade = 0 })   -- nil stops, with fade
ui.sound.volume("master" | "sfx" | "music", v)
```

with a manifest list `[ui.main] sounds = ["jump.ogg", …]` under size caps like `images`, playback
respecting the system output device and Tern's own mute, and no audio from background panes unless the
block is focused or visible (author's choice).
