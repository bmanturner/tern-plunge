--!strict
-- The pictures: one atlas per sheet in assets/ (Kenney's Pixel Platformer, assets/License.txt). An atlas
-- cuts a PNG into a grid of frames numbered from 1 at the top left, names the ones the game uses, and
-- strings them into animations (docs/engine/atlas-format.md). `image` is the PNG's file name without
-- ".png"; game.json lists each PNG under "images" so it ships with the game. A sprite names a frame or an
-- animation as "atlas/name": "characters/run", "tiles/spin".
local art = {}

art.characters = {
	format = "plunge-atlas",
	version = 1,
	image = "characters",
	imageWidth = 216,
	imageHeight = 72,
	tileWidth = 24,
	tileHeight = 24,
	columns = 9,
	count = 27,
	frames = { alien = 1, alien_jump = 2, walker = 19, walker_step = 20 }, -- try 5 and 6: the pink one
	animations = {
		idle = { frames = { "alien" }, fps = 1 },
		run = { frames = { "alien", "alien_jump" }, fps = 10 },
		jump = { frames = { "alien_jump" }, fps = 1 },
		walk = { frames = { "walker", "walker_step" }, fps = 5 },
	},
}

art.tiles = {
	format = "plunge-atlas",
	version = 1,
	image = "tiles",
	imageWidth = 360,
	imageHeight = 162,
	tileWidth = 18,
	tileHeight = 18,
	columns = 20,
	count = 180,
	frames = { coin = 152, coin_edge = 153, flag = 112, flag_wave = 113 },
	animations = {
		spin = { frames = { "coin", "coin_edge" }, fps = 3 },
		wave = { frames = { "flag", "flag_wave" }, fps = 4 },
	},
}

art.backgrounds = { -- used by grid number only: "backgrounds/9"
	format = "plunge-atlas",
	version = 1,
	image = "backgrounds",
	imageWidth = 192,
	imageHeight = 72,
	tileWidth = 24,
	tileHeight = 24,
	columns = 8,
	count = 24,
	frames = {},
	animations = {},
}

return art
