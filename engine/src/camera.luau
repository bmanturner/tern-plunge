--!strict
-- Camera and viewport (feature 4). Every scene instance gets `scene.camera`: a world point at the
-- view center (`x`, `y`, fractional), a `zoom`, optional `bounds`, following with lerp and a deadzone,
-- a deterministic shake, per-layer parallax and screen-space layers. In the `frame` hook (order 90,
-- after every draw) each world layer's items become one `transform` item holding the original list
-- (no copy; the wrapper is reused every frame), unless that transform is the identity. See
-- docs/engine/camera.md.
-- No metatables (the Tern UI bundle has none): a camera carries its methods as function fields.

local registry = require("./registry")

export type Camera = {
	x: number,
	y: number,
	zoom: number,
	bounds: { x: number, y: number, w: number, h: number }?,
	target: any,
	lerp: number,
	deadzone: { w: number, h: number }?,
	offset: { x: number, y: number },
	shaking: { amplitude: number, ticks: number, total: number, x: number, y: number },
	screen: { [string]: boolean },
	factors: { [string]: { number } },
	follow: (self: Camera, target: any, opts: { [string]: any }?) -> Camera,
	unfollow: (self: Camera) -> Camera,
	moveTo: (self: Camera, x: number, y: number) -> Camera,
	clampTo: (self: Camera, x: number?, y: number?, w: number?, h: number?) -> Camera,
	shake: (self: Camera, amplitude: number, ticks: number) -> Camera,
	parallax: (self: Camera, layer: string, fx: number, fy: number?) -> Camera,
	view: (self: Camera) -> (number, number, number, number),
	toWorld: (self: Camera, sx: number, sy: number) -> (number, number),
	toScreen: (self: Camera, wx: number, wy: number) -> (number, number),
	[string]: any,
}

local DEFAULT_SCREEN_LAYERS = { "ui", "hud" }
-- Below this distance a lerping camera lands exactly on its goal (so it settles instead of creeping).
local SETTLE = 0.01

local Methods: { [string]: any } = {}

local function pair(v: any, what: string, a: string, b: string): (number, number)
	if type(v) ~= "table" then
		error(`camera: {what} must be a pair of numbers ({a}, {b}), got {tostring(v)}`, 3)
	end
	local p, q = v[a] or v[1], v[b] or v[2]
	if type(p) ~= "number" or type(q) ~= "number" then
		error(`camera: {what} must be a pair of numbers ({a}, {b})`, 3)
	end
	return p, q
end

-- Clamps the center so the view stays inside `bounds`; a view larger than the bounds centers on them.
local function clamp(cam: any)
	local b = cam.bounds
	if b == nil then
		return
	end
	local z = cam.zoom
	local hw, hh = cam._size[1] / z / 2, cam._size[2] / z / 2
	if b.w <= hw * 2 then
		cam.x = b.x + b.w / 2
	else
		cam.x = math.clamp(cam.x, b.x + hw, b.x + b.w - hw)
	end
	if b.h <= hh * 2 then
		cam.y = b.y + b.h / 2
	else
		cam.y = math.clamp(cam.y, b.y + hh, b.y + b.h - hh)
	end
end

-- The screen translation (whole virtual px) for a layer with parallax factors fx, fy. A layer at factor
-- f is drawn as if the camera stood at home + (camera − home)·f, home being the view center (w/2, h/2),
-- so every layer lines up while the camera is at home.
local function translation(cam: any, fx: number, fy: number): (number, number)
	local size = cam._size
	local hw, hh = size[1] / 2, size[2] / 2
	local z = cam.zoom
	local s = cam.shaking
	local cx = hw + (cam.x - hw) * fx
	local cy = hh + (cam.y - hh) * fy
	return math.floor(hw - cx * z + s.x + 0.5), math.floor(hh - cy * z + s.y + 0.5)
end

-- The point the camera wants to center on: the target's world position plus offset.
local function goal(cam: any): (number, number)
	local _, _, _, _, tx, ty = cam.target:matrix()
	return tx + cam.offset.x, ty + cam.offset.y
end

