--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/paths")
t.guard(plunge.registry)

local T = 16
local SQRT2 = math.sqrt(2)

-- A tile grid from rows of text ("#" = solid); everything outside is solid.
local function grid(rows: { string }): any
	local w, h = #rows[1], #rows
	return {
		tileWidth = T,
		tileHeight = T,
		width = w,
		height = h,
		solidAt = function(_self: any, tx: number, ty: number): boolean
			if tx < 0 or ty < 0 or tx >= w or ty >= h then
				return true
			end
			return string.sub(rows[ty + 1], tx + 1, tx + 1) == "#"
		end,
	}
end

-- The world centre of tile column/row n.
local function mid(n: number): number
	return n * T + T / 2
end

-- A game whose scene "play" holds the grid in scene.grids; a second scene "other". Returns the game
-- and the play scene after the step that entered it.
local function make(rows: { string }, setup: ((any) -> ())?, step: ((any) -> ())?): (any, any)
	local game = plunge.game({})
	local s = game:scene("play")
	local scene: any = nil
	local setupFn = setup
	function s.enter(self: any)
		scene = self
		self.grids = { grid(rows) }
		if setupFn ~= nil then
			setupFn(self)
		end
	end
	if step ~= nil then
		local stepFn: (any) -> () = step
		function s.step(self: any, _dt: number)
			stepFn(self)
		end
	end
	game:scene("other")
	game:step()
	return game, scene
end

-- The tile cells of a request's path as "tx,ty" strings.
local function cells(req: any, ox: number?, oy: number?): { string }
	local out: { string } = {}
	for _, p in req.path do
		local tx = math.floor((p.x - (ox or 0)) / T)
		local ty = math.floor((p.y - (oy or 0)) / T)
		table.insert(out, `{tx},{ty}`)
	end
	return out
end

local function isOpen(rows: { string }, x: number, y: number): boolean
	return x >= 0 and y >= 0 and x < #rows[1] and y < #rows and string.sub(rows[y + 1], x + 1, x + 1) ~= "#"
end

-- Checks that a grid path from (sx, sy) takes legal single steps through open cells.
local function checkSteps(rows: { string }, req: any, sx: number, sy: number, diagonal: boolean, cut: boolean)
	local x, y = sx, sy
	for _, p in req.path do
		local nx, ny = math.floor(p.x / T), math.floor(p.y / T)
		t.eq(p.x, mid(nx), "points are cell centres")
		t.eq(p.y, mid(ny), "points are cell centres")
		t.truthy(isOpen(rows, nx, ny), `open cell {nx},{ny}`)
		local dx, dy = math.abs(nx - x), math.abs(ny - y)
		t.truthy(dx <= 1 and dy <= 1 and dx + dy >= 1, "single steps")
		if dx + dy == 2 then
			t.truthy(diagonal, "diagonal steps only when allowed")
			local a, b = isOpen(rows, nx, y), isOpen(rows, x, ny)
			t.truthy(if cut then a or b else a and b, "corner rule")
		end
		x, y = nx, ny
	end
end

-- Reference Dijkstra (O(n²)) with the same movement rules: the optimal cost or nil.
local function reference(rows: { string }, sx: number, sy: number, gx: number, gy: number, diagonal: boolean, cut: boolean): number?
	local w, h = #rows[1], #rows
	local dist: { number } = {}
	local done: { boolean } = {}
	for i = 1, w * h do
		dist[i] = math.huge
		done[i] = false
	end
	dist[sy * w + sx + 1] = 0
	local dirs = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 }, { 1, 1 }, { -1, 1 }, { -1, -1 }, { 1, -1 } }
	while true do
		local best, bi = math.huge, 0
		for i = 1, w * h do
			if not done[i] and dist[i] < best then
				best, bi = dist[i], i
			end
		end
		if bi == 0 then
			return nil
		end
		done[bi] = true
		local x, y = (bi - 1) % w, (bi - 1) // w
		if x == gx and y == gy then
			return best
		end
		for d = 1, (if diagonal then 8 else 4) do
			local nx, ny = x + dirs[d][1], y + dirs[d][2]
			if isOpen(rows, nx, ny) then
				local ok = true
				if d > 4 then
					local a, b = isOpen(rows, nx, y), isOpen(rows, x, ny)
					ok = if cut then a or b else a and b
				end
				local ni = ny * w + nx + 1
				local nd = best + (if d > 4 then SQRT2 else 1)
				if ok and nd < dist[ni] then
					dist[ni] = nd
				end
			end
		end
	end
