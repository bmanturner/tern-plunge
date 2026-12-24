--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")

-- A tiny platformer written like the approved sketch, using only the kernel.
local function makeGame(): any
	local game = plunge.game({
		size = { 320, 180 },
		tick = 60,
		seed = 1,
		actions = {
			left = { "ArrowLeft", "a", "pad:left" },
			right = { "ArrowRight", "d", "pad:right" },
			jump = { " ", "pad:a" },
			click = { "pointer:primary" },
		},
	})

	local title = game:scene("title")
	function title.step(self: any, _dt: number)
		if self.input:pressed("jump") then
			game:go("level", { fade = 0.3 })
		end
	end

	local level = game:scene("level")
	function level.enter(self: any)
		self.hero = self:spawn("hero", { x = 40, y = 120, vx = 0, vy = 0, rect = { w = 10, h = 14, fill = "#fff" } })
		self.grounded = false
		self.coins = 0
		for i = 1, 3 do
			self:spawn("coin", { x = 60 + i * 20, y = 120, wobble = self.rng:float(0, 1) })
		end
	end
	function level.step(self: any, dt: number)
		local hero, input = self.hero, self.input
		hero.vx = input:axis("left", "right") * 90
		hero.x += hero.vx * dt
		if input:pressed("jump") and self.grounded then
			hero.vy = -260
		end
		if input:released("jump") and hero.vy < 0 then
			hero.vy *= 0.4
		end
		hero.vy += 900 * dt
		hero.y += hero.vy * dt
		self.grounded = hero.y >= 120
		if self.grounded then
			hero.y, hero.vy = 120, 0
		end
		for _, coin in self:each("coin") do
			if math.abs(coin.x - hero.x) < 8 then
				coin:remove()
				self.coins += 1
				game:send({ kind = "audio", id = "coin" })
			end
		end
		if hero.x > 200 then
			game:go("gameover", { fade = 0.3 })
		end
	end
	function level.hud(self: any, hud: any)
		hud:text("coins", `Coins {self.coins}`, { at = "top-left" })
	end

	local over = game:scene("gameover")
	function over.step(self: any)
		if self.input:pressed("click") then
			game:go("title")
		end
	end
	return game
end

t.test("a tiny game runs end to end without Tern", function()
	local run = plunge.headless(makeGame(), { seed = 7 })
	t.eq(run:scene(), nil)
	run:steps(1)
	t.eq(run:scene().name, "title")
	run:tap("jump")
	run:steps(1)
	local level = run:scene()
	t.eq(level.name, "level")
	t.eq(run:snapshot().transition.fade, 0.3)

	run:press("right"):steps(30)
	t.eq(level.hero.x, 85)
	t.eq(level.coins, 1)
	-- The game's own messages; features may add helper protocol lines (e.g. gamepad's "pads on").
	local own = {}
	for _, msg in run:drain() do
		if msg.line == nil then
			table.insert(own, msg)
		end
	end
	t.eq(own, { { kind = "audio", id = "coin" } })
	t.eq(run:frame().hud[1].text, "Coins 1")

	run:press("jump"):steps(5)
	t.truthy(level.hero.y < 120, "jumped")
	local vy = level.hero.vy
	run:release("jump"):steps(1)
	t.truthy(level.hero.vy > vy * 0.5, "short hop on early release")

	local ok = run:stepUntil(function(r: any): boolean
		return r:scene().name == "gameover"
	end, 200)
	t.truthy(ok, "reached gameover")

	run:pointer(10, 20, true):steps(1)
	t.eq(run:snapshot().input.pointer, { x = 10, y = 20 })
	run:steps(1)
	t.eq(run:scene().name, "title")
	t.truthy(run:tick() > 40)
end)

t.test("raw keys and pad bindings through the runner", function()
	local run = plunge.headless(makeGame())
	run:steps(1)
	run:press("pad:a"):steps(1)
	t.eq(run:snapshot().input.held, { "jump" })
	run:release("pad:a"):steps(1)
	run:steps(1)
	t.eq(run:scene().name, "level")
	run:press("ArrowLeft"):steps(2)
	t.eq(run:scene().hero.x, 37)
	t.errors(function()
		run:press("")
	end, "action or key")
end)

t.test("same seed and inputs replay exactly; the seed override changes the RNG", function()
	local function play(seed: number): any
		local run = plunge.headless(makeGame(), { seed = seed })
		run:steps(1):tap("jump"):steps(1):press("right"):steps(40):tap("jump", 3):steps(10)
		return run:snapshot()
	end
	local a, b, c = play(7), play(7), play(8)
	t.eq(a, b)
	t.eq(a.seed, 7)
	t.truthy(a.rng[1] ~= c.rng[1])
end)

t.done()
