# plunge-helper: sound and game controllers

`helper/` is a Rust crate that builds one small native binary, `plunge-helper`. A game's host half starts
it with `tern.process.spawn` (cwd = the plugin directory, stdin kept open, stdout read line by line). It
mixes sound effects and music on the machine running the host half and reads game controllers there.
Tern has no API for either.

## Protocol

One message per line, UTF-8, words separated by spaces, optional fields written `key=value`. Blank
lines and lines starting with `#` are ignored.

### Host → helper (stdin)

| Line | Meaning |
| --- | --- |
| `load <id> <path>` | Decode a WAV or OGG Vorbis file into memory under `<id>` (replacing an earlier sound with that id). The path is the rest of the line, so it may contain spaces. Relative paths resolve against the helper's current directory. Replies `loaded <id> <frames>`, where frames are counted at the file's own sample rate. |
| `play <id> [vol=1] [pan=0] [pitch=1] [voice=<name>]` | Start a sound effect. `vol` 0..4, `pan` -1 (left) .. 1 (right), `pitch` 0.05..8 (2 = an octave up and half as long). `voice` names the voice for `stop`; several voices may share a name. |
| `stop <voice>` | Stop every effect voice with that name (5 ms fade, no click). |
| `music <id> [vol=1] [loop=1] [fade=0]` | Play `<id>` as the music track. The current track fades out and the new one fades in over `fade` seconds (equal-power crossfade; `fade=0` switches at once). If `<id>` is already the current track it keeps playing and only takes the new `vol` and `loop`. |
| `music-stop [fade=0]` | Fade the music out over `fade` seconds. |
| `volume <master\|sfx\|music> <0..1>` | Set a bus volume (ramped over 10 ms). |
| `pads on\|off` | Start or stop reporting game controllers. Nothing touches controllers before the first `pads on`. |
| `ping <n>` | Replies `pong <n>`. |
| `quit` | Exit (same as closing stdin). |

Numbers outside a field's range are clamped; a field that is not a number (or `NaN`) is an error and
the command is ignored. `loop` takes `1/0`, `true/false` or `on/off`.

### Helper → host (stdout)

| Line | Meaning |
| --- | --- |
| `ready <version>` | First line, printed at start. |
| `pong <n>` | Reply to `ping`. |
| `loaded <id> <frames>` | A `load` succeeded. |
| `pad <n> connected <name>` | Controller `n` (0, 1, …) is present. The name is the rest of the line. Sent for every controller already plugged in when `pads on` arrives, and on hot-plug. |
| `pad <n> disconnected` | Controller `n` went away. |
| `pad <n> button <name> <0\|1>` | Button pressed (1) or released (0). Names: `a b x y lb rb lt rt back start ls rs up down left right` (standard layout: `a` is the bottom face button, `ls`/`rs` are stick clicks, `up down left right` the d-pad). |
| `pad <n> axis <name> <value>` | Axis moved. Names: `lx ly rx ry` (sticks, -1..1) and `lt rt` (analog triggers, 0..1). **Y points down** (pushing a stick down gives a positive `ly`), matching screen coordinates. Values are rounded to 3 decimals with trailing zeros dropped (`0.5`, `-1`, `0`); anything within 0.05 of 0 is reported as `0`. |
| `error <text>` | A command failed (bad syntax, unknown sound, unreadable file, no audio device, …). The helper carries on. |

Lines are sent only on change: every button and axis starts at 0 when a controller connects (or when
`pads on` is sent again), and a value is reported only when its rounded value differs from the last
one sent.

## Lifecycle

- Prints `ready <version>` at start, then reads stdin.
- The audio output device is opened on the first successful `load` (so a helper that never loads a
  sound never touches audio). If no device can be opened it reports `error audio: …`; later commands are
  still accepted, but nothing is heard.
- Exits when stdin reaches EOF or on `quit`: it stops the controller reader, stops the output stream and
  joins their threads, then exits with status 0.
- Bad input never ends the helper: it prints `error <text>` and goes on. Invalid UTF-8 is replaced, and a
  failure inside a command handler is reported as an error rather than ending the process.
- It writes no files (except `--render` output) and uses no network.

## Audio

- Formats: WAV (8/16/24/32-bit integer PCM, 32-bit float) and OGG Vorbis, decoded fully into memory as
  32-bit float at the file's own rate. Mono files play on both sides; files with more than two channels
  keep the first two.
- Mixer: up to 128 effect voices (one more replaces the oldest), linear-interpolation resampling to the
  device rate (this also gives pitch), balance panning (centre is full level on both sides), one music
  track plus tracks still fading out.
