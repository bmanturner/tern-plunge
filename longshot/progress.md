# Plunge: progress

Fire's own record. A fresh session resumes from this file, `brief.md` and `checklist.md`.

## Status

**Goal reached and verified (2026-12-24 16:00).** All 25 features are done by the brief's four criteria (ledger
below); `python3 tools/test.py` is ALL PASSED (analyze, lint, 45 Luau test files, 120 Python tests, cargo
tests, 5 builds, 5 headless Tern packages); both demos play from title to win in deterministic playthrough
tests and step at 60/s in a real window. Live sessions used: 5 of 20 (3 ok, 2 aborted cleanly while the
runner was being fixed). Remaining items are the planned waits and "Needs the user" below.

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
| 1 | Game loop | yes | gallery 01, looked at | yes | both |
| 2 | Scene tree | yes | gallery 02, looked at | yes | both |
| 3 | Sprites | yes | gallery 03, looked at | yes | both |
| 4 | Camera | yes | gallery 04, looked at | yes | both |
| 5 | Input | yes | gallery 05, looked at | yes | both |
| 6 | Collision | yes | gallery 06, looked at | yes | both |
| 7 | Assets | yes | gallery 07, looked at | yes | both |
| 8 | Scenes | yes | gallery 08, looked at | yes | both |
| 9 | Tilemaps | yes | gallery 09, looked at | yes | both |
| 10 | Audio | yes | gallery 10, looked at | yes | both |
| 11 | HUD and menus | yes | gallery 11, looked at | yes | both |
| 12 | Tweens and timers | yes | gallery 12, looked at | yes | both |
| 13 | Particles | yes | gallery 13, looked at | yes | both |
| 14 | Save data | yes | gallery 14, looked at | yes | both |
| 15 | Determinism and replay | yes | gallery 15, looked at | yes | both |
| 16 | Agent playtesting | yes | gallery 16, looked at | yes | both |
| 17 | Debug tools | yes | gallery 17, looked at | yes | both |
| 18 | Post effects | yes | gallery 18, looked at | yes | both |
| 19 | Animation state machines | yes | gallery 19, looked at | yes | platformer |
| 20 | Physics | yes | gallery 20, looked at | yes | platformer |
| 21 | Pathfinding | yes | gallery 21, looked at | yes | dungeon |
| 22 | Lighting | yes | gallery 22, looked at | yes | dungeon |
| 23 | 2.5D | yes | gallery 23, looked at | yes | both |
| 24 | Gamepad | yes | gallery 24, looked at | yes | both |
| 25 | Hot reload | yes | gallery 25, looked at | yes | both |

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

### Cycle 4: demos and gallery (committed fca7d2a)

Checklist items that applied: probe-before-design (slider label, path points found by agents running the
game); headless-vs-real (all timing items stay on the live list).

Result (green: `python3 tools/test.py` ALL PASSED twice in a row, 75 s): `games/dungeon` (3 rooms, A*
enemies, lighting, mode-7 title) and `games/platformer` (one level, physics, anim states, parallax) each
with a deterministic playthrough test from title to win screen, 5 Tern scenarios and a docs page;
`games/gallery` with a page, scenario and shot for each of the 25 features (all shots looked at, cropped
copies in `out/review/`). Restore now works for every feature that keeps state.

Review:
- Demo and gallery agents found engine gaps only by running games (path point shape, slider label
  overflow, restore of physics/tilemap/menu/planes/anim states, record from inside a step, scene fields
  shadowing methods). All fixed by their owners.
- Scenarios flaked under full-suite load: Tern's harness reloads a fresh package once (~0.3 s wall, later
  under load) and hot reload restores a snapshot up to 1 s old. Fixed by a real-time `run "sleep 2"` at the
  top of demo scenarios. Real hot reload has the same up-to-1 s rollback (documented in hot-reload.md).
- "Watch replay" is unavailable after a hot reload until the next run (recordings are not in snapshots).

### Cycle 5: live check preparation (commits 44f5f67 … latest)

