--!strict
-- The menu scenes: pause (pushed over a level), settings (pushed over the title or the pause menu), and
-- the two ends of a run, win and game over, which show the result and offer the replay.
local plunge = require("../../../engine/src/plunge")
local common = require("./dg_common")

local M = {}

local PAUSE_ITEMS = {
	{ id = "resume", text = "Resume" },
	{ id = "settings", text = "Settings" },
	{ id = "restart", text = "Restart run" },
	{ id = "quit", text = "Quit to title" },
}

local DIM = { w = 320, h = 180, fill = "#0a081099" }
local RESULT = { at = "top", y = 4 }
local MENU_AT = "bottom"

-- A translucent veil over everything below (its own layer, so no camera moves it).
local function dim(self: any)
	self:spawn("dim", { x = 160, y = 90, layer = "dim", rect = DIM })
end

local function resultItems(session: common.Session, again: string): { any }
	return {
		{ id = "watch", text = "Watch replay", disabled = session.last == nil },
		{ id = "again", text = again },
		{ id = "title", text = "Title" },
	}
end

local function newRun(self: any)
	if self.save:ready() then
		self.save.runs += 1
	end
	self.game:go("level", { room = 1, fade = 0.6 })
end

-- The win and game-over screens share their shape: a result panel at the top, the hero in the middle,
-- the menu at the bottom.
local function defineResult(game: plunge.Game, session: common.Session, name: string, cfg: { [string]: any })
	local scene = game:scene(name)
	scene.particles = cfg.particles

	local function makeMenu(self: any, saved: any)
		self.m = common.menu(self, name, { items = resultItems(session, cfg.again), at = MENU_AT }, saved)
	end

	function scene.enter(self: plunge.Scene, params: any)
		local p: any = if type(params) == "table" then params else {}
		self.res = {
			time = if type(p.time) == "number" then p.time else 0,
			coins = if type(p.coins) == "number" then p.coins else 0,
			kills = if type(p.kills) == "number" then p.kills else 0,
			room = if type(p.room) == "number" then p.room else 1,
			best = p.best == true,
		}
		makeMenu(self, nil)
		self:spawn("hero", {
			x = 160,
			y = 96,
			sx = 3,
			sy = 3,
			rotation = cfg.rotation,
			sprite = { atlas = "dgn", anim = cfg.anim, ox = 8, oy = 8 },
		})
		self.particles:emitter(cfg.emitter, { x = 160, y = cfg.emitY, rate = cfg.rate })
		if not p.quiet then
			self.audio:music(cfg.music, { loop = false, fade = 0.3 })
		end
	end

	function scene.restored(self: plunge.Scene, state: any)
		makeMenu(self, state.m)
	end

	function scene.step(self: plunge.Scene, _dt: number)
		local m = self.m
		common.menuSounds(self, m, "sel")
		for _, id in m:chosen() do
			self.audio:play("menu_ok")
			if id == "watch" then
				self.game:go("watch", { back = name, res = self.res, fade = 0.4 })
			elseif id == "again" then
				newRun(self)
			elseif id == "title" then
				self.game:go("title", { fade = 0.6 })
			end
		end
	end

	function scene.hud(self: plunge.Scene, hud: plunge.Hud)
		local res = self.res
		local rate = self.game.rate
		local save = self.save
		hud:panel("result", { at = RESULT.at, y = RESULT.y, title = cfg.title }, function(h: any)
			h:text("r-time", `Time {common.formatTime(res.time, rate)}`)
			h:text("r-coins", `Coins {res.coins}/{common.TOTAL_COINS}  ·  Foes {res.kills}`)
			if cfg.win then
				local best = if res.best
					then "New best time!"
					elseif save.bestTicks > 0 then `Best {common.formatTime(save.bestTicks, rate)}`
					else ""
				if best ~= "" then
					h:text("r-best", best)
				end
			else
				local room = common.ROOMS[res.room]
				h:text("r-room", `Fell in {if room ~= nil then room.title else "the dark"}`)
			end
		end)
	end
