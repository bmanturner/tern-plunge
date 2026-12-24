# Animation state machines (feature 19)

An entity spawned with `states` has one named state at a time; each state names a
[sprite](sprites.md) animation. `hero:state("run")` switches state and plays that animation from its
first frame; asking for the state the entity is already in changes nothing, so game code can call it
every step. States can lock until their animation has finished, move on by themselves (`next`), wait a
minimum time, run `enter`/`exit` functions, and switch through declarative `transitions`. Module:
`engine/src/animstates.luau` (feature `animstates`, hook order 28, before sprites at 30). It needs the
sprite and assets features.

## Spawning

```luau
self.hero = self:spawn("hero", {
	x = 40, y = 120,
	states = { idle = "hero/idle", run = "hero/run", jump = "hero/jump" }, -- name = "atlas/anim"
})
```

The extended form of a state is a table; the short form `"hero/run"` is `{ anim = "hero/run" }`.

```luau
states = {
	idle = { anim = "hero/idle" },
	attack = {
		anim = "hero/attack",  -- "atlas/anim", or the animation's name in the sprite's current atlas
		lock = true,           -- cannot be left until the animation has finished
		next = "idle",         -- goes there by itself once the animation has finished
		speed = 1.5,           -- animation speed (e.sprite.speed); default 1
		mode = "hold",         -- sprite mode override: "loop" | "hold" | "pingpong"
		min = 0.1,             -- seconds before the state can be left
		enter = function(e, from) end, -- from: the previous state (nil for the first)
		exit = function(e, to) end,
	},
},
stateName = "idle",            -- the first state; default "idle" (required when there is no idle)
transitions = {
	{ from = "*", to = "jump", when = function(e) return not e.body.grounded end, priority = 10 },
	{ from = { "idle", "run" }, to = "attack", when = function(e) return e.attacking end },
	{ from = "attack", to = "hurt", when = function(e) return e.hit end, force = true },
},
```

- A state with `lock` or `next` waits for its animation to finish, so it plays it once (`mode = "hold"`)
  even when the atlas loops it; any other `mode` there is an error.
- Without a `sprite` spawn field the first state's animation gives the entity its sprite at spawn (so it
  needs `"atlas/anim"`). With one, the sprite keeps its other settings (flip, tint, anchor) and the first
  state's animation replaces the spawn animation at the first step.
- The definition is checked at spawn: unknown fields, unknown state names in `next`, `to`, `from` and
  `stateName` are errors that list the states.

## Machines in the game config

A machine can live in the game config instead, by name. Entities of a kind with a machine get it
without a `states` field; `states = "name"` picks one by name. Config machines are compiled once per
game and, because the config comes from code, keep their functions across `game:restore` (hot reload,
replays from mid-game).

```luau
local game = plunge.game({
	machines = {
		hero = {                      -- every "hero" entity gets this machine
			states = { idle = "hero/idle", run = "hero/run", attack = { anim = "hero/attack", lock = true, next = "idle" } },
			transitions = { { from = "idle", to = "run", when = function(e) return e.vx ~= 0 end } },
			stateName = "idle",           -- optional first state (the spawn field `stateName` wins)
		},
	},
})
self:spawn("hero", { x = 40, y = 120 })
self:spawn("bat", { states = "hero" })  -- the same machine by name
```

## Entity methods and fields

```luau
hero:state(name, { restart = false, force = false }) -> boolean
hero:inState(name) -> boolean
hero.stateName    -- the current state
hero.stateTicks   -- steps spent in it
```

- `state(name)` with the current state does nothing (`restart = true` leaves and enters it again).
- A new state is entered only when the current one may be left: its `min` time is up and, if `lock`, its
  animation has finished (`e.sprite.finished`). `force = true` skips both checks (hurt, death).
- Returns whether the entity is in `name` afterwards (`false` when the lock or `min` kept it out).
- Entering runs, in order: the old state's `exit(e, to)` (fields still show the old state), then
  `stateName`/`stateTicks = 0`, the new animation (`e:play(anim, { restart = true, speed, mode })`),
  then the new state's `enter(e, from)`. Entering a state always starts its animation over, even when
  it shares the animation with the state before. Do not switch state from inside `exit`.