Checklist items that applied: live-Tern rules (all of the brief's real-window section); new item "independent
review before the first live run" (added this cycle after the first review).

- An independent reviewer audited `tools/live/live.py` before it ever ran and found it unsafe (could close
  panes on abort, no quota or lock, a sound path at full gain for demos). The idle-gated launcher had been
  started; it was stopped before the gate ever opened (the user was active the whole time; `out/live/` never
  existed). Four review rounds later the runner fails closed: abort sends only `quit`; verified ownership of
  exactly two panes; per-command focus + prompt checks; link-pending unlink; quota (20) and lock in
  `out/live/`; own window process tracked and only that child terminated; a sleeping display is woken and
  idle must then climb with the clock; frozen package capped at `--max-gain 0.2`; `tools/live/test_live.py`.
- The same review found adapter issues (outbox could drop helper setup lines, stale input after remount,
  blur after advance, restart snapshot schedule, encode error dropping saves, no idle staleness samples,
  HUD bar value) and an audio resync gap after hot reload. All fixed with tests.
- Live session 1 (2026-12-24 12:57, bench, quota 1/20): every gate passed (app pid 671 alive, our local tab
  only, exactly our two panes, no prompt lines), then it aborted 0.1 s after opening because `.bench-status`
  was read before the staged bundle finished loading; only `quit` was sent, the window exited, plugin
  unlinked. Our session stayed parked in the daemon under the closed window's key; I closed our two panes by
  exact id (verified cwd and ids), nothing else touched; `tern ls` afterwards shows only the user's sessions.
  Fixes: wait for `data-loaded` + complete status before measuring; abort path closes verified own panes
  by id after the window exits.
- Live session 2 (13:02, quota 2/20): gates passed, teardown clean (our panes closed by id after the window
  exited, nothing left). Aborted after the 20 s readiness wait: `tern ctl tree` truncates node text at about
  200 characters, so status keys after `stale-ms` never appear. Fix: status split over several nodes.
- Waited ~3 h for an idle window (user active; postponed checks count nothing).
- Live session 3 (15:03, quota 3/20): **ok**, all checks passed; numbers in `docs/engine/tern-adapter.md`
  ("Live-window results"). Open problems 1–3 confirmed in a real window: sim ÷ host 1.000 at ~41
  `ui.every`/s, relay p95 3.5 ms (8.8 ms with 2,000 sprites), 31/31 keys during relays, fit follows the
  window. Teardown clean, app pid 671 alive, plugin unlinked, `tern ls` shows only the user's sessions.
  Window shots kept locally in `out/live/…/shots/` (they show the account handle, so not committed).
- Live sessions 4 and 5 (15:52 dungeon, 15:54 platformer; quota 5/20; silent builds): **ok**. Both step at
  60/s in the real window (CPU p95 ≤ 1.5 ms, GPU p95 ≤ 3.2 ms), Enter reaches the level, Escape pauses.
  Numbers in `docs/engine/tern-adapter.md`. Teardown clean each time.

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

- `tools/live/test_live.py` as committed in `44f5f67` (pushed) contained the name of your remote session in a
  test fixture; it is replaced with a synthetic name in the next commit. Removing it from history needs a
  force-push, which is yours to decide. Recommendation: leave it (private repo; the same detail is already
  in the accepted incident record in `longshot/spikes/perf/FINDINGS.md`). Nothing waits on this.

## For the user to look at (taste, nothing waits)

- Music: Kenney 8-bit jingles, short loops. Dungeon: title `jingles_NES00`, level `NES13`, win `NES05`,
  game over `NES11`. Platformer: title `NES00`, level `NES13`, win `NES03`, game over `NES08`.
- Sound effects: listed in `docs/engine/demo-dungeon.md` and `docs/engine/demo-platformer.md`.
- Dungeon mood: Entry Hall fully lit (like the mock); Crypt (darkness 0.9) and Vault (0.8) lit by the hero's
  torch and flickering wall torches with warm glows. Walking is a 1 px hop (Tiny Dungeon has one frame).
- Dungeon title: a mode-7 flyover of the Crypt floor with billboard torches and monsters (the 2.5D showcase).
- Platformer: sky band as parallax strips; pits cost a heart instead of ending the run; the hero flips and
  drops on death; stomped walkers flip and fall.
- Menus: Start / Settings on the title; pause has Resume / Settings / Restart / Quit to title; end screens
  have Watch replay / Play again / Title; Settings has "CRT filter", music and effects volume sliders.
