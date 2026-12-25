--!strict
-- Color palettes as plain data: `plunge.palettes`. See docs/engine/tiny.md.
--
-- `tiny`: 16 "#rrggbb" colors for small pixel games (the tiny preset, 160×90), authored for Plunge to
-- read on the dark letterbox (#0b0b10): a dark ramp up to a light, a warm ramp ending in gold, skin and
-- bark, greens and a cool ramp. `tinyNames[i]` names `tiny[i]`. Nothing enforces a palette.

local palettes = {
	tiny = {
		"#1c1a2b", -- 1 night: outlines, shadows, the darkest fill (still lifted off the letterbox)
		"#3d3b54", -- 2 slate
		"#7a7893", -- 3 stone
		"#f1ecdf", -- 4 paper: the light, text and highlights
		"#6b2a3f", -- 5 wine
		"#d0453a", -- 6 red
		"#ee8a3a", -- 7 orange
		"#f4d35e", -- 8 gold: coins, the HUD's gold
		"#f0b48a", -- 9 skin
		"#8a5236", -- 10 bark
		"#2f5d3a", -- 11 forest
		"#4fa44a", -- 12 grass
		"#a8d85a", -- 13 lime
		"#2a3f7a", -- 14 navy
		"#3f86d0", -- 15 blue
		"#8fd3ee", -- 16 sky
	},
	tinyNames = {
		"night",
		"slate",
		"stone",
		"paper",
		"wine",
		"red",
		"orange",
		"gold",
		"skin",
		"bark",
		"forest",
		"grass",
		"lime",
		"navy",
		"blue",
		"sky",
	},
}

return palettes
