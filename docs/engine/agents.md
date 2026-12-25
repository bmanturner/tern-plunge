# Agent playtesting (feature 16)

A Plunge game runs without Tern: its whole state is plain data (`game:snapshot()`), and it is driven by
the same input events the adapter sends. `tools/play.luau` turns that into a command line an agent can
use: commands in, one JSON object per line out.

```sh
python3 tools/play.py hello "press right; steps 30; snapshot @box.x"
```
Prints (values illustrative):
```json
{"actions":["left","load","right","save"],"cmd":"start","game":"games/hello/main","rate":60,"scenes":["main"],"seed":1,"size":[320,180],"tick":0}
{"cmd":"press","name":"right","tick":0}
{"cmd":"steps","n":30,"scene":"main","tick":30}
{"cmd":"snapshot","found":true,"path":"@box.x","scene":"main","tick":30,"value":220}
```

## Running

- `python3 tools/play.py <game> "<command>; <command>; …" [more strings…] [--no-gen]`: `<game>` is a
  folder name under `games/`, a game folder or a module path. The game folder may be anywhere: a user's
  game outside the repository (for example `python3 tools/play.py ~/Plunge/moon-miner "press right;
  steps 30; snapshot @alien.x"`) runs as long as its `.luaurc` gives it the `@plunge` alias (`plunge`
  writes one); its start line's `game` is then the absolute module path. It regenerates the game's data
  modules first (`tools/build.py --gen <game>`), splits the strings on `;` (not inside JSON), reads files for
  `replay <file>` and writes files for `recording <file>`. Exit status is non-zero when a command fails.
- `luau tools/play.luau -a <game> "<command>" "<command>" …` from the repo root: the same without
  Python, one command per argument (the `luau` CLI has no files or stdin, so `replay` takes inline JSON
  and `recording` prints the data). The game path is relative to the repo root. Luau's relative requires
  cannot climb to the filesystem root, so for a game outside the repository `play.py` writes a one-line
  loader under `out/play/` (removed afterwards) whose `.luaurc` aliases the game's folder.

Every line has `cmd`, `tick` (steps run) and `scene` (the top scene) after the command. The first line
(`cmd = "start"`) lists the scenes, actions, size and seed. A failing command prints
`{"cmd":…,"error":"…"}` and stops the run. JSON is canonical: keys sorted, numbers exact, empty tables
as `[]`.

## Commands

| Command | Does |
| --- | --- |
| `seed <n\|text>` | restart the game with this seed (do it first for a reproducible run) |
| `press <name>` / `release <name>` | an action (its first binding) or a raw key / `pointer:primary` / `pad:a`; applies at the next step |
| `tap <name> [n]` | press, run `n` steps (default 1), release |
| `pointer <x> <y> [down\|up]` | move the pointer (virtual pixels); `down`/`up` press/release the primary button |
| `input <json>` | a raw input event, e.g. `input {"type":"wheel","dy":3}` |
| `receive <json>` | a host message, e.g. `receive {"kind":"pad","pad":1,"button":"a","down":true}` |
| `steps [n]` | run `n` fixed steps (default 1) |
| `advance <ms>` | feed real milliseconds, like the adapter (at most `maxCatchUp` steps) |
| `until <cond> [max]` | step until the condition holds, at most `max` steps (default 600); `met` tells which |
| `snapshot [path]` | the state, or the part at `path` |
| `frame [path]` | the draw description (layers of canvas items, HUD nodes), or a part of it |
| `sounds` | audio helper lines (`play jump vol=0.8`, …) sent since the last `sounds` |
| `messages` | other outgoing messages (log, …) since the last `messages` |
| `save` | the emulated save slots and `snapshot.features.save` |
| `store <slot> <json>` | put data in an emulated save slot (before the game loads it) |
| `hash` | the state hash recordings compare |
| `record [every]` | restart and start recording (checkpoint hash every `every` steps, default 60); commands run between steps, so it starts at once |
| `recording [file]` | the recording so far; `play.py` writes it to `file` |
| `replay <file\|json>` | restart and replay a recording; then `steps`, `until` or `verify` |
| `verify` | run the rest of the replay; `value` is `{ok, steps, step?, tick, expected?, got?}` |
| `help` | the command list |

The tool plays the host half: after every step it takes the game's outgoing messages, keeps audio lines
for `sounds`, stores `save` data in memory and answers `load` with `loaded` at once (between steps, as
the Tern host does). Nothing is written to disk and no sound plays.

### Paths and conditions

A path is dotted keys into the snapshot (see [core](core.md#snapshot)): `scene`, `tick`,
`state.score` (the top scene's fields), `entities.3.x`, `input.held`, `features.save`. `@name` as the
first part is the entity whose `name` is `name`, else the first live entity of that kind: `@hero`,
`@hero.x`, `@box.rect.w`. In `frame` paths the root is the Frame (`hud`, `layers.1.items`).

Conditions for `until`: `path` (present and not false), `path=v` / `path==v`, `path!=v` / `path~=v`
(numbers compare as numbers, anything else as text), and `path<n`, `path<=n`, `path>n`, `path>=n`
(numbers only). Spaces are ignored: `until @hero.x > 200 900` steps at most 900 times.

## Examples

```sh
# Walk right until the box reaches the wall, then look at it.
python3 tools/play.py hello "press right; until @box.x>=304 1000; snapshot @box"

# Save, reload, read the HUD.
python3 tools/play.py hello "tap s; steps 2; tap l; steps 2; save; frame hud"

# Click somewhere and see what got drawn.
python3 tools/play.py hello "pointer 100 50 down; steps 1; pointer 100 50 up; frame layers"
```

### Record and replay a file

```sh
python3 tools/play.py hello "seed 7; record 1; press right; steps 40; release right; steps 20; recording out/play/walk.json"
python3 tools/play.py hello "replay out/play/walk.json; verify; snapshot @box.x"
```

The first run prints `{"cmd":"recording","written":"out/play/walk.json","steps":60,…}`. The second
replays it on a fresh game and prints `verify` with `"ok":true`, or the first step where the state hash
differs (`every = 1` makes that exact). After a replay the game is live again: more commands continue
from the replayed state. The file is the plain recording data described in [replay](replay.md); tests
can load it with any JSON reader and call `plunge.replay(game, data)`.

The tool's commands run between steps, so `record` and `replay` start at once. A game that starts a
recording or replay itself from inside a step (a scene's `enter` or a menu) gets it at the end of that
step ([replay](replay.md#from-inside-a-step)); `recording` right then errors ("has not started") until
one more step has run, and another `record`/`replay` errors with "already recording or replaying".

## From a Luau test

The same, without the tool: `plunge.headless(game)` (press/release/tap/steps/stepUntil/pointer/
snapshot/frame/drain) and `plunge.record`/`plunge.replay`. `plaindata.json(value)` is the encoder the tool
prints with.

## Tern side

None: this runs the simulation under the `luau` CLI only.
