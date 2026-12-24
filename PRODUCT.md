# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

Plunge's interfaces are Tern plugin UI bundles: HTML-like elements, a bundle stylesheet and `ui.canvas`, drawn
by Tern's own GPU renderer inside a terminal pane. They are not web pages; no browser is involved.

## Users

- **Primary:** developers who already use Tern, with a few idle minutes between builds or while an agent runs,
  who want to play with or make a small game without leaving the terminal.
- **Secondary:** those developers' AI agents. Many games will be written by an agent and checked headless; the
  agents are served by the `plunge` CLI, plain-data game state and scripted playtests.

## Product Purpose

Plunge is a 2D game engine for Tern plugins, with a launcher, a CLI and starters. Success: a newcomer has their
own little game running and changed within about ten minutes, and keeps tinkering. Free and open source.
Community sharing of games may come later; it is not a goal yet.

## Positioning

Small games that live in a terminal pane next to your shell, made by you or your agent. The engine's simulation
is pure Luau that runs unchanged under the plain `luau` CLI, so an agent can build, replay and playtest a game
without opening Tern. The ease of PICO-8 without leaving the terminal.

## Operating Context

- Inside Tern, beside a shell, an editor (Tern's file blocks) or an agent's pane. Often glanced at in short
  bursts; focus moves away often.
- Panes are resized at will; games scale to whole-number multiples of 320×180 virtual pixels.
- Authors edit Luau in their own editor; saving reloads the game in place, keeping its state.

## Capabilities and Constraints

- 25 engine features (sprites, tilemaps, collision, physics, particles, audio, save, replay, hot reload,
  lighting, 2.5D, gamepad, …); reference pages in `docs/engine/`.
- Tern UI bundles: no inline `style`, no `url()` in CSS (so no web fonts or CSS images), canvas images are
  bundled PNGs (≤32 files, ≤1 MiB), 50 ms per hook, no clock, `ui.send` only inside event handlers.
- Each game is its own Tern plugin; the bundle cannot load code at runtime.
- Sound and gamepads need a small Rust helper; without it, games run silently.

## Brand Commitments

- Name: Plunge (engine `plunge`, repo `tern-plunge`).
- Voice: playful but brief. A little arcade charm, never cute at the cost of clarity.
- Art: CC0 Kenney packs ("Tiny Dungeon", "Pixel Platformer" and others in the same style) in
  `assets-src/kenney/`.

## Evidence on Hand

- Two demo games (`games/dungeon`, `games/platformer`), a 25-page feature gallery (`games/gallery`), a bench
  block, screenshots under `out/review/`.
- Real-window measurements in `docs/engine/tern-adapter.md`.
- No users, testimonials or download numbers yet; do not invent any.

## Product Principles

1. Ten minutes to your own running game: every step a newcomer takes either plays something or changes their game.
2. Humans and agents get the same powers: anything the launcher does, the CLI does too.
3. Stay in the terminal: games, code and tools share Tern panes; nothing opens a browser or another app.
4. Small is finished: defaults and starters favour games that feel complete at small scale.
