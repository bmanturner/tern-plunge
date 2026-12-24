--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local physics = require("../src/physics")
t.guard(physics)
t.guard(plunge.registry.get("physics"))

-- A 16 px tile grid from rows of text: "#" solid, "=" one-way (solid only from above, via
-- grid:oneWayAt). Outside the map is solid.
local function grid(rows: { string }): any
	return {
		tileWidth = 16,
		tileHeight = 16,
		width = #rows[1],
		height = #rows,
		solidAt = function(self: any, tx: number, ty: number): boolean
			if tx < 0 or ty < 0 or tx >= self.width or ty >= self.height then
				return true
			end
			return string.sub(rows[ty + 1], tx + 1, tx + 1) == "#"
		end,
		oneWayAt = function(self: any, tx: number, ty: number): boolean
			if tx < 0 or ty < 0 or tx >= self.width or ty >= self.height then
				return false
			end
			return string.sub(rows[ty + 1], tx + 1, tx + 1) == "="
		end,
	}
end

-- 20×12 tiles (320×192): walls all round; the floor's top is y = 176, the right wall starts at x = 304,
-- the left wall ends at x = 16.
local ROOM = {
	"####################",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"#..................#",
	"####################",
}
local REST = 176 - 7 -- y of a 10×14 hero standing on the floor

-- A game in ROOM (or `rows`) with config.physics = cfg, entered; returns the game and the scene.
local function start(cfg: { [string]: any }?, rows: { string }?): (any, any)
	local game = plunge.game({ physics = cfg })
	local s = game:scene("level")
	local map = rows or ROOM
	s.enter = function(self: any)
		self.grids = { grid(map) }
	end
	game:step()
	return game, game:current()
end

local function steps(game: any, n: number)
	for _ = 1, n do
		game:step()
	end
end

-- A 10×14 hero with extra body fields.
local function hero(inst: any, x: number, y: number, extra: { [string]: any }?): any
	local body: { [string]: any } = { w = 10, h = 14 }
	if extra then
		for k, v in extra do
			body[k] = v
		end
	end
	return inst:spawn("hero", { x = x, y = y, body = body })
end

-- Steps until `e` is grounded (at least one step, at most 120).
local function settle(game: any, e: any)
	local n = 0
	repeat
		n += 1
		game:step()
	until e.body.grounded or n >= 120
	t.truthy(e.body.grounded, "never landed")
end

----------------------------------------------------------------------------------------------------

t.test("spawn: body w/h make the hitbox, vx/vy start at 0, contact fields start clear", function()
	local _, inst = start()
	local h = hero(inst, 100, 50, { gravity = 900 })
	t.eq(h.hitbox, { w = 10, h = 14 })
	t.eq(h.vx, 0)
	t.eq(h.vy, 0)
	t.eq(h.body.gravity, 900)
	t.eq(h.body.w, nil, "shape keys stay out of the body")
	t.eq(h.body.grounded, false)
	t.eq(h.body.onWall, 0)
	t.eq(h.body.onCeiling, false)
	t.eq(h.body.landed, false)
	local own = inst:spawn("box", { x = 10, y = 10, hitbox = { w = 4, h = 4 }, vx = 5, body = { w = 20, h = 20 } })
	t.eq(own.hitbox, { w = 4, h = 4 }, "an existing hitbox wins")
	t.eq(own.vx, 5)
	local shared = { w = 6, h = 6 }
	local a = inst:spawn("a", { body = shared })
	local b = inst:spawn("b", { body = shared })
	t.truthy(a.body ~= b.body, "each entity gets its own body")
end)

t.test("free fall: semi-implicit Euler at exact positions", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, 40)
	for n = 1, 20 do
		game:step()
		-- vy_n = 15 n, y_n = y0 + Σ vy_k / 60 = y0 + 0.125 n (n + 1)
		t.near(h.vy, 15 * n, 1e-9, `vy at step {n}`)
		t.near(h.y, 40 + 0.125 * n * (n + 1), 1e-9, `y at step {n}`)
		t.eq(h.body.grounded, false)
	end
	t.eq(h.x, 100)
