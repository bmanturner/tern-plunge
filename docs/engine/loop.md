# Game loop (feature 1)

A fixed-timestep loop, separate from drawing. The simulation never sees real time: every step advances
by exactly `1/tick` seconds, and `dt` passed to scenes is always `game.dt`. Real time only decides *how
many* steps run.

## API

```luau
local game = plunge.game({ tick = 60, maxCatchUp = 5 })
game:advance(ms) -> number   -- real elapsed ms since the last call; returns steps run
game:step()                  -- one step, also while paused (single-step for debugging)
game:pause()  game:resume()  game.paused
game:setFocus(focused)  game.autoPaused   -- pause on focus loss (the Tern adapter calls it)
game.tick                    -- steps run so far
game.steps                   -- steps run by the last advance
game.alpha                   -- leftover fraction of a step (0..1), for interpolating drawing
game.clock.droppedMs         -- real time thrown away by the catch-up limit (total)
game.clock.droppedSteps      -- whole steps thrown away (total)
game.clock.behind            -- advances that dropped time
```

- `advance` accumulates real time in units of ms × tick (one step = 1000 units), so callbacks at 40, 60
  or 120 per second over the same real time run the same number of steps.
- At most `maxCatchUp` steps run per `advance`; the excess is dropped and counted, so a long stall does
  not freeze the game in catch-up.
- `advance(0)`, negative and NaN ms do nothing; more than 60 s at once is clamped (counted as dropped).
- While paused, `advance` runs nothing and discards the time; `resume` forgets leftover time so the
  pause does not replay as a burst. `step()` works regardless.
- `frame()` never steps; call it after `advance`. `frame().debug` carries `tick`, `steps`, `alpha`,
  `paused` and `droppedMs`.
- When the pane loses focus the game pauses (`game.autoPaused`) and resumes when focus returns; a pause
  the game made itself survives that. `plunge.game({ pauseOnBlur = false })` turns it off. Details:
  [core](core.md#pause-on-focus-loss).

## Example (adapter side)

```luau
local last = nil
local function onClock(nowMs: number)
	if last then
		game:advance(nowMs - last)
	end
	last = nowMs
	draw(game:frame())
end
```

## Testing headless

`engine/tests/clock.test.luau` feeds `advance` at 40, 60 and 120 callbacks a second for 10 s and checks
600 steps each, plus catch-up, clamping, alpha and pause/step. Games use `plunge.headless(game)`, whose
`run:steps(n)` calls `game:step()` directly, so tests are exact and fast. `run:blur()` releases held
input and auto-pauses as a focus loss in Tern does, `run:focus()` ends the auto-pause
(`engine/tests/focuspause.test.luau`).
