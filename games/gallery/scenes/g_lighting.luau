--!strict
-- Feature 22, lighting: the dungeon sample map in the dark (ambient 0.9, a blue-black night). The
-- knight carries a warm torch (arrows walk, Space switches it), three static lamps flicker, and a wisp
-- light circles the corridor. The darkness is banded translucent rects in a "light" layer between the
-- world and the foreground, so the camera scrolls it with the map.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local MAP_OPTS = { layers = { Dungeon = "bg", Objects = "bg", Carts = "bg" }, collide = { "Dungeon" } }
local LAMPS = { { 40, 150, "#ff9944" }, { 200, 150, "#88ccff" }, { 264, 216, "#ff9944" } }
local SPEED = 60

local page: kit.Page = {
	feature = 22,
	title = "Lighting",
	scene = "g_lighting",
	hint = "Arrows walk  Space torch",
	define = function(game: plunge.Game)
		local s = game:scene("g_lighting")
		s.clear = "#000000"
		s.layers = { "bg", "world", "light", "fg", "ui" }
		s.lighting = { ambient = 0.9, rings = 3, layer = "light", color = "#0a0820" }

		function s.enter(self: plunge.Scene)
			self.map = self:tilemap("sample", MAP_OPTS)
			self.camera:clampTo(0, 0, self.map.width, self.map.height)
			self.hero = self:spawn("hero", {
				x = 104,
				y = 168,
				sprite = "dungeon/knight",
				hitbox = { w = 10, h = 10 },
				light = { r = 56, color = "#ffcc88", flicker = 0.15 },
			})
			self.camera:follow(self.hero, { lerp = 0.12 })
			for _, l in LAMPS do
				self.lighting:add(l[1], l[2], 36, { color = l[3], flicker = 0.6 })
			end
			self.wisp = self:spawn("wisp", { x = 160, y = 168, rect = { w = 4, h = 4, fill = "#c8f0ff", radius = 2 }, light = { r = 28, color = "#88ffee" } })
		end

		function s.step(self: plunge.Scene, dt: number)
			local input, hero = self.input, self.hero
			local dx: number = input:axis("left", "right")
			local dy: number = input:axis("up", "down")
			if dx ~= 0 then
				hero:flip(dx < 0)
			end
			self:moveAndCollide(hero, dx * SPEED * dt, dy * SPEED * dt)
			if input:pressed("action") then
				hero.light.on = not (hero.light.on ~= false)
			end
			local t = self.ticks / 60
			self.wisp.x = 160 + math.cos(t * 1.5) * 48
			self.wisp.y = 168 + math.sin(t * 3) * 6
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local lighting = self.lighting
			hud:text("g-li-drawn", `lights drawn={lighting.drawn}`, kit.TOP_RIGHT)
			hud:text("g-li-torch", `torch={if self.hero.light.on ~= false then "on" else "off"} ambient={lighting.ambient}`, kit.TOP_RIGHT)
		end
	end,
}

return page
