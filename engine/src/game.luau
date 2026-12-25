--!strict
-- The game object: fixed-step loop, scene switching, input routing, Frame building, messages and
-- snapshots. Created by `plunge.game(config)`; see docs/engine/core.md.

local registry = require("./registry")
local clock = require("./clock")
local rng = require("./rng")
local input = require("./input")
local entity = require("./entity")
local scene = require("./scene")
local hud = require("./hud")
local plaindata = require("./plaindata")
local restore = require("./restore")

local game = {}

local Methods = {}

export type Game = {
	config: { [string]: any },
	size: { number },
	rate: number,
	dt: number,
	tick: number,
	steps: number,
	alpha: number,
	paused: boolean,
	autoPaused: boolean,
	focused: boolean,
	seed: any,
	rng: rng.Rng,
	controls: input.Input,
	layers: { string },
	clock: clock.Clock,
	transition: any,
	services: { [string]: any },
	features: { [string]: any },
	scene: (self: Game, name: string) -> scene.Scene,
	go: (self: Game, name: string, params: any?) -> (),
	push: (self: Game, name: string, params: any?) -> (),
	pop: (self: Game) -> (),
	current: (self: Game) -> any,
	step: (self: Game) -> (),
	advance: (self: Game, ms: number) -> number,
	pause: (self: Game) -> (),
	resume: (self: Game) -> (),
	setFocus: (self: Game, focused: boolean) -> (),
	input: (self: Game, ev: { [string]: any }) -> (),
	reseed: (self: Game, seed: any) -> (),
	service: (self: Game, name: string, obj: any) -> any,
	send: (self: Game, msg: { [string]: any }) -> (),
	drain: (self: Game) -> { any },
	receive: (self: Game, msg: { [string]: any }) -> (),
	frame: (self: Game) -> any,
	snapshot: (self: Game) -> { [string]: any },
	restart: (self: Game, seed: any?) -> (),
	restore: (self: Game, snap: { [string]: any }) -> (),
	[string]: any,
}

local function checkLayers(layers: any): { string }
	if type(layers) ~= "table" or #layers == 0 then
		error("config.layers must be a non-empty list of layer names", 3)
	end
	local out = {}
	for i, name in layers do
		if type(name) ~= "string" or name == "" then
			error(`config.layers[{i}] must be a non-empty string`, 3)
		end
		if table.find(out, name) then
			error(`config.layers lists "{name}" twice`, 3)
		end
		table.insert(out, name)
	end
	return out
end

-- config: size {w, h} (default {320, 180}), tick (steps per second, default 60), maxCatchUp (default 5),
-- seed (default 1), actions ({ action = { binding, … } }), layers (default {"world"}), layer (default
-- entity layer), start (first scene; default the first one defined), clear (background color),
-- assets (for the assets feature), pauseOnBlur (default true: pause while the pane has no focus, see
-- setFocus). Other keys are kept in game.config for features.
function game.new(config: { [string]: any }?): Game
	local cfg: { [string]: any } = config or {}
	local size = cfg.size or { 320, 180 }
	if type(size) ~= "table" or type(size[1]) ~= "number" or type(size[2]) ~= "number" then
		error("config.size must be { width, height } in virtual pixels", 2)
	end
	local rate = cfg.tick or 60
	-- No metatables (the Tern UI bundle has none): methods are copied on as function fields. Features
	-- register before any game exists, so their `methods.game` are in the table by now.
	local self: any = {}
	for k, fn in registry.gameMethods do
		self[k] = fn
	end
	self.config = cfg
	self.size = { size[1], size[2] }
	self.rate = rate
	self.dt = 1 / rate
	self.clock = clock.new(rate, cfg.maxCatchUp or 5)
	self.tick = 0 -- fixed steps run so far
	self.steps = 0 -- steps run by the last advance
	self.alpha = 0 -- leftover fraction of a step after the last advance (for interpolation)
	self.paused = false
	self.autoPaused = false -- paused by setFocus(false), not by the game
	self.focused = true -- the pane has focus (the adapter reports it through setFocus)
	self.seed = if cfg.seed == nil then 1 else cfg.seed
	self.rng = rng.new(self.seed)
	self.controls = input.new(cfg.actions)
	self.layers = checkLayers(cfg.layers or { "world" })
	self.defaultLayer = cfg.layer
	self.clear = cfg.clear
	self.assets = cfg.assets
	self.services = {} :: { [string]: any }
	self.features = {} :: { [string]: any }
	self.transition = nil
	self._defs = {} :: { [string]: any }
	self._order = {} :: { string }
	self._stack = {} :: { any }
	self._pending = nil
	self._outbox = {} :: { any }
	self._ids = 0
	self._frame = { size = self.size, clear = nil, layers = {}, hud = {}, debug = {} }
	self._layerByName = {} :: { [string]: any }
	self._layerItems = {} :: { [string]: { any } }
	self._hud = hud.new()
	-- Recording/replay tap (replay.luau): { input(game, ev) -> bool, receive(game, msg) -> bool,
	-- stepped(game) }; sees input and messages from outside a step (false drops them) and every step's end.
	self._tap = nil
	self._stepping = false -- inside step(): input and messages then come from the simulation itself
	self._inner = false -- inside a tapped receive(): input its hooks make follows from the message
	self._restart = nil -- a restart requested during a step: { seed = … }, done at the step's end
	self._later = {} :: { (any) -> () } -- calls deferred to the end of the current step (after the tap)
	for _, f in registry.list do
		local state = if f.game then (f :: any).game(self) else nil
		self.features[f.name] = if state == nil then {} else state
	end
	return self
