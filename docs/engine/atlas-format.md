# Atlas format (`plunge-atlas`, version 1)

A sprite atlas is one PNG sheet plus a JSON file that gives its grid geometry and names its frames and
animations. Tern canvas images have no source rectangle, so the engine draws a frame as a `clip` item of the
frame's size wrapped around an `image` item of the whole sheet, offset so the frame shows through:

```luau
{ "clip", dx, dy, w, h, { { "image", dx - sx, dy - sy, imageWidth, imageHeight, token } } }
```

where `(sx, sy, w, h)` is the frame's rectangle in the sheet and `token` is the image token (the PNG's file
stem, declared in the plugin's `[ui.<name>] images`). The build turns the JSON into a generated Luau module.

## The document

The atlas's name in a game (`assets = { atlases = { "hero" } }`, `"hero/run"`) is the JSON file's stem.
Keys are written sorted with tab indents so the file stays easy to edit by hand.

```jsonc
{
	"format": "plunge-atlas",
	"version": 1,
	"image": "tilemap-characters_packed",  // image token: PNG file stem
	"imageWidth": 216, "imageHeight": 72,
	"tileWidth": 24, "tileHeight": 24,
	"spacing": 0, "margin": 0,
	"columns": 9, "count": 27,             // frame indices run 1..count
	"frames": {
		"idle": 1,                           // a 1-based grid index
		"run1": 2,
		"run2": 3,
		"banner": { "x": 0, "y": 48, "w": 72, "h": 24 }   // or a rectangle in image pixels
	},
	"animations": {
		"run": { "frames": ["run1", "run2"], "fps": 8, "loop": true },
		"jump": { "frames": [4], "fps": 1, "loop": false }
	}
}
```

- **Geometry** (`image` … `count`) is written by `tools/atlas.py init` and must match the PNG. Grid index `k`
  (1-based, left to right, top to bottom) has the rectangle
  `x = margin + ((k - 1) % columns) * (tileWidth + spacing)`,
  `y = margin + floor((k - 1) / columns) * (tileHeight + spacing)`, size `tileWidth × tileHeight`.
  This is the same rule and numbering as tilemap tilesets (`docs/engine/tilemap-format.md`), so a map tile id
  and an atlas index over the same sheet name the same picture.
- **Frames** map names to a grid index (integer, `1..count`) or a rectangle `{x, y, w, h}` (integers, inside
  the image). Frames of other sizes than the grid use rectangles.
- **Animations** map names to `frames` (a non-empty list of frame names or grid indices), `fps` (a number
  above 0) and `loop` (default `true`; a non-looping animation holds its last frame). Sprites refer to an
  animation as `"<atlas>/<animation>"`.

## Tern's image limits

Each canvas image is at most **262,144 bytes**; a UI bundle takes at most **32 images and 1,048,576 bytes in
total**. `atlas.py` checks the per-image limit whenever it reads a sheet and reports totals with `info`. A
sheet that is too large is cropped to the part a game uses with `atlas.py crop`.

## `tools/atlas.py`

```sh
python3 tools/atlas.py info PNG...                     # size, colour type and bytes of each PNG, plus totals
python3 tools/atlas.py init PNG --tile WxH [--spacing N] [--margin N] [--name TOKEN] [-o ATLAS.json]
python3 tools/atlas.py check ATLAS.json [--png PNG]    # validate frames, animations and the PNG's size
python3 tools/atlas.py crop SRC.png --rect X,Y,W,H -o DST.png
```

- `info` exits 1 when an image is over 262,144 bytes or the set breaks the bundle totals.
- `init` reads the width and height from the PNG's `IHDR` chunk, derives `columns` and `count`, and writes
  the geometry. When `ATLAS.json` exists its `frames` and `animations` are kept, so re-running `init` after
  replacing a sheet only refreshes the geometry. It fails when the PNG is over the limit or a kept frame no
  longer fits.
- `check` looks for the PNG as `<image>.png` next to the atlas unless `--png` is given; it prints each
  problem and exits 1 if there are any.
- `crop` decodes the PNG (non-interlaced; grey, RGB, palette, grey + alpha and RGBA at 1–16 bits), cuts the
  rectangle, keeps the colour type, bit depth, palette and transparency, and re-encodes it. It refuses to
  write a result over 262,144 bytes.

Example, the Pixel Platformer characters:

```sh
python3 tools/atlas.py init assets-src/kenney/pixel-platformer/Tilemap/tilemap-characters_packed.png \
	--tile 24x24 -o games/platformer/atlases/hero.json
# then add frames and animations by hand and run:
python3 tools/atlas.py check games/platformer/atlases/hero.json \
	--png assets-src/kenney/pixel-platformer/Tilemap/tilemap-characters_packed.png
```

## Kenney sheets (measured)

| Sheet | Size | Tile | Spacing | Grid | Bytes |
| --- | --- | --- | --- | --- | --- |
| `tiny-dungeon/Tilemap/tilemap_packed.png` | 192×176, 8-bit palette | 16×16 | 0 | 12×11 = 132 | 5,294 |
| `tiny-dungeon/Tilemap/tilemap.png` | 203×186, 8-bit palette | 16×16 | 1 | 12×11 = 132 | 5,533 |
| `pixel-platformer/Tilemap/tilemap_packed.png` | 360×162, 8-bit palette | 18×18 | 0 | 20×9 = 180 | 5,913 |
| `pixel-platformer/Tilemap/tilemap.png` | 379×170, 8-bit palette | 18×18 | 1 | 20×9 = 180 | 6,180 |
| `pixel-platformer/Tilemap/tilemap-characters_packed.png` | 216×72, 8-bit palette | 24×24 | 0 | 9×3 = 27 | 1,990 |
| `pixel-platformer/Tilemap/tilemap-characters.png` | 224×74, 8-bit palette | 24×24 | 1 | 9×3 = 27 | 1,996 |
| `pixel-platformer/Tilemap/tilemap-backgrounds_packed.png` | 192×72, 4-bit palette | 24×24 | 0 | 8×3 = 24 | 521 |
| `pixel-platformer/Tilemap/tilemap-backgrounds.png` | 199×74, 4-bit palette | 24×24 | 1 | 8×3 = 24 | 669 |
| `particle-pack/PNG (Transparent)/*.png` (80 files) | 512×512 each, 8-bit palette | — | — | — | up to 114,937 each, 4.7 MB together |

All sheets fit the per-image limit. Prefer the `_packed` sheets (no spacing). Note that both packs name their
tile sheet `tilemap*.png`: one game using both needs distinct tokens (copy under another name, and use
`tmx2json.py --image` for maps). The particle sprites fit one by one but not all together: a game picks a few
(and may crop them) to stay under 32 images and 1 MiB.
