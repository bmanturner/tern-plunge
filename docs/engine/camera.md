# Camera and viewport (feature 4)

Scroll, zoom, follow, shake and parallax. Every scene instance gets its own `self.camera`. Entities and
features draw in world coordinates; at the end of each frame the camera turns each world layer into
screen (virtual pixel) coordinates with one canvas `transform` item.

## API (`self.camera` in scenes)

```luau
camera.x, camera.y                 -- world point at the view centre (fractional; default w/2, h/2)
camera.zoom                        -- default 1; set it directly
camera:follow(entity, { lerp = 0.15, deadzone = { 32, 24 }, offset = { 0, -16 }, snap = true })
camera:unfollow()
camera:moveTo(x, y)                -- centre on a world point now
camera:clampTo(x, y, w, h)         -- keep the view inside a world rect (e.g. the map); clampTo() removes it
camera:shake(amplitude, ticks)     -- up to `amplitude` virtual px, fading out over `ticks` steps
camera:parallax(layer, fx, fy?)    -- per-layer scroll factor (fy defaults to fx)
camera:view() -> x, y, w, h        -- the world rect on screen, for culling
camera:toWorld(sx, sy) -> wx, wy   -- virtual px → world
camera:toScreen(wx, wy) -> sx, sy  -- world → virtual px
camera.screen[layer] = true        -- make a layer screen-space at run time
scene:pointerWorld() -> wx, wy     -- the pointer in world coordinates
```

The methods return the camera, so calls chain.

- **Follow** runs once per step after the scene's `step` (a `poststep` hook, order 90), so it sees this
  step's movement. Each step the camera closes `lerp` of the gap to the target's world position plus
  `offset` (`lerp = 1`, the default, sticks to it). Within 0.01 px it lands exactly, so a still target
  gives a still camera. With a `deadzone = { w, h }` (world px, centred on the view) the target moves
  freely inside the box and the camera only follows by what it leaves the box. `follow` jumps to the
  target at once unless `snap = false`. A removed target is dropped; the camera stays where it was.
- **Bounds** (`clampTo`) are applied after following, every step, and at once by `moveTo`/`clampTo`.
  A map narrower or shorter than the view is centred on that axis. Changing `zoom` changes the view
  size; the clamp catches up at the next step.
- **Shake** offsets come from the game RNG (`game.rng`), so a seeded run shakes the same way every
  time; they never move `camera.x/y`. A weaker shake does not cut a stronger one short.
- **Snapping.** `x`/`y` stay fractional; only the drawn translation is rounded to whole virtual pixels
  (no shimmer when a lerping camera crawls). `view`, `toWorld`, `toScreen` and `pointerWorld` use the
  drawn (snapped and shaken) transform, so they match what is on screen.
- **Zoom.** Whole numbers keep pixel art crisp; fractional zoom works but samples art unevenly (soft or
  uneven pixels). The view shrinks to `w/zoom × h/zoom` around the centre.

## Layers

In the `frame` hook (after every draw and HUD hook) each world layer's `items` becomes exactly one item:

```luau
{ "transform", { zoom, 0, 0, zoom, w/2 - x*zoom, h/2 - y*zoom }, <the layer's original items> }
```

When that matrix is the identity (zoom 1, camera at home, no shake; or a parallax factor that cancels
the scroll at zoom 1) the layer is left as drawn: no wrapper and no extra nesting level. A game that never
touches its camera gets exactly the kernel's layers.

