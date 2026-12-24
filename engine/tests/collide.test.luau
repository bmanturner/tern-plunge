--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local collide = require("../src/collide")
t.guard(collide)
t.guard(plunge.registry.get("collide"))

local function entered(config: { [string]: any }?): (any, any)
	local game = plunge.game(config or {})
	game:scene("s")
	game:step()
	return game, game:current()
end

-- A tile grid from rows of text ("#" = solid); outside the map is solid.
local function grid(rows: { string }, size: number?): any
	local tile = size or 16
	return {
		tileWidth = tile,
		tileHeight = tile,
		width = #rows[1],
		height = #rows,
		solidAt = function(self: any, tx: number, ty: number): boolean
			if tx < 0 or ty < 0 or tx >= self.width or ty >= self.height then
				return true
			end
			return string.sub(rows[ty + 1], tx + 1, tx + 1) == "#"
		end,
	}
end

-- Room: 10×6 tiles of 16 px (160×96), walls all round, a pillar at tile (5, 3) = box (80, 48, 16, 16).
local ROOM = {
	"##########",
	"#........#",
	"#........#",
	"#....#...#",
	"#........#",
	"##########",
}

local function ids(iter: any, list: any, i0: any): { number }
	local out = {}
	for _, e in iter, list, i0 do
		table.insert(out, e.id)
	end
	return out
end

-- The documented shape of an entity's hitbox, computed independently of the module.
local function shape(e: any): (boolean, number, number, number, number)
	local hb = e.hitbox
	if hb.r ~= nil then
		return true, e.x + (hb.ox or 0), e.y + (hb.oy or 0), hb.r, hb.r
	end
	return false, e.x + (hb.ox or 0) - hb.w * 0.5, e.y + (hb.oy or 0) - hb.h * 0.5, hb.w, hb.h
end

----------------------------------------------------------------------------------------------------
-- Geometry

t.test("boxBox: overlap, containment; touching edges and corners do not overlap", function()
	t.eq(collide.boxBox(0, 0, 10, 10, 5, 5, 10, 10), true)
	t.eq(collide.boxBox(0, 0, 10, 10, 2, 2, 3, 3), true)
	t.eq(collide.boxBox(0, 0, 10, 10, 10, 0, 10, 10), false)
	t.eq(collide.boxBox(0, 0, 10, 10, 0, 10, 10, 10), false)
	t.eq(collide.boxBox(0, 0, 10, 10, 10, 10, 5, 5), false)
	t.eq(collide.boxBox(0, 0, 10, 10, -10, 0, 10, 10), false)
	t.eq(collide.boxBox(0, 0, 10, 10, 9.999, 0, 10, 10), true)
	t.eq(collide.boxBox(0, 0, 10, 10, 20, 20, 5, 5), false)
end)

t.test("boxBoxMTV pushes A out along the axis of least overlap", function()
	local dx, dy = collide.boxBoxMTV(0, 0, 10, 10, 8, 2, 10, 10)
	t.eq({ dx, dy }, { -2, 0 })
	dx, dy = collide.boxBoxMTV(0, 0, 10, 10, 1, 8, 10, 10)
	t.eq({ dx, dy }, { 0, -2 })
	dx, dy = collide.boxBoxMTV(10, 10, 10, 10, 0, 0, 12, 13)
	t.eq({ dx, dy }, { 2, 0 })
	dx, dy = collide.boxBoxMTV(0, 0, 10, 10, 10, 0, 10, 10)
	t.eq({ dx, dy }, { 0, 0 })
	dx, dy = collide.boxBoxMTV(0, 0, 10, 10, 0, 0, 10, 10)
	t.eq({ dx, dy }, { 10, 0 })
	-- After applying the MTV the boxes only touch.
	local ax, ay = 3, 4
	dx, dy = collide.boxBoxMTV(ax, ay, 10, 10, 8, 6, 10, 10)
	t.eq(collide.boxBox(ax + dx, ay + dy, 10, 10, 8, 6, 10, 10), false)
end)