end)

t.test("per-body gravity overrides config.physics.gravity", function()
	local game, inst = start({ gravity = 900 })
	local floaty = hero(inst, 60, 40, { gravity = 0 })
	local heavy = hero(inst, 120, 40, { gravity = 1800 })
	steps(game, 4)
	t.eq(floaty.y, 40)
	t.near(heavy.y, 40 + 0.25 * 4 * 5, 1e-9)
end)

t.test("landing on a tile floor sets grounded, and landed exactly once", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, 150) -- bottom 157, 19 px above the floor
	local landedAt: { number } = {}
	for n = 1, 42 do
		game:step()
		if h.body.landed then
			table.insert(landedAt, n)
		end
		if n >= 12 then
			t.eq(h.body.grounded, true, `grounded at step {n}`)
		else
			t.eq(h.body.grounded, false, `airborne at step {n}`)
		end
	end
	t.eq(landedAt, { 12 }) -- 0.125·11·12 = 16.5 < 19 <= 0.125·12·13 = 19.5
	t.near(h.y, REST, 1e-9)
	t.eq(h.vy, 0)
	t.eq(h.body.groundedTicks, 31)
	t.eq(h.body.airTicks, 0)
	t.eq(h.body.ground, nil, "a tile floor is not an entity")

	local snap = game:snapshot()
	local body: any = nil
	for _, e in snap.entities do
		if e.id == h.id then
			body = e.body
		end
	end
	t.eq(body.grounded, true)
	t.eq(body.coyote, nil, "methods are not in snapshots")
	t.eq(body._dt, nil, "private fields are not in snapshots")
end)

-- Jumps with vy0 from the floor; `release` (a step number) multiplies vy by 0.4 before that step if
-- still rising (the sketch's short hop). Returns the y after each step and the highest point (min y).
local function jump(vy0: number, release: number?): ({ number }, number, any)
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, REST)
	settle(game, h)
	t.eq(h.y, REST)
	h.vy = vy0
	local ys: { number } = {}
	local top = h.y
	for k = 1, 60 do
		if k == release and h.vy < 0 then
			h.vy *= 0.4
		end
		game:step()
		ys[k] = h.y
		top = math.min(top, h.y)
	end
	return ys, top, h
end

t.test("a jump arc is symmetric and lands on the step it started from", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, REST)
	settle(game, h)
	h.vy = -300
	local ys: { number } = {}
	for k = 1, 39 do
		game:step()
		ys[k] = h.y
		-- y_k = y0 + Σ (-300 + 15 j) / 60 = y0 + 0.125 k (k - 39)
		t.near(h.y, REST + 0.125 * k * (k - 39), 1e-9, `y at step {k}`)
		t.eq(h.body.grounded, k == 39, `grounded at step {k}`)
		t.eq(h.body.landed, k == 39, `landed at step {k}`)
	end
	for k = 1, 19 do
		t.near(ys[k], ys[39 - k], 1e-9, `step {k} mirrors step {39 - k}`)
	end
	t.near(math.min(ys[19], ys[20]), REST - 47.5, 1e-9)
	t.eq(h.vy, 0)
end)

t.test("variable jump: releasing early (vy *= 0.4) lowers the apex", function()
	local _, full = jump(-300)
	local _, short = jump(-300, 6)
	t.near(full, REST - 47.5, 1e-9)
	-- 5 steps up: 21.25 px at vy -225 → -90, then 3.75 px more
	t.near(short, REST - 25, 1e-9)
	local ys = jump(-300, 2)
	t.truthy(ys[2] > ys[1] - 4.75, "the release step rises less than the unreleased one would")
end)

