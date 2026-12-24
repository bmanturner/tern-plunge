--!strict
-- Sprites (feature 3): atlas frames, frame animation, flip, rotation/scale and tint.
-- See docs/engine/sprites.md and docs/engine/atlas-format.md.
--
--   scene:spawn("hero", { x = 40, y = 120, sprite = "hero/idle" })
--   scene:spawn("coin", { sprite = { atlas = "items", anim = "spin", tint = "gold", flipX = true } })
--   hero:play("run")   hero:setFrame("jump1")   hero:flip(true)   hero:setTint("flash", 6)
--
-- Per-entity sprite state is plain data on `e.sprite` (atlas, anim, frame, index, ticks, mode, finished,
-- flipX, flipY, tint, ox, oy, speed, …), so snapshots include it. The resolved atlas, frame and the
-- reused canvas items live in the private `e._sprite`. Animation advances in the poststep hook by whole
-- steps: frame k of an animation shows while floor(ticks · fps / rate) selects it.

local registry = require("./registry")
local entity = require("./entity")

local matrixOf = entity.matrix

type Rect = { x: number, y: number, w: number, h: number }

type Anim = {
	name: string,
	frames: { Rect },
	names: { any }, -- the atlas's frame names or grid indices, as written
	fps: number,
	loop: boolean,
}

type Atlas = {
	name: string,
	data: any, -- the atlas table from the assets service (compiled once per table)
	image: string,
	iw: number,
	ih: number,
	tints: { [string]: string },
	frames: { [any]: Rect }, -- resolved on first use, by name and by grid index
	anims: { [string]: Anim },
}

type State = {
	game: any,
	atlases: { [string]: Atlas },
}

-- Private per-entity state (`e._sprite`).
type Live = {
	state: State,
	atlas: Atlas,
	anim: Anim?,
	frame: Rect,
	img: { any }, -- { "image", x, y, imageW, imageH, token }
	clip: { any }, -- { "clip", x, y, w, h, { img } }
	m: { number }, -- the transform matrix, reused
	tr: { any }, -- { "transform", m, { clip } }
}

local MODES: { [string]: boolean } = { loop = true, hold = true, pingpong = true }

local function who(e: any): string
	return `{tostring(e.kind)} #{tostring(e.id)}`
end

local function sortedKeys(t: any): string
	local list: { string } = {}
	if type(t) == "table" then
		for k in t do
			table.insert(list, tostring(k))
		end
	end
	table.sort(list)
	return if #list > 0 then table.concat(list, ", ") else "none"
end

local function describe(a: Atlas): string
	return `animations: {sortedKeys(a.data.animations)}; frames: {sortedKeys(a.data.frames)}`
end

