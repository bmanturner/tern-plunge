--!strict
-- Feature 17, debug tools: F1 shows the overlay (hitbox outlines of every shape, drawn on top, and the
-- counters pill), F2 hides or shows the outlines, F3 pauses and resumes, F4 runs exactly one step.
-- The keys act the moment they arrive, so they work while paused, and work on every page. Here a few
-- shapes with box and circle hitboxes orbit, so the outlines and single steps are easy to see.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local page: kit.Page = {
	feature = 17,
	title = "Debug tools",
	scene = "g_debug",
	hint = "F1 overlay  F2 hitboxes  F3 pause  F4 step",
	define = function(game: plunge.Game)
		local s = game:scene("g_debug")

		function s.enter(self: plunge.Scene)
			self.stepsRun = 0
			self.shapes = {}
			for i = 0, 5 do
				local box = i % 2 == 0
				table.insert(self.shapes, self:spawn("shape", {
					phase = i * math.pi / 3,
					hitbox = if box then { w = 14, h = 14 } else { r = 7 },
					rect = { w = 14, h = 14, fill = if box then kit.BLUE else kit.GREEN, radius = if box then 2 else 7 },
				}))
			end
			self.hero = self:spawn("hero", { x = 160, y = 96, sprite = "chars/idle", hitbox = { w = 14, h = 20, oy = 2 } })
		end

		function s.step(self: plunge.Scene, _dt: number)
			self.stepsRun += 1
			local t = self.stepsRun / 60
			for _, e in self.shapes do
				e.x = 160 + math.cos(t + e.phase) * 70
				e.y = 96 + math.sin(t + e.phase) * 40
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local dbg = self.debugtools
			hud:text("g-db-overlay", `overlay={if dbg.enabled then "on" else "off"} hitboxes={if dbg.showHitboxes then "on" else "off"}`, kit.TOP_LEFT)
			hud:text("g-db-paused", `paused={kit.yes(self.game.paused)} single steps={dbg.stepped}`, kit.TOP_LEFT)
			hud:text("g-db-steps", `steps={self.stepsRun}`, kit.TOP_LEFT)
		end
	end,
}

return page
