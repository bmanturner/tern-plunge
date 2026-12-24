--!strict
-- The level ("level"): the map from maps/pf_level.tmx with its Spawns object layer (hero start, coins,
-- walkers, spikes, the one-way ledge, the moving platform, checkpoints, the flag pole), the hero's control,
-- touches (coins, stomps, hazards, checkpoints, the flag), deaths and respawns, the win sequence and the
-- HUD (hearts, time, coins).
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")
local hero = require("./pf_hero")

local play = {}

local LIVES = 3
local RESPAWN = 70 -- steps from a death to the respawn (or the game over)
local INVULN = 90 -- steps of blinking after a respawn
local WIN_DELAY = 80 -- steps from touching the flag pole to the result screen
local BANNER_STEPS = 90
local POP_STEPS = 24 -- a collected coin rises and vanishes over this many steps
local WALK = 30 -- walker speed, px/s
local QBLOCK, USED = 11, 10 -- Ground tile ids (1-based): the ? block and the spent block
local T = common.TILE

local FOLLOW: { [string]: any } = { lerp = 0.15, deadzone = { 32, 48 }, offset = { 0, -16 } }
local HEARTS: { [string]: any } =
	{ at = "top-left", icons = { full = "pf_tiles/heart", empty = "pf_tiles/heart_empty" } }
local TIME_TEXT: { [string]: any } = { at = "top" }
local PURSE: { [string]: any } = { at = "top-right" }
local BANNER: { [string]: any } = { at = "top", class = "pf-gold" }
local REPLAY: { [string]: any } = { at = "bottom", class = "pf-replay" }
local BUMP_XS = { 0, -5, 5 }

-- Spawning ------------------------------------------------------------------------------------------------

-- The moving platform: a static one-way body moved by a looping tween (physics carries what stands on
-- it), drawn by child entities (scene tree): one platform tile per cell and a sprout riding along.
local function spawnLift(self: plunge.Scene, obj: any)
	local props: any = obj.properties or {}
	local travel: number = tonumber(props.travel) or 72
	local period: number = tonumber(props.period) or 2.2
	local w: number = obj.width
	local x: number = obj.x + w / 2
	local lift = self:spawn("lift", {
		x = x,
		y = obj.y + T / 2,
		body = { w = w, h = 8, oy = -5, static = true, oneWay = true }, -- hitbox top = the tiles' top
	})
	local n = w // T
	for i = 0, n - 1 do
		local frame = if i == 0 then "plat_l" elseif i == n - 1 then "plat_r" else "plat_m"
		self:spawn("liftpiece", { parent = lift, x = -w / 2 + T / 2 + i * T, y = 0, sprite = "pf_tiles/" .. frame })
	end
	self:spawn("liftsprout", { parent = lift, x = w / 2 - T / 2, y = -T, sprite = "pf_tiles/sprout" })
	self.tweens:to(lift, period, { x = x + travel }, { ease = "inOutSine", yoyo = true, loop = true })
end

-- The flag pole: a parent at the pole's foot with the pole pieces and the flag as children. The flag
-- starts low and is raised by a tween when the hero touches the pole.
local function spawnGoal(self: plunge.Scene, obj: any)
	local h: number = obj.height
	local foot: number = obj.y + h
	local goal = self:spawn("goal", { x = obj.x + T / 2, y = foot, hitbox = { w = 6, h = h, ox = -5, oy = -h / 2 } })
	local n = h // T - 1
	for i = 1, n do
		self:spawn("pole", { parent = goal, x = 0, y = T / 2 - i * T, sprite = "pf_tiles/pole" })
	end
	self.flag = self:spawn("flag", { parent = goal, x = 0, y = T / 2 - 2 * T, sprite = "pf_tiles/flag" })
	self.flagTop = T / 2 - (n + 1) * T
	self.goal = goal
end

