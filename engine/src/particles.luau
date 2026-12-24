--!strict
-- Particles (feature 13): bursts and emitters of short-lived rects, circles or atlas frames.
-- See docs/engine/particles.md.
--
--   config.particles = { dust = { count = 8, life = { 0.2, 0.5 }, speed = { 10, 40 }, angle = { 200, 340 },
--                                 gravity = 200, drag = 0.9, size = { 1, 3 }, colors = { "#c8b89a" } } }
--   self.particles:burst("dust", hero.x, hero.y + 7, { count = 8 })
--   local smoke = self.particles:emitter("smoke", { follow = torch, y = -6, rate = 12 })
--   smoke:stop()
--
-- Every scene instance gets `scene.particles`, a service holding that scene's particles. Particles live
-- in a ring of struct-of-arrays slots (oldest first, at most `cap`; a full ring replaces its oldest).
-- They age and move in the prestep hook, so a particle born during a step is drawn where it was born.
-- Emitters run in the poststep hook (after the scene's step), so a followed entity's move this step
-- counts. Randomness comes from `game.rng:fork("particles")`, so particles never change gameplay
-- randomness. Each slot keeps its own canvas item tables: a steady frame allocates nothing.
-- No metatables (the Tern UI bundle has none): the service and handles carry function fields.

local registry = require("./registry")

local DEFAULT_CAP = 1500
local DEG = math.pi / 180

-- A resolved atlas frame ("atlas/frame").
type Frame = {
	spec: string, -- "atlas/frame"
	data: any, -- the atlas table it came from (re-resolved when the asset is replaced)
	token: string,
	iw: number,
	ih: number,
	fx: number,
	fy: number,
	w: number,
	h: number,
}

type Def = {
	name: string,
	count: number,
	lifeLo: number,
	lifeHi: number,
	speedLo: number,
	speedHi: number,
	angleLo: number,
	angleHi: number,
	gravity: number,
	drag: number,
	sizeLo: number,
	sizeHi: number,
	scaleLo: number,
	scaleHi: number,
	colors: { string },
	shape: string,
	sprite: string?,
	shrink: boolean,
	alpha: boolean,
	layer: string?,
}

local KEYS: { [string]: boolean } = {
	count = true,
	life = true,
	speed = true,
	angle = true,
	gravity = true,
	drag = true,
	size = true,
	scale = true,
	colors = true,
	color = true,
	shape = true,
	sprite = true,
	fade = true,
	layer = true,
}
local SHAPES: { [string]: boolean } = { rect = true, circle = true, sprite = true }
local FADES: { [string]: boolean } = { shrink = true, alpha = true, both = true, none = true }

-- Alpha fades: each colour gets a ramp of ALPHA_LEVELS 8-digit hex inks (alpha k / ALPHA_LEVELS of the
-- colour's own alpha), built once per colour string, so drawing only looks one up.
local ALPHA_LEVELS = 32
local ramps: { [string]: { string } } = {}

local function rampOf(color: string, owner: string): { string }
	local ramp = ramps[color]
	if ramp ~= nil then
		return ramp
	end
	local hex = string.match(color, "^#(%x+)$")
	local n = if hex then #hex else 0
	if n ~= 3 and n ~= 4 and n ~= 6 and n ~= 8 then
		error(`particles "{owner}": an alpha fade needs #hex colours (#rgb, #rgba, #rrggbb or #rrggbbaa), got {color}`, 0)
	end
	local h = hex :: string
	local rgb: string
	local base = 1
	if n <= 4 then
		local r, g, b = string.sub(h, 1, 1), string.sub(h, 2, 2), string.sub(h, 3, 3)
		rgb = r .. r .. g .. g .. b .. b
		if n == 4 then
			local a = string.sub(h, 4, 4)
			base = (tonumber(a .. a, 16) :: number) / 255
		end
	else
		rgb = string.sub(h, 1, 6)
		if n == 8 then
			base = (tonumber(string.sub(h, 7, 8), 16) :: number) / 255
		end
	end
	local out: { string } = {}
	for k = 1, ALPHA_LEVELS do
		out[k] = string.format("#%s%02x", rgb, math.floor(base * k / ALPHA_LEVELS * 255 + 0.5))
	end
	ramps[color] = out
	return out
end

local Methods: { [string]: any } = {}

local function range(v: any, what: string, owner: string): (number, number)
	if type(v) == "number" then
		return v, v
	end
	if type(v) == "table" and type(v[1]) == "number" and type(v[2]) == "number" then
		return v[1], v[2]
	end
	error(`particles "{owner}": {what} must be a number or \{lo, hi}, got {tostring(v)}`, 0)
end

local function num(v: any, what: string, owner: string): number
	if type(v) ~= "number" then
		error(`particles "{owner}": {what} must be a number, got {tostring(v)}`, 0)
	end
	return v
end

local function checkColors(v: any, owner: string): { string }
	if type(v) ~= "table" or #v == 0 then
		error(`particles "{owner}": colors must be a non-empty list of colours`, 0)
	end
	for _, c in v do
		if type(c) ~= "string" then
			error(`particles "{owner}": colors must be a non-empty list of colours`, 0)
		end
	end
	return v
end

local function checkColor(v: any, owner: string): string
	if type(v) ~= "string" then
		error(`particles "{owner}": color must be a colour string, got {tostring(v)}`, 0)
	end
	return v
end

local function checkShape(v: any, owner: string): string
	if type(v) ~= "string" or not SHAPES[v] then
		error(`particles "{owner}": shape must be "rect", "circle" or "sprite", got {tostring(v)}`, 0)
	end
	return v
end

-- fade → shrinks, fades alpha.
local function checkFade(v: any, owner: string): (boolean, boolean)
	if type(v) ~= "string" or not FADES[v] then
		error(`particles "{owner}": fade must be "shrink", "alpha", "both" or "none", got {tostring(v)}`, 0)
	end
	return v == "shrink" or v == "both", v == "alpha" or v == "both"
end

local function checkAlpha(shape: string, owner: string)
	if shape == "sprite" then
		error(`particles "{owner}": sprite particles can only shrink (canvas images have no alpha); use fade "shrink" or "none"`, 0)
	end
end

local function checkSprite(v: any, owner: string): string
	if type(v) ~= "string" or string.find(v, "/", 1, true) == nil then
		error(`particles "{owner}": sprite must be "atlas/frame", got {tostring(v)}`, 0)
	end
	return v
end

-- A definition table → Def (validated).
local function compile(name: string, t: any): Def
	if type(t) ~= "table" then
		error(`particles "{name}": the definition must be a table, got {typeof(t)}`, 0)
	end
	for k in t do
		if type(k) ~= "string" or not KEYS[k] then
			local known: { string } = {}
			for key in KEYS do
				table.insert(known, key)
			end
			table.sort(known)
			error(`particles "{name}": unknown key "{tostring(k)}" (keys: {table.concat(known, ", ")})`, 0)
		end
	end
	local d: Def = {
		name = name,
		count = 1,
		lifeLo = 1,
		lifeHi = 1,
		speedLo = 0,
		speedHi = 0,
		angleLo = 0,
		angleHi = 360,
		gravity = 0,
		drag = 1,
		sizeLo = 2,
		sizeHi = 2,
		scaleLo = 1,
		scaleHi = 1,
		colors = { "#ffffff" },
		shape = "rect",
		sprite = nil,
		shrink = true,
		alpha = false,
		layer = nil,
	}
	local count = t.count
	if count ~= nil then
		if type(count) ~= "number" or count < 0 then
			error(`particles "{name}": count must be a number ≥ 0, got {tostring(count)}`, 0)
		end
		d.count = math.floor(count)
	end
	if t.life ~= nil then
		d.lifeLo, d.lifeHi = range(t.life, "life", name)
	end
	if t.speed ~= nil then
		d.speedLo, d.speedHi = range(t.speed, "speed", name)
	end
	if t.angle ~= nil then
		d.angleLo, d.angleHi = range(t.angle, "angle", name)
	end
	if t.gravity ~= nil then
		d.gravity = num(t.gravity, "gravity", name)
	end
	if t.drag ~= nil then
		local drag = num(t.drag, "drag", name)
		if drag < 0 or drag > 1 then
			error(`particles "{name}": drag must be between 0 and 1 (the velocity kept per second), got {drag}`, 0)
		end
		d.drag = drag
	end
	if t.size ~= nil then
		d.sizeLo, d.sizeHi = range(t.size, "size", name)
	end
	if t.scale ~= nil then
		d.scaleLo, d.scaleHi = range(t.scale, "scale", name)
	end
	if t.colors ~= nil then
		d.colors = table.clone(checkColors(t.colors, name))
	elseif t.color ~= nil then
		d.colors = { checkColor(t.color, name) }
	end
	if t.shape ~= nil then
		d.shape = checkShape(t.shape, name)
	end
	if t.sprite ~= nil then
		d.sprite = checkSprite(t.sprite, name)
		if t.shape == nil then
			d.shape = "sprite"
		end
	end
	if d.shape == "sprite" and d.sprite == nil then
		error(`particles "{name}": shape "sprite" needs sprite = "atlas/frame"`, 0)
	end
	if t.fade ~= nil then
		d.shrink, d.alpha = checkFade(t.fade, name)
	end
	if d.alpha then
		checkAlpha(d.shape, name)
		for _, c in d.colors do
			rampOf(c, name)
		end
	end
	if t.layer ~= nil then
		if type(t.layer) ~= "string" then
			error(`particles "{name}": layer must be a layer name, got {tostring(t.layer)}`, 0)
		end
		d.layer = t.layer
	end
	return d
end

-- Resolves "atlas/frame" through the assets service, by the sprites' rules: a named frame (grid index
-- or rectangle), else a grid index written as a number string. Cached per spec while the atlas table
-- stays the same.
local function frameFor(svc: any, spec: string, owner: string): Frame
	local game = svc._game
	local assets = game.assets
	if type(assets) ~= "table" or type(assets.get) ~= "function" then
		error(`particles "{owner}": sprite particles need the assets service (game.assets)`, 0)
	end
	local at = string.find(spec, "/", 1, true) :: number
	local atlasName = string.sub(spec, 1, at - 1)
	local data = (assets :: any):get("atlas", atlasName)
	local cached: Frame? = svc._frames[spec]
	if cached ~= nil and cached.data == data then
		return cached
	end
	if type(data) ~= "table" then
		error(`particles "{owner}": atlas "{atlasName}" is not a table`, 0)
	end
	local image, iw, ih = data.image, data.imageWidth, data.imageHeight
	if type(image) ~= "string" or type(iw) ~= "number" or type(ih) ~= "number" then
		error(`particles "{owner}": atlas "{atlasName}" needs image, imageWidth and imageHeight`, 0)
	end
	local key = string.sub(spec, at + 1)
	local named = data.frames
	local v: any = if type(named) == "table" then named[key] else nil
	if v == nil then
		v = tonumber(key)
	end
	local fx: number?, fy: number?, w: number?, h: number?
	if type(v) == "number" then
		local cols, tw, th = data.columns, data.tileWidth, data.tileHeight
		local count = data.count
		if
			type(cols) == "number"
			and type(tw) == "number"
			and type(th) == "number"
			and v == math.floor(v)
			and v >= 1
			and (type(count) ~= "number" or v <= count)
		then
			local spacing: number = data.spacing or 0
			local margin: number = data.margin or 0
			local i = v - 1
			fx = margin + (i % cols) * (tw + spacing)
			fy = margin + (i // cols) * (th + spacing)
			w, h = tw, th
		end
	elseif type(v) == "table" then
		if type(v.x) == "number" and type(v.y) == "number" and type(v.w) == "number" and type(v.h) == "number" then
			fx, fy, w, h = v.x, v.y, v.w, v.h
		end
	end
	if fx == nil or fy == nil or w == nil or h == nil then
		error(`particles "{owner}": atlas "{atlasName}" has no frame "{key}"`, 0)
	end
	local f: Frame = {
		spec = spec,
		data = data,
		token = image,
		iw = iw,
		ih = ih,
		fx = fx :: number,
		fy = fy :: number,
		w = w :: number,
		h = h :: number,
	}
	svc._frames[spec] = f
	return f
end

local function defOf(svc: any, name: any): Def
	local d = svc._defs[name]
	if d == nil then
		local known: { string } = {}
		for k in svc._defs do
			table.insert(known, k)
		end
		table.sort(known)
		local list = if #known > 0 then table.concat(known, ", ") else "none"
		error(`particles: no effect named "{tostring(name)}" (defined: {list})`, 3)
	end
	return d
end

local function lohi(o: any, key: string, lo: number, hi: number, owner: string): (number, number)
	local v = if o ~= nil then o[key] else nil
	if v == nil then
		return lo, hi
	end
	return range(v, key, owner)
end

-- Fills the reused spawn spec from a definition and its overrides (burst opts or emitter opts).
local function fill(svc: any, d: Def, o: any)
	local name = d.name
	if o ~= nil and type(o) ~= "table" then
		error(`particles "{name}": options must be a table, got {typeof(o)}`, 0)
	end
	local s = svc._spec
	s.def = name
	s.lifeLo, s.lifeHi = lohi(o, "life", d.lifeLo, d.lifeHi, name)
	s.speedLo, s.speedHi = lohi(o, "speed", d.speedLo, d.speedHi, name)
	s.angleLo, s.angleHi = lohi(o, "angle", d.angleLo, d.angleHi, name)
	local gravity = if o ~= nil then o.gravity else nil
	s.gravity = if gravity ~= nil then num(gravity, "gravity", name) else d.gravity
	local drag = if o ~= nil then o.drag else nil
	drag = if drag ~= nil then num(drag, "drag", name) else d.drag
	s.k = if drag == 1 then 1 else math.clamp(drag, 0, 1) ^ svc._dt
	local shape = if o ~= nil then o.shape else nil
	local sprite = if o ~= nil then o.sprite else nil
	if sprite ~= nil then
		sprite = checkSprite(sprite, name)
		if shape == nil then
			shape = "sprite"
		end
	else
		sprite = d.sprite
	end
	shape = if shape ~= nil then checkShape(shape, name) else d.shape
	s.shape = shape
	if shape == "sprite" then
		if sprite == nil then
			error(`particles "{name}": shape "sprite" needs sprite = "atlas/frame"`, 0)
		end
		s.frame = frameFor(svc, sprite, name)
		s.sizeLo, s.sizeHi = lohi(o, "scale", d.scaleLo, d.scaleHi, name)
	else
		s.frame = false
		s.sizeLo, s.sizeHi = lohi(o, "size", d.sizeLo, d.sizeHi, name)
	end
	local colors = if o ~= nil then o.colors else nil
	local color = if o ~= nil then o.color else nil
	if colors ~= nil then
		s.colors = checkColors(colors, name)
		s.color = nil
	elseif color ~= nil then
		s.colors = nil
		s.color = checkColor(color, name)
	else
		s.colors = d.colors
		s.color = nil
	end
	local fade = if o ~= nil then o.fade else nil
	if fade ~= nil then
		s.shrink, s.alpha = checkFade(fade, name)
	else
		s.shrink, s.alpha = d.shrink, d.alpha
	end
	if s.alpha then
		checkAlpha(shape, name)
	end
	local layer = if o ~= nil then o.layer else nil
	layer = layer or d.layer or svc._defaultLayer
	if not svc._layerSet[layer] then
		error(`particles "{name}": unknown layer "{tostring(layer)}" (layers: {table.concat(svc._layerNames, ", ")})`, 0)
	end
	s.layer = layer
end

-- Spawns one particle at (x, y) from the filled spec, into the next ring slot (replacing the oldest
-- when the ring is full).
local function spawnOne(svc: any, x: number, y: number)
	local s = svc._spec
	local rng = svc._rng
	local cap = svc.cap
	local n = svc._n
	local i: number
	if n < cap then
		i = (svc._head + n) % cap + 1
		svc._n = n + 1
	else
		i = svc._head + 1
		svc._head = i % cap
	end
	local lo, hi = s.lifeLo, s.lifeHi
	local life = if lo == hi then lo else rng:float(lo, hi)
	lo, hi = s.speedLo, s.speedHi
	local speed = if lo == hi then lo else rng:float(lo, hi)
	lo, hi = s.angleLo, s.angleHi
	local angle = (if lo == hi then lo else rng:float(lo, hi)) * DEG
	lo, hi = s.sizeLo, s.sizeHi
	local size = if lo == hi then lo else rng:float(lo, hi)
	local color = s.color
	local colors = s.colors
	if colors ~= nil then
		local nc = #colors
		color = if nc == 1 then colors[1] else colors[rng:int(1, nc)]
	end
	svc._x[i] = x
	svc._y[i] = y
	svc._vx[i] = math.cos(angle) * speed
	svc._vy[i] = math.sin(angle) * speed
	svc._g[i] = s.gravity
	svc._k[i] = s.k
	svc._age[i] = 0
	svc._life[i] = math.max(1, math.floor(life * svc._rate + 0.5))
	svc._size[i] = size
	svc._color[i] = color
	svc._shape[i] = s.shape
	svc._frame[i] = s.frame
	svc._shrink[i] = s.shrink
	svc._ramp[i] = if s.alpha then rampOf(color, s.def) else false
	svc._layer[i] = s.layer
	svc._def[i] = s.def
end

-- One step: ages every particle, drops the expired ones (keeping ring order) and moves the rest.
local function simulate(svc: any)
	local n = svc._n
	if n == 0 then
		return
	end
	local cap, head, dt = svc.cap, svc._head, svc._dt
	local X, Y, VX, VY, G, K = svc._x, svc._y, svc._vx, svc._vy, svc._g, svc._k
	local AGE, LIFE, SIZE, COLOR, SHAPE = svc._age, svc._life, svc._size, svc._color, svc._shape
	local FRAME, SHRINK, LAYER, DEF, RAMP = svc._frame, svc._shrink, svc._layer, svc._def, svc._ramp
	local w = 0
	for r = 0, n - 1 do
		local i = (head + r) % cap + 1
		local age = AGE[i] + 1
		if age < LIFE[i] then
			local k = K[i]
			local vx = VX[i] * k
			local vy = (VY[i] + G[i] * dt) * k
			local j = (head + w) % cap + 1
			w += 1
			X[j] = X[i] + vx * dt
			Y[j] = Y[i] + vy * dt
			VX[j] = vx
			VY[j] = vy
			AGE[j] = age
			if j ~= i then
				G[j] = G[i]
				K[j] = k
				LIFE[j] = LIFE[i]
				SIZE[j] = SIZE[i]
				COLOR[j] = COLOR[i]
				SHAPE[j] = SHAPE[i]
				FRAME[j] = FRAME[i]
				SHRINK[j] = SHRINK[i]
				RAMP[j] = RAMP[i]
				LAYER[j] = LAYER[i]
				DEF[j] = DEF[i]
			end
		end
	end
	svc._n = w
end

-- Runs the emitters (creation order); drops stopped ones.
local function runEmitters(svc: any)
	local list = svc._emitters
	local count = #list
	if count == 0 then
		return
	end
	local rate = svc._rate
	local w = 0
	for r = 1, count do
		local em = list[r]
		local follow = em.follow
		if em.alive and follow ~= nil and not follow.alive then
			em.alive = false
		end
		if em.alive then
			em._acc += em.rate
			if em._acc >= rate then
				fill(svc, defOf(svc, em.name), em._opts)
				local x: number, y: number = em.x, em.y
				if follow ~= nil then
					local _, _, _, _, wx, wy = follow:matrix()
					x += wx
					y += wy
				end
				while em._acc >= rate do
					em._acc -= rate
					spawnOne(svc, x, y)
				end
			end
			em._steps += 1
			local limit = em._limit
			if limit ~= nil and em._steps >= limit then
				em.alive = false
			end
		end
		if em.alive then
			w += 1
			list[w] = em
		end
	end
	for r = w + 1, count do
		list[r] = nil
	end
end

local function slotItems(svc: any, i: number): ({ any }, { any })
	local img = svc._img[i]
	if img == nil then
		img = { "image", 0, 0, 0, 0, "" }
		local clip = { "clip", 0, 0, 0, 0, { img } }
		local m = { 1, 0, 0, 1, 0, 0 }
		svc._img[i] = img
		svc._clip[i] = clip
		svc._m[i] = m
		svc._tr[i] = { "transform", m, { clip } }
	end
	return img, svc._clip[i]
end

-- Appends every visible particle (oldest first) to its layer, culled to the camera's view.
local function draw(svc: any, layers: { [string]: { any } })
	local n = svc._n
	if n == 0 then
		return
	end
	local cam = svc._scene.camera
	local cull = false
	local screen: any = nil
	local x0, y0, x1, y1 = 0, 0, 0, 0
	if type(cam) == "table" and type(cam.view) == "function" then
		local vx, vy, vw, vh = (cam :: any):view()
		x0, y0, x1, y1 = vx, vy, vx + vw, vy + vh
		screen = cam.screen
		cull = true
	end
	local size = svc._game.size
	local sw, sh = size[1], size[2]
	local cap, head = svc.cap, svc._head
	local X, Y, AGE, LIFE, SIZE = svc._x, svc._y, svc._age, svc._life, svc._size
	local COLOR, SHAPE, FRAME, SHRINK, LAYER = svc._color, svc._shape, svc._frame, svc._shrink, svc._layer
	local RECT, RAMP = svc._rect, svc._ramp
	for r = 0, n - 1 do
		local i = (head + r) % cap + 1
		local life = LIFE[i]
		local left = (life - AGE[i]) / life -- the share of life left, in (0, 1]
		local s = SIZE[i]
		if SHRINK[i] then
			s *= left
		end
		if s <= 0 then
			continue
		end
		local x, y = X[i], Y[i]
		local shape = SHAPE[i]
		local frame = FRAME[i]
		local half = s / 2
		if shape == "sprite" then
			half = math.max(frame.w, frame.h) * s / 2
		end
		local layer = LAYER[i]
		if cull then
			if screen ~= nil and screen[layer] then
				if x + half < 0 or x - half > sw or y + half < 0 or y - half > sh then
					continue
				end
			elseif x + half < x0 or x - half > x1 or y + half < y0 or y - half > y1 then
				continue
			end
		end
		local list = layers[layer]
		if list == nil then
			error(`particles: unknown layer "{layer}" while drawing`, 0)
		end
		if shape == "sprite" then
			local img, clip = slotItems(svc, i)
			img[4] = frame.iw
			img[5] = frame.ih
			img[6] = frame.token
			local w, h = frame.w, frame.h
			local ox, oy = w // 2, h // 2
			clip[4] = w
			clip[5] = h
			if s == 1 then
				local cx = math.floor(x + 0.5) - ox
				local cy = math.floor(y + 0.5) - oy
				clip[2] = cx
				clip[3] = cy
				img[2] = cx - frame.fx
				img[3] = cy - frame.fy
				table.insert(list, clip)
			else
				local m = svc._m[i]
				m[1] = s
				m[4] = s
				m[5] = x
				m[6] = y
				clip[2] = -ox
				clip[3] = -oy
				img[2] = -ox - frame.fx
				img[3] = -oy - frame.fy
				table.insert(list, svc._tr[i])
			end
		else
			local item = RECT[i]
			if item == nil then
				item = { "rect", 0, 0, 0, 0 }
				RECT[i] = item
			end
			item[2] = x - half
			item[3] = y - half
			item[4] = s
			item[5] = s
			local ramp = RAMP[i]
			item.fill = if ramp then ramp[math.ceil(left * ALPHA_LEVELS)] else COLOR[i]
			item.radius = if shape == "circle" then half else nil
			table.insert(list, item)
		end
	end
end

local function stopAll(svc: any)
	for _, em in svc._emitters do
		em.alive = false
	end
	table.clear(svc._emitters)
end

-- Adds or replaces the effect `name`. Returns the service.
function Methods.define(self: any, name: string, def: { [string]: any }): any
	if type(name) ~= "string" or name == "" then
		error("particles:define needs a name string", 2)
	end
	self._defs[name] = compile(name, def)
	self._defined[name] = def -- kept for snapshots (restored effects are compiled again)
	return self
end

-- Adds a running emitter (validated) to the service.
local function addEmitter(
	svc: any,
	name: string,
	x: number,
	y: number,
	rate: number,
	follow: any,
	duration: number?,
	limit: number?,
	opts: any
): any
	local em: any = {
		id = svc._nextEmitter,
		name = name,
		x = x,
		y = y,
		rate = rate,
		follow = follow,
		duration = duration,
		alive = true,
		_opts = opts,
		_acc = 0,
		_steps = 0,
		_limit = limit,
	}
	svc._nextEmitter += 1
	em.stop = function()
		em.alive = false
	end
	table.insert(svc._emitters, em)
	return em
end

-- Spawns the effect's `count` particles at world (x, y); `opts` overrides any definition field.
-- Returns the number spawned.
function Methods.burst(self: any, name: string, x: number, y: number, opts: { [string]: any }?): number
	local d = defOf(self, name)
	if type(x) ~= "number" or type(y) ~= "number" then
		error(`particles:burst("{name}"): x and y must be numbers`, 2)
	end
	fill(self, d, opts)
	local count = d.count
	local c = if opts ~= nil then opts.count else nil
	if c ~= nil then
		if type(c) ~= "number" or c < 0 then
			error(`particles:burst("{name}"): count must be a number ≥ 0, got {tostring(c)}`, 2)
		end
		count = math.floor(c)
	end
	for _ = 1, count do
		spawnOne(self, x, y)
	end
	return count
end

-- A running emitter: `rate` particles per second at (x, y), or at `follow`'s world position offset by
-- (x, y); stops after `duration` seconds (if given), when the followed entity is removed, or on stop().
-- Other opts fields override the definition. Returns the handle (plain fields: x, y, rate, follow,
-- alive; `handle:stop()`).
function Methods.emitter(self: any, name: string, opts: { [string]: any }): any
	defOf(self, name)
	if type(opts) ~= "table" then
		error(`particles:emitter("{name}") needs an options table \{ x, y, rate, follow?, duration? }`, 2)
	end
	local rate = opts.rate
	if type(rate) ~= "number" or rate < 0 then
		error(`particles:emitter("{name}"): rate must be a number ≥ 0 (particles per second), got {tostring(rate)}`, 2)
	end
	local follow = opts.follow
	if follow ~= nil and (type(follow) ~= "table" or type(follow.matrix) ~= "function") then
		error(`particles:emitter("{name}"): follow must be an entity`, 2)
	end
	local x, y = opts.x or 0, opts.y or 0
	if type(x) ~= "number" or type(y) ~= "number" then
		error(`particles:emitter("{name}"): x and y must be numbers`, 2)
	end
	if follow == nil and (opts.x == nil or opts.y == nil) then
		error(`particles:emitter("{name}"): give x and y, or follow = entity`, 2)
	end
	local duration = opts.duration
	local limit: number? = nil
	if duration ~= nil then
		if type(duration) ~= "number" or duration <= 0 then
			error(`particles:emitter("{name}"): duration must be a number of seconds above 0`, 2)
		end
		limit = math.max(1, math.floor(duration * self._rate + 0.5))
	end
	fill(self, defOf(self, name), opts) -- validates the overrides now, not at the first emission
	return addEmitter(self, name, x, y, rate, follow, duration, limit, opts)
end

-- Removes every particle and stops every emitter.
function Methods.clear(self: any)
	self._n = 0
	self._head = 0
	stopAll(self)
end

-- Live particles, of effect `name` or all.
function Methods.count(self: any, name: string?): number
	if name == nil then
		return self._n
	end
	local n, cap, head, DEF = 0, self.cap, self._head, self._def
	for r = 0, self._n - 1 do
		if DEF[(head + r) % cap + 1] == name then
			n += 1
		end
	end
	return n
end

local function defaultLayer(scene: any, names: { string }): string
	local preferred = scene.game.defaultLayer
	if preferred and table.find(names, preferred) then
		return preferred
	end
	if table.find(names, "world") then
		return "world"
	end
	return names[1]
end

local function newService(scene: any, defs: { any }, cap: number): any
	local game = scene.game
	local svc: any = {}
	for k, fn in Methods do
		svc[k] = fn
	end
	local names: { string } = scene.layers or game.layers
	local set: { [string]: boolean } = {}
	for _, layer in names do
		set[layer] = true
	end
	svc.cap = cap
	svc._scene = scene
	svc._game = game
	svc._rate = game.rate
	svc._dt = game.dt
	svc._rng = game.rng:fork("particles")
	svc._layerNames = names
	svc._layerSet = set
	svc._defaultLayer = defaultLayer(scene, names)
	svc._defs = {} :: { [string]: Def }
	svc._defined = {} :: { [string]: any } -- effects added by define(), as given
	svc._nextEmitter = 1
	svc._frames = {} :: { [string]: Frame }
	svc._spec = {}
	svc._emitters = {} :: { any }
	svc._head = 0 -- 0-based ring start (the oldest particle's slot − 1)
	svc._n = 0
	for _, field in { "_x", "_y", "_vx", "_vy", "_g", "_k", "_age", "_life", "_size", "_color", "_shape" } do
		svc[field] = {}
	end
	for _, field in { "_frame", "_shrink", "_ramp", "_layer", "_def", "_rect", "_img", "_clip", "_m", "_tr" } do
		svc[field] = {}
	end
	for _, list in defs do
		if list ~= nil then
			if type(list) ~= "table" then
				error(`particles: the particles config must map effect names to definitions, got {typeof(list)}`, 0)
			end
			for name, def in list do
				if type(name) ~= "string" then
					error(`particles: effect names must be strings, got {tostring(name)}`, 0)
				end
				svc._defs[name] = compile(name, def)
			end
		end
	end
	return svc
end

-- Per-particle arrays saved as plain lists (snapshot name, service array).
local SAVED: { { string } } = {
	{ "x", "_x" },
	{ "y", "_y" },
	{ "vx", "_vx" },
	{ "vy", "_vy" },
	{ "g", "_g" },
	{ "k", "_k" },
	{ "age", "_age" },
	{ "life", "_life" },
	{ "size", "_size" },
	{ "color", "_color" },
	{ "shape", "_shape" },
	{ "shrink", "_shrink" },
	{ "layer", "_layer" },
	{ "def", "_def" },
}

-- Whether an emitter still runs (a followed entity that was removed stops it at the next step).
local function running(em: any): boolean
	local f = em.follow
	return em.alive and (f == nil or f.alive)
end

-- One scene's particles as plain data: particles oldest first, emitters, the rng, define()d effects.
local function saveScene(svc: any): any
	local n, cap, head = svc._n, svc.cap, svc._head
	local p: { [string]: any } = { sprite = {}, alpha = {} }
	for _, pair in SAVED do
		p[pair[1]] = {}
	end
	for r = 1, n do
		local i = (head + r - 1) % cap + 1
		for _, pair in SAVED do
			p[pair[1]][r] = svc[pair[2]][i]
		end
		local f = svc._frame[i]
		p.sprite[r] = if f then f.spec else false
		p.alpha[r] = svc._ramp[i] ~= false
	end
	local emitters = {}
	for _, em in svc._emitters do
		if running(em) then
			local opts: { [string]: any } = {}
			local o = em._opts
			for key in KEYS do
				if key ~= "count" and o[key] ~= nil then
					opts[key] = o[key]
				end
			end
			table.insert(emitters, {
				id = em.id,
				name = em.name,
				x = em.x,
				y = em.y,
				rate = em.rate,
				follow = if em.follow then em.follow.id else nil,
				duration = em.duration,
				acc = em._acc,
				steps = em._steps,
				limit = em._limit,
				opts = opts,
			})
		end
	end
	return {
		count = n,
		particles = p,
		emitters = emitters,
		nextEmitter = svc._nextEmitter,
		rng = svc._rng:state(),
		defined = svc._defined,
	}
end

-- Rebuilds one scene's particles from saveScene data (after the scene and its entities came back).
local function loadScene(svc: any, inst: any, data: any)
	if type(data) ~= "table" then
		return
	end
	if type(data.defined) == "table" then
		for name, def in data.defined do
			svc._defs[name] = compile(name, def)
			svc._defined[name] = def
		end
	end
	if type(data.rng) == "table" then
		svc._rng:restore(data.rng)
	end
	svc._head = 0
	svc._n = 0
	local p = data.particles
	local n = math.min(tonumber(data.count) or 0, svc.cap)
	if type(p) == "table" and n > 0 then
		local skip = (tonumber(data.count) or 0) - n -- a smaller cap keeps the newest
		for i = 1, n do
			local r = i + skip
			for _, pair in SAVED do
				svc[pair[2]][i] = p[pair[1]][r]
			end
			local def = svc._def[i]
			local spec = p.sprite[r]
			svc._frame[i] = if spec then frameFor(svc, spec, def) else false
			svc._ramp[i] = if p.alpha[r] then rampOf(svc._color[i], def) else false
		end
		svc._n = n
	end
	table.clear(svc._emitters)
	local byId: { [number]: any } = {}
	for _, e in inst._list do
		byId[e.id] = e
	end
	local made: { [number]: any } = {}
	if type(data.emitters) == "table" then
		for _, s in data.emitters do
			local follow = if s.follow ~= nil then byId[s.follow] else nil
			if s.follow == nil or follow ~= nil then
				svc._nextEmitter = s.id
				local em = addEmitter(svc, s.name, s.x, s.y, s.rate, follow, s.duration, s.limit, s.opts or {})
				em._acc = s.acc
				em._steps = s.steps
				made[em.id] = em
			end
		end
	end
	svc._nextEmitter = tonumber(data.nextEmitter) or svc._nextEmitter
	-- Handles kept in the scene's own fields come back as plain copies: swap in the live handles.
	for k, v in inst do
		if type(k) == "string" and type(v) == "table" and not v._entity and type(v.rate) == "number" then
			local em = made[v.id]
			if em ~= nil and em.name == v.name then
				inst[k] = em
			end
		end
	end
end

local function capOf(v: any, where: string): number?
	if v == nil then
		return nil
	end
	if type(v) ~= "number" or v < 1 or v ~= math.floor(v) then
		error(`particles: {where} must be a whole number ≥ 1, got {tostring(v)}`, 0)
	end
	return v
end

registry.feature({
	name = "particles",
	order = 60,
	scene = function(scene: any, _state: any)
		local game = scene.game
		local config = game.config
		local cap = capOf(scene.particleCap, `scene "{scene.name}" particleCap`)
			or capOf(config.particleCap, "config.particleCap")
			or DEFAULT_CAP
		-- config.particles first, then the scene definition's own `particles` (same name wins).
		scene.particles = newService(scene, { config.particles, scene.particles }, cap)
	end,
	prestep = function(scene: any, _dt: number, _state: any)
		local svc = scene.particles
		if svc ~= nil then
			simulate(svc)
		end
	end,
	poststep = function(scene: any, _dt: number, _state: any)
		local svc = scene.particles
		if svc ~= nil then
			runEmitters(svc)
		end
	end,
	draw = function(scene: any, layers: { [string]: { any } }, _state: any)
		local svc = scene.particles
		if svc ~= nil then
			draw(svc, layers)
		end
	end,
	snapshot = function(game: any, _state: any): any
		local top = game:current()
		local svc = if top then top.particles else nil
		if type(svc) ~= "table" or svc._defs == nil then
			return nil
		end
		local live: { [string]: number } = {}
		local cap, head, DEF = svc.cap, svc._head, svc._def
		for r = 0, svc._n - 1 do
			local d = DEF[(head + r) % cap + 1]
			live[d] = (live[d] or 0) + 1
		end
		local emitters = 0
		for _, em in svc._emitters do
			if running(em) then
				emitters += 1
			end
		end
		-- Every scene on the stack (bottom first), for game:restore.
		local scenes = {}
		for i, inst in game._stack do
			local s = inst.particles
			scenes[i] = if type(s) == "table" and s._defs ~= nil then saveScene(s) else false
		end
		return { count = svc._n, live = live, emitters = emitters, scenes = scenes }
	end,
	-- game:restart discards the scenes and their services; the next scene gets a fresh service and a
	-- fresh rng fork, so restart needs no hook. game:restore rebuilds each scene's particles here.
	restore = function(game: any, data: any, _state: any)
		if type(data) ~= "table" or type(data.scenes) ~= "table" then
			return
		end
		for i, inst in game._stack do
			local svc = inst.particles
			if type(svc) == "table" and svc._defs ~= nil then
				loadScene(svc, inst, data.scenes[i])
			end
		end
	end,
})

return {}
