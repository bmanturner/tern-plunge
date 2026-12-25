--!strict
-- Tests run without Tern: `plunge test` (or `luau tests/topdown.test.luau` from the game folder) drives the
-- game step by step with plunge.headless and checks what happened. See docs/engine/loop.md.
local t = require("@plunge-test")
local plunge = require("@plunge")
local game = require("../main")
t.guard(game) -- print, os, setmetatable… are not available in Tern: make them fail here too

-- A fresh run of the game, with the slime taken out so it cannot get in the way.
local function fresh(): (any, any)
	game:restart()
	local run = plunge.headless(game)
	run:steps(1)
	local scene = run:scene()
	for _, slime in scene:each("slime") do
		slime:remove()
	end
	return run, scene
end

t.test("the room starts with five potions, a closed chest and no score", function()
	local _, scene = fresh()
	t.eq(scene.potionsLeft, 5)
	t.eq(scene.score, 0)
	t.eq(scene.opened, false)
	t.eq({ scene.hero.x, scene.hero.y }, { 152, 104 })
end)

t.test("the hero walks at SPEED and the wall stops it", function()
	local run, scene = fresh()
	run:press("right"):steps(30)
	t.near(scene.hero.x, 152 + 70 / 2, 1.5)
	run:release("right"):press("up"):steps(240):release("up"):steps(1)
	t.eq(scene.hero.y, 32) -- feet against the brick wall (the hitbox covers the lower half)
end)

t.test("potions and the chest add to the score", function()
	local run, scene = fresh()
	local hero = scene.hero
	local potions = {}
	for _, potion in scene:each("potion") do
		table.insert(potions, potion)
	end
	for _, potion in potions do
		hero.x, hero.y = potion.x, potion.y
		run:steps(1)
	end
	t.eq(scene.score, 5)
	t.eq(scene.potionsLeft, 0)
	hero.x, hero.y = scene.chest.x, scene.chest.y
	run:steps(1)
	t.eq(scene.opened, true)
	t.eq(scene.score, 10)
	run:steps(5)
	t.eq(scene.score, 10) -- an open chest gives nothing more
end)

t.test("the slime sends the hero back to the start", function()
	game:restart()
	local run = plunge.headless(game)
	run:steps(1)
	local scene = run:scene()
	local slime = scene:first("slime")
	scene.hero.x, scene.hero.y = slime.x + 30, slime.y
	run:press("left")
	local slimed = run:stepUntil(function()
		return scene.ouch > 0 -- the HUD says "Slimed!"
	end, 60)
	t.truthy(slimed, "the slime caught the hero")
	t.eq({ scene.hero.x, scene.hero.y }, { 152, 104 })
	run:release("left"):steps(1)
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
	local a = plunge.headless(game, { seed = 7 })
	a:press("right"):steps(50):release("right"):press("down"):steps(20)
	local b = plunge.headless(newGame())
	b.game:restore(game:snapshot())
	t.eq(b.game:snapshot(), game:snapshot())
	for _, run in { a, b } do
		run:release("down"):press("left"):steps(90):release("left"):press("up"):steps(200)
	end
	t.eq(b.game:snapshot(), game:snapshot())
	t.truthy(b:scene().hero.x ~= 152 or b:scene().hero.y ~= 104, "the hero moved")
end)

t.done()
