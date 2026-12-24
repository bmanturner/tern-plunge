--!strict
-- Level: one room of the run (params.room = 1, 2 or 3; hp, coins, time and kills carry over). The hero
-- walks (WASD / arrows / d-pad / stick), swings a sword (Space, Z, X, pad A/X), picks up coins, keys and
-- potions, and opens the room's door: with a key in rooms 1 and 2, by defeating every monster in the
-- Vault. Monsters chase with A* paths spread over ticks. Rooms 2 and 3 are dark: the hero carries a
-- torch (a child entity with a light) and wall torches flicker. Escape (or losing focus or a pad)
-- pauses. The run is recorded from room 1's entry; the win and game-over screens can play it back.
local plunge = require("../../../engine/src/plunge")
local common = require("./dg_common")

local M = {}

local HERO_SPEED = 72 -- px/s
local SWING_TICKS = 12 -- a swing shows the sword this long
local SWING_ACTIVE = 8 -- and hits during its first ticks
local COOLDOWN = 20 -- ticks between swings
local INVULN_TICKS = 60 -- after a hit
local DIE_TICKS = 70 -- the fall before the game-over screen
local PATH_BUDGET = 240 -- A* nodes expanded per tick, shared by every chasing monster
local REPLAN = 30 -- ticks between path searches of one monster
local LOCKED = "Locked. Find the key!"
local GUARDED = "Defeat the vault's guardians"

local PIP_ON = "#e4533d"
local PIP_OFF = "#3a2a35"
local HEAL = { "#ff7a7a", "#ffd6d6", "#ffffff" }

-- Monster stats by map object type.
local ENEMIES: { [string]: { anim: string, hp: number, speed: number, aggro: number, dmg: number } } = {
	slime = { anim = "slime", hp = 2, speed = 24, aggro = 96, dmg = 1 },
	spider = { anim = "spider", hp = 2, speed = 32, aggro = 104, dmg = 1 },
	bat = { anim = "bat", hp = 1, speed = 40, aggro = 112, dmg = 1 },
	ghost = { anim = "ghost", hp = 3, speed = 28, aggro = 128, dmg = 1 },
	boss = { anim = "boss", hp = 6, speed = 30, aggro = 400, dmg = 2 },
}

local PARTICLES = {
	spark = {
		count = 8,
		life = { 0.12, 0.3 },
		speed = { 40, 110 },
		drag = 0.05,
		size = { 1, 2 },
		colors = { "#fff6c8", "#ffd15a", "#ff8f3a" },
		layer = "fx",
	},
	poof = {
		count = 14,
		life = { 0.3, 0.6 },
		speed = { 12, 45 },
		drag = 0.15,
		size = { 2, 3 },
		colors = { "#e8e0f0", "#a89cbc", "#6c6280" },
		fade = "alpha",
		layer = "fx",
	},
	hurt = {
		count = 10,
		life = { 0.2, 0.45 },
		speed = { 30, 80 },
		gravity = 140,
		size = { 1, 2 },
		colors = { "#ff5a4a", "#c22f3a" },
		layer = "fx",
	},
	sparkle = {
		count = 7,
		life = { 0.3, 0.6 },
		speed = { 10, 35 },
		angle = { 200, 340 },
		size = 1,
		fade = "none",
		colors = { "#fffbe0", "#ffe27a", "#ffffff" },
		layer = "fx",
	},
	glint = {
		life = { 0.4, 0.7 },
		speed = { 4, 10 },
		angle = { 240, 300 },
		size = 1,
		fade = "none",
		colors = { "#fff7c0", "#ffffff" },
		layer = "fx",
	},
	ember = {
		life = { 0.6, 1.1 },
		speed = { 8, 20 },
		angle = { 250, 290 },
		drag = 0.5,
		size = { 1, 2 },
		colors = { "#ffb347", "#ff7b2a", "#ffe08a" },
		fade = "alpha",
		layer = "fx",
	},
}

