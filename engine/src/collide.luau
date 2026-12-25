--!strict
-- Collision (feature 6): hitboxes, a uniform spatial grid, queries, tile collision and a sweep.
-- See docs/engine/collision.md.
--
-- Shapes:
--   hitbox = { w, h, ox?, oy? }  an axis-aligned box centered on the entity's world position + (ox, oy)
--   hitbox = { r, ox?, oy? }     a circle centered there
-- Hitboxes are neither rotated nor scaled by the entity's transform.
--
-- Touching is not overlapping: boxes are half-open regions [x, x + w) × [y, y + h), circles are open
-- discs, so shapes that only share an edge or a point do not overlap, and segments that only graze a
-- shape do not hit it. Tile tests allow EPS (1e-6 px) of slop so float drift never sticks a box to a
-- wall it rests against.
--
-- The grid is rebuilt lazily: prestep and poststep mark it stale, the first query after that rebuilds
-- it from the scene's live entities with hitboxes. Spawns and moveAndCollide update it in place, so
-- entities moved by writing x/y after the step's first query are found at their old cells until the
-- next rebuild (`scene:refreshCollisions()` forces one). Every query tests exact current positions.

local registry = require("./registry")
local entity = require("./entity")

local floor, ceil, abs, sqrt = math.floor, math.ceil, math.abs, math.sqrt
local HUGE = math.huge
local EPS = 1e-6
local KEY = 1048576 -- cell key = cx * KEY + cy

local collide = {}

collide.EPS = EPS

----------------------------------------------------------------------------------------------------
-- Pure geometry. Boxes are (x, y, w, h) with (x, y) the top-left corner. No allocation.

-- Do boxes A and B overlap? (Sharing an edge is not overlapping.)
function collide.boxBox(ax: number, ay: number, aw: number, ah: number, bx: number, by: number, bw: number, bh: number): boolean
	return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah
end

-- The minimum translation (dx, dy) that pushes box A out of box B, along the axis of least overlap
-- (ties: x). The sign points from B's center to A's (equal centers push toward +). (0, 0) when apart.
function collide.boxBoxMTV(ax: number, ay: number, aw: number, ah: number, bx: number, by: number, bw: number, bh: number): (number, number)
	local ox = math.min(ax + aw, bx + bw) - math.max(ax, bx)
	local oy = math.min(ay + ah, by + bh) - math.max(ay, by)
	if ox <= 0 or oy <= 0 then
		return 0, 0
	end
	if ox <= oy then
		return if ax + aw * 0.5 < bx + bw * 0.5 then -ox else ox, 0
	end
	return 0, if ay + ah * 0.5 < by + bh * 0.5 then -oy else oy
end

-- Do circles A and B overlap? (Tangent is not overlapping.)
function collide.circleCircle(ax: number, ay: number, ar: number, bx: number, by: number, br: number): boolean
	local dx, dy, rr = ax - bx, ay - by, ar + br
	return dx * dx + dy * dy < rr * rr
end

-- The minimum translation pushing circle A out of circle B; equal centers push along +x. (0, 0) when apart.
function collide.circleCircleMTV(ax: number, ay: number, ar: number, bx: number, by: number, br: number): (number, number)
	local dx, dy, rr = ax - bx, ay - by, ar + br
	local d2 = dx * dx + dy * dy
	if d2 >= rr * rr then
		return 0, 0
	end
	if d2 == 0 then
		return rr, 0
	end
	local d = sqrt(d2)
	local k = (rr - d) / d
	return dx * k, dy * k
end

-- Does the circle (cx, cy, r) overlap box B? (Tangent is not overlapping.)
function collide.circleBox(cx: number, cy: number, r: number, bx: number, by: number, bw: number, bh: number): boolean
	local px = if cx < bx then bx elseif cx > bx + bw then bx + bw else cx
	local py = if cy < by then by elseif cy > by + bh then by + bh else cy
	local dx, dy = cx - px, cy - py
	return dx * dx + dy * dy < r * r
end

-- The minimum translation pushing the circle out of box B. A center inside the box leaves through
-- the nearest edge (ties: left, right, top, bottom). (0, 0) when apart.
function collide.circleBoxMTV(cx: number, cy: number, r: number, bx: number, by: number, bw: number, bh: number): (number, number)
	local px = if cx < bx then bx elseif cx > bx + bw then bx + bw else cx
	local py = if cy < by then by elseif cy > by + bh then by + bh else cy
	local dx, dy = cx - px, cy - py
	local d2 = dx * dx + dy * dy
	if d2 >= r * r then
		return 0, 0
	end
	if d2 > 0 then
		local d = sqrt(d2)
		local k = (r - d) / d
		return dx * k, dy * k
	end
	-- The center is inside (or on the border of) the box.
	local left, right, top, bottom = cx - bx, bx + bw - cx, cy - by, by + bh - cy
	local m = math.min(left, right, top, bottom)
	if m == left then
		return -(left + r), 0
	elseif m == right then
		return right + r, 0
	elseif m == top then
		return 0, -(top + r)
	end
	return 0, bottom + r