-- Follows `target` (an entity): opts.lerp (fraction of the gap closed per step, 0 < lerp <= 1, default 1),
-- opts.deadzone = {w, h} (world px box around the center the target moves in freely), opts.offset =
-- {x, y} (added to the target's position), opts.snap (default true: jump to the target now).
function Methods.follow(self: any, target: any, opts: { [string]: any }?): any
	if type(target) ~= "table" or type(target.matrix) ~= "function" then
		error("camera:follow needs an entity", 2)
	end
	local o: { [string]: any } = opts or {}
	local lerp = o.lerp or 1
	if type(lerp) ~= "number" or lerp <= 0 or lerp > 1 then
		error(`camera:follow: lerp must be a number in (0, 1], got {tostring(lerp)}`, 2)
	end
	self.target = target
	self.lerp = lerp
	if o.deadzone ~= nil then
		local w, h = pair(o.deadzone, "deadzone", "w", "h")
		self.deadzone = { w = w, h = h }
	else
		self.deadzone = nil
	end
	local off = self.offset
	if o.offset ~= nil then
		off.x, off.y = pair(o.offset, "offset", "x", "y")
	else
		off.x, off.y = 0, 0
	end
	if o.snap ~= false then
		self.x, self.y = goal(self)
		clamp(self)
	end
	return self
end

-- Stops following; the camera stays where it is.
function Methods.unfollow(self: any): any
	self.target = nil
	return self
end

-- Centers the view on world point (x, y) now (still clamped to bounds).
function Methods.moveTo(self: any, x: number, y: number): any
	if type(x) ~= "number" or type(y) ~= "number" then
		error("camera:moveTo needs x, y numbers", 2)
	end
	self.x, self.y = x, y
	clamp(self)
	return self
end

-- Keeps the view inside the world rect (x, y, w, h), e.g. the map; a smaller rect is centered.
-- `camera:clampTo()` with no arguments removes the bounds.
function Methods.clampTo(self: any, x: number?, y: number?, w: number?, h: number?): any
	if x == nil then
		self.bounds = nil
		return self
	end
	if type(x) ~= "number" or type(y) ~= "number" or type(w) ~= "number" or type(h) ~= "number" then
		error("camera:clampTo needs x, y, w, h numbers (or nothing to remove the bounds)", 2)
	end
	self.bounds = { x = x, y = y, w = w, h = h }
	clamp(self)
	return self
end

-- Shakes the view by up to `amplitude` virtual px, fading out over `ticks` steps. Offsets come from the
-- game RNG, so a seeded run shakes the same way every time. A weaker shake does not cut a stronger one.
function Methods.shake(self: any, amplitude: number, ticks: number): any
	if type(amplitude) ~= "number" or type(ticks) ~= "number" or ticks < 0 then
		error("camera:shake needs amplitude and ticks numbers", 2)
	end
	local s = self.shaking
	local current = if s.ticks > 0 then s.amplitude * s.ticks / s.total else 0
	if amplitude >= current then
		s.amplitude = amplitude
		s.ticks = math.floor(ticks)
		s.total = math.max(s.ticks, 1)
		if s.ticks == 0 then
			s.x, s.y = 0, 0
		end
	end
	return self
end

-- Sets layer `layer`'s parallax factors (1 = moves with the world, 0.5 = half as fast, 0 = fixed to the
-- screen but still zoomed and shaken). fy defaults to fx.
function Methods.parallax(self: any, layer: string, fx: number, fy: number?): any
	local y = if fy == nil then fx else fy
	if type(layer) ~= "string" or type(fx) ~= "number" or type(y) ~= "number" then
		error("camera:parallax needs a layer name and factor numbers", 2)
	end
	local f = self.factors[layer]
	if f == nil then
		self.factors[layer] = { fx, y }
	else
		f[1], f[2] = fx, y
	end
	return self
end

-- Screen (virtual px) point → world point, as drawn (whole-px snapping and shake included).
function Methods.toWorld(self: any, sx: number, sy: number): (number, number)
	local ex, ey = translation(self, 1, 1)
	local z = self.zoom
	return (sx - ex) / z, (sy - ey) / z
end

-- World point → screen (virtual px) point, as drawn.
function Methods.toScreen(self: any, wx: number, wy: number): (number, number)
	local ex, ey = translation(self, 1, 1)
	local z = self.zoom
	return wx * z + ex, wy * z + ey
end

-- The world rect visible on screen: x, y, w, h (for culling).
function Methods.view(self: any): (number, number, number, number)
	local ex, ey = translation(self, 1, 1)
	local z = self.zoom
	local size = self._size
	return -ex / z, -ey / z, size[1] / z, size[2] / z
end

local function listOf(v: any, what: string): any
	if type(v) ~= "table" then
		error(`camera config: {what} must be a list`, 3)
	end
	return v
end