local MAP_LAYERS = { Floor = "floor", Walls = "floor", Props = "floor" }
local COLLIDE = { "Walls", "Props" }
local FOLLOW = { lerp = 0.2, deadzone = { 12, 8 } }
local PATH_OPTS = { diagonal = true, maxNodes = 1200, blockers = true }
local HEARTS = {
	at = "top-left",
	per = 2,
	icons = { full = "pix/heart", half = "pix/heart_half", empty = "pix/heart_empty" },
}
local PURSE = { at = "top-right" }
local HINT = { at = "bottom", y = -6, class = "dg-hint" }

local function say(self: any, text: string)
	self.hint = text
	self.hintT = 120
end

local function decay(v: number): number
	v *= 0.8
	return if math.abs(v) < 2 then 0 else v
end

local function boxes(ax: number, ay: number, aw: number, ah: number, bx: number, by: number, bw: number, bh: number): boolean
	return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah
end

-- A gentle bob for pickups: a looping yoyo tween on the entity (brought back exactly by a hot reload).
local function bob(scene: any, e: any, delay: number)
	scene.tweens:to(e, 0.55, { y = e.y - 2 }, { ease = "inOutSine", yoyo = true, loop = true, delay = delay })
end

local function spawnEnemy(scene: any, obj: any, kind: string): any
	local s = ENEMIES[kind]
	local e = scene:spawn("enemy", {
		x = obj.x,
		y = obj.y,
		etype = kind,
		hp = s.hp,
		maxHp = s.hp,
		speed = s.speed,
		aggro = s.aggro,
		dmg = s.dmg,
		kx = 0,
		ky = 0,
		chasing = false,
		hitBy = 0,
		tags = { kind },
		sprite = { atlas = "dgn", anim = s.anim, ox = 8, oy = 8 },
		hitbox = { w = 10, h = 10, oy = 2 },
	})
	-- health pips: child entities over the head, shown once the monster is hurt
	local n = s.hp
	local left = -((n - 1) * 3) // 2
	for i = 1, n do
		scene:spawn("pip", { parent = e, x = left + (i - 1) * 3, y = -11, visible = false, rect = { w = 2, h = 2, fill = PIP_ON } })
	end
	return e
end

-- Map objects (the "Spawns" layer of each room) to entities.
local SPAWN: { [string]: any } = {}

function SPAWN.hero(scene: any, obj: any): any
	local hero = scene:spawn("hero", {
		x = obj.x,
		y = obj.y,
		kx = 0,
		ky = 0,
		sprite = { atlas = "dgn", anim = "hero_idle", ox = 8, oy = 8 },
		hitbox = { w = 10, h = 8, oy = 4 },
	})
	scene.hero = hero
	-- the sword and the torch are children: they move (and fall over) with the hero
	scene.sword = scene:spawn("sword", { parent = hero, visible = false, sprite = { atlas = "dgn", frame = "sword", ox = 8, oy = 14 } })
	scene.torch = scene:spawn("torch", { parent = hero, x = 2, y = -2, light = { r = 64, color = "#ffb060", flicker = 0.2 } })
	scene.torch.light.on = scene.lighting.ambient > 0
	return hero
end

function SPAWN.coin(scene: any, obj: any): any
	local c = scene:spawn("coin", { x = obj.x, y = obj.y, tags = { "pickup" }, sprite = "pix/coin_spin", hitbox = { r = 6 } })
	bob(scene, c, (c.id % 5) * 0.11)
	return c
end

function SPAWN.key(scene: any, obj: any): any
	local k = scene:spawn("key", { x = obj.x, y = obj.y, tags = { "pickup" }, sprite = "pix/key", hitbox = { r = 6 } })
	bob(scene, k, 0)
	scene.particles:emitter("glint", { follow = k, rate = 3 })
	return k
end

function SPAWN.potion(scene: any, obj: any): any
	local p = scene:spawn("potion", { x = obj.x, y = obj.y, tags = { "pickup" }, sprite = "dgn/potion", hitbox = { r = 6 } })
	bob(scene, p, 0.2)
	return p
