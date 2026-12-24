--!strict
-- Feature 1, the game loop: fixed steps, pause and single-step. A counter ticks once per step and a box
-- moves one pixel per step along a track; a square spins a fixed angle per step. P pauses through
-- game:pause() (no steps run, whatever real time passes) and resumes; N runs exactly one step while
-- paused (game:step()). Both work while paused because kit.hookKeys hands key presses to onKeyNow.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local TRACK_X = 20 -- the box runs from x = 20 to 299, then wraps
local TRACK_LEN = 280


local page: kit.Page = {
	feature = 1,
	title = "Game loop",
	scene = "g_loop",
	hint = "P pause/resume  N one step",
	define = function(game: plunge.Game)
		local s = game:scene("g_loop")

		function s.enter(self: plunge.Scene)
			self.stepsRun = 0 -- steps this scene has run
			self.atPause = 0 -- count when P paused
			self.single = 0 -- single steps run while paused
			self:spawn("track", { layer = "bg", x = TRACK_X + TRACK_LEN / 2, y = 130, rect = { w = TRACK_LEN + 16, h = 4, fill = kit.LINE, radius = 2 } })
			self.box = self:spawn("box", { x = TRACK_X, y = 120, rect = { w = 12, h = 12, fill = kit.RED, radius = 2 } })
			self.spinner = self:spawn("spinner", { x = 160, y = 72, rect = { w = 36, h = 36, fill = kit.GOLD } })
			self:spawn("hub", { parent = self.spinner, rect = { w = 8, h = 8, fill = kit.INK } })
		end

		function s.step(self: plunge.Scene, _dt: number)
			local count: number = self.stepsRun + 1
			self.stepsRun = count
			self.box.x = TRACK_X + count % TRACK_LEN
			self.spinner.rotation = count * math.pi / 60 -- half a turn per second at 60 steps/s
			if self.input:pressed("pause") then
				self.atPause = count
				self.game:pause()
			end
		end

		-- Keys while paused (kit.hookKeys calls this between steps): P resumes, N runs one step.
		-- Returns true to swallow the key.
		s.onKeyNow = function(self: plunge.Scene, key: string): boolean
			if not self.game.paused then
				return false
			end
			if key == "p" then
				self.game:resume()
				return true
			elseif key == "n" then
				self.single += 1
				self.game:step()
				return true
			end
			return false
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local g = self.game
			hud:text("g-loop-steps", `steps={self.stepsRun}`, kit.TOP_RIGHT)
			hud:text("g-loop-paused", `paused={kit.yes(g.paused)}`, kit.TOP_RIGHT)
			if self.atPause > 0 then
				hud:text("g-loop-since", `since pause={self.stepsRun - self.atPause}`, kit.TOP_RIGHT)
			end
			hud:text("g-loop-single", `single steps={self.single}`, kit.TOP_RIGHT)
			hud:text("g-loop-rate", `rate={g.rate}/s`, kit.TOP_RIGHT)
		end
	end,
}

return page