t.test("circleCircle and its MTV; tangent circles do not overlap", function()
	t.eq(collide.circleCircle(0, 0, 5, 10, 0, 5), false)
	t.eq(collide.circleCircle(0, 0, 5, 9, 0, 5), true)
	t.eq(collide.circleCircle(0, 0, 5, 6, 8, 5), false)
	t.eq(collide.circleCircle(0, 0, 5, 6, 7.9, 5), true)
	local dx, dy = collide.circleCircleMTV(0, 0, 5, 8, 0, 5)
	t.near(dx, -2)
	t.near(dy, 0)
	dx, dy = collide.circleCircleMTV(0, 0, 5, 3, 4, 5)
	t.near(dx, -3)
	t.near(dy, -4)
	dx, dy = collide.circleCircleMTV(1, 1, 2, 1, 1, 3)
	t.eq({ dx, dy }, { 5, 0 })
	dx, dy = collide.circleCircleMTV(0, 0, 5, 10, 0, 5)
	t.eq({ dx, dy }, { 0, 0 })
end)

t.test("circleBox and its MTV, including corners and centres inside", function()
	t.eq(collide.circleBox(15, 5, 5, 0, 0, 10, 10), false) -- tangent to the right edge
	t.eq(collide.circleBox(14, 5, 5, 0, 0, 10, 10), true)
	t.eq(collide.circleBox(13, 13, 4, 0, 0, 10, 10), false) -- near the corner but outside
	t.eq(collide.circleBox(13, 13, 5, 0, 0, 10, 10), true)
	t.eq(collide.circleBox(5, 5, 1, 0, 0, 10, 10), true)
	local dx, dy = collide.circleBoxMTV(14, 5, 5, 0, 0, 10, 10)
	t.near(dx, 1)
	t.near(dy, 0)
	dx, dy = collide.circleBoxMTV(2, 5, 1, 0, 0, 10, 10)
	t.eq({ dx, dy }, { -3, 0 })
	dx, dy = collide.circleBoxMTV(5, 9, 1, 0, 0, 10, 10)
	t.eq({ dx, dy }, { 0, 2 })
	dx, dy = collide.circleBoxMTV(15, 5, 5, 0, 0, 10, 10)
	t.eq({ dx, dy }, { 0, 0 })
end)

t.test("points: boxes are half-open, circles open", function()
	t.eq(collide.pointBox(0, 0, 0, 0, 10, 10), true)
	t.eq(collide.pointBox(9.99, 9.99, 0, 0, 10, 10), true)
	t.eq(collide.pointBox(10, 5, 0, 0, 10, 10), false)
	t.eq(collide.pointBox(5, 10, 0, 0, 10, 10), false)
	t.eq(collide.pointBox(-0.01, 5, 0, 0, 10, 10), false)
	t.eq(collide.pointCircle(5, 0, 0, 0, 5), false)
	t.eq(collide.pointCircle(4.9, 0, 0, 0, 5), true)
	t.eq(collide.pointCircle(3, 4, 0, 0, 5), false)
end)

t.test("segmentBox: entry time and normal; grazing and end-touching miss", function()
	local tt, nx, ny = collide.segmentBox(-10, 5, 10, 5, 0, 0, 10, 10)
	t.eq({ tt, nx, ny }, { 0.5, -1, 0 })
	tt, nx, ny = collide.segmentBox(20, 5, 0, 5, 0, 0, 10, 10)
	t.eq({ tt, nx, ny }, { 0.5, 1, 0 })
	tt, nx, ny = collide.segmentBox(5, -10, 5, 10, 0, 0, 10, 10)
	t.eq({ tt, nx, ny }, { 0.5, 0, -1 })
	tt, nx, ny = collide.segmentBox(5, 30, 5, 0, 0, 0, 10, 10)
	t.eq({ tt, nx, ny }, { 2 / 3, 0, 1 })
	t.eq(collide.segmentBox(-10, 0, 20, 0, 0, 0, 10, 10), nil) -- along the top edge
	t.eq(collide.segmentBox(-10, 5, 0, 5, 0, 0, 10, 10), nil) -- ends on the face
	t.eq(collide.segmentBox(-5, 5, 5, -5, 0, 0, 10, 10), nil) -- through the corner only
	t.eq(collide.segmentBox(-10, 20, 20, 20, 0, 0, 10, 10), nil)
	t.eq(collide.segmentBox(-10, 5, -20, 5, 0, 0, 10, 10), nil) -- pointing away
	tt, nx, ny = collide.segmentBox(5, 5, 20, 5, 0, 0, 10, 10)
	t.eq({ tt, nx, ny }, { 0, 0, 0 }) -- starts inside
	tt = collide.segmentBox(5, 5, 5, 5, 0, 0, 10, 10)
	t.eq(tt, 0)
	t.eq(collide.segmentBox(15, 5, 15, 5, 0, 0, 10, 10), nil)
end)

