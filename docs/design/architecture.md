# Plunge architecture (the contract every contributor builds against)

Plunge is a 2D game engine for Tern plugins, written in Luau. A game is a Tern plugin that contains the
engine. The simulation is pure Luau that runs unchanged under the plain `luau` CLI (tests, replays, agent
play) and inside the plugin's client-side UI bundle (play). Tern specifics live only in adapters.

Read `longshot/brief.md` for the goal and limits. This file fixes layout, conventions and the seams between
parts. When you change a seam, update this file in the same change.

## Repository layout

```
engine/src/        the simulation core and features: pure Luau, `--!strict`, no `ui`, `tern`, `os`, `io`
engine/src/plunge.luau   the public entry: `local plunge = require("../engine/src/plunge")` (relative)
engine/tern/       Tern adapters: the UI-bundle runner, the host-half library, frame → ui ops
engine/tests/      unit tests, one `*.test.luau` per module, plus `testkit.luau`
helper/            Rust crate `plunge-helper`: audio mixer + gamepad reader (stdin/stdout protocol below)
tools/             project tooling: Python 3.9 standard library only (no tomllib, no match), or Luau/Rust
games/<name>/      a game: `game.json` (build config), `main.luau` (returns the Game), assets, `tests/` scenarios
assets-src/        downloaded source packs (Kenney, CC0); never shipped as-is
docs/              docs pages: `docs/engine/<feature>.md`, `docs/requests/` (requests for Stencil), `docs/design/`
out/               test and build output (gitignored)
dist/              built plugins (gitignored)
longshot/          the autonomous run's brief, progress, checklist, spikes (not product code)
```

## Language and module conventions

- Every source file starts with `--!strict` and passes `luau-analyze`.
- Requires are **relative paths** (`require("./rng")`, `require("../src/plunge")`), which the `luau` CLI
  resolves. Tern's bundle `require` goes by file stem and allows at most 32 modules, so `tools/build.py`
  bundles all engine + game modules into a few generated modules and rewrites requires. Never rely on
  Tern's stem lookup in source.
- Module file stems are unique across `engine/` and each game (the bundler keys by stem as a fallback).
- **The UI bundle VM has no metatables.** MEASURED (Tern 1.0.3, probe 2026-12-24): `setmetatable`,
  `getmetatable`, `rawget`, `rawset`, `rawequal`, `xpcall`, `print`, `unpack` (use `table.unpack`),
  `newproxy`, `vector`, `_G`, `_VERSION`, `getfenv`, `loadstring`, `collectgarbage`, `os`, `debug`,
  `coroutine` are all nil there. Present: `typeof`, `type`, `pcall`, `error`, `select`, `next`, `pairs`,
  `ipairs`, generalized iteration (`for k, v in t`), string methods (`s:upper()`), string interpolation,
  `if`-expressions, `table` (incl. `clone`, `create`, `freeze`, `move`, `sort`, `unpack`), `string`
  (incl. `pack`), `math` (incl. `clamp`, `round`, `noise`, `random`), `bit32`, `buffer`, `utf8`.
  So objects carry their methods as function fields (copy a method table into each object at creation;
  no `__index`, no weak tables, no operator metamethods). `tools/test.py` rejects these names in shipped
  Luau, and the testkit removes them under the `luau` CLI so tests catch any use.
- No globals of our own. `os` exists only in the `luau` CLI and the host half; the core never touches it.
- Data (atlases, maps, sound lists) reaches the core as Luau tables. Tools write JSON; the build turns JSON
  into generated Luau modules. The core never parses JSON or reads files.
- Style: tabs, plain tables with typed fields, methods with `:` on scenes and entities, names that read
  like the approved sketch `longshot/approved/api-sketch.luau`. Not an entity-component-system.