end

local function sceneNames(self: any): string
	if #self._order == 0 then
		return "none defined"
	end
	local names = table.clone(self._order)
	table.sort(names)
	return table.concat(names, ", ")
end

-- The scene definition called `name` (created on first use). Add enter/exit/step/hud to it.
function Methods.scene(self: any, name: string): any
	if type(name) ~= "string" or name == "" then
		error("game:scene needs a name", 2)
	end
	local def = self._defs[name]
	if def == nil then
		def = scene.define(name)
		self._defs[name] = def
		table.insert(self._order, name)
	end
	return def
end

local function checkScene(self: any, name: string, what: string)
	if self._defs[name] == nil then
		error(`{what}: unknown scene "{tostring(name)}" (scenes: {sceneNames(self)})`, 3)
	end
end

-- Switches to scene `name` at the next step boundary: every active scene exits, a fresh instance of
-- `name` enters with `params`. Calling go/push/pop again before then replaces the request (last wins).
-- `params.fade` (seconds) is recorded in game.transition for adapters and features.
function Methods.go(self: any, name: string, params: any?)
	checkScene(self, name, "game:go")
	self._pending = { op = "go", name = name, params = params }
end

-- Enters `name` on top of the current scene (a pause menu) at the next step boundary. Only the top
-- scene steps; every scene on the stack draws, bottom first.
function Methods.push(self: any, name: string, params: any?)
	checkScene(self, name, "game:push")
	self._pending = { op = "push", name = name, params = params }
end

-- Exits the top scene at the next step boundary; the one below gets `resume()` if it has one.
function Methods.pop(self: any)
	if #self._stack <= 1 then
		error("game:pop: no pushed scene to pop", 2)
	end
	self._pending = { op = "pop" }
end

