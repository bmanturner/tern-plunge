# Plunge

Little pixel games that live in a [Tern](https://tern.sh) pane, and the 2D engine to make your own. Play a
demo between builds, or make a game from a starter and change it while it runs: save, and it picks up
where you left off.

![The Plunge launcher: demos to play, your games, and the 10-minute tutorial](docs/images/launcher.png)

## Try it

```sh
git clone https://github.com/bmanturner/tern-plunge.git
cd tern-plunge
bin/plunge setup
```

`setup` links the launcher and three demos into Tern and ends with the line that puts `plunge` on your
`PATH` (it never edits your shell files; add the line yourself):

```
Put plunge on your PATH: add this line to ~/.zshrc (or your shell's startup file):
  export PATH="/path/to/tern-plunge/bin:$PATH"
In Tern: ⌘K → New Plunge block opens the launcher. Or: plunge new "Moon Miner"
```

In Tern, open the command palette (⌘K), pick **New Plunge block**, and press Enter on a demo. Games pause
when their pane loses focus; click back in to carry on.

Plunge keeps itself and your friends' games up to date: the launcher checks once a day, in the background,
and moves Plunge to its latest release (`plunge update` checks now; `plunge config auto-update off` stops
it; `plunge --version` says which one you have). What each release changed: [CHANGELOG.md](CHANGELOG.md).

## Make your own

From the launcher: press **N**, pick a starter (blank, top-down, platformer or tiny), type a name, press
Enter. The game opens in place with its `main.luau` beside it. Later, **Enter** plays it and **E** opens
the code.

From a shell:

```sh
plunge new "Moon Miner" --starter platformer   # makes ./moon-miner
plunge play moon-miner                         # builds, links, rebuilds on every save
plunge list                                    # your games: built? linked? watching?
```

Open it with ⌘K → **New Moon Miner block**, then edit `moon-miner/main.luau`. Every save reloads the game
and keeps its state: change the run speed and the hero runs faster from where they stand.

[Your first game in 10 minutes](docs/first-game.md) walks through it.

## With your agent

`plunge prompt` prints a prompt that teaches your AI agent the loop (in the launcher: **Ask your agent**
copies it). Paste it, describe your game, and let it go. `plunge test moon-miner` runs the game's tests
and headless Tern scenarios, with screenshots, so you (or the agent) can check a change without playing.

## Share it

`plunge share moon-miner` builds a package anyone with Tern can play, no Plunge needed. With the game on
GitHub, it prints the one line to send (`tern plugin install github.com/you/repo/moon-miner/play`); `--zip`
makes a file to send instead. [More in docs/cli.md](docs/cli.md#share).

## What you need

- [Tern](https://tern.sh)
- Python 3.9 or newer (macOS ships it)
- Luau: `brew install luau`
- Optional: [Rust](https://rustup.rs) (`cargo`) for sound and gamepads. Without it, games run silently.

`plunge doctor` checks all of it and says what to do about anything missing.

## Read more

- [Your first game in 10 minutes](docs/first-game.md)
- [The `plunge` command](docs/cli.md)
- [The agent prompt](docs/agent-prompt.md)
- The engine, one page per feature (start with [core](docs/engine/core.md)):
  [game loop](docs/engine/loop.md), [scene tree](docs/engine/scene-tree.md),
  [sprites](docs/engine/sprites.md), [camera](docs/engine/camera.md), [input](docs/engine/input.md),
  [collision](docs/engine/collision.md), [assets](docs/engine/assets.md), [scenes](docs/engine/scenes.md),
  [tilemaps](docs/engine/tilemaps.md), [audio](docs/engine/audio.md), [HUD and menus](docs/engine/hud.md),
  [tweens and timers](docs/engine/tweens.md), [particles](docs/engine/particles.md),
  [save data](docs/engine/save.md), [replay](docs/engine/replay.md), [agent play](docs/engine/agents.md),
  [debug tools](docs/engine/debug.md), [post effects](docs/engine/post-effects.md),
  [animation states](docs/engine/animstates.md), [physics](docs/engine/physics.md),
  [pathfinding](docs/engine/pathfinding.md), [lighting](docs/engine/lighting.md),
  [2.5D planes](docs/engine/planes.md), [gamepad](docs/engine/gamepad.md),
  [hot reload](docs/engine/hot-reload.md); plus the [tiny preset](docs/engine/tiny.md).
- The demos, bigger games to read: [Plunge Dungeon](docs/engine/demo-dungeon.md) (`games/dungeon`),
  [Plunge Platformer](docs/engine/demo-platformer.md) (`games/platformer`) and the
  [feature gallery](docs/engine/gallery.md) (`games/gallery`), one page per feature.

## License

MIT ([`LICENSE`](LICENSE)). Art and sound are Kenney's CC0 packs (`assets-src/kenney/SOURCES.md`).

## Working on Plunge itself

A game is a Tern plugin with the engine inside. The simulation is pure Luau: it runs unchanged in the
plugin's UI bundle and under the plain `luau` CLI (tests, replays, agent play). Tern specifics live in
`engine/tern/`; sound and gamepads go through a small Rust helper (`helper/`). The contracts are
[`docs/design/architecture.md`](docs/design/architecture.md) (engine, build, adapters) and
[`docs/design/tinkerers.md`](docs/design/tinkerers.md) (CLI, starters, launcher).

| Path | What |
| --- | --- |
| `engine/src/`, `engine/tern/`, `engine/tests/` | the engine, its Tern adapter, its unit tests |
| `starters/` | what `plunge new` copies |
| `launcher/` | the launcher plugin |
| `games/` | the demos, the gallery, a bench block and the smallest game (`hello`) |
| `tools/` | the CLI (`plunge_cli/`), the build, the test command, TMX and atlas tools, the sandbox |
| `helper/` | the Rust audio mixer and gamepad reader ([`docs/engine/helper.md`](docs/engine/helper.md)) |

```sh
python3 tools/test.py            # everything: analyze, lint, unit, tools, helper, build, headless Tern
python3 tools/build.py dungeon   # build one game into dist/dungeon/
python3 tools/play.py platformer "press right; steps 60; snapshot @hero.x"   # drive a game without Tern
python3 tools/sandbox.py -- bin/plunge setup   # try the CLI where it cannot touch your real Tern
```

### Releasing

Users' checkouts follow release tags, not `main` (`plunge update`). The version lives in `VERSION`; the
launcher's manifest takes it from there. To release, write what changed under `## [Unreleased]` in
[`CHANGELOG.md`](CHANGELOG.md) (user terms), commit, then from a clean `main` that is not behind
`origin/main`:

```sh
python3 tools/release.py 0.2.0          # changelog section, VERSION, commit "Release v0.2.0", tag v0.2.0
python3 tools/release.py 0.2.0 --push   # the same, then push main and the tag, and `gh release create`
```

Without `--push` it prints the push and `gh` commands instead. Pushing the tag is what updates users.
