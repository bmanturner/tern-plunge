--!strict
-- The extension registry. Features (sprites, camera, collision, audio, …) are modules that call
-- `registry.feature{…}` once when required; `plunge.luau` requires each of them (one line per feature).
-- See docs/engine/core.md for the hook contract.

export type Feature = {
	name: string,
	order: number?, -- hooks run in ascending order (default 100), ties by name
	game: ((game: any) -> any)?, -- once per game in plunge.game(); returns the feature's per-game state
	scene: ((scene: any, state: any) -> ())?, -- a scene instance was created, before its enter()
	exit: ((scene: any, state: any) -> ())?, -- a scene instance is leaving, after its exit()
	spawn: ((entity: any, fields: { [string]: any }, state: any) -> ())?, -- after the kernel's fields
	remove: ((entity: any, state: any) -> ())?, -- a removed entity is being dropped from its scene
	prestep: ((scene: any, dt: number, state: any) -> ())?, -- each step, before the scene's step
	poststep: ((scene: any, dt: number, state: any) -> ())?, -- each step, after the scene's step
	draw: ((scene: any, layers: { [string]: { any } }, state: any) -> ())?, -- append canvas items
	hud: ((scene: any, hud: any, state: any) -> ())?, -- add HUD nodes after the scene's hud()
	frame: ((game: any, frame: any, state: any) -> ())?, -- last word on the finished Frame
	receive: ((game: any, msg: any, state: any) -> ())?, -- every message given to game:receive
	snapshot: ((game: any, state: any) -> any)?, -- plain data stored at snapshot.features[name]
	restore: ((game: any, data: any, state: any) -> ())?, -- game:restore: data = snapshot.features[name]
	restart: ((game: any, state: any) -> ())?, -- game:restart: back to the start state
	methods: {
		game: { [string]: any }?,
		scene: { [string]: any }?,
		entity: { [string]: any }?,
		hud: { [string]: any }?,
	}?,
}

local HOOKS = {
	"game",
	"scene",
	"exit",
	"spawn",
	"remove",
	"prestep",
	"poststep",
	"draw",
	"hud",
	"frame",
	"receive",
	"snapshot",
	"restore",
	"restart",
}

local KNOWN: { [string]: boolean } = { name = true, order = true, methods = true }
for _, h in HOOKS do
	KNOWN[h] = true
end

local registry = {}

-- Registered features in hook order.
registry.list = {} :: { Feature }

-- hooks[hookName] = the features that define that hook, in order.
registry.hooks = {} :: { [string]: { Feature } }
for _, h in HOOKS do
	registry.hooks[h] = {}
end

-- Method tables for the kernel's objects. The kernel fills them with its own methods when its
-- modules load; features add more through `methods`. A name can be defined once.
-- There are no metatables (the Tern UI bundle has none): each game, scene instance, entity and HUD
-- builder gets these functions copied onto it as fields when it is created. So a feature must be
-- registered before the objects it extends exist; features register when `plunge.luau` requires them,
-- before any game is made, so this holds as long as nobody registers features after plunge.game().
registry.gameMethods = {} :: { [string]: any }
registry.sceneMethods = {} :: { [string]: any }
registry.entityMethods = {} :: { [string]: any }
registry.hudMethods = {} :: { [string]: any }

local byName: { [string]: Feature } = {}

local function checkFree(target: { [string]: any }, methods: { [string]: any }?, where: string, owner: string)
	if methods == nil then
		return
	end
	for k, fn in methods do
		if type(fn) ~= "function" then
			error(`feature "{owner}": methods.{where}.{k} must be a function`, 4)
		end
		if target[k] ~= nil then
			error(`feature "{owner}": {where} method "{k}" is already defined`, 4)
		end
	end
end

local function install(target: { [string]: any }, methods: { [string]: any }?, where: string, owner: string)
	checkFree(target, methods, where, owner)
	if methods == nil then
		return
	end
	for k, fn in methods do
		target[k] = fn
	end
end

-- Adds kernel methods (used by the kernel's own modules).
function registry.define(where: "game" | "scene" | "entity" | "hud", methods: { [string]: any })
	local target = if where == "game"
		then registry.gameMethods
		elseif where == "scene" then registry.sceneMethods
		elseif where == "entity" then registry.entityMethods
		else registry.hudMethods
	install(target, methods, where, "kernel")
end

local function rebuild()
	table.sort(registry.list, function(a: Feature, b: Feature): boolean
		local oa, ob = a.order or 100, b.order or 100
		if oa ~= ob then
			return oa < ob
		end
		return a.name < b.name
	end)
	for _, h in HOOKS do
		local list = registry.hooks[h]
		table.clear(list)
		for _, f in registry.list do
			if (f :: any)[h] ~= nil then
				table.insert(list, f)
			end
		end
	end
end

-- Registers a feature. Errors on a missing or duplicate name, an unknown key or a method clash.
function registry.feature(spec: Feature): Feature
	if type(spec) ~= "table" or type(spec.name) ~= "string" or spec.name == "" then
		error("plunge.feature needs a table with a non-empty `name`", 2)
	end
	local name = spec.name
	if byName[name] then
		error(`feature "{name}" is already registered`, 2)
	end
	for k, v in spec :: any do
		if not KNOWN[k] then
			error(`feature "{name}": unknown key "{tostring(k)}" (known: name, order, methods, {table.concat(HOOKS, ", ")})`, 2)
		end
		if k ~= "name" and k ~= "order" and k ~= "methods" and type(v) ~= "function" then
			error(`feature "{name}": hook "{k}" must be a function`, 2)
		end
	end
	local m = spec.methods
	if m then
		for k in m :: any do
			if k ~= "game" and k ~= "scene" and k ~= "entity" and k ~= "hud" then
				error(`feature "{name}": unknown methods table "{tostring(k)}" (game, scene, entity, hud)`, 2)
			end
		end
		checkFree(registry.gameMethods, m.game, "game", name)
		checkFree(registry.sceneMethods, m.scene, "scene", name)
		checkFree(registry.entityMethods, m.entity, "entity", name)
		checkFree(registry.hudMethods, m.hud, "hud", name)
		install(registry.gameMethods, m.game, "game", name)
		install(registry.sceneMethods, m.scene, "scene", name)
		install(registry.entityMethods, m.entity, "entity", name)
		install(registry.hudMethods, m.hud, "hud", name)
	end
	byName[name] = spec
	table.insert(registry.list, spec)
	rebuild()
	return spec
end

-- The registered feature called `name`, or nil.
function registry.get(name: string): Feature?
	return byName[name]
end

return registry
