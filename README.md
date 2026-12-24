# Plunge

A 2D game engine for [Tern](https://tern.sh) plugins, written in Luau, with two demo games.

A game is a Tern plugin that contains the engine. The simulation is pure Luau: it runs unchanged in the
plugin's UI bundle (play) and under the plain `luau` CLI (tests, replays, agent play). Tern specifics live in
`engine/tern/`. Sound and gamepads go through a small Rust helper (`helper/`).

## Layout

| Path | What |
| --- | --- |
| `engine/src/` | the engine: kernel (`plunge.luau`, game, scenes, entities, input, RNG) and one module per feature |
| `engine/tern/` | the Tern adapter: UI bundle runner, host half, CSS |
| `engine/tests/` | unit tests (`luau engine/tests/<name>.test.luau`) |
| `helper/` | Rust audio mixer + gamepad reader (`docs/engine/helper.md`) |
| `games/dungeon/`, `games/platformer/` | the two demos |
| `games/gallery/` | one page, scenario and screenshot per engine feature |
| `games/bench/`, `games/hello/` | real-window bench block, smallest game |
| `tools/` | build (`build.py`), the test command (`test.py`), agent CLI (`play.py`), TMX/atlas tools, live check |
| `docs/engine/` | one page per feature, plus core, building, adapter, demos |
| `docs/requests/` | drafted platform requests for Stencil (not sent) |

## Commands

```sh
python3 tools/test.py                 # everything: analyze, lint, unit, tools, helper, build, headless Tern
python3 tools/build.py dungeon        # build one game into dist/dungeon/
python3 tools/play.py platformer "press right; steps 60; snapshot @hero.x"   # drive a game without Tern
(cd helper && cargo build --release)  # the helper binary the build copies into games that use it
```

## Play the demos in Tern

Build, then link the built package (this reloads your plugins once; unlink when done):

```sh
(cd helper && cargo build --release)
python3 tools/build.py dungeon && tern plugin link "$PWD/dist/dungeon"        # block "Plunge Dungeon"
python3 tools/build.py platformer && tern plugin link "$PWD/dist/platformer"  # block "Plunge Platformer"
# open from the command palette: "New Plunge Dungeon" / "New Plunge Platformer"
tern plugin unlink plunge-dungeon; tern plugin unlink plunge-platformer
```

Start with `docs/engine/core.md`, then `docs/engine/demo-dungeon.md` and `docs/engine/demo-platformer.md`.

Art and sound: Kenney CC0 packs (`assets-src/kenney/SOURCES.md`).
