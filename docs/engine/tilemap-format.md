# Tilemap format (`plunge-tilemap`, version 1)

Plunge loads maps drawn in [Tiled](https://www.mapeditor.org/). Tiled is not needed at build time:
`tools/tmx2json.py` converts a `.tmx` map and its `.tsx` (or embedded) tilesets into the JSON below, and the
build turns that JSON into a generated Luau module. The engine never parses TMX or JSON itself.

## Converting a map

```sh
python3 tools/tmx2json.py IN.tmx -o OUT.json [--solid [TILESET:]IDS]... [--collide-layer NAME]... [--image OLD=NEW]...
```

| Option | Meaning |
| --- | --- |
| `-o OUT.json` | Output file (folders are created). Without it the JSON goes to standard output. |
| `--solid [TILESET:]IDS` | Mark tiles solid. `IDS` is a comma list of ids and ranges (`1-12,40`), as 1-based local ids (the numbers you see in a layer's `data`). `TILESET` is a tileset name or its 1-based index; default the first tileset. Repeatable. |
| `--collide-layer NAME` | Only these tile layers make up the collision grid. `NAME` is the layer name or `group/…/name`. Repeatable. |
| `--image OLD=NEW` | Rename an image token, e.g. `tilemap=dungeon` when two packs both ship `tilemap.png`. The pixels must be the same file. Repeatable. |

Errors go to standard error as `tmx2json: error: …` with exit status 1; warnings (for example an ignored
transparent colour key) as `tmx2json: warning: …`. The output is deterministic: the same input always gives
byte-identical JSON (sorted keys, no spaces, one trailing newline).

The Kenney samples (Kenney's tilesets carry no tile properties, so solid tiles come from `--solid`; the ids
below are illustrative, pick the wall tiles for your game):

```sh
python3 tools/tmx2json.py assets-src/kenney/tiny-dungeon/Tiled/sampleMap.tmx -o out/maps/sampleMap.json \
	--solid 1-12 --collide-layer Dungeon
python3 tools/tmx2json.py assets-src/kenney/pixel-platformer/Tiled/tilemap-example-a.tmx -o out/maps/example-a.json \
	--solid tileset-tiles:1-20 --collide-layer Tiles
```

## Ids, flips and drawing

- **Tile ids are local to a tileset and 1-based**: id `k` is the `k`-th tile of the sheet, left to right, top
  to bottom. `0` means an empty cell. Tiled's own ids are 0-based (`<tile id="0">` is our `1`); Tiled's global
  ids (gids) never appear in the output.
- A tile's source rectangle in its tileset image:
  `x = margin + ((k - 1) % columns) * (tileWidth + spacing)`,
  `y = margin + floor((k - 1) / columns) * (tileHeight + spacing)`, size `tileWidth × tileHeight`.
  Canvas images have no source rectangle, so draw it as a clip of the tile's size around the whole image
  placed at `(-x, -y)` relative to the clip.
- A tile in cell `(cx, cy)` is drawn with its **bottom-left** corner at the cell's bottom-left corner, as Tiled
  does: `left = cx * map.tileWidth + offsetX`, `top = (cy + 1) * map.tileHeight - tileset.tileHeight + offsetY`,
  where `offsetX/offsetY` are the tileset's tile offset plus the layer's offset. Tiles larger than the grid
  (the 24×24 characters on Kenney's 18×18 platformer map) overhang up and right.
- **Flip bits** (`flips` arrays, tile objects): `1` horizontal, `2` vertical, `4` diagonal. Tiled applies the
  diagonal flip (swap x and y) first, then horizontal, then vertical. As a canvas `transform` item
  `{a, b, c, d, e, f}` (x' = a·x + c·y + e, y' = b·x + d·y + f) about the tile centre:

  | flips | a | b | c | d | reads as |
  | --- | --- | --- | --- | --- | --- |
  | 0 | 1 | 0 | 0 | 1 | as drawn |
  | 1 | -1 | 0 | 0 | 1 | mirrored left-right |
  | 2 | 1 | 0 | 0 | -1 | mirrored top-bottom |
  | 3 | -1 | 0 | 0 | -1 | rotated 180° |
  | 4 | 0 | 1 | 1 | 0 | transposed |
  | 5 | 0 | 1 | -1 | 0 | rotated 90° clockwise |
  | 6 | 0 | -1 | 1 | 0 | rotated 90° counter-clockwise |
  | 7 | 0 | -1 | -1 | 0 | anti-transposed |

  With the tile centre `(px, py)`: `e = px - (a·px + c·py)`, `f = py - (b·px + d·py)`. The diagonal flip
  assumes square tiles.

## The document

Grids are flat arrays in row-major order: cell `(x, y)` is index `y * width + x` (0-based; `+ 1` in Luau).
Keys marked *optional* are left out when they would be empty or default.

```jsonc
{
	"format": "plunge-tilemap",
	"version": 1,
	"name": "sampleMap",              // the .tmx file stem
	"width": 32, "height": 20,        // in tiles
	"tileWidth": 16, "tileHeight": 16,
	"background": "#ff102030",        // optional: Tiled's background colour, lower case (#rrggbb or #aarrggbb)
	"origin": { "x": -16, "y": 0 },   // optional, infinite maps only: the Tiled tile at our cell (0, 0)
	"properties": {},                 // the map's custom properties
	"tilesets": [Tileset, …],         // in gid order; layers refer to them by 1-based index
	"layers": [Layer, …],             // in drawing order, bottom first, groups flattened
	"solid": [0, 1, …]                // collision grid, width × height, 1 = solid
}
```

### Tileset

```jsonc
{
	"name": "tileset",
	"image": "tilemap",                     // image token: the PNG's file stem (after --image renames)
	"imageWidth": 203, "imageHeight": 186,
	"tileWidth": 16, "tileHeight": 16,
	"spacing": 1, "margin": 0,
	"columns": 12, "count": 132,            // ids run 1..count
	"offsetX": 0, "offsetY": 0,             // Tiled's <tileoffset>, in pixels
	"properties": {},
	"tiles": {                              // only tiles that carry data; keys are ids as strings
		"5": {
			"type": "water",                  // optional: Tiled class (type before 1.9)
			"properties": { "solid": true },  // optional
			"animation": [ { "tile": 5, "ms": 100 }, { "tile": 6, "ms": 150 } ],  // optional
			"shapes": [Object, …]             // optional: collision objects, relative to the tile's top-left
		}
	},
	"solid": [1, 2, 5]                      // sorted ids of solid tiles
}
```

A tile is solid when, in this order of precedence:
1. it is named by `--solid`, or
2. it has a custom property `solid`, `collides`, `collide` or `collision` (the first one present decides;
   `true`, non-zero numbers and the strings `true`/`1`/`yes` are true), or
3. it has at least one collision object (Tiled's tile collision editor) and no such property says false.

### Layers

Every layer has:

```jsonc
{
	"type": "tiles" | "objects" | "image",
	"id": 1,                          // Tiled's layer id
	"name": "Dungeon",
	"group": "world/inner",           // optional: names of the enclosing group layers
	"visible": true,                  // false if it or any enclosing group is hidden
	"opacity": 1,                     // multiplied through groups
	"parallaxX": 1, "parallaxY": 1,   // multiplied through groups
	"tint": "#ff0000",                // optional: its tint colour, else the nearest group's
	"properties": {}                  // its own custom properties (not inherited)
}
```

Group layers do not appear: their children are listed in place, with the group's offset, opacity, visibility,
parallax and tint folded in as above.

**Tile layer** (`"type": "tiles"`) adds:

```jsonc
{
	"offsetX": 0, "offsetY": 0,   // pixels: its offset plus every enclosing group's
	"tileset": 1,                 // 1-based index into tilesets; 0 when the layer is empty
	"data": [14, 51, 16, …],      // width × height local ids, 0 = empty
	"flips": [0, 6, 0, …]         // optional: width × height flip bits, present only if a cell is flipped
}
```

A Tiled layer that uses tiles from more than one tileset is written as one tile layer per tileset, in
tileset order, all with the same `id` and `name`, and each holding only its own tileset's cells. Lookups by
name should collect every part.

**Object layer** (`"type": "objects"`) adds `"objects": [Object, …]` in Tiled's order. Object positions are
final map pixels: the layer's and groups' offsets (and the infinite-map origin shift) are already added, so
object layers carry no offset.

**Image layer** (`"type": "image"`) adds `offsetX`/`offsetY` (its position in map pixels), `image` (token; `""`
when none), `imageWidth`, `imageHeight`, `repeatX`, `repeatY`.

### Object

```jsonc
{
	"id": 1, "name": "door", "type": "door",   // type: Tiled class (or type); "" when unset
	"shape": "rect",          // rect | ellipse | point | polygon | polyline | text | tile
	"x": 23, "y": 41,         // pixels; rect/ellipse/text: top-left; tile objects: bottom-left (Tiled's anchor)
	"width": 16, "height": 8, // 0 for points, polygons and polylines
	"rotation": 0,            // degrees clockwise about (x, y)
	"visible": true,
	"points": [0, 0, 8, 0, 8, 8],         // polygon/polyline: flat x, y pairs relative to (x, y)
	"text": "Hello",                      // text objects
	"tileset": 1, "tile": 5, "flips": 1,  // tile objects
	"properties": { … }                   // optional
}
```

### Properties

Custom properties become plain JSON values: `string`, `file`, `color` (lower case) and enum values as
strings; `int`, `float` and `object` (an object id) as numbers; `bool` as `true`/`false`; `class` properties as
nested objects of their members. Whole-number floats are written as integers.

### The collision grid

`solid[i]` is 1 when any contributing tile layer has a solid tile in cell `i`. Contributing layers are, in
order of precedence:
1. the layers named by `--collide-layer`;
2. otherwise, if any tile layer has a custom bool property `collision` (or `collides`/`solid`) set to true,
   exactly those layers;
3. otherwise every tile layer except those with that property set to false.

Hidden layers count: an invisible "Collision" layer is a common Tiled pattern.

### Infinite maps

Chunks are merged into one grid that spans every chunk of every tile layer. `width`/`height` are that span,
`origin` holds the Tiled tile coordinates of cell `(0, 0)`, and objects and image layers are shifted by
`-origin × tile size` so everything shares the grid's coordinates.

## Supported input and limits

- Orthogonal maps only; isometric, staggered and hexagonal maps are rejected. Render orders other than
  `right-down` are accepted and ignored.
- Tile data in CSV, XML `<tile>` elements, base64, base64 + zlib and base64 + gzip. Zstandard is rejected.
- Tilesets: external `.tsx` or embedded, with a single sheet image. Image-collection tilesets, embedded image
  data, `.tsj`/JSON tilesets and object templates (`.tx`) are rejected. Transparent colour keys are ignored
  with a warning. Wang sets, terrains and tile probabilities are dropped.
- `columns` and `tilecount` are derived from the image size, tile size, spacing and margin when the tileset
  leaves them out. Image sizes are read from the PNG header when the TMX/TSX leaves them out.
- The hexagonal rotation bit (`0x10000000`) is stripped and ignored.
