--!strict
-- Pathfinding (feature 21): A* on a tile grid, spread over ticks. See docs/engine/pathfinding.md.
--
-- `scene.paths` is a per-scene service. `find` queues a request; the `prestep` hook (order 55) expands
-- queued searches before the scene's step, sharing one per-tick node budget round-robin. `findNow`
-- runs a search to the end at once. Searches run in workspaces: arrays sized to the grid, reused
-- across searches (a generation counter marks which entries belong to the current search, so nothing
-- is cleared), and a binary heap of cell indices. Nothing is allocated per expanded node.

local registry = require("./registry")

local floor, abs, min, max, sqrt = math.floor, math.abs, math.min, math.max, math.sqrt

local SQRT2 = sqrt(2)
local EPS = 1e-6
local BLOCKED = -1

export type Point = { x: number, y: number }

export type FindOpts = {
	grid: any?,
	diagonal: boolean?,
	cornerCut: boolean?,
	maxNodes: number?,
	budget: number?,
	smooth: boolean?,
	cost: ((number, number) -> number?)?,
	blocked: ((number, number) -> boolean?)?,
	blockers: (boolean | string)?,
	ignore: any?,
	onDone: ((any) -> ())?,
}

-- Per-search arrays indexed by cell (ty * width + tx + 1). An entry belongs to the current search
-- only when its stamp (`seen` for nodes, `cst` for cell costs) equals `gen`.
type Workspace = {
	cap: number,
	gen: number,
	seen: { number }, -- gen when the node was first reached
	g: { number }, -- best known cost from the start
	f: { number }, -- g + h
	h: { number }, -- heuristic to the goal
	sq: { number }, -- insertion order (tie-break)
	par: { number }, -- parent cell, 0 for the start
	hpos: { number }, -- position in the heap, 0 once expanded
	cst: { number }, -- gen when cv was computed
	cv: { number }, -- cost of entering the cell, BLOCKED when impassable
	heap: { number },
	hn: number,
	seq: number,
	trail: { number }, -- path reconstruction scratch
}

export type Request = {
	status: string, -- "pending" | "found" | "none" | "cancelled"
	path: { Point }?, -- world-point cell centres after the start, ending at the goal's (when found)
	cost: number, -- the grid path's cost (when found)
	expanded: number, -- nodes expanded so far
	index: number, -- the next path point `paths:follow` heads for
	onDone: ((Request) -> ())?,
	cancel: (Request) -> (),
	_svc: any,
	_ws: Workspace?,
	_grid: any,
	_fx: number,
	_fy: number,
	_tx: number,
	_ty: number,
	_diag: boolean,
	_cut: boolean,
	_smooth: boolean,
	_max: number,
	_cap: number,
	_used: number,
	_costFn: ((number, number) -> number?)?,
	_blockedFn: ((number, number) -> boolean?)?,
	_blockers: any,
	_ignore: any,
	_w: number,
	_h: number,
	_start: number,
	_goal: number,
	_gx: number,
	_gy: number,
}

-- Neighbour order: the 4 orthogonal steps, then the 4 diagonals.
local DX = { 1, 0, -1, 0, 1, -1, -1, 1 }
local DY = { 0, 1, 0, -1, 1, 1, -1, -1 }

local EMPTY: FindOpts = {}

----------------------------------------------------------------------------------------------------
-- Workspaces

local function newWorkspace(): Workspace
	return {
		cap = 0,
		gen = 0,
		seen = {},
		g = {},
		f = {},
		h = {},
		sq = {},
		par = {},
		hpos = {},
		cst = {},
		cv = {},
		heap = {},
		hn = 0,
		seq = 0,
		trail = {},
	}
end

-- Grows every array to n cells (once per grid size; later searches reuse them).
local function ensure(ws: Workspace, n: number)
	if ws.cap >= n then
		return
	end
	local seen, g, f, h, sq, par, hpos, cst, cv, heap, trail =
		ws.seen, ws.g, ws.f, ws.h, ws.sq, ws.par, ws.hpos, ws.cst, ws.cv, ws.heap, ws.trail
	for i = ws.cap + 1, n do
		seen[i] = 0
		g[i] = 0
		f[i] = 0
		h[i] = 0
		sq[i] = 0
		par[i] = 0
		hpos[i] = 0
		cst[i] = 0
		cv[i] = 0
		heap[i] = 0
		trail[i] = 0
	end
	ws.cap = n
end

