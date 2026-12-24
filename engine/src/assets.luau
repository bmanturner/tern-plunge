--!strict
-- Assets: the game's atlases, maps, sounds, data and images by name, loaded on first use and cached
-- (once per game), with preloading spread over steps and a ready-made loading scene.
-- See docs/engine/assets.md.
--
--   game.assets:get("atlas", "hero")        -- also scene.assets
--   game.assets:add("map", "test", { … })   -- a table, or a function returning one (loaded on first get)
--   game.assets:preload(nil, { perStep = 2 })
--   game:loadingScene({ next = "menu" })

local registry = require("./registry")

export type Assets = {
	get: (self: Assets, kind: string, name: string) -> any,
	add: (self: Assets, kind: string, name: string, source: any) -> (),
	has: (self: Assets, kind: string, name: string) -> boolean,
	loaded: (self: Assets, kind: string, name: string) -> boolean,
	names: (self: Assets, kind: string) -> { string },
	preload: (self: Assets, list: { [string]: any }?, opts: { [string]: any }?) -> (),
	progress: (self: Assets) -> (number, number),
	ready: (self: Assets) -> boolean,
	perStep: number,
}

type Entry = {
	kind: string,
	name: string,
	source: any, -- a table, or a function returning one
	value: any, -- the loaded table
	loaded: boolean,
}

-- Kinds in listing and preload order, and their manifest keys.
local KINDS = { "data", "atlas", "map", "sound", "image" }
local PLURAL: { [string]: string } = {
	data = "data",
	atlas = "atlases",
	map = "maps",
	sound = "sounds",
	image = "images",
}
local SINGULAR: { [string]: string } = {}
for kind, key in PLURAL do
	SINGULAR[key] = kind
end
local MANIFEST_KEYS = "atlases, maps, sounds, data, images"
-- What `preload()` with no list loads when the config named no assets (images need no loading).
local PRELOADED = { "data", "atlas", "map", "sound" }

local function checkKind(kind: any, where: string): string
	if type(kind) ~= "string" or PLURAL[kind] == nil then
		error(`{where}: unknown kind "{tostring(kind)}" (kinds: {table.concat(KINDS, ", ")})`, 3)
	end
	return kind
end

local Methods = {}

-- The known names of `kind`, sorted.
function Methods.names(self: any, kind: string): { string }
	checkKind(kind, "assets:names")
	local out: { string } = {}
	for name in self._entries[kind] do
		table.insert(out, name)
	end
	table.sort(out)
	return out
end

local function lookup(self: any, kind: string, name: any, where: string): Entry
	local e = self._entries[kind][name]
	if e == nil then
		local known = Methods.names(self, kind)
		local list = if #known == 0
			then "none known: list it in the manifest or add it with assets:add"
			else "known: " .. table.concat(known, ", ")
		error(`{where}: no {kind} named "{tostring(name)}" ({list})`, 3)
	end
	return e
end

-- Loads one entry: calls its loader (a lazily loaded module in a build) and caches the table. A sound
-- also asks the helper to decode it, once.
local function load(self: any, e: Entry)
	local value: any = e.source
	if type(value) == "function" then
		value = (value :: any)()
	end
	if type(value) ~= "table" then
		error(`assets: {e.kind} "{e.name}" loaded as {typeof(value)}, expected a table`, 0)
	end
	if e.kind == "sound" then
		local path = value.path
		if type(path) ~= "string" or path == "" then
			error(`assets: sound "{e.name}" has no path (expected \{ id = "{e.name}", path = "sounds/…" })`, 0)
		end
		if value.id == nil then
			value.id = e.name
		end
		self._game:send({ kind = "audio", line = `load {value.id} {path}` })
	end
	e.value = value
	e.loaded = true
end

-- The asset `name` of `kind` ("atlas", "map", "sound", "data", "image"), loaded on first use.
function Methods.get(self: any, kind: string, name: string): any
	checkKind(kind, "assets:get")
	local e = lookup(self, kind, name, `assets:get("{kind}", "{tostring(name)}")`)
	if not e.loaded then
		load(self, e)
	end
	return e.value
end

-- Whether `name` of `kind` is known (listed in the manifest or added); it need not be loaded yet.
function Methods.has(self: any, kind: string, name: string): boolean
	checkKind(kind, "assets:has")
	return self._entries[kind][name] ~= nil
end