t.test("ground friction stops a sliding body in v / (friction·dt) steps", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, REST, { friction = 600 })
	settle(game, h)
	local x0 = h.x
	h.vx = 120
	steps(game, 11)
	t.near(h.vx, 10, 1e-9)
	game:step()
	t.eq(h.vx, 0)
	-- the velocity is used in full, then reduced: (120 + 110 + … + 10) / 60 = 13 px
	t.near(h.x - x0, 13, 1e-9)
	steps(game, 5)
	t.near(h.x - x0, 13, 1e-9)
end)

t.test("air friction and drag only act where they should", function()
	local game, inst = start({ gravity = 0 })
	local air = hero(inst, 100, 60, { friction = 6000, airFriction = 600 })
	air.vx = 60
	game:step()
	t.near(air.vx, 50, 1e-9, "in the air, airFriction applies (not friction)")
	local dragged = hero(inst, 100, 120, { drag = 6 })
	dragged.vx, dragged.vy = 60, -60
	game:step()
	t.near(dragged.vx, 54, 1e-9)
	t.near(dragged.vy, -54, 1e-9)
end)

t.test("wall contact stops x, zeroes vx and sets onWall on that side", function()
	local game, inst = start({ gravity = 0 })
	local r = hero(inst, 290, 100) -- right edge 295; the wall starts at 304
	local l = hero(inst, 30, 60) -- left edge 25; the wall ends at 16
	r.vx, l.vx = 120, -120
	steps(game, 4)
	t.eq(r.x, 298)
	t.eq(r.body.onWall, 0)
	t.eq(l.x, 22)
	t.eq(l.body.onWall, 0)
	game:step()
	t.near(r.x, 299, 1e-9)
	t.eq(r.vx, 0)
	t.eq(r.body.onWall, 1)
	t.near(l.x, 21, 1e-9)
	t.eq(l.vx, 0)
	t.eq(l.body.onWall, -1)
	game:step()
	t.eq(r.body.onWall, 1, "still touching")
	t.near(r.x, 299, 1e-9)
	r.vx = -60
	game:step()
	t.eq(r.body.onWall, 0, "left the wall")
end)

t.test("a ceiling bonk stops the rise and the body falls back", function()
	local rows = table.clone(ROOM)
	rows[9] = "#....###...........#" -- a block over x 80..128, bottom at y = 144
	local game, inst = start({ gravity = 900 }, rows)
	local h = hero(inst, 100, REST) -- top 162: 18 px under the block
	settle(game, h)
	h.vy = -300
	steps(game, 4) -- rose 4.75 + 4.5 + 4.25 + 4 = 17.5
	t.eq(h.body.onCeiling, false)
	t.near(h.y, REST - 17.5, 1e-9)
	game:step()
	t.eq(h.body.onCeiling, true)
	t.near(h.y, 144 + 7, 1e-9)
	t.eq(h.vy, 0)
	game:step()
	t.eq(h.body.onCeiling, false)
	t.truthy(h.vy > 0)
	settle(game, h)
	t.near(h.y, REST, 1e-9)
end)

t.test("bounce: rebounds at bounce × impact speed and settles", function()
	local game, inst = start({ gravity = 900 })
	local ball = inst:spawn("ball", { x = 100, y = 100, body = { w = 8, h = 8, bounce = 0.5 } }) -- falls 72 px
	local firstLanding: number? = nil
	local bounces = 0
	for n = 1, 300 do
		local before = ball.vy
		game:step()
		if ball.body.landed then
			local impact = before + 15
			local rebound = impact * 0.5
			t.near(ball.vy, if rebound > 15 then -rebound else 0, 1e-9, `rebound at step {n}`)
			if ball.vy < 0 then
				bounces += 1
			end
			if firstLanding == nil then
				firstLanding = n
				t.near(impact, 360, 1e-9) -- 0.125·24·25 = 75 >= 72: lands on step 24 at 24 × 15 px/s
				t.near(ball.vy, -180, 1e-9)
			end
		end
	end
	t.eq(firstLanding, 24)
	t.truthy(bounces >= 3, `bounced {bounces} times`)
	t.eq(ball.vy, 0)
	t.eq(ball.body.grounded, true)
	t.near(ball.y, 172, 1e-9)

	local game2, inst2 = start({ gravity = 0 })
	local puck = inst2:spawn("puck", { x = 290, y = 100, vx = 120, body = { w = 8, h = 8, bounce = 1 } })
	steps(game2, 5) -- right edge 294 → 304: exactly against the wall
	t.near(puck.x, 300, 1e-9)
	t.eq(puck.vx, -120)
	t.eq(puck.body.onWall, 1)
	game2:step()
	t.near(puck.x, 298, 1e-9)
end)

