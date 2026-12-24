--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/assets")
require("../src/sprite")
require("../src/animstates")

-- A 64×40 sheet of 8×8 tiles (grid 1..24). At 60 steps/s: run loops, jump holds (finished after 12
-- steps), attack loops in the atlas (a locked state plays it once: finished after 9 steps).
local function heroAtlas(): any
	return {
		format = "plunge-atlas",
		version = 1,
		image = "sheet",
		imageWidth = 64,
		imageHeight = 40,
		tileWidth = 8,
		tileHeight = 8,
		spacing = 1,
		margin = 2,
		columns = 6,
		count = 24,
		animations = {
			idle = { frames = { 1 }, fps = 1 },
			run = { frames = { 2, 3, 4 }, fps = 8 },
			jump = { frames = { 5, 6 }, fps = 10, loop = false },
			attack = { frames = { 7, 8, 9 }, fps = 20 },
		},
	}
end

local function newGame(): any
	local game = plunge.game()
	game.assets:add("atlas", "hero", heroAtlas())
	return game
end

-- A game entered into an empty scene (one step run).
local function start(): (any, any)
	local game = newGame()
	game:scene("level")
	local run = plunge.headless(game)
	run:steps(1)
	return run, run:scene()
end

local function snapOf(run: any, id: number): any
	for _, e in run:snapshot().entities do
		if e.id == id then
			return e
		end
	end
	return nil
end

t.test("sketch usage: hero:state each step plays each animation once", function()
	local game = newGame()
	local level: any = game:scene("level")
	function level.enter(self: any)
		self.want = "idle"
		self.hero = self:spawn("hero", {
			x = 40,
			y = 120,
			states = { idle = "hero/idle", run = "hero/run", jump = "hero/jump" },
		})
	end
	function level.step(self: any, _dt: number)
		self.hero:state(self.want)
	end
	local run = plunge.headless(game)
	run:steps(1)
	local sc = run:scene()
	local hero = sc.hero
	t.eq(hero.sprite.anim, "idle")
	t.eq(hero.stateName, "idle")
	t.eq(hero.stateTicks, 1)
	local plays: { string } = {}
	local play = hero.play
	hero.play = function(self: any, name: string, opts: any): any
		table.insert(plays, name)
		return play(self, name, opts)
	end
	run:steps(3)
	t.eq(plays, {}, "the same state again plays nothing")
	t.eq(hero.stateTicks, 4)
	sc.want = "run"
	run:steps(5)
	t.eq(plays, { "hero/run" })
	t.eq(hero.sprite.anim, "run")
	t.eq(hero.sprite.ticks, 5, "not restarted each step")
	t.eq(hero.stateName, "run")
	t.eq(hero.stateTicks, 5)
	t.truthy(hero:inState("run"))
	t.eq(hero:inState("idle"), false)
	sc.want = "jump"
	run:steps(3)
	sc.want = "idle"
	run:steps(2)
	t.eq(plays, { "hero/run", "hero/jump", "hero/idle" })
	t.eq(hero.sprite.anim, "idle")
	local snap = snapOf(run, hero.id)
	t.eq(snap.stateName, "idle")
	t.eq(snap.stateTicks, 2)
	t.eq(snap.states, { idle = "hero/idle", run = "hero/run", jump = "hero/jump" })
end)

t.test("lock holds the state until the animation finishes, then next (transitions first)", function()
	local run, sc = start()
	local function spawn(moving: boolean): any
		return sc:spawn("hero", {
			moving = moving,
			states = {
				idle = "hero/idle",
				run = "hero/run",
				hurt = "hero/jump",
				attack = { anim = "hero/attack", lock = true, next = "idle" },
			},
			transitions = {
				{ from = "attack", to = "run", when = function(e: any): boolean
					return e.moving
				end },
			},
		})
	end
	local a, b = spawn(false), spawn(true)
	t.eq(a:state("attack"), true)
	t.eq(b:state("attack"), true)
	t.eq(a.sprite.mode, "hold", "a locked state plays its looping animation once")
	t.eq(a:state("run"), false, "locked")
	run:steps(8)
	t.eq(a.stateName, "attack")
	t.eq(b.stateName, "attack", "the transition waits for the lock too")
	t.eq(a.sprite.finished, false)
	t.eq(a:state("run"), false)
	run:steps(1)
	t.eq(a.sprite.finished, true)
	t.eq(a.stateName, "attack")
	t.eq(a.stateTicks, 9)
	run:steps(1)
	t.eq(a.stateName, "idle", "next once finished")
	t.eq(a.sprite.anim, "idle")
	t.eq(a.stateTicks, 1)
	t.eq(b.stateName, "run", "a transition wins over next")
	-- force leaves a locked state
	t.eq(a:state("attack"), true)
	t.eq(a:state("hurt"), false)
	t.eq(a:state("hurt", { force = true }), true)
	t.eq(a.stateName, "hurt")
	t.eq(a.sprite.anim, "jump")
end)

