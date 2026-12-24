--!strict
-- Feature 8, scenes: a small title -> level -> game over loop of switchable states. Each scene counts
-- its enter() and exit() calls (in a table owned by this game, since every entry is a fresh instance)
-- and the HUD shows the counts and the stack. Enter starts the level, P pushes a pause overlay on top of
-- it (the level stops stepping but still draws) and pops it, Space ends the level with its score, and
-- Enter on game over returns to the title.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local TITLE, LEVEL, OVER, PAUSE = "g_scenes", "g_level", "g_over", "g_pause"
local SHORT: { [string]: string } = { [TITLE] = "title", [LEVEL] = "level", [OVER] = "over", [PAUSE] = "pause" }
local ORDER = { TITLE, LEVEL, OVER, PAUSE }

local PAUSED: { [string]: any } = { at = "bottom", class = "g-sel" }

local page: kit.Page = {
	feature = 8,
	title = "Scenes",
	scene = TITLE,
	scenes = { TITLE, LEVEL, OVER },
	hint = "Enter start  P pause  Space end",
	define = function(game: plunge.Game)
		local counts: { [string]: { enter: number, exit: number } } = {}
		for _, name in ORDER do
			counts[name] = { enter = 0, exit = 0 }
		end
		local live: { string } = {} -- this page's scenes on the stack, bottom first
		local function count(name: string, what: string)
			local c = counts[name]
			if what == "enter" then
				c.enter += 1
				table.insert(live, SHORT[name])
			else
				c.exit += 1
				local i = table.find(live, SHORT[name])
				if i ~= nil then
					table.remove(live, i)
				end
			end
		end
		-- Every scene of the page keeps `self.book`, a reference to the counts and the stack list, so they are
		-- in its snapshot; after a hot reload (a new game, whose counts start at zero) they are copied back.
		local book = { counts = counts, live = live }
		local function restoredBook(_self: plunge.Scene, state: any)
			local saved = if type(state) == "table" then state.book else nil
			if type(saved) ~= "table" then
				return
			end
			for name, c in saved.counts or {} do
				if counts[name] ~= nil then
					counts[name].enter = c.enter
					counts[name].exit = c.exit
				end
			end
			table.clear(live)
			for _, name in saved.live or {} do
				table.insert(live, name)
			end
		end

		local function hudCounts(hud: plunge.Hud)
			for _, name in ORDER do
				local c = counts[name]
				hud:text(`g-sc-{SHORT[name]}`, `{SHORT[name]} in={c.enter} out={c.exit}`, kit.TOP_RIGHT)
			end
			hud:text("g-sc-stack", `stack={table.concat(live, ">")}`, kit.TOP_RIGHT)
		end

		local title = game:scene(TITLE)
		title.clear = "#24304a"
		function title.enter(self: plunge.Scene)
			count(TITLE, "enter")
			self.book = book
			self:spawn("logo", { x = 160, y = 80, rect = { w = 60, h = 30, fill = kit.GOLD, radius = 4 } })
		end
		title.restored = restoredBook
		function title.exit(_self: plunge.Scene)
			count(TITLE, "exit")
		end
		function title.step(self: plunge.Scene, _dt: number)
			if self.input:pressed("ok") then
				self.game:go(LEVEL)
			end
		end
		function title.hud(_self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-sc-banner", "TITLE: Enter to play", kit.CENTER)
			hudCounts(hud)
		end

		local level = game:scene(LEVEL)
		level.clear = "#1e3a2a"
		function level.enter(self: plunge.Scene)
			count(LEVEL, "enter")
			self.book = book
			self.score = 0
			self.runner = self:spawn("runner", { x = 40, y = 120, rect = { w = 12, h = 12, fill = kit.GREEN, radius = 2 } })
		end
		level.restored = restoredBook
		function level.exit(_self: plunge.Scene)
			count(LEVEL, "exit")
		end
		function level.step(self: plunge.Scene, dt: number)
			self.score += 1
			local r = self.runner
			r.x = 40 + (r.x - 40 + 80 * dt) % 240
			if self.input:pressed("pause") then
				self.game:push(PAUSE)
			elseif self.input:pressed("action") then
				self.game:go(OVER, { score = self.score })
			end
		end
		function level.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-sc-banner", `LEVEL: score {self.score}`, kit.CENTER)
			hudCounts(hud)
		end

		local pause = game:scene(PAUSE)
		function pause.enter(self: plunge.Scene)
			count(PAUSE, "enter")
			self.book = book
			self:spawn("dim", { layer = "ui", x = 160, y = 90, rect = { w = 320, h = 180, fill = "#0008" } })
		end
		pause.restored = restoredBook
		function pause.exit(_self: plunge.Scene)
			count(PAUSE, "exit")
		end
		function pause.step(self: plunge.Scene, _dt: number)
			if self.input:pressed("pause") then
				self.game:pop()
			end
		end
		function pause.hud(_self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-sc-paused", "PAUSED: P to resume", PAUSED)
		end

		local over = game:scene(OVER)
		over.clear = "#3a1e24"
		function over.enter(self: plunge.Scene, params: any)
			count(OVER, "enter")
			self.book = book
			self.score = if params ~= nil then params.score else 0
		end
		over.restored = restoredBook
		function over.exit(_self: plunge.Scene)
			count(OVER, "exit")
		end
		function over.step(self: plunge.Scene, _dt: number)
			if self.input:pressed("ok") then
				self.game:go(TITLE)
			end
		end
		function over.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-sc-banner", `GAME OVER: score {self.score}, Enter`, kit.CENTER)
			hudCounts(hud)
		end
	end,
}

return page
