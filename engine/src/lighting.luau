--!strict
-- Lighting (feature 22): a darkness layer with lights cut through it.
--
-- Tern's `ui.canvas` has no blend modes and (measured) draws no `path` items, so the darkness is made of
-- translucent `rect` items in the scene's light layer (world space; the camera wraps it like any world
-- layer). The view is cut into horizontal bands `band` px tall (aligned to the world, so nothing
-- shimmers while the camera scrolls). In each band every light covers a chord per ring level; the band
-- is split into spans of equal darkness level and each dark span becomes one rect, extended downwards
-- while the next band has the identical span. Levels do not stack: a span at level c is drawn once with
-- alpha ambient·c/rings, so overlapping lights never darken each other's light.
--   - ring i of n is the disc of radius r·(n+i)/(2n): the inner half of a light is fully lit, the outer
--     half fades to the ambient darkness in n steps;
--   - lights with a colour get a round translucent glow rect (`radius`), under the darkness;
--   - all of it inside one `clip` item at the camera view. No lights in view: a single `rect`.
-- The rects are rebuilt only when the lights, the view or the settings changed; above `maxItems` the
-- band height doubles until it fits. Flicker draws from a per-scene `rng:fork("lighting")` stream, so it
-- never shifts gameplay randomness. No metatables (the Tern UI bundle has none).
local registry = require("./registry")

local FLICKER_DEPTH = 0.25 -- flicker = 1 shrinks a light by up to a quarter
local FLICKER_EASE = 0.5 -- each step closes half the gap to a new random level

local Methods: { [string]: any } = {}

-- Scratch (rebuild-local, reused): the visible lights.
local LX: { number } = {}
local LY: { number } = {}
local LR: { number } = {}
local LC: { any } = {} -- colour string or false
-- Scratch for one band: one ring's chords, then the sorted span events of every ring.
local CLO: { number } = {}
local CHI: { number } = {}
local EVX: { number } = {}
local EVD: { number } = {}
-- Fill per darkness level ("" = fully transparent, not drawn).
local FILL: { string } = {}
-- The dark spans of the current and the previous band, with the rect each one is drawn by.
type Row = { n: number, x0: { number }, x1: { number }, lv: { number }, it: { any } }
local rowA: Row = { n = 0, x0 = {}, x1 = {}, lv = {}, it = {} }
local rowB: Row = { n = 0, x0 = {}, x1 = {}, lv = {}, it = {} }
-- The cull rect of the light being gathered.
local cullX0, cullY0, cullX1, cullY1 = 0, 0, 0, 0

local colorMemo: { [string]: string } = {}

-- "#rgb" / "#rrggbb" → "#rrggbb" (lower case); nil when the value is not one of those.
local function normColor(v: any): string?
	if type(v) ~= "string" then
		return nil
	end
	local s = v :: string
	local known = colorMemo[s]
	if known then
		return known
	end
	local out: string? = nil
	if string.match(s, "^#%x%x%x%x%x%x$") then
		out = string.lower(s)
	elseif string.match(s, "^#%x%x%x$") then
		local r, g, b = string.sub(s, 2, 2), string.sub(s, 3, 3), string.sub(s, 4, 4)
		out = string.lower(`#{r}{r}{g}{g}{b}{b}`)
	end
	if out then
		colorMemo[s] = out
	end
	return out
end

local function colorOf(v: any, what: string): string
	local c = normColor(v)
	if c == nil then
		error(`{what} must be "#rgb" or "#rrggbb" (lighting adds the alpha), got {tostring(v)}`, 0)
	end
	return c :: string
end

local function alphaHex(a: number): string
	return string.format("%02x", math.round(math.clamp(a, 0, 1) * 255))
end

