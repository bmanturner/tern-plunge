--!strict
-- The level, drawn as text: one character is one 18×18 tile of assets/tiles.png (Kenney's Pixel
-- Platformer, 20 tiles per row, numbered from 1 at the top left). The screen shows 10 rows and about 18
-- columns; the camera follows the alien across the rest. Change the letters and save: the ground changes
-- in the running game at once; new things (c, e, F) appear when you press R to start over.
--
-- What `level.map` builds is a Plunge tilemap (docs/engine/tilemap-format.md); bigger levels are easier
-- to draw in Tiled and convert (docs/engine/tilemaps.md).
local level = {}

level.TILE = 18

level.ROWS = {
	"................................................",
	"................................................",
	".....................................c..........",
	"....................................(-).........",
	".........cc...................ccc...............",
	"........(--).........c.......(---)..............",
	"....................c.c......................F..",
	"..@..s.......ccc.e........t.............t....|..",
	"===================>...<========================",
	"###################]...[########################",
}

-- Letter → tile number; "." and the letters in THINGS are empty.
local TILES: { [string]: number } = {
	["<"] = 22, ["="] = 23, [">"] = 24, -- grass: left end, middle, right end
	["["] = 122, ["#"] = 123, ["]"] = 124, -- the dirt under it
	["("] = 2, ["-"] = 3, [")"] = 4, -- a floating platform
	s = 86, t = 126, ["|"] = 132, -- a sign, a plant, the flag's pole (you walk past these)
}
local SOLID = { 22, 23, 24, 122, 123, 124, 2, 3, 4 } -- tiles you stand on and bump into
-- Letter → the kind of thing main.luau spawns there.
level.THINGS = { ["@"] = "hero", c = "coin", e = "enemy", F = "flag" } :: { [string]: string }

local cols, rows = #level.ROWS[1], #level.ROWS
local data: { number } = {}
local solid: { number } = {}
level.things = {} :: { { kind: string, x: number, y: number } }
for r, line in level.ROWS do
	for c = 1, cols do
		local ch = string.sub(line, c, c)
		local i = (r - 1) * cols + c
		data[i] = TILES[ch] or 0
		solid[i] = if table.find(SOLID, data[i]) then 1 else 0
		local kind = level.THINGS[ch]
		if kind ~= nil then -- x: the cell's center; y: its bottom edge (where feet go)
			table.insert(level.things, { kind = kind, x = (c - 0.5) * level.TILE, y = r * level.TILE })
		end
	end
end

level.map = {
	format = "plunge-tilemap",
	version = 1,
	name = "level",
	width = cols,
	height = rows,
	tileWidth = level.TILE,
	tileHeight = level.TILE,
	tilesets = {
		{
			name = "tiles",
			image = "tiles", -- assets/tiles.png, listed under "images" in game.json
			imageWidth = 360,
			imageHeight = 162,
			tileWidth = 18,
			tileHeight = 18,
			columns = 20,
			count = 180,
			solid = SOLID,
		},
	},
	layers = { { type = "tiles", id = 1, name = "Ground", visible = true, tileset = 1, data = data } },
	solid = solid,
}

return level
