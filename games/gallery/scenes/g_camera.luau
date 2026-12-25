--!strict
-- Feature 4, camera and viewport: a knight walks the Tiny Dungeon sample map (32 x 20 tiles, larger than
-- the 320 x 180 screen) with the arrows, against its walls. The camera follows with lerp 0.12 inside
-- the map's bounds; Z switches zoom between 1 and 2. follow=locked once the camera has landed on its
-- target (the hero, clamped to the map).
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local SPEED = 60 -- px per second: one pixel per step
local START_X, START_Y = 104, 168 -- the center of cell (6, 10), on the map's long east-west corridor

-- The map's layers all draw under the hero; only the Dungeon layer decides collision.
local MAP_OPTS = { layers = { Dungeon = "bg", Objects = "bg", Carts = "bg" }, collide = { "Dungeon" } }

-- Where the camera should end up: the hero, clamped so the view stays inside the map.
local function goal(self: any): (number, number)
	local cam, map, hero = self.camera, self.map, self.hero
	local hw, hh = 160 / cam.zoom, 90 / cam.zoom
	return math.clamp(hero.x, hw, map.width - hw), math.clamp(hero.y, hh, map.height - hh)
end

local page: kit.Page = {
	feature = 4,
	title = "Camera",
	scene = "g_camera",
	hint = "Arrows walk  Z zoom",
	define = function(game: plunge.Game)
		local s = game:scene("g_camera")
		s.clear = "#472d3c"

		function s.enter(self: plunge.Scene)
			self.map = self:tilemap("sample", MAP_OPTS)
			self.hero = self:spawn("hero", {
				x = START_X,
				y = START_Y,
				sprite = "dungeon/knight",
				hitbox = { w = 10, h = 10 },
			})
			self.camera:follow(self.hero, { lerp = 0.12 })
			self.camera:clampTo(0, 0, self.map.width, self.map.height)
		end

		function s.step(self: plunge.Scene, dt: number)
			local input = self.input
			local hero = self.hero
			local dx: number = input:axis("left", "right")
			local dy: number = input:axis("up", "down")
			if dx ~= 0 then
				hero:flip(dx < 0)
			end
			self:moveAndCollide(hero, dx * SPEED * dt, dy * SPEED * dt)
			if input:pressed("zoom") then
				self.camera.zoom = if self.camera.zoom == 1 then 2 else 1
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local cam, hero = self.camera, self.hero
			local gx, gy = goal(self)
			local locked = math.abs(cam.x - gx) < 0.01 and math.abs(cam.y - gy) < 0.01
			hud:text("g-cam-hero", `hero={kit.round(hero.x)},{kit.round(hero.y)}`, kit.TOP_RIGHT)
			hud:text("g-cam-cam", `cam={kit.round(cam.x)},{kit.round(cam.y)}`, kit.TOP_RIGHT)
			hud:text("g-cam-zoom", `zoom={cam.zoom}`, kit.TOP_RIGHT)
			hud:text("g-cam-follow", if locked then "follow=locked" else "follow=moving", kit.TOP_RIGHT)
			hud:text("g-cam-moved", `moved={kit.yes(hero.x - START_X >= 60)}`, kit.TOP_RIGHT)
			hud:text("g-cam-scrolled", `scrolled={kit.yes(cam.x > 180)}`, kit.TOP_RIGHT)
		end
	end,
}

return page
