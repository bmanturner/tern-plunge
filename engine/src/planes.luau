--!strict
-- Perspective planes (feature 23, 2.5D, no meshes). `scene.planes` makes "mode 7" floors and ceilings
-- and side-view parallax strips out of plain canvas items:
--
--   * a floor/ceiling is one texture (a declared PNG; 1 texel = 1 world unit, the texture's top-left at
--     the world origin) seen from a camera at (x, y), heading `angle`, `height` above the plane. The view
--     below (floor) or above (ceiling) the horizon is cut into horizontal bands; each band is one `clip`
--     around one `transform` whose affine matrix is the exact perspective mapping of the band's middle
--     row (scale, rotation, offset), holding the texture image (or the tiles of it that the band covers).
--   * entities spawned with `billboard = true` draw their sprite/rect/draw at their projected floor
--     position, scaled by depth, sorted far to near, culled behind the camera and outside the view.
--   * strips: rows of an image scrolled at a parallax factor that changes linearly from the top row (far)
--     to the bottom row (near): the classic line-scroll ground of side-view games.
--
-- All three draw in screen space: their layers are marked as screen layers on the scene's camera.
-- Pure canvas: no CSS transforms (they blur canvas content); see docs/engine/planes.md for the decision.
-- No metatables (the Tern UI bundle has none): planes and the service carry methods as function fields.

local registry = require("./registry")
local scene = require("./scene")
local entity = require("./entity")
local sprite = require("./sprite")

export type Plane = {
	name: string,
	kind: string, -- "floor" | "ceiling"
	layer: string,
	image: string,
	tw: number,
	th: number,
	screen: { x: number, y: number, w: number, h: number },
	x: number,
	y: number,
	angle: number,
	horizon: number,
	height: number,
	fov: number,
	focal: number?,
	near: number,
	far: number,
	bands: number,
	wrap: boolean,
	sky: string?,
	fill: string?,
	margin: number,
	visible: boolean,
	view: (self: Plane, x: number, y: number, angle: number?) -> Plane,
	move: (self: Plane, forward: number, right: number?) -> Plane,
	turn: (self: Plane, da: number) -> Plane,
	forward: (self: Plane) -> (number, number),
	right: (self: Plane) -> (number, number),
	focalLength: (self: Plane) -> number,
	project: (self: Plane, wx: number, wy: number, wz: number?) -> (number, number, number, number),
	unproject: (self: Plane, sx: number, sy: number) -> (number?, number?),
	[string]: any,
}

export type Strips = {
	name: string,
	kind: string, -- "strips"
	layer: string,
	image: string,
	tw: number,
	th: number,
	screen: { x: number, y: number, w: number, h: number },
	near: number,
	far: number,
	bands: number,
	scroll: number,
	visible: boolean,
	view: (self: Strips, x: number) -> Strips,
	factorAt: (self: Strips, sy: number) -> number,
	[string]: any,
}

local DEFAULTS = {
	height = 32,
	fov = 1, -- radians, horizontal
	near = 1,
	bands = 60,
	margin = 64, -- world units a billboard may reach sideways past its anchor (lateral culling)
	stripBands = 16,
	stripNear = 1,
	stripFar = 0.25,
	wrapFar = 3, -- × the texture's larger side: default far distance of a wrapping plane
}

local PlaneMethods: { [string]: any } = {}
local StripMethods: { [string]: any } = {}
local ServiceMethods: { [string]: any } = {}

-- Option checking ---------------------------------------------------------------------------------------

local function num(v: any, default: number?, what: string, min: number?): number
	if v == nil then
		if default == nil then
			error(`planes: {what} is required (a number)`, 0)
		end
		return default :: number
	end
	if type(v) ~= "number" or v ~= v then
		error(`planes: {what} must be a number, got {tostring(v)}`, 0)
	end
	if min ~= nil and v < min then
		error(`planes: {what} must be at least {min}, got {v}`, 0)
	end
	return v
end

local function positive(v: any, default: number?, what: string): number
	local n = num(v, default, what)
	if n <= 0 then
		error(`planes: {what} must be positive, got {n}`, 0)
	end
	return n