local function acquire(svc: any): Workspace
	local free = svc._free
	local n = #free
	if n > 0 then
		local ws = free[n]
		free[n] = nil
		return ws
	end
	local ws = newWorkspace()
	table.insert(svc._pool, ws)
	return ws
end

local function release(svc: any, ws: Workspace)
	table.insert(svc._free, ws)
end

----------------------------------------------------------------------------------------------------
-- Binary heap of cell indices, ordered by f, then h, then insertion order

local function less(ws: Workspace, a: number, b: number): boolean
	local f = ws.f
	local fa, fb = f[a], f[b]
	if fa ~= fb then
		return fa < fb
	end
	local h = ws.h
	local ha, hb = h[a], h[b]
	if ha ~= hb then
		return ha < hb
	end
	return ws.sq[a] < ws.sq[b]
end

local function siftUp(ws: Workspace, pos: number)
	local heap, hpos = ws.heap, ws.hpos
	local node = heap[pos]
	while pos > 1 do
		local up = pos // 2
		local p = heap[up]
		if not less(ws, node, p) then
			break
		end
		heap[pos] = p
		hpos[p] = pos
		pos = up
	end
	heap[pos] = node
	hpos[node] = pos
end

local function siftDown(ws: Workspace, pos: number)
	local heap, hpos, n = ws.heap, ws.hpos, ws.hn
	local node = heap[pos]
	while true do
		local c = pos * 2
		if c > n then
			break
		end
		local child = heap[c]
		if c < n and less(ws, heap[c + 1], child) then
			c += 1
			child = heap[c]
		end
		if not less(ws, child, node) then
			break
		end
		heap[pos] = child
		hpos[child] = pos
		pos = c
	end
	heap[pos] = node
	hpos[node] = pos
end

local function push(ws: Workspace, i: number)
	local n = ws.hn + 1
	ws.hn = n
	ws.heap[n] = i
	siftUp(ws, n)
end

local function pop(ws: Workspace): number
	local heap = ws.heap
	local top = heap[1]
	local n = ws.hn
	ws.hn = n - 1
	ws.hpos[top] = 0
	if n > 1 then
		heap[1] = heap[n]
		siftDown(ws, 1)
	end
	return top
end

----------------------------------------------------------------------------------------------------
-- Cells

-- The cost of entering cell (tx, ty), BLOCKED when it is outside the grid, solid, blocked by the
-- `blocked` callback or a blocker entity, or its `cost` is nil. Cached per search.
local function cellCost(req: Request, ws: Workspace, tx: number, ty: number): number
	local w = req._w
	if tx < 0 or ty < 0 or tx >= w or ty >= req._h then
		return BLOCKED
	end
	local i = ty * w + tx + 1
	local gen = ws.gen
	if ws.cst[i] == gen then
		return ws.cv[i]
	end
	local c = 1
	if req._grid:solidAt(tx, ty) then
		c = BLOCKED
	else
		local blockedFn = req._blockedFn
		if blockedFn ~= nil and blockedFn(tx, ty) then
			c = BLOCKED
		else
			local costFn = req._costFn
			if costFn ~= nil then
				local v = costFn(tx, ty)
				c = if v then v else BLOCKED
			end
		end
	end
	ws.cst[i] = gen
	ws.cv[i] = c
	return c
end

local function heuristic(req: Request, tx: number, ty: number): number
	local dx, dy = abs(tx - req._gx), abs(ty - req._gy)
	if req._diag then
		return dx + dy + (SQRT2 - 2) * min(dx, dy)
	end
	return dx + dy
end

-- The cells [lo, hi] (clamped to 0..n-1) that the half-open span [a0, a1) overlaps on one axis; a
-- point (a0 == a1) covers its own cell.
local function span(a0: number, a1: number, origin: number, size: number, n: number): (number, number)
	local lo, hi
	if a1 > a0 then
		lo = floor((a0 - origin + EPS) / size)
		hi = math.ceil((a1 - origin - EPS) / size) - 1
	else
		lo = floor((a0 - origin) / size)
		hi = lo
	end
	return max(lo, 0), min(hi, n - 1)
end