-- The active (top) scene instance, or nil before the first step.
function Methods.current(self: any): any
	return self._stack[#self._stack]
end

local function exitScene(self: any, inst: any)
	local exit = inst.exit
	if type(exit) == "function" then
		(exit :: any)(inst)
	end
	for _, f in registry.hooks.exit do
		(f :: any).exit(inst, self.features[f.name])
	end
end

local function enterScene(self: any, name: string, params: any)
	local inst = scene.instantiate(self, self._defs[name], params)
	table.insert(self._stack, inst)
	local enter = inst.enter
	if type(enter) == "function" then
		(enter :: any)(inst, params)
	end
end

local function applyPending(self: any)
	local p = self._pending
	local stack = self._stack
	if p == nil then
		if #stack > 0 then
			return
		end
		local start = self.config.start or self._order[1]
		if start == nil then
			return
		end
		checkScene(self, start, "config.start")
		p = { op = "go", name = start }
	end
	self._pending = nil
	local from = stack[#stack]
	local fromName = if from then from.name else nil
	if p.op == "go" then
		while #stack > 0 do
			exitScene(self, table.remove(stack))
		end
		enterScene(self, p.name, p.params)
	elseif p.op == "push" then
		enterScene(self, p.name, p.params)
	else
		if #stack <= 1 then
			error("game:pop: no pushed scene to pop", 2)
		end
		exitScene(self, table.remove(stack))
		local top = stack[#stack]
		local resume = top.resume
		if type(resume) == "function" then
			(resume :: any)(top)
		end
	end
	local params = p.params
	local to = stack[#stack]
	self.transition = {
		op = p.op,
		from = fromName,
		to = if to then to.name else nil,
		tick = self.tick,
		fade = if type(params) == "table" then params.fade else nil,
	}
end

-- Runs exactly one fixed step, even while paused: pending scene switch, this step's input, feature
-- prestep hooks, the top scene's step(dt), poststep hooks, removal of dead entities.
function Methods.step(self: any)
	self._stepping = true
	applyPending(self)
	self.controls:begin()
	local stack = self._stack
	local top = stack[#stack]
	if top then
		local dt = self.dt
		local features = self.features
		for _, f in registry.hooks.prestep do
			(f :: any).prestep(top, dt, features[f.name])
		end
		local fn = top.step
		if fn then
			fn(top, dt)
		end
		for _, f in registry.hooks.poststep do
			(f :: any).poststep(top, dt, features[f.name])
		end
		top.ticks += 1
		for _, inst in stack do
			scene.flush(inst)
		end
	end
	self.tick += 1
	self._stepping = false
	local again = self._restart
	if again ~= nil then
		self._restart = nil
		Methods.restart(self, again.seed)
	end
	local tap = self._tap
	if tap ~= nil then
		tap.stepped(self)
	end
	local later = self._later
	if #later > 0 then
		self._later = {}
		for _, fn in later do
			fn(self)
		end
	end
end

local function checkSeed(seed: any)
	if
		seed ~= nil
		and type(seed) ~= "string"
		and (type(seed) ~= "number" or seed ~= seed or seed == math.huge or seed == -math.huge)
	then
		error(`game:restart: seed must be a finite number or a string, got {tostring(seed)}`, 3)
	end
end

-- Back to the start state: every scene exits (top first, with exit() and feature exit hooks), tick 0,
-- the RNG reseeded from `seed` (default game.seed), input cleared (bindings kept), entity ids from 1,
-- unpaused, clock stats zeroed; the start scene enters on the next step. Game services keep their
-- caches; features reset their own game-level state in a `restart` hook. Queued outgoing messages
-- stay. Called during a step, it happens at the end of that step.
function Methods.restart(self: any, seed: any?)
	checkSeed(seed)
	if self._stepping then
		self._restart = { seed = seed }
		return
	end
	local stack = self._stack
	while #stack > 0 do
		exitScene(self, table.remove(stack))
	end
	self._pending = nil
	if seed ~= nil then
		self.seed = seed
	end
	self.rng:seed(self.seed)
	self.tick, self.steps, self.alpha, self.paused, self.autoPaused = 0, 0, 0, false, false
	local c = self.clock
	c.acc, c.alpha, c.droppedMs, c.droppedSteps, c.behind = 0, 0, 0, 0, 0
	self.controls:reset()
	self.transition = nil
	self._ids = 0
	for _, f in registry.hooks.restart do
		(f :: any).restart(self, self.features[f.name])
	end
	if not self.focused then -- restarted while the pane has no focus: wait for it like before
		Methods.setFocus(self, false)
	end
end

-- Rebuilds the scene stack, entities, RNG, tick, input and feature data from a game:snapshot() (hot
-- reload). See docs/engine/hot-reload.md and restore.luau.
function Methods.restore(self: any, snap: { [string]: any })
	if self._stepping then
		error("game:restore cannot run inside a step", 2)
	end
	restore.apply(self, snap)
end

-- Feeds real elapsed milliseconds; runs the whole fixed steps they cover (at most config.maxCatchUp,
-- the excess is dropped and counted in game.clock.droppedMs). Runs nothing while paused.
-- Returns the number of steps run.
function Methods.advance(self: any, ms: number): number
	if self.paused then
		self.steps = 0
		return 0
	end
	local n = clock.advance(self.clock, ms)
	local ran = 0
	for _ = 1, n do
		Methods.step(self)
		ran += 1
		if self.paused then
			-- a step paused the game: the remaining catch-up steps must not run
			break
		end
	end
	self.steps = ran
	n = ran
	self.alpha = self.clock.alpha
	return n
end

-- The game's own pause: it stays paused when the pane gets focus back (it takes over an auto-pause).
function Methods.pause(self: any)
	self.paused = true
	self.autoPaused = false
end

function Methods.resume(self: any)
	self.autoPaused = false
	if self.paused then
		self.paused = false
		clock.reset(self.clock)
		self.alpha = 0
	end
end

-- The pane lost (false) or got back (true) the focus; the Tern adapter calls it. Losing it pauses a
-- running game (game.autoPaused, unless config.pauseOnBlur is false); getting it back resumes only that
-- auto-pause, so a game the author paused (game:pause(), debug tools) stays paused. Input is separate:
-- the adapter also sends `{ type = "blur" }` to release held keys.
function Methods.setFocus(self: any, focused: boolean)
	self.focused = focused
	if focused then
		if self.autoPaused then
			Methods.resume(self)
		end
	elseif not self.paused and self.config.pauseOnBlur ~= false then
		self.paused = true
		self.autoPaused = true
	end
end

-- Queues one input event (copied) for the next step.
function Methods.input(self: any, ev: { [string]: any })
	if type(ev) ~= "table" or type(ev.type) ~= "string" then
		error("game:input needs an event table with a string `type`", 2)
	end
	local tap = self._tap
	if tap ~= nil and not self._stepping and not self._inner and not tap.input(self, ev) then
		return
	end
	self.controls:push(table.clone(ev))
end

-- Reseeds the game RNG (headless runs and replays).
function Methods.reseed(self: any, seed: any)
	self.seed = seed
	self.rng:seed(seed)
end

-- Registers a game-level service: game[name] and scene[name] in every scene instance.
function Methods.service(self: any, name: string, obj: any): any
	if self[name] ~= nil and self.services[name] == nil then
		error(`game:service: "{name}" is already a game field or method`, 2)
	end
	self.services[name] = obj
	self[name] = obj
	for _, inst in self._stack do
		inst[name] = obj
		inst._hidden[name] = true
	end
	return obj
end

-- Queues an outgoing message (a table with a string `kind`) for the host side; see drain().
function Methods.send(self: any, msg: { [string]: any })
	if type(msg) ~= "table" or type(msg.kind) ~= "string" then
		error("game:send needs a message table with a string `kind`", 2)
	end
	table.insert(self._outbox, msg)
end

-- Takes every queued outgoing message, oldest first, and empties the queue.
function Methods.drain(self: any): { any }
	local out = self._outbox
	self._outbox = {}
	return out
end

-- A message from the host side. `pad` messages ({kind="pad", pad, button, down} or
-- {kind="pad", pad, axis, value}) become input events; then every feature's receive hook and the
-- top scene's receive(msg) see it.
function Methods.receive(self: any, msg: { [string]: any })
	if type(msg) ~= "table" or type(msg.kind) ~= "string" then
		error("game:receive needs a message table with a string `kind`", 2)
	end
	local tap = self._tap
	local tapped = false
	if tap ~= nil and not self._stepping and not self._inner then
		if not tap.receive(self, msg) then
			return
		end
		tapped = true
		self._inner = true
	end
	if msg.kind == "pad" then
		if msg.button ~= nil then
			self.controls:push({
				type = "pad",
				pad = msg.pad,
				button = msg.button,
				down = msg.down == true or msg.down == 1,
			})
		elseif msg.axis ~= nil then
			self.controls:push({ type = "padaxis", pad = msg.pad, axis = msg.axis, value = msg.value })
		end
	end
	for _, f in registry.hooks.receive do
		(f :: any).receive(self, msg, self.features[f.name])
	end
	local top = self._stack[#self._stack]
	local receive = if top then top.receive else nil
	if type(receive) == "function" then
		receive(top, msg)
	end
	if tapped then
		self._inner = false
	end
end

local function drawRect(e: any, list: { any })
	local r = e.rect
	local w, h = r.w or 0, r.h or 0
	local a, b, c, d, x, y = entity.matrix(e)
	if a == 1 and b == 0 and c == 0 and d == 1 then
		local item = e._rectItem
		if item == nil then
			item = { "rect", 0, 0, 0, 0 }
			e._rectItem = item
		end
		item[2], item[3], item[4], item[5] = x - w / 2, y - h / 2, w, h
		item.fill, item.stroke, item.width, item.radius = r.fill, r.stroke, r.width, r.radius
		table.insert(list, item)
	else
		table.insert(list, {
			"transform",
			{ a, b, c, d, x, y },
			{ { "rect", -w / 2, -h / 2, w, h, fill = r.fill, stroke = r.stroke, width = r.width, radius = r.radius } },
		})
	end
end

-- The draw description of the current state (see the Frame type in docs/engine/core.md). The returned
-- tables are reused: they stay valid until the next frame() call.
function Methods.frame(self: any): any
	local fr = self._frame
	local byName = self._layerByName
	local items = self._layerItems
	local features = self.features
	for _, layer in fr.layers do
		table.clear(layer.items)
	end
	table.clear(fr.layers)
	table.clear(items)
	local stack = self._stack
	for _, inst in stack do
		for _, name in scene.layers(inst) do
			if items[name] == nil then
				local layer = byName[name]
				if layer == nil then
					layer = { name = name, items = {} }
					byName[name] = layer
				end
				table.insert(fr.layers, layer)
				items[name] = layer.items
			end
		end
	end
	local count = 0
	for _, inst in stack do
		for _, e in inst._list do
			if e.alive and e.visible ~= false then
				count += 1
				local list = items[e.layer]
				if list == nil then
					local known = table.concat(scene.layers(inst), ", ")
					error(`{e.kind} #{e.id}: unknown layer "{tostring(e.layer)}" (layers: {known})`)
				end
				local draw = e.draw
				if draw then
					draw(e, list)
				elseif e.rect then
					drawRect(e, list)
				end
			end
		end
		for _, f in registry.hooks.draw do
			(f :: any).draw(inst, items, features[f.name])
		end
	end
	local h = self._hud
	hud.reset(h)
	for _, inst in stack do
		local draw = inst.hud
		if type(draw) == "function" then
			(draw :: any)(inst, h)
		end
		for _, f in registry.hooks.hud do
			(f :: any).hud(inst, h, features[f.name])
		end
	end
	fr.hud = h.nodes
	local top = stack[#stack]
	fr.clear = if top and top.clear then top.clear else self.clear
	local dbg = fr.debug
	dbg.tick = self.tick
	dbg.steps = self.steps
	dbg.alpha = self.alpha
	dbg.paused = self.paused
	dbg.droppedMs = self.clock.droppedMs
	dbg.entities = count
	dbg.scene = if top then top.name else nil
	for _, f in registry.hooks.frame do
		(f :: any).frame(self, fr, features[f.name])
	end
	return fr
end

-- The scene's own fields as plain data. With `refs`, entity references are recorded as paths
-- { "scene", index, key, … } (index: position on the stack, bottom first).
local function sceneState(inst: any, refs: { any }?, index: number?): { [string]: any }
	local out: { [string]: any } = {}
	local hidden = inst._hidden
	for k, v in inst do
		if type(k) == "string" and not hidden[k] and string.sub(k, 1, 1) ~= "_" then
			local c = if refs then plaindata.copyRefs(v, refs, { "scene", index, k }) else plaindata.copy(v)
			if c ~= nil then
				out[k] = c
			end
		end
	end
	return out
end

-- The whole game state as plain data (no functions, no cycles; entities by id). See core.md.
function Methods.snapshot(self: any): { [string]: any }
	local stack = self._stack
	local top = stack[#stack]
	local names = {}
	local entities = {}
	local scenes = {}
	local refs: { any } = {}
	for i, inst in stack do
		table.insert(names, inst.name)
		local count = 0
		for _, e in inst._list do
			if e.alive then
				count += 1
				table.insert(entities, plaindata.entity(e, refs))
			end
		end
		table.insert(scenes, {
			name = inst.name,
			params = plaindata.copy(inst.params),
			state = sceneState(inst, refs, i),
			entities = count,
		})
	end
	table.sort(refs, plaindata.pathLess)
	local snap: { [string]: any } = {
		tick = self.tick,
		seed = self.seed,
		rate = self.rate,
		paused = self.paused,
		autoPaused = if self.autoPaused then true else nil, -- only while auto-paused
		scene = if top then top.name else nil,
		stack = names,
		state = if top then sceneState(top) else {},
		entities = entities,
		scenes = scenes,
		refs = refs,
		ids = self._ids,
		rng = self.rng:state(),
		input = self.controls:snapshot(),
		clock = {
			droppedMs = self.clock.droppedMs,
			droppedSteps = self.clock.droppedSteps,
			behind = self.clock.behind,
		},
		transition = plaindata.copy(self.transition),
		features = {},
	}
	for _, f in registry.hooks.snapshot do
		snap.features[f.name] = plaindata.copy((f :: any).snapshot(self, self.features[f.name]))
	end
	return snap
end

registry.define("game", Methods)

return game
