# Sprites (feature 3)

Entities spawned with a `sprite` field draw a frame of an atlas (see [atlas format](atlas-format.md)),
play frame animations at a fixed rate, flip, rotate and scale with the entity, and switch to tinted copies
of their sheet. Module: `engine/src/sprite.luau` (feature `sprite`, hook order 30). Atlases come from the
assets service: `game.assets:get("atlas", name)`.

## Spawning

```luau
self.hero = self:spawn("hero", { x = 40, y = 120, sprite = "hero/idle" })  -- "<atlas>/<animation or frame>"
self:spawn("coin", {
	x = 80, y = 100,
	sprite = {
		atlas = "items",
		anim = "spin",        -- or frame = "gem" / frame = 12 (a 1-based grid index)
		flipX = false, flipY = false,
		tint = "gold",        -- a name from the atlas's "tints"
		ox = 8, oy = 15,      -- anchor in frame pixels (default: the frame's centre, floor(w/2), floor(h/2))
		speed = 1,            -- animation speed factor (0 pauses, negative runs a loop backwards)
		mode = "pingpong",    -- override the animation's mode: "loop" | "hold" | "pingpong"
		onEnd = function(e, anim) end, -- called once when a "hold" animation has finished
	},
})
```

A string names an animation first, then a frame; `"hero/5"` is grid index 5. The entity's position (its
world position, through parents) is the anchor point. Anchors should be whole numbers so pixels stay crisp.

## Entity methods

```luau
e:play(anim, { restart = false, mode = nil, speed = nil, onEnd = nil })  -- "run" or "hero/run"
e:setFrame(frame)            -- a still frame: name, grid index or "atlas/frame"; stops animating
e:flip(x?, y?)               -- mirror horizontally / vertically; nil keeps that axis
e:setTint(name?, steps?)     -- nil = the plain sheet; with steps, the tint lasts that many steps
```

- `play` of the animation already playing changes nothing (calling `hero:play("run")` every step is
  fine); `restart = true` starts it over. A finished `hold` animation stays finished until restarted.
  `play` and `setFrame` give a sprite to an entity without one (then an atlas is needed: `"hero/run"`).
- `setTint("flash", 6)` is a hit flash: six steps of the white copy, then the tint that was there before.
- Unknown animations, frames, tints and modes are errors that list the names the atlas has.

## State (plain fields, in snapshots)

`e.sprite` holds the state as plain data, so `run:snapshot()` includes it:

| Field | Meaning |
| --- | --- |
| `atlas` | atlas name |
| `anim` | animation playing, or nil for a still frame |
| `mode` | `"loop"`, `"hold"` or `"pingpong"` while animating |
| `frame` | the atlas frame shown: a frame name or grid index, as the atlas writes it |
| `index` | position in the animation, 1-based |
| `ticks` | steps since `play` (times `speed`) |
| `finished` | a `hold` animation has shown its last frame for its full time |
| `flipX`, `flipY`, `tint`, `ox`, `oy`, `speed` | as set; may be written directly |
| `tintUntil`, `tintAfter` | a timed tint's end tick and the tint it returns to |

Change animations with the methods (they resolve frames); the other fields may be assigned directly.

`game:restore(snapshot)` re-runs the spawn hook with this saved table (recognised by its `index` field)
and rebuilds the exact state: animation, frame index, ticks, mode, flags and a running timed tint. An
`onEnd` callback is a function, so it is not saved and does not come back. The feature has no state
beyond these entity fields (only an atlas cache), so it needs no `restore` or `restart` hook.

## Timing

Animations advance in the `poststep` hook of the top scene, one step at a time, so they are deterministic
and pause with the scene. After a `play` (the step that calls it counts as the first), the animation shows
frame `n + 1` where `n = floor(ticks · fps / rate)`:

- `loop` (atlas `"loop": true`, the default): `index = n % count + 1`.
- `hold` (atlas `"loop": false`): `index = min(n, count - 1) + 1`; when `n >= count` it is `finished` and
  `onEnd(e, anim)` runs once.
