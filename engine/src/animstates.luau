--!strict
-- Animation state machines (feature 19), on top of sprites. See docs/engine/animstates.md.
--
--   self.hero = self:spawn("hero", {
--   	states = { idle = "hero/idle", run = "hero/run", jump = "hero/jump",
--   		attack = { anim = "hero/attack", lock = true, next = "idle" } },
--   	transitions = { { from = "*", to = "jump", when = function(e) return not e.body.grounded end } },
--   })
--   hero:state("run")   hero:inState("attack")   hero.stateName   hero.stateTicks
--
-- Machines can also live in the game config, by name or entity kind (they survive game:restore with
-- their functions): plunge.game({ machines = { hero = { states = {…}, transitions = {…} } } }).
--
-- The current state is plain data on the entity (`stateName`, `stateTicks`), so snapshots include it.
-- The compiled definition lives in the private `e._states`. Entering a state plays its animation from
-- the first frame (`e:play`). A spawn with `stateTicks` (game:restore) resumes the state as saved.

local registry = require("./registry")
require("./sprite") -- e:play

type StateDef = {
	name: string,
	anim: string,
	lock: boolean, -- cannot leave until the animation has finished
	next: string?, -- the state to go to when the animation has finished
	minTicks: number, -- steps before the state may be left
	enter: any, -- (e, from: string?) -> ()
	exit: any, -- (e, to: string) -> ()
	play: { [string]: any }, -- the options passed to e:play (reused)
}

type Transition = {
	from: { [string]: boolean }?, -- nil: any state
	to: string,
	when: any, -- (e) -> boolean
	priority: number,
	force: boolean,
	index: number,
}

type Def = {
	states: { [string]: StateDef },
	transitions: { Transition }, -- highest priority first, then list order
	stateName: string?, -- the first state
}

-- Feature state: compiled config machines by name, and machines whose first state has not settled.
type State = {
	compiled: { [string]: Def },
	pending: { [any]: boolean },
}

type Machine = {
	states: { [string]: StateDef },
	transitions: { Transition },
	played: boolean, -- the initial state's animation has been played
	entered: boolean, -- the initial state's enter has run
	pending: { [any]: boolean }, -- the feature's pending set
}

local MODES: { [string]: boolean } = { loop = true, hold = true, pingpong = true }
local STATE_KEYS: { [string]: boolean } = {
	anim = true,
	lock = true,
	next = true,
	speed = true,
	mode = true,
	enter = true,
	exit = true,
	min = true,
}
local TRANSITION_KEYS: { [string]: boolean } = {
	from = true,
	to = true,
	when = true,
	priority = true,
	force = true,
}
local MACHINE_KEYS: { [string]: boolean } = { states = true, transitions = true, stateName = true }

local function who(e: any): string
	return `{tostring(e.kind)} #{tostring(e.id)}`
end

local function names(states: { [string]: StateDef }): string
	local list: { string } = {}
	for k in states do
		table.insert(list, k)
	end
	table.sort(list)
	return table.concat(list, ", ")
end

local function compileState(e: any, name: string, spec: any, rate: number): StateDef
	local where = `{who(e)}: state "{name}"`
	local s: any = spec
	if type(spec) == "string" then
		s = { anim = spec }
	elseif type(spec) ~= "table" then
		error(`{where} must be "atlas/anim" or a table, got {typeof(spec)}`, 0)
	end
	for k in s do
		if type(k) ~= "string" or not STATE_KEYS[k] then
			error(`{where}: unknown field {tostring(k)} (fields: anim, lock, next, speed, mode, enter, exit, min)`, 0)
		end
	end
	local anim, lock, nextName, speed, mode, enter, exit, min =
		s.anim, s.lock, s.next, s.speed, s.mode, s.enter, s.exit, s.min
	if type(anim) ~= "string" then
		error(`{where} needs anim = "atlas/anim" (or the animation's name in the sprite's atlas)`, 0)
	end
	if lock ~= nil and type(lock) ~= "boolean" then
		error(`{where}: lock must be true or false`, 0)
	end
	if nextName ~= nil and type(nextName) ~= "string" then
		error(`{where}: next must be a state name`, 0)
	end
	if speed ~= nil and type(speed) ~= "number" then
		error(`{where}: speed must be a number`, 0)
	end
	if mode ~= nil and not MODES[mode] then
		error(`{where}: mode must be "loop", "hold" or "pingpong", got {tostring(mode)}`, 0)
	end
	if enter ~= nil and type(enter) ~= "function" then
		error(`{where}: enter must be a function (e, from)`, 0)
	end
	if exit ~= nil and type(exit) ~= "function" then
		error(`{where}: exit must be a function (e, to)`, 0)
	end
	if min ~= nil and (type(min) ~= "number" or min < 0) then
		error(`{where}: min must be a number of seconds, 0 or more`, 0)
	end
	local waits = lock == true or nextName ~= nil
	if waits then
		-- lock and next wait for the animation to finish, so it plays once
		if mode ~= nil and mode ~= "hold" then
			error(`{where}: lock and next wait for the animation to finish, so mode must be "hold"`, 0)
		end
		mode = "hold"
	end
	local playOpts: { [string]: any } = {}
	playOpts.restart = true
	playOpts.mode = mode
	playOpts.speed = if speed ~= nil then speed else 1
	return {
		name = name,
		anim = anim,
		lock = lock == true,
		next = nextName,
		minTicks = if min ~= nil then math.max(0, math.ceil(min * rate - 1e-6)) else 0,
		enter = enter,
		exit = exit,
		play = playOpts,
	}
