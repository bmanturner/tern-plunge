--!strict
-- Plunge Dungeon: game rules, driven headless (luau games/dungeon/tests/dg_rules.test.luau from the repo
-- root, after `python3 tools/build.py --gen dungeon`).
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local dg = require("../dg_game")
local common = require("../scenes/dg_common")
local level = require("../scenes/dg_level")

-- A fresh game with an in-memory save host, switched straight into `room` (assets load on first use).
local function enterRoom(room: number): (any, any, any)
	local game = dg.new()
	local run = plunge.headless(game, { seed = 5 })
	local host = plunge.saveHost(run)
	run:steps(1)
	game:go("level", { room = room })
	run:steps(1)
	local s = run:scene()
	t.eq(s.name, "level")
	t.eq(s.room, room)
	return run, s, host
end

-- Puts the hero at (x, y) with no knockback, and lets every monster stand still far away.
local function place(s: any, x: number, y: number)
	s.hero.x, s.hero.y = x, y
	s.hero.kx, s.hero.ky = 0, 0
end

local function park(s: any)
	for _, e in s:each("enemy") do
		e.x, e.y = 600, 600
		e.chasing = false
		e.aggro = 0
	end
end

t.test("time reads m:ss.t and counters have two digits", function()
	t.eq(common.formatTime(0, 60), "0:00.0")
	t.eq(common.formatTime(60 * 75 + 30, 60), "1:15.5")
	t.eq(common.count(7), "×07")
end)

t.test("room 1 matches its map: hero, six coins, a key, two monsters and a locked door", function()
	local _run, s = enterRoom(1)
	t.eq({ s.hero.x, s.hero.y }, { 184, 104 })
	t.eq(s:count("coin"), 6)
	t.eq(s:count("key"), 1)
	t.eq(s:count("enemy"), 2)
	t.eq(s.door.need, "key")
	t.eq(s.door.to, 2)
	t.truthy(s.door.solid and not s.door.open, "the door starts locked")
	t.eq(s.hp, common.MAX_HP)
	-- the torch is a child of the hero; room 1 is lit, so it is off
	t.eq(s.torch.parent, s.hero)
	t.eq(s.torch.light.on, false)
	t.eq(s.sword.parent, s.hero)
end)

t.test("walking moves the hero and walls stop it", function()
	local run, s = enterRoom(1)
	park(s)
	local x0 = s.hero.x
	run:press("right"):steps(30):release("right"):steps(1)
	t.truthy(s.hero.x > x0 + 30, "moved right")
	t.eq(s.hero.sprite.flipX, false)
	run:press("left"):steps(5):release("left"):steps(1)
	t.eq(s.hero.sprite.flipX, true)
	-- walk up into the top wall: the feet stop below the wall faces (row 1 ends at y = 32)
	place(s, 120, 60)
	run:press("up"):steps(90):release("up"):steps(1)
	t.near(s.hero.y, 32, 0.01)
end)

t.test("coins and the key are picked up", function()
	local run, s = enterRoom(1)
	park(s)
	place(s, 136, 52)
	run:steps(1)
	t.eq(s.coins, 1)
	t.eq(s:count("coin"), 5)
	place(s, 264, 68)
	run:steps(1)
	t.eq(s.keys, 1)
	t.eq(s:count("key"), 0)
end)

