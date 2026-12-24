# Tweens and timers (feature 12)

`engine/src/tween.luau` (feature `"tweens"`, order 20). Tweens move numeric fields of any table (an
entity, the camera, a HUD state table) towards target values with an easing curve; timers call functions
later or repeatedly. Everything counts whole fixed steps, so a run is the same every time.

## Services

| Service | Lives | Clock |
| --- | --- | --- |
| `scene.tweens`, `scene.timers` | one pair per scene instance; cleared when the scene exits | the scene's `ticks` (steps it has run) |
| `game.tweens`, `game.timers` | the whole game (registered with `game:service`) | `game.tick` |

Inside a scene, `self.tweens` / `self.timers` are the scene's own; use `self.game.tweens` /
`self.game.timers` for things that must outlive the scene (a HUD fade across a level switch, a music
cue). Only the top scene steps, so the tweens and timers of a scene under a pushed one (a pause menu)
freeze with it; game-level ones keep running whenever any scene steps.

## Durations

Every duration (tween length, delay, timer delay and period) is either **seconds** (a number) or
**`{ ticks = n }`** (a whole number of steps). Seconds become ticks at the game's rate, rounded half up:
at `tick = 60`, `0.5` → 30 and `0.025` → 2; at `tick = 30`, `1/60` → 1 and `0.01` → 0.
`tweens:ticks(d)` / `timers:ticks(d)` return the conversion.

## Tweens

```luau
local h = self.tweens:to(target, duration, { x = 100, y = 50 }, {
	ease = "outQuad",       -- a name below or a function (0..1 -> 0..1); default "linear"
	delay = 0.25,           -- before it starts; fields are untouched until then
	loop = 3,               -- plays in total (default 1); true = forever
	yoyo = true,            -- each play goes there and back (twice the duration)
	onDone = function(h) end, -- after the last play, with the final values set
})
h.done        -- true once finished, cancelled or stopped
h.cancelled   -- true if it ended before finishing
h.target
h:cancel()    -- fields stay where they are; onDone does not run
self.tweens:cancelAll(target)  -- every running tween on target (all of them with nil); returns how many
self.tweens:count(target?)     -- running tweens
self.tweens.eases              -- the easing functions by name
```

- Fields must already be numbers. Start values are read when the tween starts (after its delay).
- Endpoints are exact: the first step of a play sets the start values, the finishing step sets `props`
  exactly (or the start values for a yoyo).
- A looping tween without yoyo jumps back to the start values at each new play.
- Two tweens on the same field both run; the one created later wins each step. Call
  `cancelAll(target)` first to replace a running tween.
- A tween whose target is an entity that has been removed stops quietly (`done`, `cancelled`, no
  `onDone`).

Eases: `linear`, and `in`/`out`/`inOut` versions of `Quad`, `Cubic`, `Quart`, `Quint`, `Sine`, `Expo`,
`Circ`, `Back`, `Elastic`, `Bounce` (`inQuad`, `outQuad`, `inOutQuad`, …, `outBounce`, `inOutBounce`).
An unknown name is an error that lists them all.

### Sequences

```luau
local seq = self.tweens:sequence({
	{ door, 0.5, { y = 40 }, { ease = "inOutSine" } },   -- { target, duration, props, opts? }
	0.25,                                                  -- a wait (seconds or { ticks = n })
	function() self.sfx("open") end,                       -- called when reached
	{ hero, 1, { x = 200 } },
}, { onDone = function(seq) end })
seq.done  seq.cancelled  seq:cancel()
```

Each step starts in the step where the previous one finished, so there is no gap. Cancelling the current
tween (or its entity being removed) stops the whole sequence.

## Timers

```luau
local h = self.timers:after(1.5, function(h) end)          -- once
local b = self.timers:every(0.5, function(h)                -- repeatedly, first one period from now
	blink = not blink
	return nil                                               -- return false to stop
end, { count = 6 })                                         -- optional limit
h.done  h.cancelled  h.fired  h:cancel()
self.timers:cancel(h)        -- nil is ignored
self.timers:cancelAll()      -- returns how many
self.timers:count()
```

