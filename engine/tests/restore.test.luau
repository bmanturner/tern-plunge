--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local plaindata = require("../src/plaindata")

-- A feature with game-level data (snapshot + restore) and private per-entity state (spawn hook).
plunge.feature({
	name = "tally",
	game = function(_game: any): any
		return { n = 0, auras = 0 }
	end,
	spawn = function(e: any, fields: any, state: any)
		if fields.aura then
			e._aura = { r = fields.aura, parent = fields.parent }
			state.auras += 1
		end
	end,
	poststep = function(_scene: any, _dt: number, state: any)
		state.n += 1
	end,
	snapshot = function(_game: any, state: any): any
		return { n = state.n }
	end,
	restore = function(_game: any, data: any, state: any)
		state.n = if data then data.n else 0
	end,
})

type Log = { enters: number, restored: number, state: any }

local function makeGame(log: Log): any
	local game = plunge.game({
		seed = 3,
		layers = { "bg", "world" },
		actions = { left = { "ArrowLeft" }, right = { "ArrowRight" }, jump = { " " } },
	})
	local level = game:scene("level")
	function level.enter(self: any)
		log.enters += 1
		self.hero = self:spawn("hero", { x = 10, y = 20, tags = { "player" }, hp = 3, name = "hero" })
		self.hat = self:spawn("hat", { parent = self.hero, y = -4, aura = 2 })
		self.enemies = {}
		for _ = 1, 3 do
			local e = self:spawn("enemy", { x = self.rng:int(0, 300), y = 50, layer = "bg" })
			e.target = self.hero
			table.insert(self.enemies, e)
		end
		self.dead = self:spawn("ghost", {})
		self.dead:remove()
		self.score = 0
		self.stats = { jumps = 0, best = { 1, 2 } }
	end
	function level.step(self: any, dt: number)
		self.hero.x += self.input:axis("left", "right") * 50 * dt
		for _, e in self.enemies do
			if e.alive then
				e.x += (if e.target.x > e.x then 1 else -1) * 20 * dt
			end
		end
		if self.input:pressed("jump") then
			self.score += self.rng:int(1, 6)
			self.stats.jumps += 1
		end
		if self.ticks % 15 == 0 then
			self:spawn("spark", { x = self.rng:float(0, 320), life = 10 })
		end
		for _, s in self:each("spark") do
			s.life -= 1
			if s.life <= 0 then
				s:remove()
			end
		end
		if self.dead.alive then
			error("a removed entity came back")
		end
	end
	function level.restored(self: any, state: any)
		log.restored += 1
		log.state = state
		self.extra = nil
	end
	local pause = game:scene("pause")
	function pause.enter(self: any)
		self.choice = 1
	end
	function pause.step(self: any, _dt: number)
		if self.input:pressed("jump") then
			self.choice += 1
		end
	end
	return game
end

local function newLog(): Log
	return { enters = 0, restored = 0, state = nil }
end

-- Snapshot without other features' data (each feature owns its own restore support); keeps ours.
local function core(snap: any): any
	local out = table.clone(snap)
	out.features = { tally = snap.features.tally, tweens = snap.features.tweens }
	return out
end

local function played(): (any, any)
	local a = makeGame(newLog())
	local run = plunge.headless(a)
	run:press("right"):steps(40):tap("jump"):steps(5)
	a:push("pause")
	run:steps(3)
	return a, run
end