- `pingpong` (only through `mode =`; the atlas format has no such value): 1, 2, …, count, …, 2, 1, 2, …

At 60 steps/s an 8 fps animation changes frame after 7.5 steps on average (7, 7, 8, 7, … steps).

## Drawing

Each sprite entity gets `e.draw` (unless it was spawned with its own `draw`), so sprites draw into their
entity's layer in spawn order. Canvas images have no source rectangle, so a frame is a clip around the
whole sheet:

```luau
{ "clip", x, y, w, h, { { "image", x - fx, y - fy, imageWidth, imageHeight, token } } }
```

with `(fx, fy, w, h)` the frame's rectangle and `(x, y)` the anchor-adjusted position, snapped to whole
pixels. Flips, rotation and scale wrap it in one `transform` item instead
(`{ "transform", { a, b, c, d, e, f }, { clip } }`, the entity's matrix with the flip folded in; a flip
mirrors the frame in place). Unflipped, unrotated, unscaled sprites take the fast path without it.
Nesting stays shallow: camera / pane scale transform + sprite transform + clip + image.

The items are reused: each entity keeps one image, clip, transform and matrix table and only their
numbers change, so a steady frame allocates nothing.

`require("./sprite").draw(e, items)` is the drawing function, for an entity with its own `draw` that also
wants its sprite.

## Tint

Tern's canvas has no tint, alpha or blend modes, so tints are **tinted copies of the sheet**, made at build
time and chosen at run time by name. The atlas maps tint names to image tokens:

```jsonc
"tints": { "flash": "hero_white", "red": "hero_red" }
```

`tools/atlas.py tint` writes the copy and, with `--atlas`, records it:

```sh
# a white silhouette for hit flashes (keeps alpha)
python3 tools/atlas.py tint games/platformer/assets/hero.png --color '#ffffff' --mode fill \
	-o games/platformer/assets/hero_white.png --atlas games/platformer/atlases/hero.json --name flash
# a red multiply (colour × red)
python3 tools/atlas.py tint games/platformer/assets/hero.png --color '#ff4040' \
	-o games/platformer/assets/hero_red.png --atlas games/platformer/atlases/hero.json --name red
```

- `--mode multiply` (default) multiplies each colour by `--color`; `--mode fill` replaces it (a
  silhouette). Alpha is kept. Palette PNGs keep their palette (only the palette colours change), so the
  copy is as small as the source; other PNGs become 8-bit RGBA.
- Add the copy to the game's `images` in `game.json`. Every tint is another whole image: it counts toward
  Tern's **32 images and 1,048,576 bytes per bundle** (and 262,144 per image, which the tool checks).
  Crop sheets to the frames a game uses (`atlas.py crop`) before tinting, and tint only what the game
  shows; a white `flash` is usually the one worth having.
- `atlas.py check` ignores `tints`; the engine checks names when a tint is set and errors on unknown ones.

## Testing without Tern

```luau
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/assets")
require("../src/sprite")

local game = plunge.game()
game.assets:add("atlas", "hero", {
	format = "plunge-atlas", version = 1, image = "sheet", imageWidth = 64, imageHeight = 40,
	tileWidth = 8, tileHeight = 8, spacing = 1, margin = 2, columns = 6, count = 24,
	frames = { run1 = 2, run2 = 3 },
	animations = { run = { frames = { "run1", "run2" }, fps = 8 } },
})
game:scene("level")
local run = plunge.headless(game)
run:steps(1)
local hero = run:scene():spawn("hero", { x = 20, y = 20, sprite = "hero/run" })
run:steps(8)
t.eq(hero.sprite.index, 2)
t.eq(run:frame().layers[1].items[1][1], "clip")
```

Tests: `luau engine/tests/sprite.test.luau`; the tint tool: `python3 -m unittest tools/tests/test_atlas_tint.py`.
