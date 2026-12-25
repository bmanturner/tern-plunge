--!strict
-- plunge CLI test fixture: one box you move with ← →.
local plunge = require("@plunge")

local SPEED = 120

local game = plunge.game({
	size = { 320, 180 },
	actions = { left = { "ArrowLeft" }, right = { "ArrowRight" } },
})

local main = game:scene("main")

function main:enter()
	self.box = self:spawn("box", { x = 160, y = 90, rect = { w = 32, h = 32, fill = "#e04040" } })
end

function main.step(self: plunge.Scene, dt: number)
	local dir: number = self.input:axis("left", "right")
	local x: number = self.box.x
	self.box.x = math.clamp(x + dir * SPEED * dt, 16, 304)
end

function main:hud(hud)
	hud:text("x", "x=" .. math.floor(self.box.x), { at = "top-left" })
end

return game