end

-- Is the point inside box B? Half-open: the left and top edges are inside, right and bottom are not.
function collide.pointBox(px: number, py: number, bx: number, by: number, bw: number, bh: number): boolean
	return px >= bx and px < bx + bw and py >= by and py < by + bh
end

-- Is the point strictly inside the circle?
function collide.pointCircle(px: number, py: number, cx: number, cy: number, r: number): boolean
	local dx, dy = px - cx, py - cy
	return dx * dx + dy * dy < r * r
end

-- Where the segment (x1, y1) → (x2, y2) enters box B: t in [0, 1) along it and the face normal
-- (nx, ny), or nil. A start inside the box gives t = 0 and normal (0, 0). Grazing an edge or a corner,
-- or only reaching the box at the segment's end, is not a hit.
function collide.segmentBox(x1: number, y1: number, x2: number, y2: number, bx: number, by: number, bw: number, bh: number): (number?, number, number)
	local dx, dy = x2 - x1, y2 - y1
	local tmin, tmax = -HUGE, HUGE
	local nx, ny = 0, 0
	if dx == 0 then
		if x1 <= bx or x1 >= bx + bw then
			return nil, 0, 0
		end
	else
		local t1, t2 = (bx - x1) / dx, (bx + bw - x1) / dx
		local n = -1
		if t1 > t2 then
			t1, t2, n = t2, t1, 1
		end
		if t1 > tmin then
			tmin, nx, ny = t1, n, 0
		end
		if t2 < tmax then
			tmax = t2
		end
	end
	if dy == 0 then
		if y1 <= by or y1 >= by + bh then
			return nil, 0, 0
		end
	else
		local t1, t2 = (by - y1) / dy, (by + bh - y1) / dy
		local n = -1
		if t1 > t2 then
			t1, t2, n = t2, t1, 1
		end
		if t1 > tmin then
			tmin, nx, ny = t1, 0, n
		end
		if t2 < tmax then
			tmax = t2
		end
	end
	if tmin >= tmax or tmax <= 0 or tmin >= 1 then
		return nil, 0, 0
	end
	if tmin < 0 then
		return 0, 0, 0
	end
	return tmin, nx, ny
end

-- Where the segment enters the circle: t in [0, 1) and the unit normal at the entry point, or nil.
-- A start inside gives t = 0 and normal (0, 0). Tangent segments do not hit.
function collide.segmentCircle(x1: number, y1: number, x2: number, y2: number, cx: number, cy: number, r: number): (number?, number, number)
	local fx, fy = x1 - cx, y1 - cy
	local c = fx * fx + fy * fy - r * r
	if c < 0 then
		return 0, 0, 0
	end
	local dx, dy = x2 - x1, y2 - y1
	local a = dx * dx + dy * dy
	local b = fx * dx + fy * dy
	if a == 0 or b >= 0 then
		return nil, 0, 0
	end
	local disc = b * b - a * c
	if disc <= 0 then
		return nil, 0, 0
	end
	local t = (-b - sqrt(disc)) / a
	if t >= 1 then
		return nil, 0, 0
	end
	if r == 0 then
		return nil, 0, 0
	end
	return t, (fx + dx * t) / r, (fy + dy * t) / r
end

local boxBox, circleCircle, circleBox = collide.boxBox, collide.circleCircle, collide.circleBox
local pointBox, pointCircle = collide.pointBox, collide.pointCircle
local segmentBox, segmentCircle = collide.segmentBox, collide.segmentCircle

----------------------------------------------------------------------------------------------------
-- Entity shapes

local function worldPos(e: any): (number, number)
	if e.parent == nil then
		return e.x, e.y
	end
	local _, _, _, _, x, y = entity.matrix(e)
	return x, y
end

-- An entity's hitbox in world px: (true, cx, cy, r, r) for a circle, (false, x, y, w, h) for a box.
local function shapeOf(e: any, hb: any): (boolean, number, number, number, number)
	local x, y = worldPos(e)
	local r = hb.r
	if r ~= nil then
		return true, x + (hb.ox or 0), y + (hb.oy or 0), r, r
	end
	local w, h = hb.w, hb.h
	return false, x + (hb.ox or 0) - w * 0.5, y + (hb.oy or 0) - h * 0.5, w, h
