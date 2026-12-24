# Perspective planes (feature 23, 2.5D)

"Mode 7" floors and ceilings, depth-scaled billboards and side-view parallax strips, made of plain
canvas items: no meshes, no CSS 3D. Module: `engine/src/planes.luau` (feature `planes`, hook order 65).
Every scene instance gets `scene.planes`.

```luau
function level.enter(self: plunge.Scene)
	self.ground = self.planes:floor({ image = "floor", w = 512, h = 512, horizon = 60, height = 32,
		fov = 1, bands = 60, layer = "floor", sky = "#1a1c2c", fill = "#1a1c2c" })
	self.ground:view(256, 480, 0)
	self:spawn("tree", { x = 200, y = 300, sprite = "props/tree", billboard = true })
end

function level.step(self: plunge.Scene, dt: number)
	self.ground:turn(self.input:axis("left", "right") * 2 * dt)
	self.ground:move(self.input:axis("down", "up") * 80 * dt)
end
```

## How it draws (and why canvas, not CSS 3D)

The texture is one declared PNG, lying on the plane with its top-left corner at the world origin,
one texel per world unit (render a map to an image at build time, or use a small tile with `wrap`). The
screen rows on the plane's side of the horizon are cut into `bands` horizontal bands of whole pixels.
Each band is **one clip** around **one transform** holding the texture image: the transform's matrix is
the exact perspective mapping of the band's middle row (scale `F/z` across, `height·F/z²` in depth, the
camera's rotation in the matrix's rotation terms, its position in the offset), so the image is right on
that row and an affine approximation of it a few rows above and below. More bands look smoother; one
band per screen row is the most there can be (`bands` is capped at the row count).

The other option was CSS 3D on a layer's canvas node. Tern's CSS does support it (`tern docs styles/css`,
Transforms: `rotateX()`, `perspective`, `matrix3d()`; `var()` works in any value), but:

- scaling a canvas with a CSS `transform` blurs its pixels (measured in the spikes, `longshot/brief.md`
  ground facts); a canvas `transform` item keeps them crisp;
- per-frame values could only reach CSS through custom properties set by the adapter; the Frame has
  `layer.class` and no per-layer property channel, so the camera's x, y and angle would need a new seam;
- billboards must sit exactly where the floor shows their spot; with CSS doing the projection, Luau
  would have to reproduce the browser's 3D math, and headless tests could not check the result;
- one tilted node would have to be large enough to reach the horizon.

So planes are canvas-only: the whole effect is in `game:frame()`, deterministic and tested headless.

## Floors and ceilings

```luau
local plane = scene.planes:floor(opts)     -- the texture below the horizon
local plane = scene.planes:ceiling(opts)   -- the texture above the horizon, seen from below
```

| Option | Default | Meaning |
| --- | --- | --- |
| `image` | required | the PNG's token (its file stem, declared in the package) |
| `w`, `h` | the image's size | texture size in texels (from `assets:get("image", image)` when not given) |
| `layer` | `"floor"` / `"ceiling"` | the layer drawn into (a name the scene has) |
| `name` | the layer | name for `planes:get`, `remove` and `billboard = "<name>"` |
| `screen` | the whole view | `{ x, y, w, h }` in virtual px: the rectangle the plane fills |
| `horizon` | a third (floor) / two thirds (ceiling) of `screen.h` | horizon row, from `screen.y` (fractional allowed) |
| `height` | `32` | the eye's distance from the plane, in world units |
| `fov` | `1` | horizontal field of view in radians (focal length `F = (screen.w/2) / tan(fov/2)`) |
| `focal` | none | the focal length in px, overriding `fov` |
| `bands` | `60` | number of bands (at most one per row) |
| `near` | `1` | depth below which billboards are culled |
| `far` | none (`3 × max(w, h)` with `wrap`) | bands and billboards deeper than this are not drawn |
| `wrap` | `false` | tile the texture over the whole plane (needs a finite `far`) |
| `fill` | none | colour of a rect under the plane's rows (shows where the texture ends) |
| `sky` | none | colour of a rect over the other side of the horizon |
| `margin` | `64` | how far (world units) a billboard may reach sideways past its anchor before it is culled |
| `x`, `y`, `angle` | texture centre, `0` | the camera |

Fields `x`, `y`, `angle`, `horizon`, `height`, `fov`, `focal`, `far`, `fill`, `sky`, `visible` can be
changed at any time (raise `horizon` to look down, lower `height` to crouch).
`scene.planes.stats.bands[name]` is the number of bands drawn in the last frame.

```luau
plane:view(x, y, angle?) -> plane       -- place the camera (angle kept when nil)
plane:move(forward, right?) -> plane    -- walk along the heading / strafe
plane:turn(da) -> plane                 -- turn (radians, positive = clockwise)
plane:forward() -> fx, fy               -- unit heading; plane:right() -> rx, ry
plane:focalLength() -> F
plane:project(wx, wy, wz?) -> sx, sy, scale, depth
plane:unproject(sx, sy) -> wx?, wy?
```

Angle `0` looks up the map (toward −y); positive angles turn clockwise (toward +x). `project` gives the
screen point of world point `(wx, wy)` lifted `wz` units off the plane toward the eye, the scale there
(screen px per world unit) and the depth along the heading; a point at depth `<= near` returns
`0, 0, 0, depth` (behind the camera: do not draw it). `unproject` is its inverse for points on the
plane; it returns `nil, nil` on the other side of the horizon.