-- Validates a light spec (`{ r, color?, intensity?, flicker?, offset?, on? }` or a radius) into a fresh
-- table of its own (flicker writes `level` into it).
local function newLight(spec: any, what: string): any
	if type(spec) == "number" then
		spec = { r = spec }
	end
	if type(spec) ~= "table" then
		error(what .. ": a light is a table like { r = 48 }, got " .. typeof(spec), 0)
	end
	local r = spec.r
	if type(r) ~= "number" or r <= 0 then
		error(`{what}: light r must be a positive number, got {tostring(r)}`, 0)
	end
	local intensity = if spec.intensity == nil then 1 else spec.intensity
	if type(intensity) ~= "number" or intensity < 0 then
		error(`{what}: light intensity must be a number >= 0, got {tostring(intensity)}`, 0)
	end
	local flicker = if spec.flicker == nil then 0 else spec.flicker
	if type(flicker) ~= "number" or flicker < 0 or flicker > 1 then
		error(`{what}: light flicker must be a number in 0..1, got {tostring(flicker)}`, 0)
	end
	local color: string? = nil
	if spec.color ~= nil then
		color = colorOf(spec.color, `{what}: light color`)
	end
	local offset: { number }? = nil
	local o = spec.offset
	if o ~= nil then
		if type(o) ~= "table" or type(o[1]) ~= "number" or type(o[2]) ~= "number" then
			error(what .. ": light offset must be { dx, dy }", 0)
		end
		offset = { o[1], o[2] }
	end
	return {
		r = r,
		color = color,
		intensity = intensity,
		flicker = flicker,
		offset = offset,
		on = spec.on ~= false,
		level = if type(spec.level) == "number" then spec.level else 1, -- kept by game:restore
	}
end

-- Adds a static light at a world point; returns it (move it by setting `x`/`y`, switch with `on`).
function Methods.add(self: any, x: number, y: number, r: number, opts: { [string]: any }?): any
	if type(x) ~= "number" or type(y) ~= "number" then
		error("lighting:add(x, y, r, opts?): x and y must be numbers", 2)
	end
	local spec: { [string]: any } = {}
	if opts ~= nil then
		for k, v in opts :: { [string]: any } do
			spec[k] = v
		end
	end
	spec.r = r
	local l = newLight(spec, "lighting:add")
	l.x = x
	l.y = y
	table.insert(self.lights, l)
	return l
end

-- Removes a light `add` returned; true if it was there.
function Methods.remove(self: any, light: any): boolean
	local i = table.find(self.lights, light)
	if i then
		table.remove(self.lights, i)
		return true
	end
	return false
end

-- Removes every static light (entity lights stay with their entities).
function Methods.clear(self: any)
	table.clear(self.lights)
end

local function flick(l: any, rng: any)
	local f = l.flicker
	if type(f) == "number" and f > 0 then
		local level = l.level or 1
		local target = 1 - FLICKER_DEPTH * f * rng:float()
		l.level = level + (target - level) * FLICKER_EASE
	end
end

-- Adds one light to the visible list if its disc reaches the view; returns the new count.
local function gather(l: any, x: number, y: number, n: number): number
	if l.on == false then
		return n
	end
	local r = l.r * (l.intensity or 1) * (l.level or 1)
	if r <= 0 or x + r <= cullX0 or x - r >= cullX1 or y + r <= cullY0 or y - r >= cullY1 then
		return n
	end
	n += 1
	LX[n] = x
	LY[n] = y
	LR[n] = r
	local c = l.color
	LC[n] = if c == nil then false else colorOf(c, "light color")
	return n
end

-- Records one value of the draw signature; marks the lighting dirty when it differs from last frame.
local function put(lt: any, v: any)
	local i = lt._n + 1
	lt._n = i
	local sig = lt._sig
	if sig[i] ~= v then
		sig[i] = v
		lt._dirty = true
	end
end

-- The k-th pooled rect of `pool`, set and appended to the clip's list.
local function rectItem(
	lt: any,
	pool: { any },
	k: number,
	x: number,
	y: number,
	w: number,
	h: number,
	fill: string
): any
	local item = pool[k]
	if item == nil then
		item = { "rect", x, y, w, h, fill = fill }
		pool[k] = item
	else
		item[2], item[3], item[4], item[5] = x, y, w, h
		item.fill = fill
	end
	table.insert(lt._inner, item)
	return item
end

-- Appends a dark span to a row, joining it to the previous span when that one ends here at the same level.
local function span(row: Row, a: number, b: number, level: number)
	if level <= 0 or FILL[level] == "" then
		return
	end
	local m = row.n
	if m > 0 and row.lv[m] == level and row.x1[m] == a then
		row.x1[m] = b
		return
	end
	m += 1
	row.n = m
	row.x0[m] = a
	row.x1[m] = b
	row.lv[m] = level