local function newCamera(game: any, gc: { [string]: any }, sc: { [string]: any }): any
	local size = game.size
	local cam: any = {}
	for k, fn in Methods do
		cam[k] = fn
	end
	cam._size = size
	cam.x, cam.y = size[1] / 2, size[2] / 2
	local zoom = if sc.zoom ~= nil then sc.zoom else gc.zoom
	if zoom ~= nil and (type(zoom) ~= "number" or zoom <= 0) then
		error(`camera config: zoom must be a positive number, got {tostring(zoom)}`, 2)
	end
	cam.zoom = zoom or 1
	cam.bounds = nil
	cam.target = nil
	cam.lerp = 1
	cam.deadzone = nil
	cam.offset = { x = 0, y = 0 }
	cam.shaking = { amplitude = 0, ticks = 0, total = 1, x = 0, y = 0 }
	local screen: { [string]: boolean } = {}
	local names = if sc.screenLayers ~= nil then sc.screenLayers else gc.screenLayers
	for _, name in listOf(names or DEFAULT_SCREEN_LAYERS, "screenLayers") do
		screen[name] = true
	end
	cam.screen = screen
	cam.factors = {} :: { [string]: { number } }
	for _, cfg in { gc, sc } do
		if cfg.parallax ~= nil then
			for layer, f in listOf(cfg.parallax, "parallax") do
				local fx, fy = pair(f, `parallax.{tostring(layer)}`, "x", "y")
				Methods.parallax(cam, layer, fx, fy)
			end
		end
	end
	local b = if sc.bounds ~= nil then sc.bounds else gc.bounds
	if b ~= nil then
		local bx, by = pair(b, "bounds", "x", "y")
		local bw, bh = pair({ b.w or b[3], b.h or b[4] }, "bounds size", "w", "h")
		Methods.clampTo(cam, bx, by, bw, bh)
	end
	return cam
end

-- One step of following, clamping and shaking.
local function update(cam: any, rng: any)
	local target = cam.target
	if target ~= nil and not target.alive then
		cam.target = nil
		target = nil
	end
	if target ~= nil then
		local gx, gy = goal(cam)
		local x, y = cam.x, cam.y
		local dz = cam.deadzone
		if dz ~= nil then
			local hw, hh = dz.w / 2, dz.h / 2
			gx = if gx < x - hw then gx + hw elseif gx > x + hw then gx - hw else x
			gy = if gy < y - hh then gy + hh elseif gy > y + hh then gy - hh else y
		end
		local dx, dy = gx - x, gy - y
		local lerp = cam.lerp
		cam.x = if math.abs(dx * (1 - lerp)) < SETTLE then gx else x + dx * lerp
		cam.y = if math.abs(dy * (1 - lerp)) < SETTLE then gy else y + dy * lerp
	end
	clamp(cam)
	local s = cam.shaking
	if s.ticks > 0 then
		local amp = s.amplitude * s.ticks / s.total
		s.x = rng:float(-amp, amp)
		s.y = rng:float(-amp, amp)
		s.ticks -= 1
	elseif s.x ~= 0 or s.y ~= 0 then
		s.x, s.y = 0, 0
	end
end

-- Swaps `layer.items` for a one-item list holding the reused transform item, which holds the drawn list.
-- The kernel clears and refills `layer.items` next frame, so the two lists trade roles every frame:
-- no tables are made after a layer's first wrap.
local function wrap(state: any, layer: any, cam: any)
	local fx, fy = 1, 1
	local f = cam.factors[layer.name]
	if f ~= nil then
		fx, fy = f[1], f[2]
	end
	local ex, ey = translation(cam, fx, fy)
	local z = cam.zoom
	if z == 1 and ex == 0 and ey == 0 then
		return -- identity: the layer stays as drawn (no wrapper, no extra nesting level)
	end
	local w = state.wraps[layer]
	if w == nil then
		w = { item = { "transform", { 1, 0, 0, 1, 0, 0 }, {} }, spare = {} }
		state.wraps[layer] = w
	end
	local content = layer.items
	local outer = w.spare
	table.clear(outer)
	local item = w.item
	outer[1] = item
	item[3] = content
	layer.items = outer
	w.spare = content
	local m = item[2]
	m[1], m[2], m[3], m[4], m[5], m[6] = z, 0, 0, z, ex, ey
end

local function targetId(cam: any): number?
	local target = cam.target
	return if target ~= nil and target.alive then target.id else nil
end

-- One camera as plain data (everything `load` needs).
local function save(cam: any): any
	local b = cam.bounds
	local dz = cam.deadzone
	local s = cam.shaking
	local factors: { [string]: any } = {}
	for layer, f in cam.factors do
		factors[layer] = { f[1], f[2] }
	end
	local screen = {}
	for name, on in cam.screen do
		if on then
			table.insert(screen, name)
		end
	end
	table.sort(screen)
	return {
		x = cam.x,
		y = cam.y,
		zoom = cam.zoom,
		bounds = if b then { x = b.x, y = b.y, w = b.w, h = b.h } else nil,
		target = targetId(cam),
		lerp = cam.lerp,
		deadzone = if dz then { w = dz.w, h = dz.h } else nil,
		offset = { x = cam.offset.x, y = cam.offset.y },
		shaking = { amplitude = s.amplitude, ticks = s.ticks, total = s.total, x = s.x, y = s.y },
		factors = factors,
		screen = screen,
	}
end