end

local function runUntilDone(game: any, reqs: { any }, limit: number): number
	local steps = 0
	while steps < limit do
		local busy = false
		for _, r in reqs do
			if r.status == "pending" then
				busy = true
			end
		end
		if not busy then
			break
		end
		game:step()
		steps += 1
	end
	return steps
end

local OPEN = { "........", "........", "........" }

t.test("straight path along an open row: cell centres after the start, ending at the goal", function()
	local _, scene = make(OPEN)
	local req = scene.paths:findNow(mid(0), mid(1), mid(5), mid(1))
	t.eq(req.status, "found")
	t.eq(cells(req), { "1,1", "2,1", "3,1", "4,1", "5,1" })
	t.eq(req.path[1], { x = 24, y = 24 })
	t.eq(req.cost, 5)
	t.eq(req.expanded, 6, "the heuristic keeps the search on the row")
	-- Points anywhere inside a cell select that cell.
	local again = scene.paths:findNow(1, 17, 95, 31)
	t.eq(cells(again), cells(req))
end)

t.test("grid offset, start equal to goal, explicit grid", function()
	local _, scene = make(OPEN)
	local g = grid(OPEN)
	g.x, g.y = 100, 50
	local req = scene.paths:findNow(100 + mid(0), 50 + mid(1), 100 + mid(3), 50 + mid(1), { grid = g })
	t.eq(req.status, "found")
	t.eq(cells(req, 100, 50), { "1,1", "2,1", "3,1" })
	t.eq(req.path[3], { x = 100 + mid(3), y = 50 + mid(1) })
	local same = scene.paths:findNow(mid(2), mid(2), mid(2) + 3, mid(2) - 3)
	t.eq(same.status, "found")
	t.eq(same.path, {})
	t.eq(same.cost, 0)
end)

t.test("no grid is an error", function()
	local game = plunge.game({})
	local s = game:scene("play")
	local scene: any = nil
	function s.enter(self: any)
		scene = self
	end
	game:step()
	t.errors(function()
		scene.paths:findNow(0, 0, 10, 10)
	end, "no grid")
end)

local WALL = {
	"........",
	"...#....",
	"...#....",
	"...#....",
	"........",
}