t.test("segmentCircle: entry time and normal; tangents miss", function()
	local tt, nx, ny = collide.segmentCircle(-10, 0, 10, 0, 0, 0, 5)
	t.near(tt :: number, 0.25)
	t.near(nx, -1)
	t.near(ny, 0)
	tt, nx, ny = collide.segmentCircle(0, -20, 0, 0, 0, 0, 5)
	t.near(tt :: number, 0.75)
	t.near(nx, 0)
	t.near(ny, -1)
	t.eq(collide.segmentCircle(-10, 5, 10, 5, 0, 0, 5), nil)
	t.eq(collide.segmentCircle(10, 0, 20, 0, 0, 0, 5), nil)
	t.eq(collide.segmentCircle(-10, 0, -5, 0, 0, 0, 5), nil)
	tt, nx, ny = collide.segmentCircle(1, 1, 20, 0, 0, 0, 5)
	t.eq({ tt, nx, ny }, { 0, 0, 0 })
end)

----------------------------------------------------------------------------------------------------
-- Entities and the spatial grid

t.test("overlaps finds coins by kind or tag, in id order, touching excluded", function()
	local _, s = entered()
	local hero = s:spawn("hero", { x = 50, y = 50, hitbox = { w = 10, h = 10 } })
	local c1 = s:spawn("coin", { x = 54, y = 50, hitbox = { r = 2 } })
	s:spawn("coin", { x = 60, y = 50, hitbox = { w = 10, h = 10 } }) -- touches the hero's right edge
	local c3 = s:spawn("gem", { x = 40, y = 40, hitbox = { w = 12, h = 12 }, tags = { "coin" } })
	local rock = s:spawn("rock", { x = 50, y = 45, hitbox = { w = 2, h = 2 } })
	s:spawn("ghost", { x = 50, y = 50 }) -- no hitbox
	t.eq(ids(s:overlaps(hero, "coin")), { c1.id, c3.id })
	t.eq(ids(s:overlaps(hero)), { c1.id, c3.id, rock.id })
	t.eq(s:firstOverlap(hero, "coin"), c1)
	t.eq(s:firstOverlap(hero, "nothing"), nil)
	t.eq(collide.overlap(hero, c1), true)
	t.errors(function()
		s:overlaps(s:named("x") or s:spawn("plain"))
	end, "has no hitbox")
end)

t.test("offsets, circles and parented entities use world positions", function()
	local _, s = entered()
	local parent = s:spawn("ship", { x = 100, y = 100 })
	local gun = s:spawn("gun", { parent = parent, x = 20, y = 0, hitbox = { w = 4, h = 4, ox = 2 } })
	local x, y, w, h = collide.bounds(gun)
	t.eq({ x, y, w, h }, { 120, 98, 4, 4 })
	t.eq(ids(s:queryPoint(121, 99)), { gun.id })
	t.eq(ids(s:queryPoint(119.5, 99)), {})
	local orb = s:spawn("orb", { x = 10, y = 10, hitbox = { r = 5, oy = 10 } })
	x, y, w, h = collide.bounds(orb)
	t.eq({ x, y, w, h }, { 5, 15, 10, 10 })
	t.eq(ids(s:queryPoint(10, 20)), { orb.id })
	t.eq(ids(s:queryPoint(6, 16)), {}) -- inside the bounding box, outside the circle
	t.eq(ids(s:queryCircle(10, 10, 5)), {}) -- tangent
	t.eq(ids(s:queryCircle(10, 10, 5.1)), { orb.id })
	t.eq(ids(s:queryRect(0, 0, 200, 200, "gun")), { gun.id })
end)

t.test("bad hitboxes and a bad cell size are refused", function()
	local _, s = entered()
	t.errors(function()
		s:spawn("x", { hitbox = { w = 3 } })
	end, "spawn x: hitbox must be { w, h, ox?, oy? }")
	t.errors(function()
		s:spawn("x", { hitbox = { r = -1 } })
	end, "hitbox must be")
	t.errors(function()
		plunge.game({ collide = { cell = 0 } })
	end, "config.collide.cell must be a positive number")
end)

