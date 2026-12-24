--!strict
-- Physics (feature 20): simple bodies on top of collision. Gravity, velocity, friction, drag, bounce,
-- speed caps, one-way platforms, pushing and moving platforms that carry what stands on them.
-- See docs/engine/physics.md.
--
--   self:spawn("hero", { x = 40, y = 120, body = { w = 10, h = 14, gravity = 900 } })
--   hero.vx = 90                    -- px/s, set by the scene's step
--   if hero.body.grounded then … end
--
-- Each step (poststep, order 45, after the scene's step): kinematic bodies move by their velocity,
-- static and kinematic bodies record how far they moved (riders are carried by that much), then every
-- dynamic body in spawn order: gravity into vy (semi-implicit Euler), caps, carry, move x then y with
-- `scene:moveAndCollide` (one-way platforms limit downward moves), contact flags, then friction and drag.
-- Deterministic: fixed dt, spawn order, no randomness.

local registry = require("./registry")
local collide = require("./collide")

local floor, ceil, abs = math.floor, math.ceil, math.abs
local HUGE = math.huge
local EPS = collide.EPS
local PROBE = 0.01 -- contact probes look this far (px) beyond the hitbox
local bounds = collide.bounds

-- Numeric settings: in config.physics (defaults for every body) and in each body (overrides).
local NUMBERS: { [string]: boolean } = {
	gravity = true,
	friction = true,
	airFriction = true,
	drag = true,
	bounce = true,
	maxFall = true,
	maxSpeed = true,
	maxStep = true,
	mass = true,
}
-- Body-only spawn keys: the hitbox they make (not copied into the body) and flags.
local SHAPE: { [string]: boolean } = { w = true, h = true, ox = true, oy = true }
local FLAGS: { [string]: boolean } = { static = true, kinematic = true, oneWay = true }
-- Contact state physics keeps in the body: accepted at spawn so a snapshot's body (game:restore re-runs
-- spawn hooks with the saved fields) comes back exactly. Booleans, numbers, and `ground` (an entity).
local STATE_FLAGS: { [string]: boolean } = { grounded = true, landed = true, onCeiling = true, walkedOff = true }
local STATE_NUMBERS: { [string]: boolean } = { onWall = true, groundedTicks = true, airTicks = true }

type Settings = {
	gravity: number,
	friction: number,
	airFriction: number,
	drag: number,
	bounce: number,
	maxFall: number,
	maxSpeed: number,
	maxStep: number,
	mass: number,
}

-- A bad numeric setting's message, or nil.
local function badNumber(k: string, v: any): string?
	if type(v) ~= "number" or v ~= v then
		return `{k} must be a number`
	end
	if k ~= "gravity" and v < 0 then
		return `{k} must be >= 0`
	end
	if k == "bounce" and v > 1 then
		return "bounce must be between 0 and 1"
	end
	return nil
end

local function readConfig(cfg: any): Settings
	local s: Settings = {
		gravity = 0,
		friction = 0,
		airFriction = 0,
		drag = 0,
		bounce = 0,
		maxFall = HUGE,
		maxSpeed = HUGE,
		maxStep = HUGE,
		mass = 1,
	}
	if cfg == nil then
		return s
	end
	if type(cfg) ~= "table" then
		error("config.physics must be a table, e.g. { gravity = 900 }", 4)
	end
	for k, v in cfg do
		if type(k) ~= "string" or not NUMBERS[k] then
			error(`config.physics: unknown key "{tostring(k)}" (gravity, friction, airFriction, drag, bounce, maxFall, maxSpeed, maxStep, mass)`, 4)
		end
		local bad = badNumber(k, v)
		if bad then
			error(`config.physics.{bad}`, 4)
		end
		(s :: any)[k] = v
	end
	return s
end