end

function M.define(game: plunge.Game, session: common.Session)
	-- Pause: pushed over the level, which stops stepping (its tweens, particles, flicker and searches
	-- freeze with it) while the fixed-step loop keeps running this menu.
	local pause = game:scene("pause")
	pause.layers = { "dim" }

	local function pauseMenu(self: any, saved: any)
		self.m = common.menu(self, "pause", { title = "Paused", items = PAUSE_ITEMS }, saved)
	end

	function pause.enter(self: plunge.Scene)
		dim(self)
		pauseMenu(self, nil)
	end

	function pause.restored(self: plunge.Scene, state: any)
		pauseMenu(self, state.m)
	end

	function pause.resume(self: plunge.Scene)
		self.m:show()
	end

	function pause.step(self: plunge.Scene, _dt: number)
		local m = self.m
		common.menuSounds(self, m, "sel")
		if self.input:pressed("pause") or m:back() then
			self.audio:play("menu_back")
			self.game:pop()
			return
		end
		for _, id in m:chosen() do
			self.audio:play("menu_ok")
			if id == "resume" then
				self.game:pop()
			elseif id == "settings" then
				m:hide() -- one menu at a time: it comes back when settings pops (resume)
				self.game:push("settings")
			elseif id == "restart" then
				newRun(self)
			elseif id == "quit" then
				self.game:go("title", { fade = 0.6 })
			end
		end
	end

	-- Settings: CRT filter, music and effect volumes; applied at once and kept in the save.
	local settings = game:scene("settings")
	settings.layers = { "dim" }

	local function settingsMenu(self: any, saved: any)
		self.m = common.menu(self, "settings", { title = "Settings", items = common.settingsItems(self.save) }, saved)
	end

	function settings.enter(self: plunge.Scene)
		dim(self)
		settingsMenu(self, nil)
	end

	function settings.restored(self: plunge.Scene, state: any)
		settingsMenu(self, state.m)
	end

	function settings.step(self: plunge.Scene, _dt: number)
		local m = self.m
		common.menuSounds(self, m, "sel")
		for _, id in m:changed() do
			local v = m:value(id)
			if id == "crt" then
				self.save.crt = v == true
				self.game.post:preset("crt", v == true)
			elseif id == "music" then
				self.save.music = v
				self.audio:volume("music", v)
			elseif id == "sfx" then
				self.save.sfx = v
				self.audio:volume("sfx", v)
			end
		end
		local leave = self.input:pressed("pause") or m:back()
		for _, id in m:chosen() do
			if id == "back" then
				leave = true
			end
		end
		if leave then
			self.audio:play("menu_back")
			self.game:pop()
		end
	end

	defineResult(game, session, "win", {
		title = "YOU ESCAPED!",
		win = true,
		again = "Play again",
		anim = "hero_walk",
		rotation = 0,
		music = "music_win",
		emitter = "confetti",
		emitY = 64,
		rate = 30,
		particles = {
			confetti = {
				life = { 0.8, 1.4 },
				speed = { 40, 90 },
				angle = { 200, 340 },
				gravity = 90,
				size = { 1, 2 },
				colors = { "#f4d35e", "#ff8f3a", "#7ee07a", "#6ac8ff", "#ffffff" },
				layer = "fx",
			},
		},
	})

	defineResult(game, session, "gameover", {
		title = "YOU FELL",
		win = false,
		again = "Try again",
		anim = "hero_idle",
		rotation = math.pi / 2,
		music = "music_lose",
		emitter = "smoke",
		emitY = 104,
		rate = 10,
		particles = {
			smoke = {
				life = { 0.8, 1.6 },
				speed = { 6, 16 },
				angle = { 250, 290 },
				size = { 2, 4 },
				colors = { "#6c6280", "#4a4258", "#8a7f9c" },
				fade = "alpha",
				layer = "fx",
			},
		},
	})
end

return M