end

-- The dark spans of the band [y, y + band) between x0 and x1 into `row`.
local function sweep(row: Row, n: number, rings: number, x0: number, x1: number, y: number, band: number)
	local yc = y + band / 2
	local ne = 0
	for i = 1, rings do
		local f = (rings + i) / (2 * rings)
		-- this ring's chords, sorted by left end
		local m = 0
		for k = 1, n do
			local r = LR[k] * f
			-- chord at the band's middle; the band holding the centre gets the full width, so a light
			-- never falls between bands however tall they are
			local cy = LY[k]
			local dy = if cy >= y and cy < y + band then 0 else math.abs(yc - cy)
			if dy < r then
				local w = math.sqrt(r * r - dy * dy)
				local lo, hi = math.round(LX[k] - w), math.round(LX[k] + w)
				if hi > lo then
					m += 1
					local b = m - 1
					while b >= 1 and CLO[b] > lo do
						CLO[b + 1] = CLO[b]
						CHI[b + 1] = CHI[b]
						b -= 1
					end
					CLO[b + 1] = lo
					CHI[b + 1] = hi
				end
			end
		end
		-- merged into covered intervals, each one an enter (+1) and a leave (-1) event, kept sorted by x
		local k = 1
		while k <= m do
			local lo, hi = CLO[k], CHI[k]
			k += 1
			while k <= m and CLO[k] <= hi do
				if CHI[k] > hi then
					hi = CHI[k]
				end
				k += 1
			end
			for pass = 1, 2 do
				local x = if pass == 1 then lo else hi
				ne += 1
				local b = ne - 1
				while b >= 1 and EVX[b] > x do
					EVX[b + 1] = EVX[b]
					EVD[b + 1] = EVD[b]
					b -= 1
				end
				EVX[b + 1] = x
				EVD[b + 1] = if pass == 1 then 1 else -1
			end
		end
	end
	-- Sweep: the level at x is the number of rings whose covered intervals miss x.
	row.n = 0
	local depth, px = 0, x0
	for e = 1, ne do
		local x = math.clamp(EVX[e], x0, x1)
		if x > px then
			span(row, px, x, rings - depth)
			px = x
		end
		depth += EVD[e]
	end
	if x1 > px then
		span(row, px, x1, rings - depth)
	end
end

-- The darkness rects at one band height; nil when they would exceed `limit` items.
local function bands(
	lt: any,
	n: number,
	vx: number,
	vy: number,
	vw: number,
	vh: number,
	band: number,
	used: number,
	limit: number
): number?
	local rings = lt.rings
	local x0, x1 = math.floor(vx), math.ceil(vx + vw)
	local bottom = vy + vh
	local prev, cur = rowA, rowB
	prev.n = 0
	local pool = lt._pool
	local y = math.floor(vy / band) * band
	while y < bottom do
		sweep(cur, n, rings, x0, x1, y, band)
		-- a span identical to one in the band above extends that rect; anything else starts a new one
		local j = 1
		for k = 1, cur.n do
			local a, b, lv = cur.x0[k], cur.x1[k], cur.lv[k]
			while j <= prev.n and prev.x0[j] < a do
				j += 1
			end
			local item: any
			if j <= prev.n and prev.x0[j] == a and prev.x1[j] == b and prev.lv[j] == lv then
				item = prev.it[j]
				item[5] += band
			else
				used += 1
				if used > limit then
					return nil
				end
				item = rectItem(lt, pool, used, a, y, b - a, band, FILL[lv])
			end
			cur.it[k] = item
		end
		prev, cur = cur, prev
		y += band
	end
	return used
end