end

-- `resume`: a restored inline spec, whose `when` functions were not saved; those transitions are dropped.
local function compileTransitions(e: any, list: any, states: { [string]: StateDef }, resume: boolean): { Transition }
	local out: { Transition } = {}
	if list == nil then
		return out
	end
	if type(list) ~= "table" then
		error(`{who(e)}: transitions must be a list of \{ from, to, when, priority? \}`, 0)
	end
	for i, spec in list do
		local where = `{who(e)}: transitions[{tostring(i)}]`
		if type(i) ~= "number" or type(spec) ~= "table" then
			error(`{who(e)}: transitions must be a list of \{ from, to, when, priority? \}`, 0)
		end
		for k in spec do
			if type(k) ~= "string" or not TRANSITION_KEYS[k] then
				error(`{where}: unknown field {tostring(k)} (fields: from, to, when, priority, force)`, 0)
			end
		end
		local from, to, when, priority, force = spec.from, spec.to, spec.when, spec.priority, spec.force
		if type(to) ~= "string" or states[to] == nil then
			error(`{where}: to must name a state, got {tostring(to)} (states: {names(states)})`, 0)
		end
		if when == nil and resume then
			continue
		end
		if type(when) ~= "function" then
			error(`{where}: when must be a function (e) -> boolean`, 0)
		end
		if priority ~= nil and type(priority) ~= "number" then
			error(`{where}: priority must be a number`, 0)
		end
		if force ~= nil and type(force) ~= "boolean" then
			error(`{where}: force must be true or false`, 0)
		end
		local set: { [string]: boolean }? = nil
		if from ~= nil and from ~= "*" then
			local s: { [string]: boolean } = {}
			local fromList: { any } = if type(from) == "table" then from else { from }
			for _, n in fromList do
				if type(n) ~= "string" or states[n] == nil then
					error(`{where}: from must be "*", a state name or a list of them, got {tostring(n)} (states: {names(states)})`, 0)
				end
				s[n] = true
			end
			set = s
		end
		table.insert(out, {
			from = set,
			to = to,
			when = when,
			priority = if priority ~= nil then priority else 0,
			force = force == true,
			index = i,
		})
	end
	table.sort(out, function(a: Transition, b: Transition): boolean
		if a.priority ~= b.priority then
			return a.priority > b.priority
		end
		return a.index < b.index
	end)
	return out
end

local function machineOf(e: any, what: string): Machine
	local m: Machine? = e._states
	if m == nil then
		error(who(e) .. ": " .. what .. ' needs states (spawn with states = { idle = "atlas/idle", … })', 0)
	end
	return m :: Machine
end

-- Plays the initial state's animation and runs its enter, once (spawn may defer both).
local function settle(e: any, m: Machine)
	if m.played and m.entered then
		return
	end
	m.pending[e] = nil
	local def = m.states[e.stateName]
	if not m.played then
		m.played = true
		e:play(def.anim, def.play)
	end
	if not m.entered then
		m.entered = true
		local f = def.enter
		if f ~= nil then
			(f :: any)(e, nil)
		end
	end
end