t.test("maxFall caps the downward speed", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, 30, { maxFall = 200 })
	for _ = 1, 20 do
		game:step()
		t.truthy(h.vy <= 200)
	end
	t.eq(h.vy, 200)
	-- 13 steps under gravity (0.125·13·14 = 22.75 px), then 7 at the cap
	t.near(h.y, 30 + 22.75 + 7 * 200 / 60, 1e-9)
	local game2, inst2 = start({ gravity = 900, maxFall = 100 })
	local g = hero(inst2, 100, 30)
	steps(game2, 10)
	t.eq(g.vy, 100, "config.physics.maxFall is the default")
end)

t.test("maxSpeed caps |vx|", function()
	local game, inst = start({ gravity = 0 })
	local h = hero(inst, 100, 60, { maxSpeed = 60 })
	h.vx = -600
	game:step()
	t.eq(h.vx, -60)
	t.near(h.x, 99, 1e-9)
end)

-- Jumps a hero from the floor at x = 100 with vy -400 (rises ~85 px, through the ledge), steps 120
-- times and returns the highest top edge (min y) the hero reached.
local function jumpThrough(game: any, h: any): number
	settle(game, h)
	h.vy = -400
	local top = h.y - 7
	for _ = 1, 120 do
		game:step()
		top = math.min(top, h.y - 7)
		t.eq(h.body.onCeiling, false, "a one-way platform never stops a rise")
	end
	return top
end

t.test("one-way platform entity: pass through from below, land from above", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 100, REST)
	local ledge = inst:spawn("ledge", { x = 100, y = 120, body = { w = 48, h = 8, static = true, oneWay = true } })
	t.eq(ledge.oneWay, true)
	t.eq(ledge.solid, nil, "one-way platforms are not solid from the sides or below")
	local top = jumpThrough(game, h)
	t.truthy(top + 14 < 116, "the whole hero passed above the ledge")
	t.eq(h.body.grounded, true)
	t.near(h.y, 116 - 7, 1e-9)
	t.eq(h.body.ground, ledge)
	t.eq(ledge.y, 120, "static bodies do not move")
	h.vx = 120 -- walk off the end (x 76..124)
	steps(game, 20)
	h.vx = 0
	settle(game, h)
	t.near(h.y, REST, 1e-9)
end)

t.test("one-way tiles (grid:oneWayAt): pass through from below, land from above", function()
	local rows = table.clone(ROOM)
	rows[8] = "#....====..........#" -- one-way tiles over x 80..144, top at y = 112
	local game, inst = start({ gravity = 900 }, rows)
	local h = hero(inst, 100, REST)
	local top = jumpThrough(game, h)
	t.truthy(top + 14 < 112, "the whole hero passed above the tiles")
	t.eq(h.body.grounded, true)
	t.near(h.y, 112 - 7, 1e-9)
	t.eq(h.body.ground, nil)
end)