end

-- The hitbox's bounding box (x, y, w, h) in world px. Errors if the entity has no hitbox.
function collide.bounds(e: any): (number, number, number, number)
	local hb = e.hitbox
	if hb == nil then
		error(`collide.bounds: {e.kind} #{e.id} has no hitbox`, 2)
	end
	local isCircle, a, b, c, d = shapeOf(e, hb)
	if isCircle then
		return a - c, b - c, c * 2, c * 2
	end
	return a, b, c, d
end

local BOX, CIRCLE, POINT = 0, 1, 2

-- Does the query shape (mode: BOX x,y,w,h; CIRCLE cx,cy,r; POINT x,y) overlap the entity shape?
local function hits(mode: number, qa: number, qb: number, qc: number, qd: number, isCircle: boolean, ea: number, eb: number, ec: number, ed: number): boolean
	if mode == POINT then
		return if isCircle then pointCircle(qa, qb, ea, eb, ec) else pointBox(qa, qb, ea, eb, ec, ed)
	elseif mode == CIRCLE then
		return if isCircle then circleCircle(qa, qb, qc, ea, eb, ec) else circleBox(qa, qb, qc, ea, eb, ec, ed)
	end
	return if isCircle then circleBox(ea, eb, ec, qa, qb, qc, qd) else boxBox(qa, qb, qc, qd, ea, eb, ec, ed)
end

-- Do two entities' hitboxes overlap? False when either has none.
function collide.overlap(a: any, b: any): boolean
	local ha, hb = a.hitbox, b.hitbox
	if ha == nil or hb == nil then
		return false
	end
	local ac, a1, a2, a3, a4 = shapeOf(a, ha)
	local bc, b1, b2, b3, b4 = shapeOf(b, hb)
	return hits(if ac then CIRCLE else BOX, a1, a2, a3, a4, bc, b1, b2, b3, b4)
end

local function matches(e: any, q: string?): boolean
	return q == nil or e.kind == q or e.tags[q] == true
end

----------------------------------------------------------------------------------------------------
-- The spatial grid (per scene instance, at scene._collide)

type State = {
	cell: number,
	cells: { [number]: { any } },
	dirty: boolean,
	build: number, -- rebuild counter; entities record the build they were inserted in
	count: number, -- entities in the grid
	stamp: number, -- query counter for de-duplication (entity._cq)
	scratch: { any },
}

local function newState(cell: number): State
	return { cell = cell, cells = {}, dirty = true, build = 0, count = 0, stamp = 0, scratch = {} }
end

local function insert(st: State, e: any)
	local isCircle, a, b, c, d = shapeOf(e, e.hitbox)
	if isCircle then
		a, b, c, d = a - c, b - c, c * 2, c * 2
	end
	local cell = st.cell
	local x0, y0, x1, y1 = floor(a / cell), floor(b / cell), floor((a + c) / cell), floor((b + d) / cell)
	e._cx0, e._cy0, e._cx1, e._cy1, e._cbuild = x0, y0, x1, y1, st.build
	local cells = st.cells
	for cy = y0, y1 do
		for cx = x0, x1 do
			local k = cx * KEY + cy
			local list = cells[k]
			if list == nil then
				list = {}
				cells[k] = list
			end
			table.insert(list, e)
		end
	end
end

local function unlinkCells(st: State, e: any)
	local cells = st.cells
	for cy = e._cy0, e._cy1 do
		for cx = e._cx0, e._cx1 do
			local list = cells[cx * KEY + cy]
			if list ~= nil then
				local i = table.find(list, e)
				if i then
					local n = #list
					list[i] = list[n]
					list[n] = nil
				end
			end
		end
	end
end

local function rebuild(scene: any, st: State)
	local cells = st.cells
	for k, list in cells do
		if #list == 0 then
			cells[k] = nil -- unused since the last rebuild
		else
			table.clear(list)
		end
	end
	st.build += 1
	local n = 0
	for _, e in scene._list do
		if e.alive and e.hitbox ~= nil then
			insert(st, e)
			n += 1
		end
	end
	st.count = n
	st.dirty = false
end

local function stateOf(scene: any): State
	local st = scene._collide
	if st == nil then
		error("collision queries need an entered scene (self inside enter/step), not the definition", 3)
	end
	if st.dirty then
		rebuild(scene, st)
	end
	return st
end

