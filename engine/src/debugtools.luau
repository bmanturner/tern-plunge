--!strict
-- Debug tools (feature 17): a hitbox overlay, frame and tick counters, pause and single-step.
--
-- The `game.debugtools` service (also `self.debugtools` in scenes) toggles the overlay, pauses,
-- resumes and single-steps the game. Debug keys (F1..F4 by default) are handled the moment they arrive
-- in `game:input`, so they work while the game is paused (a paused game runs no steps), and they are
-- swallowed: game actions never see them. When the overlay is on, the frame gets a world-space layer
-- of hitbox outlines (put through each scene's camera) and a HUD text node with the counters.
-- See docs/engine/debug.md.

local registry = require("./registry")
local input = require("./input")
local collide = require("./collide")

local LAYER = "debug-overlay" -- the overlay's frame layer
local HUD_KEY = "pl-debug" -- the counters' HUD node key
local HUD_CLASS = "pl-debug" -- and its CSS class
local WINDOW = 60 -- ticks per frames-per-60-ticks measurement

local ACTIONS = { "toggle", "hitboxes", "pause", "step" }
local POSITIONS: { [string]: boolean } = {
	["top-left"] = true,
	top = true,
	["top-right"] = true,
	left = true,
	center = true,
	right = true,
	["bottom-left"] = true,
	bottom = true,
	["bottom-right"] = true,
}
local DEFAULT_KEYS: { [string]: string } = { toggle = "F1", hitboxes = "F2", pause = "F3", step = "F4" }

local Service: { [string]: any } = {}

-- Shows (on = true), hides (false) or flips (nil) the overlay. Returns whether it is shown.
function Service.toggle(self: any, on: boolean?): boolean
	if on == nil then
		self.enabled = not self.enabled
	else
		self.enabled = on == true
	end
	return self.enabled
end

-- Shows (true), hides (false) or flips (nil) the hitbox outlines inside the overlay. Returns the setting.
function Service.hitboxes(self: any, on: boolean?): boolean
	if on == nil then
		self.showHitboxes = not self.showHitboxes
	else
		self.showHitboxes = on == true
	end
	return self.showHitboxes
end

-- Pauses the game (game:pause(): advance runs no steps).
function Service.pause(self: any)
	self.game:pause()
end

-- Resumes the game (game:resume(): leftover time is forgotten, no burst of steps).
function Service.resume(self: any)
	self.game:resume()
end

-- Pauses the game if it runs, then runs exactly `n` fixed steps (default 1) through game:step().
-- Returns the game's tick.
function Service.step(self: any, n: number?): number
	local count = if n == nil then 1 else n
	if type(count) ~= "number" or count < 0 or count ~= math.floor(count) then
		error(`debugtools:step needs a whole number of steps >= 0, got {tostring(n)}`, 2)
	end
	local game = self.game
	game:pause()
	for _ = 1, count do
		game:step()
	end
	self.stepped += count
	return game.tick
end

-- The counters, refreshed now (one reused table): tick, steps (run by the last advance), frames (drawn
-- so far), framesPer60 (frames drawn per 60 ticks, nil until measured), entities (alive and visible),
-- droppedMs, paused, stepped (steps run by debugtools:step).
function Service.counters(self: any): { [string]: any }
	local c = self._counters
	local game = self.game
	local count = 0
	for _, inst in self._scenes do
		for _, e in inst._list do
			if e.alive and e.visible ~= false then
				count += 1
			end
		end
	end
	c.tick = game.tick
	c.steps = game.steps
	c.frames = self.frames
	c.framesPer60 = self.framesPer60
	c.entities = count
	c.droppedMs = game.clock.droppedMs
	c.paused = game.paused
	c.stepped = self.stepped
	return c
end

local function flag(v: any, default: boolean, what: string): boolean
	if v == nil then
		return default
	end
	if type(v) ~= "boolean" then
		error(`config.debug.{what} must be true or false, got {tostring(v)}`, 0)
	end
	return v
end

-- config.debug.keys → normalized key → action. `keys = false` turns every debug key off; an action
-- set to false has no key; missing actions keep their default key.
local function readKeys(keys: any): { [string]: string }
	local byKey: { [string]: string } = {}
	if keys == false then
		return byKey
	end
	if keys ~= nil and type(keys) ~= "table" then
		error("config.debug.keys must be a table { toggle, hitboxes, pause, step } or false", 0)
	end
	local given: { [string]: any } = keys or {}
	for k in given do
		if DEFAULT_KEYS[k] == nil then
			error(`config.debug.keys: unknown action "{tostring(k)}" (toggle, hitboxes, pause, step)`, 0)
		end
	end
	for _, action in ACTIONS do
		local key = given[action]
		if key == nil then
			key = DEFAULT_KEYS[action]
		end
		if key ~= false then
			if type(key) ~= "string" or key == "" then
				error(`config.debug.keys.{action} must be a key name or false, got {tostring(key)}`, 0)
			end
			local name = input.normalize(key)
			if byKey[name] ~= nil then
				error(`config.debug.keys: "{key}" is bound to both {byKey[name]} and {action}`, 0)
			end
			byKey[name] = action
		end
	end
	return byKey
end

local function onKey(self: any, action: string)
	if action == "toggle" then
		Service.toggle(self)
	elseif action == "hitboxes" then
		if self.enabled then
			Service.hitboxes(self)
		else
			-- From a hidden overlay, the hitbox key shows it with the outlines on.
			self.enabled = true
			self.showHitboxes = true
		end
	elseif action == "pause" then
		if self.game.paused then
			Service.resume(self)
		else
			Service.pause(self)
		end
	else
		Service.step(self, 1)
	end
end

-- Wraps game.input (a plain function field): debug keys act now and never reach the input state.
local function wrapInput(game: any, self: any)
	local inner = game.input
	local byKey = self._keys
	local held = self._held
	game.input = function(g: any, ev: { [string]: any })
		if type(ev) == "table" then
			local kind = ev.type
			if kind == "keydown" or kind == "keyup" then
				local key = ev.key
				local name = if type(key) == "string" then input.normalize(key) else nil
				local action = if name ~= nil then byKey[name] else nil
				if name ~= nil and action ~= nil then
					if kind == "keyup" then
						held[name] = nil
					elseif not held[name] then -- repeated keydowns act once
						held[name] = true
						onKey(self, action)
					end
					return
				end
			elseif kind == "blur" then
				table.clear(held)
			end
		end
		inner(g, ev)
	end
end

-- Hitbox outlines of every scene on the stack into the overlay layer, through each scene's camera.
local function drawHitboxes(self: any, fr: any)
	local layer = self._layer
	local items = layer.items
	table.clear(items)
	local color = self.color
	for i, inst in self._scenes do
		local cam = inst.camera
		local z, ex, ey = 1, 0, 0
		if type(cam) == "table" and type(cam.toScreen) == "function" then
			z = cam.zoom
			ex, ey = (cam :: any):toScreen(0, 0)
		end
		if z == 1 and ex == 0 and ey == 0 then
			collide.debugItems(inst, items, color)
		else
			local wrap = self._wraps[i]
			if wrap == nil then
				wrap = { "transform", { 1, 0, 0, 1, 0, 0 }, {} }
				self._wraps[i] = wrap
			end
			local list = wrap[3]
			table.clear(list)
			collide.debugItems(inst, list, color)
			if #list > 0 then
				local m = wrap[2]
				m[1], m[2], m[3], m[4], m[5], m[6] = z, 0, 0, z, ex, ey
				table.insert(items, wrap)
			end
		end
	end
	table.insert(fr.layers, layer)
end

local function drawCounters(self: any, fr: any, dbg: any)
	local fp60 = self.framesPer60
	local rate = if fp60 == nil then "-" else tostring(fp60)
	local dropped = math.floor(dbg.droppedMs or 0)
	-- Short lines (the pill keeps line breaks): tick +steps this advance; frames (per 60 ticks); entities, dropped ms.
	local text = `tick {dbg.tick} +{dbg.steps}\nframes {self.frames} ({rate}/60t)\nents {dbg.entities} drop {dropped}ms`
	if dbg.paused then
		text ..= "\nPAUSED"
	end
	local node = self._node
	node.text = text
	table.insert(fr.hud, node)
end

local spec = registry.feature({
	name = "debug",
	order = 95,
	game = function(game: any): any
		local cfg = game.config.debug
		if cfg ~= nil and type(cfg) ~= "table" then
			error(`config.debug must be a table, got {typeof(cfg)}`, 0)
		end
		local c: { [string]: any } = cfg or {}
		for k in c do
			if k ~= "keys" and k ~= "enabled" and k ~= "hitboxes" and k ~= "color" and k ~= "at" then
				error(`config.debug: unknown key "{tostring(k)}" (keys, enabled, hitboxes, color, at)`, 0)
			end
		end
		local at = c.at
		if at ~= nil and (type(at) ~= "string" or not POSITIONS[at]) then
			error(`config.debug.at must be a HUD position like "bottom-left", got {tostring(at)}`, 0)
		end
		local color = c.color
		if color ~= nil and (type(color) ~= "string" or color == "") then
			error(`config.debug.color must be a colour string, got {tostring(color)}`, 0)
		end
		local self: any = {
			game = game,
			enabled = flag(c.enabled, false, "enabled"),
			showHitboxes = flag(c.hitboxes, true, "hitboxes"),
			color = color,
			frames = 0, -- frames drawn
			framesPer60 = nil :: number?, -- frames drawn per 60 ticks (last full window)
			stepped = 0, -- steps run by step()
			_window = nil :: number?, -- tick the current measuring window started at
			_windowFrames = 0,
			_keys = readKeys(c.keys),
			_held = {} :: { [string]: boolean },
			_scenes = {} :: { any }, -- the scene stack, bottom first (scene/exit hooks)
			_layer = { name = LAYER, items = {} :: { any } },
			_wraps = {} :: { any },
			_node = { kind = "text", key = HUD_KEY, text = "", at = at or "bottom-left", class = HUD_CLASS },
			_counters = {} :: { [string]: any },
		}
		for k, fn in Service do
			self[k] = fn
		end
		wrapInput(game, self)
		game:service("debugtools", self)
		return self
	end,
	scene = function(scene: any, self: any)
		table.insert(self._scenes, scene)
	end,
	exit = function(scene: any, self: any)
		local i = table.find(self._scenes, scene)
		if i then
			table.remove(self._scenes, i)
		end
	end,
	frame = function(game: any, fr: any, self: any)
		self.frames += 1
		local tick = game.tick
		local start = self._window
		if start == nil or game.paused then
			-- A window starts at a drawn frame and only spans running ticks.
			self._window = tick
			self._windowFrames = 0
		else
			self._windowFrames += 1
			local span = tick - start
			if span >= WINDOW then
				self.framesPer60 = math.floor(self._windowFrames * WINDOW / span + 0.5)
				self._window = tick
				self._windowFrames = 0
			end
		end
		local dbg = fr.debug
		dbg.frames = self.frames
		dbg.framesPer60 = self.framesPer60
		dbg.overlay = self.enabled
		dbg.hitboxes = self.showHitboxes
		dbg.stepped = self.stepped
		if not self.enabled then
			return
		end
		if self.showHitboxes then
			drawHitboxes(self, fr)
		end
		drawCounters(self, fr, dbg)
	end,
	snapshot = function(_game: any, self: any): any
		return { enabled = self.enabled, hitboxes = self.showHitboxes, stepped = self.stepped }
	end,
})

-- layer: the overlay's frame layer name; hudKey: its HUD node key (class "pl-debug"); feature: the spec.
return {
	layer = LAYER,
	hudKey = HUD_KEY,
	feature = spec,
}
