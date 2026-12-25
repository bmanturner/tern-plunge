--!strict
-- Plunge Dungeon, start to end without Tern: loading → title → Start → rooms 1–3 → win, played by a small
-- autopilot that only presses keys (the same events Tern sends). It reads the state to decide (where the
-- hero, the key, the coins, the monsters and the door are) and walks breadth-first paths over the map's
-- collision grid; it never moves anything itself. Then "Watch replay" plays the recorded run back in a
-- second game and must reach the same exit at the same step.
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local dg = require("../dg_game")

local MOVES = { "left", "right", "up", "down" }
local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local ENGAGE = 34 -- fight a monster this close (px)

type Bot = {
	held: { [string]: boolean },
	attack: boolean,
	scene: any,
	path: { { number } }?,
	pi: number,
	goal: string,
	replan: number,
	lastX: number,
	lastY: number,
	still: number,
	wiggle: number,
}

local function newBot(): Bot
	return {
		held = {},
		attack = false,
		scene = nil,
		path = nil,
		pi = 1,
		goal = "",
		replan = 0,
		lastX = 0,
		lastY = 0,
		still = 0,
		wiggle = 0,
	}
end

local function setMoves(run: any, bot: Bot, want: { [string]: boolean })
	for _, a in MOVES do
		local w = want[a] == true
		if w ~= (bot.held[a] == true) then
			if w then
				run:press(a)
			else
				run:release(a)
			end
			bot.held[a] = w
		end
	end
end

local function releaseAll(run: any, bot: Bot)
	setMoves(run, bot, {})
	if bot.attack then
		run:release("attack")
		bot.attack = false
	end
end

