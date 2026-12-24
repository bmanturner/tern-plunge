--!strict
-- Feature 23, 2.5D perspective planes: a "mode 7" floor (the dungeon sheet, tiled) seen from 24 units up,
-- with billboard characters standing on it (sorted far to near, scaled by depth), above a side-view
-- strip of ground (the platformer sheet) whose rows scroll at parallax factors from 0.25 to 1. ←/→ turn,
-- ↑/↓ walk; the strip scrolls with the walk.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local FLOOR_H = 132 -- screen rows of the floor view; the strip fills the rest
-- Billboards: world x, y on the floor and the sprite, anchored at its feet (oy = the frame's height).
local BILLBOARDS: { { [string]: any } } = {
	{ x = 180, y = 120, sprite = { atlas = "chars", anim = "walk", oy = 24 } },
	{ x = 60, y = 60, sprite = { atlas = "chars", anim = "idle", oy = 24 } },
	{ x = 140, y = 20, sprite = { atlas = "chars", anim = "fly", oy = 24 } },
	{ x = 30, y = 150, sprite = { atlas = "dungeon", frame = "knight", oy = 16 } },
	{ x = 190, y = 40, sprite = { atlas = "dungeon", anim = "mimic", oy = 16 } },
}

local page: kit.Page = {
	feature = 23,
	title = "2.5D planes",
	scene = "g_planes",
	hint = "Left/Right turn  Up/Down walk",
	define = function(game: plunge.Game)
		local s = game:scene("g_planes")
		s.clear = "#1a1c2c"
		s.layers = { "floor", "strips", "world", "ui" }

		function s.enter(self: plunge.Scene)
			self.floor = self.planes:floor({
				image = "dungeon",
				wrap = true,
				far = 600,
				screen = { 0, 0, 320, FLOOR_H },
				horizon = 34,
				height = 24,
				fov = 1.2,
				bands = 50,
				sky = "#24304a",
				fill = "#472d3c",
			})
			self.floor:view(100, 230, 0)
			for _, b in BILLBOARDS do
				self:spawn("billboard", { layer = "floor", x = b.x, y = b.y, billboard = true, sprite = table.clone(b.sprite) })
			end
			self.strip = self.planes:strips({
				image = "platformer",
				w = 360,
				h = 48,
				layer = "strips",
				screen = { 0, FLOOR_H, 320, 180 - FLOOR_H },
				bands = 16,
				near = 1,
				far = 0.25,
			})
			self.walked = 0
		end

		function s.step(self: plunge.Scene, dt: number)
			local input = self.input
			local turn: number = input:axis("left", "right")
			local walk: number = input:axis("down", "up")
			if turn ~= 0 then
				self.floor:turn(turn * 1.5 * dt)
			end
			if walk ~= 0 then
				self.floor:move(walk * 60 * dt)
				self.walked += walk * 60 * dt
			end
			self.strip:view(self.walked * 2)
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local f = self.floor
			local stats = self.planes.stats
			hud:text("g-pl-bands", `floor bands={stats.bands.floor or 0}`, kit.TOP_RIGHT)
			hud:text("g-pl-bb", `billboards={stats.billboards} culled={stats.culled}`, kit.TOP_RIGHT)
			hud:text("g-pl-cam", `angle={kit.round(math.deg(f.angle))}deg turned={kit.yes(f.angle ~= 0)}`, kit.TOP_RIGHT)
		end
	end,
}

return page
