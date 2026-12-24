--!strict
-- Scenes and the scene tree.
--
-- `game:scene(name)` returns a scene *definition*: the game author adds `enter(params)`, `exit()`,
-- `step(dt)`, `hud(hud)` (and optionally `resume()`, `receive(msg)`, `layers`, `clear`) to it.
-- Each time the scene is entered, the kernel makes a fresh *instance*: a plain table that gets the
-- kernel's scene methods (registry.sceneMethods: spawn, each, …, plus feature methods), then every
-- field of the definition (its functions and fields like `layers`; the definition wins on a clash),
-- then the kernel fields: name, game, input, rng, params, ticks, plus game services.
-- No metatables (the Tern UI bundle has none).

local registry = require("./registry")
local entity = require("./entity")
local input = require("./input")
local rng = require("./rng")

export type Scene = {
	name: string,
	game: any,
	input: input.Input,
	rng: rng.Rng,
	params: any,
	ticks: number,
	spawn: (self: Scene, kind: string, fields: { [string]: any }?) -> entity.Entity,
	each: (self: Scene, query: string?) -> () -> (number?, any),
	first: (self: Scene, query: string?) -> any,
	count: (self: Scene, query: string?) -> number,
	named: (self: Scene, name: string) -> any,
	[string]: any,
}

local scene = {}

local Methods = {}

-- A new scene definition: a plain table the game author adds enter/exit/step/hud to.
function scene.define(name: string): any
	return { name = name }
end

-- A fresh instance of `def` for `game`: kernel fields, game services, feature `scene` hooks.
function scene.instantiate(game: any, def: any, params: any): any
	local inst: any = {}
	for k, fn in registry.sceneMethods do
		inst[k] = fn
	end
	for k, v in def do
		inst[k] = v
	end
	inst.name = def.name
	inst.game = game
	inst.input = game.controls
	inst.rng = game.rng
	inst.params = params
	for name, service in game.services do
		inst[name] = service
	end
	inst._list = {}
	inst._dead = 0
	for _, f in registry.hooks.scene do
		(f :: any).scene(inst, game.features[f.name])
	end
	-- Everything present now is kernel or service state, not the scene's own data (snapshot skips it).
	-- Methods are not listed: functions never reach a snapshot, and a plain value the game stores under
	-- a method's name (shadowing it on this instance) is the scene's own data.
	local hidden: { [string]: boolean } = {}
	for k, v in inst do
		if type(v) ~= "function" then
			hidden[k] = true
		end
	end
	inst._hidden = hidden
	inst.ticks = 0
	return inst
end

-- The layer names this scene draws into, in order.
function scene.layers(inst: any): { string }
	return inst.layers or inst.game.layers
end

local function defaultLayer(inst: any, names: { string }): string
	local preferred = inst.game.defaultLayer
	if preferred and table.find(names, preferred) then
		return preferred
	end
	if table.find(names, "world") then
		return "world"
	end
	return names[1]
end

-- Drops removed entities from the scene (end of every step). Runs feature `remove` hooks.
function scene.flush(inst: any)
	if inst._dead == 0 then
		return
	end
	local list = inst._list
	local n = #list
	local j = 0
	local hooks = registry.hooks.remove
	local features = inst.game.features
	for i = 1, n do
		local e = list[i]
		if e.alive then
			j += 1
			list[j] = e
		else
			for _, f in hooks do
				(f :: any).remove(e, features[f.name])
			end
			local p = e.parent
			if p ~= nil and p.alive then
				entity.unlink(e)
			end
			e.scene = nil
		end
	end
	for i = j + 1, n do
		list[i] = nil
	end
	inst._dead = 0
end

-- Creates an entity of `kind` with `fields` (see entity.luau), appends it to the scene (spawn order is
-- iteration and draw order), attaches it to `fields.parent` if given, then runs feature spawn hooks.
function Methods.spawn(self: any, kind: string, fields: { [string]: any }?): any
	if type(kind) ~= "string" then
		error(`scene:spawn needs a kind string first, got {tostring(kind)}`, 2)
	end
	local list = self._list
	if list == nil then
		error("scene:spawn must be called on an entered scene (self inside enter/step), not the definition", 2)
	end
	local game = self.game
	local e = entity.new(kind, fields)
	game._ids += 1
	e.id = game._ids
	e.scene = self
	local names = scene.layers(self)
	if e.layer == nil then
		e.layer = defaultLayer(self, names)
	elseif not table.find(names, e.layer) then
		error(`spawn {kind}: unknown layer "{tostring(e.layer)}" (layers: {table.concat(names, ", ")})`, 2)
	end
	table.insert(list, e)
	local parent = fields and fields.parent
	if parent ~= nil then
		parent:attach(e)
	end
	local given = fields or {}
	for _, f in registry.hooks.spawn do
		(f :: any).spawn(e, given, game.features[f.name])
	end
	return e
end

local function matches(e: any, query: string?): boolean
	return e.alive and (query == nil or e.kind == query or e.tags[query] == true)
end

-- Iterates live entities whose kind or tag is `query` (all with nil), in spawn order:
-- `for _, coin in self:each("coin") do … end`. Entities removed during the loop are skipped;
-- entities spawned during the loop show up in the next query.
function Methods.each(self: any, query: string?): () -> (number?, any)
	local list = self._list
	local n = #list
	local i = 0
	return function(): (number?, any)
		while i < n do
			i += 1
			local e = list[i]
			if matches(e, query) then
				return i, e
			end
		end
		return nil, nil
	end
end

-- The first live entity matching `query` (kind or tag), or nil.
function Methods.first(self: any, query: string?): any
	for _, e in self._list do
		if matches(e, query) then
			return e
		end
	end
	return nil
end

-- How many live entities match `query` (kind or tag; all with nil).
function Methods.count(self: any, query: string?): number
	local c = 0
	for _, e in self._list do
		if matches(e, query) then
			c += 1
		end
	end
	return c
end

-- The first live entity whose `name` field equals `name`, or nil.
function Methods.named(self: any, name: string): any
	for _, e in self._list do
		if e.alive and e.name == name then
			return e
		end
	end
	return nil
end

registry.define("scene", Methods)

return scene