-- Whether `name` of `kind` is loaded (its loader ran; for a sound, its `load` line was sent). False for
-- unknown names.
function Methods.loaded(self: any, kind: string, name: string): boolean
	checkKind(kind, "assets:loaded")
	local e = self._entries[kind][name]
	return e ~= nil and e.loaded
end

local function addEntry(self: any, kind: string, name: string, source: any)
	local e = self._entries[kind][name]
	if e then
		e.source = source
		e.value = nil
		e.loaded = false
	else
		local entry: Entry = { kind = kind, name = name, source = source, value = nil, loaded = false }
		self._entries[kind][name] = entry
	end
end

-- Adds (or replaces) an asset: a table, or a function returning one that runs on first get.
function Methods.add(self: any, kind: string, name: string, source: any)
	checkKind(kind, "assets:add")
	if type(name) ~= "string" or name == "" then
		error(`assets:add("{kind}", …): the name must be a non-empty string`, 2)
	end
	if type(source) ~= "table" and type(source) ~= "function" then
		error(`assets:add("{kind}", "{name}"): expected a table or a function returning one, got {typeof(source)}`, 2)
	end
	addEntry(self, kind, name, source)
end

-- The entries a name list `{ atlases = { "hero" }, … }` names, in kind order then list order.
local function listed(self: any, list: any, where: string): { Entry }
	if type(list) ~= "table" then
		error(`{where}: expected a name list like \{ atlases = \{ "hero" } }, got {typeof(list)}`, 3)
	end
	for key in list do
		if type(key) ~= "string" or SINGULAR[key] == nil then
			error(`{where}: unknown key "{tostring(key)}" (known: {MANIFEST_KEYS})`, 3)
		end
	end
	local out: { Entry } = {}
	for _, kind in KINDS do
		local names = list[PLURAL[kind]]
		if names ~= nil then
			if type(names) ~= "table" then
				error(`{where}.{PLURAL[kind]} must be a list of names`, 3)
			end
			for _, name in names do
				table.insert(out, lookup(self, kind, name, where))
			end
		end
	end
	return out
end

-- How many entries of the current preload batch are loaded, and how many it has.
function Methods.progress(self: any): (number, number)
	local queue = self._queue
	local loaded = 0
	for _, e in queue do
		if e.loaded then
			loaded += 1
		end
	end
	return loaded, #queue
end

-- Whether every entry of the current preload batch is loaded (true when nothing was preloaded).
function Methods.ready(self: any): boolean
	local loaded, total = Methods.progress(self)
	return loaded == total
end

-- Queues assets to load a few per step (opts.perStep, default 1): `list` is a name list
-- `{ atlases = { "hero" }, maps = { … }, sounds = { … }, data = { … } }`; without one, the names the
-- config listed, or every atlas, map, sound and data entry when it listed none. A new batch starts
-- once the previous one is ready, so progress() counts this batch.
function Methods.preload(self: any, list: { [string]: any }?, opts: { [string]: any }?)
	if opts ~= nil then
		local n = opts.perStep
		if n ~= nil then
			if type(n) ~= "number" or n < 1 or n ~= math.floor(n) then
				error(`assets:preload: perStep must be a whole number >= 1, got {tostring(n)}`, 2)
			end
			self.perStep = n
		end
	end
	local targets: { Entry } = {}
	if list ~= nil then
		targets = listed(self, list, "assets:preload")
	elseif #self._wanted > 0 then
		for _, w in self._wanted do
			table.insert(targets, lookup(self, w.kind, w.name, "assets:preload (config.assets)"))
		end
	else
		for _, kind in PRELOADED do
			for _, name in Methods.names(self, kind) do
				table.insert(targets, self._entries[kind][name])
			end
		end
	end
	if Methods.ready(self) then
		table.clear(self._queue)
		table.clear(self._queued)
		self._next = 1
	end
	for _, e in targets do
		if not self._queued[e] then
			self._queued[e] = true
			table.insert(self._queue, e)
		end
	end
end