Delays and periods are at least one tick: `after(0, fn)` runs in the next step.

## Timing

Both advance in the **`prestep`** hook, in this order: game timers, scene timers, game tweens, scene
tweens; each list in creation order. So the scene's `step(dt)` and every later feature (collision at 50,
camera at 90) see this step's tweened values and whatever timer callbacks did, and a moving platform
driven by a tween is collided against where it is drawn.

With `T` the clock value when it is made (in `enter`, during step `T`, or between steps `T-1` and `T`):

- a timer with delay `n` is due at `T + max(n, 1)` and runs in that step exactly once; an `every` timer
  then runs every `period` steps;
- a tween with delay `D` and duration `d` sets its fields in step `N >= T + D` to
  `from + (to - from) * ease((N - T - D) / d)` and finishes in step `T + D + d`.

A tween made in `enter` therefore shows its start values in the scene's first step (step 0) and its end
values in step `d`. Tweens started inside the pass (from `onDone`, a sequence, a timer) are processed in
the same pass at progress 0, so chains have no gap.

## Snapshot

`snapshot.features.tweens`, plain data without functions:

```luau
{
	game = { tweens = { … }, timers = { … } },
	scenes = { { scene = "level", tweens = { … }, timers = { … } } },  -- the stack, bottom first
}
-- a tween: { target = entityId?, to = { x = 100 }, from = { x = 0 }, ease = "outQuad",
--            duration = ticks, start = tick, started = bool, plays = n | forever = true,
--            yoyo = true?, callback = true?, remaining = ticks }
--   start: the clock tick its first play begins (after the delay); from: the start values (read again
--   when it starts); callback: it has an onDone or belongs to a sequence;
--   remaining: ticks until it finishes (for forever, until the end of the current play)
-- a timer: { remaining = ticks, every = period?, left = callsLeft? }
```

## Restart and restore

`game:restart()` clears the game-level tweens and timers (the scenes' own go with their exits), so a new
run starts with none; handles report `done` and `cancelled`.

`game:restore(snapshot)` is best effort, because tweens and timers hold functions a snapshot cannot:

- **Brought back exactly:** tweens on an entity, with a named ease and no `onDone` and not part of a
  sequence (bobbing, pulsing, platforms on a loop), in their saved order and phase, game-level and per
  scene.
- **Dropped:** every timer, tweens with `onDone` or in a sequence, tweens on non-entity tables (the camera,
  HUD state) and custom-ease tweens. Re-create them in the scene's `restored(state)`, which runs after the
  feature's restore.
- Handles stored in scene fields come back as plain copies, not live handles; make new ones in
  `restored`.

## Example

```luau
function level.enter(self)
	self.banner = { alpha = 0 }
	self.game.tweens:to(self.banner, 0.3, { alpha = 1 }, { ease = "outQuad" })
	self.timers:every(1, function()
		self.timeLeft -= 1
	end, { count = 60 })
end

function level.step(self, dt)
	if self.input:pressed("jump") then
		self.tweens:cancelAll(self.hero)
		self.tweens:to(self.hero, 0.2, { sy = 1.2 }, { ease = "outBack", yoyo = true })
	end
end
```

## Testing headless

`engine/tests/tween.test.luau` (run `luau engine/tests/tween.test.luau` from the repo root) requires
`engine/src/tween.luau` and drives games step by step: exact values at known steps for linear and
several eases, exact endpoints for every ease, delay, yoyo and loop counts, cancel and `cancelAll`,
`onDone` order, timers (`after`, `every`, `count`, creation order), scene exit clearing scene services,
removed-entity tweens, sequences, the snapshot, restart clearing, restore (identical snapshots before
and after stepping; dropped timers re-created in `restored`) and seconds→ticks rounding at 60 and 30
ticks per second.
Game tests do the same with `plunge.headless(game)`: `run:steps(n)` runs exact steps, so a tween made in
`enter` with `{ ticks = 10 }` is finished after `run:steps(11)`.
