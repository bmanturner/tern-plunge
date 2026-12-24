--!strict
-- Game rules of the platformer, headless: the jump (key-up cut, coyote time, buffering), coins and ? blocks,
-- stomping and getting hurt, pits, lives and game over, the moving platform and the one-way ledge, pause,
-- settings and hot reload. The level layout is maps/pf_level.tmx (18 px tiles; ground top at y = 162 at
-- the start).
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local pf = require("../pf_game")

t.guard(pf)

local T = 18
local GROUND = 162 -- the start area's ground top (row 9)

-- A fresh game started straight in the level, a few steps in (the hero stands at the start).
local function level(): (any, any)
	local game = pf.new({ start = "level" })
	t.guard(game)
	local run = plunge.headless(game, { seed = 1 })
	run:steps(3)
	return run, run:scene()
end

-- How high the hero gets (px) with the jump key held for `hold` steps.
local function jumpHeight(hold: number): number
	local run, s = level()
	local e = s.hero
	local y0: number = e.y
	local top = y0
	run:press("jump")
	for i = 1, 60 do
		if i == hold + 1 then
			run:release("jump")
		end
		run:steps(1)
		top = math.min(top, e.y)
	end
	return y0 - top
end

t.test("a held jump rises about three tiles; letting go early cuts it to a short hop", function()
	local high = jumpHeight(40)
	local low = jumpHeight(1)
	t.truthy(high > 48 and high < 66, `full jump {high} px`)
	t.truthy(low < high * 0.5, `short hop {low} px vs full {high} px`)
end)

t.test("coyote time: a jump just after running off an edge still takes off, a late one does not", function()
	for _, late in { false, true } do
		local run, s = level()
		local e = s.hero
		e.x = 11 * T + 4 -- just before the first pit (cols 12-13)
		run:press("right")
		local off = run:stepUntil(function(): boolean
			return not e.body.grounded
		end, 60)
		t.truthy(off, "ran off the edge")
		run:release("right")
		run:steps(if late then 12 else 2)
		run:press("jump")
		run:steps(1)
		if late then
			t.truthy(e.vy > 0, `no jump after 12 steps in the air (vy {e.vy})`)
		else
			t.truthy(e.vy < -250, `coyote jump (vy {e.vy})`)
		end
	end
end)

t.test("a jump pressed just before landing is remembered and taken on landing", function()
	local run, s = level()
	local e = s.hero
	e.x, e.y, e.vy = 60, 110, 0
	local near = run:stepUntil(function(): boolean
		return e.y >= GROUND - 8 - 14
	end, 60)
	t.truthy(near, "falling toward the ground")
	t.truthy(not e.body.grounded, "still in the air when jump is pressed")
	run:press("jump")
	local took = run:stepUntil(function(): boolean
		return e.vy < -250
	end, 10)
	t.truthy(took, "the buffered jump fired on landing")
end)

t.test("touching a coin collects it: counted, removed, a coin sound, a pop that vanishes", function()
	local run, s = level()
	local coin = s:first("coin")
	local e = s.hero
	e.x, e.y = coin.x, coin.y
	run:steps(1)
	t.eq(s.coins, 1)
	t.eq(coin.alive, false)
	t.truthy(s.game.audio:played("coin") >= 1, "coin sound")
	t.eq(s:count("pop"), 1)
	run:steps(30)
	t.eq(s:count("pop"), 0)
end)

t.test("bumping a ? block from below gives its coin and spends the block", function()
	local run, s = level()
	local e = s.hero
	e.x = 8 * T + T / 2 -- under the ? block at (8, 5)
	t.eq(s.map:tileAt("Ground", 8, 5), 11)
	run:press("jump")
	local ok = run:stepUntil(function(): boolean
		return s.coins > 0
	end, 40)
	t.truthy(ok, "a coin from the block")
	t.eq(s.map:tileAt("Ground", 8, 5), 10)
end)

t.test("falling onto a walker stomps it and bounces; walking into one costs a life and respawns", function()
	local run, s = level()
	local w = s:first("walker")
	local e = s.hero
	e.x, e.y, e.vy = w.x, w.y - 17, 120
	local ok = run:stepUntil(function(): boolean
		return w.dead
	end, 10)
	t.truthy(ok, "the walker is stomped")
	t.truthy(e.vy < 0, "the hero bounced")
	t.eq(s.lives, 3)
	t.eq(s.stomps, 1)

	local run2, s2 = level()
	local w2 = s2:first("walker")
	local e2 = s2.hero
	e2.x, e2.y, e2.vx, e2.vy = w2.x - 10, GROUND - 8, 0, 0
	run2:steps(2)
	t.eq(s2.lives, 2)
	t.truthy(e2.dead, "hurt")
	local back = run2:stepUntil(function(): boolean
		return not e2.dead
	end, 100)
	t.truthy(back, "respawned")
	t.near(e2.x, s2.start.x, 0.001)
	t.truthy(e2.invuln > 0, "blinking after the respawn")
end)