t.test("kinematic bodies ignore gravity and collisions and are solid by default", function()
	local game, inst = start({ gravity = 900 })
	local k = inst:spawn("mover", { x = 290, y = 100, vx = 60, body = { w = 16, h = 16, kinematic = true } })
	t.eq(k.solid, true)
	steps(game, 30)
	t.near(k.x, 320, 1e-9, "moved through the wall")
	t.eq(k.y, 100)
	t.eq(k.vy, 0)
	local s = inst:spawn("block", { x = 50, y = 50, body = { w = 16, h = 16, static = true } })
	s.vx = 100
	steps(game, 5)
	t.eq(s.x, 50, "static bodies ignore velocity")
	t.eq(s.solid, true)
end)

t.test("a moving kinematic platform carries the body standing on it", function()
	local game, inst = start({ gravity = 900 })
	local plat = inst:spawn("lift", { x = 100, y = 120, body = { w = 48, h = 8, kinematic = true } })
	local h = hero(inst, 100, 109) -- standing on its top (116)
	settle(game, h)
	t.eq(h.body.ground, plat)
	plat.vx, plat.vy = 60, -30
	steps(game, 10)
	t.near(plat.x, 110, 1e-9)
	t.near(plat.y, 115, 1e-9)
	t.near(h.x, 110, 1e-9)
	t.near(h.y, 104, 1e-9)
	t.eq(h.body.grounded, true)
	plat.vx, plat.vy = -60, 30
	steps(game, 10)
	t.near(h.x, 100, 1e-9)
	t.near(h.y, 109, 1e-9)
	t.eq(h.body.grounded, true)
end)

t.test("coyote: true briefly after walking off a ledge, never after a jump", function()
	local game, inst = start({ gravity = 900 })
	inst:spawn("block", { x = 100, y = 120, body = { w = 32, h = 8, static = true } }) -- x 84..116
	local h = hero(inst, 100, 109)
	settle(game, h)
	t.eq(h.body:coyote(0.1), true)
	local air = 0
	for _ = 1, 30 do
		h.vx = 120
		game:step()
		if not h.body.grounded then
			air += 1
			t.eq(h.body.airTicks, air)
			t.eq(h.body:coyote(0.1), air <= 6, `coyote after {air} air steps`)
		end
	end
	t.truthy(air > 7)

	local game2, inst2 = start({ gravity = 900 })
	local j = hero(inst2, 100, REST)
	settle(game2, j)
	j.vy = -300
	game2:step()
	t.eq(j.body.grounded, false)
	t.eq(j.body:coyote(0.1), false)
end)

t.test("pushing a solid dynamic body moves it by the mass share", function()
	local game, inst = start({ gravity = 900 })
	local h = hero(inst, 137, REST) -- right edge 142
	local crate = inst:spawn("crate", { x = 150, y = 168, solid = true, body = { w = 16, h = 16 } }) -- left edge 142
	game:step()
	for _ = 1, 10 do
		h.vx = 120
		game:step()
	end
	t.near(crate.x, 160, 1e-9, "equal masses: half of the 2 px per step")
	t.near(h.x, 147, 1e-9)
	t.eq(h.vx, 120, "pushing is not hitting a wall")

	local game2, inst2 = start({ gravity = 900 })
	local p = hero(inst2, 137, REST)
	local heavy = inst2:spawn("crate", { x = 150, y = 168, solid = true, body = { w = 16, h = 16, mass = 3 } })
	game2:step()
	for _ = 1, 10 do
		p.vx = 120
		game2:step()
	end
	t.near(heavy.x, 155, 1e-9, "mass 1 against mass 3: a quarter")
	local light = hero(inst2, 60, REST, { mass = 0 })
	local box = inst2:spawn("crate", { x = 73, y = 168, solid = true, body = { w = 16, h = 16 } })
	game2:step()
	for _ = 1, 5 do
		light.vx = 120
		game2:step()
	end
	t.eq(box.x, 73, "mass 0 pushes nothing")
	t.eq(light.body.onWall, 1)
end)

