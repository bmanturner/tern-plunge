# The tiny preset

A starting point for very small pixel games: a **160×90** screen and a **16-color palette**,
`plunge.palettes.tiny`. The `tiny` starter (`plunge new NAME --starter tiny`) uses both. They are
defaults, not rules: nothing checks the size you pick or the colors you draw with, and you change either
whenever you like.

```luau
local plunge = require("@plunge")
local P = plunge.palettes.tiny            -- P[1] .. P[16], "#rrggbb" strings

local game = plunge.game({ size = { 160, 90 }, clear = P[1] })
-- …
self:spawn("hero", { x = 80, y = 45, rect = { w = 8, h = 8, fill = P[9] } })
```

`plunge.palettes.tinyNames[i]` is the name of `plunge.palettes.tiny[i]`, so
`P[table.find(plunge.palettes.tinyNames, "gold")]` works when you prefer names. Module:
`engine/src/palettes.luau`.

## The palette

Authored for Plunge (no outside palette), to read on the pane's dark letterbox (`#0b0b10`): a dark
ramp up to a warm light, a warm ramp ending in the HUD's gold, skin and bark, three greens and a cool
ramp.

| # | Name | Hex | Good for |
| --- | --- | --- | --- |
| 1 | night | `#1c1a2b` | background, outlines, shadows (a step above the letterbox, so the screen edge shows) |
| 2 | slate | `#3d3b54` | walls, far scenery, dark stone |
| 3 | stone | `#7a7893` | stone, metal, disabled things |
| 4 | paper | `#f1ecdf` | text, highlights, the brightest light |
| 5 | wine | `#6b2a3f` | deep red shade, dark wood |
| 6 | red | `#d0453a` | hearts, danger, enemies |
| 7 | orange | `#ee8a3a` | fire, warm light |
| 8 | gold | `#f4d35e` | coins, treasure, the HUD's gold |
| 9 | skin | `#f0b48a` | faces and hands, sand |
| 10 | bark | `#8a5236` | wood, earth, hair |
| 11 | forest | `#2f5d3a` | dark leaves, grass shade |
| 12 | grass | `#4fa44a` | grass, slimes |
| 13 | lime | `#a8d85a` | leaf highlights, pickups |
| 14 | navy | `#2a3f7a` | deep water, night sky |
| 15 | blue | `#3f86d0` | water, sky, ice shade |
| 16 | sky | `#8fd3ee` | day sky, ice, glass |

Ramps that shade well: night → slate → stone → paper; wine → red → orange → gold; bark → skin;
forest → grass → lime; navy → blue → sky.

## On screen

The pane fits the game box at the largest whole-number scale, the same rule as for 320×180
([Tern adapter](tern-adapter.md#pane-fit)); a 160×90 game gets twice the scale (or more, where 320×180
would leave a lot of the pane empty), so pixels stay crisp and the box fills about as much of the pane.
Measured headless: panes of 596×659, 796×959 and 1146×1259 CSS px give scales 3, 4 and 7 (320×180: 1, 2
and 3). The CRT preset's grid is one art pixel, so it gets coarser with the game.

## Soft limits

Suggestions that keep a tiny game looking tiny; none of them is enforced:

- Draw only with the 16 colors.
- Sprites and tiles of 8×8 (a screen is 20×11 tiles), larger characters at most 16×16.
- HUD text is 8 virtual px tall, so it is big at 160×90: keep to a word or a number per pill, in the
  corners.