t.test("min: seconds before the state can be left", function()
	local run, sc = start()
	local hero = sc:spawn("hero", {
		states = { idle = "hero/idle", run = { anim = "hero/run", min = 0.1 } },
	})
	hero:state("run")
	run:steps(5)
	t.eq(hero.stateTicks, 5)
	t.eq(hero:state("idle"), false)
	t.eq(hero.stateName, "run")
	run:steps(1)
	t.eq(hero:state("idle"), true)
	t.eq(hero.stateName, "idle")
	t.eq(hero:state("run"), true, "idle has no min")
end)

t.test("transitions: highest priority first, then list order; from filters", function()
	local run, sc = start()
	local log: { string } = {}
	local function cond(name: string, field: string): (any) -> boolean
		return function(e: any): boolean
			table.insert(log, name)
			return e[field] == true
		end
	end
	local hero = sc:spawn("hero", {
		states = { idle = "hero/idle", run = "hero/run", jump = "hero/jump", hurt = "hero/attack" },
		transitions = {
			{ from = "idle", to = "run", when = cond("run", "moving") },
			{ from = "*", to = "jump", when = cond("jump", "air"), priority = 10 },
			{ from = { "run", "jump" }, to = "idle", when = cond("idle", "still") },
			{ to = "hurt", when = cond("hurt", "hit"), priority = 5 },
			{ from = "*", to = "jump", when = cond("jump5", "hit2"), priority = 5 },
		},
	})
	run:steps(1)
	t.eq(log, { "jump", "hurt", "jump5", "run" }, "in idle: the idle transition does not apply")
	t.eq(hero.stateName, "idle")
	hero.moving = true
	hero.air = true
	table.clear(log)
	run:steps(1)
	t.eq(log, { "jump" })
	t.eq(hero.stateName, "jump", "priority 10 beats the run transition")
	hero.air = false
	table.clear(log)
	run:steps(1)
	t.eq(log, { "hurt", "idle" })
	t.eq(hero.stateName, "jump", "run only applies from idle")
	hero.moving = false
	hero.still = true
	run:steps(1)
	t.eq(hero.stateName, "idle")
	hero.still = false
	hero.moving = true
	run:steps(1)
	t.eq(hero.stateName, "run")
	hero.hit = true
	hero.hit2 = true
	run:steps(1)
	t.eq(hero.stateName, "hurt", "equal priorities go in list order")
	t.eq(hero.sprite.anim, "attack")
end)

t.test("enter and exit order", function()
	local run, sc = start()
	local log: { string } = {}
	local function def(name: string): any
		return {
			anim = "hero/" .. name,
			enter = function(e: any, from: string?)
				table.insert(log, `enter {name} from {tostring(from)} ({e.stateName}, {e.sprite.anim})`)
			end,
			exit = function(e: any, to: string)
				table.insert(log, `exit {name} to {to} ({e.stateName}, {e.sprite.anim})`)
			end,
		}
	end
	local hero = sc:spawn("hero", { states = { idle = def("idle"), run = def("run") } })
	t.eq(log, {}, "the first state's enter runs at the first step")
	run:steps(1)
	t.eq(log, { "enter idle from nil (idle, idle)" })
	hero:state("run")
	hero:state("run")
	t.eq(log, {
		"enter idle from nil (idle, idle)",
		"exit idle to run (idle, idle)",
		"enter run from idle (run, run)",
	})
	table.clear(log)
	hero:state("run", { restart = true })
	t.eq(log, { "exit run to run (run, run)", "enter run from run (run, run)" })
end)

t.test("hold animations: finished stays until the state is entered again", function()
	local run, sc = start()
	local hero = sc:spawn("hero", { states = { idle = "hero/idle", jump = "hero/jump" } })
	hero:state("jump")
	run:steps(11)
	t.eq(hero.sprite.finished, false)
	run:steps(1)
	t.eq(hero.sprite.finished, true)
	t.eq(hero.sprite.index, 2)
	run:steps(5)
	t.eq(hero.stateName, "jump", "no next: the state stays on the last frame")
	t.eq(hero:state("jump"), true)
	t.eq(hero.sprite.finished, true, "the same state again does not restart")
	hero:state("jump", { restart = true })
	t.eq(hero.sprite.finished, false)
	t.eq(hero.sprite.index, 1)
	t.eq(hero.stateTicks, 0)
	run:steps(12)
	t.eq(hero.sprite.finished, true)
	hero:state("idle")
	hero:state("jump")
	t.eq(hero.sprite.finished, false, "entering again plays from the start")
	t.eq(hero.sprite.ticks, 0)
end)

t.test("speed and sprite spawn fields", function()
	local run, sc = start()
	local hero = sc:spawn("hero", {
		sprite = { atlas = "hero", anim = "run", flipX = true },
		states = { idle = "hero/idle", dash = { anim = "run", speed = 1.5 } },
		stateName = "dash",
	})
	t.eq(hero.stateName, "dash")
	t.eq(hero.sprite.speed, 1)
	run:steps(2)
	t.eq(hero.sprite.anim, "run")
	t.eq(hero.sprite.speed, 1.5)
	t.eq(hero.sprite.ticks, 3)
	t.eq(hero.sprite.flipX, true)
	hero:state("idle")
	t.eq(hero.sprite.speed, 1, "states without speed play at 1")
end)