-- Marks the cells covered by blocker entities (`blockers = true`: every `solid` entity; a string:
-- entities of that kind or tag) as blocked for this search.
local function markBlockers(req: Request, ws: Workspace)
	local q = req._blockers
	if q == nil or q == false then
		return
	end
	local grid = req._grid
	local tw, th = grid.tileWidth, grid.tileHeight
	local ox, oy = grid.x or 0, grid.y or 0
	local w, h = req._w, req._h
	local gen = ws.gen
	local cst, cv = ws.cst, ws.cv
	local ignore = req._ignore
	for _, e in req._svc._scene._list do
		if e.alive and e ~= ignore and (if q == true then e.solid == true else (e.kind == q or e.tags[q] == true)) then
			local x, y = e:world()
			local x0, y0, x1, y1 = x, y, x, y
			local hb = e.hitbox
			if type(hb) == "table" then
				local cx, cy = x + (hb.ox or 0), y + (hb.oy or 0)
				local r = hb.r
				if r ~= nil then
					x0, y0, x1, y1 = cx - r, cy - r, cx + r, cy + r
				else
					local hw, hh = hb.w / 2, hb.h / 2
					x0, y0, x1, y1 = cx - hw, cy - hh, cx + hw, cy + hh
				end
			end
			local c0, c1 = span(x0, x1, ox, tw, w)
			local r0, r1 = span(y0, y1, oy, th, h)
			for ty = r0, r1 do
				for tx = c0, c1 do
					local i = ty * w + tx + 1
					cst[i] = gen
					cv[i] = BLOCKED
				end
			end
		end
	end
end

-- Line of sight between two cells: every cell a centre-to-centre segment passes through is open.
-- Where it crosses a corner exactly, the two side cells follow the diagonal rule (both open, or
-- one with cornerCut).
local function sight(req: Request, ws: Workspace, a: number, b: number): boolean
	local w = req._w
	local x, y = (a - 1) % w, (a - 1) // w
	local x1, y1 = (b - 1) % w, (b - 1) // w
	local dx, dy = abs(x1 - x), abs(y1 - y)
	local sx = if x1 > x then 1 else -1
	local sy = if y1 > y then 1 else -1
	local cut = req._cut
	local ix, iy = 0, 0
	while ix < dx or iy < dy do
		local decision = (1 + 2 * ix) * dy - (1 + 2 * iy) * dx
		if decision == 0 then
			local p = cellCost(req, ws, x + sx, y) >= 0
			local q = cellCost(req, ws, x, y + sy) >= 0
			if not (if cut then p or q else p and q) then
				return false
			end
			x += sx
			y += sy
			ix += 1
			iy += 1
		elseif decision < 0 then
			x += sx
			ix += 1
		else
			y += sy
			iy += 1
		end
		if cellCost(req, ws, x, y) < 0 then
			return false
		end
	end
	return true
end

----------------------------------------------------------------------------------------------------
-- Searching

local function finish(req: Request, status: string)
	req.status = status
	local ws = req._ws
	if ws ~= nil then
		req._ws = nil
		release(req._svc, ws)
	end
	local cb = req.onDone
	if cb ~= nil then
		cb(req)
	end
end

local function cancelRequest(req: Request)
	if req.status ~= "pending" then
		return
	end
	req.status = "cancelled"
	local ws = req._ws
	if ws ~= nil then
		req._ws = nil
		release(req._svc, ws)
	end
end

