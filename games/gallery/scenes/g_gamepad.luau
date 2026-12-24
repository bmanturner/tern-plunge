--!strict
-- Feature 24, gamepad: on entering, the page binds pad buttons and the left stick to the gallery's
-- actions (the first pad binding makes the game send `pads on` to the helper) and restarts the helper's
-- controller reporting (`pads off` + `pads on`). The gallery's helper runs with --fake-pads
-- fixtures/pads.txt, so a scripted "Plunge Gallery Pad" connects, presses A and B and pushes the stick;
-- the keyboard works the same through the same actions. The HUD lists the bindings, the pads seen, the
-- presses per action and the last device used.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

-- Action -> bindings while the page is open (keys first, then pad buttons and stick directions).
local BINDINGS: { [string]: { string } } = {
	left = { "ArrowLeft", "pad:left", "pad:lx-" },
	right = { "ArrowRight", "pad:right", "pad:lx+" },
	up = { "ArrowUp", "pad:up", "pad:ly-" },
	down = { "ArrowDown", "pad:down", "pad:ly+" },
	action = { " ", "pad:a" },
	fire = { "pointer:primary", "x", "pad:b" },
}
local ORDER = { "left", "right", "up", "down", "action", "fire" }
local SPEED = 90

-- Binds the page's actions; returns whether pad buttons were bound only now (then binding them made the
-- game send `pads on` itself).
local function bindPads(input: any): boolean
	local fresh = table.find(input:bindingsOf("action"), "pad:a") == nil
	for _, name in ORDER do
		input:bind(name, BINDINGS[name])
	end
	return fresh
end

local page: kit.Page = {
	feature = 24,
	title = "Gamepad",
	scene = "g_gamepad",
	hint = "Pad or keys: stick/arrows move, A/Space, B/X",
	define = function(game: plunge.Game)
		local s = game:scene("g_gamepad")

		function s.enter(self: plunge.Scene)
			if not bindPads(self.input) then
				-- already bound on an earlier visit: restart the (fake) controller script by hand
				self.game:send({ kind = "audio", line = "pads off" })
				self.game:send({ kind = "audio", line = "pads on" })
			end
			self.presses = { action = 0, fire = 0 }
			self.padA, self.padB = false, false -- seen the pad's own buttons (repeats after a reload are fine)
			self.stick = 0 -- the largest |x| of the left stick seen (after the deadzone)
			self.connects = 0
			self.dot = self:spawn("dot", { x = 160, y = 100, rect = { w = 10, h = 10, fill = kit.GOLD, radius = 5 } })
		end

		-- After a hot reload the pads, sticks and last device come back (the gamepad feature restores them,
		-- and asks a new helper process for pads again); make sure the page's bindings are there too.
		function s.restored(self: plunge.Scene, _state: any)
			bindPads(self.input)
		end

		function s.onPad(self: plunge.Scene, _n: number, connected: boolean, _name: string?)
			if connected then
				self.connects += 1
			end
		end

		function s.step(self: plunge.Scene, dt: number)
			local input = self.input
			for name in self.presses do
				if input:pressed(name) then
					self.presses[name] += 1
				end
			end
			if input:keyPressed("pad:a") then
				self.padA = true
			end
			if input:keyPressed("pad:b") then
				self.padB = true
			end
			local ax: number = input:axis("left", "right")
			local ay: number = input:axis("up", "down")
			local sx: number = input:stick("left")
			self.stick = math.max(self.stick, math.abs(sx))
			local d = self.dot
			d.x = math.clamp(d.x + ax * SPEED * dt, 20, 300)
			d.y = math.clamp(d.y + ay * SPEED * dt, 40, 150)
			d.rect.fill = if input:held("action") then kit.RED elseif input:held("fire") then kit.BLUE else kit.GOLD
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local input = self.input
			for i, name in ORDER do
				local shown = {}
				for _, b in input:bindingsOf(name) do
					table.insert(shown, if b == " " then "Space" else b)
				end
				hud:text(`g-gp-bind{i}`, `{name}: {table.concat(shown, " ")}`, kit.TOP_LEFT)
			end
			local pad = self.game.pads[0]
			hud:text("g-gp-pad", if pad ~= nil then `pad 0={pad.name} {if pad.connected then "connected" else "gone"}` else "pad 0=none", kit.TOP_RIGHT)
			hud:text("g-gp-buttons", `pad A={kit.yes(self.padA)} B={kit.yes(self.padB)}`, kit.TOP_RIGHT)
			hud:text("g-gp-presses", `action={self.presses.action} fire={self.presses.fire}`, kit.TOP_RIGHT)
			hud:text("g-gp-stick", `stick moved={kit.yes(self.stick >= 0.5)}`, kit.TOP_RIGHT)
			hud:text("g-gp-device", `last device={input:lastDevice()}`, kit.TOP_RIGHT)
		end
	end,
}

return page
