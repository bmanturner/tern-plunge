--!strict
-- Post effects (feature 18): Tern CSS filters over the whole game box (retro, crt, ripple, dissolve,
-- blur, colour adjustments, color-matrix), composed into one filter string in a fixed order.
--
-- `game.post` holds the game-wide effects and the `enabled` switch (a settings menu); every scene
-- instance gets its own `scene.post` (same methods) whose effects override the game's while the scene is
-- on the stack and vanish with it. Timed effects (pulse, dissolve, ripple) advance once per fixed step
-- (game ones every step, a scene's while it is the top scene), so they are deterministic and freeze
-- while paused. A `go`/`push`/`pop` with `{ fade = seconds }` dissolves the new scene in.
--
-- The `frame` hook (order 92, after the camera) sets `frame.filter` (nil when nothing applies) and
-- `frame.filterTime` (the ripple's clock, a CSS time, or nil). The string is rebuilt only when
-- something changed, so an unchanged frame carries the same string and the adapter skips it.
-- Lengths are given in virtual pixels and written in CSS px at the pane scale, which the adapter sets
-- with `game.post:view(s)` (default 1): at scale 4 the CRT preset is exactly
-- `retro(4px 12 .3) crt(.25 .3 .3)`. See docs/engine/post-effects.md.
-- No metatables (the Tern UI bundle has none): each post object carries its methods as fields.

local registry = require("./registry")
local plaindata = require("./plaindata")
local tween = require("./tween")

local eases = tween.eases

-- The composition order: displacement, blur, colour, coverage, then the 8-bit screen and its tube
-- (`retro()` before `crt()`, as the manual pairs them).
local ORDER = {
	"ripple",
	"blur",
	"brightness",
	"contrast",
	"saturate",
	"grayscale",
	"sepia",
	"hue-rotate",
	"invert",
	"opacity",
	"color-matrix",
	"dissolve",
	"retro",
	"crt",
}

-- Effects with one number: the value at which they change nothing, the CSS unit, whether the number is
-- a length in virtual px (scaled to CSS px) and whether it may be negative.
type Scalar = { identity: number, unit: string, scaled: boolean, signed: boolean }
local SCALAR: { [string]: Scalar } = {
	blur = { identity = 0, unit = "px", scaled = true, signed = false },
	brightness = { identity = 1, unit = "", scaled = false, signed = false },
	contrast = { identity = 1, unit = "", scaled = false, signed = false },
	saturate = { identity = 1, unit = "", scaled = false, signed = false },
	grayscale = { identity = 0, unit = "", scaled = false, signed = false },
	sepia = { identity = 0, unit = "", scaled = false, signed = false },
	["hue-rotate"] = { identity = 0, unit = "deg", scaled = false, signed = true },
	invert = { identity = 0, unit = "", scaled = false, signed = false },
	opacity = { identity = 1, unit = "", scaled = false, signed = false },
	dissolve = { identity = 0, unit = "", scaled = false, signed = false },
}

-- Effects with named parameters, their defaults in argument order.
local FIELDS: { [string]: { string } } = {
	retro = { "grid", "levels", "scanlines" },
	crt = { "curvature", "mask", "glow" },
	ripple = { "x", "y", "amplitude", "frequency", "decay", "speed", "seconds" },
}
local DEFAULTS: { [string]: { [string]: number } } = {
	-- grid: one art pixel (Tern's own default is 2 CSS px); levels and scanlines as Tern's.
	retro = { grid = 1, levels = 4, scanlines = 0.3 },
	crt = { curvature = 0.5, mask = 0.5, glow = 0.4 },
	-- amplitude in virtual px, frequency (angular) and decay as Tern takes them, speed in virtual px/s,
	-- seconds until the ripple is removed (math.huge: never).
	ripple = { amplitude = 3, frequency = 12, decay = 2, speed = 120, seconds = 2 },
}

local KNOWN: { [string]: boolean } = {}
for _, name in ORDER do
	KNOWN[name] = true
end
local NAMES = table.concat(ORDER, ", ")

-- Presets: effect name → params. Games may add their own (`game.post.presets.name = { … }`).
local PRESETS: { [string]: { [string]: any } } = {
	crt = {
		retro = { grid = 1, levels = 12, scanlines = 0.3 },
		crt = { curvature = 0.25, mask = 0.3, glow = 0.3 },
	},
}

local function presetNames(): string
	local names = {}
	for k in PRESETS do
		table.insert(names, k)
	end
	table.sort(names)
	return table.concat(names, ", ")
end

local function easeNames(): string
	local names = {}
	for k in eases do
		table.insert(names, k)
	end
	table.sort(names)
	return table.concat(names, ", ")
end

---------------------------------------------------------------------------------------------------
-- Numbers in CSS

-- A short CSS number: at most 4 decimals, no trailing zeros, no leading zero (`.3`, `-.25`, `12`).
local function num(n: number): string
	if n == math.floor(n) and math.abs(n) < 1e9 then
		return string.format("%d", n)
	end
	local s = string.format("%.4f", n)
	s = string.gsub(s, "0+$", "")
	s = string.gsub(s, "%.$", "")
	if s == "-0" or s == "" then
		return "0"
	end
	s = string.gsub(s, "^(%-?)0%.", "%1.")
	return s
end

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function checkKnown(name: any, what: string)
	if type(name) ~= "string" or not KNOWN[name] then
		error(`{what}: unknown effect "{tostring(name)}" (effects: {NAMES})`, 3)
	end
end

local function checkScalar(name: string, v: any, what: string)
	local spec = SCALAR[name]
	if not finite(v) or (not spec.signed and v < 0) then
		local range = if spec.signed then "a finite number" else "a finite number >= 0"
		error(`{what}: {name} needs {range}, got {tostring(v)}`, 3)
	end
end

-- Seconds (a number) or `{ ticks = n }` to whole ticks at `rate`, rounded half up; nil = never ends.
local function toTicks(v: any, rate: number, what: string): number?
	if v == math.huge then
		return nil
	end
	if type(v) == "number" then
		if v ~= v or v < 0 then
			error(`{what} must be a finite number of seconds >= 0 (or \{ ticks = n }), got {v}`, 3)
		end
		return math.floor(v * rate + 0.5 + 1e-9)
	end
	local n = if type(v) == "table" then v.ticks else nil
	if type(n) ~= "number" or n < 0 or n ~= math.floor(n) or n == math.huge then
		error(`{what} must be seconds (a number) or \{ ticks = n } with a whole n >= 0, got {tostring(v)}`, 3)
	end
	return n
end

-- Named params (a table, or true / nil for the defaults) filled with defaults into a fresh table.
local function fields(name: string, params: any, what: string): { [string]: any }
	local out: { [string]: any } = {}
	local defaults = DEFAULTS[name]
	if params ~= nil and params ~= true and type(params) ~= "table" then
		error(`{what}: {name} takes a table of \{ {table.concat(FIELDS[name], ", ")} }, got {tostring(params)}`, 3)
	end
	local given: { [string]: any } = if type(params) == "table" then params else {}
	for k, v in given do
		if not table.find(FIELDS[name], k) then
			error(`{what}: {name} has no parameter "{tostring(k)}" ({table.concat(FIELDS[name], ", ")})`, 3)
		end
		if not finite(v) and not (k == "seconds" and v == math.huge) then
			error(`{what}: {name}.{k} must be a finite number, got {tostring(v)}`, 3)
		end
	end
	for _, k in FIELDS[name] do
		local v = given[k]
		if v == nil then
			v = defaults[k]
		end
		if v == nil then
			error(`{what}: {name} needs {k}`, 3)
		end
		out[k] = v
	end
	return out
end

---------------------------------------------------------------------------------------------------
-- Entries
--
-- Each post object holds `_effects[name] = entry`:
--   static:  { value = params }  (params false = off here, masking the levels below)
--   pulse:   { from, to, ticks, elapsed, ease, seed? }  (a scalar effect moving from → to)
--   ripple:  { value = params, ticks?, elapsed }  (removed after `ticks`; nil = never)
-- An entry with `elapsed` is timed: it advances once per step and game:restart drops it.

-- The current number of a scalar entry (and the dissolve seed), or nil.
local function scalarOf(e: any): (number?, number?)
	if e.elapsed ~= nil and e.from ~= nil then
		local ticks: number = e.ticks
		local t = if ticks <= 0 then 1 else math.min(e.elapsed / ticks, 1)
		local f = eases[e.ease] or eases.linear
		return e.from + (e.to - e.from) * f(t), e.seed
	end
	local v = e.value
	if type(v) == "number" then
		return v, nil
	elseif type(v) == "table" then
		return v.progress, v.seed
	end
	return nil, nil
end

local function bump(self: any)
	self._state.version += 1
end

local Methods: { [string]: any } = {}

local function setRipple(self: any, params: any, what: string)
	local p = fields("ripple", params, what)
	local ticks = toTicks(p.seconds, self._state.game.rate, what .. " ripple seconds")
	p.seconds = nil
	self._effects.ripple = { value = p, ticks = ticks, elapsed = 0 }
	bump(self)
end

-- Sets one effect at this level (replacing a running pulse of it). `params` by effect:
-- blur (virtual px), brightness/contrast/saturate/grayscale/sepia/invert/opacity (amounts),
-- hue-rotate (degrees): a number; dissolve: a number 0..1 or { progress, seed };
-- retro { grid, levels, scanlines }, crt { curvature, mask, glow }: a table or true (defaults);
-- color-matrix: 20 numbers; ripple: { x, y, amplitude?, frequency?, decay?, speed?, seconds? };
-- false: the effect is off here (hides it from the levels below).
function Methods.set(self: any, name: string, params: any): any
	checkKnown(name, "post:set")
	if params == false then
		self._effects[name] = { value = false }
		bump(self)
		return self
	end
	local value: any
	if name == "ripple" then
		setRipple(self, params, "post:set")
		return self
	elseif name == "dissolve" and type(params) == "table" then
		checkScalar(name, params.progress, "post:set")
		if params.seed ~= nil and not finite(params.seed) then
			error(`post:set: dissolve seed must be a finite number, got {tostring(params.seed)}`, 2)
		end
		value = { progress = params.progress, seed = params.seed }
	elseif SCALAR[name] then
		checkScalar(name, params, "post:set")
		value = params
	elseif name == "color-matrix" then
		if type(params) ~= "table" or #params ~= 20 then
			error("post:set: color-matrix needs a list of 20 numbers (four rows of five)", 2)
		end
		value = table.create(20, 0)
		for i = 1, 20 do
			local v = params[i]
			if not finite(v) then
				error(`post:set: color-matrix entry {i} must be a finite number, got {tostring(v)}`, 2)
			end
			value[i] = v
		end
	else
		value = fields(name, params, "post:set")
	end
	self._effects[name] = { value = value }
	bump(self)
	return self
end

-- Removes one effect from this level (the levels below show through again); nil removes all of them.
function Methods.clear(self: any, name: string?): any
	if name == nil then
		table.clear(self._effects)
	else
		checkKnown(name, "post:clear")
		self._effects[name] = nil
	end
	bump(self)
	return self
end

-- The effect's current params at this level (a number for scalar effects, mid-pulse included), false
-- when it is switched off here, nil when this level does not set it. Treat tables as read-only.
function Methods.get(self: any, name: string): any
	checkKnown(name, "post:get")
	local e = self._effects[name]
	if e == nil then
		return nil
	end
	if SCALAR[name] and e.value ~= false then
		local v = scalarOf(e)
		return v
	end
	return e.value
end

-- Applies a preset's effects at this level (`on == false` clears them instead).
function Methods.preset(self: any, name: string, on: boolean?): any
	local p = PRESETS[name]
	if p == nil then
		error(`post:preset: unknown preset "{tostring(name)}" (presets: {presetNames()})`, 2)
	end
	for effect, params in p do
		if on == false then
			checkKnown(effect, "post:preset")
			self._effects[effect] = nil
		else
			Methods.set(self, effect, params)
		end
	end
	bump(self)
	return self
end

-- Moves a scalar effect from `from` (default: its current value here, else its identity) to `to`
-- (default: its identity, i.e. off) over `seconds` (or { ticks = n }), with an optional tweens ease
-- name. Ending at the identity removes the effect; otherwise it holds `to`.
function Methods.pulse(self: any, name: string, opts: { [string]: any }): any
	checkKnown(name, "post:pulse")
	local spec = SCALAR[name]
	if spec == nil then
		error(`post:pulse: {name} has no single number to pulse (pulse one of: blur, brightness, contrast, saturate, grayscale, sepia, hue-rotate, invert, opacity, dissolve)`, 2)
	end
	if type(opts) ~= "table" then
		error("post:pulse needs an options table { from?, to?, seconds, ease? }", 2)
	end
	local from = opts.from
	if from == nil then
		local cur = self._effects[name]
		from = if cur ~= nil and cur.value ~= false then scalarOf(cur) else nil
		if from == nil then
			from = spec.identity
		end
	end
	local to = if opts.to == nil then spec.identity else opts.to
	checkScalar(name, from, "post:pulse from")
	checkScalar(name, to, "post:pulse to")
	if opts.seconds == nil then
		error("post:pulse needs seconds (a number or { ticks = n })", 2)
	end
	local ticks = toTicks(opts.seconds, self._state.game.rate, "post:pulse seconds")
	if ticks == nil then
		error("post:pulse seconds must be finite", 2)
	end
	local ease = opts.ease or "linear"
	if type(ease) ~= "string" or eases[ease] == nil then
		error(`post:pulse: unknown ease "{tostring(ease)}" (eases: {easeNames()})`, 2)
	end
	local seed = opts.seed
	if seed ~= nil and (name ~= "dissolve" or not finite(seed)) then
		error("post:pulse: seed is a finite number, for dissolve only", 2)
	end
	if ticks == 0 and to == spec.identity then
		self._effects[name] = nil
	else
		self._effects[name] = { from = from, to = to, ticks = ticks, elapsed = 0, ease = ease, seed = seed }
	end
	bump(self)
	return self
end

-- A dissolve over `seconds`: by default from 1 (gone) to 0 (whole), so the picture materializes (the
-- scene-transition fade). `{ from = 0, to = 1 }` dissolves it away and holds it gone until cleared.
function Methods.dissolve(self: any, seconds: any, opts: { [string]: any }?): any
	local o: { [string]: any } = opts or {}
	return Methods.pulse(self, "dissolve", {
		from = if o.from == nil then 1 else o.from,
		to = if o.to == nil then 0 else o.to,
		seconds = seconds,
		ease = o.ease,
		seed = o.seed,
	})
end

-- Starts a ripple from (x, y) in virtual px of the game box, replacing a running one (Tern drives one
-- ripple per element clock). opts: amplitude (virtual px), frequency, decay, speed (virtual px/s),
-- seconds until it is removed (default 2; math.huge for an endless one, e.g. water).
function Methods.ripple(self: any, x: number, y: number, opts: { [string]: any }?): any
	local p: { [string]: any } = if opts then table.clone(opts) else {}
	p.x, p.y = x, y
	setRipple(self, p, "post:ripple")
	return self
end

-- Switches this level on (true), off (false) or flips it (nil); returns the setting. On `game.post`
-- it is the game-wide switch: off, the game has no filter at all. On a scene's `post`, off hides every
-- effect from the levels below (the game's and lower scenes'); the scene's own still apply.
function Methods.enable(self: any, on: boolean?): boolean
	if on == nil then
		self.enabled = not self.enabled
	else
		self.enabled = on == true
	end
	bump(self)
	return self.enabled
end

local compose: (state: any) -> (string?, string?)

-- The composed filter string the game shows now (nil when nothing applies); the same for every level.
function Methods.stack(self: any): string?
	local filter = compose(self._state)
	return filter
end

-- Sets the pane scale (CSS px per virtual px; the adapter calls it when the fit changes). Lengths in
-- the filter are virtual px times this. Presentation only: not in snapshots, not recorded by replays.
function Methods.view(self: any, scale: number): any
	if not finite(scale) or scale <= 0 then
		error(`post:view needs a scale > 0, got {tostring(scale)}`, 2)
	end
	local state = self._state
	if state.scale ~= scale then
		state.scale = scale
		state.version += 1
	end
	return self
end

local function newLevel(state: any, scene: any): any
	local lv: any = { enabled = true, presets = PRESETS, _state = state, _scene = scene, _effects = {} }
	for k, fn in Methods do
		lv[k] = fn
	end
	return lv
end

---------------------------------------------------------------------------------------------------
-- Composition

local function levelOf(inst: any): any
	local lv = inst.post
	if type(lv) == "table" and lv._effects ~= nil and lv ~= inst.game.post then
		return lv
	end
	return nil
end

-- Appends one effect's CSS function to parts (nothing at the identity). Returns the ripple's clock.
local function emit(state: any, name: string, e: any, parts: { string }): string?
	local s = state.scale
	local spec = SCALAR[name]
	if spec ~= nil then
		local v, seed = scalarOf(e)
		if v == nil or v == spec.identity then
			return nil
		end
		local arg = if spec.scaled then num(v * s) else num(v)
		if seed ~= nil then
			table.insert(parts, `{name}({arg}, {num(seed)})`)
		else
			table.insert(parts, `{name}({arg}{spec.unit})`)
		end
		return nil
	end
	local p = e.value
	if name == "retro" then
		table.insert(parts, `retro({num(p.grid * s)}px {num(p.levels)} {num(p.scanlines)})`)
	elseif name == "crt" then
		table.insert(parts, `crt({num(p.curvature)} {num(p.mask)} {num(p.glow)})`)
	elseif name == "color-matrix" then
		local nums = table.create(20, "")
		for i = 1, 20 do
			nums[i] = num(p[i])
		end
		table.insert(parts, `color-matrix({table.concat(nums, " ")})`)
	elseif name == "ripple" then
		table.insert(
			parts,
			`ripple({num(p.x * s)}px {num(p.y * s)}px, {num(p.amplitude * s)}px, {num(p.frequency)}, {num(p.decay)}, {num(p.speed * s)})`
		)
		return num(e.elapsed / state.game.rate) .. "s"
	end
	return nil
end

-- Whether anything that feeds the string changed since the last build.
local function changed(state: any, stack: { any }): boolean
	if state.built ~= state.version or state.seenEnabled ~= state.level.enabled or #state.seen ~= #stack then
		return true
	end
	local seen, seenOn = state.seen, state.seenOn
	for i, inst in stack do
		local lv = levelOf(inst)
		if seen[i] ~= (lv or false) or seenOn[i] ~= (lv ~= nil and lv.enabled ~= false) then
			return true
		end
	end
	return false
end

compose = function(state: any): (string?, string?)
	local game = state.game
	local stack: { any } = game._stack
	if not changed(state, stack) then
		return state.filter, state.time
	end
	state.builds += 1
	state.built = state.version
	local level = state.level
	state.seenEnabled = level.enabled
	local seen, seenOn = state.seen, state.seenOn
	table.clear(seen)
	table.clear(seenOn)
	-- The lowest level that shows: the topmost scene switched off cuts everything below it.
	local low = 0
	for i, inst in stack do
		local lv = levelOf(inst)
		seen[i] = lv or false
		seenOn[i] = lv ~= nil and lv.enabled ~= false
		if lv ~= nil and lv.enabled == false then
			low = i
		end
	end
	if not level.enabled then
		state.filter, state.time = nil, nil
		return nil, nil
	end
	local parts = state.parts
	table.clear(parts)
	local time: string? = nil
	for _, name in ORDER do
		local entry: any = nil
		for i = #stack, math.max(low, 1), -1 do
			local lv = levelOf(stack[i])
			if lv ~= nil then
				entry = lv._effects[name]
				if entry ~= nil then
					break
				end
			end
		end
		if entry == nil and low == 0 then
			entry = level._effects[name]
		end
		if entry ~= nil and entry.value ~= false then
			local t = emit(state, name, entry, parts)
			if t ~= nil then
				time = t
			end
		end
	end
	local filter: string? = if #parts == 0 then nil else table.concat(parts, " ")
	state.filter, state.time = filter, time
	return filter, time
end

-- One step of a level's timed effects; finished ones at their identity (and ripples) are removed.
local function advance(state: any, lv: any)
	local effects = lv._effects
	for name, e in effects do
		local el = e.elapsed
		if el ~= nil then
			local ticks = e.ticks
			if ticks == nil or el < ticks then
				el += 1
				e.elapsed = el
				state.version += 1
				if ticks ~= nil and el >= ticks then
					local spec = SCALAR[name]
					if name == "ripple" or (spec ~= nil and e.to == spec.identity) then
						effects[name] = nil
					end
				end
			end
		end
	end
end

local function effectsFrom(saved: any): { [string]: any }
	local out: { [string]: any } = {}
	if type(saved) == "table" then
		for name, e in saved do
			if type(name) == "string" and KNOWN[name] and type(e) == "table" then
				out[name] = plaindata.copy(e)
			end
		end
	end
	return out
end

---------------------------------------------------------------------------------------------------
-- Feature

registry.feature({
	name = "post",
	order = 92,
	game = function(game: any): any
		local state: any = {
			game = game,
			version = 0,
			built = -1,
			builds = 0, -- string rebuilds (tests check that unchanged frames rebuild nothing)
			scale = 1,
			filter = nil,
			time = nil,
			seen = {},
			seenOn = {},
			seenEnabled = true,
			parts = {},
			transition = game.transition,
		}
		state.level = newLevel(state, nil)
		game:service("post", state.level)
		return state
	end,
	-- The game service is replaced on the instance by the scene's own level (the game's stays at
	-- scene.game.post).
	scene = function(scene: any, state: any)
		scene.post = newLevel(state, scene)
	end,
	prestep = function(scene: any, _dt: number, state: any)
		advance(state, state.level)
		local lv = levelOf(scene)
		if lv ~= nil then
			advance(state, lv)
		end
		local tr = state.game.transition
		if tr ~= state.transition then
			state.transition = tr
			local fade = if type(tr) == "table" then tr.fade else nil
			if type(fade) == "number" and fade > 0 and fade == fade and fade ~= math.huge then
				Methods.dissolve(state.level, fade)
			end
		end
	end,
	frame = function(_game: any, frame: any, state: any)
		local filter, time = compose(state)
		frame.filter = filter
		frame.filterTime = time
	end,
	-- Effects in virtual units only: the pane scale and the CSS strings stay out, so a headless replay
	-- hashes the same as the live game.
	snapshot = function(game: any, state: any): any
		local scenes = {}
		for _, inst in game._stack do
			local lv = levelOf(inst)
			table.insert(scenes, {
				scene = inst.name,
				enabled = if lv then lv.enabled ~= false else true,
				effects = if lv then lv._effects else {},
			})
		end
		return {
			enabled = state.level.enabled,
			effects = state.level._effects,
			scenes = scenes,
		}
	end,
	-- Game-wide and per-scene effects come back (scenes by stack position); the scale stays the pane's.
	restore = function(game: any, data: any, state: any)
		state.transition = game.transition
		state.version += 1
		if type(data) ~= "table" then
			return
		end
		local level = state.level
		level.enabled = data.enabled ~= false
		level._effects = effectsFrom(data.effects)
		if type(data.scenes) == "table" then
			for i, inst in game._stack do
				local saved = data.scenes[i]
				local lv = levelOf(inst)
				if lv ~= nil and type(saved) == "table" and saved.scene == inst.name then
					lv.enabled = saved.enabled ~= false
					lv._effects = effectsFrom(saved.effects)
				end
			end
		end
	end,
	-- Timed game-wide effects (pulses, dissolves, ripples) end; set effects and `enabled` stay.
	restart = function(_game: any, state: any)
		local effects = state.level._effects
		for name, e in effects do
			if e.elapsed ~= nil then
				effects[name] = nil
			end
		end
		state.transition = nil
		state.version += 1
	end,
})

return {
	order = ORDER,
	presets = PRESETS,
}
