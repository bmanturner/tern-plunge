--!strict
-- Plunge Hello: the smoke game. One box on a dark field; ← → (or A/D) move it. S saves the box's x to
-- slot "hello", L loads it back and shows it in the HUD (the adapter's save round trip). A gamepad's d-pad
-- or left stick moves it too; the HUD shows the last input device and the last pad message. C toggles the
-- CRT post effect.
local plunge = require("../../engine/src/plunge")

local SPEED = 120 -- virtual px per second

local game = plunge.game({
	size = { 320, 180 },
	tick = 60,
	seed = 1,
	actions = {
		left = { "ArrowLeft", "a", "pad:left", "pad:lx-" },
		right = { "ArrowRight", "d", "pad:right", "pad:lx+" },
		save = { "s" },
		load = { "l" },
		crt = { "c" },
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
	if self.input:pressed("crt") then
		self.crt = not self.crt
		self.game.post:preset("crt", self.crt == true)
	end
end

function main:receive(msg)
	if msg.kind == "loaded" and msg.slot == "hello" then
		self.loaded = if type(msg.data) == "table" then msg.data.x else "none"
	elseif msg.kind == "pad" then -- shown at once, before the step that applies it
		local what = if msg.button
			then tostring(msg.button) .. (if msg.down then " down" else " up")
			else tostring(msg.axis) .. " " .. tostring(msg.value)
		self.padSeen = tostring(msg.pad) .. " " .. what
	end
end

function main:hud(hud)
	hud:text("x", "x=" .. math.floor(self.box.x), { at = "top-left" })
	local device: string = self.input:lastDevice()
	if device ~= "keyboard" then
		hud:text("dev", "dev=" .. device, { at = "bottom-left" })
	end
	if self.padSeen ~= nil then
		hud:text("pad", "pad=" .. tostring(self.padSeen), { at = "bottom-right" })
	end
	if self.loaded ~= nil then
		hud:text("loaded", "loaded=" .. tostring(self.loaded), { at = "top-right" })
	end
end

return game
