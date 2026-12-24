--!strict
-- Feature 2, the scene tree: a hub that turns and breathes (rotation and scale) with four moons attached
-- at 40 px, each spinning on its own and one carrying a pebble. Children inherit the hub's transform:
-- the HUD checks every frame that each attached moon sits at 40 x the hub's scale from it and that its
-- world rotation is the hub's plus its own (inherit=ok). D detaches a moon where it stands (keepWorld),
-- Space attaches them all back.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local ORBIT = 40
local COLORS = { kit.RED, kit.GREEN, kit.BLUE, kit.WHITE }

-- Whether every attached moon's world transform is composed from the hub's: its distance from the hub
-- is its local distance times the hub's scale, its world rotation the hub's plus its own.
local function inherits(hub: any, moons: { any }): boolean
	local hx, hy, hr, hsx = hub:world()
	for _, m in moons do
		if m.parent == hub then
			local mx, my, mr = m:world()
			local dist = math.sqrt((mx - hx) ^ 2 + (my - hy) ^ 2)
			local own = math.sqrt(m.x ^ 2 + m.y ^ 2)
			if math.abs(dist - own * hsx) > 1e-6 or math.abs(mr - (hr + m.rotation)) > 1e-9 then
				return false
			end
		end
	end
	return true
end

local page: kit.Page = {
	feature = 2,
	title = "Scene tree",
	scene = "g_tree",
	hint = "D detach a moon  Space attach all",
	define = function(game: plunge.Game)
		local s = game:scene("g_tree")

		function s.enter(self: plunge.Scene)
			self.t = 0
			self.hub = self:spawn("hub", { x = 160, y = 96, rect = { w = 22, h = 22, fill = kit.GOLD, radius = 3 } })
			self.moons = {}
			for i = 0, 3 do
				local a = i * math.pi / 2
				local moon = self:spawn("moon", {
					parent = self.hub,
					x = math.cos(a) * ORBIT,
					y = math.sin(a) * ORBIT,
					rect = { w = 12, h = 12, fill = COLORS[i + 1], radius = 2 },
				})
				table.insert(self.moons, moon)
			end
			self.pebble = self:spawn("pebble", { parent = self.moons[1], x = 14, rect = { w = 4, h = 4, fill = kit.WHITE } })
			self.ok = inherits(self.hub, self.moons)
		end

		function s.step(self: plunge.Scene, dt: number)
			local t: number = self.t + dt
			self.t = t
			local hub = self.hub
			hub.rotation = t * 0.8
			local scale = 1 + 0.25 * math.sin(t * 2)
			hub.sx = scale
			hub.sy = scale
			for _, m in self.moons do
				m.rotation -= dt * 3
			end
			if self.input:pressed("detach") then
				for i = #self.moons, 1, -1 do
					local m = self.moons[i]
					if m.parent == hub then
						m:detach(true)
						break
					end
				end
			end
			if self.input:pressed("action") then
				for _, m in self.moons do
					if m.parent ~= hub then
						hub:attach(m, true)
					end
				end
			end
			self.ok = inherits(hub, self.moons)
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local hub = self.hub
			local attached = 0
			for _, m in self.moons do
				if m.parent == hub then
					attached += 1
				end
			end
			hud:text("g-tree-attached", `attached={attached}/4`, kit.TOP_RIGHT)
			hud:text("g-tree-inherit", if self.ok then "inherit=ok" else "inherit=broken", kit.TOP_RIGHT)
			hud:text("g-tree-rot", `hub rot={kit.round(math.deg(hub.rotation) % 360)}deg`, kit.TOP_RIGHT)
			hud:text("g-tree-scale", `hub scale={kit.round(hub.sx * 100)}%`, kit.TOP_RIGHT)
			hud:text("g-tree-count", `entities={self:count()}`, kit.TOP_RIGHT)
		end
	end,
}

return page