-- Loads up to perStep pending entries of the preload queue (every step, before the scene's step).
local function pump(self: any)
	local queue = self._queue
	local i = self._next
	local n = #queue
	if i > n then
		return
	end
	local budget = self.perStep
	while budget > 0 and i <= n do
		local e = queue[i]
		i += 1
		if not e.loaded then
			load(self, e)
			budget -= 1
		end
	end
	self._next = i
end

-- Reads a manifest (generated `gen/assets.luau`: `{ atlases = { hero = loader }, … }`) or a name list
-- (`{ atlases = { "hero" }, … }`, kept as the default preload set) into the service.
local function absorb(self: any, manifest: any, where: string)
	if type(manifest) ~= "table" then
		error(`plunge.game: {where} must be a table (a generated manifest or name lists), got {typeof(manifest)}`, 0)
	end
	for key, list in manifest do
		if type(key) ~= "string" or SINGULAR[key] == nil then
			error(`plunge.game: {where}: unknown key "{tostring(key)}" (known: {MANIFEST_KEYS})`, 0)
		end
		if type(list) ~= "table" then
			error(`plunge.game: {where}.{key} must be a table, got {typeof(list)}`, 0)
		end
	end
	for _, kind in KINDS do
		local key = PLURAL[kind]
		local list = manifest[key]
		if list ~= nil then
			for k, v in list do
				if type(k) == "number" then
					if type(v) ~= "string" then
						error(`plunge.game: {where}.{key}[{k}] must be an asset name, got {typeof(v)}`, 0)
					end
				elseif type(k) == "string" then
					if type(v) ~= "table" and type(v) ~= "function" then
						error(`plunge.game: {where}.{key}.{k} must be a table or a loader function, got {typeof(v)}`, 0)
					end
					addEntry(self, kind, k, v)
				else
					error(`plunge.game: {where}.{key} has a key that is not a name`, 0)
				end
			end
			for i = 1, #list do
				table.insert(self._wanted, { kind = kind, name = list[i] })
			end
		end
	end
end

local function new(game: any): Assets
	local self: any = {}
	for k, fn in Methods :: { [string]: any } do
		self[k] = fn
	end
	self.perStep = 1
	self._game = game
	self._entries = {} :: { [string]: { [string]: Entry } }
	for _, kind in KINDS do
		self._entries[kind] = {}
	end
	self._wanted = {} :: { { kind: string, name: string } }
	self._queue = {} :: { Entry }
	self._queued = {} :: { [Entry]: boolean }
	self._next = 1
	return self
end

local LOADING_TEXT = { at = "center", class = "pl-loadtext" }

-- Defines a loading scene (default name "loading") that preloads (opts.list, opts.perStep) on enter,
-- shows "Loading n/total", and goes to opts.next (with opts.params) once everything is loaded.
-- Also a game method: game:loadingScene({ next = "menu" }). Returns the scene definition.
local function loadingScene(game: any, opts: { [string]: any }): any
	if type(opts) ~= "table" or type(opts.next) ~= "string" then
		error('loadingScene needs { next = "<scene name>" }', 2)
	end
	local nextScene: string = opts.next
	local list = opts.list
	local preloadOpts = if opts.perStep ~= nil then { perStep = opts.perStep } else nil
	local params = opts.params
	local def = game:scene(opts.name or "loading")
	def.enter = function(self: any)
		self.assets:preload(list, preloadOpts)
	end
	def.step = function(self: any, _dt: number)
		if not self._leaving and self.assets:ready() then
			self._leaving = true
			self.game:go(nextScene, params)
		end
	end
	def.hud = function(self: any, hud: any)
		local loaded, total = self.assets:progress()
		hud:text("loading", `Loading {loaded}/{total}`, LOADING_TEXT)
	end
	return def
end

registry.feature({
	name = "assets",
	order = 10,
	game = function(game: any): any
		local svc = new(game)
		local cfg = game.config
		if cfg.manifest ~= nil then
			absorb(svc, cfg.manifest, "config.manifest")
		end
		if cfg.assets ~= nil then
			absorb(svc, cfg.assets, "config.assets")
		end
		game.assets = nil -- the kernel keeps config.assets here; the service takes its place
		game:service("assets", svc)
		return svc
	end,
	prestep = function(_scene: any, _dt: number, svc: any)
		pump(svc)
	end,
	snapshot = function(_game: any, svc: any): any
		local loaded, total = Methods.progress(svc)
		local cached: { string } = {}
		for _, kind in KINDS do
			for _, name in Methods.names(svc, kind) do
				if svc._entries[kind][name].loaded then
					table.insert(cached, `{kind}:{name}`)
				end
			end
		end
		return { loaded = loaded, total = total, ready = loaded == total, cached = cached }
	end,
	methods = {
		game = { loadingScene = loadingScene },
	},
})

return {
	-- assets.loadingScene(game, { next = "menu", name = "loading"?, list = …?, perStep = n?, params = …? })
	loadingScene = loadingScene,
}
