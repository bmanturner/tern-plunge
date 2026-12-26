# Changelog

What changed in each Plunge release, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). Releases are tagged `vX.Y.Z` (`tools/release.py`).

## [Unreleased]

## [0.1.0] - 2026-12-26

The first release: small games that live in a Tern pane, made by you or your agent.

### Added

- **The engine**: 2D games as Tern plugins, drawn at whole-number multiples of 320×180. Sprites, tilemaps,
  collision, physics, particles, tweens, HUD and menus, save data, replay, lighting, 2.5D planes,
  pathfinding, post effects and more, one page each in `docs/engine/`. The simulation is plain Luau, so
  tests, replays and agent play run under the `luau` CLI without Tern. Saving a file reloads the game in
  place, keeping its state; games pause when their pane loses focus.
- **Four starters** for `plunge new`: blank, top-down, platformer and tiny (160×90, 16 colors). Each one
  runs as made and passes its own tests.
- **The `plunge` command**: `new`, `play` (build, link, rebuild on save), `stop`, `test` (Luau tests and
  headless Tern scenarios with screenshots), `share` (a package anyone with Tern can install, from GitHub or
  as a zip), `list`, `setup`, `update`, `doctor`, `prompt` (a prompt for your agent) and `config`. Every
  command takes `--json`; `plunge --version` says which Plunge you have.
- **The launcher** (⌘K → New Plunge block): your games, friends' games you installed and the demos in one
  list. Make a game from a starter, open it beside its code, jump to the line a build stopped at, copy the
  agent prompt.
- **Updates**: the launcher checks once a day, in the background, for a new Plunge release and for new
  versions of friends' games, and installs them (`plunge config auto-update off` stops it).
- **Three demos**: Plunge Dungeon, Plunge Platformer and a feature gallery with a page per engine feature.
- **Sound and gamepads** through a small Rust helper, built by `plunge setup` when `cargo` is there.
  Without it, games run silently.
