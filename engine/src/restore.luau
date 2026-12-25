--!strict
-- game:restore(snapshot): rebuilds a game's state from a game:snapshot(), for hot reload (a new game
-- made from new code takes over the old game's state) and for replays that start mid-game.
--
-- Scene instances are made fresh (kernel fields, services, feature `scene` hooks) and get their saved
-- fields back; `enter` does not run, a `restored(state)` callback does. Entities come back with their
-- plain fields, ids, parents, children and tags; methods are copied on again and feature `spawn` hooks
-- run with the saved fields (so features rebuild their private state). Entity references in scene and
-- entity fields are re-linked (snapshot.refs). Then RNG, tick, input, clock stats, the id counter and
-- every feature's `restore(game, data, state)` hook with snapshot.features[name].
-- Lost: functions stored in fields (closures), private `_` fields, tables shared between fields (each
-- reference becomes its own copy) and input queued but not yet applied. See docs/engine/hot-reload.md.

local registry = require("./registry")
local scene = require("./scene")
local entity = require("./entity")
local plaindata = require("./plaindata")

local restore = {}

-- Snapshot keys of an entity that the kernel rebuilds itself.
local KERNEL: { [string]: boolean } = {
	id = true,
	kind = true,
	scene = true,
	parent = true,
	children = true,
	tags = true,
	alive = true,
}

-- A removed entity that a field still refers to (removed entities are not in snapshots).
local function ghost(ghosts: { [number]: any }, id: number): any
	local g = ghosts[id]
	if g == nil then
		g = entity.new("removed", nil)
		g.id = id
		g.alive = false
		ghosts[id] = g
	end
	return g
end

-- Puts the entity back at the end of `ref` ({ "scene", index | "entity", id, key, … , key }).
local function relink(ref: { any }, stack: { any }, byId: { [number]: any }, fieldsById: { [number]: any }, ghosts: { [number]: any })
	local n = #ref
	if n < 3 then
		return
	end
	local root: any = if ref[1] == "scene" then stack[ref[2]] elseif ref[1] == "entity" then byId[ref[2]] else nil
	if root == nil then
		return
	end
	local t: any = root
	for j = 3, n - 1 do
		t = t[ref[j]]
		if type(t) ~= "table" then
			return
		end
	end
	local key = ref[n]
	local id = t[key]
	if type(id) ~= "number" then
		return
	end
	local e = byId[id] or ghost(ghosts, id)
	t[key] = e
	if n == 3 and ref[1] == "entity" then
		local fields = fieldsById[ref[2]]
		if fields then
			fields[key] = e -- spawn hooks see the entity, as at spawn time
		end
	end
end

local function rebuildEntity(inst: any, es: { [string]: any }): (any, { [string]: any })
	local fields: { [string]: any } = {}
	for k, v in es do
		if type(k) == "string" and not KERNEL[k] then
			fields[k] = plaindata.copy(v)
		end
	end
	local e: any = {}
	for k, v in fields do
		e[k] = v
	end
	for k, fn in registry.entityMethods do
		e[k] = fn
	end
	e._entity = true
	e.id = es.id
	e.kind = es.kind
	local tags: { [string]: boolean } = {}
	if type(es.tags) == "table" then
		for _, name in es.tags do
			if type(name) == "string" then
				tags[name] = true
			end
		end
	end
	e.tags = tags
	e.parent = nil
	e.children = {}
	e.alive = true
	e.scene = inst
	local names = scene.layers(inst)
	if not table.find(names, e.layer) then
		error(`game:restore: {tostring(e.kind)} #{tostring(e.id)}: unknown layer "{tostring(e.layer)}" (layers: {table.concat(names, ", ")})`, 0)
	end
	return e, fields
end

