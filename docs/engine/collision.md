# Collision (feature 6)

Hitboxes on entities, a uniform spatial grid for queries, tile collision against every grid in
`scene.grids`, a sweep that moves an entity without tunneling, raycasts, and pure geometry functions
that physics builds on. Module: `engine/src/collide.luau` (feature `collide`, hook order 50).

## Hitboxes

```luau
self:spawn("hero", { x = 40, y = 120, hitbox = { w = 10, h = 14, oy = 1 } })  -- a box
self:spawn("coin", { x = 80, y = 100, hitbox = { r = 4 } })                   -- a circle
self:spawn("crate", { x = 120, y = 128, hitbox = { w = 16, h = 16 }, solid = true })
```

| Field | Meaning |
| --- | --- |
| `hitbox = { w, h, ox?, oy? }` | an axis-aligned box of `w × h` px centered on the entity's world position plus `(ox, oy)` |
| `hitbox = { r, ox?, oy? }` | a circle of radius `r` centered there |
| `solid = true` | blocks `moveAndCollide` of other entities |

- The world position goes through parents (`e:world()`); rotation and scale do not affect hitboxes.
- `hitbox` is a plain field: snapshots keep it, and it can be changed or set to `nil` at any time.
  Malformed hitboxes are refused at spawn.
- Groups are kinds and tags: every query takes an optional `kindOrTag` (`"coin"`, `"enemy"`, a tag).

## Touching is not overlapping

Boxes are half-open regions `[x, x + w) × [y, y + h)` and circles are open discs. Two shapes that only
share an edge or a point do not overlap; a point on a box's left or top edge is inside it, one on the
right or bottom edge is not (like tiles and pixels). A segment that only grazes a shape, or only reaches
it at its end point, does not hit it. Tile tests and `moveAndCollide` allow `collide.EPS` (1e-6 px) of
slop, so float drift never makes a box resting against a wall count as inside it.

## Queries (scene methods)

```luau
for _, coin in self:overlaps(hero, "coin") do coin:remove() end   -- hitboxes overlapping hero's
self:firstOverlap(hero, "spike") -> entity?                          -- the lowest id, or nil
for _, e in self:queryRect(x, y, w, h, kindOrTag?) do … end          -- box (top-left, size)
for _, e in self:queryCircle(x, y, r, kindOrTag?) do … end
for _, e in self:queryPoint(x, y, kindOrTag?) do … end
self:raycast(x1, y1, x2, y2, opts?) -> Hit?
self:refreshCollisions()                                             -- rebuild the grid now
```

- Results are live entities with hitboxes, in id (spawn) order, the same as a brute-force scan.
  `overlaps` leaves out the entity itself and errors if it has no hitbox.
- The loops use generalized iteration over a result list. Entities removed during the loop are skipped
  (like `scene:each`); entities spawned during it are not in it. Nesting queries is fine. Result lists
  are pooled: a loop that runs to the end returns its list, one left with `break` leaves it to the
  garbage collector.
- `raycast` returns the nearest hit against solid tiles and hitboxes, or `nil`:
  `{ x, y, t, nx, ny, entity?, grid?, tx?, ty? }` (hit point, fraction `t` along the segment, surface
  normal, and either the entity or the grid and tile coordinates). A start inside a shape (or in a solid
  tile) hits at `t = 0` with normal `(0, 0)`. Ties go to tiles, then the lower id. Options:
  `query` (kind or tag of the entities that count), `ignore` (an entity to skip, e.g. the shooter),
  `tiles = false`, `entities = false`. Line of sight: `self:raycast(ax, ay, bx, by, { entities = false }) == nil`.

### The spatial grid

A uniform hash of square cells (`config.collide = { cell = 32 }`, the default) holds every live entity
with a hitbox in each cell its bounding box covers. It is rebuilt lazily: prestep and poststep mark it
stale and the first query after that rebuilds it from the scene's entities; spawns and `moveAndCollide`
update it in place. Queries always test exact current positions, so the grid only chooses candidates.
An entity moved by writing `x`/`y` **after** a query in the same step sits in its old cells until the next
step; call `self:refreshCollisions()` before querying again if that matters. Queries covering more cells
than there are entities scan the scene's list instead.

## Tiles

Collision reads every grid in `scene.grids` (the tilemap feature fills it): objects with `tileWidth`,
`tileHeight`, `width`, `height` and the method `grid:solidAt(tx, ty)` (0-based tile coordinates; the grid
decides what lies outside the map). Tile `(0, 0)` has its top-left corner at the grid's `x, y` (world px,
default `0, 0`).