-- Appends to `out` every live entity with a hitbox whose grid cells meet the box (x, y, w, h), once
-- each and in no particular order. Large areas scan the scene's list instead.
local function gather(scene: any, st: State, x: number, y: number, w: number, h: number, out: { any })
	local cell = st.cell
	local x0, y0, x1, y1 = floor(x / cell), floor(y / cell), floor((x + w) / cell), floor((y + h) / cell)
	if (x1 - x0 + 1) * (y1 - y0 + 1) > st.count + 8 then
		for _, e in scene._list do
			if e.alive and e.hitbox ~= nil then
				table.insert(out, e)
			end
		end
		return
	end
	st.stamp += 1
	local stamp = st.stamp
	local cells = st.cells
	for cy = y0, y1 do
		for cx = x0, x1 do
			local list = cells[cx * KEY + cy]
			if list ~= nil then
				for _, e in list do
					if e._cq ~= stamp then
						e._cq = stamp
						if e.alive and e.hitbox ~= nil then
							table.insert(out, e)
						end
					end
				end
			end
		end
	end
end

local function byId(a: any, b: any): boolean
	return a.id < b.id
end

-- Fills `out` with the live entities (kind or tag `q`, not `skip`) overlapping the query shape, by id.
local function collect(scene: any, mode: number, a: number, b: number, c: number, d: number, q: string?, skip: any, out: { any })
	local st = stateOf(scene)
	if mode == CIRCLE then
		gather(scene, st, a - c, b - c, c * 2, c * 2, out)
	elseif mode == POINT then
		gather(scene, st, a, b, 0, 0, out)
	else
		gather(scene, st, a, b, c, d, out)
	end
	local n = 0
	for i = 1, #out do
		local e = out[i]
		out[i] = nil
		if e ~= skip and matches(e, q) then
			local isCircle, ea, eb, ec, ed = shapeOf(e, e.hitbox)
			if hits(mode, a, b, c, d, isCircle, ea, eb, ec, ed) then
				n += 1
				out[n] = e
			end
		end
	end
	if n > 1 then
		table.sort(out, byId)
	end
end

-- Result lists come from a pool and go back to it when their loop runs to the end (a loop left with
-- `break` just leaves its list to the garbage collector).
local pool: { { any } } = {}

local function acquire(): { any }
	local n = #pool
	if n == 0 then
		return {}
	end
	local list = pool[n]
	pool[n] = nil
	return list
end

-- The iterator over a result list: skips entities removed since (like scene:each), then recycles it.
local function nextAlive(list: { any }, i: number): (number?, any)
	i += 1
	local e = list[i]
	while e ~= nil do
		if e.alive then
			return i, e
		end
		i += 1
		e = list[i]
	end
	table.clear(list)
	table.insert(pool, list)
	return nil, nil
end

type Iter = (list: { any }, i: number) -> (number?, any)

local function query(scene: any, mode: number, a: number, b: number, c: number, d: number, q: string?, skip: any): (Iter, { any }, number)
	local out = acquire()
	collect(scene, mode, a, b, c, d, q, skip, out)
	return nextAlive, out, 0
end

