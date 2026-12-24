--!strict
-- Save data (feature 14): `game.save` / `scene.save` is a plain table of the game's persistent data.
-- Game code writes fields directly (`self.save.coins += 1`); the feature notices changes and sends
-- `{kind="save", slot, data}` to the host by itself. No metatables (the Tern UI bundle has none), so
-- changes are found by comparing a deterministic fingerprint of the data with the last one written,
-- at the end of a step every `config.save.every` seconds, or at the end of the step after
-- `save:touch()`, or right away on `save:flush()`. See docs/engine/save.md.

local registry = require("./registry")

local save = {}

local VERSION_KEY = "_version"
local CONFIG_KEYS = { "slot", "defaults", "every", "version", "migrate", "onLoad", "slots" }
local PLAIN = "save data is numbers, strings, booleans and tables of them"

-- The methods every slot object carries as function fields. Their names cannot hold data.
local Methods: { [string]: any } = {}

-- A top-level key that is game data (not a method field and not private `_` state).
local function isData(k: any): boolean
	if type(k) ~= "string" then
		return true
	end
	return string.sub(k, 1, 1) ~= "_" and Methods[k] == nil
end

local function copy(v: any): any
	if type(v) ~= "table" then
		return v
	end
	local out: { [any]: any } = {}
	for k, x in v do
		out[k] = copy(x)
	end
	return out
end

-- Fingerprints: a deterministic, injective string for plain data (keys sorted), built while checking
-- that the data is plain. The buffers are reused between calls.
local buf: { string } = {}
local onPath: { [any]: boolean } = {}
local trail: { any } = {}
local label = ""

local function keyRank(k: any): number
	local tk = type(k)
	return if tk == "boolean" then 1 elseif tk == "number" then 2 else 3
end

local function keyLess(a: any, b: any): boolean
	local ra, rb = keyRank(a), keyRank(b)
	if ra ~= rb then
		return ra < rb
	end
	if ra == 1 then
		return a == false and b == true
	end
	return a < b
end

local function where(depth: number): string
	if depth == 0 then
		return "the data"
	end
	local s = ""
	for i = 1, depth do
		local k = trail[i]
		if type(k) == "string" then
			s ..= if i == 1 then k else "." .. k
		else
			s ..= `[{tostring(k)}]`
		end
	end
	return s
end

local function fail(depth: number, what: string)
	error(`{label}: {where(depth)} {what}; {PLAIN}`, 0)
end

local function encodeAtom(v: any)
	local tv = type(v)
	if tv == "number" then
		table.insert(buf, "n" .. string.format("%.17g", v) .. ";")
	elseif tv == "string" then
		table.insert(buf, `s{#v}:`)
		table.insert(buf, v)
	elseif v == true then
		table.insert(buf, "t")
	else
		table.insert(buf, "f")
	end
end

-- Appends v to buf. `top` filters the slot object's method fields and `_` keys.
local function encode(v: any, depth: number, top: boolean)
	local tv = type(v)
	if tv == "number" or tv == "string" or tv == "boolean" then
		encodeAtom(v)
		return
	elseif tv ~= "table" then
		fail(depth, `is a {tv}`)
	end
	if onPath[v] then
		fail(depth, "contains itself (a cycle)")
	end
	onPath[v] = true
	local keys: { any } = {}
	for k, x in v do
		local tk = type(k)
		if tk ~= "string" and tk ~= "number" and tk ~= "boolean" then
			fail(depth, `has a {tk} key`)
		end
		if not top or isData(k) then
			table.insert(keys, k)
		elseif Methods[k] ~= nil and x ~= Methods[k] then
			error(`{label}: "{k}" is a save method name and cannot hold data`, 0)
		end
	end
	table.sort(keys, keyLess)
	table.insert(buf, "{")
	for _, k in keys do
		trail[depth + 1] = k
		encodeAtom(k)
		encode(v[k], depth + 1, false)
	end
	table.insert(buf, "}")
	onPath[v] = nil
end

local function begin(what: string)
	table.clear(buf)
	table.clear(onPath)
	table.clear(trail)
	label = what
end

-- Fingerprint of a slot object's data (or of a plain table of data), checking that it is plain.
local function fingerprint(what: string, t: any): string
	begin(what)
	encode(t, 0, true)
	local s = table.concat(buf)
	table.clear(buf)
	return s
end

-- Fingerprint of one top-level value `v` at key `k`.
local function valuePrint(what: string, k: any, v: any): string
	begin(what)
	trail[1] = k
	encode(v, 1, false)
	local s = table.concat(buf)
	table.clear(buf)
	return s
