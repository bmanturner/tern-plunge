--!strict
-- Plunge Hello: the smoke game. One box on a dark field; ← → (or A/D) move it.
local plunge = require("../../engine/src/plunge")

local SPEED = 120 -- virtual px per second

local game = plunge.game({
	size = { 320, 180 },
	tick = 60,
	seed = 1,
	actions = {
		left = { "ArrowLeft", "a" },
		right = { "ArrowRight", "d" },
	},
})

local main = game:scene("main")

function main:enter()
	-- x, y is the box's centre
	self.box = self:spawn("box", { x = 160, y = 90, rect = { w = 32, h = 32, fill = "#e04040" } })
end

-- `self: plunge.Scene` types the scene's methods (`self.input:axis` returns a number); the `:` form
-- leaves self untyped under the new solver, which cannot check arithmetic on generic results.
function main.step(self: plunge.Scene, dt: number)
	local box = self.box
	local dir: number = self.input:axis("left", "right")
	local x: number = box.x
	box.x = math.clamp(x + dir * SPEED * dt, 16, 304)
end

function main:hud(hud)
	hud:text("x", "x=" .. math.floor(self.box.x), { at = "top-left" })
end

return game