function restore.apply(game: any, snap: { [string]: any })
	-- Snapshot parts are read as `any`: type() refinements would narrow them to an unindexable `table`.
	local savedScenes: any = if type(snap) == "table" then snap.scenes else nil
	local entities: any = if type(snap) == "table" then snap.entities else nil
	if type(savedScenes) ~= "table" or type(entities) ~= "table" then
		error("game:restore needs a table from game:snapshot() (with `scenes` and `entities`)", 0)
	end
	local defs = game._defs
	local total = 0
	for _, entry in savedScenes do
		local sc: any = entry
		if type(entry) ~= "table" or defs[sc.name] == nil then
			local name = if type(entry) == "table" then tostring(sc.name) else "?"
			local known = table.clone(game._order)
			table.sort(known)
			error(`game:restore: unknown scene "{name}" (scenes: {table.concat(known, ", ")})`, 0)
		end
		total += tonumber(sc.entities) or 0
	end
	if total ~= #entities then
		error(`game:restore: the scenes count {total} entities, the snapshot lists {#entities}`, 0)
	end
	local features = game.features

	-- Discard the live stack: feature exit hooks clean up per-scene services; the scenes' own exit()
	-- does not run (the game goes on, it only changes code).
	local stack = game._stack
	while #stack > 0 do
		local inst = table.remove(stack)
		for _, f in registry.hooks.exit do
			(f :: any).exit(inst, features[f.name])
		end
	end
	game._pending = nil
	game._restart = nil

	game.tick = tonumber(snap.tick) or 0
	if snap.seed ~= nil then
		game.seed = snap.seed
	end
	if type(snap.rng) == "table" then
		game.rng:restore(snap.rng)
	else
		game.rng:seed(game.seed)
	end
	game.paused = snap.paused == true
	game.autoPaused = game.paused and snap.autoPaused == true
	if not game.focused then -- the pane has no focus now: a running snapshot waits for it
		game:setFocus(false)
	end
	game.steps, game.alpha = 0, 0
	local c = game.clock
	local sc: any = if type(snap.clock) == "table" then snap.clock else {}
	c.acc, c.alpha = 0, 0
	c.droppedMs = tonumber(sc.droppedMs) or 0
	c.droppedSteps = tonumber(sc.droppedSteps) or 0
	c.behind = tonumber(sc.behind) or 0
	game.transition = plaindata.copy(snap.transition)
	if type(snap.input) == "table" then
		game.controls:restore(snap.input)
	else
		game.controls:reset()
	end

	local byId: { [number]: any } = {}
	local fieldsById: { [number]: any } = {}
	local made: { any } = {}
	local maxId = 0
	local cursor = 0
	for _, entry in savedScenes do
		local saved: any = entry
		local inst = scene.instantiate(game, defs[saved.name], plaindata.copy(saved.params))
		table.insert(stack, inst)
		local state: any = saved.state
		if type(saved.state) == "table" then
			local hidden = inst._hidden
			for k, v in state do
				if type(k) == "string" and not hidden[k] then
					inst[k] = plaindata.copy(v)
				end
			end
		end
		for _ = 1, tonumber(saved.entities) or 0 do
			cursor += 1
			local es = entities[cursor]
			local e, fields = rebuildEntity(inst, es)
			table.insert(inst._list, e)
			byId[e.id] = e
			fieldsById[e.id] = fields
			table.insert(made, e)
			if e.id > maxId then
				maxId = e.id
			end
		end
	end
	game._ids = tonumber(snap.ids) or maxId

	-- Parents and children, in their saved order.
	for i, entry in entities do
		local es: any = entry
		local e = made[i]
		if es.parent ~= nil then
			e.parent = byId[es.parent]
		end
		local children: any = es.children
		if type(es.children) == "table" then
			for _, id in children do
				local child = byId[id]
				if child ~= nil then
					table.insert(e.children, child)
				end
			end
		end
	end

	local ghosts: { [number]: any } = {}
	local refs: any = snap.refs
	if type(snap.refs) == "table" then
		for _, ref in refs do
			if type(ref) == "table" then
				relink(ref :: any, stack, byId, fieldsById, ghosts)
			end
		end
	end

	-- Features rebuild their per-entity state from the saved fields, in spawn order.
	for _, e in made do
		local fields = fieldsById[e.id]
		fields.parent = e.parent
		for _, f in registry.hooks.spawn do
			(f :: any).spawn(e, fields, features[f.name])
		end
	end

	local data: any = if type(snap.features) == "table" then snap.features else {}
	for _, f in registry.hooks.restore do
		(f :: any).restore(game, plaindata.copy(data[f.name]), features[f.name])
	end

	for i, inst in stack do
		local restored = inst.restored
		if type(restored) == "function" then
			(restored :: any)(inst, savedScenes[i].state)
		end
	end
end

return restore
