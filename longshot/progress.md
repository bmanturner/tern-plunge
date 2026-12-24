# Plunge: progress

Fire's own record. A fresh session resumes from this file, `brief.md` and `checklist.md`.

## Status

- Run started 2026-12-24. `tern --version` at start: `tern 1.0.3 (8055aad)`.
- Credential checks (2026-12-24): `git ls-remote origin` OK; `cargo 1.100.1` OK. `gh` not checked (not needed).
- System Python is 3.9.6: tooling avoids `tomllib` and `match`.
- `caffeinate -i` runs in the background during work.

## Plan (cycles)

The contract all parts build against: `docs/design/architecture.md`.

1. **Foundations** (parallel): kernel core (loop, scene tree, scenes, input, RNG, headless runner, testkit);
   runtime spike (open problems 1–3: clock, bundle→host outside events, fitting the pane); build + test
   tooling (bundler, manifest, one test command, smoke game); Rust helper (mixer, gamepad, offline render,
   fake pads); asset tools (TMX/TSX → JSON converter, asset JSON formats, sound inventory).
2. **Tern adapter + features A** (parallel): bundle runner and host half from the spike's choice; sprites
   and animation; camera; collision; tilemaps; assets manifest/preload; tweens and timers.
3. **Features B** (parallel): audio API; HUD and menus; particles; save; replay; agent playtesting; debug
   tools; post effects; animation state machines; physics; pathfinding; lighting; 2.5D; gamepad; hot reload.
4. **Demos**: dungeon, platformer, bench block; one scenario + shot per feature; docs pages.
5. **Live checks and finish**: real-window session(s) per brief; requests for Stencil; final report.

## Feature ledger (unit tests / scenario+shot looked at / docs page / used by demo)

| # | Feature | unit | scenario | docs | demo |
|---|---|---|---|---|---|
| 1 | Game loop | | | | |
| 2 | Scene tree | | | | |
| 3 | Sprites | | | | |
| 4 | Camera | | | | |
| 5 | Input | | | | |
| 6 | Collision | | | | |
| 7 | Assets | | | | |
| 8 | Scenes | | | | |
| 9 | Tilemaps | | | | |
| 10 | Audio | | | | |
| 11 | HUD and menus | | | | |
| 12 | Tweens and timers | | | | |
| 13 | Particles | | | | |
| 14 | Save data | | | | |
| 15 | Determinism and replay | | | | |
| 16 | Agent playtesting | | | | |
| 17 | Debug tools | | | | |
| 18 | Post effects | | | | |
| 19 | Animation state machines | | | | |
| 20 | Physics | | | | |
| 21 | Pathfinding | | | | |
| 22 | Lighting | | | | |
| 23 | 2.5D | | | | |
| 24 | Gamepad | | | | |
| 25 | Hot reload | | | | |

## Cycle log

### Cycle 1: foundations

Checklist items that applied:
- "Before opening any real Tern window…": no real windows this cycle; every agent is told headless only.
- "Before trusting a headless number for a real window…": the runtime spike must say which of its results depend on timing.
- "Before saying the platform lacks something…": the runtime spike searches `tern docs search` on every surface before concluding.
- "Before reading a tool's docs any other way…": agents use `tern docs`, `tern help dev`, `tern plugin types`.
- "Do not take design from the user's other projects": in every task and in the architecture file.
- "Before copying tool output into the repository…": test output goes to gitignored `out/`.

Result (green, `python3 tools/test.py` ALL PASSED): kernel (`engine/src`: game, clock, scene, entity, input, hud,
rng, plaindata, registry, headless) with tests; build + one test command (`tools/build.py`, `tools/test.py` with
steps gen/luau/lint/unit/tools/helper/build/tern); stub adapters in `engine/tern/`; `games/hello` smoke game;
Rust helper (`helper/`, cpal + gilrs + lewton + hound; offline render and fake pads; 38 tests silent);
`tools/tmx2json.py` + `tools/atlas.py`; runtime spike `longshot/spikes/runtime/FINDINGS.md` (open problems 1–3
solved headless: host heartbeat clock driving `update`, focus ping-pong relay for `ui.send`, scroll-sensor pane
fit); globals probe `longshot/spikes/globals/` (UI bundle has no metatables).

