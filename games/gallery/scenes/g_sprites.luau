--!strict
-- Feature 3, sprites: frames and animations from three atlases (games/gallery/atlases/). On grass, at
-- twice the size: the hero (Space cycles run, jump, idle), a flipped copy, a red-tinted copy (the
-- atlas's "red" tint draws the build-time copy chars_red.png) and a walker; a bat flies above. Along the
-- top at 1x: spinning coins and a flag (tiles atlas), and a mimic chest, a knight and a wizard (dungeon
-- atlas).
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local GROUND_Y = 150 -- top of the grass row
local CYCLE = { "run", "jump", "idle" }

local page: kit.Page = {
	feature = 3,
	title = "Sprites",
	scene = "g_sprites",
	hint = "Space next animation",
	define = function(game: plunge.Game)
		local s = game:scene("g_sprites")
		s.clear = "#7ec8e8"

		function s.enter(self: plunge.Scene)
			for c = 0, 17 do
				local x = c * 18 + 9
				self:spawn("grass", { layer = "bg", x = x, y = GROUND_Y + 9, sprite = "tiles/grass" })
				self:spawn("dirt", { layer = "bg", x = x, y = GROUND_Y + 27, sprite = "tiles/dirt" })
			end
			local feet = GROUND_Y - 24 -- a 2x character's centre stands on the grass
			self.hero = self:spawn("hero", { x = 48, y = feet, scale = 2, sprite = "chars/run" })
			self.flipped = self:spawn("flipped", {
				x = 112,
				y = feet,
				scale = 2,
				sprite = { atlas = "chars", anim = "run", flipX = true },
			})
			self.tinted = self:spawn("tinted", {
				x = 176,
				y = feet,
				scale = 2,
				sprite = { atlas = "chars", anim = "run", tint = "red" },
			})
			self.walker = self:spawn("walker", { x = 240, y = feet, scale = 2, sprite = "chars/walk" })
			self.bat = self:spawn("bat", { x = 290, y = 100, scale = 2, sprite = "chars/fly" })
			for i = 0, 3 do
				self:spawn("coin", {
					x = 40 + i * 20,
					y = 44,
					sprite = { atlas = "tiles", anim = "coin", speed = 1 + i * 0.25 },
				})
			end
			self:spawn("flag", { x = 130, y = 44, sprite = "tiles/flag" })
			self:spawn("mimic", { x = 160, y = 44, sprite = "dungeon/mimic" })
			self:spawn("knight", { x = 184, y = 44, sprite = "dungeon/knight" })
			self:spawn("wizard", { x = 204, y = 44, sprite = { atlas = "dungeon", frame = "wizard", flipX = true } })
			self.cycle = 1
			self.seen = {} -- hero animation indices shown since the last play
			self.seenCount = 0
		end

		function s.step(self: plunge.Scene, _dt: number)
			local hero = self.hero
			if self.input:pressed("action") then
				self.cycle = self.cycle % #CYCLE + 1
				hero:play(CYCLE[self.cycle])
				table.clear(self.seen)
				self.seenCount = 0
			end
			-- animations advance after step (poststep), so this records the index drawn last frame
			local index = hero.sprite.index
			if not self.seen[index] then
				self.seen[index] = true
				self.seenCount += 1
			end
			self.bat.y = 100 + math.sin(self.ticks / 20) * 6
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local sp = self.hero.sprite
			hud:text("g-spr-anim", `hero anim={sp.anim}`, kit.TOP_RIGHT)
			hud:text("g-spr-frame", `hero frame={sp.frame}`, kit.TOP_RIGHT)
			hud:text("g-spr-seen", `frames seen={self.seenCount}`, kit.TOP_RIGHT)
			hud:text("g-spr-flip", `flipX={kit.yes(self.flipped.sprite.flipX)}`, kit.TOP_RIGHT)
			hud:text("g-spr-tint", `tint={self.tinted.sprite.tint}`, kit.TOP_RIGHT)
		end
	end,
}

return page