local function field(s: any, seed: number, count: number)
	local r = plunge.rng.new(seed)
	for i = 1, count do
		local whole = r:chance(0.5)
		local x = if whole then r:int(0, 640) else r:float(0, 640)
		local y = if whole then r:int(0, 480) else r:float(0, 480)
		local hb: any
		if r:chance(0.3) then
			hb = { r = if whole then r:int(1, 30) else r:float(1, 30) }
		elseif r:chance(0.05) then
			hb = { w = r:int(80, 200), h = r:int(80, 200) }
		else
			hb = { w = r:int(1, 60), h = r:int(1, 60), ox = r:int(-5, 5), oy = r:int(-5, 5) }
		end
		s:spawn(r:pick({ "a", "b", "c" }), { x = x, y = y, hitbox = hb, tags = if r:chance(0.2) then { "t" } else nil })
		if i % 50 == 0 then
			s:spawn("bare", { x = x, y = y })
		end
	end
end

local function bruteRect(s: any, x: number, y: number, w: number, h: number, q: string?): { number }
	local out = {}
	for _, e in s:each(q) do
		if e.hitbox then
			local c, a, b, sw, sh = shape(e)
			if (c and collide.circleBox(a, b, sw, x, y, w, h)) or (not c and collide.boxBox(x, y, w, h, a, b, sw, sh)) then
				table.insert(out, e.id)
			end
		end
	end
	return out
end

local function bruteCircle(s: any, x: number, y: number, rr: number, q: string?): { number }
	local out = {}
	for _, e in s:each(q) do
		if e.hitbox then
			local c, a, b, sw, sh = shape(e)
			if (c and collide.circleCircle(x, y, rr, a, b, sw)) or (not c and collide.circleBox(x, y, rr, a, b, sw, sh)) then
				table.insert(out, e.id)
			end
		end
	end
	return out
end

local function brutePoint(s: any, x: number, y: number): { number }
	local out = {}
	for _, e in s:each() do
		if e.hitbox then
			local c, a, b, sw, sh = shape(e)
			if (c and collide.pointCircle(x, y, a, b, sw)) or (not c and collide.pointBox(x, y, a, b, sw, sh)) then
				table.insert(out, e.id)
			end
		end
	end
	return out
end

local function bruteOverlaps(s: any, e: any, q: string?): { number }
	local out = {}
	for _, o in s:each(q) do
		if o ~= e and collide.overlap(e, o) then
			table.insert(out, o.id)
		end
	end
	return out
end

local function bruteRay(s: any, x1: number, y1: number, x2: number, y2: number): (number?, number?)
	local bestT = math.huge
	local best: number? = nil
	for _, e in s:each() do
		if e.hitbox then
			local c, a, b, sw, sh = shape(e)
			local tt: number?
			if c then
				tt = collide.segmentCircle(x1, y1, x2, y2, a, b, sw)
			else
				tt = collide.segmentBox(x1, y1, x2, y2, a, b, sw, sh)
			end
			if tt ~= nil and tt < bestT then
				bestT, best = tt, e.id
			end
		end
	end
	if best == nil then
		return nil, nil
	end
	return best, bestT
end

local function compareAll(s: any, r: any)
	for _ = 1, 60 do
		local whole = r:chance(0.5)
		local x = if whole then r:int(-50, 700) else r:float(-50, 700)
		local y = if whole then r:int(-50, 520) else r:float(-50, 520)
		local w = if whole then r:int(0, 120) else r:float(0, 120)
		local h = if whole then r:int(0, 120) else r:float(0, 120)
		local q = r:pick({ "a", "b", "t", "none" })
		t.eq(ids(s:queryRect(x, y, w, h)), bruteRect(s, x, y, w, h), "queryRect")
		t.eq(ids(s:queryRect(x, y, w, h, q)), bruteRect(s, x, y, w, h, q), "queryRect q")
		t.eq(ids(s:queryCircle(x, y, w * 0.5, q)), bruteCircle(s, x, y, w * 0.5, q), "queryCircle")
		t.eq(ids(s:queryPoint(x, y)), brutePoint(s, x, y), "queryPoint")
		local x2 = if whole then r:int(-50, 700) else r:float(-50, 700)
		local y2 = if whole then r:int(-50, 520) else r:float(-50, 520)
		local id, tt = bruteRay(s, x, y, x2, y2)
		local hit = s:raycast(x, y, x2, y2)
		if id == nil then
			t.eq(hit, nil, "raycast miss")
		else
			t.truthy(hit ~= nil, "raycast hit")
			t.eq(hit.entity.id, id, "raycast entity")
			t.eq(hit.t, tt, "raycast t")
		end
	end
	t.eq(ids(s:queryRect(-100, -100, 1000, 1000)), bruteRect(s, -100, -100, 1000, 1000), "whole field")
	for _, e in s:each() do
		if e.hitbox and e.id % 7 == 0 then
			t.eq(ids(s:overlaps(e)), bruteOverlaps(s, e), "overlaps")
			t.eq(ids(s:overlaps(e, "b")), bruteOverlaps(s, e, "b"), "overlaps b")
		end
	end