local function spawnWorld(self: plunge.Scene)
	local map = self.map
	local start: { x: number, y: number } = { x = 40, y = map.height - 2 * T }
	local checkpoints = 0
	for _, obj in map:objects() do
		local kind: string = obj.type
		local x: number, y: number, w: number, h: number = obj.x, obj.y, obj.width, obj.height
		if kind == "hero" then
			start = { x = x + w / 2, y = y + h }
		elseif kind == "coin" then
			self:spawn("coin", { x = x + w / 2, y = y + h / 2, sprite = "pf_tiles/coin_spin", hitbox = { r = 5 } })
			self.totalCoins += 1
		elseif kind == "walker" then
			self:spawn("walker", {
				x = x + w / 2,
				y = y + h - 7,
				sprite = { atlas = "pf_chars", anim = "walk", oy = 17 }, -- frame bottom on the hitbox bottom
				body = { w = 14, h = 14 },
				dir = -1,
				left = x + 7, -- patrol: the object's rectangle
				right = x + w - 7,
				dead = false,
			})
		elseif kind == "spikes" then
			for i = 0, w // T - 1 do
				self:spawn("spike", {
					x = x + i * T + T / 2,
					y = y + T / 2,
					sprite = "pf_tiles/spikes",
					hitbox = { w = 14, h = 7, oy = 5 },
				})
			end
		elseif kind == "ledge" then
			-- a one-way platform (drawn by the Decor tiles): solid from above only
			self:spawn("ledge", { x = x + w / 2, y = y + 2, hitbox = { w = w, h = 4 }, oneWay = true })
		elseif kind == "lift" then
			spawnLift(self, obj)
		elseif kind == "checkpoint" then
			checkpoints += 1
			self:spawn("checkpoint", {
				x = x + w / 2,
				y = y + h / 2,
				sprite = "pf_tiles/sign",
				hitbox = { w = 12, h = 18 },
				index = checkpoints,
				on = false,
			})
		elseif kind == "goal" then
			spawnGoal(self, obj)
		end
	end
	for ty = 0, map.rows - 1 do
		for tx = 0, map.cols - 1 do
			if map:tileAt("Ground", tx, ty) == QBLOCK then
				self.totalCoins += 1
			end
		end
	end
	self.start = start
	self.checkpoint = { x = start.x, y = start.y }
	-- last, so the hero draws over everything else in "world"
	self.hero = hero.spawn(self, start.x, start.y)
end

-- Events --------------------------------------------------------------------------------------------------

local function banner(self: plunge.Scene, text: string)
	self.banner = text
	self.bannerUntil = self.ticks + BANNER_STEPS
end

-- A coin: +1, a coin that pops up and vanishes (a tween; its `life` counts down in step), sparkles.
local function collect(self: plunge.Scene, x: number, y: number)
	self.coins += 1
	local p = self:spawn("pop", { layer = "fx", x = x, y = y - 4, sprite = "pf_tiles/coin", life = POP_STEPS })
	self.tweens:to(p, { ticks = POP_STEPS }, { y = y - 24 }, { ease = "outQuad" })
	self.particles:burst("sparkle", x, y)
	self.audio:play("coin", { pitchVar = 0.04 })
end

-- The hero's head hit something: a ? block above gives its coin and turns into a spent block.
local function bump(self: plunge.Scene, e: any)
	local map = self.map
	for _, dx in BUMP_XS do
		local tx, ty = map:toTile(e.x + dx, e.y - hero.H / 2 - 2)
		if map:tileAt("Ground", tx, ty) == QBLOCK then
			map:setTile("Ground", tx, ty, USED)
			local wx, wy = map:toWorld(tx, ty)
			collect(self, wx + T / 2, wy - T / 2)
			self.audio:play("bump")
			return
		end
	end
end

local function gameOver(self: plunge.Scene)
	self.game:go("over", { time = self.time, coins = self.coins, total = self.totalCoins, fade = common.FADE })
end

local function respawn(self: plunge.Scene)
	self.respawnDue = nil
	if self.lives <= 0 then
		gameOver(self)
		return
	end
	local e = self.hero
	local cp = self.checkpoint
	e.x = cp.x
	e.y = cp.y - hero.H / 2
	e.vx, e.vy = 0, 0
	e.dead = false
	e.buffer = 0
	e.hitbox = { w = hero.W, h = hero.H }
	e.sprite.flipY = false
	e:state("idle", { force = true })
	e.invuln = INVULN
	self.camera:follow(e, FOLLOW)
	self.game.post:dissolve(0.4)
	self.particles:burst("poof", e.x, e.y)
	self.audio:play("respawn")
end

