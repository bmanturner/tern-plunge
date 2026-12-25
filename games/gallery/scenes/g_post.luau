--!strict
-- Feature 18, post effects: Tern CSS filters over the whole game box. The page turns the approved CRT
-- preset on (retro() + crt()) at its own level; Space pulses a blur hit, R starts a ripple from the
-- center, G pulses grayscale, C switches the CRT preset off and on. The HUD shows the composed filter
-- string the adapter puts on the game box.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local page: kit.Page = {
	feature = 18,
	title = "Post effects",
	scene = "g_post",
	hint = "C crt  Space blur  R ripple  G gray",
	define = function(game: plunge.Game)
		local s = game:scene("g_post")
		s.clear = "#2a4a6a"

		function s.enter(self: plunge.Scene)
			self.crt = true
			self.pulses = 0
			self.post:preset("crt")
			for c = 0, 17 do
				local x = c * 18 + 9
				self:spawn("grass", { layer = "bg", x = x, y = 150 + 9, sprite = "tiles/grass" })
				self:spawn("dirt", { layer = "bg", x = x, y = 150 + 27, sprite = "tiles/dirt" })
			end
			self.hero = self:spawn("hero", { x = 100, y = 126, scale = 2, sprite = "chars/run" })
			self:spawn("walker", { x = 220, y = 126, scale = 2, sprite = { atlas = "chars", anim = "walk", flipX = true } })
			for i = 0, 4 do
				self:spawn("coin", { x = 110 + i * 24, y = 60, sprite = "tiles/coin" })
			end
		end

		function s.step(self: plunge.Scene, _dt: number)
			local input = self.input
			if input:keyPressed("c") then
				self.crt = not self.crt
				self.post:preset("crt", self.crt)
			end
			if input:pressed("action") then
				self.post:pulse("blur", { from = 2, seconds = 0.4, ease = "outQuad" })
				self.pulses += 1
			end
			if input:keyPressed("g") then
				self.post:pulse("grayscale", { from = 1, seconds = 1 })
				self.pulses += 1
			end
			if input:keyPressed("r") then
				self.post:ripple(160, 90, { amplitude = 3, seconds = 1.5 })
			end
			self.hero.x = 100 + math.sin(self.ticks / 50) * 30
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-pf-crt", `crt={if self.crt then "on" else "off"} pulses={self.pulses}`, kit.TOP_RIGHT)
			hud:text("g-pf-filter", `filter={self.post:stack() or "none"}`, kit.TOP_RIGHT)
		end
	end,
}

return page
