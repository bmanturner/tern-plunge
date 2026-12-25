--!strict
-- Launcher art as ui.canvas item lists, in virtual px (the caller wraps them in the scale transform).
-- Sheets are Kenney's packed tilemaps (no spacing); one tile = a clip around the whole sheet, offset.

local SHEETS: { [string]: { w: number, h: number, t: number, cols: number } } = {
	dungeon = { w = 192, h = 176, t = 16, cols = 12 },
	platformer = { w = 360, h = 162, t = 18, cols = 20 },
	chars = { w = 216, h = 72, t = 24, cols = 9 },
	backgrounds = { w = 192, h = 72, t = 24, cols = 8 },
}

local M = {}

function M.tile(items: { any }, sheet: string, idx: number, x: number, y: number)
	local s = SHEETS[sheet]
	local col, row = idx % s.cols, idx // s.cols
	items[#items + 1] = { "clip", x, y, s.t, s.t, {
		{ "image", x - col * s.t, y - row * s.t, s.w, s.h, sheet },
	} }
end
local tile = M.tile

local function rect(items: { any }, x: number, y: number, w: number, h: number, fill: string)
	items[#items + 1] = { "rect", x, y, w, h, fill = fill }
end

-- Stage: Selected Ink backdrop, a brick strip (Tiny Dungeon wall tile) along the bottom 16 px.
function M.stage(): { any }
	local items: { any } = {}
	rect(items, 0, 0, 320, 180, "#1b1424")
	for c = 0, 19 do
		tile(items, "dungeon", 40, c * 16, 164)
	end
	return items
end

-- Starter scenes, drawn into a w x h box at x, y. `small` picks the thumbnail composition.
local SCENES = {}

function SCENES.blank(items: { any }, w: number, h: number, small: boolean)
	rect(items, 0, 0, w, h, "#dff6f5")
	local cx = w // 2
	local gy = if small then h - 12 else h - 26
	tile(items, "platformer", 6, cx - 9, gy) -- one crate
	tile(items, "chars", 0, cx - 12, gy - 24) -- one hero on it
end

function SCENES.topdown(items: { any }, w: number, h: number, small: boolean)
	rect(items, 0, 0, w, h, "#472d3c")
	local floor = { 48, 48, 49, 48, 48, 48, 49, 48, 48, 49, 48 }
	for c = 0, (w - 1) // 16 do
		tile(items, "dungeon", if c == 3 then 45 else 40, c * 16, 0)
		for r = 1, (h - 1) // 16 do
			tile(items, "dungeon", floor[(c + r * 3) % #floor + 1], c * 16, r * 16)
		end
	end
	if small then
		tile(items, "dungeon", 89, 6, 18) -- chest
		tile(items, "dungeon", 97, 36, 24) -- hero
		tile(items, "dungeon", 108, 62, 20) -- slime
	else
		tile(items, "dungeon", 29, 16, 0) -- banner on the wall
		tile(items, "dungeon", 29, 112, 0)
		tile(items, "dungeon", 82, 144, 16) -- barrels
		tile(items, "dungeon", 82, 144, 32)
		tile(items, "dungeon", 89, 16, 24) -- chest
		tile(items, "dungeon", 97, 76, 46) -- hero
		tile(items, "dungeon", 108, 118, 62) -- slimes
		tile(items, "dungeon", 108, 40, 70)
		tile(items, "dungeon", 42, 100, 30) -- rubble
	end
end

function SCENES.platformer(items: { any }, w: number, h: number, small: boolean)
	local band = if small then h - 34 else h - 48
	for c = 0, (w - 1) // 24 do
		for y = band - 24, -23, -24 do
			tile(items, "backgrounds", 0, c * 24, y)
		end
		tile(items, "backgrounds", ({ 8, 9, 10, 11 })[c % 4 + 1], c * 24, band)
		tile(items, "backgrounds", 16, c * 24, band + 24)
	end
	local gy = if small then h - 14 else h - 32
	local last = (w - 1) // 18
	for c = 0, last do
		tile(items, "platformer", if c == 0 then 21 elseif c == last then 23 else 22, c * 18, gy)
		tile(items, "platformer", if c == 0 then 121 elseif c == last then 123 else 122, c * 18, gy + 18)
	end
	if small then
		tile(items, "platformer", 151, 34, 6) -- coins
		tile(items, "platformer", 151, 50, 6)
		tile(items, "chars", 0, 8, gy - 24) -- hero
		tile(items, "chars", 18, 58, gy - 24) -- one enemy
	else
		-- the top centre stays sky: an own game's name sits there
		for i = 0, 2 do
			tile(items, "platformer", if i == 0 then 1 elseif i == 2 then 3 else 2, 108 + i * 18, 36)
		end
		for _, x in { 111, 129, 147 } do
			tile(items, "platformer", 151, x, 20)
		end
		tile(items, "platformer", 10, 34, 20) -- question block over the hero
		tile(items, "platformer", 86, 6, gy - 18) -- signpost
		tile(items, "chars", 0, 30, gy - 24) -- hero
		tile(items, "chars", 18, 76, gy - 24) -- one enemy
	end
end

-- Tiny: 160x90 games, so its art is drawn at 2x (chunky pixels) inside the box.
function SCENES.tiny(items: { any }, w: number, h: number, small: boolean)
	rect(items, 0, 0, w, h, "#472d3c")
	local inner: { any } = {}
	local iw, ih = w // 2, h // 2
	local gy = if small then ih - 7 else ih - 14
	for c = 0, (iw - 1) // 16 do
		tile(inner, "dungeon", 40, c * 16, gy)
		tile(inner, "dungeon", 40, c * 16, gy + 16)
	end
	if small then
		tile(inner, "dungeon", 85, 4, gy - 16)
		tile(inner, "dungeon", 120, 24, gy - 18)
	else
		tile(inner, "dungeon", 85, 14, gy - 16)
		tile(inner, "dungeon", 114, 40, gy - 16)
		tile(inner, "dungeon", 120, 60, 4)
	end
	items[#items + 1] = { "transform", { 2, 0, 0, 2, 0, 0 }, inner }
end

-- One starter scene clipped into the box at x, y.
function M.starter(items: { any }, kind: string, x: number, y: number, w: number, h: number, small: boolean)
	local inner: { any } = {}
	SCENES[kind](inner, w, h, small)
	items[#items + 1] = { "clip", x, y, w, h, { { "transform", { 1, 0, 0, 1, x, y }, inner } } }
end

-- Preview contents (170 x 96).
M.PW, M.PH = 170, 96

function M.shot(name: string): { any }
	return { { "image", 0, 0, M.PW, M.PH, name } }
end

function M.full(kind: string): { any }
	local items: { any } = {}
	M.starter(items, kind, 0, 0, M.PW, M.PH, false)
	return items
end

-- The four starters as a 2 x 2 grid of thumbnails (83 x 46, 4 px apart).
M.THUMB = { w = 83, h = 46, gap = 4 }
M.STARTERS = { "blank", "topdown", "platformer", "tiny" }
function M.thumbs(): { any }
	local items: { any } = { { "rect", 0, 0, M.PW, M.PH, fill = "#0b0810" } }
	local t = M.THUMB
	for i, kind in M.STARTERS do
		local c, r = (i - 1) % 2, (i - 1) // 2
		M.starter(items, kind, c * (t.w + t.gap), r * (t.h + t.gap), t.w, t.h, true)
	end
	return items
end

-- A text page (tutorial, agent prompt): the dungeon title clear behind element text.
function M.page(): { any }
	return { { "rect", 0, 0, M.PW, M.PH, fill = "#0b0810" } }
end

-- Caption icons (18 x 18 slot; 16 px dungeon tiles sit 1 px in).
function M.icon(sheet: string, idx: number): { any }
	local items: { any } = {}
	local o = if sheet == "dungeon" then 1 else 0
	tile(items, sheet, idx, o, o)
	return items
end

return M
