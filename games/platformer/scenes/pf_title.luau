--!strict
-- Title: the level under a slowly panning camera, the title, the best time and a menu (Start, Settings).
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")

local title = {}

local MENU: { [string]: any } = {
	at = "center",
	items = {
		{ id = "start", text = "Start" },
		{ id = "settings", text = "Settings" },
	},
}

local TITLE_TEXT: { [string]: any } = { at = "top", class = "pf-title" }
local BEST_TEXT: { [string]: any } = { at = "top-right" }
local HINT_TEXT: { [string]: any } = { at = "bottom", class = "pf-hint" }

function title.define(game: plunge.Game, ctx: common.Ctx)
	local scene = game:scene("title")

	function scene.enter(self: plunge.Scene)
		local flow = ctx.flow
		if flow.rec ~= nil then -- a run left from the pause menu: its recording is dropped
			flow.rec:stop()
			flow.rec = nil
		end
		self.map = common.map(self)
		self.camera:clampTo(0, 0, self.map.width, self.map.height)
		common.backdrop(self)
		self.camera:moveTo(160, self.map.height - 90)
		self.menu = self:menu("title", MENU)
		self.audio:music("music_title", { fade = 0.5 })
	end

	function scene.step(self: plunge.Scene, _dt: number)
		-- the camera drifts along the level and back (about 50 s a round trip)
		local span: number = self.map.width - 320
		local x = 160 + (1 - math.cos(self.ticks / 60 * 0.12)) * 0.5 * span
		self.camera:moveTo(x, self.map.height - 90)
		common.scrollSky(self)
		local m = self.menu
		common.menuSounds(self, m)
		for _, id in m:chosen() do
			if id == "start" then
				self.game:go("reel", { mode = "record" })
			elseif id == "settings" then
				m:hide()
				self.game:push("settings")
			end
		end
	end

	function scene.resume(self: plunge.Scene)
		self.menu:show()
	end

	function scene.hud(self: plunge.Scene, hud: plunge.Hud)
		hud:text("title-text", "PLUNGE PLATFORMER", TITLE_TEXT) -- "title" is the menu's key
		local best: number = self.save.bestTime or 0
		hud:text("best", if best > 0 then "BEST " .. common.clock(best, self.game.rate) else "BEST --", BEST_TEXT)
		local pad = self.input:lastDevice() == "pad"
		hud:text(
			"hint",
			if pad then "Stick/D-pad run  A jump  Start pause" else "Arrows/WASD run  Space/Z jump  Esc pause",
			HINT_TEXT
		)
	end
end

return title