end

local function count(v: any, default: number, what: string): number
	local n = num(v, default, what, 1)
	if n ~= math.floor(n) then
		error(`planes: {what} must be a whole number, got {n}`, 0)
	end
	return n
end

local function colour(v: any, what: string): string?
	if v ~= nil and type(v) ~= "string" then
		error(`planes: {what} must be a colour string, got {tostring(v)}`, 0)
	end
	return v
end

-- The texture token and size: opts.w/opts.h, else the declared image's size from the assets service.
local function texture(svc: any, opts: { [string]: any }): (string, number, number)
	local image = opts.image
	if type(image) ~= "string" then
		error(`planes: image must be a declared PNG's token (string), got {tostring(image)}`, 0)
	end
	local w, h = opts.w, opts.h
	if w == nil or h == nil then
		local assets = svc._scene.assets
		if type(assets) ~= "table" then
			error(`planes: give the size of image "{image}" (w, h): there is no assets service to look it up`, 0)
		end
		local info = assets:get("image", image)
		w = if w ~= nil then w else info.width
		h = if h ~= nil then h else info.height
	end
	return image, positive(w, nil, "w (texture width)"), positive(h, nil, "h (texture height)")
end

local function checkLayer(svc: any, layer: any)
	if type(layer) ~= "string" then
		error(`planes: layer must be a layer name, got {tostring(layer)}`, 0)
	end
	local names = scene.layers(svc._scene)
	for _, n in names do
		if n == layer then
			return
		end
	end
	error(`planes: unknown layer "{layer}" (layers: {table.concat(names, ", ")})`, 0)
end

-- The plane's rectangle on screen (virtual px): opts.screen = { x, y, w, h } or { x=, y=, w=, h= }.
local function screenRect(svc: any, opts: { [string]: any }, dy: number, dh: number): { x: number, y: number, w: number, h: number }
	local size = svc._scene.game.size
	local r = opts.screen
	if r == nil then
		return { x = 0, y = dy, w = size[1], h = dh }
	end
	if type(r) ~= "table" then
		error(`planes: screen must be a rectangle table (x, y, w, h), got {tostring(r)}`, 0)
	end
	return {
		x = num(r.x or r[1], 0, "screen.x"),
		y = num(r.y or r[2], dy, "screen.y"),
		w = positive(r.w or r[3], size[1], "screen.w"),
		h = positive(r.h or r[4], dh, "screen.h"),
	}
end

local function register(svc: any, p: any)
	if svc.byName[p.name] ~= nil then
		error(`planes: a plane named "{p.name}" already exists in scene "{svc._scene.name}" (give it a name)`, 0)
	end
	svc.byName[p.name] = p
	table.insert(svc.list, p)
end

-- Perspective planes ------------------------------------------------------------------------------------

-- The view basis: focal length F (px), forward (fx, fy), right (rx, ry), screen centre x, horizon row,
-- and the side of the horizon the plane is on (+1 floor: below, -1 ceiling: above).
-- Angle 0 looks toward -y (up the map); positive angles turn clockwise (toward +x).
local function basis(p: any): (number, number, number, number, number, number, number, number)
	local sc = p.screen
	local f = p.focal or (sc.w / 2) / math.tan(p.fov / 2)
	local s, c = math.sin(p.angle), math.cos(p.angle)
	return f, s, -c, c, s, sc.x + sc.w / 2, sc.y + p.horizon, if p.kind == "ceiling" then -1 else 1
end

-- Places the camera at world point (x, y); `angle` (radians) is kept when nil.
function PlaneMethods.view(self: any, x: number, y: number, angle: number?): any
	self.x = num(x, nil, "view x")
	self.y = num(y, nil, "view y")
	if angle ~= nil then
		self.angle = num(angle, nil, "view angle")
	end
	return self
end

-- Moves the camera `forward` world units along its heading and `right` units to its right.
function PlaneMethods.move(self: any, forward: number, right: number?): any
	local s, c = math.sin(self.angle), math.cos(self.angle)
	local r = right or 0
	self.x += s * forward + c * r
	self.y += -c * forward + s * r
	return self