local function rebuild(lt: any, n: number, vx: number, vy: number, vw: number, vh: number, ambient: number)
	local dark = colorOf(lt.color, "lighting.color")
	if n == 0 then
		local rect = lt._dark
		rect[2], rect[3], rect[4], rect[5] = vx, vy, vw, vh
		rect.fill = dark .. alphaHex(ambient)
		lt._top = rect
		return
	end
	local rings = lt.rings
	table.clear(FILL)
	for c = 1, rings do
		local a = alphaHex(ambient * c / rings)
		FILL[c] = if a == "00" then "" else dark .. a
	end
	local band = lt.band
	local limit = lt.maxItems
	while true do
		table.clear(lt._inner)
		-- Glow: a round translucent rect per coloured light, under the darkness.
		local glows = 0
		local tint = alphaHex(lt.tint)
		if tint ~= "00" then
			local pool = lt._glowPool
			for k = 1, n do
				local c = LC[k]
				if c then
					glows += 1
					local r = LR[k]
					rectItem(lt, pool, glows, LX[k] - r, LY[k] - r, 2 * r, 2 * r, c .. tint).radius = r
				end
			end
		end
		-- Above the limit: double the band height, unless one band already spans the view.
		local last = band >= vh
		if bands(lt, n, vx, vy, vw, vh, band, glows, if last then math.huge else limit) ~= nil or last then
			break
		end
		band *= 2
	end
	lt.bandUsed = band
	local clip = lt._clip
	clip[2], clip[3], clip[4], clip[5] = vx, vy, vw, vh
	lt._top = clip
end

-- Per-scene settings saved by the snapshot hook and put back by restore.
local SETTINGS = { "ambient", "layer", "rings", "tint", "band", "maxItems", "color" }

local function newLighting(scene: any): any
	local sc = scene.lighting
	if sc ~= nil and sc ~= false and type(sc) ~= "table" then
		error(`scene "{scene.name}": the lighting field must be a config table or false, got {typeof(sc)}`, 0)
	end
	local gc = scene.game.config.lighting
	if gc ~= nil and type(gc) ~= "table" then
		error(`config.lighting must be a table, got {typeof(gc)}`, 0)
	end
	local function opt(key: string, default: any): any
		if sc == false then
			return if key == "ambient" then 0 else default
		end
		if sc ~= nil and sc[key] ~= nil then
			return sc[key]
		end
		if gc ~= nil and gc[key] ~= nil then
			return gc[key]
		end
		return default
	end
	local ambient = opt("ambient", 0)
	if type(ambient) ~= "number" or ambient < 0 or ambient > 1 then
		error(`lighting config: ambient must be a number in 0..1, got {tostring(ambient)}`, 0)
	end
	local layer = opt("layer", "light")
	if type(layer) ~= "string" then
		error(`lighting config: layer must be a layer name, got {typeof(layer)}`, 0)
	end
	local rings = opt("rings", 3)
	if type(rings) ~= "number" or rings < 1 or rings > 16 or rings % 1 ~= 0 then
		error(`lighting config: rings must be a whole number in 1..16, got {tostring(rings)}`, 0)
	end
	local tint = opt("tint", 0.2)
	if type(tint) ~= "number" or tint < 0 or tint > 1 then
		error(`lighting config: tint must be a number in 0..1, got {tostring(tint)}`, 0)
	end
	local band = opt("band", 4)
	if type(band) ~= "number" or band < 1 or band % 1 ~= 0 then
		error(`lighting config: band must be a whole number >= 1, got {tostring(band)}`, 0)
	end
	local maxItems = opt("maxItems", 2000)
	if type(maxItems) ~= "number" or maxItems < 1 then
		error(`lighting config: maxItems must be a positive number, got {tostring(maxItems)}`, 0)
	end
	local lt: any = {}
	for k, fn in Methods do
		lt[k] = fn
	end
	lt.ambient = ambient
	lt.layer = layer
	lt.rings = rings
	lt.tint = tint
	lt.band = band
	lt.maxItems = maxItems
	lt.color = colorOf(opt("color", "#000000"), "lighting config: color")
	lt.lights = {}
	lt.drawn = 0
	lt.bandUsed = band
	lt.rng = scene.game.rng:fork("lighting")
	lt._sig = {}
	lt._n = 0
	lt._dirty = true
	lt._pool = {}
	lt._glowPool = {}
	lt._inner = {}
	lt._clip = { "clip", 0, 0, 0, 0, lt._inner }
	lt._dark = { "rect", 0, 0, 0, 0, fill = "#000000" }
	lt._top = lt._dark
	return lt
end