-- A life lost: the hero flashes, flips and drops out of the world (no hitbox); a timer respawns it at the
-- last checkpoint, or ends the run when no lives are left.
local function die(self: plunge.Scene, fell: boolean)
	local e = self.hero
	if e.dead or self.finished then
		return
	end
	e.dead = true
	e.hitbox = nil
	e.buffer = 0
	e.invuln = 0
	e.visible = true
	self.lives -= 1
	e:state("hurt", { force = true })
	e:setTint("flash", 12)
	e.sprite.flipY = true
	e.vx = 0
	e.vy = if fell then 0 else -260
	self.camera:unfollow()
	self.camera:shake(if fell then 2 else 4, 16)
	self.game.post:pulse("brightness", { from = 1.5, seconds = 0.3, ease = "outQuad" })
	self.audio:play(if fell then "fall" else "hurt")
	self.respawnDue = self.ticks + RESPAWN
	self.timers:after({ ticks = RESPAWN }, function()
		respawn(self)
	end)
end

local function defeat(self: plunge.Scene, w: any)
	w.dead = true
	w.hitbox = nil -- falls out of the world, upside down
	w.vx, w.vy = 0, -120
	w.sprite.flipY = true
	w.sprite.speed = 0
	self.stomps += 1
	self.particles:burst("poof", w.x, w.y)
	self.audio:play("stomp")
	self.camera:shake(2, 8)
end

local function activate(self: plunge.Scene, cp: any)
	cp.on = true
	self.checkpoint = { x = cp.x, y = cp.y + T / 2 }
	self.particles:burst("sparkle", cp.x, cp.y - 6)
	self.audio:play("checkpoint")
	self.tweens:to(cp, { ticks = 8 }, { y = cp.y - 4 }, { ease = "outQuad", yoyo = true })
	banner(self, "CHECKPOINT")
end

-- The flag pole: the run is over; the flag goes up (tween), confetti, the music fades; the result
-- screen follows WIN_DELAY steps later.
local function finish(self: plunge.Scene)
	self.finished = true
	self.winDue = self.ticks + WIN_DELAY
	local e = self.hero
	e.vx = 0
	e.buffer = 0
	self.tweens:to(self.flag, 0.9, { y = self.flagTop }, { ease = "outCubic" })
	local gx, gy = self.goal:world()
	self.particles:burst("confetti", gx, gy - 70)
	self.audio:play("flag")
	self.audio:stopMusic({ fade = 0.5 })
	banner(self, "GOAL!")
end

-- Records the finished run in the save data; returns the result screen's params.
local function win(self: plunge.Scene): { [string]: any }
	local save = self.save
	local time: number = self.time
	local best: number = save.bestTime or 0
	local newBest = best <= 0 or time < best
	if newBest then
		save.bestTime = time
	end
	if self.coins > (save.bestCoins or 0) then
		save.bestCoins = self.coins
	end
	save.wins = (save.wins or 0) + 1
	return {
		time = time,
		coins = self.coins,
		total = self.totalCoins,
		best = save.bestTime,
		newBest = newBest,
		fade = common.FADE,
	}
end

-- Touches, checked against the positions physics left at the end of the last step.
local function touch(self: plunge.Scene, e: any, input: plunge.Input)
	for _, coin in self:overlaps(e, "coin") do
		coin:remove()
		collect(self, coin.x, coin.y)
	end
	local stomped = false
	for _, w in self:overlaps(e, "walker") do
		if not w.dead then
			-- falling with the feet near its top: a stomp; anything else hurts
			if e.vy > 0 and e.y + hero.H / 2 - (w.y - 7) <= 8 then
				defeat(self, w)
				stomped = true
			elseif e.invuln <= 0 then
				die(self, false)
				return
			end
		end
	end
	if stomped then
		e.vy = -(if input:held("jump") then hero.STOMP_HELD else hero.STOMP)
	end
	if e.invuln <= 0 and self:firstOverlap(e, "spike") ~= nil then
		die(self, false)
		return
	end
	for _, cp in self:overlaps(e, "checkpoint") do
		if not cp.on then
			activate(self, cp)
		end
	end
	if self:firstOverlap(e, "goal") ~= nil then
		finish(self)
	end
end

local function updateWalkers(self: plunge.Scene)
	local bottom: number = self.map.height + 40
	for _, w in self:each("walker") do
		if w.dead then
			if w.y > bottom then
				w:remove()
			end
		else
			local dir: number = w.dir
			local body = w.body
			if body.onWall == dir then
				dir = -dir
			elseif body.grounded and not self:solidAt(w.x + dir * 9, w.y + 9) then
				dir = -dir -- a ledge ahead
			end
			if w.x <= w.left then
				dir = 1
			elseif w.x >= w.right then
				dir = -1
			end
			w.dir = dir
			w.vx = dir * WALK
			w.sprite.flipX = dir > 0
		end
	end