local function found(req: Request, ws: Workspace)
	local trail, par = ws.trail, ws.par
	local n = 0
	local i = req._goal
	while i ~= 0 do
		n += 1
		trail[n] = i
		i = par[i]
	end
	for k = 1, n // 2 do
		trail[k], trail[n + 1 - k] = trail[n + 1 - k], trail[k]
	end
	local grid = req._grid
	local tw, th = grid.tileWidth, grid.tileHeight
	local ox, oy = grid.x or 0, grid.y or 0
	local w = req._w
	local path: { Point } = {}
	local k = 1
	while k < n do
		local nextK = k + 1
		if req._smooth then
			local j = k + 2
			while j <= n and sight(req, ws, trail[k], trail[j]) do
				nextK = j
				j += 1
			end
		end
		local c = trail[nextK] - 1
		table.insert(path, { x = ox + (c % w + 0.5) * tw, y = oy + (c // w + 0.5) * th })
		k = nextK
	end
	req.path = path
	req.cost = ws.g[req._goal]
	finish(req, "found")
end

-- Resolves the cells, takes a workspace and seeds the open set. False when the request finished.
local function begin(req: Request): boolean
	local grid = req._grid
	local tw, th = grid.tileWidth, grid.tileHeight
	local ox, oy = grid.x or 0, grid.y or 0
	local w, h = grid.width, grid.height
	req._w = w
	req._h = h
	local sx, sy = floor((req._fx - ox) / tw), floor((req._fy - oy) / th)
	local gx, gy = floor((req._tx - ox) / tw), floor((req._ty - oy) / th)
	if sx < 0 or sy < 0 or sx >= w or sy >= h or gx < 0 or gy < 0 or gx >= w or gy >= h then
		finish(req, "none")
		return false
	end
	local ws = acquire(req._svc)
	req._ws = ws
	ensure(ws, w * h)
	ws.gen += 1
	ws.hn = 0
	ws.seq = 0
	local s, goal = sy * w + sx + 1, gy * w + gx + 1
	req._start = s
	req._goal = goal
	req._gx = gx
	req._gy = gy
	markBlockers(req, ws)
	-- The mover's own cell and the target's never count as blocked by entities.
	ws.cst[s] = 0
	ws.cst[goal] = 0
	if cellCost(req, ws, gx, gy) < 0 then
		finish(req, "none")
		return false
	end
	ws.seen[s] = ws.gen
	ws.g[s] = 0
	ws.par[s] = 0
	local hs = heuristic(req, sx, sy)
	ws.h[s] = hs
	ws.f[s] = hs
	ws.seq = 1
	ws.sq[s] = 1
	push(ws, s)
	return true
end

-- Expands up to `give` nodes of a pending request. Returns how many it expanded.
local function expand(req: Request, give: number): number
	if req._ws == nil and not begin(req) then
		return 0
	end
	local ws = req._ws :: Workspace
	local w = req._w
	local goal = req._goal
	local dirs = if req._diag then 8 else 4
	local cut = req._cut
	local maxNodes = req._max
	local seen, g, f, h, sq, par, hpos = ws.seen, ws.g, ws.f, ws.h, ws.sq, ws.par, ws.hpos
	local gen = ws.gen
	local used = 0
	while used < give do
		if ws.hn == 0 then
			finish(req, "none")
			break
		end
		local cur = pop(ws)
		used += 1
		req.expanded += 1
		if cur == goal then
			found(req, ws)
			break
		end
		local cx, cy = (cur - 1) % w, (cur - 1) // w
		local gc = g[cur]
		for d = 1, dirs do
			local nx, ny = cx + DX[d], cy + DY[d]
			local c = cellCost(req, ws, nx, ny)
			if c >= 0 then
				local len = 1
				local ok = true
				if d > 4 then
					len = SQRT2
					local a = cellCost(req, ws, nx, cy) >= 0
					local b = cellCost(req, ws, cx, ny) >= 0
					ok = if cut then a or b else a and b
				end
				if ok then
					local ni = ny * w + nx + 1
					local ng = gc + len * c
					if seen[ni] ~= gen then
						seen[ni] = gen
						g[ni] = ng
						par[ni] = cur
						local hn = heuristic(req, nx, ny)
						h[ni] = hn
						f[ni] = ng + hn
						local q = ws.seq + 1
						ws.seq = q
						sq[ni] = q
						push(ws, ni)
					elseif hpos[ni] > 0 and ng < g[ni] then
						g[ni] = ng
						f[ni] = ng + h[ni]
						par[ni] = cur
						siftUp(ws, hpos[ni])
					end
				end
			end
		end
		if req.expanded >= maxNodes then
			finish(req, "none")
			break
		end
	end
	return used
end

local function newRequest(svc: any, fx: number, fy: number, tx: number, ty: number, opts: FindOpts?): Request
	local o: FindOpts = opts or EMPTY
	local grid = o.grid
	if grid == nil then
		local grids = svc._scene.grids
		grid = if grids ~= nil then grids[1] else nil
	end
	if grid == nil then
		error("paths: no grid (pass opts.grid or put one in scene.grids)", 3)
	end
	local diagonal = o.diagonal == true
	local req: Request = {
		status = "pending",
		path = nil,
		cost = 0,
		expanded = 0,
		index = 1,
		onDone = o.onDone,
		cancel = cancelRequest,
		_svc = svc,
		_ws = nil,
		_grid = grid,
		_fx = fx,
		_fy = fy,
		_tx = tx,
		_ty = ty,
		_diag = diagonal,
		_cut = o.cornerCut == true,
		_smooth = o.smooth == true,
		_max = o.maxNodes or 4000,
		_cap = o.budget or math.huge,
		_used = 0,
		_costFn = o.cost,
		_blockedFn = o.blocked,
		_blockers = o.blockers,
		_ignore = o.ignore,
		_w = 0,
		_h = 0,
		_start = 0,
		_goal = 0,
		_gx = 0,
		_gy = 0,
	}
	return req
end

-- One tick of queued searches: `svc.budget` node expansions shared round-robin by the pending
-- requests (each capped by its own `budget`), starting after the request served last tick.
local function process(svc: any)
	local q: { Request } = svc._queue
	local n = #q
	if n == 0 then
		return
	end
	for i = 1, n do
		q[i]._used = 0
	end
	local budget = floor(svc.budget)
	local start = svc._cursor
	if start > n then
		start = 1
	end
	local last = 0
	while budget > 0 do
		local eligible = 0
		for i = 1, n do
			local r = q[i]
			if r.status == "pending" and r._used < r._cap then
				eligible += 1
			end
		end
		if eligible == 0 then
			break
		end
		local quantum = max(1, budget // eligible)
		for k = 0, n - 1 do
			local i = (start - 1 + k) % n + 1
			local r = q[i]
			if r.status == "pending" and r._used < r._cap then
				local used = expand(r, min(quantum, budget, r._cap - r._used))
				r._used += used
				budget -= used
				last = i
				if budget <= 0 then
					break
				end
			end
		end
	end
	-- Drop finished and cancelled requests (callbacks may have queued more); keep the rotation.
	local cursor = if last > 0 then last + 1 else start
	local m = #q
	local kept, before = 0, 0
	for i = 1, m do
		local r = q[i]
		if r.status == "pending" then
			kept += 1
			q[kept] = r
			if i < cursor then
				before += 1
			end
		end
	end
	for _ = kept + 1, m do
		table.remove(q)
	end
	svc._cursor = if before >= kept then 1 else before + 1
end

local function pendingCount(svc: any): number
	local n = 0
	for _, r in svc._queue :: { Request } do
		if r.status == "pending" then
			n += 1
		end
	end
	return n
end

----------------------------------------------------------------------------------------------------
-- The service

local Methods: { [string]: any } = {}

-- Queues a search from one world point to another; the prestep hook works on it from the next step.
function Methods.find(self: any, fromX: number, fromY: number, toX: number, toY: number, opts: FindOpts?): Request
	local req = newRequest(self, fromX, fromY, toX, toY, opts)
	table.insert(self._queue, req)
	return req
end

-- Runs a search to the end now (ignores budgets).
function Methods.findNow(self: any, fromX: number, fromY: number, toX: number, toY: number, opts: FindOpts?): Request
	local req = newRequest(self, fromX, fromY, toX, toY, opts)
	while req.status == "pending" do
		expand(req, math.huge)
	end
	return req
end

-- Moves `e` along a found request's path at `speed` px/s for one step. True once it reached the end.
function Methods.follow(self: any, e: any, req: Request, speed: number): boolean
	local path = req.path
	if req.status ~= "found" or path == nil then
		return false
	end
	local n = #path
	local i = req.index
	if i > n then
		return true
	end
	local wx, wy = e:world()
	local x, y = wx, wy
	local left = speed * self._scene.game.dt
	while i <= n do
		local p = path[i]
		local dx, dy = p.x - x, p.y - y
		local d = sqrt(dx * dx + dy * dy)
		if d <= left then
			x, y = p.x, p.y
			left -= d
			i += 1
		else
			local s = left / d
			x += dx * s
			y += dy * s
			break
		end
	end
	e.x += x - wx
	e.y += y - wy
	req.index = i
	return i > n
end

-- Requests still pending in this scene.
function Methods.pending(self: any): number
	return pendingCount(self)
end

-- Cancels every pending request of this scene.
function Methods.cancelAll(self: any)
	for _, r in self._queue :: { Request } do
		cancelRequest(r)
	end
end

local function newService(scene: any): any
	local svc: any = {
		budget = 200,
		_scene = scene,
		_queue = {},
		_cursor = 1,
		_pool = {},
		_free = {},
	}
	for k, fn in Methods do
		svc[k] = fn
	end
	return svc
end

registry.feature({
	name = "paths",
	order = 55,
	scene = function(scene: any, _state: any)
		scene.paths = newService(scene)
	end,
	exit = function(scene: any, _state: any)
		local svc = scene.paths
		if svc ~= nil then
			Methods.cancelAll(svc)
		end
	end,
	-- Before the scene's step: results found this tick are visible to its logic.
	prestep = function(scene: any, _dt: number, _state: any)
		local svc = scene.paths
		if svc ~= nil then
			process(svc)
		end
	end,
	snapshot = function(game: any, _state: any): any
		local n = 0
		for _, inst in game._stack do
			local svc = inst.paths
			if svc ~= nil then
				n += pendingCount(svc)
			end
		end
		return { pending = n }
	end,
})

return { Methods = Methods }
