# Scenes (feature 8)

Menu, level, game over: switchable states with enter and exit.

## API

```luau
local level = game:scene("level")   -- a definition; add methods and fields to it
function level:enter(params) end    -- a fresh instance entered (self starts empty)
function level:exit() end
function level:step(dt) end         -- each fixed step while this scene is on top
function level:hud(hud) end         -- each frame: hud:text(key, text, { at = "top-left" })
function level:resume() end         -- optional: the scene above was popped
function level:receive(msg) end     -- optional: host messages
level.layers = { "bg", "world" }    -- optional: this scene's layers (default config.layers)
level.clear = "#000"                -- optional: background colour

game:go(name, params?)     -- switch at the next step boundary
game:push(name, params?)   -- enter a scene on top (pause menu)
game:pop()                 -- leave the top scene
game:current()             -- the top scene instance
```

- The first step enters `config.start`, or the first scene defined.
- `go` takes effect at the start of the next step: every scene on the stack exits (top first), a fresh
  instance of the new scene is created and its `enter(params)` runs, then it steps in that same step.
  Calling `go`/`push`/`pop` more than once before the boundary keeps only the last request.
- Each entry is a new instance: fields set on `self` start empty, entities are new. The definition's
  methods and fields (`layers`, `clear`, …) are copied onto the instance at entry.
- Methods are plain fields of the instance, so a field stored under a method's name (`self.count = 0`,
  `self.menu = self:menu(…)`) replaces that method on this instance: `self:count(…)` no longer works
  there. The field is the scene's own data (in snapshots, and back after `game:restore`).
- Typed methods: `function level.step(self: plunge.Scene, dt: number)` gives `self` the Scene type
  (the `:` form leaves `self` untyped under the new solver).
- Kernel fields on an instance: `name`, `game`, `input`, `rng`, `params`, `ticks` (steps run while on
  top), plus game services (`self.audio`, …) and per-scene services from features (`self.camera`, …).
- Only the top scene steps; all scenes on the stack draw and add HUD nodes, bottom first.
- `params.fade` (seconds) is recorded in `game.transition = { op, from, to, tick, fade }` for adapters and
  features; `params` also reaches `enter`.
- An unknown scene name errors and lists the defined scenes.

## Example

```luau
local title = game:scene("title")
function title:step()
	if self.input:pressed("jump") then
		game:go("level", { fade = 0.3 })
	end
end
function title:hud(hud)
	hud:text("title", "Press Space", { at = "center" })
end

local pause = game:scene("pause")
function pause:step()
	if self.input:pressed("menu") then
		game:pop()
	end
end
```

## Testing headless

```luau
local run = plunge.headless(game)
run:steps(1)                        -- enters the start scene
run:tap("jump"):steps(1)
assert(run:scene().name == "level")
print(run:snapshot().stack, run:snapshot().state)
```

`engine/tests/scene.test.luau` checks enter/exit order, last-wins switching, fresh state, the stack and
stacked drawing.
