--!strict
-- Feature 6, collision: boxes and circles bounce around a walled arena (a tile map built in code from
-- the dungeon sheet, so moveAndCollide runs against real tile collision) and light up red while their
-- hitboxes overlap, found through the spatial grid (scene:overlaps). The arrows drive a probe box: it
-- stops flush against walls (probe x=298 at the east wall) and collects the coin on its row.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local PILLARS = { { 5, 2 }, { 5, 3 }, { 10, 7 }, { 10, 8 }, { 15, 2 }, { 15, 3 } }
local PROBE_SPEED = 120
local HOT = "#ff3030"

-- Movers: x, y, velocity, and a box { w, h } or a circle { r }.
local MOVERS: { { [string]: any } } = {
	{ x = 60, y = 90, vx = 70, vy = 50, w = 14, h = 14, color = kit.GOLD },
	{ x = 240, y = 120, vx = -60, vy = 40, w = 18, h = 10, color = kit.GREEN },
	{ x = 150, y = 40, vx = 50, vy = -65, w = 10, h = 18, color = kit.BLUE },
	{ x = 120, y = 130, vx = -55, vy = -60, r = 7, color = kit.GOLD },
	{ x = 280, y = 90, vx = 65, vy = 55, r = 5, color = kit.GREEN },
	{ x = 200, y = 140, vx = 45, vy = -50, r = 9, color = kit.BLUE },
}

local function shape(self: plunge.Scene, kind: string, spec: { [string]: any }): any
	local r = spec.r
	local hitbox = if r ~= nil then { r = r } else { w = spec.w, h = spec.h }
	local w = if r ~= nil then r * 2 else spec.w
	local h = if r ~= nil then r * 2 else spec.h
	return self:spawn(kind, {
		x = spec.x,
		y = spec.y,
		vx = spec.vx or 0,
		vy = spec.vy or 0,
		hitbox = hitbox,
		tags = { "shape" },
		base = spec.color,
		rect = { w = w, h = h, fill = spec.color, radius = r },
	})
end

local page: kit.Page = {
	feature = 6,
	title = "Collision",
	scene = "g_collide",
	hint = "Arrows move the probe",
	define = function(game: plunge.Game)
		local s = game:scene("g_collide")
		-- the arena is an asset like any map, so a hot reload can load it again by name
		game.assets:add("map", "g_arena", kit.arena("arena", 20, 11, PILLARS))

		function s.enter(self: plunge.Scene)
			self.map = self:tilemap("g_arena", { layers = { Arena = "bg" } })
			self.movers = {}
			for _, spec in MOVERS do
				table.insert(self.movers, shape(self, "mover", spec))
			end
			-- a box and a circle that always overlap
			shape(self, "still", { x = 120, y = 40, w = 16, h = 16, color = kit.WHITE })
			shape(self, "still", { x = 128, y = 47, r = 6, color = kit.WHITE })
			self.probe = shape(self, "probe", { x = 40, y = 88, w = 12, h = 12, color = kit.WHITE })
			self:spawn("coin", { x = 200, y = 88, hitbox = { r = 4 }, rect = { w = 8, h = 8, fill = kit.GOLD, radius = 4 } })
			self.coins = 0
			self.bounces = 0
			self.pairs = 0
			self.wall = false
		end

		function s.step(self: plunge.Scene, dt: number)
			for _, m in self.movers do
				local _, _, hitX, hitY = self:moveAndCollide(m, m.vx * dt, m.vy * dt)
				if hitX then
					m.vx = -m.vx
					self.bounces += 1
				end
				if hitY then
					m.vy = -m.vy
					self.bounces += 1
				end
			end

			local input = self.input
			local probe = self.probe
			local dx = input:axis("left", "right") * PROBE_SPEED * dt
			local dy = input:axis("up", "down") * PROBE_SPEED * dt
			local movedX, _, hitX = self:moveAndCollide(probe, dx, dy)
			if hitX then
				self.wall = true
			elseif movedX ~= 0 then
				self.wall = false
			end
			for _, coin in self:overlaps(probe, "coin") do
				coin:remove()
				self.coins += 1
			end

			local found = 0
			for _, e in self:each("shape") do
				local n = 0
				for _ in self:overlaps(e, "shape") do
					n += 1
				end
				e.rect.fill = if n > 0 then HOT else e.base
				found += n
			end
			self.pairs = found // 2
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-col-probe", `probe x={kit.round(self.probe.x)} wall={kit.yes(self.wall)}`, kit.TOP_RIGHT)
			hud:text("g-col-coins", `coins={self.coins}/1`, kit.TOP_RIGHT)
			hud:text("g-col-pairs", `pairs={self.pairs}`, kit.TOP_RIGHT)
			hud:text("g-col-bounced", `bounced={kit.yes(self.bounces > 0)}`, kit.TOP_RIGHT)
		end
	end,
}

return page
