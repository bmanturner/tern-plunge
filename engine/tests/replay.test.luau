--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local replay = require("../src/replay")
local plaindata = require("../src/plaindata")
t.guard(replay)
t.guard(plaindata)

-- Counts restart hook calls (registered before any game exists).
plunge.feature({
	name = "restartprobe",
	game = function(_game: any): any
		return { restarts = 0 }
	end,
	restart = function(_game: any, state: any)
		state.restarts += 1
	end,
})

-- A small game: movement, seeded randomness, tweens, pointer shots, a host message.
local function makeGame(): any
	local game = plunge.game({
		seed = 1,
		actions = {
			left = { "ArrowLeft" },
			right = { "ArrowRight" },
			jump = { " " },
			fire = { "pointer:primary" },
		},
	})
	local level = game:scene("level")
	function level.enter(self: any)
		self.hero = self:spawn("hero", { x = 100, y = 90, rect = { w = 8, h = 8 } })
		self.score = 0
	end
	function level.step(self: any, dt: number)
		local hero = self.hero
		hero.x += self.input:axis("left", "right") * 60 * dt
		if self.input:pressed("jump") then
			self.tweens:to(hero, 0.25, { y = 60 }, { ease = "outQuad", yoyo = true })
		end
		if self.input:pressed("fire") then
			local p = self.input.pointer
			self:spawn("shot", { x = p.x, y = p.y, vx = self.rng:float(-30, 30) })
		end
		for _, s in self:each("shot") do
			s.x += s.vx * dt
			if s.x < 0 or s.x > 320 then
				s:remove()
			end
		end
		if self.ticks % 20 == 0 then
			self:spawn("coin", { x = self.rng:int(0, 320), y = self.rng:int(0, 180) })
		end
		self.score += self.rng:int(1, 3)
	end
	function level.receive(self: any, msg: any)
		if msg.kind == "loaded" then
			self.best = msg.data
		end
	end
	return game
end

local function play(run: any, withPad: boolean)
	run:press("right"):steps(30):tap("jump"):steps(10)
	run:pointer(50, 60, true):steps(1):pointer(50, 60, false):steps(5)
	run:receive({ kind = "loaded", slot = "s", data = { best = 3 } })
	if withPad then
		run:receive({ kind = "pad", pad = 1, button = "a", down = true })
	end
	run:release("right"):press("left"):steps(40)
end

local STEPS = 30 + 1 + 10 + 1 + 5 + 40

