--!strict
-- Agent playtesting: a scripted player (keys only, decided from the game state each step) starts at the
-- loading screen, picks Start on the title, plays the whole level (pits, a step, spikes, walkers, the
-- moving platform, the one-way ledge and the wall behind it) and reaches the win screen. Then "Watch
-- replay" replays the recorded run, which ends on the win screen again with the same time and coins.
-- Deterministic: a fixed seed and inputs that depend only on the simulation.
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local pf = require("../pf_game")

t.guard(pf)

local T = 18
local LIFT_EDGE = 34 * T -- the moving platform's pit: columns 34-40
local LIFT_FAR = 41 * T

type Bot = { right: boolean, jumpLeft: number, leaving: boolean, steps: number }

-- The top scene's name (nil right after a restart, before the start scene entered).
local function sceneName(r: any): string?
	local s = r:scene()
	return if s ~= nil then s.name else nil
end

-- Something to stand on at world point (x, y): a solid tile or a one-way platform (the ledge, the lift).
local function support(s: any, x: number, y: number): boolean
	if s:solidAt(x, y) then
		return true
	end
	for _, e in s:queryPoint(x, y) do
		if e.oneWay then
			return true
		end
	end
	return false
end

-- What to hold this step: → (bool) and whether to start a jump.
local function decide(s: any, bot: Bot): (boolean, boolean)
	local e = s.hero
	if e.dead or s.finished then
		bot.leaving = false
		return false, false
	end
	local b = e.body
	local front: number = e.x + 6
	local feet: number = e.y + 8
	local lift = s:first("lift")
	if lift ~= nil and e.x > LIFT_EDGE - 50 and e.x < LIFT_FAR + 20 then
		-- the moving platform: wait at the edge until it is there, ride it, step off at the far end
		if b.ground == lift then
			if lift.x + 27 >= LIFT_FAR - 2 then
				bot.leaving = true
			end
			return bot.leaving, false
		end
		if e.x < LIFT_EDGE then
			if front < LIFT_EDGE - 6 then
				return true, false
			end
			return lift.x - 27 <= LIFT_EDGE + 2, false
		end
		return true, false
	end
	bot.leaving = false
	if not b.grounded then
		return true, false
	end
	local jump = false
	if not support(s, front + 4, feet + 2) then
		jump = true -- a pit, or the end of what it stands on
	end
	if s:solidAt(front + 2, feet - 4) then
		jump = true -- a step or a wall
	end
	for _, w in s:each("walker") do
		if not w.dead and w.x > e.x and w.x - e.x < 40 and math.abs(w.y - e.y) < 24 then
			jump = true
		end
	end
	for _, k in s:each("spike") do
		local gap = (k.x - T / 2) - front
		if gap > -2 and gap < 10 and math.abs(k.y - e.y) < 24 then
			jump = true
		end
	end
	return true, jump
end

-- Turns the decision into key presses (a jump is held for 24 steps: full height).
local function drive(run: any, bot: Bot)
	local right, jump = decide(run:scene(), bot)
	if right ~= bot.right then
		if right then
			run:press("right")
		else
			run:release("right")
		end
		bot.right = right
	end
	if bot.jumpLeft > 0 then
		bot.jumpLeft -= 1
		if bot.jumpLeft == 0 then
			run:release("jump")
		end
	elseif jump then
		run:press("jump")
		bot.jumpLeft = 24
	end
end

-- Plays the level until a result screen; returns the scene name and a progress note for failures.
local function playLevel(run: any): (string, string)
	local bot: Bot = { right = false, jumpLeft = 0, leaving = false, steps = 0 }
	local farthest = 0
	local deaths = 0
	local wasDead = false
	for _ = 1, 9000 do
		local s = run:scene()
		if s.name ~= "level" then
			break
		end
		local e = s.hero
		farthest = math.max(farthest, e.x)
		if e.dead and not wasDead then
			deaths += 1
		end
		wasDead = e.dead
		drive(run, bot)
		run:steps(1)
		bot.steps += 1
	end
	if bot.right then
		run:release("right")
	end
	if bot.jumpLeft > 0 then
		run:release("jump")
	end
	return run:scene().name, `farthest x={math.floor(farthest)} deaths={deaths} steps={bot.steps}`
end

t.test("a scripted player goes from the title through the level to the win screen; the replay matches", function()
	local game = pf.new()
	t.guard(game)
	local run = plunge.headless(game, { seed = 1 })
	local host = plunge.saveHost(run)

	local atTitle = run:stepUntil(function(r: any): boolean
		local s = r:scene()
		return s ~= nil and s.name == "title"
	end, 300)
	t.truthy(atTitle, "the title screen after loading")
	run:steps(5)
	t.eq(run:scene().menu:selected(), "start")
	run:tap("confirm")
	local inLevel = run:stepUntil(function(r: any): boolean
		return sceneName(r) == "level"
	end, 60)
	t.truthy(inLevel, "Start leads to the level")

	local ended, note = playLevel(run)
	t.truthy(ended == "win", `reached the win screen (ended on {ended}: {note})`)
	local s = run:scene()
	local first = s.result
	t.truthy(first.time > 0, "a time")
	t.truthy(first.coins > 0, "some coins")
	t.truthy(first.newBest, "the first finish is a best time")
	t.eq(game.save.bestTime, first.time)
	run:steps(120) -- the save is written within a second
	t.eq(host.store.main.bestTime, first.time)

	-- Watch replay: the recorded run plays again and ends on the win screen with the same result.
	run:steps(5)
	run:tap("down"):steps(1)
	t.eq(run:scene().menu:selected(), "replay")
	run:tap("confirm")
	local replaying = run:stepUntil(function(r: any): boolean
		return sceneName(r) == "level"
	end, 60)
	t.truthy(replaying, "the replay starts in the level")
	local back = run:stepUntil(function(r: any): boolean
		return sceneName(r) == "win"
	end, 9000)
	t.truthy(back, "the replay ends on the win screen")
	local again = run:scene().result
	t.eq(again.time, first.time)
	t.eq(again.coins, first.coins)
	-- live again: the menu answers
	run:steps(5)
	run:tap("down"):steps(1)
	t.eq(run:scene().menu:selected(), "replay")
end)

t.done()