end

local function same(what: string, k: any, a: any, b: any): boolean
	if type(a) == "table" and type(b) == "table" then
		return valuePrint(what, k, a) == valuePrint(what, k, b)
	end
	return a == b
end

local function slotLabel(name: string): string
	return `save slot "{name}"`
end

-- Checks a defaults table (plain data, no reserved keys) and returns a private copy.
local function checkDefaults(defs: any, what: string): { [any]: any }
	if type(defs) ~= "table" then
		error(`{what} must be a table of save data`, 0)
	end
	for k in defs do
		if not isData(k) then
			error(
				`{what}: "{k}" cannot be a save key (keys starting with "_" and the method names ready, touch, flush, slot, reset are reserved)`,
				0
			)
		end
	end
	fingerprint(what, defs)
	return copy(defs)
end

local function clearData(obj: any)
	for k in obj do
		if isData(k) then
			obj[k] = nil
		end
	end
end

-- Compares the slot's data with what was last written and sends a save when it differs.
local function check(state: any, obj: any): boolean
	obj._touched = false
	if not obj._ready then
		return false
	end
	local fp = fingerprint(slotLabel(obj._name), obj)
	if fp == obj._print then
		return false
	end
	obj._print = fp
	local data: { [any]: any } = {}
	for k, v in obj do
		if isData(k) then
			data[k] = copy(v)
		end
	end
	data[VERSION_KEY] = state.version
	obj._writes += 1
	state.game:send({ kind = "save", slot = obj._name, data = data })
	local host = state.host
	if host ~= nil then
		host.store[obj._name] = copy(data)
		host.writes += 1
	end
	return true
end

local function requestLoad(state: any, name: string)
	state.game:send({ kind = "load", slot = name })
	local host = state.host
	if host ~= nil then
		table.insert(host.pending, name)
	end
end

-- A new slot object with its defaults; `load` sends its load request.
local function newSlot(state: any, name: string, defaults: { [any]: any }, load: boolean): any
	local obj: any = {}
	for k, fn in Methods do
		obj[k] = fn
	end
	obj._state = state
	obj._name = name
	obj._defaults = defaults
	obj._ready = false
	obj._print = nil
	obj._touched = false
	obj._fresh = false
	obj._writes = 0
	for k, v in defaults do
		obj[k] = copy(v)
	end
	state.slots[name] = obj
	table.insert(state.order, name)
	if load then
		requestLoad(state, name)
	end
	return obj
end

-- Loaded data over defaults: records (tables without an array part) merge key by key, so new default
-- keys appear inside them too; everything else (numbers, strings, arrays) is replaced.
local function overlay(base: { [any]: any }, over: { [any]: any })
	for k, v in over do
		local b = base[k]
		if type(v) == "table" and type(b) == "table" and #v == 0 and #b == 0 then
			overlay(b, v)
		else
			base[k] = v
		end
	end
end

-- `{kind="loaded", slot, data}`: defaults, then the stored data (migrated), then the keys the game
-- changed before the load arrived. Then onLoad and the top scene's loaded(save).
local function applyLoaded(state: any, obj: any, data: any)
	local what = slotLabel(obj._name)
	local fresh = obj._fresh
	local loaded: { [any]: any }? = nil
	local stored: string? = nil
	if type(data) == "table" and not fresh then
		local from = data[VERSION_KEY]
		local fromVersion: number = if type(from) == "number" then from else 0
		local got = copy(data)
		for k in got do
			if not isData(k) then
				got[k] = nil
			end
		end
		local migrate = state.migrate
		if fromVersion < state.version then
			if migrate ~= nil then
				local out = (migrate :: any)(got, fromVersion)
				if out ~= nil then
					got = out
				end
				if type(got) ~= "table" then
					error(`{what}: config.save.migrate must return a table (or nil after changing data in place)`, 0)
				end
				for k in got do
					if not isData(k) then
						got[k] = nil
					end
				end
				fingerprint(`{what} (migrated from version {fromVersion})`, got)
			end
			-- stored stays nil: the data is written again with the current version
		else
			stored = fingerprint(what, got)
		end
		loaded = got
	elseif not fresh then
		stored = fingerprint(what, obj._defaults)
	end
	local defaults = obj._defaults
	local changed: { [any]: any } = {}
	for k, v in obj do
		if isData(k) and not same(what, k, v, defaults[k]) then
			changed[k] = v
		end
	end
	clearData(obj)
	local merged = copy(defaults)
	if loaded ~= nil then
		overlay(merged, loaded)
	end
	for k, v in merged do
		obj[k] = v
	end
	for k, v in changed do
		obj[k] = v
	end
	obj._ready = true
	obj._fresh = false
	obj._print = stored
	local game = state.game
	local onLoad = state.onLoad
	if onLoad ~= nil then
		(onLoad :: any)(obj, game)
	end
	local top = game:current()
	local fn = if top then top.loaded else nil
	if type(fn) == "function" then
		(fn :: any)(top, obj)
	end