-- The live entity with `id`: in `inst` first, then the other scenes on the stack.
local function entityById(state: any, inst: any, id: any): any
	if type(id) ~= "number" then
		return nil
	end
	for _, e in inst:each() do
		if e.id == id then
			return e
		end
	end
	for _, other in state.scenes do
		if other ~= inst then
			for _, e in other:each() do
				if e.id == id then
					return e
				end
			end
		end
	end
	return nil
end

-- Puts saved camera data (from `save`) back onto a fresh camera.
local function load(cam: any, saved: any, inst: any, state: any)
	cam.x = tonumber(saved.x) or cam.x
	cam.y = tonumber(saved.y) or cam.y
	cam.zoom = tonumber(saved.zoom) or cam.zoom
	local b = saved.bounds
	cam.bounds = if type(b) == "table" then { x = b.x, y = b.y, w = b.w, h = b.h } else nil
	cam.target = entityById(state, inst, saved.target)
	cam.lerp = tonumber(saved.lerp) or 1
	local dz = saved.deadzone
	cam.deadzone = if type(dz) == "table" then { w = dz.w, h = dz.h } else nil
	local off = saved.offset
	if type(off) == "table" then
		cam.offset.x, cam.offset.y = off.x, off.y
	end
	local ss = saved.shaking
	if type(ss) == "table" then
		local s = cam.shaking
		s.amplitude, s.ticks, s.total, s.x, s.y = ss.amplitude, ss.ticks, ss.total, ss.x, ss.y
	end
	if type(saved.factors) == "table" then
		table.clear(cam.factors)
		for layer, f in saved.factors do
			cam.factors[layer] = { f[1], f[2] }
		end
	end
	if type(saved.screen) == "table" then
		table.clear(cam.screen)
		for _, name in saved.screen do
			cam.screen[name] = true
		end
	end
end

registry.feature({
	name = "camera",
	order = 90,
	game = function(_game: any): any
		return {
			scenes = {} :: { any }, -- the scene stack, bottom first (mirrored by the scene/exit hooks)
			owner = {} :: { [string]: any }, -- layer name → the bottom-most scene drawing it (per frame)
			wraps = {} :: { [any]: any }, -- layer table → { item, spare }
		}
	end,
	scene = function(scene: any, state: any)
		local sc = scene.camera
		if sc ~= nil and type(sc) ~= "table" then
			error(`scene "{scene.name}": the camera field must be a config table, got {typeof(sc)}`, 0)
		end
		local game = scene.game
		local gc = game.config.camera
		if gc ~= nil and type(gc) ~= "table" then
			error(`config.camera must be a table, got {typeof(gc)}`, 0)
		end
		scene.camera = newCamera(game, gc or {}, sc or {})
		table.insert(state.scenes, scene)
	end,
	exit = function(scene: any, state: any)
		local i = table.find(state.scenes, scene)
		if i then
			table.remove(state.scenes, i)
		end
	end,
	poststep = function(scene: any, _dt: number, _state: any)
		local cam = scene.camera
		if cam ~= nil then
			update(cam, scene.game.rng)
		end
	end,
	frame = function(game: any, frame: any, state: any)
		local owner = state.owner
		table.clear(owner)
		for _, inst in state.scenes do
			for _, name in inst.layers or game.layers do
				if owner[name] == nil then
					owner[name] = inst
				end
			end
		end
		for _, layer in frame.layers do
			local inst = owner[layer.name]
			local cam = if inst then inst.camera else nil
			if cam ~= nil and not cam.screen[layer.name] then
				wrap(state, layer, cam)
			end
		end
	end,
	-- The top scene's camera at a glance, plus every scene's camera in full (bottom first) for restore.
	snapshot = function(game: any, state: any): any
		local top = game:current()
		local cam = if top then top.camera else nil
		if cam == nil then
			return nil
		end
		local scenes = {}
		for i, inst in state.scenes do
			scenes[i] = if inst.camera ~= nil then save(inst.camera) else false
		end
		return {
			x = cam.x,
			y = cam.y,
			zoom = cam.zoom,
			target = targetId(cam),
			shake = cam.shaking.ticks,
			scenes = scenes,
		}
	end,
	-- After game:restore rebuilt the stack (each scene got a fresh camera), put the saved ones back.
	restore = function(_game: any, data: any, state: any)
		if type(data) ~= "table" or type(data.scenes) ~= "table" then
			return
		end
		for i, inst in state.scenes do
			local saved = data.scenes[i]
			local cam = inst.camera
			if type(saved) == "table" and cam ~= nil then
				load(cam, saved, inst, state)
			end
		end
	end,
	methods = {
		scene = {
			-- The pointer in world coordinates (through this scene's camera).
			pointerWorld = function(self: any): (number, number)
				local p = self.input.pointer
				local cam = self.camera
				if cam == nil then
					return p.x, p.y
				end
				return cam:toWorld(p.x, p.y)
			end,
		},
	},
})

return {}
