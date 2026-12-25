--!strict
-- Tests run without Tern: `plunge test` (or `luau tests/platformer.test.luau` from the game folder) drives
-- the game step by step with plunge.headless and checks what happened. See docs/engine/loop.md.
local t = require("@plunge-test")
local plunge = require("@plunge")
local game = require("../main")
t.guard(game) -- print, os, setmetatable… are not available in Tern: make them fail here too

local START_X, GROUND_Y = 45, 136 -- the hero's center when standing at "@"

-- A fresh run of the game, a few steps in.
local function fresh(): (any, any)
	game:restart()
	local run = plunge.headless(game)
	run:steps(2)
	return run, run:scene()
end

t.test("the hero starts standing on the ground", function()
	local _, scene = fresh()
	t.eq({ scene.hero.x, scene.hero.y }, { START_X, GROUND_Y })
	t.eq(scene.hero.body.grounded, true)
	t.eq(scene.coins, 0)
end)

t.test("a held jump goes about three tiles up; a tap is a short hop", function()
	local run, scene = fresh()
	local hero = scene.hero
	local top = hero.y
	run:press("jump")
	for _ = 1, 40 do
		run:steps(1)
		top = math.min(top, hero.y)
	end
	run:release("jump")
	t.near(GROUND_Y - top, 54, 3)
	run:steps(60)
	t.eq(hero.body.grounded, true)
	top = hero.y
	run:tap("jump")
	for _ = 1, 40 do
		run:steps(1)
		top = math.min(top, hero.y)
	end
	t.truthy(GROUND_Y - top < 30, "short hop")
end)

t.test("coins add up", function()
	local run, scene = fresh()
	local coin = scene:first("coin")
	scene.hero.x, scene.hero.y = coin.x, coin.y
	run:steps(1)
	t.eq(scene.coins, 1)
	t.eq(scene:count("coin"), 11)
end)

t.test("landing on the walker stomps it; walking into it sends the hero back", function()
	local run, scene = fresh()
	local walker = scene:first("walker")
	local hero = scene.hero
	hero.x, hero.y = walker.x - 40, GROUND_Y
	run:press("right")
	t.truthy(run:stepUntil(function()
		return scene.ouch > 0
	end, 120), "bumped")
	t.eq({ hero.x, hero.y }, { START_X, GROUND_Y })
	run:release("right")
	walker = scene:first("walker")
	hero.x, hero.y = walker.x, walker.y - 40
	t.truthy(run:stepUntil(function()
		return not walker.alive
	end, 60), "stomped")
	t.truthy(hero.vy < 0, "bounced off it")
end)

t.test("falling in the pit sends the hero back", function()
	local run, scene = fresh()
	scene.hero.x, scene.hero.y = 21.5 * 18, 100
	t.truthy(run:stepUntil(function()
		return scene.ouch > 0
	end, 120), "fell")
	t.eq({ scene.hero.x, scene.hero.y }, { START_X, GROUND_Y })
end)

t.test("reaching the flag wins; R starts over", function()
	local run, scene = fresh()
	local flag = scene:first("flag")
	scene.hero.x = flag.x
	run:steps(2)
	t.eq(scene.won, true)
	run:tap("restart"):steps(2)
	t.eq(run:scene().won, false)
end)

-- Hot reload: Tern builds a new game from your changed code and restores the old game's snapshot into it
-- (docs/engine/hot-reload.md). The same here: a second game from the same config and scene, restored from
-- a snapshot taken mid-play, must then play on exactly like the first. If this fails, some state lives
-- where a snapshot cannot carry it (a function stored in a field, say): rebuild it in `restored`.
local function newGame(): plunge.Game
	local g = plunge.game(game.config)
	for key, value in game:scene("play") do
		g:scene("play")[key] = value
	end
	return g
end

t.test("after a hot reload the game plays on exactly as before", function()
	game:restart()
	local a = plunge.headless(game, { seed = 3 })
	a:press("right"):steps(70):tap("jump"):steps(10)
	t.eq(a:scene().hero.body.grounded, false) -- mid-air, camera moving
	local b = plunge.headless(newGame())
	b.game:restore(game:snapshot())
	t.eq(b.game:snapshot(), game:snapshot())
	for _, run in { a, b } do
		run:steps(40):press("jump"):steps(30):release("jump"):steps(60):release("right"):steps(30)
	end
	t.eq(b.game:snapshot(), game:snapshot())
end)

t.done()