-- Breadth-first search over the collision grid, 4 directions, cell centers out (the start cell first).
local function bfs(grid: any, sx: number, sy: number, gx: number, gy: number): { { number } }?
	local w: number, h: number = grid.width, grid.height
	local start, goal = sy * w + sx, gy * w + gx
	local prev: { [number]: number } = { [start] = -1 }
	local queue = { start }
	local head = 1
	while head <= #queue do
		local cur = queue[head]
		head += 1
		if cur == goal then
			break
		end
		local cx, cy = cur % w, cur // w
		for _, d in DIRS do
			local nx, ny = cx + d[1], cy + d[2]
			if nx >= 0 and ny >= 0 and nx < w and ny < h then
				local n = ny * w + nx
				if prev[n] == nil and (n == goal or not grid:solidAt(nx, ny)) then
					prev[n] = cur
					table.insert(queue, n)
				end
			end
		end
	end
	if prev[goal] == nil then
		return nil
	end
	local path: { { number } } = {}
	local c = goal
	while c ~= -1 do
		table.insert(path, 1, { (c % w) * 16 + 8, (c // w) * 16 + 8 })
		c = prev[c]
	end
	return path
end

local function nearest(s: any, kind: string, x: number, y: number, within: number): (any, number)
	local best: any, bestD = nil, within
	for _, e in s:each(kind) do
		local dx, dy = e.x - x, e.y - y
		local d = math.sqrt(dx * dx + dy * dy)
		if d < bestD then
			best, bestD = e, d
		end
	end
	return best, bestD
end

-- What to walk to next: a potion when hurt, the key, coins (in the Crypt only those close by), the
-- Vault's guardians, then the door.
local function target(s: any, hx: number, hy: number): (string, number, number)
	if s.hp <= 3 then
		local p = s:first("potion")
		if p ~= nil then
			return "potion", p.x, p.y
		end
	end
	local key = s:first("key")
	if key ~= nil then
		return "key", key.x, key.y
	end
	local coin = nearest(s, "coin", hx, hy, if s.room == 2 then 56 else math.huge)
	if coin ~= nil then
		return `coin{coin.id}`, coin.x, coin.y
	end
	local door = s.door
	if door.need == "clear" and not door.open then
		local foe = nearest(s, "enemy", hx, hy, math.huge)
		if foe ~= nil then
			return `foe{foe.id}`, foe.x, foe.y + 2
		end
	end
	return "door", door.x, door.y + 8
end

local function fight(run: any, bot: Bot, s: any, foe: any)
	local hero = s.hero
	local dx, dy = foe.x - hero.x, (foe.y + 2) - (hero.y + 3)
	local want: { [string]: boolean } = {}
	-- face the monster: horizontal input wins ties, so a vertical facing needs vertical input alone
	if math.abs(dx) >= math.abs(dy) then
		want[if dx > 0 then "right" else "left"] = true
		if math.abs(dy) > 6 then
			want[if dy > 0 then "down" else "up"] = true
		end
	else
		want[if dy > 0 then "down" else "up"] = true
	end
	setMoves(run, bot, want)
	local along = math.max(math.abs(dx), math.abs(dy))
	local across = math.min(math.abs(dx), math.abs(dy))
	if bot.attack then
		run:release("attack")
		bot.attack = false
	elseif s.cool == 0 and along <= 24 and across <= 14 then
		run:press("attack")
		bot.attack = true
	end
end

local function walk(run: any, bot: Bot, s: any, goal: string, tx: number, ty: number)
	local hero = s.hero
	local hx, hy = hero.x, hero.y + 4 -- the feet box's center
	if bot.attack then
		run:release("attack")
		bot.attack = false
	end
	if bot.scene ~= s or bot.goal ~= goal or bot.replan <= 0 or bot.path == nil then
		local grid = s.grids[1]
		bot.path = bfs(grid, hx // 16, hy // 16, tx // 16, ty // 16)
		bot.pi = 2
		bot.goal = goal
		bot.scene = s
		bot.replan = 20
	end
	bot.replan -= 1
	-- unstick: no progress for a while → sidestep for a few steps
	if math.abs(hero.x - bot.lastX) + math.abs(hero.y - bot.lastY) < 0.5 then
		bot.still += 1
	else
		bot.still = 0
	end
	bot.lastX, bot.lastY = hero.x, hero.y
	if bot.still > 40 then
		bot.still = 0
		bot.wiggle = 12
		bot.replan = 0
	end
	if bot.wiggle > 0 then
		bot.wiggle -= 1
		local side = if (s.ticks // 24) % 2 == 0 then "left" else "right"
		setMoves(run, bot, { [side] = true, down = true })
		return
	end
	local px, py = tx, ty
	local path = bot.path
	if path ~= nil then
		local pt = path[bot.pi]
		while pt ~= nil and math.abs(pt[1] - hx) <= 2 and math.abs(pt[2] - hy) <= 2 do
			bot.pi += 1
			pt = path[bot.pi]
		end
		if pt ~= nil then
			px, py = pt[1], pt[2]
		end
	end
	local want: { [string]: boolean } = {}
	if px > hx + 1.5 then
		want.right = true
	elseif px < hx - 1.5 then
		want.left = true
	end
	if py > hy + 1.5 then
		want.down = true
	elseif py < hy - 1.5 then
		want.up = true
	end
	setMoves(run, bot, want)
end

local function decide(run: any, bot: Bot, s: any)
	if s.dying then
		releaseAll(run, bot)
		return
	end
	local hero = s.hero
	local foe = nearest(s, "enemy", hero.x, hero.y + 2, ENGAGE)
	if foe ~= nil then
		fight(run, bot, s, foe)
		return
	end
	local goal, tx, ty = target(s, hero.x, hero.y + 4)
	walk(run, bot, s, goal, tx, ty)
end

local function sceneIs(name: string): (any) -> boolean
	return function(r: any): boolean
		local s = r:scene()
		return s ~= nil and s.name == name
	end
end

t.test("an autopilot plays from the title through three rooms to the win screen, and the replay matches", function()
	local game = dg.new()
	local run = plunge.headless(game, { seed = 3 })
	local host = plunge.saveHost(run)

	t.truthy(run:stepUntil(sceneIs("title"), 300), "loading hands over to the title")
	run:steps(10)
	t.eq(run:scene().main:selected(), "start")
	run:tap("confirm")
	t.truthy(run:stepUntil(sceneIs("level"), 5), "Start enters room 1")

	local bot = newBot()
	local rooms: { [number]: boolean } = {}
	local last: any = nil
	local steps = 0
	while steps < 30000 do
		local s = run:scene()
		if s.name ~= "level" then
			break
		end
		last = s
		rooms[s.room] = true
		decide(run, bot, s)
		run:steps(1)
		steps += 1
	end
	releaseAll(run, bot)
	local where = if last ~= nil then `room {last.room}, hp {last.hp}, hero at {last.hero.x},{last.hero.y}` else "no level"
	t.eq(run:scene().name, "win", `the run ends on the win screen ({where}, {steps} steps)`)
	t.eq(rooms, { [1] = true, [2] = true, [3] = true })
	t.eq(last.leaving, "win")
	t.truthy(last.coins >= 12, `coins were collected ({last.coins})`)
	t.eq(last:count("enemy"), 0)

	local win = run:scene()
	t.eq(win.res.time, last.time)
	t.eq(win.res.coins, last.coins)

	-- the best time and coins are saved (checked once a second)
	run:steps(70)
	local stored = host.store.main
	t.truthy(stored ~= nil, "the save reached the host")
	t.eq(stored.wins, 1)
	t.eq(stored.bestTicks, last.time)
	t.eq(stored.bestCoins, last.coins)
	t.eq(stored.runs, 1)

	-- Watch replay: the recorded run plays back in a second game and ends at the same exit and step
	t.eq(win.m:selected(), "watch")
	run:tap("confirm")
	t.truthy(run:stepUntil(sceneIs("watch"), 5), "Watch replay opens the viewer")
	local viewer = run:scene()
	t.eq(viewer.total, last.time - 1) -- the recording starts at the end of room 1's first step
	local ghost: any = nil
	local ok = run:stepUntil(function(r: any): boolean
		local s = r:scene()
		if s.name == "watch" and s._ghost ~= nil then
			ghost = s._ghost:current()
		end
		return s.name == "win"
	end, last.time + 120)
	t.truthy(ok, "the replay plays to its end and returns to the win screen")
	t.eq(viewer.played, viewer.total)
	t.truthy(ghost ~= nil, "the replayed game ran")
	t.eq(ghost.name, "level")
	t.eq(ghost.room, 3)
	t.eq(ghost.leaving, "win")
	t.eq(ghost.time, last.time)
	t.eq(ghost.coins, last.coins)
	t.eq({ ghost.hero.x, ghost.hero.y }, { last.hero.x, last.hero.y })
	-- the result screen is back, quietly (no second jingle), with the same numbers
	t.eq(run:scene().res.time, last.time)
end)

t.done()
