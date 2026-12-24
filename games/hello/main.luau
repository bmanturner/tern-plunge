--!strict
-- Plunge Hello: the smoke game. One box on a dark field; ← → (or A/D) move it. S saves the box's x to
-- slot "hello", L loads it back and shows it in the HUD (the adapter's save round trip).
local plunge = require("../../engine/src/plunge")

local SPEED = 120 -- virtual px per second

local game = plunge.game({
	size = { 320, 180 },
	tick = 60,
	seed = 1,
	actions = {
		left = { "ArrowLeft", "a" },
		right = { "ArrowRight", "d" },
		save = { "s" },
		load = { "l" },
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
	if self.input:pressed("save") then
		self.game:send({ kind = "save", slot = "hello", data = { x = math.floor(box.x) } })
	end
	if self.input:pressed("load") then
		self.game:send({ kind = "load", slot = "hello" })
	end
end

function main:receive(msg)
	if msg.kind == "loaded" and msg.slot == "hello" then
		self.loaded = if type(msg.data) == "table" then msg.data.x else "none"
	end
end

function main:hud(hud)
	hud:text("x", "x=" .. math.floor(self.box.x), { at = "top-left" })
	if self.loaded ~= nil then
		hud:text("loaded", "loaded=" .. tostring(self.loaded), { at = "top-right" })
	end
end

return game
