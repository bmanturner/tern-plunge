--!strict
-- Feature 14, save data: `game.save` (config.save in gallery.luau: slot "gallery", { presses = 0 })
-- is a plain table that persists by itself: Space adds one to `presses`, and the feature writes the slot
-- to the host (tern.kv) within half a second. L asks the host for the stored slot with a `load` message;
-- its `loaded` reply comes back through the host half and the page compares it with the live value
-- (round trip=ok). The count survives closing the block: it starts where it was left.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local page: kit.Page = {
	feature = 14,
	title = "Save data",
	scene = "g_save",
	hint = "Space +1  L load back",
	define = function(game: plunge.Game)
		local s = game:scene("g_save")

		function s.enter(self: plunge.Scene)
			self.added = 0
			self.stored = "-" -- what the last load returned
			self.trip = "-"
			self.chip = self:spawn("chip", { x = 160, y = 90, rect = { w = 40, h = 40, fill = kit.PANEL, stroke = kit.GOLD, width = 1, radius = 6 } })
		end

		function s.step(self: plunge.Scene, _dt: number)
			local save = self.save
			if self.input:pressed("action") and save:ready() then
				save.presses += 1
				self.added += 1
				self.chip.rotation += math.pi / 8
			end
			if self.input:keyPressed("l") then
				save:flush() -- write any change now, so the host has it before the load
				self.game:send({ kind = "load", slot = "gallery" })
				self.trip = "waiting"
			end
		end

		function s.receive(self: plunge.Scene, msg: { [string]: any })
			if msg.kind == "loaded" and msg.slot == "gallery" and self.trip == "waiting" then
				local data = msg.data
				local stored = if type(data) == "table" then data.presses else nil
				self.stored = tostring(stored)
				self.trip = if stored == self.save.presses then "ok" else "differs"
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local save = self.save
			hud:text("g-sv-ready", `ready={kit.yes(save:ready())}`, kit.TOP_RIGHT)
			hud:text("g-sv-presses", `presses={save.presses}`, kit.TOP_RIGHT)
			hud:text("g-sv-added", `added={self.added}`, kit.TOP_RIGHT)
			hud:text("g-sv-stored", `stored={self.stored}`, kit.TOP_RIGHT)
			hud:text("g-sv-trip", `round trip={self.trip}`, kit.TOP_RIGHT)
		end
	end,
}

return page
