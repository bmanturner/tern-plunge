--!strict
-- Feature 21, pathfinding: on the dungeon sample map a bat plans an A* path (8 directions, no corner
-- cutting) from the left corridor to the east room, spread over steps with a small node
-- budget, then follows it around the walls; the path is drawn as dots. Space sends it to the next
-- goal (the three goals cycle). The HUD shows the search: status, nodes expanded, path points and cost.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local MAP_OPTS = { layers = { Dungeon = "bg", Objects = "bg", Carts = "bg" }, collide = { "Dungeon" } }
local START = { 1, 9 } -- cells
local GOALS = { { 28, 7 }, { 7, 16 }, { 20, 18 } }
local SPEED = 70
local BUDGET = 40 -- nodes per step, so the search visibly takes a few steps

local function centre(c: { number }): (number, number)
	return c[1] * 16 + 8, c[2] * 16 + 8
end

-- Queues a search from the bat to goal `i`.
local function plan(self: any, i: number)
	local gx, gy = centre(GOALS[i])
	self.goal = i
	self.marker.x, self.marker.y = gx, gy
	self.req = self.paths:find(self.bat.x, self.bat.y, gx, gy, { diagonal = true })
	self.arrived = false
end

local page: kit.Page = {
	feature = 21,
	title = "Pathfinding",
	scene = "g_paths",
	hint = "Space next goal",
	define = function(game: plunge.Game)
		local s = game:scene("g_paths")
		s.clear = "#472d3c"

		function s.enter(self: plunge.Scene)
			self.map = self:tilemap("sample", MAP_OPTS)
			self.paths.budget = BUDGET
			self.camera:clampTo(0, 0, self.map.width, self.map.height)
			local sx, sy = centre(START)
			self.bat = self:spawn("bat", { x = sx, y = sy, scale = 2, sprite = "dungeon/bat" })
			self.camera:follow(self.bat, { lerp = 0.1 })
			self.marker = self:spawn("goal", { layer = "fg", rect = { w = 12, h = 12, stroke = kit.GOLD, width = 1, radius = 2 } })
			self.dots = {}
			self.arrivals = 0
			plan(self, 1)
		end

		-- After a hot reload the map, the bat, the dots and the request's plain fields are back; a search that
		-- was still pending starts over from where the bat is.
		function s.restored(self: plunge.Scene, _state: any)
			if self.req.status ~= "found" then
				plan(self, self.goal)
			end
		end

		function s.step(self: plunge.Scene, _dt: number)
			local req = self.req
			if self.input:pressed("action") then
				plan(self, self.goal % #GOALS + 1)
				req = self.req
			end
			if req.status == "found" and #self.dots == 0 then
				for _, p in req.path do
					table.insert(self.dots, self:spawn("dot", { layer = "fg", x = p.x, y = p.y, rect = { w = 4, h = 4, fill = kit.WHITE, stroke = kit.INK, width = 1, radius = 2 } }))
				end
			elseif req.status == "pending" and #self.dots > 0 then
				for _, d in self.dots do
					d:remove()
				end
				table.clear(self.dots)
			end
			if not self.arrived and self.paths:follow(self.bat, req, SPEED) then
				self.arrived = true
				self.arrivals += 1
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local req = self.req
			hud:text("g-pa-status", `goal={self.goal} status={req.status} expanded={req.expanded}`, kit.TOP_RIGHT)
			if req.status == "found" then
				hud:text("g-pa-path", `points={#req.path} cost={kit.round(req.cost * 100) / 100}`, kit.TOP_RIGHT)
			end
			hud:text("g-pa-arrived", `arrived={kit.yes(self.arrived)} arrivals={self.arrivals}`, kit.TOP_RIGHT)
		end
	end,
}

return page
