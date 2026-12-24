# Lighting (feature 22)

A darkness layer over the world with lights cut through it: torches carried by entities, static lamps,
soft edges, a warm tint per light colour and a deterministic flicker. Everything is ordinary canvas
items in one world layer, so the camera scrolls and zooms it like the rest of the world.

## Config

Game config `lighting = { … }` sets the defaults; a scene definition's `lighting = { … }` overrides them
key by key (`lighting = false` turns lighting off for that scene). After enter, `self.lighting` is the
lighting object.

| Key | Default | Meaning |
| --- | --- | --- |
| `ambient` | `0` | darkness alpha where no light reaches (0..1); `0` draws nothing |
| `layer` | `"light"` | the layer the darkness is drawn into; list it in `layers`, above the world |
| `rings` | `3` | soft-edge steps (1..16); `1` is a hard edge |
| `tint` | `0.2` | alpha of the coloured glow of lights that have a `color` (0 = none) |
| `band` | `4` | height in world px of the bands the darkness is cut into (whole number) |
| `maxItems` | `2000` | most rects per frame; above it the band height doubles until they fit |
| `color` | `"#000000"` | the darkness colour (`#rgb` or `#rrggbb`), e.g. `"#0a0820"` for a blue night |

## API

```luau
-- entity lights: a spawn field (or a radius: light = 48)
self:spawn("hero", { x = 40, y = 120, light = { r = 48, color = "#ffcc88", intensity = 1, flicker = 0.3 } })
hero.light.on = false                     -- switch off; light.r / intensity can change any time
-- light = { …, offset = { 0, -8 } }      -- shine from a point relative to the entity

-- static lights (this scene)
local lamp = self.lighting:add(x, y, r, { color = "#88ccff", intensity = 1, flicker = 0 })
lamp.x, lamp.y = 100, 60                  -- move it; lamp.on = false switches it off
self.lighting:remove(lamp)                -- true if it was there
self.lighting:clear()                     -- every static light

self.lighting.ambient = 0.6               -- settings are plain fields: ambient, rings, tint, band, maxItems, color, layer
self.lighting.drawn                       -- lights drawn last frame (after culling)
self.lighting.bandUsed                    -- band height of the last rebuild (> band when maxItems forced it)
```

- **Radius.** A light of radius `r` and `intensity` `i` lights a disc of `r·i`: the inner half is fully
  lit, the outer half fades to `ambient` in `rings` steps. `intensity` scales the radius (the darkness
  has one level per spot, so one light cannot be dimmer than another where they overlap).
- **Flicker** `0..1` shrinks the radius by up to `flicker × 25 %`, easing towards a new random level
  each step. It draws from `scene.rng:fork("lighting")` (one stream per scene, forked when the scene is
  created), so a seeded run flickers the same way every time, and adding or removing flickering lights
  never changes gameplay randomness. Flicker runs in the top scene's steps only (a paused level holds
  still). The current factor is `light.level` (1 = full size).
- Entity lights follow the entity's world position (parents included), whether or not it is visible;
  removed entities take their light with them. Validation happens at spawn/add: `r > 0`,
  `intensity >= 0`, `flicker` in `0..1`, `color` `#rgb`/`#rrggbb`.

## How it is drawn

Tern's `ui.canvas` has no blend modes, and (measured in a headless Tern) it draws no `path` items at all,
while `rect` items with 8-digit `#rrggbbaa` fills blend correctly. So the darkness is made of translucent
rects (feature hook order 70, `draw` hook, world coordinates):

```luau
{ "clip", vx, vy, vw, vh, {                                         -- the camera view
	{ "rect", x - r, y - r, 2r, 2r, radius = r, fill = "#ffcc8833" },  -- glow, one per coloured light
	{ "rect", 0, 0, 320, 84, fill = "#000000d9" },                     -- darkness spans, banded
	{ "rect", 0, 84, 153, 4, fill = "#000000d9" },
	{ "rect", 153, 84, 3, 4, fill = "#00000048" },                     -- a softer ring level
	…
} }
```