t.test("errors name the states", function()
	local _run, sc = start()
	t.errors(function()
		sc:spawn("hero", { states = { run = "hero/run" } })
	end, "stateName")
	t.errors(function()
		sc:spawn("hero", { states = { run = "hero/run" }, stateName = "fly" })
	end, "stateName fly is not a state (states: run)")
	t.errors(function()
		sc:spawn("hero", { states = { idle = { anim = "hero/idle", locked = true } } })
	end, "unknown field locked")
	t.errors(function()
		sc:spawn("hero", { states = { idle = "hero/idle", a = { anim = "hero/attack", next = "nope" } } })
	end, `next = "nope" is not a state`)
	t.errors(function()
		sc:spawn("hero", { states = { idle = { anim = "hero/attack", lock = true, mode = "loop" } } })
	end, `mode must be "hold"`)
	t.errors(function()
		sc:spawn("hero", {
			states = { idle = "hero/idle" },
			transitions = { { to = "run", when = function(_e: any): boolean
				return true
			end } },
		})
	end, "to must name a state")
	t.errors(function()
		sc:spawn("hero", { transitions = {} })
	end, "transitions need states")
	local hero = sc:spawn("hero", { states = { idle = "hero/idle", run = "hero/run" } })
	t.errors(function()
		hero:state("fly")
	end, "no state fly (states: idle, run)")
	local plain = sc:spawn("rock", {})
	t.errors(function()
		plain:state("idle")
	end, "needs states")
	t.errors(function()
		sc:spawn("hero", { states = "nope" })
	end, 'no machine "nope"')
end)

-- A game whose hero machine lives in the config (functions survive restore), plus an inline machine.
local function machineGame(): any
	local game = plunge.game({
		machines = {
			hero = {
				states = {
					idle = { anim = "hero/idle", enter = function(e: any)
						e.enters += 1
					end },
					run = { anim = "hero/run", min = 0.05 },
					attack = { anim = "hero/attack", lock = true, next = "idle" },
				},
				transitions = {
					{ from = "idle", to = "run", when = function(e: any): boolean
						return e.moving
					end },
					{ from = "run", to = "idle", when = function(e: any): boolean
						return not e.moving
					end },
				},
			},
		},
	})
	game.assets:add("atlas", "hero", heroAtlas())
	local level: any = game:scene("level")
	function level.enter(self: any)
		self.hero = self:spawn("hero", { x = 10, y = 10, enters = 0 })
		self.bat = self:spawn("bat", {
			states = { idle = "hero/idle", jump = { anim = "hero/jump", next = "idle" } },
			stateName = "jump",
		})
	end
	function level.step(self: any, _dt: number)
		local hero = self.hero
		if self.game.tick % 20 == 5 then
			hero:state("attack")
		end
		hero.moving = self.game.tick % 30 > 15
	end
	return game
end

local function core(snap: any): any
	return { tick = snap.tick, entities = snap.entities, animstates = snap.features.animstates }
end

t.test("machines by entity kind from the config", function()
	local run = plunge.headless(machineGame())
	run:steps(1)
	local hero = run:scene().hero
	t.eq(hero.stateName, "idle")
	t.eq(hero.enters, 1)
	run:steps(17)
	t.eq(hero.stateName, "run")
end)

t.test("restore: state, ticks, lock and unsettled machines round-trip; stepping stays identical", function()
	local a = machineGame()
	local runA = plunge.headless(a)
	runA:steps(8) -- the hero attacks at tick 5: locked now
	local late = runA:scene():spawn("hero", { x = 5, y = 5, enters = 0, sprite = { atlas = "hero", anim = "run" } })
	t.eq(runA:scene().hero.stateName, "attack")
	local snap = a:snapshot()
	t.eq(snap.features.animstates, { unsettled = { { id = late.id, played = false } } })
	local b = machineGame()
	b:restore(snap)
	t.eq(core(b:snapshot()), core(snap))
	local hero = b._stack[1].hero
	t.eq(hero.stateName, "attack")
	t.eq(hero:state("run"), false, "still locked after restore")
	local runB = plunge.headless(b)
	runA:steps(1)
	runB:steps(1)
	t.eq(core(b:snapshot()), core(a:snapshot()))
	runA:steps(70)
	runB:steps(70)
	t.eq(core(b:snapshot()), core(a:snapshot()))
	t.eq(hero.enters, a._stack[1].hero.enters)
end)

t.test("restore of inline machines: plain parts come back, functions do not", function()
	local _run, sc = start()
	local game = sc.game
	sc:spawn("bat", {
		states = { idle = { anim = "hero/idle", min = 0.5 }, run = "hero/run" },
		transitions = { { to = "run", when = function(_e: any): boolean
			return true
		end } },
	})
	local snap = game:snapshot()
	local b = newGame()
	b:scene("level")
	b:restore(snap)
	local bat = b._stack[1]._list[1]
	t.eq(bat.stateName, "idle")
	t.eq(bat:state("run"), false, "min survives")
	t.eq(#bat._states.transitions, 0, "when functions are not in snapshots")
end)

t.done()