----------------------------------------------------------------------------------------------------
-- Tiles (every grid in scene.grids: tileWidth, tileHeight, width, height, grid:solidAt(tx, ty), and
-- x, y: the world position of tile (0, 0)'s top-left corner, default 0)

local function solidLine(g: any, k: number, r0: number, r1: number, vertical: boolean): boolean
	for r = r0, r1 do
		if (if vertical then g:solidAt(r, k) else g:solidAt(k, r)) then
			return true
		end
	end
	return false
end

-- Moves the box (x, y, w, h) by d along one axis (vertical: y) against solid tiles and `solid`
-- entities other than `mover`. Returns the distance it may move and whether something stopped it.
-- Only tiles and entities ahead of the box count, so a box already inside one can leave it.
local function sweep(scene: any, st: State, mover: any, x: number, y: number, w: number, h: number, d: number, vertical: boolean): (number, boolean)
	local allowed, hit = d, false
	local a0, al, c0, cs = x, w, y, h
	if vertical then
		a0, al, c0, cs = y, h, x, w
	end
	local grids = scene.grids
	if grids ~= nil then
		for _, g in grids do
			local ta, tc, oa, oc = g.tileWidth, g.tileHeight, g.x or 0, g.y or 0
			if vertical then
				ta, tc, oa, oc = tc, ta, oc, oa
			end
			local r0, r1 = floor((c0 - oc + EPS) / tc), ceil((c0 + cs - oc - EPS) / tc) - 1
			if allowed > 0 then
				local edge = a0 + al - oa
				for k = ceil((edge - EPS) / ta), ceil((edge + allowed - EPS) / ta) - 1 do
					if solidLine(g, k, r0, r1, vertical) then
						local gap = k * ta - edge
						if gap < allowed then
							allowed, hit = if gap > 0 then gap else 0, true
						end
						break
					end
				end
			elseif allowed < 0 then
				local edge = a0 - oa
				for k = floor((edge + EPS) / ta) - 1, floor((edge + allowed + EPS) / ta), -1 do
					if solidLine(g, k, r0, r1, vertical) then
						local gap = (k + 1) * ta - edge
						if gap > allowed then
							allowed, hit = if gap < 0 then gap else 0, true
						end
						break
					end
				end
			end
		end
	end
	if allowed == 0 then
		return 0, hit
	end
	local buf = st.scratch
	local lo = if allowed > 0 then a0 else a0 + allowed
	if vertical then
		gather(scene, st, x, lo, w, h + abs(allowed), buf)
	else
		gather(scene, st, lo, y, w + abs(allowed), h, buf)
	end
	for _, o in buf do
		if o ~= mover and o.solid == true then
			local isCircle, ob1, ob2, ob3, ob4 = shapeOf(o, o.hitbox)
			if isCircle then
				ob1, ob2, ob3, ob4 = ob1 - ob3, ob2 - ob3, ob3 * 2, ob3 * 2
			end
			local oa, oas, oc, ocs = ob1, ob3, ob2, ob4
			if vertical then
				oa, oas, oc, ocs = ob2, ob4, ob1, ob3
			end
			if oc < c0 + cs - EPS and c0 < oc + ocs - EPS then
				if allowed > 0 then
					local gap = oa - (a0 + al)
					if gap >= -EPS and gap < allowed then
						allowed, hit = if gap > 0 then gap else 0, true
					end
				else
					local gap = oa + oas - a0
					if gap <= EPS and gap > allowed then
						allowed, hit = if gap < 0 then gap else 0, true
					end
				end
			end
		end
	end
	table.clear(buf)
	return allowed, hit
end

-- First solid tile of grid `g` the segment enters before `limit`: t, nx, ny, tx, ty (t = limit if none).
-- A start in a solid tile hits at t = 0 with normal (0, 0).
local function rayTiles(g: any, x1: number, y1: number, x2: number, y2: number, limit: number): (number, number, number, number, number)
	local tw, th, ox, oy = g.tileWidth, g.tileHeight, g.x or 0, g.y or 0
	local px, py = (x1 - ox) / tw, (y1 - oy) / th
	local dx, dy = (x2 - ox) / tw - px, (y2 - oy) / th - py
	local cx, cy = floor(px), floor(py)
	if g:solidAt(cx, cy) then
		return 0, 0, 0, cx, cy
	end
	-- Crossing times are computed from the next boundary each time (no accumulated error).
	local stepX, edgeX, tMaxX = 0, 0, HUGE
	if dx > 0 then
		stepX, edgeX = 1, cx + 1
	elseif dx < 0 then
		stepX, edgeX = -1, cx
	end
	if stepX ~= 0 then
		tMaxX = (edgeX - px) / dx
	end
	local stepY, edgeY, tMaxY = 0, 0, HUGE
	if dy > 0 then
		stepY, edgeY = 1, cy + 1
	elseif dy < 0 then
		stepY, edgeY = -1, cy
	end
	if stepY ~= 0 then
		tMaxY = (edgeY - py) / dy
	end
	while true do
		local t, nx, ny = 0, 0, 0
		if tMaxX < tMaxY then
			t, nx, ny = tMaxX, -stepX, 0
			cx += stepX
			edgeX += stepX
			tMaxX = (edgeX - px) / dx
		else
			t, nx, ny = tMaxY, 0, -stepY
			cy += stepY
			edgeY += stepY
			tMaxY = (edgeY - py) / dy
		end
		if t >= 1 or t >= limit then
			return limit, 0, 0, 0, 0
		end
		if g:solidAt(cx, cy) then
			return t, nx, ny, cx, cy
		end
	end
end

-- The segment against one entity: t, nx, ny, or nil when it does not count or misses.
local function rayEntity(e: any, x1: number, y1: number, x2: number, y2: number, q: string?, ignore: any): (number?, number, number)
	if not e.alive or e == ignore then
		return nil, 0, 0
	end
	local hb = e.hitbox
	if hb == nil or not matches(e, q) then
		return nil, 0, 0
	end
	local isCircle, a, b, c, d = shapeOf(e, hb)
	if isCircle then
		return segmentCircle(x1, y1, x2, y2, a, b, c)
	end
	return segmentBox(x1, y1, x2, y2, a, b, c, d)
end

-- The nearest entity the segment hits with t < limit (ties: lower id): t, nx, ny, entity (nil if none).
-- Walks the grid cells along the segment and stops once a hit lies before the next cell.
local function rayEntities(scene: any, st: State, x1: number, y1: number, x2: number, y2: number, q: string?, ignore: any, limit: number): (number, number, number, any)
	local bestT, bnx, bny = limit, 0, 0
	local best: any = nil
	local cell = st.cell
	local px, py = x1 / cell, y1 / cell
	local dx, dy = x2 / cell - px, y2 / cell - py
	local cx, cy = floor(px), floor(py)
	if abs(floor(x2 / cell) - cx) + abs(floor(y2 / cell) - cy) + 1 > st.count + 8 then
		for _, e in scene._list do
			local t, nx, ny = rayEntity(e, x1, y1, x2, y2, q, ignore)
			if t ~= nil and t < bestT then -- the list is in id order: the first of equal t wins
				bestT, bnx, bny, best = t, nx, ny, e
			end
		end
		return bestT, bnx, bny, best
	end
	local stepX, edgeX, tMaxX = 0, 0, HUGE
	if dx > 0 then
		stepX, edgeX = 1, cx + 1
	elseif dx < 0 then
		stepX, edgeX = -1, cx
	end
	if stepX ~= 0 then
		tMaxX = (edgeX - px) / dx
	end
	local stepY, edgeY, tMaxY = 0, 0, HUGE
	if dy > 0 then
		stepY, edgeY = 1, cy + 1
	elseif dy < 0 then
		stepY, edgeY = -1, cy
	end
	if stepY ~= 0 then
		tMaxY = (edgeY - py) / dy
	end
	st.stamp += 1
	local stamp = st.stamp
	local cells = st.cells
	while true do
		local list = cells[cx * KEY + cy]
		if list ~= nil then
			for _, e in list do
				if e._cq ~= stamp then
					e._cq = stamp
					local t, nx, ny = rayEntity(e, x1, y1, x2, y2, q, ignore)
					if t ~= nil and (t < bestT or (t == bestT and best ~= nil and e.id < best.id)) then
						bestT, bnx, bny, best = t, nx, ny, e
					end
				end
			end
		end
		local tExit = if tMaxX < tMaxY then tMaxX else tMaxY
		if tExit >= 1 or bestT < tExit then
			return bestT, bnx, bny, best
		end
		if tMaxX < tMaxY then
			cx += stepX
			edgeX += stepX
			tMaxX = (edgeX - px) / dx
		else
			cy += stepY
			edgeY += stepY
			tMaxY = (edgeY - py) / dy
		end
	end
end

----------------------------------------------------------------------------------------------------
-- Scene methods

local Methods = {}

-- Live entities (kind or tag `q`) whose hitboxes overlap `e`'s, by id; `e` itself is left out.
-- `for _, coin in self:overlaps(hero, "coin") do coin:remove() end`. Entities removed during the
-- loop are skipped.
function Methods.overlaps(self: any, e: any, q: string?): (Iter, { any }, number)
	local hb = e.hitbox
	if hb == nil then
		error(`overlaps: {e.kind} #{e.id} has no hitbox`, 2)
	end
	local isCircle, a, b, c, d = shapeOf(e, hb)
	return query(self, if isCircle then CIRCLE else BOX, a, b, c, d, q, e)
end

-- The overlapping entity with the lowest id (see overlaps), or nil.
function Methods.firstOverlap(self: any, e: any, q: string?): any
	local hb = e.hitbox
	if hb == nil then
		error(`firstOverlap: {e.kind} #{e.id} has no hitbox`, 2)
	end
	local isCircle, a, b, c, d = shapeOf(e, hb)
	local out = acquire()
	collect(self, if isCircle then CIRCLE else BOX, a, b, c, d, q, e, out)
	local first = out[1]
	table.clear(out)
	table.insert(pool, out)
	return first
end

-- Live entities (kind or tag `q`) whose hitboxes overlap the box (x, y, w, h), by id.
function Methods.queryRect(self: any, x: number, y: number, w: number, h: number, q: string?): (Iter, { any }, number)
	return query(self, BOX, x, y, w, h, q, nil)
end

-- Live entities (kind or tag `q`) whose hitboxes overlap the circle, by id.
function Methods.queryCircle(self: any, x: number, y: number, r: number, q: string?): (Iter, { any }, number)
	return query(self, CIRCLE, x, y, r, r, q, nil)
end

-- Live entities (kind or tag `q`) whose hitboxes contain the point, by id.
function Methods.queryPoint(self: any, x: number, y: number, q: string?): (Iter, { any }, number)
	return query(self, POINT, x, y, 0, 0, q, nil)
end

-- Rebuilds the spatial grid now (after moving entities by hand mid-step, before more queries).
function Methods.refreshCollisions(self: any)
	local st = self._collide
	st.dirty = true
	stateOf(self)
end

-- Is the point inside a solid tile of any grid in scene.grids?
function Methods.solidAt(self: any, x: number, y: number): boolean
	local grids = self.grids
	if grids == nil then
		return false
	end
	for _, g in grids do
		if g:solidAt(floor((x - (g.x or 0)) / g.tileWidth), floor((y - (g.y or 0)) / g.tileHeight)) then
			return true
		end
	end
	return false
end

-- Does the box (x, y, w, h) overlap a solid tile (by more than EPS)?
function Methods.boxHitsTiles(self: any, x: number, y: number, w: number, h: number): boolean
	local grids = self.grids
	if grids == nil then
		return false
	end
	for _, g in grids do
		local tw, th = g.tileWidth, g.tileHeight
		local lx, ly = x - (g.x or 0), y - (g.y or 0)
		for ty = floor((ly + EPS) / th), ceil((ly + h - EPS) / th) - 1 do
			for tx = floor((lx + EPS) / tw), ceil((lx + w - EPS) / tw) - 1 do
				if g:solidAt(tx, ty) then
					return true
				end
			end
		end
	end
	return false
end

-- Does the circle overlap a solid tile? (Tangent is not overlapping.)
function Methods.circleHitsTiles(self: any, x: number, y: number, r: number): boolean
	local grids = self.grids
	if grids == nil then
		return false
	end
	for _, g in grids do
		local tw, th = g.tileWidth, g.tileHeight
		local lx, ly = x - (g.x or 0), y - (g.y or 0)
		for ty = floor((ly - r + EPS) / th), ceil((ly + r - EPS) / th) - 1 do
			for tx = floor((lx - r + EPS) / tw), ceil((lx + r - EPS) / tw) - 1 do
				if g:solidAt(tx, ty) and circleBox(lx, ly, r, tx * tw, ty * th, tw, th) then
					return true
				end
			end
		end
	end
	return false
end

-- Moves `e` by (dx, dy) world px, stopping at solid tiles and `solid` entities: x first, then y, in
-- sub-steps of at most half a tile, so fast movers do not tunnel and diagonal moves round corners.
-- Returns the distance moved on each axis and whether x / y were blocked. Circles move as their
-- bounding box. Entities `e` already overlaps do not block it (it can leave them).
function Methods.moveAndCollide(self: any, e: any, dx: number, dy: number): (number, number, boolean, boolean)
	local hb = e.hitbox
	if hb == nil then
		error(`moveAndCollide: {e.kind} #{e.id} has no hitbox`, 2)
	end
	local st = stateOf(self)
	local isCircle, x, y, w, h = shapeOf(e, hb)
	if isCircle then
		x, y, w, h = x - w, y - h, w * 2, h * 2
	end
	local n = 1
	local grids = self.grids
	if grids ~= nil then
		for _, g in grids do
			n = math.max(n, ceil(abs(dx) / (g.tileWidth * 0.5)), ceil(abs(dy) / (g.tileHeight * 0.5)))
		end
	end
	local sx, sy = dx / n, dy / n
	local mx, my = 0, 0
	local hitX, hitY = dx == 0, dy == 0
	local blockedX, blockedY = false, false
	for _ = 1, n do
		if not hitX then
			local a, blocked = sweep(self, st, e, x + mx, y + my, w, h, sx, false)
			mx += a
			if blocked then
				hitX, blockedX = true, true
			end
		end
		if not hitY then
			local a, blocked = sweep(self, st, e, x + mx, y + my, w, h, sy, true)
			my += a
			if blocked then
				hitY, blockedY = true, true
			end
		end
		if hitX and hitY then
			break
		end
	end
	if mx ~= 0 or my ~= 0 then
		local p = e.parent
		if p == nil then
			e.x += mx
			e.y += my
		else
			local a, b, c, d = entity.matrix(p)
			local det = a * d - b * c
			if det ~= 0 then
				e.x += (d * mx - c * my) / det
				e.y += (a * my - b * mx) / det
			end
		end
		if e._cbuild == st.build then
			unlinkCells(st, e)
		else
			st.count += 1
		end
		insert(st, e)
	end
	return mx, my, blockedX, blockedY
end

export type Hit = {
	x: number, -- where the segment enters the shape (world px)
	y: number,
	t: number, -- fraction along the segment, 0..1
	nx: number, -- the surface normal there ((0, 0) when the segment starts inside)
	ny: number,
	entity: any, -- the entity hit, or nil for a tile
	grid: any, -- the grid hit, or nil for an entity
	tx: number?, -- the tile hit (0-based)
	ty: number?,
}

-- The nearest hit of the segment (x1, y1) → (x2, y2) against solid tiles and entity hitboxes, or nil.
-- opts: `query` (kind or tag of entities that count; all with nil), `ignore` (an entity to skip, e.g.
-- the shooter), `tiles = false` / `entities = false` to leave either out. Ties: tiles, then lower id.
function Methods.raycast(self: any, x1: number, y1: number, x2: number, y2: number, opts: { [string]: any }?): Hit?
	local o: { [string]: any } = opts or {}
	local bestT, bnx, bny = HUGE, 0, 0
	local bgrid: any = nil
	local btx, bty = 0, 0
	local grids = self.grids
	if o.tiles ~= false and grids ~= nil then
		for _, g in grids do
			local t, nx, ny, tx, ty = rayTiles(g, x1, y1, x2, y2, bestT)
			if t < bestT then
				bestT, bnx, bny, bgrid, btx, bty = t, nx, ny, g, tx, ty
			end
		end
	end
	local best: any = nil
	if o.entities ~= false then
		local st = stateOf(self)
		local t, nx, ny, e = rayEntities(self, st, x1, y1, x2, y2, o.query, o.ignore, bestT)
		if e ~= nil then
			bestT, bnx, bny, best, bgrid = t, nx, ny, e, nil
		end
	end
	if best == nil and bgrid == nil then
		return nil
	end
	return {
		x = x1 + (x2 - x1) * bestT,
		y = y1 + (y2 - y1) * bestT,
		t = bestT,
		nx = bnx,
		ny = bny,
		entity = best,
		grid = bgrid,
		tx = if bgrid ~= nil then btx else nil,
		ty = if bgrid ~= nil then bty else nil,
	}
end

----------------------------------------------------------------------------------------------------
-- Debug drawing

-- Appends one stroke-only canvas `rect` per live hitbox in `scene` (circles as fully rounded rects),
-- in world px, and returns `items`. For the debug overlay.
function collide.debugItems(scene: any, items: { any }, color: string?): { any }
	local stroke = color or "#0f0"
	for _, e in scene._list do
		local hb = e.hitbox
		if e.alive and hb ~= nil then
			local isCircle, a, b, c, d = shapeOf(e, hb)
			if isCircle then
				table.insert(items, { "rect", a - c, b - c, c * 2, c * 2, stroke = stroke, width = 1, radius = c })
			else
				table.insert(items, { "rect", a, b, c, d, stroke = stroke, width = 1 })
			end
		end
	end
	return items
end

----------------------------------------------------------------------------------------------------
-- The feature

local function checkHitbox(e: any, hb: any)
	local ok = type(hb) == "table"
	if ok then
		if hb.r ~= nil then
			ok = type(hb.r) == "number" and hb.r >= 0
		else
			ok = type(hb.w) == "number" and type(hb.h) == "number" and hb.w >= 0 and hb.h >= 0
		end
		ok = ok and (hb.ox == nil or type(hb.ox) == "number") and (hb.oy == nil or type(hb.oy) == "number")
	end
	if not ok then
		error("spawn " .. tostring(e.kind) .. ": hitbox must be { w, h, ox?, oy? } (a box) or { r, ox?, oy? } (a circle), sizes >= 0", 4)
	end
end

local function markDirty(scene: any, _dt: number, _state: any)
	local st = scene._collide
	if st ~= nil then
		st.dirty = true
	end
end

registry.feature({
	name = "collide",
	order = 50,
	game = function(game: any): any
		local cfg = game.config.collide
		local cell = 32
		if cfg ~= nil then
			local c = if type(cfg) == "table" then cfg.cell else 0
			if c ~= nil and (type(c) ~= "number" or c <= 0) then
				error("config.collide.cell must be a positive number of pixels (default 32)", 3)
			end
			cell = c or 32
		end
		return { cell = cell }
	end,
	scene = function(scene: any, state: any)
		scene._collide = newState(state.cell)
	end,
	spawn = function(e: any, _fields: any, _state: any)
		local hb = e.hitbox
		if hb == nil then
			return
		end
		checkHitbox(e, hb)
		local st = e.scene._collide
		if not st.dirty then
			insert(st, e)
			st.count += 1
		end
	end,
	prestep = markDirty,
	poststep = markDirty,
	methods = { scene = Methods },
})

return collide