t.test("the locked door needs a key, opens with one, and leads to the next room", function()
	local run, s = enterRoom(1)
	park(s)
	local door = s.door
	place(s, door.x, 33)
	run:steps(1)
	t.eq(s.hint, level.LOCKED)
	t.eq(door.open, false)
	s.keys = 1
	run:steps(1)
	t.eq(door.open, true)
	t.eq(door.solid, false)
	t.eq(s.keys, 0)
	run:steps(25)
	t.eq(door.sy, 0) -- the opening tween ends exactly
	place(s, door.x, 30)
	run:steps(2)
	local nextRoom = run:scene()
	t.eq(nextRoom.name, "level")
	t.eq(nextRoom.room, 2)
	t.eq(nextRoom.hp, s.hp)
	-- the Crypt is dark: ambient darkness, and the hero's torch is lit
	t.eq(nextRoom.lighting.ambient, common.ROOMS[2].ambient)
	t.eq(nextRoom.torch.light.on, true)
	t.truthy(#nextRoom.lighting.lights >= 7, "wall torches are lights")
end)

t.test("a sword swing hurts a monster, shows its pips, and a second swing kills it", function()
	local run, s = enterRoom(1)
	park(s)
	local slime = s:first("slime")
	slime.aggro = 0
	place(s, 160, 100)
	s.fx, s.fy = -1, 0
	slime.x, slime.y = 148, 100
	run:press("attack"):steps(1):release("attack")
	t.eq(slime.hp, 1)
	t.truthy(slime.kx < 0, "knocked back to the left")
	t.eq(slime.children[1].visible, true)
	t.eq(slime.children[2].rect.fill, level.PIP_OFF)
	t.eq(slime.sprite.tint, "flash")
	run:steps(level.COOLDOWN + 1)
	place(s, 160, 100)
	slime.x, slime.y, slime.kx, slime.ky = 148, 100, 0, 0
	s.fx, s.fy = -1, 0
	run:press("attack"):steps(1):release("attack")
	t.eq(slime.alive, false)
	t.eq(s.kills, 1)
	t.eq(s:count("enemy"), 1)
end)

t.test("touching a monster costs half a heart, then the hero is safe for a second", function()
	local run, s = enterRoom(1)
	park(s)
	local spider = s:first("spider")
	place(s, 160, 100)
	spider.x, spider.y = 160, 102
	run:steps(1)
	t.eq(s.hp, common.MAX_HP - 1)
	t.eq(s.invuln, true)
	for _ = 1, 20 do
		spider.x, spider.y, spider.kx, spider.ky = s.hero.x, s.hero.y + 2, 0, 0
		run:steps(1)
	end
	t.eq(s.hp, common.MAX_HP - 1)
	spider.x, spider.y = 600, 600
	run:steps(level.INVULN_TICKS)
	t.eq(s.invuln, false)
	t.eq(s.hero.visible, true)
	spider.x, spider.y, spider.kx, spider.ky = s.hero.x, s.hero.y + 2, 0, 0
	run:steps(1)
	t.eq(s.hp, common.MAX_HP - 2)
end)

t.test("a potion heals two halves, but only a hurt hero takes it", function()
	local run, s = enterRoom(2)
	park(s)
	local potion = s:first("potion")
	place(s, potion.x, potion.y - 4)
	run:steps(1)
	t.eq(potion.alive, true)
	s.hp = 3
	run:steps(1)
	t.eq(potion.alive, false)
	t.eq(s.hp, 5)
end)

t.test("zero hearts: the hero falls, then the game-over screen offers the replay", function()
	local run, s = enterRoom(1)
	park(s)
	local spider = s:first("spider")
	s.hp = 1
	place(s, 160, 100)
	spider.x, spider.y = 160, 102
	run:steps(1)
	t.eq(s.hp, 0)
	t.eq(s.dying, true)
	run:steps(level.DIE_TICKS + 2)
	local over = run:scene()
	t.eq(over.name, "gameover")
	t.eq(over.res.room, 1)
	t.eq(over.m:selected(), "watch")
	t.eq(over.m:item("watch").disabled, false)
end)

t.test("the vault door opens once its guardians are gone", function()
	local run, s = enterRoom(3)
	t.eq(s.door.need, "clear")
	t.eq(s.door.to, "win")
	run:steps(1)
	t.eq(s.door.open, false)
	for _, e in s:each("enemy") do
		e:remove()
	end
	run:steps(1)
	t.eq(s.door.open, true)
end)

t.test("Escape pauses: the level freezes under the pause menu and resumes", function()
	local run, s = enterRoom(1)
	park(s)
	run:steps(5)
	run:tap("pause")
	run:steps(1)
	t.eq(run:scene().name, "pause")
	local time = s.time
	run:steps(30)
	t.eq(s.time, time)
	t.eq(run:snapshot().stack, { "level", "pause" })
	run:tap("pause")
	run:steps(2)
	t.eq(run:scene(), s)
	t.truthy(s.time > time, "the level steps again")
end)

t.test("settings: the CRT switch removes the filter and is saved", function()
	local game = dg.new()
	local run = plunge.headless(game, { seed = 5 })
	local host = plunge.saveHost(run)
	local ok = run:stepUntil(function(r: any): boolean
		local s = r:scene()
		return s ~= nil and s.name == "title"
	end, 300)
	t.truthy(ok, "the loading screen hands over to the title")
	t.truthy(string.find(run:frame().filter or "", "crt(", 1, true) ~= nil, "CRT is on by default")
	game:push("settings")
	run:steps(1)
	local s = run:scene()
	t.eq(s.name, "settings")
	t.eq(s.m:selected(), "crt")
	run:tap("confirm")
	run:steps(1)
	t.eq(s.m:value("crt"), false)
	t.eq(run:frame().filter, nil)
	run:steps(70)
	t.eq(host.store.main.crt, false)
	-- a new game with that save starts without the filter
	local again = dg.new()
	local run2 = plunge.headless(again, { seed = 5 })
	plunge.saveHost(run2, host.store)
	run2:steps(2)
	t.eq(run2:frame().filter, nil)
end)

t.test("hot reload: a new game restored from a snapshot keeps the room and still collides", function()
	local run, s = enterRoom(2)
	park(s)
	run:press("left"):steps(20):release("left"):steps(1)
	local snap = run:snapshot()
	local fresh = dg.new()
	fresh:restore(snap)
	local s2 = fresh:current()
	t.eq(s2.name, "level")
	t.eq(s2.room, 2)
	t.eq({ s2.hero.x, s2.hero.y }, { s.hero.x, s.hero.y })
	t.eq(s2.hero.sprite.flipX, true)
	t.eq(s2:count("coin"), s:count("coin"))
	t.eq(s2.torch.parent, s2.hero)
	t.truthy(s2:solidAt(0, 0), "the map's collision grid is back")
	-- walk into the left wall in the restored game
	local run2 = plunge.headless(fresh)
	run2:press("left"):steps(400):release("left"):steps(1)
	t.near(s2.hero.x, 16 + 5, 0.01)
end)

t.done()
