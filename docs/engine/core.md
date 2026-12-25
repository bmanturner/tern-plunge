# Plunge core (kernel API reference)

The kernel is pure Luau (`--!strict`, no `ui`/`tern`/`os`) in `engine/src/`. It runs unchanged under the
`luau` CLI and inside a Tern UI bundle. Feature pages: [loop](loop.md), [scene tree](scene-tree.md),
[input](input.md), [scenes](scenes.md).

| Module | What it holds |
| --- | --- |
| `plunge.luau` | public entry; requires the features (one line each) |
| `game.luau` | the game object: loop, scene switching, Frame, messages, snapshot |
| `clock.luau` | fixed-step accumulator |
| `scene.luau` | scene definitions/instances, `spawn`, queries, removal flush |
| `entity.luau` | entity methods and transforms |
| `input.luau` | actions, bindings, per-step edges |
| `hud.luau` | minimal HUD builder |
| `rng.luau` | seeded xoshiro128** |
| `plaindata.luau` | live values → plain data (snapshots), canonical JSON |
| `restore.luau` | `game:restore(snapshot)` (hot reload) |
| `headless.luau` | the runner without Tern |
| `registry.luau` | the extension registry |

## `plunge`

```luau
local plunge = require("../engine/src/plunge")
plunge.game(config) -> Game
plunge.headless(game, { seed = n? }) -> Run       -- see loop.md / scenes.md
plunge.rng.new(seed) -> Rng                        -- seed: number or string
plunge.input.new(actions) -> Input                 -- standalone input state
plunge.feature(spec) -> spec                       -- register an extension (below)
plunge.record(game, opts?) -> Recording            -- see replay.md (also game:record(opts?))
plunge.replay(game, data) -> Replay                -- see replay.md
plunge.hash(value) -> string                       -- deterministic hash of plain data
plunge.palettes.tiny, plunge.palettes.tinyNames    -- 16 "#rrggbb" colors and their names, see tiny.md
plunge.registry                                    -- the registry itself
```

Types for game code: `plunge.Game`, `plunge.Scene`, `plunge.Entity`, `plunge.Input`, `plunge.Hud`,
`plunge.Rng`. Under the new type solver a method written `function level:step(dt)` gets an untyped
`self`, so arithmetic on `self.input:axis(…)` cannot be checked; write
`function level.step(self: plunge.Scene, dt: number)` where that matters.

## Objects without metatables

The Tern UI bundle VM has no `setmetatable` (see `docs/design/architecture.md`), so the kernel uses
none. Every game, scene instance, entity, input state, HUD builder, RNG and headless run is a plain
table that gets its methods **copied onto it as function fields when it is created** (from
`registry.gameMethods`, `sceneMethods`, `entityMethods`, `hudMethods` and the modules' own method
tables). Consequences:

- Features must register before the objects they extend are created. They register when
  `plunge.luau` requires them, which happens before any `plunge.game()`; never register a feature later.
- A scene instance copies the kernel's scene methods, then every field of its definition (functions,
  `layers`, `clear`, …), at enter. Changing the definition affects the next entry, not the live instance.
- Entities are marked by the private field `_entity = true`. Snapshots skip functions, so method fields
  never show up in them.

## Config