Review:
- The kernel was written with metatables; the UI bundle has none. Caught at the first Tern build. Fixed:
  methods are copied onto plain tables; `tools/test.py` lint rejects the missing builtins; testkit stubs them.
- Strict typing: `function scene:step()` gets a generic `self` under the new solver, so typed game code writes
  `function scene.step(self: plunge.Scene, dt: number)`. Revisit for DX when the demos are written.
- Open for the live check: ui.every rate, heartbeat cadence, relay delay, CSS transform crispness (spike found it
  crisp headless, brief says it blurs).

### Cycle 2: adapter + features A (committed a5fb385)

Checklist items that applied: builtins (lint now automatic); headless-vs-real timing (adapter's clock and relay
numbers go to the live check); no other projects; no windows.

Result (green): real adapter (`engine/tern/`: heartbeat, codec, outbox relay, panefit, canvassplit, host half
with helper + kv saves; hello scenarios at three pane sizes, clock, save); features 3, 4, 6, 7, 9, 12 with unit
tests and docs; `tools/live/live.py` (gated live runner, measures in `tools/live/measures/`).

Review:
- Every agent barred from running `luau-analyze` returned analyzer errors (same three traps) and one parse
  error. Added the traps to `docs/design/architecture.md`; fix-up rounds cost ~1 min each, acceptable.
- Registering camera broke other modules' tests that pinned raw layer items: camera now skips identity
  wrappers. Registry test pinned an absolute feature index; made relative.

### Cycle 3: features B, staged loading, bench (committed f6d352e, a9b711c)

Checklist items that applied: builtins (probe before relying on canvas features: done for inks/paths);
headless-vs-real (bench + `tools/live/measures/clock.py` carry the timing checks to the live session).

Result (green for engine, hello, bench): features 10, 11, 13–25 with unit tests and docs; restart/restore
hooks across features (`game:restart`, `game:restore`, `plunge.record/replay/hash`); agent CLI
`tools/play.py`; adapter staged loading (bundle chunks ≤64 KiB, one per 16 ms callback, `data-loaded`),
post filter time, hot reload through block `save`, fake pads via `helperArgs`; bench block.

Review:
- With all features registered the bundle faulted at init ("UI initialization exceeded 50ms" at 383 KB,
  below the spike's 450 KB). Fixed by staged loading; the bench scenario now guards it.
- Canvas `path` items draw nothing; 8-digit hex alpha works; `rgb()` inks fault. Lighting was redesigned
  mid-flight from paths to rect bands (probe recorded in `longshot/spikes/globals/FINDINGS.md`).
- Restore round-trips needed hooks from seven feature owners, discovered only when StateTools landed;
  a second round of messages fixed them. Lesson: define cross-cutting hooks before fanning out features.
- I sent one garbled message to an agent (placeholder path); it asked back. Re-read messages before sending.
- `game:advance` kept running catch-up steps after a step paused the game: fixed (found by Gallery).

## Choices made alone

- Layout, conventions, core seams and helper protocol: `docs/design/architecture.md`.
- Engine source uses relative requires (`luau` CLI semantics); the build bundles modules for Tern.
- Data reaches the core as generated Luau modules (tools write JSON; the build converts it).
- Build config per game is `game.json` (Python 3.9 has no TOML parser).
- Adapter design follows the runtime spike's Recommendation: host heartbeat every 16 ms drives the simulation
  from the bundle's `update`; `ui.every` is a watchdog; outgoing messages go through a focus ping-pong relay;
  the pane is measured with scroll sensors; the host model carries a sequenced queue (cap 256).

- Lighting is drawn from rect bands (canvas paths draw nothing); soft edges in `rings` levels.
- 2.5D is canvas "mode 7" (one clip+transform per band) plus parallax strips, not CSS 3D (brief: CSS
  transforms may blur canvas; per-frame CSS values would need inline style).
- Bundles load in stages after mount (a short loading state shows first).
- Hot reload keeps state by relaying a snapshot about once a second to the host's block `save`.
- Debug keys F1–F4 are on by default in every game (`debug = { keys = false }` turns them off).
- Save data's `ready` is a method (`save:ready()`), not a field.

## Needs the user

(nothing yet)

## For the user to look at (taste, nothing waits)

(nothing yet)