- Hot paths allocate nothing per frame when they can reuse tables (4,000 sprites at 50 ms budget per hook).
- The game entity table is plain data plus function fields: `snapshot()` skips functions.
- `luau-analyze` traps seen in every cycle-2 module (avoid them up front):
  - a method table you loop over to copy methods must be typed `{ [string]: any }` (else "Cannot iterate
    over a table without indexer");
  - after `if type(x.f) == "function"` call it through a cast, `(x :: any):f()` (else "Cannot call a value
    of type function in union");
  - check optional fields on locals copied out of the table, not on the table itself (else `never` fields);
  - `function scene:step()` gets a generic `self`; game code writes `function scene.step(self: plunge.Scene, dt: number)`.

## The core API (seams fixed now; details in `docs/engine/core.md`)

```luau
local plunge = require("../engine/src/plunge")
local game = plunge.game(config)   -- size, tick, seed, assets, actions (see the sketch)
local level = game:scene("level")  -- scenes have enter/exit/step(dt)/hud(hud)

-- What adapters and the headless runner call:
game:advance(ms: number)   -- feed real elapsed ms; runs 0..maxCatchUp fixed steps; nothing if paused
game:step()                -- exactly one fixed step, even while paused (single-step)
game:input(ev)             -- one input event (plain table, see below)
game:frame(): Frame        -- draw description of the current state (plain data, no ui calls)
game:drain(): {Msg}        -- take queued outgoing messages (audio, save, debug); clears the queue
game:receive(msg: Msg)     -- a message from the host side (save data, gamepad, clock, reload)
game:snapshot(): {[string]: any}  -- the whole game state as plain data (for agents and tests)
game:restart(seed?)        -- back to the start state (replays, "play again")
game:restore(snap)         -- rebuild state from a snapshot (hot reload; docs/engine/hot-reload.md)

local run = plunge.headless(game, { seed = 7 })   -- no Tern; press/release/steps/snapshot/frame
local rec = plunge.record(game)                   -- input + messages per step; rec:data() is plain data
plunge.replay(game, rec:data()):verify()          -- exact replay, state hashes compared
-- agents: python3 tools/play.py <game> "press right; steps 30; snapshot @hero" (docs/engine/agents.md)
```

Input events (`game:input`), as the adapter receives them from Tern:
`{ type = "keydown" | "keyup", key = string }` (DOM key names, `" "` for Space; repeats are not marked,
the input module keeps a held set), `{ type = "pointerdown" | "pointermove" | "pointerup", x, y, button }`
in virtual pixels, `{ type = "wheel", dx, dy }`, `{ type = "pad", pad = n, button = name, down = bool }`,
`{ type = "padaxis", pad = n, axis = name, value = number }`, `{ type = "blur" }` (release everything),
`{ type = "hud", key = string, action = "click" | "change", value = boolean | number? }` (HUD controls,
see `docs/engine/hud.md`).

Messages (`drain`/`receive`) are plain tables with a `kind` field: `audio`, `save`, `load`, `pad`, `log`,
`clock`, `reload`. Each feature documents its kinds in its docs page.

Frame (`game:frame()`), all coordinates in **virtual pixels** (e.g. 320×180):
```luau
type Frame = {
	size: { number },              -- {w, h}
	clear: string?,                -- background color
	layers: { Layer },             -- drawn in order
	hud: { HudNode },              -- element-based HUD and menus (feature 11)
	filter: string?,               -- CSS filter for the game root (feature 18)
	debug: { [string]: any }?,     -- counters and overlays (feature 17)
}
type Layer = { name: string, items: { { any } } }   -- Tern `ui.canvas` items, final (camera applied)
```
Canvas items use Tern's `ui.canvas` item format verbatim (`{"image",x,y,w,h,token}`, `{"rect",…}`,
`{"clip",x,y,w,h,{…}}`, `{"transform",{a,b,c,d,e,f},{…}}`, `{"text",…}`), so the adapter only scales
(one transform item at a whole-number scale) and splits layers above 4,096 items across canvas nodes.
A sprite frame is a clip around an offset image (canvas images have no source rectangle).

## Determinism

The simulation never sees real time: every step advances by exactly `1/tick` seconds. All randomness comes
from the game's seeded RNG (`plunge.rng`). Inputs are applied at step boundaries and recorded per step, so a
seed plus the input log replays exactly (feature 15).

## Tern side (adapters in `engine/tern/`)

- **UI bundle** (`ui.luau`, generated by the build): mounts a focused stage (`tabindex="0"` + `ui.focus`),
  binds keys and pointer, owns the canvas nodes and HUD elements, feeds `game:input`, advances the game by
  real elapsed time from the clock source chosen in `longshot/spikes/runtime/FINDINGS.md`, applies
  `game:frame()`, and forwards `game:drain()` messages to the host half.
- **Host half** (`host.luau`, generated): `tern.kv` saves, the helper process (spawned with
  `tern.process.spawn`, killed in `unmount` and `tern.on("unload")`), the clock heartbeat if chosen, and a
  queued model for anything event-like (models are merged per drawn frame; only the latest arrives).
- Limits that shape the adapter: no metatables (see conventions); every bundle hook has 50 ms; module loading counts (≈450 KiB at startup);
  ≤32 modules, ≤1 MiB source; ≤32 images, 256 KiB each, 1 MiB total; no inline `style`; no `url()` in
  bundle CSS; `ui.every` ≥16 ms and ≈40 Hz in a real 120 Hz window; `ui.send` only inside `event`.

## Helper protocol (`helper/`, one line per message, UTF-8, space-separated, fields `key=value`)

stdin (host → helper):
```
load <id> <path>                      decode a sound file (ogg/wav) into memory
play <id> [vol=1] [pan=0] [pitch=1] [voice=<name>]   start an effect (voice: optional handle for stop)
stop <voice>
music <id> [vol=1] [loop=1] [fade=0]  start music, crossfading from the current track over fade seconds
music-stop [fade=0]
volume <master|sfx|music> <0..1>
pads on|off                           start/stop reading game controllers
ping <n>                              replies `pong <n>`
```
stdout (helper → host): `ready <version>`, `pong <n>`, `loaded <id> <frames>`, `pad <n> connected <name>`,
`pad <n> disconnected`, `pad <n> button <name> <0|1>`, `pad <n> axis <name> <-1..1>`, `error <text>`.
The helper exits when stdin closes. It opens game controllers only (never keyboards, mice or microphones).
Test modes need no device: `--render <out.wav> --script <file>` mixes a scripted command list offline;
`--fake-pads <file>` replays a scripted controller event list instead of reading hardware.
`--max-gain <0..1>` caps the master gain (automated live checks use 0.2).

## Tests and the one command

- `python3 tools/test.py` runs everything: `luau-analyze` on all Luau (the launcher's too), the UI-bundle
  globals lint, every `engine/tests/*.test.luau` and game unit test under `luau`, `cargo test` in
  `helper/`, the tool tests (the `plunge` CLI's included), a build of every game, `tern plugin test` on
  every built package with `--out out/tern/<name>`, `plunge new` + `plunge test` for every starter in the
  sandbox, and the launcher's build and headless scenarios (`launcher/tests/run.py`). Exit 0 only when all
  are green. Step table: `docs/engine/building.md`.
- `python3 tools/fresh_clone.py [--worktree]` checks a fresh copy of the repo the way a newcomer meets it,
  in the sandbox, with and without cargo: doctor, setup, each starter made and tested, play, an edit
  rebuilt, stop.
- A unit test file is a plain script: `local t = require("./testkit")`, `t.test("name", function() … end)`,
  and it ends with `t.done()`, which errors (non-zero exit) if any test failed.
- Headless Tern scenarios live in `games/<name>/tests/*.txt` and are copied into the built package. Assert
  with `expect-node "[data-…='…']"` (bundle text is invisible to `plugins expect`; mirror values into
  `data-` attributes). Each feature's scenario takes a `shot`.

## Safety rules for every contributor

- Never open a real Tern window, never `tern plugin link` or `tern plugin install`, never `tern restart`,
  never touch the user's sessions. Headless only: `tern plugin test`, `tern shot`, `tern serve` (own
  `--control` socket; sandboxed `HOME` is fine there).
- Do not read or imitate the user's other plugin projects (`~/Code/Personal/tern-*` other than this repo,
  `puppet-league-*`, anything under `~/Library/Application Support/Tern`). Design from `tern docs` and its
  SDK examples (`tern docs examples/…`) only.
- Install nothing outside this folder. Network only for Tern/library docs and crates.io.
- No audible sound from automated runs: tests render to files. Never write secrets, hostnames or session
  titles into the repo.