-- Whether the current state may be left (its min time is up and, if locked, its animation finished).
local function canLeave(e: any, def: StateDef): boolean
	if e.stateTicks < def.minTicks then
		return false
	end
	if def.lock then
		local s = e.sprite
		return s ~= nil and s.finished == true
	end
	return true
end

-- Leaves the current state for `to`: exit, then the fields, the animation, then enter.
local function switch(e: any, m: Machine, to: string)
	local from: string = e.stateName
	local old = m.states[from]
	local f = old.exit
	if f ~= nil then
		(f :: any)(e, to)
	end
	local def = m.states[to]
	e.stateName = to
	e.stateTicks = 0
	e:play(def.anim, def.play)
	local g = def.enter
	if g ~= nil then
		(g :: any)(e, from)
	end
end

-- e:state(name, { restart?, force? }) -> boolean: enters state `name`. The current state again changes
-- nothing (unless restart = true). A locked state or one whose min time is not up is not left (unless
-- force = true). Returns whether the entity is in `name` afterwards.
local function state(self: any, name: string, opts: { [string]: any }?): boolean
	local m = machineOf(self, "state")
	if type(name) ~= "string" or m.states[name] == nil then
		error(`{who(self)}: no state {tostring(name)} (states: {names(m.states)})`, 0)
	end
	settle(self, m)
	local restart = opts ~= nil and opts.restart == true
	local force = opts ~= nil and opts.force == true
	if self.stateName == name and not restart then
		return true
	end
	if not force and not canLeave(self, m.states[self.stateName]) then
		return self.stateName == name
	end
	switch(self, m, name)
	return true
end

-- e:inState(name) -> boolean
local function inState(self: any, name: string): boolean
	machineOf(self, "inState")
	return self.stateName == name
end

-- One step of one machine: transitions (highest priority first), else `next` once the animation has
-- finished; then the step counts.
local function advance(e: any, m: Machine)
	settle(e, m)
	local current: string = e.stateName
	local def = m.states[current]
	local free = canLeave(e, def)
	local moved = false
	local list = m.transitions
	for i = 1, #list do
		local tr = list[i]
		local from = tr.from
		if tr.to ~= current and (free or tr.force) and (from == nil or from[current] == true) then
			if tr.when(e) then
				switch(e, m, tr.to)
				moved = true
				break
			end
		end
	end
	local nextName = def.next
	if not moved and nextName ~= nil and free and e.stateName == current then
		local s = e.sprite
		if s ~= nil and s.finished == true then
			switch(e, m, nextName)
		end
	end
	e.stateTicks += 1
end

-- Compiles inline `states` (+ `transitions`) from spawn fields.
local function compileInline(e: any, spec: any, transitions: any, rate: number, resume: boolean): Def
	if type(spec) ~= "table" then
		error(who(e) .. ': states must map state names to "atlas/anim" or { anim = …, … }, or name a machine', 0)
	end
	local states: { [string]: StateDef } = {}
	for k, v in spec do
		if type(k) ~= "string" then
			error(`{who(e)}: state names must be strings, got {tostring(k)}`, 0)
		end
		states[k] = compileState(e, k, v, rate)
	end
	if next(states) == nil then
		error(`{who(e)}: states is empty`, 0)
	end
	for _, def in states do
		local n = def.next
		if n ~= nil and states[n] == nil then
			error(`{who(e)}: state "{def.name}" next = "{n}" is not a state (states: {names(states)})`, 0)
		end
	end
	return { states = states, transitions = compileTransitions(e, transitions, states, resume), stateName = nil }
end

-- The config machine `name` (game.config.machines), compiled once per game.
local function machineDef(e: any, st: State, machines: any, name: string, rate: number): Def
	local cached = st.compiled[name]
	if cached ~= nil then
		return cached
	end
	local spec = if type(machines) == "table" then machines[name] else nil
	if type(spec) ~= "table" then
		error(`{who(e)}: no machine "{name}" in the game config's machines`, 0)
	end
	for k in spec do
		if type(k) ~= "string" or not MACHINE_KEYS[k] then
			error(`{who(e)}: machine "{name}": unknown field {tostring(k)} (fields: states, transitions, stateName)`, 0)
		end
	end
	local def = compileInline(e, spec.states, spec.transitions, rate, false)
	local first = spec.stateName
	if first ~= nil and (type(first) ~= "string" or def.states[first] == nil) then
		error(`{who(e)}: machine "{name}": stateName {tostring(first)} is not a state (states: {names(def.states)})`, 0)
	end
	def.stateName = first
	st.compiled[name] = def
	return def