- The first state's `enter(e, nil)` runs at the first step (or the first `state` call), after every
  feature has set the entity up.

## Timing

Everything runs in fixed steps, in the `poststep` hook of the top scene (before sprites advance):

1. Transitions, when the entity has any: highest `priority` first (default 0), equal priorities in list
   order. One applies when its `from` matches (`"*"` or omitted = any state; a name; a list of names),
   its `to` is not the current state, the current state may be left (or the transition has
   `force = true`), and `when(e)` returns true. The first that applies wins; `when` is not called for
   transitions that cannot apply.
2. Else, if the state has `next`, its animation has finished and its `min` time is up: enter `next`.
3. `stateTicks += 1`.

So `stateTicks` counts the step that entered the state: entered by `hero:state` in a scene's step, or by
a transition, it is 1 after that step. `min = 0.1` at 60 steps/s is 6 steps: the state can be left in the
scene step where `stateTicks` has reached 6. Sprites set `finished` in their own poststep (order 30), so
a locked state opens, and `next` follows, the step after the animation's last frame has had its full
time. Transitions see the fields other features left at the end of the previous step (physics runs at
order 45, so `e.body.grounded` is one step old).

## Snapshot

`stateName` and `stateTicks` are plain entity fields, so `run:snapshot()` lists them with each
entity, next to the `states` and `transitions` spawn fields (their plain parts) or the machine name.
The compiled definition lives in the private `e._states`. `snapshot.features.animstates` lists, by id,
machines spawned between steps whose first state has not settled yet (`{ unsettled = { { id, played } } }`;
nil when there are none).

## Restore

`game:restore(snapshot)` runs the spawn hook again with each entity's saved fields. A spawn with
`stateTicks` resumes: `stateName` and `stateTicks` come back as saved, no animation is played and no
`enter` runs (the sprite comes back from its own saved fields), so `lock` (through
`e.sprite.finished`) and `min` hold exactly as before. The feature's `restore` hook then puts the
unsettled machines back.

Snapshots are plain data, so the functions of an **inline** spec (`enter`, `exit`, `when`) are not in
them: after a restore, an inline machine keeps its states, animations, `lock`, `next`, `speed`, `mode`
and `min`, but its `enter`/`exit` are gone and transitions without `when` are dropped. Put machines
with functions in the config `machines` (above) so they survive, or respawn those entities in the
scene's `restored` callback.

## Example

```luau
self.hero = self:spawn("hero", {
	x = 40, y = 120,
	body = { w = 10, h = 14, gravity = 900 },
	states = {
		idle = "hero/idle",
		run = "hero/run",
		jump = "hero/jump",
		attack = { anim = "hero/attack", lock = true, next = "idle" },
	},
})

function level.step(self: plunge.Scene, dt: number)
	local hero = self.hero
	if self.input:pressed("attack") then
		hero:state("attack")
	elseif not hero:inState("attack") then
		hero:state(if not hero.body.grounded then "jump" elseif hero.vx ~= 0 then "run" else "idle")
	end
end
```

## Testing headless

```luau
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/assets")
require("../src/sprite")
require("../src/animstates")

local game = plunge.game()
game.assets:add("atlas", "hero", heroAtlas) -- with idle, run and attack animations
game:scene("level")
local run = plunge.headless(game)
run:steps(1)
local hero = run:scene():spawn("hero", {
	states = { idle = "hero/idle", run = "hero/run", attack = { anim = "hero/attack", lock = true, next = "idle" } },
})
hero:state("attack")
t.eq(hero:state("run"), false)  -- locked
run:stepUntil(function() return hero.stateName == "idle" end)
t.eq(hero.sprite.anim, "idle")
```

Tests: `luau engine/tests/animstates.test.luau`.

## Tern side

Nothing of its own: states only call `e:play`, and the sprite feature draws the frames. The adapter
sees the result in `game:frame()` like any other sprite.
