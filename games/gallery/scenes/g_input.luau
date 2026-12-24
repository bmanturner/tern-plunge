--!strict
-- Feature 5, input: named actions over keys and the pointer. For each action the HUD counts its
-- pressed and released edges and shows whether it is held ("left p=1 h=1 r=0"); key caps on screen
-- light up while held. A square follows the pointer (virtual px) and each press of the fire action
-- (primary button or X) drops a dot there.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local NAMES = { "left", "right", "up", "down", "action", "fire" }

-- Key caps: action -> { x, y, w, h } (centres), drawn on the ui layer.
local CAPS: { [string]: { number } } = {
	up = { 56, 118, 18, 14 },
	left = { 36, 136, 18, 14 },
	down = { 56, 136, 18, 14 },
	right = { 76, 136, 18, 14 },
	action = { 150, 136, 70, 14 },
	fire = { 240, 136, 30, 22 },
}
local MAX_DOTS = 12

local page: kit.Page = {
	feature = 5,
	title = "Input",
	scene = "g_input",
	hint = "Arrows Space X click",
	define = function(game: plunge.Game)
		local s = game:scene("g_input")

		function s.enter(self: plunge.Scene)
			self.stats = {}
			self.caps = {}
			for _, name in NAMES do
				self.stats[name] = { p = 0, r = 0 }
				local c = CAPS[name]
				self.caps[name] = self:spawn("cap", {
					layer = "ui",
					x = c[1],
					y = c[2],
					rect = { w = c[3], h = c[4], fill = kit.PANEL, stroke = kit.LINE, width = 1, radius = 3 },
				})
			end
			self.dots = {}
			self.crosshair = self:spawn("crosshair", {
				layer = "ui",
				x = -20,
				y = -20,
				rect = { w = 9, h = 9, stroke = kit.WHITE, width = 1 },
			})
		end

		function s.step(self: plunge.Scene, _dt: number)
			local input = self.input
			for _, name in NAMES do
				local st = self.stats[name]
				if input:pressed(name) then
					st.p += 1
				end
				if input:released(name) then
					st.r += 1
				end
				self.caps[name].rect.fill = if input:held(name) then kit.GOLD else kit.PANEL
			end
			local p = input.pointer
			self.crosshair.x = p.x
			self.crosshair.y = p.y
			self.crosshair.visible = p.x ~= 0 or p.y ~= 0 -- hidden until the pointer has been seen
			if input:pressed("fire") then
				if #self.dots >= MAX_DOTS then
					table.remove(self.dots, 1):remove()
				end
				table.insert(self.dots, self:spawn("dot", {
					layer = "ui",
					x = p.x,
					y = p.y,
					rect = { w = 5, h = 5, fill = kit.RED, radius = 2.5 },
				}))
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local input = self.input
			for _, name in NAMES do
				local st = self.stats[name]
				local h = if input:held(name) then 1 else 0
				hud:text(`g-in-{name}`, `{name} p={st.p} h={h} r={st.r}`, kit.TOP_RIGHT)
			end
			local p = input.pointer
			hud:text("g-in-ptr", `ptr={math.floor(p.x)},{math.floor(p.y)}`, kit.TOP_RIGHT)
		end
	end,
}

return page