```luau
self:solidAt(x, y) -> boolean                 -- the tile containing the point is solid (any grid)
self:boxHitsTiles(x, y, w, h) -> boolean      -- the box overlaps a solid tile
self:circleHitsTiles(x, y, r) -> boolean      -- the circle overlaps a solid tile
self:moveAndCollide(e, dx, dy) -> movedX, movedY, hitX, hitY
```

`moveAndCollide` moves `e` by `(dx, dy)` world px, x first and then y, in sub-steps no larger than half
a tile on either axis, so diagonal moves round corners the way small steps would. Each axis move is swept:
it stops at the first solid tile or `solid` entity ahead of the hitbox, at any speed, so nothing tunnels.
It returns the distance moved on each axis and whether each axis was blocked (a blocked axis stays
stopped for the rest of the call). Circles move as their bounding box. Things the hitbox already overlaps
do not block it, so an entity stuck inside a wall can walk out. The mover itself needs no `solid` flag.
A parented entity's local `x`/`y` are adjusted through the parent's transform. Physics builds on this:
`hitY and dy > 0` means grounded.

## Geometry (`collide.*`, pure, allocation-free)

Boxes are `(x, y, w, h)` with `(x, y)` the top-left corner.

```luau
collide.boxBox(ax, ay, aw, ah, bx, by, bw, bh) -> boolean
collide.boxBoxMTV(ax, ay, aw, ah, bx, by, bw, bh) -> dx, dy        -- push A out of B
collide.circleCircle(ax, ay, ar, bx, by, br) -> boolean
collide.circleCircleMTV(ax, ay, ar, bx, by, br) -> dx, dy
collide.circleBox(cx, cy, r, bx, by, bw, bh) -> boolean
collide.circleBoxMTV(cx, cy, r, bx, by, bw, bh) -> dx, dy          -- push the circle out of the box
collide.pointBox(px, py, bx, by, bw, bh) -> boolean
collide.pointCircle(px, py, cx, cy, r) -> boolean
collide.segmentBox(x1, y1, x2, y2, bx, by, bw, bh) -> t?, nx, ny   -- entry fraction and face normal
collide.segmentCircle(x1, y1, x2, y2, cx, cy, r) -> t?, nx, ny
collide.bounds(e) -> x, y, w, h        -- an entity's hitbox bounding box in world px
collide.overlap(a, b) -> boolean       -- two entities' hitboxes overlap
collide.debugItems(scene, items, color?) -> items
```

- MTVs return `(0, 0)` when the shapes do not overlap. `boxBoxMTV` pushes along the axis of least
  overlap (ties: x), away from B's center (equal centers: toward +). `circleCircleMTV` with equal
  centers pushes along +x. `circleBoxMTV` with the center inside the box leaves through the nearest edge.
- `segmentBox`/`segmentCircle` return `nil, 0, 0` on a miss and `0, 0, 0` when the segment starts inside.

## Debug drawing

`collide.debugItems(scene, items, color?)` appends one stroke-only canvas `rect` per live hitbox, in world
px (`{ "rect", x, y, w, h, stroke = color or "#0f0", width = 1 }`; circles get `radius = r`), for the
debug overlay to draw.

## Example

```luau
local level = game:scene("level")

function level:enter()
	self.hero = self:spawn("hero", { x = 40, y = 40, hitbox = { w = 10, h = 14 } })
	self:spawn("coin", { x = 90, y = 40, hitbox = { r = 4 } })
end

function level:step(dt: number)
	local hero = self.hero
	local _, _, _, hitY = self:moveAndCollide(hero, self.input:axis("left", "right") * 90 * dt, 120 * dt)
	hero.grounded = hitY
	for _, coin in self:overlaps(hero, "coin") do
		coin:remove()
	end
	hero.seesExit = self:raycast(hero.x, hero.y, 200, 40, { entities = false }) == nil
end
```

## Testing headless

`engine/tests/collide.test.luau` covers every geometry function including touching cases, grid queries
and raycasts against a brute-force scan over 500 seeded random entities (same results, same order, three
cell sizes, after moves and removals), removal during iteration, incremental grid updates, tiles,
`moveAndCollide` (walls, sliding, three tiles per step, corners, solid entities, parents) and debug items.
In a game test, give the scene an inline grid (`self.grids = { { tileWidth = 16, tileHeight = 16, width = …,
height = …, solidAt = function(self, tx, ty) … end } }`) or load a map through the tilemap feature, then
step the headless run and assert on positions.