end

t.test("grid queries match brute force on 500 random entities (same results, same order)", function()
	for _, cell in { 32, 13, 100 } do
		local game, s = entered({ collide = { cell = cell } })
		field(s, 7 + cell, 500)
		local r = plunge.rng.new(cell)
		compareAll(s, r)
		-- Move everything, remove some, step: the grid follows.
		for _, e in s:each() do
			e.x += r:float(-40, 40)
			e.y += r:int(-40, 40)
			if r:chance(0.1) then
				e:remove()
			end
		end
		game:step()
		compareAll(s, r)
		-- Removed (not yet dropped) entities are left out at once.
		for _, e in s:each() do
			if r:chance(0.1) then
				e:remove()
			end
		end
		compareAll(s, r)
	end
end)

t.test("removal during iteration skips removed entities; nested queries work", function()
	local _, s = entered()
	local hero = s:spawn("hero", { x = 0, y = 0, hitbox = { w = 100, h = 100 } })
	local coins = {}
	for i = 1, 5 do
		coins[i] = s:spawn("coin", { x = i * 5, y = 0, hitbox = { r = 3 } })
	end
	local seen = {}
	for _, coin in s:overlaps(hero, "coin") do
		table.insert(seen, coin.id)
		coin:remove()
		if coin == coins[2] then
			coins[3]:remove()
		end
		local inner = ids(s:overlaps(hero, "coin"))
		t.truthy(table.find(inner, coin.id) == nil, "removed coin not found again")
	end
	t.eq(seen, { coins[1].id, coins[2].id, coins[4].id, coins[5].id })
	t.eq(ids(s:overlaps(hero, "coin")), {})
	-- A loop left with break does not disturb later queries.
	local c = s:spawn("coin", { x = 1, y = 1, hitbox = { r = 1 } })
	local d = s:spawn("coin", { x = 2, y = 2, hitbox = { r = 1 } })
	for _, e in s:queryRect(0, 0, 10, 10, "coin") do
		t.eq(e, c)
		break
	end
	t.eq(ids(s:queryRect(0, 0, 10, 10, "coin")), { c.id, d.id })
end)

t.test("the grid picks up spawns and moves between steps", function()
	local _, s = entered()
	local hero = s:spawn("hero", { x = 50, y = 50, hitbox = { w = 10, h = 10 } })
	t.eq(ids(s:overlaps(hero)), {})
	local coin = s:spawn("coin", { x = 52, y = 50, hitbox = { r = 2 } })
	t.eq(ids(s:overlaps(hero)), { coin.id }) -- spawned after the grid was built
	local far = s:spawn("coin", { x = 500, y = 500, hitbox = { r = 2 } })
	s:moveAndCollide(far, -446, -450)
	t.eq({ far.x, far.y }, { 54, 50 })
	t.eq(ids(s:overlaps(hero)), { coin.id, far.id }) -- moved by moveAndCollide
	local other = s:spawn("coin", { x = 900, y = 900, hitbox = { r = 2 } })
	t.eq(ids(s:queryRect(0, 0, 100, 100)), { hero.id, coin.id, far.id })
	other.x, other.y = 50, 50
	s:refreshCollisions()
	t.eq(ids(s:overlaps(hero)), { coin.id, far.id, other.id })
	hero.hitbox = nil
	other.x = 52
	s:refreshCollisions()
	t.eq(ids(s:queryPoint(52, 50)), { coin.id, other.id })
end)

