# Tilemaps (feature 9)

Layered tile grids with collision flags, drawn from [Tiled](https://www.mapeditor.org/) maps. A `.tmx` map is
converted at build time by `tools/tmx2json.py` into the `plunge-tilemap` format
([tilemap-format.md](tilemap-format.md)); the build turns the JSON into a Luau table, so the engine never
parses anything. Module: `engine/src/tilemap.luau` (feature `tilemap`, hook order 40).

## API

```luau
local map = self:tilemap("level1", opts?)   -- in enter(): game.assets:get("map", "level1")
local map = self:tilemap(mapTable, opts?)   -- or the plunge-tilemap table itself

-- opts (all optional)
{
	layers = { Ground = "bg", Walls = "bg", Decor = "fg", Hidden = false },  -- map layer → frame layer
	solidOutside = true,          -- cells outside the map are solid (default true)
	collide = { "Walls" },        -- tile layers whose tiles decide solid flags on setTile (see below)
	spawn = { coin = "coin", door = function(scene, obj) … end },  -- as map:spawnObjects at load
	parallax = true,              -- pass Tiled layer parallax to scene.camera:parallax (default true)
	name = "level1",              -- the map's name (default: the format's `name`)
}
```

Map fields:

| Field | Meaning |
| --- | --- |
| `width`, `height` | size in world px (`cols × tileWidth`, `rows × tileHeight`): `if hero.y > self.map.height` |
| `cols`, `rows` | size in tiles |
| `tileWidth`, `tileHeight` | grid cell size in px |
| `name`, `asset` | the map's name; the asset name it was loaded by (nil for a table) |
| `properties` | the map's Tiled custom properties |
| `background`, `origin` | from the format (Tiled background colour; infinite-map origin) |
| `grid` | the collision grid (below), also in `scene.grids` |

Methods (tile coordinates are 0-based cells, world coordinates px; the map's top-left is world `(0, 0)`):

```luau
map:layer(name) -> Layer?                     -- tile, object or image layer (the first of that name)
map:tileAt(layer, tx, ty) -> id, tileset, flips   -- id 1-based in its tileset, 0 = empty (also outside)
map:setTile(layer, tx, ty, id, tileset?, flips?)  -- id 0 clears; tileset defaults to the cell's, else the layer's
map:solidAt(tx, ty) -> boolean
map:setSolid(tx, ty, solid)
map:toTile(wx, wy) -> tx, ty                  -- the cell containing a world point
map:toWorld(tx, ty) -> wx, wy                 -- a cell's top-left corner
map:objects(kind?, layer?) -> { Object }      -- objects of all object layers; kind matches type or name
map:object(name) -> Object?
map:center(obj) -> x, y                       -- an object's centre (tile objects are anchored bottom-left)
map:spawnObjects(spec) -> { Entity }
map:draw(layers, vx, vy, vw, vh)              -- draw into { [frameLayer] = items } for a world rect
map:edits() -> { tiles, solid }               -- changes against the source (what snapshots store)
map:restore(edits)                            -- reset, then replay edits (from edits() or a snapshot)
map:remove()                                  -- no more drawing, collision or snapshot entry
```

A `Layer` is a table with `type` (`"tiles"`, `"objects"`, `"image"`), `name`, `visible` (set it to hide a layer),
`target` (the frame layer it draws into, nil = not drawn), `properties`, `opacity`, `parallaxX`/`parallaxY`,
`offsetX`/`offsetY`; tile layers add `collide`; object layers `objects` (the format's objects, read-only);
image layers `image`, `imageWidth`, `imageHeight`, `repeatX`, `repeatY`. One Tiled layer that uses several
tilesets (the format writes one part per tileset) is merged back into one layer.

## Drawing and layer order

Each visible tile or image layer draws into one frame layer: `opts.layers[name]` if given (`false` = not
drawn), else the scene layer with the Tiled layer's name, else the scene's first layer (`scene.layers` or
`config.layers`). Map layers keep Tiled's order, and **map tiles go beneath everything else in their frame
layer**: entities and later features draw over them. So with `layers = { "bg", "world", "fg" }`:

```luau
self.map = self:tilemap("level1", { layers = { Ground = "bg", Walls = "world", Decor = "fg" } })
```

draws Ground, then Walls under the entities of `world`, then Decor over every entity. Put tiles that must
cover entities (treetops, foreground) in a later frame layer.

A tile is a `clip` of the tile's size around the whole tileset image (Tern canvas images have no source
rectangle), placed bottom-left in its cell as Tiled does (bigger tiles overhang up and right); spacing,
margin and tile offsets follow the format. Flipped cells are a `transform` around a clip at the origin, with
the matrix from the format's flip table. Opacity and tint are not drawn (canvas items have neither).

**Culling and the cache.** Each frame the map asks `scene.camera:view()` (or uses the screen at `(0, 0)`
without a camera) and works out the cells whose tiles overlap it. A layer rebuilds its item list only when
those cells leave the window it built last (the view plus one tile of margin) or after `setTile`; otherwise
the frame copies the cached items. Item tables are pooled and reused across rebuilds. A camera that scrolls
smoothly rebuilds about once per tile travelled; camera shake within a tile rebuilds nothing.

**Animated tiles** (`animation` in the format) advance with the scene's `ticks` (`ticks × 1000 / tick rate`
ms), so they are deterministic and freeze while the game is paused.

**Parallax.** A layer with Tiled parallax calls `scene.camera:parallax(frameLayer, px, py)` once at load, and
culls with the matching view. Give parallax layers their own frame layer.

## Collision

`map.grid` implements the tile grid interface used by collision: `tileWidth`, `tileHeight`, `width`,
`height` (in tiles), `x = 0`, `y = 0`, `solidOutside`, and `grid:solidAt(tx, ty)`. It is appended to
`scene.grids`, which the collision feature reads. The flags start from the format's `solid` grid.

`map:setSolid` overrides one cell. `map:setTile` on a collision layer recomputes that cell from the tiles
of every collision layer (a cell is solid when one of them holds a tile its tileset lists as solid).
Collision layers are `opts.collide` when given, else the converter's default rule: tile layers whose
`collision`/`collides`/`solid` property is true, or, when none is, every tile layer whose property is not
false. (The format does not record `--collide-layer`; pass `opts.collide` when the map was converted with it.)

## Objects and spawning

```luau
self.map = self:tilemap("level1", {
	spawn = {
		coin = "coin",                                   -- spawn("coin", { x, y, name, …properties })
		player = function(scene, obj)
			return scene:spawn("hero", { x = obj.x, y = obj.y })
		end,
	},
})
for _, door in self.map:objects("door") do … end
```

`spec` maps an object's type (Tiled class), else its name, to a function `(scene, obj) -> entity?` or an
entity kind. A kind spawns at `map:center(obj)` with the object's name and its custom properties as fields.
`spec` may also be one function called for every object. Objects without a match are skipped.

## Snapshots

`snapshot.features.tilemap = { maps = { { scene, stack, name, asset, opts, tiles, solid } } }`, one entry per
map of every scene on the stack (`stack` = the scene's index, bottom first): `opts` the plain-data options
(`layers`, `solidOutside`, `collide`, `parallax`, `name`), `tiles` the cells that differ from the source
(`{ layer, x, y, id, tileset, flips }`), `solid` the solid flags that differ (`{ x, y, solid }`). Maps leave
the snapshot when their scene exits or on `map:remove()`. Draw caches are private (`_` fields) and never show
up in snapshots.

`game:restore(snapshot)` (hot reload, replays) loads each map again by its asset name with the saved
options, registers its grid in `scene.grids`, replays its edits, and points scene fields that held a map
(`self.map`; top-level fields only, matched by map name) at the live map. Limits: only maps loaded **by asset
name** can come back (a map passed as a table errors on restore: add it with `game.assets:add("map", name,
data)` and load it by name); `opts.spawn` does not run again (the spawned entities are restored by the
kernel). `game:restart` discards the scenes and their maps; the start scene loads them afresh.

## Example

```luau
local game = plunge.game({ size = { 320, 180 }, layers = { "bg", "world", "fg" }, layer = "world" })
local level = game:scene("level")

function level:enter()
	self.map = self:tilemap("level1", { layers = { Back = "bg", Tiles = "world", Front = "fg" } })
	local start = self.map:object("start")
	self.hero = self:spawn("hero", { x = start.x, y = start.y })
end

function level:step(dt)
	local tx, ty = self.map:toTile(self.hero.x, self.hero.y + 8)
	if self.input:pressed("dig") and self.map:tileAt("Tiles", tx, ty) == 7 then
		self.map:setTile("Tiles", tx, ty, 0)   -- the cell stops being solid
	end
end
```

## Headless testing

Pass the map table straight to `self:tilemap(data)` (no assets needed), or `self.assets:add("map", name,
data)` first. Draw into your own buckets for exact geometry, independent of the camera:

```luau
local out = { bg = {}, world = {}, fg = {} }
scene.map:draw(out, 0, 0, 320, 180)
assert(#out.bg == expected)
assert(scene.grids[1]:solidAt(-1, 0))   -- outside the map
```

`engine/tests/tilemap.test.luau` covers loading, tileAt/setTile, solidAt, culling and geometry, flips,
cache reuse, animation, image layers, spawning and snapshot/restore.