end

-- Whether the slot's stored data has arrived (and was merged in). Until then nothing is written.
function Methods.ready(self: any): boolean
	return self._ready
end

-- Checks for changes at the end of this step (or of the next step, outside one), whatever `every` says.
function Methods.touch(self: any): any
	self._touched = true
	return self
end

-- Checks for changes now and sends a save if there are any; returns whether it sent one. Does nothing
-- (returns false) before the slot is ready.
function Methods.flush(self: any): boolean
	return check(self._state, self)
end

-- The slot object called `name` (made on first use, which sends its load). Defaults: `defaults`, else
-- config.save.slots[name], else config.save.defaults.
function Methods.slot(self: any, name: string, defaults: { [any]: any }?): any
	if type(name) ~= "string" or name == "" then
		error("save:slot needs a slot name", 2)
	end
	local state = self._state
	local obj = state.slots[name]
	if obj == nil then
		local defs = defaults or state.slotDefaults[name] or state.defaults
		obj = newSlot(state, name, checkDefaults(defs, `save:slot("{name}") defaults`), true)
	end
	return obj
end

-- Puts the defaults back (fresh tables) and checks at the end of the step, so they are written. Before
-- the slot is ready, the stored data is then ignored when it arrives (a new game started early).
function Methods.reset(self: any): any
	clearData(self)
	for k, v in self._defaults do
		self[k] = copy(v)
	end
	if not self._ready then
		self._fresh = true
	end
	self._touched = true
	return self
end

local function checkConfig(cfg: any): { [string]: any }
	if cfg == true then
		return {}
	end
	if type(cfg) ~= "table" then
		error("config.save must be a table (or true)", 0)
	end
	for k in cfg do
		if not table.find(CONFIG_KEYS, k) then
			error(`config.save: unknown key "{tostring(k)}" (keys: {table.concat(CONFIG_KEYS, ", ")})`, 0)
		end
	end
	local slot = cfg.slot
	if slot ~= nil and (type(slot) ~= "string" or slot == "") then
		error("config.save.slot must be a non-empty string", 0)
	end
	local every = cfg.every
	if every ~= nil and (type(every) ~= "number" or every < 0) then
		error("config.save.every must be a number of seconds >= 0", 0)
	end
	local version = cfg.version
	if version ~= nil and type(version) ~= "number" then
		error("config.save.version must be a number", 0)
	end
	if cfg.migrate ~= nil and type(cfg.migrate) ~= "function" then
		error("config.save.migrate must be a function(data, fromVersion) -> data", 0)
	end
	if cfg.onLoad ~= nil and type(cfg.onLoad) ~= "function" then
		error("config.save.onLoad must be a function(save, game)", 0)
	end
	local slots = cfg.slots
	if slots ~= nil and type(slots) ~= "table" then
		error("config.save.slots must be a table { [slot name] = defaults }", 0)
	end
	return cfg
end

