--!strict
-- Feature 13, particles: a torch with a flame emitter (rate 30/s), embers drifting from a brazier, and
-- Space bursts 40 sparks from the centre (they live 0.75 s); a click bursts coins (sprite particles from
-- the tiles atlas) where the pointer is. The HUD counts live particles per effect.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local SPARKS = 40

local page: kit.Page = {
	feature = 13,
	title = "Particles",
	scene = "g_particles",
	hint = "Space sparks  click coins",
	define = function(game: plunge.Game)
		local s = game:scene("g_particles")
		s.clear = "#141020"
		s.particles = {
			spark = {
				count = SPARKS,
				life = 0.75,
				speed = { 40, 110 },
				gravity = 160,
				drag = 0.5,
				size = { 1, 3 },
				colors = { "#ffe080", "#ffb040", "#ff6030" },
				fade = "alpha",
			},
			flame = {
				life = { 0.4, 0.8 },
				speed = { 10, 30 },
				angle = { 250, 290 },
				size = { 2, 4 },
				colors = { "#ffcc40", "#ff8020", "#ff4010" },
				fade = "shrink",
			},
			ember = {
				life = { 1, 2 },
				speed = { 6, 16 },
				angle = { 240, 300 },
				size = 1,
				shape = "circle",
				color = "#ff9050",
				fade = "alpha",
			},
			coin = { count = 8, sprite = "tiles/coin", life = 0.8, speed = { 40, 90 }, angle = { 200, 340 }, gravity = 240 },
		}

		function s.enter(self: plunge.Scene)
			self.bursts = 0
			self.torch = self:spawn("torch", { x = 70, y = 110, rect = { w = 4, h = 24, fill = "#8a5a3a" } })
			self.flame = self.particles:emitter("flame", { follow = self.torch, y = -14, rate = 30 })
			self:spawn("brazier", { x = 250, y = 128, rect = { w = 20, h = 8, fill = kit.LINE, radius = 2 } })
			self.embers = self.particles:emitter("ember", { x = 250, y = 122, rate = 8 })
		end

		function s.step(self: plunge.Scene, _dt: number)
			if self.input:pressed("action") then
				self.particles:burst("spark", 160, 80)
				self.bursts += 1
			end
			if self.input:pointerPressed() then
				local p = self.input.pointer
				self.particles:burst("coin", p.x, p.y)
				self.bursts += 1
			end
			self.torch.x = 70 + math.sin(self.ticks / 40) * 20
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local ps = self.particles
			hud:text("g-pt-sparks", `sparks={ps:count("spark")}`, kit.TOP_RIGHT)
			hud:text("g-pt-flame", `flame={ps:count("flame")} embers={ps:count("ember")}`, kit.TOP_RIGHT)
			hud:text("g-pt-bursts", `bursts={self.bursts}`, kit.TOP_RIGHT)
			hud:text("g-pt-emitters", `emitters={if self.flame.alive and self.embers.alive then 2 else 0}`, kit.TOP_RIGHT)
		end
	end,
}

return page
