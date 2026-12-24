# Determinism and replay (feature 15)

`engine/src/replay.luau` (feature `"replay"`, order 5) with kernel support in `game.luau`
(`game:restart`, the recording tap) and `plaindata.luau` (canonical JSON). A game is deterministic: the
simulation sees only fixed steps, all randomness comes from `game.rng` (features fork their own streams
with `rng:fork(name)`), and input reaches it only at step boundaries. So a seed plus everything that
came in from outside replays exactly. A recording is that: the seed, each input event and host message
with the step it arrived before, and state hashes to check a replay against.

## API

```luau
local rec = plunge.record(game, {     -- or game:record({ … })
	every = 60,        -- a checkpoint hash every n steps (1 = every step, 0 = only the final hash)
	seed = 7,          -- restart with this seed (default game.seed)
	from = "start",    -- "start": restart the game first (default); "here": record from the current state
})
rec.steps          -- steps recorded so far
rec.pending        -- true until it has started (see "From inside a step")
rec:data()         -- the recording as plain data (a fresh copy, JSON-safe); errors while pending
rec:stop()         -- stop recording (returns rec); while pending it cancels the start

local run = plunge.replay(game, data)   -- restart (or restore `start`), then re-apply every event
run:steps(n?)      -- replay n more steps (default 1); stops at the end of the recording
run:finish()       -- replay the rest
run:verify()       -- finish, then { ok = true, steps, tick, hash }
                   --          or { ok = false, steps, step, tick, expected, got }
run:stop()         -- give the game back now (while pending: cancel the start)
run.played  run.done  run.diverged  run.pending

plunge.hash(value) -> string    -- 16 hex digits; equal plain data gives equal hashes, in every VM
```

Recording data:

```luau
{
	format = "plunge-replay", version = 1,
	seed = 7, rate = 60, every = 60,
	steps = 300,                                   -- steps recorded
	events = {                                     -- in arrival order
		{ t = 0, input = { type = "keydown", key = "ArrowRight" } },
		{ t = 42, msg = { kind = "loaded", slot = "main", data = { … } } },
	},
	hashes = { "…", "…" },                         -- hashes[i]: after i * every steps
	final = "…",                                   -- after `steps` steps (and the events at t = steps)
	features = { … },                              -- snapshot.features right after the restart
	start = { … },                                 -- from = "here" only: the snapshot it started from
}
```

## From inside a step

Recordings and replays start between steps, since they begin with `game:restart` or `game:restore` (or a
snapshot). Asked for during a step (a scene's `enter`, `step`, a menu handler), `plunge.record` and
`plunge.replay` return at once with `pending = true` and start at the end of that step, after the
step's input has been applied and after the step's own end-of-step hook. So a recording started from a
level's `enter` includes a key that was pressed before the scene switch, and a scene can start a replay
from its step (the game restarts at the end of that step). While one is pending, asking for another
errors with "already recording or replaying"; `rec:data()` errors until the recording has started;
`stop()` cancels a pending start. `run:steps`/`finish`/`verify` step the game into a pending replay.

A `from = "here"` recording started between steps also keeps the input events queued but not yet
applied: they go into the recording as events at `t = 0`.

`from = "here"` replays start with `game:restore(start)`, so they share hot reload's limits
([hot reload](hot-reload.md)): closures in fields and feature state without a `restore` hook do not come
back, and the hashes then differ even where the kernel state matches. Prefer `from = "start"`.

`t` is the number of recorded steps that had run when the event arrived: an event with `t = 30` was
applied in step 31. Steps are counted by the recording, not by `game.tick`, so a game that restarts
itself mid-recording ("play again") still replays.

## What is recorded

Every `game:input(ev)` and `game:receive(msg)` made from outside a step (adapter key and pointer
events, gamepad messages, save data coming back, anything the host sends), in order. Calls made during a
step, or by hooks while a received message is handled, follow from the simulation or that message and
are not recorded (the replay makes them again). Not recorded: `game:restart`, `game:reseed`,
`game:restore`, `game:pause`/`resume` and changes made directly to game tables from outside; stop the
recording and start a new one around those.

## Replaying

`plunge.replay(game, data)` needs a game made from the same definitions (the same game module; a fresh
copy or the recorded game itself). It restarts the game with the recorded seed, gives each feature's
`restore` hook the `features` data recorded at the start (so save data and the like start as they did),
and feeds every event back before the step it originally preceded, from a hook at the end of each step.
So a replay also plays when something else runs the steps: `game:advance(ms)` in Tern shows it live.

While a replay runs, input and messages from anywhere else are ignored (a load reply the replayed game
triggers arrives from the recording instead). After the last recorded step the game is live again.

## Hashes and divergence

A checkpoint hash is `plunge.hash` of `game:snapshot()` without `clock` (real-time stats). Hashing
encodes the snapshot as canonical JSON (`plaindata.json`: sorted keys, numbers in their shortest exact
form) and hashes the bytes (two 32-bit lanes on `bit32`, exact in doubles), so it is identical under the
`luau` CLI and in the Tern UI bundle.

`run:verify()` reports the first difference: `step` is the number of replayed steps when it showed (a
checkpoint or the end), `tick` is `game.tick` then. With `every = 1` that is the exact step; with
`every = 60` the divergence happened in the 60 steps before. Common causes: a different seed, an event
edited or dropped, randomness that bypasses `game.rng` (`math.random`), iteration over a map whose order
matters, a feature with game-level state that neither restarts nor restores (its snapshot differs).

Cost: one snapshot, encode and hash per checkpoint; `every = 60` is about once a second.

## For feature authors

- Use `game.rng:fork("name")` for your own random stream, and re-fork it in a `restart` hook.
- Keep real-time statistics out of your `snapshot` data, or replays report divergence.
- Game-level state that survives a restart on purpose (save data, volumes) goes in `snapshot` and comes
  back in a `restore` hook: replays restore it to what it was when the recording started.

## Example

```luau
local plunge = require("../engine/src/plunge")
local game = require("../games/hello/main")

local run = plunge.headless(game, { seed = 7 })
local rec = plunge.record(game, { every = 1 })
run:press("right"):steps(30):release("right"):steps(10)
local data = rec:stop():data()

local result = plunge.replay(game, data):verify()
assert(result.ok, `diverged at step {result.step}`)
```

## Testing headless

`engine/tests/replay.test.luau` (run `luau engine/tests/replay.test.luau` from the repo root) records a
game with seeded randomness, movement, tweens, pointer input and host messages, replays it on a fresh
game and on the same one (identical final snapshot, every checkpoint equal), and checks that a different
seed and a dropped key press are reported at the exact step. It also covers `game:restart` and the
canonical JSON and hash.

## Tern side

Nothing is needed for determinism: the adapter already feeds input and host messages through
`game:input`/`game:receive` between steps. A debug control can start `game:record()`, send
`rec:data()` to the host half for storage (`tern.kv` or a file), and replay it later with
`plunge.replay` while the adapter keeps advancing the game. Agents replay files with
`python3 tools/play.py <game> "replay <file>; verify"` ([agents](agents.md)).