t.test("restore rebuilds an identical snapshot without calling enter", function()
	local a = played()
	local snap = a:snapshot()
	t.eq(#snap.scenes, 2)
	t.eq(snap.scenes[2].state.choice, 1)
	local log = newLog()
	local b = makeGame(log)
	b:restore(snap)
	t.eq(core(b:snapshot()), core(snap))
	t.eq(log.enters, 0)
	t.eq(log.restored, 1)
	t.eq(log.state.score, snap.scenes[1].state.score)
	t.eq(b.features.tally.n, a.features.tally.n)
	t.eq(b.tick, a.tick)
	t.eq(b.rng:state(), a.rng:state())
	t.eq(b.controls:held("right"), true)
	t.eq(b.controls:pressed("right"), false)
end)

t.test("restore re-links entity references, parents and methods; spawn hooks rebuild private state", function()
	local a = played()
	local b = makeGame(newLog())
	b:restore(a:snapshot())
	local lvl = b._stack[1]
	local hero = lvl:named("hero")
	t.truthy(hero ~= nil, "hero restored")
	t.truthy(lvl.hero == hero, "scene field points at the entity")
	t.truthy(lvl.enemies[2].target == hero, "entity field points at the entity")
	t.truthy(lvl.hat.parent == hero, "parent re-linked")
	t.truthy(hero.children[1] == lvl.hat, "children re-linked")
	t.eq(hero:has("player"), true)
	t.eq(type(hero.attach), "function")
	t.eq(lvl.hat._aura, { r = 2, parent = hero })
	t.eq(lvl.dead.alive, false)
	t.eq(lvl.dead.id, a._stack[1].dead.id)
	t.eq(lvl.enemies[1].layer, "bg")
	local wx, wy = lvl.hat:world()
	local ax, ay = a._stack[1].hat:world()
	t.eq({ wx, wy }, { ax, ay })
	-- new entities continue the id sequence
	t.eq(b._ids, a._ids)
end)

t.test("stepping both games after restore stays identical", function()
	local a, runA = played()
	local b = makeGame(newLog())
	b:restore(a:snapshot())
	local runB = plunge.headless(b)
	for _, run in { runA, runB } do
		run:tap("jump"):steps(2)
		run.game:pop()
		run:release("right"):press("left"):steps(30):tap("jump"):steps(20)
	end
	t.eq(core(b:snapshot()), core(a:snapshot()))
	t.eq(b._stack[1].stats.jumps, 2) -- one before the snapshot, one after (the other went to the pause scene)
	t.eq(b._stack[1].stats.best, { 1, 2 })
end)

t.test("a deep plain copy of a snapshot restores the same state", function()
	local a = played()
	local snap = plaindata.copy(a:snapshot())
	local b = makeGame(newLog())
	b:restore(snap)
	t.eq(core(b:snapshot()), core(a:snapshot()))
end)

t.test("plain fields that shadow scene methods are saved and win after restore", function()
	local function make(): any
		local game = plunge.game({ actions = {} })
		local level = game:scene("level")
		function level.enter(self: any)
			self:spawn("coin", {})
			self:spawn("coin", {})
			self.count = self:count("coin") -- shadows the kernel's scene:count on this instance
			self.first = { picked = false } -- shadows scene:first
		end
		return game
	end
	local a = make()
	a:step()
	local snap = a:snapshot()
	t.eq(snap.state.count, 2)
	t.eq(snap.scenes[1].state.first, { picked = false })
	local b = make()
	b:restore(snap)
	local lvl = b:current()
	t.eq(lvl.count, 2)
	t.eq(lvl.first, { picked = false })
	t.eq(type(lvl.named), "function") -- methods not shadowed stay
	t.eq(b:snapshot().scenes, snap.scenes)
end)

t.test("restore refuses unknown scenes and runs only between steps", function()
	local a = played()
	local snap = a:snapshot()
	local other = plunge.game({ actions = {} })
	other:scene("menu")
	t.errors(function()
		other:restore(snap)
	end, 'unknown scene "level"')
	t.errors(function()
		other:restore({ tick = 1 })
	end, "game:snapshot()")
	local b = makeGame(newLog())
	local lvl = b:scene("level")
	local step = lvl.step
	function lvl.step(self: any, dt: number)
		step(self, dt)
		self.game:restore(snap)
	end
	t.errors(function()
		b:step()
	end, "inside a step")
end)

t.done()
