# Input (feature 5)

Named actions over keys, pointer buttons and gamepad buttons, with pressed / held / released per step.

## Bindings

```luau
actions = {
	left = { "ArrowLeft", "a", "pad:left" },
	jump = { " ", "pad:a" },           -- " " is Space
	fire = { "pointer:primary" },
}
```

- Keys use DOM key names. Single characters are lowercased (events too), so Shift does not strand a key.
- Pointer buttons: `pointer:primary`, `pointer:middle`, `pointer:secondary`.
- Gamepad buttons: `pad:<button>` (any pad) or `pad<n>:<button>` (pad n).

## API (`self.input` in scenes, `game.controls` on the game)

```luau
input:pressed(action)  input:held(action)  input:released(action)
input:axis(negative, positive) -> -1 | 0 | 1
input.pointer.x, input.pointer.y           -- virtual pixels
input:pointerPressed(button?)  input:pointerHeld(button?)  input:pointerReleased(button?)  -- "primary" default
input.wheel.dx, input.wheel.dy             -- this step's wheel total
input:padaxis(axis, pad?) -> number        -- last reported value, 0 if none
input:keyPressed(binding)  input:keyHeld(binding)  input:keyReleased(binding)  -- raw, no action needed
input:bind(action, { … })  input:unbind(action)  input:bindingsOf(action)  input:actions()
input.applied                              -- the events applied at the start of this step
input:snapshot() -> { held, down, pointer, axes }   -- plain data (axes: { ["pad1:leftx"] = v })
input:reset()                              -- forget held sources, queue, edges, pointer, axes (bindings kept)
input:restore(snapshot)                    -- back to a snapshot's held sources, pointer and axes, no edges
```

- Events reach the game through `game:input(ev)` between steps and are applied in order at the start of
  the next step. A press and a release that arrive before the same step both register: `pressed` and
  `released` are true in that step, `held` is false.
- `held` is the state after this step's events. An action bound to several keys is pressed when the
  first goes down and released when the last comes up.
- A repeated keydown without a keyup is not a new press.
- `{ type = "blur" }` releases everything (with released edges).
- Rebinding takes effect at once; keys already down count for the new binding, without an edge.
- An unknown action name errors and lists the defined actions.
- `input.applied` lists the events applied in the current step. Recordings ([replay](replay.md)) take
  the events where they enter, at `game:input`/`game:receive`, and feed them back the same way.
- `game:restart` calls `reset`; `game:restore` calls `restore` (queued events that were not applied yet
  are not part of a snapshot).

Events: `keydown`/`keyup` (`key`), `pointerdown`/`pointermove`/`pointerup` (`x`, `y`, `button`),
`wheel` (`dx`, `dy`), `pad` (`pad`, `button`, `down`), `padaxis` (`pad`, `axis`, `value`), `blur`.
Host messages `{ kind = "pad", … }` given to `game:receive` become `pad`/`padaxis` events.

## Example

```luau
function level:step(dt: number)
	local input = self.input
	self.hero.x += input:axis("left", "right") * 90 * dt
	if input:pressed("jump") then
		self.hero.vy = -260
	end
	if input:released("jump") and self.hero.vy < 0 then
		self.hero.vy *= 0.4
	end
end
```

## Testing headless

```luau
local run = plunge.headless(game)
run:press("right"):steps(10)         -- an action (its first binding) or a raw key name
run:tap("jump")                      -- press, one step, release (applies on the next step)
run:pointer(100, 50, true):steps(1)  -- move, then press the primary button
run:release("right"):steps(1)
run:blur()                           -- the pane loses focus: held input released, game auto-paused
run:focus()                          -- focus back: the auto-pause ends (see core.md)
```

`engine/tests/input.test.luau` covers edges inside one step, repeat, blur, pointer, pads and rebinding.