t.test("spikes hurt", function()
	local run, s = level()
	local spike = s:first("spike")
	local e = s.hero
	e.x, e.y, e.vy = spike.x, spike.y - 6, 0
	run:steps(2)
	t.eq(s.lives, 2)
end)

t.test("a pit costs a life; losing the last one ends the run on the game-over screen", function()
	local run, s = level()
	s.lives = 1
	local e = s.hero
	e.x, e.y = 12 * T + T, 140 -- over the first pit
	local ok = run:stepUntil(function(r: any): boolean
		return r:scene().name == "over"
	end, 400)
	t.truthy(ok, "game over")
	t.eq(run:scene().result.coins, 0)
	t.eq(run:snapshot().scene, "over")
end)

t.test("the moving platform carries the hero", function()
	local run, s = level()
	local lift = s:first("lift")
	local e = s.hero
	e.x, e.y, e.vy = lift.x, lift.y - 9 - 8 - 1, 0
	run:steps(3)
	t.eq(e.body.ground, lift)
	local hx: number, lx: number = e.x, lift.x
	run:steps(40)
	t.truthy(math.abs(lift.x - lx) > 5, "the lift moved")
	t.near(e.x - hx, lift.x - lx, 1)
	t.eq(e.body.ground, lift)
end)

t.test("the cloud ledge is one-way: the hero jumps up through it and lands on top", function()
	local run, s = level()
	local ledge = s:first("ledge")
	local e = s.hero
	e.x, e.y, e.vx, e.vy = ledge.x, GROUND - 8, 0, 0
	run:steps(2)
	run:press("jump")
	run:steps(70)
	t.eq(e.body.ground, ledge)
	t.near(e.y + 8, ledge.y - 2, 0.01)
end)

t.test("Escape pauses: the clock stops; Resume goes back to the level", function()
	local run, s = level()
	run:tap("pause"):steps(1)
	t.eq(run:scene().name, "pause")
	local time = s.time
	run:steps(30)
	t.eq(s.time, time)
	run:tap("confirm"):steps(1)
	t.eq(run:scene().name, "level")
	run:steps(1)
	t.truthy(s.time > time, "the clock runs again")
end)

t.test("Settings: the CRT switch turns the filter off and is saved", function()
	local game = pf.new()
	local run = plunge.headless(game, { seed = 1 })
	local atTitle = run:stepUntil(function(r: any): boolean
		local sc = r:scene()
		return sc ~= nil and sc.name == "title"
	end, 300)
	t.truthy(atTitle, "title")
	run:steps(40) -- past the dissolve
	t.truthy(string.find(game.post:stack() or "", "crt(", 1, true) ~= nil, "CRT on by default")
	run:tap("down"):steps(1)
	run:tap("confirm"):steps(2)
	t.eq(run:scene().name, "settings")
	run:tap("confirm"):steps(1) -- the first item: CRT
	t.eq(game.save.settings.crt, false)
	t.truthy(string.find(game.post:stack() or "", "crt(", 1, true) == nil, "CRT off")
	run:tap("back"):steps(2)
	t.eq(run:scene().name, "title")
end)

t.test("hot reload keeps the run: same place, the hero still animates, a pending respawn still comes", function()
	local run, s = level()
	run:press("right"):steps(20)
	local x: number = s.hero.x
	local fresh = pf.new({ start = "level" })
	fresh:restore(run.game:snapshot())
	local run2 = plunge.headless(fresh)
	local s2 = run2:scene()
	t.eq(s2.name, "level")
	t.near(s2.hero.x, x, 0.001)
	run2:steps(10) -- → is still held after the reload
	t.eq(s2.hero.stateName, "run")
	t.truthy(s2.hero.x > x, "still running")

	local run3, s3 = level()
	s3.hero.x, s3.hero.y = 12 * T + T, 140 -- over the first pit
	local dead = run3:stepUntil(function(): boolean
		return s3.hero.dead
	end, 120)
	t.truthy(dead, "fell")
	run3:steps(5)
	local fresh3 = pf.new({ start = "level" })
	fresh3:restore(run3.game:snapshot())
	local run4 = plunge.headless(fresh3)
	local back = run4:stepUntil(function(r: any): boolean
		return not r:scene().hero.dead
	end, 100)
	t.truthy(back, "respawned after the reload")
	t.eq(run4:scene().lives, 2)
end)

t.done()