end

registry.feature({
	name = "animstates",
	order = 28,
	game = function(_game: any): any
		local st: State = { compiled = {}, pending = {} }
		return st
	end,
	spawn = function(e: any, fields: { [string]: any }, st: State)
		local spec = fields.states
		local game = e.scene.game
		local machines = game.config.machines
		local rate: number = game.rate
		-- saved fields from game:restore carry stateTicks: resume the state as it was
		local resume = fields.stateTicks ~= nil
		local def: Def
		if type(spec) == "string" then
			if fields.transitions ~= nil then
				error(`{who(e)}: transitions belong in machine "{spec}", not in the spawn fields`, 0)
			end
			def = machineDef(e, st, machines, spec, rate)
		elseif spec ~= nil then
			def = compileInline(e, spec, fields.transitions, rate, resume)
		elseif type(machines) == "table" and machines[e.kind] ~= nil then
			if fields.transitions ~= nil then
				error(`{who(e)}: transitions belong in machine "{e.kind}", not in the spawn fields`, 0)
			end
			def = machineDef(e, st, machines, e.kind, rate)
		else
			if fields.transitions ~= nil then
				error(who(e) .. ": transitions need states = { … }", 0)
			end
			return
		end
		local states = def.states
		local initial: any = fields.stateName
		if initial == nil then
			initial = def.stateName
		end
		if initial == nil then
			if states.idle == nil then
				error(`{who(e)}: give the first state with stateName = … (states: {names(states)})`, 0)
			end
			initial = "idle"
		elseif type(initial) ~= "string" or states[initial] == nil then
			error(`{who(e)}: stateName {tostring(initial)} is not a state (states: {names(states)})`, 0)
		end
		local m: Machine = {
			states = states,
			transitions = def.transitions,
			played = resume,
			entered = resume,
			pending = st.pending,
		}
		e._states = m
		e.stateName = initial
		if resume then
			local ticks = fields.stateTicks
			if type(ticks) ~= "number" then
				error(`{who(e)}: stateTicks must be a number, got {tostring(ticks)}`, 0)
			end
			e.stateTicks = ticks
			return
		end
		e.stateTicks = 0
		st.pending[e] = true
		if fields.sprite == nil then
			-- no sprite spawn field: the animation gives the entity its sprite now. With one, the sprite
			-- feature (order 30) sets it up after this hook, so the animation waits for the first step.
			m.played = true
			local first = states[initial]
			e:play(first.anim, first.play)
		end
	end,
	remove = function(e: any, st: State)
		st.pending[e] = nil
	end,
	exit = function(scene: any, st: State)
		local pending = st.pending
		for e in pending do
			if e.scene == scene then
				pending[e] = nil
			end
		end
	end,
	restart = function(_game: any, st: State)
		table.clear(st.pending)
	end,
	-- Machines spawned between steps whose first state has not settled yet (plain ids, by id).
	snapshot = function(_game: any, st: State): any
		local list: { any } = {}
		for e in st.pending do
			if e.alive then
				table.insert(list, { id = e.id, played = e._states.played })
			end
		end
		if #list == 0 then
			return nil
		end
		table.sort(list, function(a: any, b: any): boolean
			return a.id < b.id
		end)
		return { unsettled = list }
	end,
	-- Spawn hooks resumed every machine as settled; put the unsettled ones back.
	restore = function(game: any, data: any, st: State)
		table.clear(st.pending)
		if type(data) ~= "table" or type(data.unsettled) ~= "table" then
			return
		end
		local want: { [number]: boolean } = {}
		for _, item in data.unsettled do
			if type(item) == "table" and type(item.id) == "number" then
				want[item.id] = item.played == true
			end
		end
		for _, inst in game._stack do
			for _, e in inst._list do
				local m: Machine? = e._states
				local played = want[e.id]
				if m ~= nil and played ~= nil then
					m.played = played
					m.entered = false
					st.pending[e] = true
				end
			end
		end
	end,
	poststep = function(scene: any, _dt: number, _st: State)
		local list = scene._list
		for i = 1, #list do
			local e = list[i]
			local m: Machine? = e._states
			if m ~= nil and e.alive then
				advance(e, m)
			end
		end
	end,
	methods = {
		entity = {
			state = state,
			inState = inState,
		},
	},
})

return {}
