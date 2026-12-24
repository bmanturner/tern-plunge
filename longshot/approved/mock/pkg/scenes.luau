--!strict
-- Static mock scenes at a 320x180 virtual resolution, as ui.canvas item lists.
-- Sheets are Kenney's packed tilemaps (no spacing); one tile = a clip around the whole sheet, offset.

local SHEETS = {
	dungeon = { w = 192, h = 176, t = 16, cols = 12 },
	platformer = { w = 360, h = 162, t = 18, cols = 20 },
	chars = { w = 216, h = 72, t = 24, cols = 9 },
	backgrounds = { w = 192, h = 72, t = 24, cols = 8 },
}

local function tile(items: { any }, sheet: string, idx: number, x: number, y: number)
	local s = SHEETS[sheet]
	local col, row = idx % s.cols, idx // s.cols
	items[#items + 1] = { "clip", x, y, s.t, s.t, {
		{ "image", x - col * s.t, y - row * s.t, s.w, s.h, sheet },
	} }
end

local M = {}
M.tile = tile

-- Top-down room (Tiny Dungeon, 16 px): 20 x 11 tiles, 2 px down so the room sits centered in 180.
function M.topdown(): { any }
	local items: { any } = { { "rect", 0, 0, 320, 180, fill = "#472d3c" } }
	local oy = 2
	local floor = {
		"48 48 48 49 48 48 49 48 49 48 49 49 48 48 48 48 48 48",
		"48 48 48 49 48 48 48 49 48 48 48 48 48 48 48 49 49 48",
		"48 48 48 48 48 48 48 48 48 48 48 48 48 48 48 49 48 48",
		"48 48 49 48 48 48 48 48 48 48 48 48 48 48 48 48 49 48",
		"48 48 48 48 48 48 49 48 48 49 49 48 48 48 48 48 49 48",
		"48 48 48 48 48 48 48 48 48 48 48 48 48 48 48 48 49 48",
		"48 48 48 48 48 48 48 49 48 48 48 48 48 48 49 48 49 49",
		"48 48 48 49 49 48 49 48 49 48 48 48 48 48 48 48 48 48",
	}
	for c = 0, 19 do
		local top = if c == 0 then 1 elseif c == 19 then 3 else 2
		tile(items, "dungeon", top, c * 16, oy)
		local wall = if c == 0 then 13 elseif c == 19 then 15 elseif c == 10 then 45 elseif c == 4 or c == 15 then 28 else 40
		tile(items, "dungeon", wall, c * 16, oy + 16)
		local bottom = if c == 0 then 25 elseif c == 19 then 27 else 26
		tile(items, "dungeon", bottom, c * 16, oy + 160)
	end
	for r = 0, 7 do
		local y = oy + 32 + r * 16
		tile(items, "dungeon", 13, 0, y)
		tile(items, "dungeon", 15, 304, y)
		local c = 1
		for id in string.gmatch(floor[r + 1], "%d+") do
			tile(items, "dungeon", tonumber(id) :: number, c * 16, y)
			c += 1
		end
	end
	-- props, hero, enemies, chest (column, row in room tiles)
	for _, o in {
		{ 82, 1, 2 }, { 82, 2, 2 }, { 63, 1, 3 }, { 73, 17, 8 }, { 72, 18, 8 },
		{ 89, 17, 2 },
		{ 97, 9, 6 },
		{ 108, 4, 5 }, { 110, 14, 4 }, { 122, 12, 8 },
	} do
		tile(items, "dungeon", o[1], o[2] * 16, oy + o[3] * 16)
	end
	return items
end

-- Platformer (Pixel Platformer, 18 px tiles, 24 px characters and backgrounds).
function M.platformer(): { any }
	local items: { any } = {}
	-- sky: 24 px background tiles, plain sky, then the cloud/tree band, then the lower fill
	for c = 0, 13 do
		for r = 0, 3 do
			tile(items, "backgrounds", 0, c * 24, r * 24)
		end
		tile(items, "backgrounds", ({ 8, 9, 10, 11 })[c % 4 + 1], c * 24, 96)
		for r = 5, 7 do
			tile(items, "backgrounds", 16, c * 24, r * 24)
		end
	end
	-- ground: left shelf (rows 8-9, cols 0-6), pit (cols 7-8), raised right ground (rows 7-9, cols 9-17)
	for c = 0, 6 do
		tile(items, "platformer", if c == 6 then 23 else 22, c * 18, 144)
		tile(items, "platformer", if c == 6 then 123 else 122, c * 18, 162)
	end
	for c = 9, 17 do
		tile(items, "platformer", if c == 9 then 21 else 22, c * 18, 126)
		tile(items, "platformer", if c == 9 then 121 else 122, c * 18, 144)
		tile(items, "platformer", if c == 9 then 121 else 122, c * 18, 162)
	end
	-- floating platforms
	for _, p in { { 2, 5, 3 }, { 11, 3, 4 } } do
		local c0, row, n = p[1], p[2], p[3]
		for i = 0, n - 1 do
			tile(items, "platformer", if i == 0 then 1 elseif i == n - 1 then 3 else 2, (c0 + i) * 18, row * 18)
		end
	end
	tile(items, "platformer", 10, 7 * 18, 2 * 18) -- question block
	-- decor
	for _, d in { { 124, 0, 7 }, { 125, 4, 7 }, { 85, 5, 7 }, { 126, 16, 6 }, { 128, 13, 6 } } do
		tile(items, "platformer", d[1], d[2] * 18, d[3] * 18)
	end
	-- coins: a row on the low platform, an arc over the pit, two on the high platform
	for _, c in { { 2, 4 }, { 3, 4 }, { 4, 4 }, { 5.9, 5.3 }, { 7.5, 3.3 }, { 9.1, 5.3 }, { 12, 2 }, { 13, 2 } } do
		tile(items, "platformer", 151, math.floor(c[1] * 18), math.floor(c[2] * 18))
	end
	-- hero mid-jump over the pit, one enemy walking on the right ground
	tile(items, "chars", 1, 128, 84)
	tile(items, "chars", 18, 14 * 18, 126 - 24)
	return items
end

return M