end

function SPAWN.slime(scene: any, obj: any): any
	return spawnEnemy(scene, obj, "slime")
end
function SPAWN.spider(scene: any, obj: any): any
	return spawnEnemy(scene, obj, "spider")
end
function SPAWN.bat(scene: any, obj: any): any
	return spawnEnemy(scene, obj, "bat")
end
function SPAWN.ghost(scene: any, obj: any): any
	return spawnEnemy(scene, obj, "ghost")
end
function SPAWN.boss(scene: any, obj: any): any
	return spawnEnemy(scene, obj, "boss")
end

function SPAWN.door(scene: any, obj: any): any
	local w: number = obj.width
	local props = obj.properties or {}
	local d = scene:spawn("door", {
		x = obj.x + w / 2,
		y = obj.y,
		need = props.need or "key",
		to = props.to,
		open = false,
		solid = true,
		hitbox = { w = w, h = 16, oy = 8 },
		-- anchored at the top: opening squashes it up into the lintel (a tween on sy)
		sprite = { atlas = "dgn", frame = if w > 16 then "door2" else "door", ox = w // 2, oy = 0 },
	})
	scene.door = d
	return d
end

function SPAWN.torch(scene: any, obj: any): any
	if scene.lighting.ambient > 0 then
		scene.lighting:add(obj.x, obj.y + 4, 44, { color = "#ff9a40", flicker = 0.6 })
	end
	scene.particles:emitter("ember", { x = obj.x, y = obj.y - 4, rate = 3 })
	return nil
end

local ENTER_MAP = { layers = MAP_LAYERS, collide = COLLIDE, spawn = SPAWN }
local RELOAD_MAP = { layers = MAP_LAYERS, collide = COLLIDE }

local function blurred(input: any): boolean
	for _, ev in input.applied do
		if ev.type == "blur" then
			return true
		end
	end
	return false
end

-- Corner assist: blocked while walking straight at a wall, slide sideways (up to 7 px) towards a gap,
-- so doorways and corridors do not need pixel-exact lining up.
local function slide(self: any, hero: any, sx: number, sy: number, step: number)
	local bx, by = hero.x - 5, hero.y
	for k = 1, 7 do
		for s = -1, 1, 2 do
			local ox = if sx == 0 then s * k else 0
			local oy = if sy == 0 then s * k else 0
			if not self:boxHitsTiles(bx + ox + sx * 2, by + oy + sy * 2, 10, 8) then
				local m = math.min(k, step)
				self:moveAndCollide(hero, if sx == 0 then s * m else 0, if sy == 0 then s * m else 0)
				return
			end
		end
	end
end

local function moveHero(self: any, dt: number)
	local hero = self.hero
	local input = self.input
	local ax: number = input:axis("left", "right")
	local ay: number = input:axis("up", "down")
	local len = math.sqrt(ax * ax + ay * ay)
	if len > 1 then
		ax /= len
		ay /= len
	end
	local moving = len > 0.05
	if moving then
		if math.abs(ax) >= math.abs(ay) then
			self.fx = if ax > 0 then 1 else -1
			self.fy = 0
		else
			self.fx = 0
			self.fy = if ay > 0 then 1 else -1
		end
		if math.abs(ax) > 0.05 then
			hero:flip(ax < 0)
		end
	end
	local speed = if self.attack > 0 then HERO_SPEED * 0.55 else HERO_SPEED
	local dx = ax * speed * dt + hero.kx * dt
	local dy = ay * speed * dt + hero.ky * dt
	hero.kx = decay(hero.kx)
	hero.ky = decay(hero.ky)
	local _, _, hitX, hitY = self:moveAndCollide(hero, dx, dy)
	if hitY and math.abs(ay) > 0.5 and math.abs(ax) < 0.2 then
		slide(self, hero, 0, if ay > 0 then 1 else -1, speed * dt)
	elseif hitX and math.abs(ax) > 0.5 and math.abs(ay) < 0.2 then
		slide(self, hero, if ax > 0 then 1 else -1, 0, speed * dt)
	end
	hero:play(if moving then "hero_walk" else "hero_idle")
end

local function refreshPips(e: any)
	for i, pip in e.children do
		pip.visible = true
		pip.rect.fill = if i <= e.hp then PIP_ON else PIP_OFF
	end
end

local function hurtEnemy(self: any, e: any)
	e.hp -= 1
	e.chasing = true
	e.kx, e.ky = self.fx * 150, self.fy * 150
	e:setTint("flash", 8)
	self.particles:burst("spark", e.x, e.y + 2)
	self.camera:shake(1.5, 6)
	if e.hp <= 0 then
		self.kills += 1
		self.particles:burst("poof", e.x, e.y + 2)
		self.audio:play("die", { pitchVar = 0.05 })
		e:remove()
	else
		self.audio:play("hit", { pitchVar = 0.1 })
		refreshPips(e)
	end
end

local function swingSword(self: any)
	local hero, sword = self.hero, self.sword
	if self.cool > 0 then
		self.cool -= 1
	end
	if self.input:pressed("attack") and self.cool == 0 then
		self.attack, self.cool = SWING_TICKS, COOLDOWN
		self.swing += 1
		-- the sword tile points up; rotate it to face the way the hero looks, then sweep across
		local base = math.atan2(self.fx, -self.fy)
		sword.x, sword.y = self.fx * 4, 2 + self.fy * 4
		sword.rotation = base - 1.2
		sword.visible = true
		self.tweens:cancelAll(sword)
		self.tweens:to(sword, { ticks = SWING_ACTIVE }, { rotation = base + 1.2 }, { ease = "outQuad" })
		self.audio:play("swing", { pitchVar = 0.08 })
	end
	if self.attack <= 0 then
		return
	end
	self.attack -= 1
	if self.attack == 0 then
		sword.visible = false
		return
	end
	if self.attack >= SWING_TICKS - SWING_ACTIVE then
		local cx, cy = hero.x + self.fx * 11, hero.y + 3 + self.fy * 11
		for _, e in self:queryRect(cx - 13, cy - 13, 26, 26, "enemy") do
			if e.hitBy ~= self.swing then
				e.hitBy = self.swing
				hurtEnemy(self, e)
			end
		end
	end
end

local function stepEnemies(self: any, dt: number)
	local hero = self.hero
	local hx, hy = hero.x, hero.y + 4
	for _, e in self:each("enemy") do
		local ex, ey = e.x, e.y + 2
		local dx, dy = hx - ex, hy - ey
		local dist = math.sqrt(dx * dx + dy * dy)
		if not e.chasing and dist < e.aggro then
			e.chasing = true
		end
		local mx, my = e.kx * dt, e.ky * dt
		e.kx, e.ky = decay(e.kx), decay(e.ky)
		if e.chasing and e.kx == 0 and e.ky == 0 then
			-- A* towards the hero, re-planned every REPLAN ticks (staggered by id); searches share the
			-- per-tick node budget, so a room full of monsters costs a fixed slice of each step.
			if e._req == nil and (e._path == nil or (self.ticks + e.id * 7) % REPLAN == 0) then
				e._req = self.paths:find(ex, ey, hx, hy, PATH_OPTS)
			end
			local req = e._req
			if req ~= nil and req.status ~= "pending" then
				e._req = nil
				if req.status == "found" then
					e._path = req.path
					e._pi = 1
				end
			end
			local tx: number?, ty: number? = nil, nil
			if dist < 20 then
				tx, ty = hx, hy
			else
				local path = e._path
				if path ~= nil then
					local pi: number = e._pi or 1
					local pt = path[pi]
					while pt ~= nil and math.abs(pt.x - ex) + math.abs(pt.y - ey) < 3 do
						pi += 1
						pt = path[pi]
					end
					e._pi = pi
					if pt ~= nil then
						tx, ty = pt.x, pt.y
					end
				end
			end
			if tx ~= nil and ty ~= nil then
				local vx, vy = tx - ex, ty - ey
				local l = math.sqrt(vx * vx + vy * vy)
				if l > 0.01 then
					local stride = math.min(l, e.speed * dt)
					mx += vx / l * stride
					my += vy / l * stride
					if math.abs(vx) > 0.5 then
						e:flip(vx < 0)
					end
				end
			end
		end
		if mx ~= 0 or my ~= 0 then
			self:moveAndCollide(e, mx, my)
		end
	end
end

-- Ends the run: records bests in the save (a win), then shows the win or game-over screen.
local function finish(self: any, result: string)
	if self.leaving ~= nil then
		return
	end
	self.leaving = result
	local save = self.save
	local best = false
	if result == "win" and save:ready() then
		save.wins += 1
		if save.bestTicks == 0 or self.time < save.bestTicks then
			save.bestTicks = self.time
			best = true
		end
		if self.coins > save.bestCoins then
			save.bestCoins = self.coins
		end
		save:touch()
	end
	self.game:go(if result == "win" then "win" else "gameover", {
		time = self.time,
		coins = self.coins,
		kills = self.kills,
		room = self.room,
		best = best,
		fade = 0.6,
	})
end

local function endInvuln(self: any): () -> ()
	return function()
		self.invuln = false
		self.hero.visible = true
	end
end

local function lose(self: any): () -> ()
	return function()
		finish(self, "lose")
	end
end

local function die(self: any)
	self.dying = true
	self.dieAt = self.ticks + DIE_TICKS
	local hero = self.hero
	hero.visible = true
	self.sword.visible = false
	self.attack = 0
	hero:play("hero_idle")
	self.tweens:to(hero, 0.5, { rotation = math.pi / 2 }, { ease = "outBounce" })
	self.audio:stopMusic({ fade = 0.5 })
	self.timers:after({ ticks = DIE_TICKS }, lose(self))
end

local function hurtHero(self: any, e: any)
	local hero = self.hero
	self.hp = math.max(0, self.hp - e.dmg)
	local dx, dy = hero.x - e.x, hero.y - e.y
	local l = math.sqrt(dx * dx + dy * dy)
	if l < 0.01 then
		dx, dy, l = 0, 1, 1
	end
	hero.kx, hero.ky = dx / l * 170, dy / l * 170
	e.kx, e.ky = -dx / l * 90, -dy / l * 90
	hero:setTint("flash", 10)
	self.camera:shake(3, 14)
	-- the damage pulse: a bright flash and a ripple from the hero (post effects, on this scene only)
	self.post:pulse("brightness", { from = 1.6, seconds = 0.3, ease = "outQuad" })
	local sx, sy = self.camera:toScreen(hero.x, hero.y)
	self.post:ripple(sx, sy, { amplitude = 2, seconds = 0.5 })
	self.particles:burst("hurt", hero.x, hero.y + 2)
	self.audio:play("hurt")
	if self.hp <= 0 then
		die(self)
	else
		self.invuln = true
		self.invulnEnd = self.ticks + INVULN_TICKS
		self.timers:after({ ticks = INVULN_TICKS }, endInvuln(self))
	end
end

local function touchEnemies(self: any)
	if self.invuln or self.dying then
		return
	end
	local e = self:firstOverlap(self.hero, "enemy")
	if e ~= nil then
		hurtHero(self, e)
	end
end

local function pickups(self: any)
	for _, it in self:overlaps(self.hero, "pickup") do
		local kind = it.kind
		if kind == "coin" then
			self.coins += 1
			self.audio:play("coin", { pitchVar = 0.06 })
			self.particles:burst("sparkle", it.x, it.y)
			it:remove()
		elseif kind == "key" then
			self.keys += 1
			self.audio:play("key")
			self.particles:burst("sparkle", it.x, it.y, { count = 12 })
			say(self, "Got a key!")
			it:remove()
		elseif kind == "potion" and self.hp < common.MAX_HP then
			self.hp = math.min(common.MAX_HP, self.hp + 2)
			self.audio:play("potion")
			self.particles:burst("sparkle", it.x, it.y, { colors = HEAL, count = 10 })
			it:remove()
		end
	end
end

local function openDoor(self: any, door: any, text: string)
	door.open = true
	door.solid = false
	self.tweens:to(door, 0.35, { sy = 0 }, { ease = "inQuad" })
	self.audio:play("door")
	self.camera:shake(1, 8)
	self.particles:burst("poof", door.x, door.y + 14, { count = 8 })
	say(self, text)
end

local function leave(self: any, to: any)
	if to == "win" then
		finish(self, "win")
		return
	end
	self.leaving = "next"
	self.audio:play("stairs")
	self.game:go("level", {
		room = to,
		hp = self.hp,
		coins = self.coins,
		time = self.time,
		kills = self.kills,
		fade = 0.45,
	})
end

local function doors(self: any)
	local door = self.door
	if door == nil or not door.alive then
		return
	end
	local hero = self.hero
	local hx, hy = hero.x - 5, hero.y -- the hero's feet box, 10 x 8
	local w: number = door.hitbox.w
	local dx, dy = door.x - w / 2, door.y
	if door.open then
		if boxes(hx, hy, 10, 8, dx, dy, w, 16) then
			leave(self, door.to)
		end
		return
	end
	local near = boxes(hx - 3, hy - 3, 16, 14, dx, dy, w, 16)
	if door.need == "clear" then
		if self:count("enemy") == 0 then
			openDoor(self, door, "The vault door opens!")
		elseif near and (self.hintT <= 0 or self.hint ~= GUARDED) then
			say(self, GUARDED)
			self.audio:play("locked")
		end
	elseif near then
		if self.keys > 0 then
			self.keys -= 1
			openDoor(self, door, "Unlocked!")
		elseif self.hintT <= 0 or self.hint ~= LOCKED then
			say(self, LOCKED)
			self.audio:play("locked")
		end
	end
end

-- The run is recorded from room 1's entry ("here": the recording carries the start snapshot), so a
-- replay restores the level exactly as it was entered. A game that is already being recorded or
-- replayed (by tests or tools/play.py) is left alone.
local function stopRecording(session: common.Session): any
	local rec = session.rec
	session.rec = nil
	if rec ~= nil and rec.active then
		local started = not rec.pending
		rec:stop()
		if started then
			return rec:data()
		end
	end
	return nil
end

-- Asked for inside a step (enter), the recording starts at the end of that step (plunge.record).
local function startRecording(self: any, session: common.Session)
	stopRecording(session)
	local game = self.game
	if not session.viewer and game._tap == nil and not game._tapPending then
		session.rec = plunge.record(self.game, { from = "here", every = 0 })
	end
end

function M.define(game: plunge.Game, session: common.Session)
	local level = game:scene("level")
	level.particles = PARTICLES
	level.lighting = { ambient = 0.9, rings = 3, tint = 0.18, color = "#07050c" }

	function level.enter(self: plunge.Scene, params: any)
		local p: any = if type(params) == "table" then params else {}
		local room: number = if type(p.room) == "number" and common.ROOMS[p.room] ~= nil then p.room else 1
		local def = common.ROOMS[room]
		self.room = room
		self.hp = if type(p.hp) == "number" then p.hp else common.MAX_HP
		self.coins = if type(p.coins) == "number" then p.coins else 0
		self.time = if type(p.time) == "number" then p.time else 0
		self.kills = if type(p.kills) == "number" then p.kills else 0
		self.keys = 0
		self.fx, self.fy = 0, -1
		self.attack, self.cool, self.swing = 0, 0, 0
		self.invuln, self.invulnEnd = false, 0
		self.dying, self.dieAt = false, 0
		say(self, def.title)
		self.lighting.ambient = def.ambient
		self.paths.budget = PATH_BUDGET
		self._map = self:tilemap(def.map, ENTER_MAP)
		self.camera:follow(self.hero, FOLLOW)
		self.camera:clampTo(0, 0, self._map.width, self._map.height)
		self.audio:music("music_level", { fade = 1 })
		if room == 1 then
			-- A fresh run: forget keys still held from the title (the recording starts from here, so the
			-- run and its replay see the same input), then record.
			self.input:reset()
			startRecording(self, session)
		end
	end

	function level.exit(self: plunge.Scene)
		local leaving = self.leaving
		if leaving == "next" then
			return -- on to the next room: the recording goes on
		end
		local data = stopRecording(session)
		if data ~= nil and (leaving == "win" or leaving == "lose") then
			session.last = { data = data, result = leaving }
		end
	end

	-- After a hot reload (or when a replay restores the recorded start): the path budget and the timers
	-- live outside the snapshot or hold functions, so they are made again here. Entities, the map,
	-- camera, lights, particles and entity tweens come back through their features; the map is only
	-- loaded here if the tilemap feature did not bring it back.
	function level.restored(self: plunge.Scene, _state: any)
		local maps: any = self._tilemaps
		if maps ~= nil and maps[1] ~= nil then
			self._map = maps[1]
		else
			self._map = self:tilemap(common.ROOMS[self.room].map, RELOAD_MAP)
		end
		self.paths.budget = PATH_BUDGET
		self.leaving = nil -- a scene switch that was pending is not part of a snapshot
		-- A reloaded game has no recording of this run yet: record the rest of it from here.
		if session.rec == nil then
			startRecording(self, session)
		end
		if self.dying then
			self.timers:after({ ticks = math.max(1, self.dieAt - self.ticks) }, lose(self))
		elseif self.invuln then
			local left = self.invulnEnd - self.ticks
			if left >= 1 then
				self.timers:after({ ticks = left }, endInvuln(self))
			else
				endInvuln(self)()
			end
		end
	end

	function level.step(self: plunge.Scene, dt: number)
		if self.leaving ~= nil then
			return
		end
		local input = self.input
		if input:pressed("pause") or blurred(input) then
			self.audio:play("menu_ok")
			self.game:push("pause")
			return
		end
		self.time += 1
		if self.hintT > 0 then
			self.hintT -= 1
		end
		if self.dying then
			return
		end
		moveHero(self, dt)
		swingSword(self)
		stepEnemies(self, dt)
		touchEnemies(self)
		if self.dying then
			return
		end
		pickups(self)
		doors(self)
		if self.invuln then
			self.hero.visible = (self.ticks // 4) % 2 == 0
		end
	end

	-- A controller unplugged mid-run pauses the game.
	function level.onPad(self: plunge.Scene, _n: number, connected: boolean, _name: string?)
		if not connected and self.leaving == nil then
			self.game:push("pause")
		end
	end

	local hudScene: any = nil
	local function purse(g: any)
		local s = hudScene
		g:icon("coin", "pix/coin")
		g:text("coins", common.count(s.coins))
		g:icon("keyicon", "pix/key")
		g:text("keys", common.count(s.keys))
	end

	function level.hud(self: plunge.Scene, hud: plunge.Hud)
		hud:bar("hp", self.hp, common.MAX_HP, HEARTS)
		hudScene = self
		hud:group("purse", PURSE, purse)
		if self.hintT > 0 then
			hud:text("hint", self.hint, HINT)
		end
	end
end

-- Tuning, for the game's tests.
M.ENEMIES = ENEMIES
M.COOLDOWN = COOLDOWN
M.INVULN_TICKS = INVULN_TICKS
M.DIE_TICKS = DIE_TICKS
M.LOCKED = LOCKED
M.PIP_OFF = PIP_OFF

return M