t.test("around a wall: optimal cost, legal steps", function()
	local _, scene = make(WALL)
	local req = scene.paths:findNow(mid(1), mid(2), mid(5), mid(2))
	t.eq(req.status, "found")
	t.eq(req.cost, 8)
	t.eq(#req.path, 8)
	t.eq(cells(req)[8], "5,2")
	checkSteps(WALL, req, 1, 2, false, false)
	t.eq(reference(WALL, 1, 2, 5, 2, false, false), 8)
end)

t.test("no path: enclosed goal, solid goal, goal outside, maxNodes", function()
	local rows = {
		"......",
		"...###",
		"...#..",
		"...###",
	}
	local _, scene = make(rows)
	local req = scene.paths:findNow(mid(0), mid(0), mid(5), mid(2))
	t.eq(req.status, "none")
	t.eq(req.path, nil)
	t.eq(req.expanded, 15, "every reachable cell once")
	local solid = scene.paths:findNow(mid(0), mid(0), mid(3), mid(2))
	t.eq(solid.status, "none")
	t.eq(solid.expanded, 0)
	local outside = scene.paths:findNow(mid(0), mid(0), mid(9), mid(0))
	t.eq(outside.status, "none")
	local capped = scene.paths:findNow(mid(0), mid(0), mid(5), mid(2), { maxNodes = 4 })
	t.eq(capped.status, "none")
	t.eq(capped.expanded, 4)
end)

t.test("diagonals with and without corner cutting", function()
	local _, scene = make({ "....", "....", "....", "...." })
	local open = scene.paths:findNow(mid(0), mid(0), mid(3), mid(3), { diagonal = true })
	t.eq(cells(open), { "1,1", "2,2", "3,3" })
	t.near(open.cost, 3 * SQRT2)

	local corner = { ".#", ".." }
	local _, s2 = make(corner)
	local strict = s2.paths:findNow(mid(0), mid(0), mid(1), mid(1), { diagonal = true })
	t.eq(cells(strict), { "0,1", "1,1" })
	t.eq(strict.cost, 2)
	local cutting = s2.paths:findNow(mid(0), mid(0), mid(1), mid(1), { diagonal = true, cornerCut = true })
	t.eq(cells(cutting), { "1,1" })
	t.near(cutting.cost, SQRT2)
	local square = s2.paths:findNow(mid(0), mid(0), mid(1), mid(1))
	t.eq(square.cost, 2)

	local squeeze = { ".#", "#." }
	local _, s3 = make(squeeze)
	t.eq(s3.paths:findNow(mid(0), mid(0), mid(1), mid(1), { diagonal = true }).status, "none")
	t.eq(s3.paths:findNow(mid(0), mid(0), mid(1), mid(1), { diagonal = true, cornerCut = true }).status, "none")
end)

t.test("cost weights steer around expensive cells; nil cost blocks", function()
	local _, scene = make({ ".....", ".....", "....." })
	local req = scene.paths:findNow(mid(0), mid(1), mid(4), mid(1), {
		cost = function(_tx: number, ty: number): number?
			return if ty == 1 then 5 else 1
		end,
	})
	t.eq(req.status, "found")
	t.eq(req.cost, 10)
	local list = cells(req)
	for k = 1, #list - 1 do
		t.truthy(string.sub(list[k], -2) ~= ",1", "avoids the expensive row")
	end
	local gate = scene.paths:findNow(mid(0), mid(0), mid(4), mid(0), {
		cost = function(tx: number, ty: number): number?
			return if tx == 2 and ty ~= 2 then nil else 1
		end,
	})
	t.eq(gate.cost, 8)
	t.truthy(table.find(cells(gate), "2,2") ~= nil, "through the gap")
	local walled = scene.paths:findNow(mid(0), mid(0), mid(4), mid(0), {
		blocked = function(tx: number, _ty: number): boolean
			return tx == 2
		end,
	})
	t.eq(walled.status, "none")
end)

local SNAKE = {
	"..........",
	"#########.",
	"..........",
	".#########",
	"..........",
}

t.test("a budget spreads a long search over several ticks with the same result as findNow", function()
	local game, scene = make(SNAKE)
	local now = scene.paths:findNow(mid(0), mid(0), mid(0), mid(4))
	t.eq(now.status, "found")
	t.eq(now.cost, 22)
	scene.paths.budget = 4
	local done = 0
	local req = scene.paths:find(mid(0), mid(0), mid(0), mid(4), {
		onDone = function(r: any)
			done += 1
			t.eq(r.status, "found")
		end,
	})
	t.eq(req.status, "pending")
	game:step()
	t.eq(req.status, "pending")
	t.eq(req.expanded, 4)
	local steps = 1 + runUntilDone(game, { req }, 100)
	t.eq(steps, math.ceil(now.expanded / 4))
	t.truthy(steps > 1)
	t.eq(done, 1)
	t.eq(req.expanded, now.expanded)
	t.eq(req.cost, now.cost)
	t.eq(cells(req), cells(now))
	t.eq(scene.paths:pending(), 0)
end)

t.test("a search queued in enter is found before the scene's first step sees it", function()
	local req: any = nil
	local seen: string? = nil
	make(OPEN, function(sc: any)
		req = sc.paths:find(mid(0), mid(0), mid(7), mid(2))
	end, function(_sc: any)
		if seen == nil then
			seen = req.status
		end
	end)
	-- The entering step enters the scene, then runs the prestep hooks, then the scene's step.
	t.eq(seen, "found")
	t.eq(req.status, "found")
end)

-- 20×20 open map whose bottom-right cell is walled off: searches for it run until the area is spent.
local function bigRows(): { string }
	local rows: { string } = {}
	for y = 0, 19 do
		local line = string.rep(".", 20)
		if y == 18 then
			line = string.rep(".", 18) .. "##"
		elseif y == 19 then
			line = string.rep(".", 18) .. "#."
		end
		table.insert(rows, line)
	end
	return rows
end

t.test("round-robin: pending searches share the tick budget fairly", function()
	local game, scene = make(bigRows())
	local goal = mid(19)
	scene.paths.budget = 31
	local a = scene.paths:find(mid(0), mid(0), goal, goal)
	local b = scene.paths:find(mid(5), mid(0), goal, goal)
	local c = scene.paths:find(mid(0), mid(5), goal, goal)
	game:step()
	t.eq({ a.expanded, b.expanded, c.expanded }, { 11, 10, 10 })
	game:step()
	t.eq({ a.expanded, b.expanded, c.expanded }, { 21, 21, 20 })
	game:step()
	t.eq({ a.expanded, b.expanded, c.expanded }, { 31, 31, 31 })
	t.eq(scene.paths:pending(), 3)
	runUntilDone(game, { a, b, c }, 200)
	t.eq({ a.status, b.status, c.status }, { "none", "none", "none" })
	t.eq(a.expanded, 396)
end)

t.test("a request's own budget caps its share; the rest goes to the others", function()
	local game, scene = make(bigRows())
	local goal = mid(19)
	scene.paths.budget = 20
	local slow = scene.paths:find(mid(0), mid(0), goal, goal, { budget = 2 })
	local fast = scene.paths:find(mid(5), mid(0), goal, goal)
	game:step()
	t.eq(slow.expanded, 2)
	t.eq(fast.expanded, 18)
end)

t.test("cancel stops a search, skips onDone and returns its workspace", function()
	local game, scene = make(bigRows())
	scene.paths.budget = 10
	local called = false
	local req = scene.paths:find(mid(0), mid(0), mid(19), mid(19), {
		onDone = function(_r: any)
			called = true
		end,
	})
	game:step()
	t.eq(req.expanded, 10)
	t.eq(game:snapshot().features.paths, { pending = 1 })
	req:cancel()
	t.eq(req.status, "cancelled")
	t.eq(scene.paths:pending(), 0)
	t.eq(game:snapshot().features.paths, { pending = 0 })
	game:step()
	game:step()
	t.eq(req.expanded, 10)
	t.eq(called, false)
	t.eq(#scene.paths._free, #scene.paths._pool)
	t.eq(#scene.paths._queue, 0)
	-- Cancelling a finished request changes nothing.
	local done = scene.paths:findNow(mid(0), mid(0), mid(3), mid(0))
	done:cancel()
	t.eq(done.status, "found")
end)

t.test("leaving the scene cancels its pending searches", function()
	local game, scene = make(bigRows())
	local req = scene.paths:find(mid(0), mid(0), mid(19), mid(19))
	local other = scene.paths:find(mid(1), mid(0), mid(19), mid(19))
	t.eq(game:snapshot().features.paths, { pending = 2 })
	game:go("other")
	game:step()
	t.eq(req.status, "cancelled")
	t.eq(other.status, "cancelled")
	t.eq(game:snapshot().features.paths, { pending = 0 })
end)

-- 24×24 seeded random map (30 % walls) and 30 random open start/goal pairs.
local function randomCase(seed: number): ({ string }, { { number } })
	local rng = plunge.rng.new(seed)
	local rows: { string } = {}
	for _ = 1, 24 do
		local line: { string } = {}
		for _ = 1, 24 do
			table.insert(line, if rng:chance(0.3) then "#" else ".")
		end
		table.insert(rows, table.concat(line))
	end
	local list: { { number } } = {}
	while #list < 30 do
		local sx, sy, gx, gy = rng:int(0, 23), rng:int(0, 23), rng:int(0, 23), rng:int(0, 23)
		if isOpen(rows, sx, sy) and isOpen(rows, gx, gy) then
			table.insert(list, { sx, sy, gx, gy })
		end
	end
	return rows, list
end

local function optsFor(k: number): any
	return { diagonal = k % 3 ~= 0, cornerCut = k % 3 == 2 }
end

local function results(reqs: { any }): { any }
	local out: { any } = {}
	for _, r in reqs do
		local row: { any } = { r.status, r.cost, r.expanded, if r.path then cells(r) else false }
		table.insert(out, row)
	end
	return out
end

-- Queues every pair at once with a small shared budget and runs them out.
local function queued(seed: number): { any }
	local rows, cases = randomCase(seed)
	local game, scene = make(rows)
	scene.paths.budget = 50
	local reqs: { any } = {}
	for k, p in cases do
		reqs[#reqs + 1] = (scene.paths :: any):find(mid(p[1]), mid(p[2]), mid(p[3]), mid(p[4]), optsFor(k))
	end
	t.truthy(runUntilDone(game, reqs, 1000) > 1, "spread over ticks")
	return results(reqs)
end

t.test("determinism: same results run to run, queued or immediate, and optimal", function()
	local first = queued(7)
	t.eq(queued(7), first)
	local rows, cases = randomCase(7)
	local _, scene = make(rows)
	local now = {}
	for k, p in cases do
		local o = optsFor(k)
		local r = scene.paths:findNow(mid(p[1]), mid(p[2]), mid(p[3]), mid(p[4]), o)
		table.insert(now, r)
		local best = reference(rows, p[1], p[2], p[3], p[4], o.diagonal, o.cornerCut)
		if best == nil then
			t.eq(r.status, "none")
		else
			t.eq(r.status, "found")
			t.near(r.cost, best, 1e-9)
			checkSteps(rows, r, p[1], p[2], o.diagonal, o.cornerCut)
		end
	end
	t.eq(results(now), first)
end)

t.test("no allocation growth across repeated searches", function()
	local rows, cases = randomCase(11)
	local game, scene = make(rows)
	local paths = scene.paths
	local function measure(): { number }
		local ws = paths._pool[1]
		return { #paths._pool, ws.cap, #ws.seen, #ws.cv, #ws.heap, #ws.trail }
	end
	local p = cases[1]
	paths:findNow(mid(p[1]), mid(p[2]), mid(p[3]), mid(p[4]))
	local base = measure()
	t.eq(base[1], 1)
	t.eq(base[2], 24 * 24)
	for round = 1, 3 do
		for k, q in cases do
			paths:findNow(mid(q[1]), mid(q[2]), mid(q[3]), mid(q[4]), optsFor(k + round))
		end
	end
	t.eq(measure(), base)
	-- Concurrent searches take one workspace each, then reuse them.
	local function batch()
		local reqs: { any } = {}
		for k = 1, 3 do
			local q = cases[k]
			reqs[#reqs + 1] = (paths :: any):find(mid(q[1]), mid(q[2]), mid(q[3]), mid(q[4]))
		end
		runUntilDone(game, reqs, 1000)
	end
	batch()
	local pool = #paths._pool
	t.truthy(pool <= 3)
	for _ = 1, 5 do
		batch()
	end
	t.eq(#paths._pool, pool)
	t.eq(#paths._free, pool)
	for _, ws in paths._pool do
		t.eq(#ws.seen, 24 * 24)
		t.eq(#ws.heap, 24 * 24)
	end
end)

-- Every segment between successive points (from the start) stays in open cells.
local function checkSight(rows: { string }, req: any, sx: number, sy: number)
	local x, y = mid(sx), mid(sy)
	for _, p in req.path do
		for k = 0, 200 do
			local px = x + (p.x - x) * k / 200
			local py = y + (p.y - y) * k / 200
			t.truthy(isOpen(rows, math.floor(px / T), math.floor(py / T)), "line of sight")
		end
		x, y = p.x, p.y
	end
end

t.test("smoothing keeps only points the previous one cannot see past", function()
	local _, open = make({ "..........", "..........", "..........", "..........", ".........." })
	local straight = open.paths:findNow(mid(0), mid(0), mid(9), mid(4), { smooth = true })
	t.eq(straight.status, "found")
	t.eq(straight.path, { { x = mid(9), y = mid(4) } })
	t.eq(straight.cost, 13, "cost is the grid path's")

	local _, scene = make(WALL)
	local raw = scene.paths:findNow(mid(1), mid(2), mid(5), mid(2))
	local smooth = scene.paths:findNow(mid(1), mid(2), mid(5), mid(2), { smooth = true })
	t.eq(smooth.status, "found")
	t.truthy(#smooth.path < #raw.path)
	t.eq(cells(smooth)[#smooth.path], "5,2")
	checkSight(WALL, smooth, 1, 2)
end)

t.test("blocker entities: solid ones, by kind or tag, ignore", function()
	local rows = { "......" }
	local _, scene = make(rows)
	scene:spawn("crate", { x = mid(3), y = mid(0), hitbox = { w = 16, h = 16 }, solid = true })
	local from, to = mid(0), mid(5)
	t.eq(scene.paths:findNow(from, from, to, from).status, "found")
	t.eq(scene.paths:findNow(from, from, to, from, { blockers = true }).status, "none")
	t.eq(scene.paths:findNow(from, from, to, from, { blockers = "crate" }).status, "none")
	t.eq(scene.paths:findNow(from, from, to, from, { blockers = "rock" }).status, "found")
	local crate = scene:first("crate")
	t.eq(scene.paths:findNow(from, from, to, from, { blockers = true, ignore = crate }).status, "found")
	-- Tagged entities without a hitbox block their own cell; the goal's cell never counts.
	local _, s2 = make({ "......", "......" })
	s2:spawn("thing", { x = mid(2), y = mid(0), tags = { "wall" } })
	local around = s2.paths:findNow(from, from, to, from, { blockers = "wall" })
	t.eq(around.status, "found")
	t.eq(around.cost, 7)
	t.truthy(table.find(cells(around), "2,0") == nil)
	s2:spawn("hero", { x = mid(5), y = mid(0), solid = true, hitbox = { w = 16, h = 16 } })
	t.eq(s2.paths:findNow(from, from, to, from, { blockers = true }).status, "found")
end)

t.test("follow moves an entity along the path at its speed", function()
	local _, scene = make(OPEN)
	local e = scene:spawn("walker", { x = mid(0), y = mid(0) })
	local pending = scene.paths:find(mid(0), mid(0), mid(4), mid(0))
	t.eq(scene.paths:follow(e, pending, 960), false)
	t.eq(e.x, mid(0))
	local req = scene.paths:findNow(mid(0), mid(0), mid(4), mid(0))
	-- 1000 px/s at 60 steps a second: 16⅔ px per call, carrying past each point toward the next.
	t.eq(scene.paths:follow(e, req, 1000), false)
	t.near(e.x, mid(0) + 1000 / 60)
	t.eq(req.index, 2)
	t.eq(scene.paths:follow(e, req, 1000), false)
	t.eq(scene.paths:follow(e, req, 1000), false)
	t.near(e.x, mid(0) + 3000 / 60)
	t.eq(scene.paths:follow(e, req, 1000), true)
	t.near(e.x, mid(4))
	t.near(e.y, mid(0))
	t.eq(scene.paths:follow(e, req, 1000), true)
	t.near(e.x, mid(4))
end)

t.done()
