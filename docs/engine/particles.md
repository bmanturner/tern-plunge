# Particles (feature 13)

Short-lived bits of colour or atlas frames: dust when the hero lands, sparks from a torch, a burst of coins.
Every scene instance gets `self.particles`, a service holding that scene's particles. Effects are named
definitions; `burst` spawns a handful at once, `emitter` keeps spawning at a rate. Particles are pure
simulation (fixed steps, the game's seeded randomness) and draw as `ui.canvas` items into a layer.

```luau
local plunge = require("../engine/src/plunge")

local game = plunge.game({
	layers = { "world", "fx" },
	particles = {
		dust = {
			count = 8, life = { 0.2, 0.5 }, speed = { 10, 40 }, angle = { 200, 340 },
			gravity = 200, drag = 0.9, size = { 1, 3 }, colors = { "#c8b89a", "#a08f70" }, layer = "fx",
		},
		spark = { sprite = "fx/spark", life = 0.4, speed = { 20, 60 }, fade = "shrink", layer = "fx" },
		smoke = { life = 1.5, speed = { 4, 10 }, angle = { 250, 290 }, size = { 2, 4 }, color = "#808080" },
	},
})

local level = game:scene("level")

function level.enter(self: plunge.Scene)
	self.hero = self:spawn("hero", { x = 40, y = 100, sprite = "hero/idle" })
	self.torch = self:spawn("torch", { x = 120, y = 80, sprite = "items/torch" })
	self.flame = self.particles:emitter("spark", { follow = self.torch, y = -6, rate = 15 })
end

function level.step(self: plunge.Scene, dt: number)
	if self.input:pressed("jump") then
		self.particles:burst("dust", self.hero.x, self.hero.y + 7, { count = 8 })
	end
end
```

## Definitions

`config.particles = { name = def }` defines effects for every scene; a scene definition's own
`particles = { name = def }` field adds or replaces effects for that scene; `self.particles:define(name, def)`
does it at run time. A range is a number or `{lo, hi}` (uniform per particle).

| Field | Default | Meaning |
| --- | --- | --- |
| `count` | `1` | particles per `burst` |
| `life` | `1` | seconds (range); a particle lives `round(life · tick)` steps, at least 1 |
| `speed` | `0` | px/s (range) |
| `angle` | `{0, 360}` | degrees (range); 0 = right, 90 = down, 270 = up (screen coordinates) |
| `gravity` | `0` | px/s² added to the downward velocity |
| `drag` | `1` | fraction of the velocity kept after one second (0..1; 1 = no drag) |
| `size` | `2` | side in px of a `rect`, diameter of a `circle` (range) |
| `scale` | `1` | scale of a `sprite` frame (range) |
| `colors` / `color` | `"#ffffff"` | fill of rects and circles, one picked per particle |
| `shape` | `"rect"` | `"rect"`, `"circle"` or `"sprite"` (setting `sprite` implies `"sprite"`) |
| `sprite` | — | `"atlas/frame"`: a frame by the sprites' rules (named frame, grid index, or a number) |
| `fade` | `"shrink"` | `"shrink"` (size falls linearly to 0 over the life), `"alpha"` (opacity falls instead), `"both"` or `"none"` |
| `layer` | scene default | the draw layer (`"world"` if listed, else the first); must be one of the scene's layers |

Unknown keys, bad ranges and unknown shapes or layers are errors naming the effect.

**Alpha fades.** The canvas has no opacity or blend modes, but 8-digit hex inks (`#rrggbbaa`) blend (measured
headless). An alpha fade draws a rect or circle with its colour plus an alpha byte: each colour gets a ramp
of 32 levels (`#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`; a colour's own alpha scales the ramp), built once,
so a frame only looks an ink up. A particle with a share `f` of its life left uses level `ceil(32·f)`:
`#ff0000` shows as `#ff0000ff` at birth and `#ff000080` at half life. Alpha fades need `#hex` colours (not
theme tokens or `currentColor`; `rgb()` inks fault the instance), and sprite particles can only shrink
(canvas images have no alpha); both are errors.

## API (`self.particles`)

```luau
particles:define(name, def) -> particles               -- add or replace an effect
particles:burst(name, x, y, opts?) -> number            -- spawn `count` particles at world (x, y)
particles:emitter(name, opts) -> Emitter                -- keep spawning (below)
particles:clear()                                       -- remove every particle, stop every emitter
particles:count(name?) -> number                        -- live particles (of one effect or all)
particles.cap                                           -- the most live particles (read only)
```

`opts` of `burst` may override any definition field for that burst (`count`, `angle`, `speed`, `color`,
`sprite`, `layer`, …).

`emitter(name, { x, y, rate, follow?, duration?, …overrides })` spawns `rate` particles per second, one at
a time, at world (x, y), or with `follow = entity` at the entity's world position offset by (x, y). The rate
is counted exactly in whole steps (10 per second at 60 steps/s is one particle every 6 steps). It stops after
`duration` seconds when given, when the followed entity is removed, on `clear()`, or on `emitter:stop()`. The
handle is a plain table: `x`, `y`, `rate` and `follow` may be changed while it runs; `alive` turns false
once it stopped.

## Timing, cap and randomness

- Particles age and move in the `prestep` hook (order 60): a particle born during a step (or between steps)
  is drawn where it was born, then moves each following step (gravity, then drag, then position, semi-implicit
  Euler) and is removed in the `life`-th step after its birth.
- Emitters run in the `poststep` hook (order 60), after the scene's step and physics, so a followed entity's
  move this step counts.
- Only the top scene's particles move; scenes below a pushed scene keep theirs frozen (still drawn).
- Each scene holds at most `cap` particles: `config.particleCap` or the scene definition's `particleCap`,
  default 1,500. A spawn past the cap replaces the oldest particle.
- Randomness comes from `game.rng:fork("particles")` taken when the scene is entered: the same seed gives the
  same particles, and particles never change the game's own random sequence.

## Drawing

Each particle appends one item to its layer, oldest first (newer on top), in world coordinates (the camera
moves the layer as usual):

- `rect`: `{ "rect", x - s/2, y - s/2, s, s, fill = colour }` (with an alpha fade, `fill = "#rrggbbaa"`);
  `circle`: the same with `radius = s/2`.
- `sprite`: like sprites, a clip around the offset sheet, centred and snapped to whole pixels:
  `{ "clip", x, y, w, h, { { "image", x - fx, y - fy, imageWidth, imageHeight, token } } }`; a scale other
  than 1 (from `scale` or shrinking) wraps it in `{ "transform", { s, 0, 0, s, x, y }, { clip } }`.

Particles outside `self.camera:view()` (or outside the screen, on the camera's screen layers) are skipped.
Particles live in a ring of preallocated slots (struct of arrays) and every slot keeps its own item tables,
so steady bursts and emitters allocate no tables per step or per frame.

## Snapshot

`snapshot.features.particles` holds the top scene's particles: `{ count = 11, live = { dust = 8, spark = 3 },
emitters = 1, scenes = { … } }` (live particles per effect and the running emitters). `scenes` lists every
scene on the stack, bottom first, as the data `game:restore` needs: each particle's fields (oldest first),
the emitters (`id`, `name`, `x`, `y`, `rate`, `follow` as an entity id, `duration`, progress, overrides), the
particle rng state and the effects added with `define()`.

## Restart and restore

- `game:restart()` discards the scenes and their services, so the next scene starts with no particles, no
  emitters and a fresh `game.rng:fork("particles")`.
- `game:restore(snapshot)` rebuilds each scene's particles, emitters (re-linking `follow` by entity id), its
  `define()`d effects and the particle rng, so both games then step identically. An emitter handle kept in
  a scene field (`self.trail = self.particles:emitter(…)`) is swapped for the live handle; handles kept
  elsewhere come back as plain copies. Each emitter handle has an `id`, unique in its scene.

## Testing headless

```luau
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/particles")

local game = plunge.game({ particles = { dot = { count = 8, life = 0.5, color = "#ff0000" } } })
game:scene("level")
local run = plunge.headless(game, { seed = 7 })
run:steps(1)
run:scene().particles:burst("dot", 100, 50)
t.eq(run:snapshot().features.particles.live, { dot = 8 })
run:steps(30) -- life 0.5 s at 60 steps/s: gone after exactly 30 steps
t.eq(run:snapshot().features.particles.count, 0)
```

Tests: `luau engine/tests/particles.test.luau`.

## Tern side

Nothing special: particles are canvas items in their layer of the Frame, so the adapter scales and splits
them with the rest of the layer (keep a scene's live particles well under the 4,096 items per canvas call;
the default cap is 1,500). Sprite particles need their sheet declared as an image of the UI entry, like any
atlas.