registry.feature({
	name = "lighting",
	order = 70,
	game = function(_game: any): any
		return { drew = {} :: { [string]: boolean } } -- layer names darkened this frame
	end,
	scene = function(scene: any, _state: any)
		scene.lighting = newLighting(scene)
	end,
	spawn = function(e: any, fields: any, _state: any)
		if fields.light ~= nil then
			e.light = newLight(fields.light, `spawn {e.kind}`)
		end
	end,
	poststep = function(scene: any, _dt: number, _state: any)
		local lt = scene.lighting
		if lt == nil then
			return
		end
		local rng = lt.rng
		for _, l in lt.lights do
			flick(l, rng)
		end
		for _, e in scene._list do
			local l = e.light
			if e.alive and type(l) == "table" then
				flick(l, rng)
			end
		end
	end,
	draw = function(scene: any, layers: { [string]: { any } }, state: any)
		local lt = scene.lighting
		if lt == nil then
			return
		end
		local ambient = math.clamp(lt.ambient, 0, 1)
		local name = lt.layer
		if ambient <= 0 or state.drew[name] then
			return
		end
		local list = layers[name]
		if list == nil then
			error(`lighting: scene "{scene.name}" does not draw layer "{name}"; add it to the layers`, 0)
		end
		state.drew[name] = true
		local size = scene.game.size
		local vx, vy, vw, vh = 0, 0, size[1], size[2]
		local cam = scene.camera
		if cam ~= nil and not cam.screen[name] then
			vx, vy, vw, vh = cam:view()
		end
		cullX0, cullY0, cullX1, cullY1 = vx, vy, vx + vw, vy + vh
		local n = 0
		for _, l in lt.lights do
			n = gather(l, l.x, l.y, n)
		end
		for _, e in scene._list do
			local l = e.light
			if e.alive and type(l) == "table" then
				local x, y = e:world()
				local o = l.offset
				if o then
					x += o[1]
					y += o[2]
				end
				n = gather(l, x, y, n)
			end
		end
		lt._n = 0
		lt._dirty = false
		put(lt, vx)
		put(lt, vy)
		put(lt, vw)
		put(lt, vh)
		put(lt, ambient)
		put(lt, lt.rings)
		put(lt, lt.tint)
		put(lt, lt.color)
		put(lt, lt.band)
		put(lt, lt.maxItems)
		for k = 1, n do
			put(lt, LX[k])
			put(lt, LY[k])
			put(lt, LR[k])
			put(lt, LC[k])
		end
		local sig = lt._sig
		for i = #sig, lt._n + 1, -1 do
			sig[i] = nil
			lt._dirty = true
		end
		if lt._dirty then
			rebuild(lt, n, vx, vy, vw, vh, ambient)
		end
		lt.drawn = n
		table.insert(list, lt._top)
	end,
	frame = function(_game: any, _frame: any, state: any)
		table.clear(state.drew)
	end,
	-- One entry per scene on the stack (bottom first): settings, static lights, drawn count, flicker RNG.
	snapshot = function(game: any, _state: any): any
		local stack = game._stack
		if #stack == 0 then
			return nil
		end
		local scenes = {}
		for i, inst in stack do
			local lt = inst.lighting
			local d: { [string]: any } = { scene = inst.name, lights = lt.lights, drawn = lt.drawn, rng = lt.rng:state() }
			for _, key in SETTINGS do
				d[key] = lt[key]
			end
			scenes[i] = d
		end
		return { scenes = scenes }
	end,
	-- The scene hook already made fresh lighting for each restored scene; put the saved state back.
	-- Entity lights come back through the spawn hook (with their `level`).
	restore = function(game: any, data: any, _state: any)
		if type(data) ~= "table" or type(data.scenes) ~= "table" then
			return
		end
		for i, inst in game._stack do
			local lt = inst.lighting
			local d = data.scenes[i]
			if type(d) == "table" then
				for _, key in SETTINGS do
					if d[key] ~= nil then
						lt[key] = d[key]
					end
				end
				lt.drawn = tonumber(d.drawn) or 0
				table.clear(lt.lights)
				if type(d.lights) == "table" then
					for _, l in d.lights do
						table.insert(lt.lights, l)
					end
				end
				if type(d.rng) == "table" then
					lt.rng:restore(d.rng)
				end
			end
		end
	end,
})

return {}