registry.feature({
	name = "save",
	order = 12,
	-- Active only when config.save is set: makes the main slot (and config.save.slots), sends their
	-- loads and registers game.save.
	game = function(game: any): any
		local raw = game.config.save
		if raw == nil or raw == false then
			return nil
		end
		local cfg = checkConfig(raw)
		local every: number = cfg.every or 1
		local interval = math.max(1, math.floor(every * game.rate + 0.5))
		local state: any = {
			game = game,
			version = cfg.version or 1,
			migrate = cfg.migrate,
			onLoad = cfg.onLoad,
			interval = interval,
			wait = interval,
			slots = {},
			order = {},
			slotDefaults = {},
			host = nil,
		}
		state.defaults = checkDefaults(cfg.defaults or {}, "config.save.defaults")
		local main = newSlot(state, cfg.slot or "main", state.defaults, true)
		local extra = cfg.slots
		if extra ~= nil then
			local names: { string } = {}
			for name, defs in extra do
				if type(name) ~= "string" or name == "" then
					error("config.save.slots keys must be slot names", 0)
				end
				state.slotDefaults[name] = checkDefaults(defs, `config.save.slots.{name}`)
				table.insert(names, name)
			end
			table.sort(names)
			for _, name in names do
				if state.slots[name] == nil then
					newSlot(state, name, state.slotDefaults[name], true)
				end
			end
		end
		game:service("save", main)
		return state
	end,
	-- The in-memory host (save.memoryHost) answers loads at the start of the next step.
	prestep = function(scene: any, _dt: number, state: any)
		local host = state.host
		if host == nil or #host.pending == 0 then
			return
		end
		local pending = host.pending
		host.pending = {}
		for _, name in pending do
			scene.game:receive({ kind = "loaded", slot = name, data = copy(host.store[name]) })
		end
	end,
	-- Every `interval` steps, and for touched slots, compare and write.
	poststep = function(_scene: any, _dt: number, state: any)
		local slots = state.slots
		if slots == nil then
			return
		end
		state.wait -= 1
		local due = state.wait <= 0
		if due then
			state.wait = state.interval
		end
		for _, name in state.order do
			local obj = slots[name]
			if due or obj._touched then
				check(state, obj)
			end
		end
	end,
	receive = function(_game: any, msg: any, state: any)
		local slots = state.slots
		if slots == nil or msg.kind ~= "loaded" then
			return
		end
		local obj = slots[msg.slot]
		if obj ~= nil and not obj._ready then
			applyLoaded(state, obj, msg.data)
		end
	end,
	snapshot = function(_game: any, state: any): any
		local slots = state.slots
		if slots == nil then
			return nil
		end
		local out: { [string]: any } = {}
		for _, name in state.order do
			local obj = slots[name]
			local data: { [any]: any } = {}
			for k, v in obj do
				if isData(k) then
					data[k] = v
				end
			end
			out[name] = {
				ready = obj._ready,
				writes = obj._writes,
				data = data,
				written = obj._print,
				touched = obj._touched,
				fresh = obj._fresh,
				defaults = obj._defaults,
			}
		end
		return { wait = state.wait, order = state.order, slots = out }
	end,
	-- Saves outlive runs: a restart keeps every slot's data, ready state and written fingerprint; only
	-- the check window starts over.
	restart = function(_game: any, state: any)
		if state.slots ~= nil then
			state.wait = state.interval
		end
	end,
	-- Slots come back from the snapshot exactly (data, ready, written fingerprint, pending touch/reset,
	-- check window). Slots made at run time are made again (with their saved defaults); one that was
	-- still waiting for its stored data asks for it again.
	restore = function(_game: any, data: any, state: any)
		local slots = state.slots
		if slots == nil or type(data) ~= "table" then
			return
		end
		if type(data.wait) == "number" then
			state.wait = data.wait
		end
		local saved = data.slots
		local order = data.order
		if type(saved) ~= "table" or type(order) ~= "table" then
			return
		end
		for _, name in order do
			local s = saved[name]
			if type(name) == "string" and type(s) == "table" then
				local obj = slots[name]
				local made = obj == nil
				if obj == nil then
					local defs = if type(s.defaults) == "table"
						then s.defaults
						else state.slotDefaults[name] or state.defaults
					obj = newSlot(state, name, checkDefaults(defs, `save slot "{name}" defaults (restore)`), false)
				end
				clearData(obj)
				local values = s.data
				if type(values) == "table" then
					for k, v in values do
						if isData(k) then
							obj[k] = v
						end
					end
				end
				obj._ready = s.ready == true
				obj._print = if type(s.written) == "string" then s.written else nil
				obj._touched = s.touched == true
				obj._fresh = s.fresh == true
				obj._writes = if type(s.writes) == "number" then s.writes else 0
				if made and not obj._ready then
					requestLoad(state, name)
				end
			end
		end
	end,
})

-- An in-memory host for headless runs (tests, agents): it stores every save in `host.store`
-- ({ [slot] = data }) and answers each load with a copy of the stored data at the start of the next
-- step (loads already sent are answered too). Pass a store from an earlier run to "restart" a game
-- with its saved data. `target` is a game or a headless run.
function save.memoryHost(target: any, store: { [string]: any }?): any
	local game = if type(target) == "table" and target.features == nil then target.game else target
	local state = if type(game) == "table" and type(game.features) == "table" then game.features.save else nil
	if state == nil or state.slots == nil then
		error("save.memoryHost needs a game (or headless run) with config.save set", 2)
	end
	local host = { store = store or {}, writes = 0, pending = {} :: { string } }
	for _, name in state.order do
		if not state.slots[name]._ready then
			table.insert(host.pending, name)
		end
	end
	state.host = host
	return host
end

return save
