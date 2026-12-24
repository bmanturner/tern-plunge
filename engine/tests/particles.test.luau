--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local plaindata = require("../src/plaindata")
require("../src/assets")
require("../src/camera")
require("../src/particles")
t.guard(plunge.registry.get("particles"))

local DEFS = {
	dot = { count = 8, life = 0.5, speed = 0, size = 2, color = "#ff0000", fade = "none" },
	dust = {
		count = 8,
		life = { 0.2, 0.5 },
		speed = { 10, 40 },
		angle = { 200, 340 },
		gravity = 200,
		drag = 0.9,
		size = { 1, 3 },
		colors = { "#c8b89a", "#a08f70" },
	},
}

-- A game (seed 7) entered into scene "level" (one step run): run, scene instance, game.
local function start(config: { [string]: any }?, def: { [string]: any }?): (any, any, any)
	local cfg: { [string]: any } = config or {}
	if cfg.particles == nil then
		cfg.particles = DEFS
	end
	local game = plunge.game(cfg)
	local s = game:scene("level")
	if def then
		for k, v in def do
			s[k] = v
		end
	end
	local run = plunge.headless(game, { seed = 7 })
	run:steps(1)
	return run, run:scene(), game
end

local function items(run: any): { any }
	return run:frame().layers[1].items
end

-- A 32×8 sheet of 8×8 tiles: 4 columns.
local function fxAtlas(): any
	return {
		format = "plunge-atlas",
		version = 1,
		image = "fx",
		imageWidth = 32,
		imageHeight = 8,
		tileWidth = 8,
		tileHeight = 8,
		spacing = 0,
		margin = 0,
		columns = 4,
		count = 4,
		frames = { spark = 2, dot = { x = 0, y = 0, w = 3, h = 3 } },
	}
end