end

-- Turns the camera by `da` radians (positive: clockwise, to the right).
function PlaneMethods.turn(self: any, da: number): any
	self.angle += da
	return self
end

-- The unit vector the camera looks along.
function PlaneMethods.forward(self: any): (number, number)
	return math.sin(self.angle), -math.cos(self.angle)
end

-- The unit vector to the camera's right.
function PlaneMethods.right(self: any): (number, number)
	return math.cos(self.angle), math.sin(self.angle)
end

-- The focal length in screen px: `focal` when set, else (screen width / 2) / tan(fov / 2).
function PlaneMethods.focalLength(self: any): number
	local f = basis(self)
	return f
end

-- World point (wx, wy) on the plane, `wz` world units off it toward the camera (0 when nil), to screen:
-- sx, sy, scale (screen px per world unit at that depth) and depth (distance along the heading).
-- A point at depth <= near (behind the camera) returns 0, 0, 0, depth: do not draw it.
function PlaneMethods.project(self: any, wx: number, wy: number, wz: number?): (number, number, number, number)
	local f, fx, fy, rx, ry, cx, hy, side = basis(self)
	local dx, dy = wx - self.x, wy - self.y
	local z = dx * fx + dy * fy
	if z <= self.near then
		return 0, 0, 0, z
	end
	local s = f / z
	return cx + (dx * rx + dy * ry) * s, hy + side * (self.height - (wz or 0)) * s, s, z
end

-- Screen point → the world point on the plane under it; nil, nil on the far side of the horizon.
function PlaneMethods.unproject(self: any, sx: number, sy: number): (number?, number?)
	local f, fx, fy, rx, ry, cx, hy, side = basis(self)
	local t = side * (sy - hy)
	if t <= 0 then
		return nil, nil
	end
	local z = self.height * f / t
	local u = (sx - cx) * z / f
	return self.x + fx * z + rx * u, self.y + fy * z + ry * u
end

-- The reused tables of band `i`: one clip holding one transform holding the texture tiles.
local function bandSlot(p: any, i: number): any
	local slot = p._bands[i]
	if slot == nil then
		local m = { 1, 0, 0, 1, 0, 0 }
		local inner = {}
		local tf = { "transform", m, inner }
		slot = { clip = { "clip", 0, 0, 0, 0, { tf } }, m = m, inner = inner, tiles = {} }
		p._bands[i] = slot
	end
	return slot
end

local function rectItem(p: any, key: string, x: number, y: number, w: number, h: number, fill: string): any
	local item = p[key]
	if item == nil then
		item = { "rect", 0, 0, 0, 0 }
		p[key] = item
	end
	item[2], item[3], item[4], item[5] = x, y, w, h
	item.fill = fill
	return item
end

