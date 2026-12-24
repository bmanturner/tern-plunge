--!strict
-- Pause (pushed over the level on Escape / Start): the level freezes under it (only the top scene steps).
-- Resume, Settings, Restart (a fresh run and recording), Quit to title.
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")

local pause = {}

local MENU: { [string]: any } = {
	title = "PAUSED",
	at = "center",
	items = {
		{ id = "resume", text = "Resume" },
		{ id = "settings", text = "Settings" },
		{ id = "restart", text = "Restart" },
		{ id = "quit", text = "Quit to title" },
	},
}

function pause.define(game: plunge.Game, _ctx: common.Ctx)
	local scene = game:scene("pause")

	function scene.enter(self: plunge.Scene)
		self.menu = self:menu("pause", MENU)
		self.audio:play("back")
	end

	function scene.step(self: plunge.Scene, _dt: number)
		local m = self.menu
		common.menuSounds(self, m)
		if self.input:pressed("pause") or m:back() then
			self.game:pop()
			return
		end
		for _, id in m:chosen() do
			if id == "resume" then
				self.game:pop()
			elseif id == "settings" then
				m:hide()
				self.game:push("settings")
			elseif id == "restart" then
				self.game:go("reel", { mode = "record" })
			elseif id == "quit" then
				self.game:go("title", { fade = common.FADE })
			end
		end
	end

	function scene.resume(self: plunge.Scene)
		self.menu:show()
	end
end

return pause