t.test("burst spawns the definition's count, or opts.count, drawn where they were born", function()
	local run, sc = start()
	t.eq(sc.particles:burst("dot", 100, 50), 8)
	t.eq(sc.particles:burst("dot", 100, 50, { count = 3 }), 3)
	t.eq(sc.particles:count(), 11)
	t.eq(sc.particles:count("dot"), 11)
	t.eq(sc.particles:count("dust"), 0)
	local list = items(run)
	t.eq(#list, 11)
	t.eq(list[1], { "rect", 99, 49, 2, 2, fill = "#ff0000" })
	local snap = run:snapshot().features.particles
	t.eq({ snap.count, snap.live, snap.emitters }, { 11, { dot = 11 }, 0 })
end)

t.test("a particle expires exactly after round(life * tick) steps", function()
	local run, sc = start()
	sc.particles:burst("dot", 10, 10)
	run:steps(29)
	t.eq(sc.particles:count(), 8)
	run:steps(1)
	t.eq(sc.particles:count(), 0)
	t.eq(#items(run), 0)
	t.eq(run:snapshot().features.particles.live, {})
end)

t.test("motion: speed along the angle (90 = down), gravity, drag per second", function()
	local run, sc = start({
		particles = {
			right = { life = 2, speed = 60, angle = 0, color = "#ffffff", fade = "none" },
			down = { life = 2, speed = 60, angle = 90, color = "#ffffff", fade = "none" },
			slow = { life = 2, speed = 60, angle = 0, drag = 0.25, color = "#ffffff", fade = "none" },
			fall = { life = 2, gravity = 3600, color = "#ffffff", fade = "none" },
		},
	})
	local p = sc.particles
	p:burst("right", 10, 10)
	p:burst("down", 10, 10)
	p:burst("slow", 10, 10)
	p:burst("fall", 10, 10)
	run:steps(3)
	local list = items(run)
	t.near(list[1][2] + 1, 13, 1e-9)
	t.near(list[1][3] + 1, 10, 1e-9)
	t.near(list[2][2] + 1, 10, 1e-9)
	t.near(list[2][3] + 1, 13, 1e-9)
	t.near(list[4][3] + 1, 10 + 1 + 2 + 3, 1e-9)
	run:steps(57)
	-- one second at 60 px/s keeping a quarter per second travels about 60 · (1 − 0.25) / ln 4 ≈ 32.5 px
	-- (the falling one has left the view by now and is culled)
	list = items(run)
	t.eq(#list, 3)
	t.near(list[3][2] + 1, 10 + 60 * 0.75 / math.log(4), 0.5)
end)

t.test("fade shrink: the size falls linearly with the life left; circles are rounded rects", function()
	local run, sc = start({
		particles = {
			sq = { life = 10 / 60, size = 4, color = "#ffffff" },
			ball = { life = 10 / 60, size = 4, color = "#ffffff", shape = "circle" },
		},
	})
	sc.particles:burst("sq", 20, 20)
	sc.particles:burst("ball", 40, 20)
	local list = items(run)
	t.eq(list[1], { "rect", 18, 18, 4, 4, fill = "#ffffff" })
	t.eq(list[2], { "rect", 38, 18, 4, 4, fill = "#ffffff", radius = 2 })
	run:steps(5)
	list = items(run)
	t.eq(list[1], { "rect", 19, 19, 2, 2, fill = "#ffffff" })
	t.eq(list[2], { "rect", 39, 19, 2, 2, fill = "#ffffff", radius = 1 })
end)

t.test("fade alpha / both: 8-digit hex inks from the colour, one lookup per particle", function()
	local run, sc, game = start({
		particles = {
			ghost = { life = 10 / 60, size = 4, color = "#ff0000", fade = "alpha" },
			both = { life = 10 / 60, size = 4, color = "#0f08", fade = "both", shape = "circle" },
		},
	})
	sc.particles:burst("ghost", 20, 20)
	sc.particles:burst("both", 40, 20)
	local list = items(run)
	t.eq(list[1], { "rect", 18, 18, 4, 4, fill = "#ff0000ff" })
	t.eq(list[2], { "rect", 38, 18, 4, 4, fill = "#00ff0088", radius = 2 })
	run:steps(5)
	list = items(run)
	t.eq(list[1], { "rect", 18, 18, 4, 4, fill = "#ff000080" })
	t.eq(list[2], { "rect", 39, 19, 2, 2, fill = "#00ff0044", radius = 1 })
	local first = list[1].fill
	run:steps(1)
	t.truthy(items(run)[1].fill ~= first, "the alpha keeps falling")
	run:steps(1)
	t.eq(items(run)[1].fill, "#ff000050") -- 3/10 of the life left: level ceil(9.6) = 10 of 32
	game.assets:add("atlas", "fx", fxAtlas())
	t.errors(function()
		sc.particles:define("bad", { color = "--accent", fade = "alpha" })
	end, "needs #hex colours")
	t.errors(function()
		sc.particles:define("bad", { sprite = "fx/spark", fade = "both" })
	end, "can only shrink")
	t.errors(function()
		sc.particles:burst("ghost", 0, 0, { sprite = "fx/spark" })
	end, "can only shrink")
end)

t.test("same seed, same particles; particles never touch the game's own randomness", function()
	local function play(seed: number, withParticles: boolean): (any, any)
		local game = plunge.game({ particles = DEFS })
		game:scene("level")
		local run = plunge.headless(game, { seed = seed })
		run:steps(1)
		if withParticles then
			run:scene().particles:burst("dust", 100, 60)
		end
		run:steps(5)
		return run, game
	end
	local a, ga = play(7, true)
	local b = play(7, true)
	local c = play(8, true)
	local la = items(a)
	t.eq(#la, 8)
	t.eq(la, items(b))
	t.truthy(la[1][2] ~= items(c)[1][2], "another seed moves the particles differently")
	local _, quiet = play(7, false)
	t.eq(ga.rng:state(), quiet.rng:state())
end)

t.test("the cap replaces the oldest particles and keeps draw order oldest first", function()
	local run, sc = start({
		particleCap = 10,
		particles = {
			a = { count = 6, life = 0.1, color = "#aaaaaa", fade = "none" },
			b = { count = 6, life = 1, color = "#bbbbbb", fade = "none" },
		},
	})
	local p = sc.particles
	t.eq(p.cap, 10)
	p:burst("a", 10, 10)
	run:steps(3)
	p:burst("b", 20, 10)
	t.eq(p:count(), 10)
	t.eq(run:snapshot().features.particles.live, { a = 4, b = 6 })
	local list = items(run)
	for i = 1, 4 do
		t.eq(list[i].fill, "#aaaaaa")
	end
	for i = 5, 10 do
		t.eq(list[i].fill, "#bbbbbb")
	end
	run:steps(3) -- the a's expire (6 steps)
	t.eq(run:snapshot().features.particles.live, { b = 6 })
	p:burst("a", 30, 10) -- wraps around the ring, then replaces the two oldest b's
	t.eq(run:snapshot().features.particles.live, { a = 6, b = 4 })
	list = items(run)
	t.eq(#list, 10)
	for i = 1, 4 do
		t.eq(list[i].fill, "#bbbbbb")
	end
	for i = 5, 10 do
		t.eq(list[i].fill, "#aaaaaa")
	end
	local _, other = start()
	t.eq(other.particles.cap, 1500)
end)

t.test("emitters: rate per second over N ticks, duration, stop and clear", function()
	local run, sc = start({ particles = { spark = { life = 5, color = "#ffffff", fade = "none" } } })
	local p = sc.particles
	local h = p:emitter("spark", { x = 50, y = 50, rate = 10 })
	run:steps(60)
	t.eq(p:count(), 10)
	t.eq(run:snapshot().features.particles.emitters, 1)
	run:steps(60)
	t.eq(p:count(), 20)
	h:stop()
	run:steps(60)
	t.eq(p:count(), 20)
	t.eq(h.alive, false)
	local d = p:emitter("spark", { x = 50, y = 50, rate = 20, duration = 0.5 })
	run:steps(60)
	t.eq(p:count(), 30)
	t.eq(d.alive, false)
	t.eq(run:snapshot().features.particles.emitters, 0)
	local fast = p:emitter("spark", { x = 50, y = 50, rate = 120 })
	run:steps(1)
	t.eq(p:count(), 32)
	p:clear()
	t.eq(p:count(), 0)
	t.eq(fast.alive, false)
	run:steps(5)
	t.eq(p:count(), 0)
end)

t.test("an emitter follows an entity's world position (x, y as offset) and stops when it is removed", function()
	local run, sc = start({ particles = { trail = { life = 1, size = 2, color = "#ffffff", fade = "none" } } })
	local e = sc:spawn("hero", { x = 50, y = 40 })
	local h = sc.particles:emitter("trail", { follow = e, y = -4, rate = 60 })
	run:steps(1)
	local list = items(run)
	t.eq(#list, 1)
	t.eq({ list[1][2], list[1][3] }, { 49, 35 })
	e.x = 80
	run:steps(1)
	list = items(run)
	t.eq({ list[2][2], list[2][3] }, { 79, 35 })
	e:remove()
	run:steps(1)
	t.eq(h.alive, false)
	t.eq(sc.particles:count(), 2)
end)

t.test("steady state: one item table per slot, arrays stop growing", function()
	local run, sc = start({
		particleCap = 20,
		particles = {
			fire = { life = 0.5, speed = { 5, 20 }, size = { 1, 3 }, colors = { "#ff0000", "#ffaa00" } },
		},
	})
	sc.particles:emitter("fire", { x = 160, y = 90, rate = 600 })
	run:steps(40)
	local seen: { [any]: boolean } = {}
	local distinct = 0
	for _ = 1, 30 do
		run:steps(1)
		local list = items(run)
		t.eq(#list, 20)
		for _, item in list do
			if not seen[item] then
				seen[item] = true
				distinct += 1
			end
		end
	end
	t.eq(distinct, 20)
	t.eq(#sc.particles._x, 20)
	t.eq(#sc.particles._rect, 20)
end)

t.test("drawing is culled to the camera view", function()
	local run, sc = start()
	local p = sc.particles
	p:burst("dot", 100, 50, { count = 3 })
	p:burst("dot", 1000, 1000, { count = 5 })
	p:burst("dot", -0.9, 50, { count = 1 }) -- overlaps the left edge
	p:burst("dot", -1.1, 50, { count = 1 }) -- just outside
	t.eq(#items(run), 4)
	sc.camera:moveTo(1000, 1000)
	local list = items(run)
	t.eq(list[1][1], "transform")
	t.eq(#list[1][3], 5)
end)

t.test("sprite particles: atlas frames as clips, scaled through a transform", function()
	local run, sc, game = start({
		particles = {
			spark = { sprite = "fx/spark", life = 1, fade = "none" },
			big = { sprite = "fx/spark", scale = 2, life = 1, fade = "none" },
		},
	})
	game.assets:add("atlas", "fx", fxAtlas())
	local p = sc.particles
	p:burst("spark", 50.4, 20.6)
	p:burst("spark", 10, 10, { sprite = "fx/dot" })
	p:burst("big", 50.4, 20.6)
	local list = items(run)
	t.eq(list[1], { "clip", 46, 17, 8, 8, { { "image", 38, 17, 32, 8, "fx" } } })
	t.eq(list[2], { "clip", 9, 9, 3, 3, { { "image", 9, 9, 32, 8, "fx" } } })
	t.eq(list[3], {
		"transform",
		{ 2, 0, 0, 2, 50.4, 20.6 },
		{ { "clip", -4, -4, 8, 8, { { "image", -12, -4, 32, 8, "fx" } } } },
	})
	t.errors(function()
		p:burst("spark", 0, 0, { sprite = "fx/nope" })
	end, 'has no frame "nope"')
end)

-- A game whose level keeps an emitter following the hero, bursts dust every 7 steps, and has an
-- effect added with define() at run time.
local function restorable(): any
	local game = plunge.game({
		seed = 5,
		particleCap = 30,
		particles = {
			dust = DEFS.dust,
			ring = { life = 2, speed = { 5, 15 }, color = "#ff0000", fade = "alpha" },
		},
	})
	local level = game:scene("level")
	function level.enter(self: any)
		self.hero = self:spawn("hero", { x = 60, y = 60 })
		self.trail = self.particles:emitter("ring", { follow = self.hero, y = -2, rate = 30, angle = { 0, 90 } })
		self.particles:define("puff", { count = 3, speed = { 1, 4 }, color = "#00ff00" })
	end
	function level.step(self: any)
		self.hero.x += 1
		if self.ticks % 7 == 0 then
			self.particles:burst("dust", self.hero.x, 80)
			self.particles:burst("puff", self.hero.x, 70)
		end
	end
	return game
end

local function drawn(game: any): { any }
	return plaindata.copy(game:frame().layers[1].items)
end

t.test("restore rebuilds particles, emitters (follow by id), define()d effects and the particle rng", function()
	local a = restorable()
	for _ = 1, 40 do
		a:step()
	end
	local snap = a:snapshot()
	t.eq(snap.features.particles.emitters, 1)
	t.eq(snap.features.particles.count, 30, "the cap is full (the ring has wrapped)")
	local b = restorable()
	b:restore(snap)
	t.eq(b:snapshot().features.particles, snap.features.particles)
	t.eq(drawn(b), drawn(a))
	local trail = b:current().trail
	t.eq(type(trail.stop), "function", "the scene's handle is the live emitter again")
	t.truthy(trail.follow == b:current().hero, "follow re-linked by entity id")
	for _ = 1, 40 do
		a:step()
		b:step()
	end
	t.eq(b:snapshot().features.particles, a:snapshot().features.particles)
	t.eq(drawn(b), drawn(a))
	trail:stop()
	b:step()
	t.eq(b:snapshot().features.particles.emitters, 0)
end)

t.test("restart clears particles and emitters and re-forks the particle rng", function()
	local a = restorable()
	for _ = 1, 30 do
		a:step()
	end
	a:restart()
	a:step()
	local fresh = restorable()
	fresh:step()
	t.eq(a:snapshot().features.particles, fresh:snapshot().features.particles)
	for _ = 1, 20 do
		a:step()
		fresh:step()
	end
	t.eq(drawn(a), drawn(fresh))
end)

t.test("layers, define, scene definitions and errors", function()
	local run, sc = start({
		layers = { "world", "fx" },
		particles = {
			glow = { layer = "fx", color = "#00ff00", fade = "none" },
			lost = { layer = "nope" },
		},
	}, { particles = { local_ = { count = 2, color = "#000000" } } })
	local p = sc.particles
	p:burst("glow", 10, 10)
	local fr = run:frame()
	t.eq(#fr.layers[1].items, 0)
	t.eq(#fr.layers[2].items, 1)
	t.eq(p:burst("local_", 0, 0), 2)
	p:define("puff", { count = 3, color = "#123456" })
	t.eq(p:burst("puff", 0, 0), 3)
	t.errors(function()
		p:burst("lost", 0, 0)
	end, 'unknown layer "nope"')
	t.errors(function()
		p:burst("missing", 0, 0)
	end, 'no effect named "missing"')
	t.errors(function()
		p:define("bad", { shape = "star" })
	end, "shape must be")
	t.errors(function()
		p:define("bad", { colour = "#fff" })
	end, 'unknown key "colour"')
	t.errors(function()
		p:define("bad", { shape = "sprite" })
	end, "needs sprite")
	t.errors(function()
		p:emitter("puff", { rate = 5 })
	end, "give x and y")
end)

t.done()