**Culling.** A band is drawn only if the texels it can show overlap the texture: across, its drawn
width; in depth, from the true depth of its near edge to the far end of its drawn band. Bands that miss
the texture (or lie beyond `far`) cost nothing. With `wrap`, a band holds one image per texture tile it
covers.

## Billboards

Spawn an entity with `billboard = true` (the scene's first floor or ceiling) or
`billboard = "<plane name>"`. Its usual look (its own `draw` as spawned, else its sprite, else its
`rect`, in world coordinates around its position) is drawn at the projected point of its world position,
scaled by `project`'s scale, inside one `transform` item. A sprite's anchor is the spot on the floor, so
anchor sprites at their feet (`oy` = the frame's height). `elevation = n` lifts it `n` world units off
the plane.

- Billboards are sorted far to near (ties by entity id) and drawn after the layer's flat items.
- Culled: at depth `<= near` (behind the camera), beyond `far`, more than `margin·scale` px beside the
  plane's screen rectangle, or when the plane is hidden. `scene.planes.stats = { billboards, culled }`
  counts the last frame.
- `e.billboard = false` later draws the entity flat again; `e.billboard = "other"` switches planes. Set
  the field at spawn: an entity spawned without it never becomes a billboard.
- Billboards are drawn in the hook, so a billboard scene must have a floor or ceiling plane by the first
  frame (else the frame errors, naming the entity).

## Parallax strips (side view)

```luau
local ground = scene.planes:strips({ image = "ground", w = 64, h = 48, layer = "bg", bands = 16,
	near = 1, far = 0.25 })
ground:view(self.camera.x - 160)   -- each step: the view's left edge in world x
```

The strip's rows scroll horizontally at a parallax factor that changes linearly from `far` at its top
edge to `near` at its bottom edge (the depth of a ground plane seen from the side is linear in screen
row), so a flat ground or water texture reads as receding. Each band is one clip holding the image tiled
across the view at the band's offset, rounded to whole px.

| Option | Default | Meaning |
| --- | --- | --- |
| `image`, `w`, `h`, `layer`, `name` | as floors (`layer` default `"strips"`) | |
| `screen` | `{ 0, view h − h, view w, h }` | the rectangle; the image's top row is drawn at `screen.y` |
| `bands` | `16` | bands (at most one per row) |
| `near`, `far` | `1`, `0.25` | parallax factors of the bottom and top rows |
| `scroll` | `0` | the starting scroll |

`strips:factorAt(sy)` gives the factor at screen row `sy`, to scroll things standing on that row with it.

## The service

```luau
scene.planes:floor(opts) / :ceiling(opts) / :strips(opts) -> plane
scene.planes:get(name) -> plane?
scene.planes:remove(name)
scene.planes.list, scene.planes.main     -- planes in creation order; the billboards' default plane
scene.planes.stats                       -- { billboards, culled, bands = { [name] = n } } of the last frame
```

Planes and billboards draw in screen space: their layers are marked as screen layers on the scene's
camera (`camera.screen[layer] = true`), so give planes and billboards layers of their own (anything else
in those layers is not moved by the camera either). Planes are drawn in the feature's draw hook, after
the layer's entities: use a layer of their own, listed before the entity layers.

## Budget

| What | Items (children included) | Nesting |
| --- | --- | --- |
| floor / ceiling | `fill` 1 + `sky` 1 + per drawn band 2 + tiles (1 without `wrap`) | clip → transform → image: 3 |
| billboard | 1 + the entity's own items | transform → (sprite clip → image): up to 3 |
| strips | per band 1 + `ceil((screen.w + offset) / w)` images | clip → image: 2 |

With the adapter's scale transform the deepest is 4 of Tern's 8 levels. The default 60-band floor is
180 items. All item tables are reused from frame to frame (nothing is made per frame once every band
and billboard has been drawn once).

## Snapshot

```luau
snapshot.features.planes = {
	planes = { { name, kind, x, y, angle, height, horizon }, { name, kind = "strips", scroll } }, -- top scene
	scenes = { { list = { <every option, view and camera field of each plane> }, main = "floor" } | false },
}
```

`planes` summarises the top scene; `scenes` holds every scene on the stack (bottom first; `false` for a
scene without planes) in full. The whole entry is absent when no scene has planes. Draw counts live in
`scene.planes.stats`, not on the planes, so a snapshot does not depend on how often the game was drawn.

## Restore

`game:restore(snapshot)` (hot reload, replays from mid-game) rebuilds each scene's floors, ceilings and
strips with their options, view (`x`, `y`, `angle`, `scroll`) and `visible`, and the billboards' default
plane. Scene fields that held a plane (`self.ground = self.planes:floor{…}`) point at the rebuilt live
plane again (matched by name, kind and layer). Billboard entities come back through the spawn hook with
their saved `billboard` and `elevation` fields and keep drawing; a custom `draw` closure is lost, as for
every restored entity.

## Testing headless

```luau
local run = plunge.headless(game, { seed = 7 })
run:steps(10)
local plane = run:scene().planes:get("floor")
local sx, sy, scale = plane:project(200, 300)
local floor = run:frame().layers[1].items     -- { {"clip", x, y, w, h, { {"transform", m, { image }} }}, … }
```

`engine/tests/planes.test.luau` covers band geometry at known camera values (near and far band scale,
matrix offsets), the band matrices against `project`, defaults and band capping, texture culling,
`fill`/`sky`, wrapping tiles and `far`, project/unproject round trips (behind the camera, above the
horizon, elevation), ceilings, `move`/`turn`, billboard sorting, culling and drawing (own draw, rect,
hidden, switched off), screen layers on a moved camera, deterministic reused frames, item count and
nesting, strips, the snapshot and option errors.
