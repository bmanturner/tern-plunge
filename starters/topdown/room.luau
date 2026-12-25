--!strict
-- The room, drawn as text: one character is one 16×16 tile of assets/dungeon.png (Kenney's Tiny Dungeon,
-- 12 tiles per row, numbered from 1 at the top left). Change the letters and save: walls and floor change
-- in the running game at once; new things (p, s, $) appear when you press R to start over.
--
-- What `room.map` builds is a Plunge tilemap (docs/engine/tilemap-format.md); bigger maps are easier to
-- draw in Tiled and convert (docs/engine/tilemaps.md).
local room = {}

room.TILE = 16

room.ROWS = {
	"<==================>",
	"[###W#####D####W###]",
	"[bb...............$]",
	"[.....p............]",
	"[............p.....]",
	"[...s..............]",
	"[........@.........]",
	"[..........p.......]",
	"[..p...........p...]",
	"[..................]",
	"{__________________}",
}

-- Letter → tile number. "." is floor; letters in THINGS stand on floor too.
local TILES: { [string]: number } = {
	["<"] = 2, ["="] = 3, [">"] = 4, -- the top edge
	["["] = 14, ["]"] = 16, -- the side walls
	["{"] = 26, ["_"] = 27, ["}"] = 28, -- the bottom edge
	["#"] = 41, ["W"] = 29, ["D"] = 46, -- the brick wall, a window, the door
	["."] = 49,
}
local PROPS: { [string]: number } = { b = 83 } -- drawn over the floor: barrels
local SOLID = { 2, 3, 4, 14, 16, 26, 27, 28, 29, 41, 46, 83 } -- tiles you cannot walk through
-- Letter → the kind of thing main.luau spawns there.
room.THINGS = { ["@"] = "hero", p = "potion", ["$"] = "chest", s = "slime" } :: { [string]: string }

local cols, rows = #room.ROWS[1], #room.ROWS
local floor: { number } = {}
local props: { number } = {}
local solid: { number } = {}
room.things = {} :: { { kind: string, x: number, y: number } }
for r, line in room.ROWS do
	for c = 1, cols do
		local ch = string.sub(line, c, c)
		local i = (r - 1) * cols + c
		floor[i] = TILES[ch] or 49
		if floor[i] == 49 and (c * 7 + r * 13) % 6 == 0 then
			floor[i] = 50 -- a speckled floor tile now and then
		end
		props[i] = PROPS[ch] or 0
		local blocked = table.find(SOLID, floor[i]) ~= nil or props[i] ~= 0
		solid[i] = if blocked then 1 else 0
		local kind = room.THINGS[ch]
		if kind ~= nil then -- the center of the cell
			table.insert(room.things, { kind = kind, x = (c - 0.5) * room.TILE, y = (r - 0.5) * room.TILE })
		end
	end
end

local function layer(id: number, name: string, data: { number }): any
	return { type = "tiles", id = id, name = name, visible = true, tileset = 1, data = data }
end

room.map = {
	format = "plunge-tilemap",
	version = 1,
	name = "room",
	width = cols,
	height = rows,
	tileWidth = room.TILE,
	tileHeight = room.TILE,
	tilesets = {
		{
			name = "dungeon",
			image = "dungeon", -- assets/dungeon.png, listed under "images" in game.json
			imageWidth = 192,
			imageHeight = 176,
			tileWidth = 16,
			tileHeight = 16,
			columns = 12,
			count = 132,
			solid = SOLID,
		},
	},
	layers = { layer(1, "Floor", floor), layer(2, "Props", props) },
	solid = solid,
}

return room