local function checkBody(e: any, spec: any)
	local who = `spawn {tostring(e.kind)}: body`
	if type(spec) ~= "table" then
		error(who .. " must be a table, e.g. { w = 10, h = 14, gravity = 900 }", 4)
	end
	for k, v in spec do
		if type(k) ~= "string" then
			error(`{who} has a non-string key`, 4)
		elseif NUMBERS[k] then
			local bad = badNumber(k, v)
			if bad then
				error(`{who}.{bad}`, 4)
			end
		elseif SHAPE[k] then
			if type(v) ~= "number" or v ~= v or ((k == "w" or k == "h") and v < 0) then
				error(`{who}.{k} must be a number{if k == "w" or k == "h" then " >= 0" else ""}`, 4)
			end
		elseif FLAGS[k] or STATE_FLAGS[k] then
			if type(v) ~= "boolean" then
				error(`{who}.{k} must be true or false`, 4)
			end
		elseif STATE_NUMBERS[k] then
			if type(v) ~= "number" then
				error(`{who}.{k} must be a number`, 4)
			end
		elseif k == "ground" then
			if type(v) ~= "table" then
				error(`{who}.ground must be an entity`, 4)
			end
		elseif k == "coyote" or string.sub(k, 1, 1) == "_" then
			-- a live body's method and private fields (copying another entity's body): rebuilt, not copied
		else
			error(`{who}: unknown key "{k}"`, 4)
		end
	end
	if (spec.w == nil) ~= (spec.h == nil) then
		error(`{who} needs both w and h (or neither)`, 4)
	end
	if spec.static and spec.kinematic then
		error(`{who} cannot be both static and kinematic`, 4)
	end
end

-- body:coyote(seconds): grounded now, or walked (not jumped) off the ground at most `seconds` ago.
local function coyote(self: any, seconds: number): boolean
	if self.grounded then
		return true
	end
	return self.walkedOff == true and self.airTicks * self._dt <= seconds + 1e-9
end