| Key | Default | Meaning |
| --- | --- | --- |
| `size` | `{320, 180}` | virtual pixels `{w, h}` |
| `tick` | `60` | fixed steps per second |
| `maxCatchUp` | `5` | most steps one `advance` may run |
| `seed` | `1` | RNG seed (number or string) |
| `actions` | `{}` | `{ action = { binding, … } }`, see [input](input.md) |
| `layers` | `{"world"}` | draw layers in order |
| `layer` | `"world"` if listed, else the first | default entity layer |
| `start` | first scene defined | first scene |
| `clear` | nil | background color |
| `pauseOnBlur` | `true` | pause while the pane has no focus (see [Pause on focus loss](#pause-on-focus-loss)) |
| `assets` | nil | the generated manifest or name lists; the [assets](assets.md) feature replaces `game.assets` with its service (it also reads `config.manifest`) |

Unknown keys stay in `game.config` for features.

## Game

What adapters and the headless runner call:

```luau
game:advance(ms) -> steps   -- feed real elapsed ms; runs 0..maxCatchUp steps; nothing while paused
game:step()                 -- exactly one fixed step, even while paused
game:input(ev)              -- queue one input event (copied); applied at the next step
game:frame() -> Frame       -- draw description (reused tables, valid until the next frame())
game:drain() -> {Msg}       -- take queued outgoing messages
game:receive(msg)           -- a message from the host side
game:snapshot() -> table    -- the whole state as plain data
game:setFocus(focused)      -- the pane lost (false) or got back (true) the focus
```

What games and features call:

```luau
game:scene(name) -> SceneDef          game:go(name, params?)   game:push(name, params?)   game:pop()
game:current() -> Scene?              game:pause()   game:resume()   game:reseed(seed)
game:send(msg)                        game:service(name, obj)
game:restart(seed?)                   game:restore(snapshot)
```

`game:restart(seed?)` goes back to the start state: every scene exits (top first, `exit()` and feature
`exit` hooks), `tick` 0, the RNG reseeded from `seed` (default `game.seed`, which it then becomes), input
cleared (bindings kept), entity ids from 1 again, unpaused, clock stats zeroed, the start scene enters on
the next step; feature `restart` hooks run last. Game services keep their caches (assets stay loaded);
queued outgoing messages stay. Called inside a step, it happens at the end of that step.
`game:restore(snapshot)` rebuilds the game from a snapshot (between steps only); see
[hot reload](hot-reload.md). Recording and replay: [replay](replay.md).

Fields: `config`, `size`, `rate` (steps/s), `dt` (`1/rate`), `tick` (steps run), `steps` (run by the last
advance), `alpha` (leftover step fraction), `paused`, `autoPaused` (paused by a focus loss, see below),
`focused` (the pane has focus, as last reported), `seed`, `rng`, `controls` (the input state; scenes see
it as `self.input`), `layers`, `clock` (stats: `droppedMs`, `droppedSteps`, `behind`), `transition`
(the last scene switch: `{op, from, to, tick, fade}`), `services`, `features` (per-feature state by name).

One step: apply the pending scene switch (or enter the start scene) → apply queued input → feature
`prestep` hooks → top scene's `step(dt)` → feature `poststep` hooks → drop removed entities → `tick += 1`
→ a restart requested during the step → the active recording or replay sees the step's end.

### Pause on focus loss

The Tern adapter calls `game:setFocus(false)` when the pane loses focus and `game:setFocus(true)` when it
gets it back ([Tern adapter](tern-adapter.md#focus-and-auto-pause)). Losing focus pauses a running game and
sets `game.autoPaused`; getting focus back resumes only that auto-pause. A game that paused itself
(`game:pause()`, the debug tools) before or during the auto-pause stays paused: `game:pause()` and
`game:resume()` clear `autoPaused`. `config.pauseOnBlur = false` turns it off (the game keeps running;
held keys are still released). A restart or a restore while the pane has no focus waits for it again.
The adapter shows a small "paused" pill while `autoPaused` is set; the game draws nothing for it. Headless,
nothing changes unless a test calls `run:blur()` / `run:focus()` (or `game:setFocus`); `run:steps` steps
regardless, `game:advance` runs nothing while paused.

## Frame

```luau
type Frame = {
	size: { number },          -- {w, h}
	clear: string?,            -- top scene's `clear` field, else config.clear
	layers: { Layer },         -- in order: the bottom scene's layers, then new names from scenes above
	hud: { HudNode },
	filter: string?,           -- set by features (post effects)
	debug: { tick, steps, alpha, paused, droppedMs, entities, scene },
}
type Layer = { name: string, items: { { any } } }   -- Tern ui.canvas items, world coordinates
```

Drawing order per scene on the stack (bottom first): each live, visible (`visible ~= false`) entity in
spawn order appends to its layer, by `entity:draw(items)` if it has a `draw` field or method, else by its
`rect = { w, h, fill?, stroke?, width?, radius? }` (centered on the entity's world position; a `transform`
item when rotated or scaled); then feature `draw` hooks. Then each scene's `hud(hud)` and feature `hud`
hooks, then feature `frame` hooks (camera, filters, debug overlays). Items are in world coordinates; a
camera feature turns them into screen coordinates in its `frame` or `draw` hook.

HudNode: `{ kind = "text", key, text, at?, x?, y?, class?, … }` from `hud:text(key, text, opts)`; any other
kind from `hud:node(kind, key, fields)`. `at` is one of `top-left`, `top`, `top-right`, `left`, `center`,
`right`, `bottom-left`, `bottom`, `bottom-right`. All kinds (icon, group, panel, bar, button, toggle,
slider) and menus: [HUD and menus](hud.md).

## Messages

Plain tables with a string `kind`. `game:send(msg)` queues one for the host (`drain()` takes them, oldest
first). `game:receive(msg)` delivers one from the host: the kernel turns
`{kind="pad", pad, button, down}` and `{kind="pad", pad, axis, value}` into `pad`/`padaxis` input events;
then every feature `receive` hook and the top scene's `receive(msg)` see it. Each feature documents its
own kinds (`audio`, `save`, `load`, `log`, `clock`, `reload`).

## Snapshot

```luau
{
	tick, seed, rate, paused,
	autoPaused = true?,  -- only while auto-paused (focus loss)
	scene = "level", stack = { "level", "pause" },
	state = { … },       -- the top scene's own fields (not kernel fields or services)
	entities = { { id, kind, x, y, rotation, sx, sy, layer, alive, scene = "level",
	               parent = id?, children = { ids }, tags = { sorted names }, …other fields } },
	rng = { a, b, c, d },
	input = { held = { actions }, down = { sources }, pointer = { x, y } },
	clock = { droppedMs, droppedSteps, behind },
	transition = { op, from, to, tick, fade },
	features = { [name] = … },
	-- for game:restore:
	scenes = { { name, params, state, entities = count } },  -- the whole stack, bottom first
	refs = { { "scene", stackIndex, key, … } | { "entity", id, key, … } },  -- where entities became ids
	ids = n,             -- the last entity id handed out
}
```

Plain data only: functions dropped, keys starting with `_` dropped, entities replaced by their id,
cycles cut. `entities` lists the stack's live entities scene by scene, each in spawn order; `scenes[i].entities`
says how many belong to scene `i`. `refs` is sorted. `input.axes` holds the last gamepad axis values.

## Extension registry

A feature is a module that registers itself once when required, and `plunge.luau` requires it — one
line per feature in the list there. Everything is optional except `name`.

```luau
plunge.feature({          -- or require("./registry").feature from inside engine/src
	name = "glow",
	order = 100,            -- hooks run in ascending order, ties by name
	game = function(game) return state end,          -- once per game; state is passed to every hook
	scene = function(scene, state) end,              -- new scene instance, before enter(): per-scene services
	exit = function(scene, state) end,               -- after the scene's exit()
	spawn = function(entity, fields, state) end,     -- after kernel fields; handle your own fields
	remove = function(entity, state) end,            -- a removed entity is dropped (end of step)
	prestep = function(scene, dt, state) end,        -- before the top scene's step
	poststep = function(scene, dt, state) end,       -- after it
	draw = function(scene, layers, state) end,       -- layers: { [name] = items }; append items
	hud = function(scene, hud, state) end,           -- add HUD nodes
	frame = function(game, frame, state) end,        -- last word on the Frame
	receive = function(game, msg, state) end,        -- every received message
	snapshot = function(game, state) return data end,-- stored (as plain data) at snapshot.features[name]
	restore = function(game, data, state) end,       -- game:restore: data = snapshot.features[name]
	restart = function(game, state) end,             -- game:restart: back to the start state
	methods = { game = {…}, scene = {…}, entity = {…}, hud = {…} },  -- new methods; names must be free
})
```

`restore` runs in `game:restore` after the scenes and entities are back (and their `spawn` hooks re-ran
with the saved fields), and in replays right after the restart with the data `snapshot.features` held
when the recording started (the stack is empty then; the start scene enters at the next step). Pair it
with `snapshot`. `restart` resets the feature's game-level state that a new run must not inherit (forked
RNG streams, game-level tweens, logs); per-scene state is already discarded by the scenes' exit. A
`spawn` hook must accept the fields it produced itself: `game:restore` calls it with the entity's saved
fields (e.g. a `sprite` table as it reads after spawning).

Unknown keys, non-function hooks, duplicate names and method names that already exist are errors.
Game services: call `game:service("audio", obj)` from the `game` hook; it becomes `game.audio` and
`scene.audio` in every scene instance. Per-scene services: set `scene.camera = …` in the `scene` hook.
Both are left out of `snapshot.state`. Entity drawing: set `entity.draw = fn` in the `spawn` hook
(`fn(entity, items)`), so the entity draws in spawn order within its layer. Per-scene feature data
belongs on the scene instance (it is discarded with the scene); `remove` hooks do not run when a scene
exits.

Example: a glow feature with a spawn field, a scene method, drawing and snapshot data.

```luau
--!strict
local registry = require("./registry")

local function drawGlow(e: any, items: { any })
	local x, y = e:world()
	table.insert(items, { "rect", x - e.glow, y - e.glow, e.glow * 2, e.glow * 2, fill = "#ff04" })
end

registry.feature({
	name = "glow",
	game = function(_game: any): any
		return { count = 0 }
	end,
	spawn = function(e: any, fields: any, state: any)
		if fields.glow then
			e.draw = drawGlow
			state.count += 1
		end
	end,
	snapshot = function(_game: any, state: any): any
		return { count = state.count }
	end,
	methods = {
		scene = {
			glowing = function(self: any): number
				local n = 0
				for _, e in self:each() do
					if e.glow then
						n += 1
					end
				end
				return n
			end,
		},
	},
})

return {}
```

Then add `require("./glow")` to the feature list in `plunge.luau`.

## Testing

`luau engine/tests/<module>.test.luau` from the repo root; each file requires
`engine/tests/testkit.luau` first (`test`, `eq` (deep), `near`, `truthy`, `errors(fn, substring?)`,
`guard(value)`, `done()`). Feature tests drive a game through `plunge.headless` and assert on
`run:snapshot()` and `run:frame()`.

The testkit loads the kernel and replaces the builtins the bundle lacks (`setmetatable`, `rawget`,
`print`, `os`, `debug`, … ) with erroring stubs in the environment of every engine module it can reach
(each module has its own environment in the `luau` CLI; reachable = the kernel modules, their tables,
and every registered feature's hooks and methods). Engine code using them then fails under test as it
does in Tern. `testkit.guard(value)` extends this to a game's modules; `tools/test.py` checks sources
for the names as well.