end

local function updatePops(self: plunge.Scene)
	for _, p in self:each("pop") do
		p.life -= 1
		if p.life <= 0 then
			p:remove()
		end
	end
end

-- The scene -----------------------------------------------------------------------------------------------

function play.define(game: plunge.Game, ctx: common.Ctx)
	local scene = game:scene("level")

	function scene.enter(self: plunge.Scene)
		self.map = common.map(self)
		common.backdrop(self)
		self.time = 0 -- steps played (the clock in the HUD)
		self.coins = 0
		self.totalCoins = 0
		self.lives = LIVES
		self.stomps = 0
		self.finished = false
		self.banner = ""
		self.bannerUntil = 0
		spawnWorld(self)
		self.camera:follow(self.hero, FOLLOW)
		self.camera:clampTo(0, 0, self.map.width, self.map.height)
		self.audio:music("music_level", { fade = 0.5 })
		self.save.runs = (self.save.runs or 0) + 1
	end

	-- Hot reload: the map (with its spent ? blocks), the sky, bodies, sprites, the hero's state machine,
	-- particles, the camera and tweens on entities come back by themselves; a pending respawn timer (a
	-- callback) is made again here.
	function scene.restored(self: plunge.Scene, _state: any)
		local due = self.respawnDue
		if type(due) == "number" then
			self.timers:after({ ticks = math.max(1, due - self.ticks) }, function()
				respawn(self)
			end)
		end
	end

	function scene.step(self: plunge.Scene, dt: number)
		local e = self.hero
		local input = self.input
		if input:pressed("pause") and not self.finished then
			self.game:push("pause")
			return
		end
		if not self.finished then
			self.time += 1
		end
		updatePops(self)
		updateWalkers(self)
		if not e.dead and not self.finished then
			local body = e.body
			if body.onCeiling then
				bump(self, e)
			end
			if body.landed and self.ticks > 2 then
				self.particles:burst("dust", e.x, e.y + hero.H / 2, { count = 5 })
				self.audio:play("land", { vol = 0.6, gap = 6 })
			end
			if hero.control(e, input, dt) then
				self.audio:play("jump", { pitchVar = 0.03 })
				self.particles:burst("dust", e.x, e.y + hero.H / 2, { count = 4 })
			end
			-- the level's sides are walls
			local mapW: number = self.map.width
			local half = hero.W / 2
			if e.x < half then
				e.x = half
				e.vx = math.max(e.vx, 0)
			elseif e.x > mapW - half then
				e.x = mapW - half
				e.vx = math.min(e.vx, 0)
			end
			touch(self, e, input)
			if not e.dead and e.y - hero.H / 2 > self.map.height then
				die(self, true) -- fell into a pit
			end
		end
		if not e.dead then
			if e.invuln > 0 then
				e.invuln -= 1
				e.visible = e.invuln == 0 or (e.invuln // 4) % 2 == 0
			end
			hero.animate(e)
		end
		common.scrollSky(self)
		-- The result screens. The switch applies at the next step; asking again each step keeps it
		-- when a hot reload dropped a pending switch.
		local due = self.winDue
		if type(due) == "number" and self.ticks >= due then
			if self.outcome == nil then
				self.outcome = win(self)
			end
			self.game:go("win", self.outcome)
		elseif e.dead and self.lives <= 0 and self.respawnDue == nil then
			gameOver(self)
		end
	end

	-- A controller that goes away mid-run pauses the game.
	function scene.onPad(self: plunge.Scene, _n: number, connected: boolean, _name: string?)
		if not connected and not self.finished then
			self.game:push("pause")
		end
	end

	function scene.hud(self: plunge.Scene, hud: plunge.Hud)
		hud:bar("lives", self.lives, LIVES, HEARTS)
		hud:text("time", common.clock(self.time, self.game.rate), TIME_TEXT)
		local icon = hud:icon("purse-icon", "pf_tiles/coin")
		local count = hud:text("coins", string.format("×%02d", self.coins))
		hud:group("purse", PURSE, { icon, count })
		if self.ticks < self.bannerUntil then
			hud:text("banner", self.banner, BANNER)
		end
		local watching = ctx.flow.watching
		if watching ~= nil and not watching.done then
			hud:text("replay", "REPLAY", REPLAY)
		end
	end
end

return play