----------------------------------------------------------------------------------------------------
-- Contact tests (world px; (l, t, w, h) is the mover's hitbox bounding box)

-- The other entity's box overlaps the span [a, a + len) on the cross axis by more than EPS.
local function crosses(o0: number, olen: number, a: number, len: number): boolean
	return o0 < a + len - EPS and a < o0 + olen - EPS
end

-- How far (0..d) a box with bottom `b` and columns [l, l + w) may move down before it meets the top of
-- a one-way surface it starts above: one-way tiles (grids with `oneWayAt`) and entities with `oneWay`.
-- Returns the distance, whether one stopped it, and the entity (nil for a tile). `tilesOnly` skips
-- entities (the caller has looked at them already).
local function oneWayLimit(scene: any, e: any, l: number, b: number, w: number, d: number, tilesOnly: boolean): (number, boolean, any)
	local limit, hit = d, false
	local ground: any = nil
	local grids = scene.grids
	if grids ~= nil then
		for _, g in grids do
			if g.oneWayAt ~= nil then
				local tw, th, gx, gy = g.tileWidth, g.tileHeight, g.x or 0, g.y or 0
				local tx0, tx1 = floor((l - gx + EPS) / tw), ceil((l + w - gx - EPS) / tw) - 1
				local ty = ceil((b - gy - EPS) / th)
				while gy + ty * th < b + limit do
					local found = false
					for tx = tx0, tx1 do
						if g:oneWayAt(tx, ty) then
							found = true
							break
						end
					end
					if found then
						local gap = gy + ty * th - b
						limit, hit, ground = if gap > 0 then gap else 0, true, nil
						break
					end
					ty += 1
				end
			end
		end
	end
	if tilesOnly then
		return limit, hit, ground
	end
	for _, o in scene:queryRect(l, b - EPS, w, limit + EPS) do
		if o ~= e and o.oneWay == true then
			local ox, oy, ow = bounds(o)
			if oy >= b - EPS and crosses(ox, ow, l, w) then
				-- Nearest top wins; at the same height an entity beats a tile (it can carry), the lowest id
				-- beats the others (results come in id order).
				local gap = if oy > b then oy - b else 0
				if gap < limit or (gap == limit and ground == nil) then
					limit, hit, ground = gap, true, o
				end
			end
		end
	end
	return limit, hit, ground
end

-- Is the box resting on something (a solid tile, a solid entity or a one-way top) within PROBE below?
-- Returns that and the entity it stands on (lowest id; nil for tiles).
local function below(scene: any, e: any, l: number, b: number, w: number): (boolean, any)
	local touch = scene:boxHitsTiles(l, b, w, PROBE)
	local ground: any = nil
	for _, o in scene:queryRect(l, b - EPS, w, PROBE + EPS) do
		if ground == nil and o ~= e and (o.solid == true or o.oneWay == true) then
			local ox, oy, ow = bounds(o)
			if oy >= b - EPS and crosses(ox, ow, l, w) then
				ground = o
			end
		end
	end
	if ground ~= nil then
		return true, ground
	end
	if not touch then
		local _, hit = oneWayLimit(scene, e, l, b, w, PROBE, true)
		touch = hit
	end
	return touch, nil
end

-- Is there a solid tile or solid entity in the PROBE-wide column starting at x, rows [t, t + h)?
local function side(scene: any, e: any, x: number, t: number, h: number): boolean
	if scene:boxHitsTiles(x, t, PROBE, h) then
		return true
	end
	local found = false
	for _, o in scene:queryRect(x, t, PROBE, h) do
		if not found and o ~= e and o.solid == true then
			local _, oy, _, oh = bounds(o)
			found = crosses(oy, oh, t, h)
		end
	end
	return found
end

-- `e` (mass m) was stopped `rest` px short on x: pushes the first solid dynamic body touching that
-- side by its share of `rest` (m / (m + its mass)). Returns how far that body moved.
local function push(scene: any, e: any, rest: number, m: number, s: Settings): number
	local l, t, w, h = bounds(e)
	local target: any = nil
	for _, o in scene:queryRect(if rest > 0 then l + w else l - PROBE, t, PROBE, h) do
		if target == nil and o ~= e and o.solid == true then
			local ob = o.body
			if type(ob) == "table" and not ob.static and not ob.kinematic then
				local _, oy, _, oh = bounds(o)
				if crosses(oy, oh, t, h) then
					target = o
				end
			end
		end
	end
	if target == nil then
		return 0
	end
	local tm = target.body.mass or s.mass
	local moved = scene:moveAndCollide(target, rest * m / (m + tm), 0)
	return moved
end

----------------------------------------------------------------------------------------------------
-- The step

-- Kinematic bodies move by their velocity; static and kinematic bodies record their world motion since
-- the last step (what they carry). Returns whether any of them moved.
local function moveCarriers(list: { any }, dt: number): boolean
	local moved = false
	for _, e in list do
		local b = e.body
		if b.static or b.kinematic then
			if b.kinematic then
				e.x += (e.vx or 0) * dt
				e.y += (e.vy or 0) * dt
			end
			local wx, wy = e:world()
			local px, py = b._px, b._py
			local dx = if px == nil then 0 else wx - px
			local dy = if py == nil then 0 else wy - py
			b._dx, b._dy, b._px, b._py = dx, dy, wx, wy
			if dx ~= 0 or dy ~= 0 then
				moved = true
			end
		end
	end
	return moved
end

local function stepBody(scene: any, e: any, b: any, dt: number, s: Settings)
	local g = b.gravity or s.gravity
	local vx, vy = e.vx or 0, e.vy or 0
	vy += g * dt
	local maxSpeed = b.maxSpeed or s.maxSpeed
	if vx > maxSpeed then
		vx = maxSpeed
	elseif vx < -maxSpeed then
		vx = -maxSpeed
	end
	local maxFall = b.maxFall or s.maxFall
	if vy > maxFall then
		vy = maxFall
	end
	local dx, dy = vx * dt, vy * dt
	local maxStep = b.maxStep or s.maxStep
	if dx > maxStep then
		dx = maxStep
	elseif dx < -maxStep then
		dx = -maxStep
	end
	if dy > maxStep then
		dy = maxStep
	elseif dy < -maxStep then
		dy = -maxStep
	end

	local hb = e.hitbox
	local grounded, ceiling, wall = false, false, 0
	local ground: any = nil
	local bounce = b.bounce or s.bounce
	if hb == nil then
		-- No hitbox: free motion, no contacts.
		e.x += dx
		e.y += dy
	else
		-- Ride what the body stood on last step.
		local on = b.ground
		if b.grounded and on ~= nil and on.alive then
			local ob = on.body
			if type(ob) == "table" and (ob.static or ob.kinematic) and (ob._dx ~= 0 or ob._dy ~= 0) then
				scene:moveAndCollide(e, ob._dx or 0, ob._dy or 0)
			end
		end

		-- x
		if dx ~= 0 then
			local mx, _, hitX = scene:moveAndCollide(e, dx, 0)
			if hitX then
				local m = b.mass or s.mass
				local rest = dx - mx
				if m > 0 and rest ~= 0 then
					local pushed = push(scene, e, rest, m, s)
					if pushed ~= 0 then
						local _, _, again = scene:moveAndCollide(e, pushed, 0)
						hitX = again
					end
				end
			else
				-- A move that ends exactly against a wall is a hit too (like landing exactly on a floor).
				local l, t, w, h = bounds(e)
				hitX = side(scene, e, if dx > 0 then l + w else l - PROBE, t, h)
			end
			if hitX then
				wall = if dx > 0 then 1 else -1
				vx = -vx * bounce
			end
		end

		-- y (one-way surfaces first limit a downward move)
		local hitY = false
		local oneWayHit = false
		if dy > 0 then
			local l, t, w, h = bounds(e)
			local limit, hit = oneWayLimit(scene, e, l, t + h, w, dy, false)
			if hit then
				dy, oneWayHit = limit, true
			end
		end
		if dy ~= 0 then
			local _, _, _, blocked = scene:moveAndCollide(e, 0, dy)
			hitY = blocked
		end
		if oneWayHit then
			hitY = true
		end

		local l, t, w, h = bounds(e)
		if hitY and dy < 0 then
			ceiling = true
			vy = -vy * bounce
		else
			local down = hitY and vy > 0
			if down or vy >= 0 then
				local touch, under = below(scene, e, l, t + h, w)
				grounded = down or touch
				ground = under
			end
			if grounded and vy > 0 then
				local r = vy * bounce
				vy = if r > abs(g) * dt then -r else 0
			end
		end
		if wall == 0 then
			if side(scene, e, l + w, t, h) then
				wall = 1
			elseif side(scene, e, l - PROBE, t, h) then
				wall = -1
			end
		end
	end

	-- Friction (on the ground or in the air) and drag act after the move, so a velocity the scene sets
	-- this step is used in full.
	local f = if grounded then (b.friction or s.friction) else (b.airFriction or s.airFriction)
	if f > 0 and vx ~= 0 then
		local dv = f * dt
		vx = if vx > dv then vx - dv elseif vx < -dv then vx + dv else 0
	end
	local drag = b.drag or s.drag
	if drag > 0 then
		local k = 1 - drag * dt
		if k < 0 then
			k = 0
		end
		vx *= k
		vy *= k
	end

	e.vx, e.vy = vx, vy
	local was = b.grounded
	b.landed = grounded and not was
	b.grounded = grounded
	b.onCeiling = ceiling
	b.onWall = wall
	b.ground = ground
	if grounded then
		b.groundedTicks += 1
		b.airTicks = 0
		b.walkedOff = false
	else
		b.groundedTicks = 0
		b.airTicks += 1
		if was then
			b.walkedOff = vy >= 0 -- left the ground moving up (a jump or a bounce): no coyote time
		elseif vy < 0 then
			b.walkedOff = false
		end
	end
end

local function poststep(scene: any, dt: number, s: Settings)
	local list = scene._bodies
	if list == nil then
		return
	end
	local len = #list
	if len == 0 then
		return
	end
	-- Drop removed entities and entities whose body was cleared, keeping spawn order.
	local n = 0
	for i = 1, len do
		local e = list[i]
		if e.alive and type(e.body) == "table" then
			n += 1
			list[n] = e
		end
	end
	for i = n + 1, len do
		list[i] = nil
	end
	if moveCarriers(list, dt) then
		scene:refreshCollisions() -- carriers may have moved by plain x/y writes since the grid was built
	end
	for _, e in list do
		local b = e.body
		if e.alive and not b.static and not b.kinematic then
			stepBody(scene, e, b, dt, s)
		end
	end
end

----------------------------------------------------------------------------------------------------
-- The feature

registry.feature({
	name = "physics",
	order = 45,
	game = function(game: any): any
		return readConfig(game.config.physics)
	end,
	scene = function(scene: any, _state: any)
		scene._bodies = {}
	end,
	spawn = function(e: any, fields: any, _state: any)
		local spec = fields.body
		if spec == nil then
			return
		end
		checkBody(e, spec)
		local b: { [string]: any } = {
			grounded = false,
			landed = false,
			onWall = 0,
			onCeiling = false,
			groundedTicks = 0,
			airTicks = 0,
			walkedOff = false,
			coyote = coyote,
			_dt = e.scene.game.dt,
		}
		for k, v in spec do
			if not SHAPE[k] and k ~= "coyote" and string.sub(k, 1, 1) ~= "_" then
				b[k] = v
			end
		end
		e.body = b
		if spec.static or spec.kinematic then
			-- where it stands now: its motion from here on carries riders (also right after a restore,
			-- where this equals the position the last step recorded)
			b._px, b._py = e:world()
		end
		if e.hitbox == nil and spec.w ~= nil then
			e.hitbox = { w = spec.w, h = spec.h, ox = spec.ox, oy = spec.oy }
		end
		if spec.oneWay then
			e.oneWay = true
		elseif (spec.static or spec.kinematic) and e.solid == nil then
			e.solid = true
		end
		if e.vx == nil then
			e.vx = 0
		end
		if e.vy == nil then
			e.vy = 0
		end
		table.insert(e.scene._bodies, e)
	end,
	poststep = poststep,
})

return {
	PROBE = PROBE,
}