t.test("queries run in a scene step the way the sketch reads", function()
	local game = plunge.game({})
	local level = game:scene("level")
	local picked = 0
	function level.enter(self: any)
		self.hero = self:spawn("hero", { x = 0, y = 10, hitbox = { w = 10, h = 14 } })
		for i = 1, 3 do
			self:spawn("coin", { x = i * 20, y = 10, hitbox = { r = 4 } })
		end
	end
	function level.step(self: any, _dt: number)
		self.hero.x += 2
		for _, coin in self:overlaps(self.hero, "coin") do
			coin:remove()
			picked += 1
		end
	end
	local run = plunge.headless(game, { seed = 1 })
	run:steps(40)
	t.eq(picked, 3)
	t.eq(run:scene():count("coin"), 0)
end)

----------------------------------------------------------------------------------------------------
-- Tiles

local function room(rows: { string }?): (any, any)
	local game, s = entered()
	s.grids = { grid(rows or ROOM) }
	return game, s
end

t.test("solidAt, boxHitsTiles and circleHitsTiles", function()
	local _, s = room()
	t.eq(s:solidAt(0, 0), true)
	t.eq(s:solidAt(16, 16), false)
	t.eq(s:solidAt(15.99, 16), true)
	t.eq(s:solidAt(80, 48), true)
	t.eq(s:solidAt(96, 48), false)
	t.eq(s:solidAt(-5, 20), true) -- outside the map (this grid says solid)
	t.eq(s:boxHitsTiles(16, 16, 16, 16), false) -- fills a free tile, touching the walls
	t.eq(s:boxHitsTiles(15, 16, 16, 16), true)
	t.eq(s:boxHitsTiles(16, 16, 64, 64), false) -- touches the pillar's left edge
	t.eq(s:boxHitsTiles(16, 16, 64.5, 64), true)
	t.eq(s:circleHitsTiles(40, 40, 8), false)
	t.eq(s:circleHitsTiles(24, 24, 8), false) -- tangent to two walls
	t.eq(s:circleHitsTiles(24, 24, 8.5), true)
	t.eq(s:circleHitsTiles(76, 44, 5), false) -- the pillar's corner is just out of reach
	t.eq(s:circleHitsTiles(77, 45, 5), true)
	local _, empty = entered()
	t.eq(empty:solidAt(0, 0), false)
	t.eq(empty:boxHitsTiles(0, 0, 10, 10), false)
	-- A grid placed at x = 160: everything shifts with it.
	local _, o = room()
	o.grids[1].x = 160
	t.eq(o:solidAt(170, 20), true)
	t.eq(o:solidAt(180, 20), false)
	t.eq(o:boxHitsTiles(176, 16, 16, 16), false)
	t.eq(o:circleHitsTiles(184, 24, 8.5), true)
	local h = o:raycast(184, 40, 400, 40, { entities = false })
	t.near(h.x, 304)
	local e = o:spawn("e", { x = 184, y = 40, hitbox = { w = 8, h = 8 } })
	o:moveAndCollide(e, 200, 0)
	t.eq(e.x, 300)
end)

t.test("moveAndCollide stops at a wall and slides along the floor", function()
	local _, s = room()
	local hero = s:spawn("hero", { x = 40, y = 72, hitbox = { w = 8, h = 8 } })
	local mx, my, hx, hy = s:moveAndCollide(hero, 200, 0)
	t.eq({ mx, my, hx, hy }, { 100, 0, true, false })
	t.eq(hero.x, 140)
	mx, my, hx, hy = s:moveAndCollide(hero, 5, 0)
	t.eq({ mx, my, hx, hy }, { 0, 0, true, false })
	-- Standing on the floor (bottom edge at y = 80) and walking left with gravity.
	hero.x, hero.y = 100, 76
	for _ = 1, 30 do
		mx, my, hx, hy = s:moveAndCollide(hero, -1.3, 0.7)
		t.eq({ my, hx, hy }, { 0, false, true })
		t.near(mx, -1.3)
	end
	t.near(hero.x, 100 - 39)
	t.eq(hero.y, 76)
	t.eq(s:boxHitsTiles(collide.bounds(hero)), false)
end)