-- The rectangle of 1-based grid index k (nil when the atlas has no grid or k is out of range).
local function gridRect(a: Atlas, k: number): Rect?
	local d = a.data
	local cols, tw, th = d.columns, d.tileWidth, d.tileHeight
	if type(cols) ~= "number" or type(tw) ~= "number" or type(th) ~= "number" then
		return nil
	end
	local count = d.count
	if k ~= math.floor(k) or k < 1 or (type(count) == "number" and k > count) then
		return nil
	end
	local spacing: number = d.spacing or 0
	local margin: number = d.margin or 0
	local i = k - 1
	return {
		x = margin + (i % cols) * (tw + spacing),
		y = margin + (i // cols) * (th + spacing),
		w = tw,
		h = th,
	}
end

-- A frame by name (string) or grid index (number); nil when the atlas has no such frame.
local function frameOf(a: Atlas, key: any): Rect?
	local cached = a.frames[key]
	if cached ~= nil then
		return cached
	end
	local v = key
	if type(key) == "string" then
		local named = a.data.frames
		v = if type(named) == "table" then named[key] else nil
	end
	local out: Rect? = nil
	if type(v) == "number" then
		out = gridRect(a, v)
	elseif type(v) == "table" then
		local x: any, y: any, w: any, h: any = v.x, v.y, v.w, v.h
		if type(x) == "number" and type(y) == "number" and type(w) == "number" and type(h) == "number" then
			local r: Rect = { x = x, y = y, w = w, h = h }
			out = r
		end
	end
	if out ~= nil then
		a.frames[key] = out
	end
	return out
end

local function compile(name: string, data: any): Atlas
	if type(data) ~= "table" then
		error(`sprite: atlas "{name}" is not a table`, 0)
	end
	local image, iw, ih = data.image, data.imageWidth, data.imageHeight
	if type(image) ~= "string" or type(iw) ~= "number" or type(ih) ~= "number" then
		error(`sprite: atlas "{name}" needs image, imageWidth and imageHeight (docs/engine/atlas-format.md)`, 0)
	end
	local tints: { [string]: string } = {}
	if data.tints ~= nil then
		if type(data.tints) ~= "table" then
			error(`sprite: atlas "{name}": tints must map tint names to image tokens`, 0)
		end
		for k, v in data.tints do
			if type(k) ~= "string" or type(v) ~= "string" then
				error(`sprite: atlas "{name}": tints must map tint names to image tokens`, 0)
			end
			tints[k] = v
		end
	end
	local a: Atlas = {
		name = name,
		data = data,
		image = image,
		iw = iw,
		ih = ih,
		tints = tints,
		frames = {},
		anims = {},
	}
	local anims = data.animations
	if type(anims) == "table" then
		for animName, spec in anims do
			local where = `sprite: atlas "{name}" animation "{tostring(animName)}"`
			if type(spec) ~= "table" or type(spec.frames) ~= "table" or #spec.frames == 0 then
				error(`{where}: frames must be a non-empty list`, 0)
			end
			local fps = spec.fps
			if type(fps) ~= "number" or fps <= 0 then
				error(`{where}: fps must be a number above 0`, 0)
			end
			local rects: { Rect } = {}
			local names: { any } = {}
			for i, key in spec.frames do
				local r = frameOf(a, key)
				if r == nil then
					error(`{where}: no frame {tostring(key)} (frames: {sortedKeys(data.frames)}; grid 1..{tostring(data.count)})`, 0)
				end
				rects[i] = r
				names[i] = key
			end
			a.anims[tostring(animName)] = {
				name = tostring(animName),
				frames = rects,
				names = names,
				fps = fps,
				loop = spec.loop ~= false,
			}
		end
	end
	return a
end

local function atlasFor(state: State, name: string): Atlas
	local assets = state.game.assets
	if type(assets) ~= "table" or type(assets.get) ~= "function" then
		error("sprite: sprites need the assets service (game.assets); require the assets feature", 0)
	end
	local data = (assets :: any):get("atlas", name)
	local cached = state.atlases[name]
	if cached ~= nil and cached.data == data then
		return cached
	end
	local a = compile(name, data)
	state.atlases[name] = a
	return a
end

-- "atlas/name" → "atlas", "name"; a plain "name" → nil, "name".
local function split(spec: string): (string?, string)
	local at = string.find(spec, "/", 1, true)
	if at == nil then
		return nil, spec
	end
	return string.sub(spec, 1, at - 1), string.sub(spec, at + 1)
end

-- A still frame by name, grid index, or a numeric string.
local function stillFrame(a: Atlas, key: any): Rect?
	local r = frameOf(a, key)
	if r == nil and type(key) == "string" then
		local n = tonumber(key)
		if n ~= nil then
			r = frameOf(a, n)
		end
	end
	return r
end

local function checkTint(e: any, a: Atlas, tint: any)
	if tint ~= nil and (type(tint) ~= "string" or a.tints[tint] == nil) then
		error(`{who(e)}: atlas "{a.name}" has no tint {tostring(tint)} (tints: {sortedKeys(a.tints)})`, 0)
	end
end

local function checkMode(e: any, mode: any)
	if mode ~= nil and not MODES[mode] then
		error(`{who(e)}: sprite mode must be "loop", "hold" or "pingpong", got {tostring(mode)}`, 0)
	end
end

-- Starts `anim` from its first frame.
local function start(s: any, p: Live, anim: Anim, mode: string?, onEnd: any)
	s.anim = anim.name
	s.mode = mode or (if anim.loop then "loop" else "hold")
	s.index = 1
	s.frame = anim.names[1]
	s.ticks = 0
	s.finished = false
	s.onEnd = onEnd
	p.anim = anim
	p.frame = anim.frames[1]
end

-- Shows one still frame (no animation).
local function hold(s: any, p: Live, key: any, r: Rect)
	s.anim = nil
	s.mode = nil
	s.index = 1
	s.frame = key
	s.ticks = 0
	s.finished = false
	s.onEnd = nil
	p.anim = nil
	p.frame = r
end

local function drawSprite(e: any, items: { any })
	local p: Live? = e._sprite
	if p == nil then
		return
	end
	local s = e.sprite
	local a = p.atlas
	local f = p.frame
	local token = a.image
	local tint = s.tint
	if tint ~= nil then
		local t = a.tints[tint]
		if t == nil then
			checkTint(e, a, tint) -- errors
		end
		token = t :: string
	end
	local w, h = f.w, f.h
	local ox: number = s.ox or w // 2
	local oy: number = s.oy or h // 2
	local img, clip = p.img, p.clip
	img[4] = a.iw
	img[5] = a.ih
	img[6] = token
	local ma, mb, mc, md, x, y = matrixOf(e)
	x = math.floor(x + 0.5)
	y = math.floor(y + 0.5)
	local fx, fy = s.flipX, s.flipY
	if ma == 1 and mb == 0 and mc == 0 and md == 1 and not fx and not fy then
		local cx, cy = x - ox, y - oy
		clip[2] = cx
		clip[3] = cy
		clip[4] = w
		clip[5] = h
		img[2] = cx - f.x
		img[3] = cy - f.y
		table.insert(items, clip)
	else
		-- Flips mirror the frame in place (around its own centre), then the entity's matrix applies.
		local kx = if fx then -1 else 1
		local ky = if fy then -1 else 1
		local tx = if fx then w - 2 * ox else 0
		local ty = if fy then h - 2 * oy else 0
		local m = p.m
		m[1] = ma * kx
		m[2] = mb * kx
		m[3] = mc * ky
		m[4] = md * ky
		m[5] = ma * tx + mc * ty + x
		m[6] = mb * tx + md * ty + y
		clip[2] = -ox
		clip[3] = -oy
		clip[4] = w
		clip[5] = h
		img[2] = -ox - f.x
		img[3] = -oy - f.y
		table.insert(items, p.tr)
	end
end

local function newLive(state: State, a: Atlas, r: Rect): Live
	local img: { any } = { "image", 0, 0, 0, 0, a.image }
	local clip: { any } = { "clip", 0, 0, 0, 0, { img } }
	local m: { number } = { 1, 0, 0, 1, 0, 0 }
	return {
		state = state,
		atlas = a,
		anim = nil,
		frame = r,
		img = img,
		clip = clip,
		m = m,
		tr = { "transform", m, { clip } },
	}
end

-- Rebuilds a sprite from its own saved state (`e.sprite` as a snapshot holds it, for game:restore):
-- the same animation, frame index, ticks and flags. `onEnd` is a function and is not saved.
local function revive(e: any, saved: any, state: State)
	if type(saved.atlas) ~= "string" then
		error(`{who(e)}: saved sprite state has no atlas`, 0)
	end
	local a = atlasFor(state, saved.atlas)
	local s: any = table.clone(saved)
	local p: Live
	local animName = s.anim
	if animName ~= nil then
		local anim = if type(animName) == "string" then a.anims[animName] else nil
		if anim == nil then
			error(`{who(e)}: atlas "{a.name}" has no animation {tostring(animName)} (animations: {sortedKeys(a.data.animations)})`, 0)
		end
		local index = s.index
		if type(index) ~= "number" or anim.frames[index] == nil then
			error(`{who(e)}: saved sprite index {tostring(index)} is outside animation "{anim.name}"`, 0)
		end
		checkMode(e, s.mode)
		p = newLive(state, a, anim.frames[index])
		p.anim = anim
		s.mode = s.mode or (if anim.loop then "loop" else "hold")
		s.frame = anim.names[index]
	else
		local r = stillFrame(a, s.frame)
		if r == nil then
			error(`{who(e)}: atlas "{a.name}" has no frame {tostring(s.frame)} ({describe(a)})`, 0)
		end
		p = newLive(state, a, r)
	end
	checkTint(e, a, s.tint)
	s.ticks = s.ticks or 0
	s.speed = s.speed or 1
	s.finished = s.finished == true
	s.flipX = s.flipX == true
	s.flipY = s.flipY == true
	e.sprite = s
	e._sprite = p
end

-- Gives `e` a sprite from a spawn value: "atlas/anim", "atlas/frame", a table, or its own saved state
-- (a table with `index`, as `e.sprite` reads after spawning).
local function setup(e: any, spec: any, state: State)
	if type(spec) == "table" and spec.index ~= nil then
		revive(e, spec, state)
		return
	end
	local atlasName: string? = nil
	local name: any = nil
	local want: string? = nil -- "anim", "frame" or nil (either)
	local opts: any = nil
	if type(spec) == "string" then
		atlasName, name = split(spec)
	elseif type(spec) == "table" then
		opts = spec
		if spec.anim ~= nil and spec.frame ~= nil then
			error(`{who(e)}: sprite takes anim= or frame=, not both`, 0)
		end
		if spec.anim ~= nil then
			want, name = "anim", spec.anim
		elseif spec.frame ~= nil then
			want, name = "frame", spec.frame
		else
			error(`{who(e)}: sprite needs anim= or frame=`, 0)
		end
		atlasName = spec.atlas
		if atlasName == nil and type(name) == "string" then
			atlasName, name = split(name)
		end
		checkMode(e, spec.mode)
	else
		error(`{who(e)}: sprite must be "atlas/animation", "atlas/frame" or a table, got {typeof(spec)}`, 0)
	end
	if type(atlasName) ~= "string" then
		error(`{who(e)}: sprite {tostring(name)} needs an atlas: "atlas/name" or atlas=`, 0)
	end
	local a = atlasFor(state, atlasName :: string)
	local anim: Anim? = if want ~= "frame" and type(name) == "string" then a.anims[name] else nil
	local r: Rect? = nil
	if anim == nil and want ~= "anim" then
		r = stillFrame(a, name)
	end
	if anim == nil and r == nil then
		local what = if want == "anim" then "animation" elseif want == "frame" then "frame" else "animation or frame"
		error(`{who(e)}: atlas "{a.name}" has no {what} {tostring(name)} ({describe(a)})`, 0)
	end
	local s: any = {
		atlas = a.name,
		flipX = false,
		flipY = false,
		speed = 1,
	}
	if opts ~= nil then
		s.flipX = opts.flipX == true
		s.flipY = opts.flipY == true
		s.ox = opts.ox
		s.oy = opts.oy
		if opts.speed ~= nil then
			s.speed = opts.speed
		end
		checkTint(e, a, opts.tint)
		s.tint = opts.tint
	end
	local p: Live
	if anim ~= nil then
		p = newLive(state, a, anim.frames[1])
		start(s, p, anim, opts and opts.mode, opts and opts.onEnd)
	else
		local rect = r :: Rect
		p = newLive(state, a, rect)
		hold(s, p, name, rect)
	end
	e.sprite = s
	e._sprite = p
end

local function stateOf(e: any): State
	local sc = e.scene
	if sc == nil then
		error(`{who(e)}: not in a scene`, 0)
	end
	return sc.game.features.sprite
end

-- The atlas named by an "atlas/name" value (or the entity's current atlas), and the name part.
local function target(p: Live, value: any): (Atlas, any)
	if type(value) == "string" then
		local an, rest = split(value)
		if an ~= nil then
			local a = if an == p.atlas.name then p.atlas else atlasFor(p.state, an)
			return a, rest
		end
	end
	return p.atlas, value
end

local function switchAtlas(self: any, p: Live, a: Atlas)
	if a ~= p.atlas then
		checkTint(self, a, self.sprite.tint)
		p.atlas = a
		self.sprite.atlas = a.name
		p.img[6] = a.image
	end
end

-- e:play(anim, { restart?, mode?, speed?, onEnd? }): `anim` is a name in the current atlas or
-- "atlas/anim". Playing the animation already playing changes nothing unless restart = true.
-- An entity without a sprite gets one ("atlas/anim" needed).
local function play(self: any, name: string, opts: { [string]: any }?): any
	local o: any = opts or {}
	checkMode(self, o.mode)
	local p: Live? = self._sprite
	if p == nil then
		local state = stateOf(self)
		setup(self, { anim = name, mode = o.mode, speed = o.speed, onEnd = o.onEnd }, state)
		if self.draw == nil then
			self.draw = drawSprite
		end
		return self
	end
	local a, animName = target(p, name)
	local anim = if type(animName) == "string" then a.anims[animName] else nil
	if anim == nil then
		error(`{who(self)}: atlas "{a.name}" has no animation {tostring(animName)} (animations: {sortedKeys(a.data.animations)})`, 0)
	end
	if p.anim == anim and not o.restart then
		return self
	end
	switchAtlas(self, p, a)
	local s = self.sprite
	start(s, p, anim, o.mode, o.onEnd)
	if o.speed ~= nil then
		s.speed = o.speed
	end
	return self
end

-- e:setFrame(frame): shows one still frame (a name, a grid index or "atlas/frame") and stops animating.
local function setFrame(self: any, frame: any): any
	local p: Live? = self._sprite
	if p == nil then
		local state = stateOf(self)
		setup(self, { frame = frame }, state)
		if self.draw == nil then
			self.draw = drawSprite
		end
		return self
	end
	local a, key = target(p, frame)
	local r = stillFrame(a, key)
	if r == nil then
		error(`{who(self)}: atlas "{a.name}" has no frame {tostring(key)} ({describe(a)})`, 0)
	end
	switchAtlas(self, p, a)
	hold(self.sprite, p, key, r)
	return self
end

local function needSprite(self: any, what: string): any
	local s = self.sprite
	if self._sprite == nil or type(s) ~= "table" then
		error(`{who(self)}: {what} needs a sprite (spawn with sprite = "atlas/animation")`, 0)
	end
	return s
end

-- e:flip(x?, y?): mirrors the sprite horizontally / vertically; nil leaves that axis as it is.
local function flip(self: any, x: boolean?, y: boolean?): any
	local s = needSprite(self, "flip")
	if x ~= nil then
		s.flipX = x
	end
	if y ~= nil then
		s.flipY = y
	end
	return self
end

-- e:setTint(name?, steps?): draws with the atlas's tinted image `name` (nil: the plain image). With
-- `steps`, the tint lasts that many steps and then the previous tint returns (a hit flash).
local function setTint(self: any, name: string?, steps: number?): any
	local s = needSprite(self, "setTint")
	local p: Live = self._sprite
	checkTint(self, p.atlas, name)
	if steps ~= nil then
		if s.tintUntil == nil then
			s.tintAfter = s.tint
		end
		s.tintUntil = p.state.game.tick + steps
	else
		s.tintUntil = nil
		s.tintAfter = nil
	end
	s.tint = name
	return self
end

-- Advances one entity's animation by one step.
local function advance(e: any, s: any, p: Live, rate: number, tick: number)
	local untilTick = s.tintUntil
	if untilTick ~= nil and tick >= untilTick then
		s.tint = s.tintAfter
		s.tintUntil = nil
		s.tintAfter = nil
	end
	local anim = p.anim
	if anim == nil or s.finished then
		return
	end
	local ticks = s.ticks + s.speed
	s.ticks = ticks
	local frames = anim.frames
	local count = #frames
	local n = math.floor(ticks * anim.fps / rate)
	local mode = s.mode
	local idx: number
	local ended = false
	if mode == "hold" then
		if n >= count then
			idx = count
			ended = true
		elseif n < 0 then
			idx = 1
		else
			idx = n + 1
		end
	elseif mode == "pingpong" and count > 1 then
		local period = 2 * count - 2
		local q = n % period
		idx = if q < count then q + 1 else period - q + 1
	else
		idx = n % count + 1
	end
	if idx ~= s.index then
		s.index = idx
		s.frame = anim.names[idx]
		p.frame = frames[idx]
	end
	if ended then
		s.finished = true
		local cb = s.onEnd
		if type(cb) == "function" then
			cb(e, anim.name)
		end
	end
end

registry.feature({
	name = "sprite",
	order = 30,
	game = function(game: any): any
		local state: State = { game = game, atlases = {} }
		return state
	end,
	spawn = function(e: any, fields: { [string]: any }, state: any)
		local spec = fields.sprite
		if spec == nil then
			return
		end
		setup(e, spec, state)
		if fields.draw == nil then
			e.draw = drawSprite
		end
	end,
	poststep = function(scene: any, _dt: number, state: any)
		local game = state.game
		local rate: number = game.rate
		local tick: number = game.tick
		local list = scene._list
		for i = 1, #list do
			local e = list[i]
			local p = e._sprite
			if p ~= nil and e.alive then
				advance(e, e.sprite, p, rate, tick)
			end
		end
	end,
	methods = {
		entity = {
			play = play,
			setFrame = setFrame,
			flip = flip,
			setTint = setTint,
		},
	},
})

return {
	-- Draws `e`'s sprite into `items` (what `e.draw` is set to); for entities with their own `draw`.
	draw = drawSprite,
}