The original list is not copied, and the wrapper item and its matrix table are reused every frame (the
layer's outer list alternates between two tables the kernel refills; nothing new is made after a
layer's first frame). Adapters splitting a big layer split the inner list and wrap each chunk in the same
matrix. The wrapper is one level of canvas nesting (Tern allows 8).

- **Screen layers** are left alone: `ui` and `hud` by default. Set the list with
  `camera = { screenLayers = { "ui", "fx_screen" } }` in the game config or on a scene definition.
- **Parallax** factor `f`: the layer is drawn as if the camera stood at `home + (camera − home)·f`, where
  home is the view centre `(w/2, h/2)`. So `1` moves with the world, `0.5` half as fast, `0` is fixed to
  the screen (still zoomed around the centre and shaken). Every layer lines up while the camera is at
  home, so a backdrop drawn at `0..w` starts in place.
- **Stacked scenes:** a layer uses the camera of the bottom-most scene on the stack that lists it. A pause
  menu pushed over a level keeps the level's world layer where it was, and its own new layers use its own
  (home) camera.
- Features drawing world items must add them in a `draw` hook (or an entity `draw`); a `frame` hook with
  order above 90 that appends to a world layer adds screen-space items next to the wrapper.

## Config

Game config `camera = { … }` sets the defaults; a scene definition's `camera = { … }` overrides them key
by key for that scene (the field is read at enter, then `self.camera` is the camera object).

| Key | Default | Meaning |
| --- | --- | --- |
| `zoom` | `1` | starting zoom |
| `screenLayers` | `{"ui", "hud"}` | layers the camera leaves in screen space |
| `parallax` | none | `{ bg = { 0.5, 0.5 } }`, as `camera:parallax` |
| `bounds` | none | `{ x, y, w, h }`, as `camera:clampTo` |

## Fitting the pane: adapter scale × camera zoom

The camera works in virtual pixels (`config.size`, e.g. 320×180). The Tern adapter fits that virtual
screen to the pane at a whole-number scale `S` (largest that fits, at least 1) with its own transform
around all layers. The two compose: a world pixel covers `S × zoom` device pixels. With a whole-number
zoom both factors are whole, and the camera's translation is whole virtual pixels, so every world pixel
lands on whole device pixels: crisp. The camera never sees the pane size; `toWorld`/`pointerWorld` take
virtual pixels, which is what the adapter's pointer events carry.

## Snapshot

`snapshot.features.camera = { x, y, zoom, target = entityId?, shake = ticksLeft, scenes = { … } }`: the top
scene's camera at a glance, and in `scenes` every camera on the stack (bottom first) in full: `x, y, zoom,
bounds, target, lerp, deadzone, offset, shaking, factors` (parallax) and `screen` (sorted screen-layer
names). The camera itself is not part of `snapshot.state`.

`game:restore(snapshot)` puts each scene's camera back from `scenes` (the follow target id becomes the
restored entity), so a restored game draws and steps exactly like the original, shake included (its
offsets come from the restored game RNG).

## Example

```luau
function level:enter()
	self.map = self:tilemap("level1")
	self.hero = self:spawn("hero", { x = 40, y = 120 })
	self.camera:follow(self.hero, { lerp = 0.15, deadzone = { 24, 16 } })
	self.camera:clampTo(0, 0, self.map.width * self.map.tileWidth, self.map.height * self.map.tileHeight)
	self.camera:parallax("bg", 0.3)
end

function level:step(dt: number)
	if self.hero.hit then
		self.camera:shake(3, 12)
	end
	if self.input:pointerPressed() then
		local wx, wy = self:pointerWorld()
		self:spawn("marker", { x = wx, y = wy })
	end
end
```

Culling in a feature's `draw` hook:

```luau
local vx, vy, vw, vh = 0, 0, scene.game.size[1], scene.game.size[2]
if scene.camera ~= nil then
	vx, vy, vw, vh = scene.camera:view()
end
```

## Testing headless

```luau
local run = plunge.headless(game, { seed = 7 })
run:press("right"):steps(30)
local cam = run:scene().camera
assert(cam.x > 160)
local layer = run:frame().layers[1]           -- { { "transform", matrix, items } }
print(run:snapshot().features.camera)         -- { x, y, zoom, target, shake }
```

`engine/tests/camera.test.luau` covers lerp convergence, deadzone, bounds (edges and small maps), view
at zoom 1 and 2, the screen/world round trip, seeded shake, world vs screen layers, parallax, stacked
scenes, wrapper reuse and the snapshot.