- **Bands.** The view is cut into horizontal bands `band` px tall, aligned to world multiples of `band`
  so nothing shimmers while the camera scrolls. In a band each light covers a chord (taken at the band's
  middle; the band holding the light's centre gets the full width, so a light never falls between bands),
  rounded to whole px. Chords of all lights are merged, so overlapping lights make one hole and two
  equal lights count once.
- **Soft falloff without stacking.** Ring `i` of `n` is the disc of radius `r·(n+i)/(2n)`. Along a band
  the darkness level of a point is the number of ring levels whose chords miss it; spans of one level
  become one rect with alpha `ambient·level/n`. Levels are drawn side by side, never on top of each
  other, so the alphas are exact and light never darkens light. The inner half of a light's radius is
  fully lit and draws nothing.
- **Vertical merging.** A span identical (same x, width and level) to one in the band above extends
  that rect downwards instead of starting a new one: whole unlit rows become one rect, and the steady
  middle of a disc costs one rect per side.
- **Glow.** Lights with a `color` get a round rect (`radius = r`) of their full radius in that colour at
  `tint` alpha, under the darkness, so the ring levels fade it out at the edge. Overlapping glows add up.
- **Culling.** Lights whose disc does not reach the camera view (`camera:view()`, or the virtual screen
  without a camera or in a screen layer) are skipped. Rects may reach a band or a pixel past the view;
  the `clip` trims them.
- **Item count.** One `clip` (or one `rect` when no light is in view) per frame at the top level; inside
  it, about `2·rings + 1` rects per band a light crosses (fewer where neighbouring bands match) plus one
  per coloured light. One light of `r = 48`, rings 3, band 4 is about 110 rects; 30 lights of `r = 24`
  about 630. Above `maxItems` (default 2000, half the adapter's per-node budget) the rebuild retries with
  the band height doubled until it fits or one band spans the view (then at most
  `2·rings·lights + 1` spans). The rects are rebuilt only when a light, the view or a setting changed
  since the last frame; otherwise the same item tables are drawn again.
- **Stacked scenes.** The bottom-most lit scene drawing the layer draws the darkness; a pause menu pushed
  on top (inheriting the game config) does not darken it twice.

Limits: edges are stepped (`band` px vertically, whole px horizontally) in `rings` levels, not a smooth
gradient; that suits pixel art and gets blockier as `maxItems` forces taller bands. Lights only lift the
shared darkness: no shadows cast by walls, no per-light brightness (intensity is a radius). Glows are
round rects, so overlapping glows of one colour get brighter where they overlap. Parallax on the light
layer would misplace the holes: keep its factor at 1.

## Example

```luau
local game = plunge.game({
	layers = { "floor", "world", "light", "ui" },
	lighting = { ambient = 0.85, rings = 3 },
})

local dungeon = game:scene("dungeon")

function dungeon:enter()
	self.hero = self:spawn("hero", { x = 40, y = 90, light = { r = 56, color = "#ffcc88", flicker = 0.2 } })
	for _, p in { { 80, 40 }, { 240, 40 } } do
		self.lighting:add(p[1], p[2], 32, { color = "#ff9944", flicker = 0.6 })
	end
end

function dungeon:step(_dt: number)
	if self.hero.dead then
		self.lighting.ambient = 0.95
	end
end
```

## Testing headless

```luau
local run = plunge.headless(game, { seed = 7 })
run:steps(10)
local frame = run:frame()                   -- the "light" layer holds one clip of rects
local snap = run:snapshot().features.lighting   -- { scenes = { per stack scene, bottom first } }
-- snap.scenes[i] = { scene, ambient, layer, rings, tint, band, maxItems, color, lights = { … }, drawn,
--                    rng = { a, b, c, d } }
```

Entity lights show up in `snapshot.entities[i].light` (with `level`). `engine/tests/lighting.test.luau`
covers the exact rects for one light and for two lights (overlapping and apart), equal and nested
lights, ring levels and alphas, glow rects, culling through the camera view, ambient 0, the item count
for 30 lights, the `maxItems` band doubling, rebuilds on change, flicker determinism (and that it leaves
the game RNG alone), stacked scenes, snapshot, restore and restart round trips, and validation.

**Restore and restart.** `game:restore(snapshot)` puts back each stacked scene's settings, static lights,
drawn count and flicker RNG stream; entity lights come back through the spawn hook with their flicker
`level`, so a restored game steps and draws exactly like the original. A scene field holding a static
light (`self.lamp = self.lighting:add(…)`) comes back as its own copy, no longer the light in
`lighting.lights` (the kernel restores shared tables as copies). `game:restart()` needs nothing extra:
the scenes enter again, and each new scene gets fresh lighting forked from the reseeded game RNG.

## Tern side

Nothing special: the light layer is ordinary `rect` items, scaled by the adapter and wrapped by the
camera like any world layer (clip + camera transform + adapter transform = 3 of Tern's 8 nesting
levels). A layer above 4,000 items is split across canvas nodes by the adapter; `maxItems` keeps the
darkness under that by default. Fills are 8-digit `#rrggbbaa` hex inks (measured to blend in Tern;
`rgb()` inks fault the instance). The game's Tern scenario `shot` is where the look is checked.