t.test("moveAndCollide does not tunnel at three tiles per step", function()
	local _, s = room({
		"############",
		"#....#.....#",
		"#....#.....#",
		"############",
	})
	local hero = s:spawn("hero", { x = 24, y = 24, hitbox = { w = 8, h = 8 } })
	for _ = 1, 10 do
		s:moveAndCollide(hero, 48, 0)
		t.truthy(hero.x <= 76, "never past the wall")
	end
	t.eq(hero.x, 76)
	local bullet = s:spawn("bullet", { x = 120, y = 24, hitbox = { w = 2, h = 2 } })
	local mx, _, hx = s:moveAndCollide(bullet, -1000, 0)
	t.eq({ mx, hx }, { -23, true })
	t.eq(bullet.x, 97)
	local faller = s:spawn("faller", { x = 120, y = 20, hitbox = { r = 3 } })
	local _, my, _, hy = s:moveAndCollide(faller, 0, 500)
	t.near(my, 25)
	t.eq(hy, true)
	t.near(faller.y, 45) -- a circle moves as its bounding box: its bottom stops at the floor (y = 48)
end)

t.test("moveAndCollide corner cases", function()
	local _, s = room()
	-- Into a room corner diagonally: both axes stop.
	local a = s:spawn("a", { x = 40, y = 40, hitbox = { w = 8, h = 8 } })
	local mx, my, hx, hy = s:moveAndCollide(a, -96, -96)
	t.eq({ mx, my, hx, hy }, { -20, -20, true, true })
	t.eq({ a.x, a.y }, { 20, 20 })
	-- Diagonally onto the pillar's top-left corner: lands on top of it, x keeps going.
	local b = s:spawn("b", { x = 70, y = 38, hitbox = { w = 8, h = 8 } })
	mx, my, hx, hy = s:moveAndCollide(b, 10, 10)
	t.eq({ mx, my, hx, hy }, { 10, 6, false, true })
	t.eq({ b.x, b.y }, { 80, 44 })
	-- Exactly flush with a wall: moving along it is free, moving into it is not.
	local c = s:spawn("c", { x = 20, y = 50, hitbox = { w = 8, h = 8 } })
	mx, my, hx, hy = s:moveAndCollide(c, 0, 10)
	t.eq({ mx, my, hx, hy }, { 0, 10, false, false })
	mx, my, hx, hy = s:moveAndCollide(c, -3, 0)
	t.eq({ mx, my, hx, hy }, { 0, 0, true, false })
	-- Already inside a solid tile: it can leave, it is not pulled deeper.
	local d = s:spawn("d", { x = 86, y = 56, hitbox = { w = 4, h = 4 } })
	mx, my, hx, hy = s:moveAndCollide(d, 24, 0)
	t.eq({ mx, my, hx, hy }, { 24, 0, false, false })
	-- No move at all.
	mx, my, hx, hy = s:moveAndCollide(d, 0, 0)
	t.eq({ mx, my, hx, hy }, { 0, 0, false, false })
	t.errors(function()
		s:moveAndCollide(s:spawn("bare"), 1, 0)
	end, "moveAndCollide: bare")
end)

t.test("moveAndCollide against solid entities", function()
	local _, s = entered()
	local hero = s:spawn("hero", { x = 0, y = 0, hitbox = { w = 10, h = 10 } })
	local crate = s:spawn("crate", { x = 40, y = 0, solid = true, hitbox = { w = 20, h = 20 } })
	s:spawn("decor", { x = 20, y = 0, hitbox = { w = 4, h = 4 } }) -- not solid
	local mx, _, hx = s:moveAndCollide(hero, 100, 0)
	t.eq({ mx, hx }, { 25, true })
	t.eq(hero.x, 25) -- the right edge meets the crate's left edge at 30
	-- Thin solid wall, fast mover, no tiles: still stops.
	local wall = s:spawn("wall", { x = 200, y = 0, solid = true, hitbox = { w = 1, h = 50 } })
	local bullet = s:spawn("bullet", { x = 100, y = 0, hitbox = { r = 1 } })
	mx = s:moveAndCollide(bullet, 1000, 0)
	t.eq(mx, 98.5)
	-- Overlapping a solid entity does not trap: moving away works.
	hero.x = 40
	mx, _, hx = s:moveAndCollide(hero, -50, 0)
	t.eq({ mx, hx }, { -50, false })
	t.eq(crate.alive and wall.alive, true)
	-- Removed solid entities no longer block.
	crate:remove()
	hero.x = 0
	mx = s:moveAndCollide(hero, 100, 0)
	t.eq(mx, 100)
end)