t.test("removed bodies drop out; the rest keep moving in spawn order", function()
	local game, inst = start({ gravity = 900 })
	local a = hero(inst, 40, 40)
	local b = hero(inst, 80, 40)
	local c = hero(inst, 120, 40)
	game:step()
	b:remove()
	steps(game, 2)
	t.near(a.y, 40 + 0.125 * 3 * 4, 1e-9)
	t.near(c.y, 40 + 0.125 * 3 * 4, 1e-9)
	t.eq(#inst._bodies, 2)
end)

-- A level with a body falling, one grounded on the floor, one riding a moving kinematic lift and one
-- walking off a static ledge (coyote time running), for snapshot/restore round trips.
local function roundTripGame(): any
	local game = plunge.game({ physics = { gravity = 900 } })
	local level = game:scene("level")
	level.enter = function(self: any)
		self.grids = { grid(ROOM) }
		self.faller = hero(self, 40, 30)
		self.stander = hero(self, 70, REST, { friction = 600 })
		self.lift = self:spawn("lift", { x = 160, y = 120, body = { w = 48, h = 8, kinematic = true } })
		self.rider = hero(self, 160, 109)
		self:spawn("ledge", { x = 250, y = 120, body = { w = 32, h = 8, static = true } }) -- x 234..266
		self.walker = hero(self, 255, 109)
	end
	level.restored = function(self: any)
		self.grids = { grid(ROOM) } -- grids carry methods, which snapshots drop
	end
	level.step = function(self: any)
		self.walker.vx = 120
		if self.ticks == 3 then
			self.stander.vx = 90
			self.lift.vx, self.lift.vy = 30, -15 -- the rider stands on it by now
		end
	end
	return game
end

local function bodiesOf(snap: any): any
	return { tick = snap.tick, entities = snap.entities, state = snap.scenes[1].state }
end

t.test("snapshot → restore gives the same bodies, and both games step identically", function()
	local a = roundTripGame()
	steps(a, 8) -- the walker has just left the ledge; the faller is in the air
	local la = a:current()
	t.eq(la.faller.body.grounded, false)
	t.eq(la.stander.body.grounded, true)
	t.eq(la.rider.body.ground, la.lift)
	t.eq(la.walker.body.grounded, false)
	t.eq(la.walker.body:coyote(0.1), true)
	local snap = a:snapshot()
	local b = roundTripGame()
	b:restore(snap)
	t.eq(bodiesOf(b:snapshot()), bodiesOf(snap))
	local lb = b:current()
	t.truthy(lb.rider.body.ground == lb.lift, "ground is the restored entity")
	t.eq(lb.walker.body:coyote(0.1), true)
	for i = 1, 40 do
		a:step()
		b:step()
		t.eq(bodiesOf(b:snapshot()), bodiesOf(a:snapshot()), `after step {i}`)
	end
	t.eq(lb.rider.body.grounded, true)
	t.near(lb.rider.x, la.rider.x, 0)
end)

t.test("bad bodies and configs are refused", function()
	local _, inst = start()
	t.errors(function()
		inst:spawn("x", { body = { w = 10 } })
	end, "needs both w and h")
	t.errors(function()
		inst:spawn("x", { body = { gravty = 900 } })
	end, 'unknown key "gravty"')
	t.errors(function()
		inst:spawn("x", { body = { static = true, kinematic = true } })
	end, "both static and kinematic")
	t.errors(function()
		inst:spawn("x", { body = { bounce = 2 } })
	end, "bounce must be between 0 and 1")
	t.errors(function()
		inst:spawn("x", { body = { friction = -1 } })
	end, "friction must be >= 0")
	t.errors(function()
		plunge.game({ physics = { gravity = "down" } })
	end, "gravity must be a number")
	t.errors(function()
		plunge.game({ physics = { gravityy = 1 } })
	end, 'unknown key "gravityy"')
end)

t.done()