- Output: the default output device through `cpal` (CoreAudio on macOS), requesting a 256-frame buffer
  (about 5 ms at 48 kHz; the device default if refused). Mixing runs inside the device callback; commands
  reach it through a channel it polls without blocking and take effect at the next buffer.
- Gain: `out = max_gain * soft_clip((sfx * vol_sfx + music * vol_music) * min(vol_master, max_gain) / max_gain)`.
  `soft_clip` is exact below 0.8 and bends smoothly towards 1 above, so the output never exceeds
  `max_gain`. `--max-gain <0..1>` (default 1) sets that cap; automated live checks use 0.2.

## Command-line options and test modes

```
plunge-helper [--max-gain <0..1>] [--fake-pads <file>] [--render <out.wav> --script <file>]
```

- `--render <out.wav> --script <file>`: offline mode. Never opens an audio device or reads stdin. The
  script holds timed protocol lines, `@<ms> <command>` (times in milliseconds from the start, sorted;
  lines with equal times run in file order), e.g.

  ```
  @0    load hit sounds/hit.ogg
  @100  play hit pan=-0.5 voice=h
  @250  stop h
  @300  music theme fade=1
  @2000 end
  ```

  The mix is rendered at 48 kHz into a stereo 32-bit float WAV. Rendering stops at an `@<ms> end` (or
  `quit`) line; otherwise it continues after the last line until every sound has finished (at most 60 s),
  or for one more second if only looping music is left. Protocol replies (`loaded`, `pong`, `error`) still
  go to stdout; `pads` is an error in this mode. Malformed script lines are reported as errors and skipped.
- `--fake-pads <file>`: replaces the controller hardware with a scripted list of `@<ms> <pad line>`, for
  example `@20 pad 0 button a 1`. Each `pads on` replays the list from the start (times relative to the
  `pads on`), each line printed verbatim; `pads off` stops the replay. Lines that do not start with `pad `
  are reported as errors.

## Tests

`cargo test` in `helper/` (part of `python3 tools/test.py`). It is silent: render tests use `--render`,
protocol tests never send a successful `load`, and pad tests use `--fake-pads`.

- `src/*` unit tests: command parsing, script parsing, decoding errors, mixer math (pan, stop, voice cap,
  soft clip), pad state (rounding, deadzone, change-only reporting).
- `tests/render.rs`: renders scripts and checks samples: silence before a play and energy after, volume
  scaling per field and bus, pan balance, pitch changing duration, music loop and crossfade,
  `music-stop` fade, the `--max-gain` cap, stop by voice name, OGG decoding
  (`tests/fixtures/click.ogg`, Kenney CC0), and error reporting.
- `tests/protocol.rs`: `ready`/`pong` and exit on EOF, exit on `quit` with stdin open, errors on bad
  input, fake pad replay only after `pads on`, `pads off`.

## Privacy: game controllers only

The helper opens game controllers and nothing else: no keyboards, mice or microphones, and it never
asks macOS for Input Monitoring (that prompt is triggered by reading keyboard HID devices).

- Controllers are read with `gilrs`, and only after `pads on`.
- macOS: gilrs creates an `IOHIDManager` whose device matching is set, before the manager is opened, to
  Generic Desktop usage page devices with usage Joystick, GamePad or MultiAxisController only
  (`gilrs-core` `platform/macos/io_kit.rs`, `new_manager`). Keyboards (usage Keyboard/Keypad) and mice
  (usage Mouse/Pointer) never match, so they are never opened and Input Monitoring is not requested.
- Linux (UNVERIFIED): gilrs opens only the `/dev/input/event*` devices that udev tags as joysticks
  (`ID_INPUT_JOYSTICK=1`). Force feedback is turned off, so no rumble effects are ever sent.
- Windows (UNVERIFIED): Windows.Gaming.Input, which only lists game controllers.
- Audio uses output devices only; no input stream is ever created, so the microphone is never touched.

## Building

```
cd helper
cargo build --release          # target/release/plunge-helper (macOS arm64: verified)
cargo test
./build-all.sh                 # every target this machine can build -> target/dist/<target>/
```

`build-all.sh` tries `aarch64-apple-darwin` (verified) and `x86_64-apple-darwin`,
`x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu`, `x86_64-pc-windows-msvc`,
`x86_64-pc-windows-gnu` (all UNVERIFIED). It installs nothing: a target whose Rust standard library or
cross linker is missing is skipped with a note saying what it needs. Linux builds need ALSA and udev
development libraries (`libasound2-dev`, `libudev-dev`, `pkg-config`).

Dependencies: `cpal` (audio output), `gilrs` (controllers), `lewton` (OGG Vorbis), `hound` (WAV).
