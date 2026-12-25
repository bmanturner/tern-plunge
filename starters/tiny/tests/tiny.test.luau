--!strict
-- Tests run without Tern: `plunge test` (or `luau tests/tiny.test.luau` from the game folder) drives the
-- game step by step with plunge.headless and checks what happened. See docs/engine/loop.md.
local t = require("@plunge-test")
local plunge = require("@plunge")
local game = require("../main")
t.guard(game) -- print, os, setmetatable… are not available in Tern: make them fail here too

local function fresh(): (any, any)
	game:restart()
	local run = plunge.headless(game)
	run:steps(2)
	return run, run:scene()
end

t.test("160×90, and every color drawn is from the tiny palette", function()
	local run = fresh()
	local allowed = {}
	for _, color in plunge.palettes.tiny do
		allowed[color] = true
	end
	t.eq(game.size, { 160, 90 })
	t.truthy(allowed[game.config.clear], "the clear color")
	run:steps(30) -- fireflies blink through both colors
	for _, layer in run:frame().layers do
		for _, item in layer.items do
			if item.fill ~= nil then
				t.truthy(allowed[item.fill], `{item[1]} fill {item.fill}`)
			end
		end
	end
end)

t.test("the hero stands on the bricks, runs and jumps", function()
	local run, scene = fresh()
	local hero = scene.hero
	t.eq(hero.y, 58)
	t.eq(hero.body.grounded, true)
	run:press("right"):steps(30):release("right")
	t.near(hero.x, 30 + 60 / 2, 1.5)
	local top = hero.y
	run:tap("jump")
	for _ = 1, 40 do
		run:steps(1)
		top = math.min(top, hero.y)
	end
	t.near(58 - top, 30, 2)
	run:steps(30)
	t.eq(hero.y, 58)
end)

t.test("catching a firefly counts it and brings the next one", function()
	local run, scene = fresh()
	local firefly = scene:first("firefly")
	scene.hero.body.gravity = 0 -- hang in the air for the test
	scene.hero.x, scene.hero.y = firefly.x, firefly.y
	run:steps(1)
	t.eq(scene.caught, 1)
	t.eq(firefly.alive, false)
	t.eq(scene:count("firefly"), 1)
end)

t.test("the bat takes one firefly, then leaves the hero alone for a moment", function()
	local run, scene = fresh()
	scene.caught = 2
	local hero, bat = scene.hero, scene.bat
	hero.body.gravity = 0
	hero.x, hero.y = bat.x, bat.y
	run:steps(1)
	t.eq(scene.caught, 1)
	t.eq(scene.safe, 90)
	hero.x, hero.y = bat.x, bat.y
	run:steps(1)
	t.eq(scene.caught, 1)
end)

t.test("after a hot reload the bat and the hero carry on where they were", function()
	local run, scene = fresh()
	run:press("right"):steps(45):tap("jump"):steps(5)
	local snap = game:snapshot()
	local hero = { x = scene.hero.x, y = scene.hero.y }
	run:steps(30)
	local later = game:snapshot()
	game:restore(snap) -- what a hot reload does, into this same game
	t.eq(run:scene().hero.x, hero.x)
	t.eq(run:scene().hero.y, hero.y)
	run:steps(30)
	t.eq(game:snapshot(), later)
	run:release("right"):steps(1)
end)

t.done()