t.test("a replay on a fresh game reproduces the run: same final snapshot, every checkpoint equal", function()
	local game = makeGame()
	local run = plunge.headless(game, { seed = 7 })
	local rec = replay.record(game, { every = 10 })
	play(run, true)
	local final = game:snapshot()
	local data = rec:data()
	rec:stop()
	t.eq(data.format, "plunge-replay")
	t.eq(data.seed, 7)
	t.eq(data.steps, STEPS)
	t.eq(#data.hashes, 8)
	t.truthy(data.hashes[1] ~= data.hashes[2], "checkpoints differ as the state moves")
	t.eq(data.final, replay.stateHash(game))
	-- plain, JSON-safe data
	t.eq(plaindata.copy(data), data)
	t.truthy(#plaindata.json(data) > 0)

	local other = makeGame()
	local r = replay.replay(other, data)
	local result = r:verify()
	t.eq(result.ok, true, `diverged: {plaindata.json(result)}`)
	t.eq(result.steps, STEPS)
	t.eq(r.done, true)
	t.eq(other:snapshot(), final)
	t.eq(replay.stateHash(other), data.final)
end)

t.test("replaying on the same game restarts it and matches", function()
	local game = makeGame()
	local run = plunge.headless(game)
	local rec = game:record({ every = 1 })
	play(run, false)
	local final = game:snapshot()
	local data = rec:stop():data()
	t.eq(#data.hashes, STEPS)
	local r = replay.replay(game, data)
	t.eq(game.tick, 0)
	r:steps(10)
	t.eq(r.played, 10)
	t.eq(game.tick, 10)
	local result = r:verify()
	t.eq(result.ok, true, `diverged: {plaindata.json(result)}`)
	t.eq(game:snapshot(), final)
end)

t.test("a different seed is reported at the first divergent step", function()
	local game = makeGame()
	local run = plunge.headless(game, { seed = 7 })
	local rec = replay.record(game, { every = 1 })
	play(run, false)
	local data = rec:stop():data()
	data.seed = 8
	local result = replay.replay(makeGame(), data):verify()
	t.eq(result.ok, false)
	t.eq(result.step, 1)
	t.eq(result.tick, 1)
	t.eq(result.expected, data.hashes[1])
	t.truthy(result.got ~= result.expected)
	t.eq(result.steps, STEPS)
end)

t.test("a dropped input event is reported at the step it would have applied in", function()
	local game = makeGame()
	local run = plunge.headless(game, { seed = 7 })
	local rec = replay.record(game, { every = 1 })
	play(run, false)
	local data = rec:stop():data()
	local found: number? = nil
	for i, ev in data.events do
		if ev.input and ev.input.type == "keydown" and ev.input.key == " " then
			found = i
			break
		end
	end
	t.truthy(found, "the jump press is recorded")
	local i = found :: number
	t.eq(data.events[i].t, 30)
	table.remove(data.events, i)
	local result = replay.replay(makeGame(), data):verify()
	t.eq(result.ok, false)
	t.eq(result.step, 31)
	t.eq(result.tick, 31)
end)

t.test("while replaying, outside input and messages are ignored; afterwards the game is live", function()
	local game = makeGame()
	local run = plunge.headless(game)
	local rec = replay.record(game, { every = 5 })
	run:press("right"):steps(10)
	local data = rec:stop():data()
	local r = replay.replay(game, data)
	run:press("left"):steps(3)
	run:receive({ kind = "loaded", slot = "s", data = 1 })
	t.eq(game:current().best, nil)
	t.eq(game.controls:held("left"), false)
	t.eq(r:verify().ok, true)
	t.eq(game._tap, nil)
	run:press("left"):steps(1)
	t.eq(game.controls:held("left"), true)
end)

t.test("recording from here restores the start snapshot on replay", function()
	local game = makeGame()
	local run = plunge.headless(game, { seed = 5 })
	-- The release is queued but not applied yet: the recording carries it as an event at t = 0.
	run:press("right"):steps(26):release("right")
	local rec = replay.record(game, { every = 4, from = "here" })
	run:press("left"):steps(12):pointer(10, 20, true):steps(2)
	local final = game:snapshot()
	local data = rec:stop():data()
	t.eq(data.start.tick, 26)
	local other = makeGame()
	local result = replay.replay(other, data):verify()
	t.eq(result.steps, 14)
	-- Kernel state and the tweens match exactly. (Features without a `restore` hook, e.g. a per-scene
	-- RNG forked when the scene was entered, make the full hash differ: see docs/engine/hot-reload.md.)
	local got = other:snapshot()
	for _, k in { "tick", "seed", "rng", "stack", "scenes", "entities", "refs", "ids", "input", "state" } do
		t.eq(got[k], final[k], k)
	end
	t.eq(got.features.tweens, final.features.tweens)
end)

-- Compares kernel state and tweens (full hashes also cover features that may lack `restore` hooks).
local function sameCore(got: any, want: any)
	for _, k in { "tick", "seed", "rng", "stack", "scenes", "entities", "refs", "ids", "input", "state" } do
		t.eq(got[k], want[k], k)
	end
	t.eq(got.features.tweens, want.features.tweens)
end

t.test("a scene can start a replay from its step: it begins at the end of that step", function()
	local game = makeGame()
	local run = plunge.headless(game, { seed = 7 })
	local rec = replay.record(game, { every = 1 })
	play(run, false)
	local final = game:snapshot()
	local data = rec:stop():data()

	local other = makeGame()
	local level = other:scene("level")
	local step = level.step
	local started: any = nil
	local tickThen = -1
	function level.step(self: any, dt: number)
		step(self, dt)
		if started == nil and self.ticks == 4 then
			started = replay.replay(self.game, data)
			tickThen = self.game.tick
			t.eq(started.pending, true)
		end
	end
	local otherRun = plunge.headless(other, { seed = 3 })
	otherRun:press("left"):steps(5)
	t.eq(tickThen, 4)
	t.truthy(started ~= nil, "replay asked for")
	t.eq(started.pending, false)
	t.eq(other.tick, 0) -- restarted at the end of that step
	t.eq(other.seed, 7)
	local result = started:verify()
	t.eq(result.ok, true, `diverged: {plaindata.json(result)}`)
	t.eq(other:snapshot(), final)
	-- record and replay asked for inside a step also refuse a second one before they start
	t.errors(function()
		local g = makeGame()
		local l = g:scene("level")
		function l.step(self: any, _dt: number)
			replay.replay(self.game, data)
			replay.replay(self.game, data)
		end
		g:step()
	end, "already recording")
end)

t.test("a recording started in enter keeps the input applied in that step (a key held across the switch)", function()
	local function makeTitled(): (any, { any })
		local game = makeGame()
		local holder: { any } = {}
		local title = game:scene("title")
		function title.step(self: any, _dt: number)
			if self.input:pressed("jump") then
				self.game:go("level")
			end
		end
		game.config.start = "title"
		local level = game:scene("level")
		local enter = level.enter
		function level.enter(self: any)
			enter(self)
			if self.game.recordOnEnter then
				holder[1] = replay.record(self.game, { every = 1, from = "here" })
			end
		end
		return game, holder
	end
	local game, holder = makeTitled()
	game.recordOnEnter = true
	local run = plunge.headless(game, { seed = 11 })
	run:steps(2):tap("jump")
	run:press("right") -- queued before the step that enters the level
	run:steps(1)
	local rec = holder[1]
	t.truthy(rec ~= nil, "recording asked for in enter")
	t.eq(rec.pending, false)
	t.eq(game:current().name, "level")
	t.eq(game.controls:held("right"), true)
	run:steps(20):release("right"):press("left"):steps(10)
	local final = game:snapshot()
	local data = rec:stop():data()
	t.eq(data.start.input.held, { "right" })
	t.eq(data.steps, 30)

	local other = makeTitled()
	local result = replay.replay(other, data):verify()
	t.eq(result.steps, 30)
	sameCore(other:snapshot(), final)
end)

t.test("one recording or replay at a time; bad data is refused", function()
	local game = makeGame()
	local rec = replay.record(game)
	t.errors(function()
		replay.record(game)
	end, "already recording")
	t.errors(function()
		replay.replay(game, rec:data())
	end, "already recording")
	rec:stop()
	t.errors(function()
		replay.replay(game, { format = "nope" })
	end, "plunge-replay")
	t.errors(function()
		replay.record(game, { every = 1.5 })
	end, "whole number")
	local data = replay.record(game):stop():data()
	data.rate = 30
	t.errors(function()
		replay.replay(game, data)
	end, "steps/s")
end)

t.test("restart: back to the start state, hooks run, deferred inside a step", function()
	local game = makeGame()
	local run = plunge.headless(game, { seed = 3 })
	local exits = 0
	local level = game:scene("level")
	function level.exit(_self: any)
		exits += 1
	end
	-- From inside a step a restart happens at the step's end.
	local inStep = false
	local step = level.step
	function level.step(self: any, dt: number)
		if inStep and self.ticks == 2 then
			self.game:restart()
		end
		step(self, dt)
	end
	run:press("right"):pointer(5, 6, true):steps(25)
	game:pause()
	local before = game.features.restartprobe.restarts
	game:restart(9)
	t.eq(game.features.restartprobe.restarts, before + 1)
	t.eq(exits, 1)
	t.eq(game.tick, 0)
	t.eq(game.paused, false)
	t.eq(game.seed, 9)
	t.eq(game:current(), nil)
	t.eq(game.rng:state(), plunge.rng.new(9):state())
	t.eq(game.controls:snapshot(), { held = {}, down = {}, pointer = { x = 0, y = 0 }, axes = {} })
	run:steps(1)
	t.eq(game:current().name, "level")
	t.eq(game:current().hero.id, 1)
	t.eq(game.tick, 1)

	inStep = true
	run:steps(2)
	t.eq(game.tick, 0)
	t.eq(game:current(), nil)
	t.eq(game.seed, 9)
	t.errors(function()
		game:restart({} :: any)
	end, "seed")
end)

t.test("plunge.hash and canonical JSON are deterministic and exact", function()
	t.eq(plaindata.json({ b = 1, a = { 1, 2.5, "x" }, c = {} }), '{"a":[1,2.5,"x"],"b":1,"c":[]}')
	t.eq(plaindata.json({ [2] = true, [1] = false, [5] = "y" }), '{"1":false,"2":true,"5":"y"}')
	t.eq(plaindata.json({ 0.1, 1 / 3, -0, 2 ^ 53, 1e21, -7 }), "[0.1,0.3333333333333333,0,9007199254740992,1e+21,-7]")
	t.eq(plaindata.json('a"\n\1'), '"a\\"\\n\\u0001"')
	t.eq(plaindata.json({ f = function() end, n = 0 / 0 }), '{"n":null}')
	t.errors(function()
		local c: any = {}
		c.self = c
		plaindata.json(c)
	end, "cycle")
	local h = replay.hash({ b = 1, a = { 1, 2, 3 } })
	t.eq(#h, 16)
	t.truthy(string.match(h, "^%x+$"), "hex digits")
	t.eq(replay.hash({ a = { 1, 2, 3 }, b = 1 }), h)
	t.truthy(replay.hash({ a = 1 }) ~= replay.hash({ a = "1" }), "types matter")
	t.truthy(replay.hash(0.1 + 0.2) ~= replay.hash(0.3), "numbers are exact")
	t.truthy(replay.hashString("abcd") ~= replay.hashString("abce"), "tail bytes count")
	t.truthy(replay.hashString("abcde") ~= replay.hashString("abcdf"), "tail bytes count")
end)

t.done()
