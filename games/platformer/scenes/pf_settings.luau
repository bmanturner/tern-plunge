--!strict
-- Settings (pushed over the title or the pause menu): CRT filter on/off, music and sound volume. Every
-- change takes effect at once and lands in the save data (game.save.settings), which persists by itself.
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")

local settings = {}

local HINT_TEXT: { [string]: any } = { at = "bottom", class = "pf-hint" }

local function menuOpts(game: any): { [string]: any }
	local s = common.settings(game)
	return {
		title = "SETTINGS",
		at = "center",
		items = {
			{ id = "crt", text = "CRT filter", toggle = true, value = s.crt },
			{ id = "music", text = "Music", slider = true, value = s.music },
			{ id = "sfx", text = "Sound", slider = true, value = s.sfx },
			{ id = "back", text = "Back" },
		},
	}
end

function settings.define(game: plunge.Game, _ctx: common.Ctx)
	local scene = game:scene("settings")

	function scene.enter(self: plunge.Scene)
		self.menu = self:menu("settings", menuOpts(self.game))
	end

	function scene.step(self: plunge.Scene, _dt: number)
		local m = self.menu
		common.menuSounds(self, m)
		local changed = m:changed()
		if #changed > 0 then
			local stored = self.save.settings
			for _, id in changed do
				stored[id] = m:value(id)
			end
			common.apply(self.game, common.settings(self.game))
		end
		for _, id in m:chosen() do
			if id == "back" then
				self.game:pop()
			end
		end
		if m:back() then
			self.game:pop()
		end
	end

	function scene.hud(self: plunge.Scene, hud: plunge.Hud)
		hud:text("settings-hint", "Up/Down choose  Left/Right adjust  Esc back", HINT_TEXT)
	end
end

return settings