-- Appends the plane's items to `list`: the `fill` rect, the `sky` rect, then one clip per drawn band.
-- Returns the number of bands drawn.
local function drawPlane(p: any, list: { any }): number
	local sc = p.screen
	local f, fx, fy, rx, ry, cx, hy, side = basis(p)
	local top: number, bottom: number
	if side > 0 then
		top, bottom = math.max(sc.y, math.ceil(hy)), sc.y + sc.h
	else
		top, bottom = sc.y, math.min(sc.y + sc.h, math.floor(hy))
	end
	local rows = bottom - top
	local fill, sky = p.fill, p.sky
	if fill ~= nil and rows > 0 then
		table.insert(list, rectItem(p, "_fillItem", sc.x, top, sc.w, rows, fill))
	end
	if sky ~= nil then
		local y0, y1 = bottom, sc.y + sc.h
		if side > 0 then
			y0, y1 = sc.y, top
		end
		if y1 > y0 then
			table.insert(list, rectItem(p, "_skyItem", sc.x, y0, sc.w, y1 - y0, sky))
		end
	end
	if rows <= 0 then
		return 0
	end
	local n = math.max(1, math.min(p.bands, math.floor(rows)))
	local height, far, tw, th, image = p.height, p.far, p.tw, p.th, p.image
	local cf = fx * p.x + fy * p.y -- camera · forward
	local cr = rx * p.x + ry * p.y -- camera · right
	local half = sc.w / 2
	local used = 0
	for i = 0, n - 1 do
		local y0 = top + math.floor(i * rows / n)
		local y1 = if i == n - 1 then bottom else top + math.floor((i + 1) * rows / n)
		local ym = (y0 + y1) / 2
		local t = side * (ym - hy) -- px from the horizon (> 0 on the plane's side)
		if y1 > y0 and t > 0 then
			local zm = height * f / t -- depth of the band's middle row
			if zm <= far then
				local k = t / height -- horizontal px per world unit (= f / zm)
				local g = t * t / (height * f) -- vertical px per world unit of depth (= height·f / zm²)
				-- The band's footprint on the texture: the texels it can show. Across, the drawn width;
				-- in depth, from the true depth of its near edge to the far end of the drawn (affine)
				-- band, which stops short of the true far edge. Clamping to the true near depth keeps a
				-- band near the horizon from showing texels that lie in front of it.
				local u = half / k
				local za = zm + (y1 - y0) / (2 * g)
				local zb = height * f / (side * ((if side > 0 then y1 else y0) - hy))
				local ax, ay = p.x + fx * za, p.y + fy * za
				local bx, by = p.x + fx * zb, p.y + fy * zb
				local ux, uy = rx * u, ry * u
				local minx = math.min(ax - ux, ax + ux, bx - ux, bx + ux)
				local maxx = math.max(ax - ux, ax + ux, bx - ux, bx + ux)
				local miny = math.min(ay - uy, ay + uy, by - uy, by + uy)
				local maxy = math.max(ay - uy, ay + uy, by - uy, by + uy)
				local i0: number, i1: number = math.floor(minx / tw), math.ceil(maxx / tw) - 1
				local j0: number, j1: number = math.floor(miny / th), math.ceil(maxy / th) - 1
				if not p.wrap then
					i0, i1, j0, j1 = math.max(i0, 0), math.min(i1, 0), math.max(j0, 0), math.min(j1, 0)
				end
				if i0 <= i1 and j0 <= j1 then
					used += 1
					local slot = bandSlot(p, used)
					local clip = slot.clip
					clip[2], clip[3], clip[4], clip[5] = sc.x, y0, sc.w, y1 - y0
					-- texture (tx, ty) → screen: sx = cx + k·(r·(T−C)), sy = ym − side·g·(f·(T−C) − zm)
					local m = slot.m
					m[1], m[2], m[3], m[4] = k * rx, -side * g * fx, k * ry, -side * g * fy
					m[5], m[6] = cx - k * cr, ym + side * g * (cf + zm)
					local inner, tiles = slot.inner, slot.tiles
					table.clear(inner)
					local q = 0
					for jj = j0, j1 do
						for ii = i0, i1 do
							q += 1
							local img = tiles[q]
							if img == nil then
								img = { "image", 0, 0, 0, 0, "" }
								tiles[q] = img
							end
							img[2], img[3], img[4], img[5], img[6] = ii * tw, jj * th, tw, th, image
							table.insert(inner, img)
						end
					end
					table.insert(list, clip)
				end
			end
		end
	end
	return used
end

local function newPlane(svc: any, kind: string, opts: { [string]: any }): any
	local image, tw, th = texture(svc, opts)
	local layer = if opts.layer ~= nil then opts.layer else kind
	checkLayer(svc, layer)
	local name = opts.name or layer
	if type(name) ~= "string" then
		error(`planes: name must be a string, got {tostring(name)}`, 0)
	end
	local size = svc._scene.game.size
	local sc = screenRect(svc, opts, 0, size[2])
	local wrap = opts.wrap == true
	local fov = num(opts.fov, DEFAULTS.fov, "fov")
	if fov <= 0 or fov >= math.pi then
		error(`planes: fov must be between 0 and pi radians, got {fov}`, 0)
	end
	local far = positive(opts.far, if wrap then DEFAULTS.wrapFar * math.max(tw, th) else math.huge, "far")
	if wrap and far == math.huge then
		error("planes: a wrapping plane needs a finite far distance (it would tile to the horizon)", 0)
	end
	local p: any = {
		name = name,
		kind = kind,
		layer = layer,
		image = image,
		tw = tw,
		th = th,
		screen = sc,
		x = num(opts.x, tw / 2, "x"),
		y = num(opts.y, th / 2, "y"),
		angle = num(opts.angle, 0, "angle"),
		horizon = num(opts.horizon, if kind == "ceiling" then sc.h * 2 / 3 else sc.h / 3, "horizon"),
		height = positive(opts.height, DEFAULTS.height, "height"),
		fov = fov,
		focal = if opts.focal ~= nil then positive(opts.focal, nil, "focal") else nil,
		near = positive(opts.near, DEFAULTS.near, "near"),
		far = far,
		bands = count(opts.bands, DEFAULTS.bands, "bands"),
		wrap = wrap,
		sky = colour(opts.sky, "sky"),
		fill = colour(opts.fill, "fill"),
		margin = num(opts.margin, DEFAULTS.margin, "margin", 0),
		visible = opts.visible ~= false,
		_bands = {},
	}
	for k, fn in PlaneMethods do
		p[k] = fn
	end
	register(svc, p)
	if svc.main == nil then
		svc.main = p
	end
	return p
end

-- Parallax strips ---------------------------------------------------------------------------------------

-- Scrolls the strips as if the camera's left edge stood at world x.
function StripMethods.view(self: any, x: number): any
	self.scroll = num(x, nil, "strips view x")
	return self
end

-- The parallax factor at screen row `sy`: `far` at the strip's top edge, `near` at its bottom edge.
function StripMethods.factorAt(self: any, sy: number): number
	local sc = self.screen
	local a = math.clamp((sy - sc.y) / sc.h, 0, 1)
	return self.far + (self.near - self.far) * a
end

local function drawStrips(p: any, list: { any }): number
	local sc = p.screen
	local rows = sc.h
	local n = math.max(1, math.min(p.bands, math.floor(rows)))
	local tw, th, image, scroll = p.tw, p.th, p.image, p.scroll
	local top = sc.y
	for i = 0, n - 1 do
		local y0 = top + math.floor(i * rows / n)
		local y1 = if i == n - 1 then top + rows else top + math.floor((i + 1) * rows / n)
		local slot = p._bands[i + 1]
		if slot == nil then
			local inner = {}
			slot = { clip = { "clip", 0, 0, 0, 0, inner }, inner = inner, tiles = {} }
			p._bands[i + 1] = slot
		end
		local clip, inner, pool = slot.clip, slot.inner, slot.tiles
		clip[2], clip[3], clip[4], clip[5] = sc.x, y0, sc.w, y1 - y0
		local o = math.floor(scroll * StripMethods.factorAt(p, (y0 + y1) / 2) + 0.5) % tw
		local tiles = math.ceil((sc.w + o) / tw)
		table.clear(inner)
		for k = 1, tiles do
			local img = pool[k]
			if img == nil then
				img = { "image", 0, 0, 0, 0, "" }
				pool[k] = img
			end
			img[2], img[3], img[4], img[5], img[6] = sc.x - o + (k - 1) * tw, top, tw, th, image
			table.insert(inner, img)
		end
		table.insert(list, clip)
	end
	return n
end

local function newStrips(svc: any, opts: { [string]: any }): any
	local image, tw, th = texture(svc, opts)
	local layer = if opts.layer ~= nil then opts.layer else "strips"
	checkLayer(svc, layer)
	local name = opts.name or layer
	if type(name) ~= "string" then
		error(`planes: name must be a string, got {tostring(name)}`, 0)
	end
	local size = svc._scene.game.size
	local p: any = {
		name = name,
		kind = "strips",
		layer = layer,
		image = image,
		tw = tw,
		th = th,
		screen = screenRect(svc, opts, size[2] - th, th),
		near = num(opts.near, DEFAULTS.stripNear, "near"),
		far = num(opts.far, DEFAULTS.stripFar, "far"),
		bands = count(opts.bands, DEFAULTS.stripBands, "bands"),
		scroll = num(opts.scroll, 0, "scroll"),
		visible = opts.visible ~= false,
		_bands = {},
	}
	for k, fn in StripMethods do
		p[k] = fn
	end
	register(svc, p)
	return p
end

-- The service (`scene.planes`) -------------------------------------------------------------------------

local function optsOf(opts: any): { [string]: any }
	if opts == nil then
		return {}
	end
	if type(opts) ~= "table" then
		error(`planes: options must be a table, got {typeof(opts)}`, 0)
	end
	return opts
end

-- A floor: the texture below the horizon (see docs/engine/planes.md for the options).
function ServiceMethods.floor(self: any, opts: { [string]: any }?): any
	return newPlane(self, "floor", optsOf(opts))
end

-- A ceiling: the texture above the horizon, seen from below.
function ServiceMethods.ceiling(self: any, opts: { [string]: any }?): any
	return newPlane(self, "ceiling", optsOf(opts))
end

-- Side-view parallax strips.
function ServiceMethods.strips(self: any, opts: { [string]: any }?): any
	return newStrips(self, optsOf(opts))
end

-- The plane or strips named `name`, or nil.
function ServiceMethods.get(self: any, name: string): any
	return self.byName[name]
end

-- Removes the plane or strips named `name` (the next frame no longer draws it).
function ServiceMethods.remove(self: any, name: string)
	local p = self.byName[name]
	if p == nil then
		return
	end
	self.byName[name] = nil
	self.stats.bands[name] = nil
	local i = table.find(self.list, p)
	if i ~= nil then
		table.remove(self.list, i)
	end
	if self.main == p then
		self.main = nil
		for _, other in self.list do
			if other.kind ~= "strips" then
				self.main = other
				break
			end
		end
	end
end

-- Snapshot and restore ----------------------------------------------------------------------------------

-- Everything needed to make the plane again: its options, view and camera fields as plain data.
local function savePlane(p: any): any
	local sc = p.screen
	local screen = { x = sc.x, y = sc.y, w = sc.w, h = sc.h }
	if p.kind == "strips" then
		return {
			name = p.name,
			kind = p.kind,
			layer = p.layer,
			image = p.image,
			w = p.tw,
			h = p.th,
			screen = screen,
			near = p.near,
			far = p.far,
			bands = p.bands,
			scroll = p.scroll,
			visible = p.visible,
		}
	end
	return {
		name = p.name,
		kind = p.kind,
		layer = p.layer,
		image = p.image,
		w = p.tw,
		h = p.th,
		screen = screen,
		x = p.x,
		y = p.y,
		angle = p.angle,
		horizon = p.horizon,
		height = p.height,
		fov = p.fov,
		focal = p.focal,
		near = p.near,
		far = if p.far == math.huge then nil else p.far, -- plain data stays finite (JSON-safe)
		bands = p.bands,
		wrap = p.wrap,
		sky = p.sky,
		fill = p.fill,
		margin = p.margin,
		visible = p.visible,
	}
end

local function saveScene(svc: any): any
	local list: { any } = {}
	for _, p in svc.list do
		table.insert(list, savePlane(p))
	end
	return { list = list, main = if svc.main then svc.main.name else nil }
end

-- Rebuilds a fresh scene's planes from saveScene data, then points the scene's own fields that held a
-- plane (restored as plain copies) at the live planes.
local function loadScene(svc: any, inst: any, saved: any)
	local list: any = saved.list
	if type(list) ~= "table" then
		return
	end
	for _, s in list do
		local opts: any = s
		if type(opts) == "table" then
			if opts.kind == "strips" then
				newStrips(svc, opts)
			elseif opts.kind == "floor" or opts.kind == "ceiling" then
				newPlane(svc, opts.kind, opts)
			end
		end
	end
	local main = saved.main
	svc.main = if type(main) == "string" then svc.byName[main] else nil
	for k, v in inst do
		if type(k) == "string" and type(v) == "table" and not v._entity and type(v.name) == "string" then
			local live = svc.byName[v.name]
			if live ~= nil and live ~= v and live.kind == v.kind and live.layer == v.layer then
				inst[k] = live
			end
		end
	end
end

-- Billboards --------------------------------------------------------------------------------------------

local function drawRect(e: any, items: { any })
	local r = e.rect
	local w, h = r.w or 0, r.h or 0
	local a, b, c, d, x, y = entity.matrix(e)
	if a == 1 and b == 0 and c == 0 and d == 1 then
		local item = e._billboardRect
		if item == nil then
			item = { "rect", 0, 0, 0, 0 }
			e._billboardRect = item
		end
		item[2], item[3], item[4], item[5] = x - w / 2, y - h / 2, w, h
		item.fill, item.stroke, item.width, item.radius = r.fill, r.stroke, r.width, r.radius
		table.insert(items, item)
	else
		table.insert(items, {
			"transform",
			{ a, b, c, d, x, y },
			{ { "rect", -w / 2, -h / 2, w, h, fill = r.fill, stroke = r.stroke, width = r.width, radius = r.radius } },
		})
	end
end

-- What a billboard looks like in world coordinates: its own draw (as spawned), else its sprite, else its
-- rect.
local function drawFlat(e: any, items: { any })
	local d = e._billboardDraw
	if d ~= nil then
		(d :: any)(e, items)
	elseif e.sprite ~= nil then
		sprite.draw(e, items)
	elseif e.rect ~= nil then
		drawRect(e, items)
	end
end

-- `e.draw` of a billboard: queues the entity (the feature's draw hook projects, sorts and draws it).
local function billboardDraw(e: any, items: { any })
	if not e.billboard then
		drawFlat(e, items)
		return
	end
	local state = e.scene.game.features.planes
	local n = state.pending + 1
	state.pending = n
	local rec: any = state.pool[n]
	if rec == nil then
		local m = { 1, 0, 0, 1, 0, 0 }
		local inner = {}
		rec = { e = false, list = false, z = 0, id = 0, m = m, inner = inner, item = { "transform", m, inner } } :: any
		state.pool[n] = rec
	end
	rec.e = e
	rec.list = items
end

local function byDepth(p: any, q: any): boolean
	if p.z ~= q.z then
		return p.z > q.z
	end
	return p.id < q.id
end

-- The plane draws in screen space: keep the scene's camera from wrapping the layer.
local function screenLayer(inst: any, layer: string)
	local cam = inst.camera
	if type(cam) == "table" then
		local screen = cam.screen
		if type(screen) == "table" then
			screen[layer] = true
		end
	end
end

local function drawBillboards(inst: any, state: any)
	local n = state.pending
	local svc = inst.planes
	if n == 0 then
		if svc ~= nil then
			svc.stats.billboards, svc.stats.culled = 0, 0
		end
		return
	end
	state.pending = 0
	local pool, live = state.pool, state.live
	table.clear(live)
	local culled = 0
	for i = 1, n do
		local rec = pool[i]
		local e = rec.e
		local which = e.billboard
		local p = if svc == nil then nil elseif which == true then svc.main else svc.byName[which]
		if p == nil or p.kind == "strips" then
			rec.e, rec.list = false, false
			state.pending = 0
			error(`{e.kind} #{e.id}: billboard needs a floor or ceiling plane ("{tostring(which)}") in scene "{inst.name}"`, 0)
		end
		local wx, wy = e:world()
		local sx, sy, s, z = PlaneMethods.project(p, wx, wy, e.elevation)
		local sc = p.screen
		local reach = p.margin * s
		if s > 0 and z <= p.far and p.visible and sx + reach >= sc.x and sx - reach <= sc.x + sc.w then
			local m = rec.m
			m[1], m[2], m[3], m[4], m[5], m[6] = s, 0, 0, s, sx - s * wx, sy - s * wy
			rec.z, rec.id = z, e.id
			table.insert(live, rec)
		else
			culled += 1
			rec.e, rec.list = false, false
		end
	end
	table.sort(live, byDepth)
	for _, rec in live do
		local e = rec.e
		local inner = rec.inner
		table.clear(inner)
		drawFlat(e, inner)
		table.insert(rec.list, rec.item)
		screenLayer(inst, e.layer)
		rec.e, rec.list = false, false
	end
	if svc ~= nil then
		svc.stats.billboards, svc.stats.culled = #live, culled
	end
end

registry.feature({
	name = "planes",
	order = 65,
	game = function(_game: any): any
		return {
			pending = 0, -- billboards queued by entity draws, drawn by this scene's draw hook
			pool = {} :: { any }, -- reused billboard records
			live = {} :: { any }, -- this frame's visible billboards, sorted far to near
		}
	end,
	scene = function(inst: any, _state: any)
		local svc: any = {
			list = {} :: { any },
			byName = {} :: { [string]: any },
			main = nil,
			-- Last frame's counts (kept off the planes so snapshots do not depend on drawing).
			stats = { billboards = 0, culled = 0, bands = {} :: { [string]: number } },
			_scene = inst,
		}
		for k, fn in ServiceMethods do
			svc[k] = fn
		end
		inst.planes = svc
	end,
	spawn = function(e: any, fields: { [string]: any }, _state: any)
		local b = fields.billboard
		if b == nil or b == false then
			return
		end
		if b ~= true and type(b) ~= "string" then
			error(`{e.kind}: billboard must be true or a plane name, got {tostring(b)}`, 0)
		end
		local elevation = fields.elevation
		if elevation ~= nil and type(elevation) ~= "number" then
			error(`{e.kind}: elevation must be a number, got {tostring(elevation)}`, 0)
		end
		e._billboardDraw = e.draw
		e.draw = billboardDraw
	end,
	draw = function(inst: any, layers: any, state: any)
		local svc = inst.planes
		if svc ~= nil then
			for _, p in svc.list do
				if p.visible then
					local list = layers[p.layer]
					if list == nil then
						error(`planes: "{p.name}" draws into layer "{p.layer}", which scene "{inst.name}" does not have`, 0)
					end
					screenLayer(inst, p.layer)
					svc.stats.bands[p.name] = if p.kind == "strips" then drawStrips(p, list) else drawPlane(p, list)
				else
					svc.stats.bands[p.name] = 0
				end
			end
		end
		drawBillboards(inst, state)
	end,
	-- `planes`: a summary of the top scene's planes; `scenes`: every stack scene's planes in full (bottom
	-- first; false for a scene without any), for game:restore.
	snapshot = function(game: any, _state: any): any
		local scenes: { any } = {}
		local found = false
		for i, inst in game._stack do
			local svc = inst.planes
			if type(svc) == "table" and svc.list ~= nil and #svc.list > 0 then
				scenes[i] = saveScene(svc)
				found = true
			else
				scenes[i] = false
			end
		end
		if not found then
			return nil
		end
		local top = game:current()
		local svc = if top then top.planes else nil
		local out: { any } = {}
		if type(svc) == "table" and svc.list ~= nil then
			for _, p in svc.list do
				if p.kind == "strips" then
					table.insert(out, { name = p.name, kind = p.kind, scroll = p.scroll })
				else
					table.insert(out, {
						name = p.name,
						kind = p.kind,
						x = p.x,
						y = p.y,
						angle = p.angle,
						height = p.height,
						horizon = p.horizon,
					})
				end
			end
		end
		return { planes = out, scenes = scenes }
	end,
	-- Scenes (and their planes) are discarded by a restart; only the billboard queue is per game.
	restart = function(_game: any, state: any)
		state.pending = 0
	end,
	-- game:restore makes fresh scene instances: rebuild each one's planes from the snapshot.
	restore = function(game: any, data: any, state: any)
		state.pending = 0
		local scenes: any = if type(data) == "table" then data.scenes else nil
		if type(scenes) ~= "table" then
			return
		end
		for i, inst in game._stack do
			local svc = inst.planes
			local saved = scenes[i]
			if type(svc) == "table" and svc.list ~= nil and type(saved) == "table" then
				loadScene(svc, inst, saved)
			end
		end
	end,
})

return {}