t.test("moveAndCollide moves a child through its parent's transform", function()
	local _, s = entered()
	local parent = s:spawn("ship", { x = 10, y = 0, scale = 2 })
	local child = s:spawn("pod", { parent = parent, x = 0, y = 0, hitbox = { w = 2, h = 2 } })
	s:moveAndCollide(child, 10, 4)
	t.near(child.x, 5)
	t.near(child.y, 2)
	local wx, wy = child:world()
	t.near(wx, 20)
	t.near(wy, 4)
end)

t.test("raycast against tiles and entities", function()
	local _, s = room()
	local hit = s:raycast(24, 40, 200, 40)
	t.truthy(hit ~= nil)
	local h = hit :: any
	t.near(h.x, 144)
	t.near(h.y, 40)
	t.eq({ h.nx, h.ny, h.tx, h.ty, h.entity }, { -1, 0, 9, 2, nil })
	t.eq(h.grid, s.grids[1])
	h = s:raycast(24, 56, 200, 56) :: any
	t.near(h.x, 80)
	t.eq({ h.tx, h.ty }, { 5, 3 })
	h = s:raycast(40, 70, 40, 0) :: any
	t.near(h.y, 16)
	t.eq({ h.nx, h.ny }, { 0, 1 })
	t.eq(s:raycast(24, 40, 100, 40), nil) -- free line of sight
	t.eq(s:raycast(24, 40, 144, 40), nil) -- ends on the wall face: touching is not hitting
	-- Entities in front of the wall.
	local shooter = s:spawn("player", { x = 24, y = 56, hitbox = { w = 8, h = 8 } })
	local enemy = s:spawn("enemy", { x = 60, y = 56, hitbox = { w = 8, h = 8 } })
	local friend = s:spawn("friend", { x = 40, y = 56, hitbox = { r = 4 } })
	h = s:raycast(24, 56, 200, 56) :: any
	t.eq(h.entity, shooter) -- starts inside the shooter
	t.eq({ h.t, h.nx, h.ny }, { 0, 0, 0 })
	h = s:raycast(24, 56, 200, 56, { ignore = shooter }) :: any
	t.eq(h.entity, friend)
	t.near(h.x, 36)
	t.eq(h.grid, nil)
	h = s:raycast(24, 56, 200, 56, { ignore = shooter, query = "enemy" }) :: any
	t.eq(h.entity, enemy)
	t.near(h.x, 56)
	t.eq({ h.nx, h.ny }, { -1, 0 })
	h = s:raycast(24, 56, 200, 56, { ignore = shooter, entities = false }) :: any
	t.eq({ h.tx, h.ty }, { 5, 3 })
	h = s:raycast(24, 56, 200, 56, { ignore = shooter, query = "nobody" }) :: any
	t.eq({ h.tx, h.ty }, { 5, 3 })
	h = s:raycast(24, 56, 200, 56, { ignore = shooter, tiles = false, query = "nobody" })
	t.eq(h, nil)
	-- An entity in front of the wall wins over it.
	local far = s:spawn("far", { x = 120, y = 40, hitbox = { w = 4, h = 4 } })
	h = s:raycast(24, 40, 200, 40) :: any
	t.near(h.x, 118)
	t.eq(h.entity, far)
	h = s:raycast(8, 30, 8, 30) :: any -- a point inside a wall tile
	t.eq({ h.t, h.tx, h.ty, h.entity }, { 0, 0, 1, nil })
end)

t.test("debugItems outlines every live hitbox", function()
	local _, s = entered()
	s:spawn("box", { x = 10, y = 20, hitbox = { w = 4, h = 6 } })
	s:spawn("ball", { x = 0, y = 0, hitbox = { r = 3, ox = 1 } })
	s:spawn("bare", { x = 5, y = 5 })
	s:spawn("gone", { x = 5, y = 5, hitbox = { w = 1, h = 1 } }):remove()
	local items = collide.debugItems(s, {})
	t.eq(items, {
		{ "rect", 8, 17, 4, 6, stroke = "#0f0", width = 1 },
		{ "rect", -2, -3, 6, 6, stroke = "#0f0", width = 1, radius = 3 },
	})
	t.eq(#collide.debugItems(s, {}, "#f00"), 2)
end)

t.done()
