--!strict
-- Feature 11, HUD and menus: Tern elements, not canvas. A menu panel (scene:menu) with a button, a
-- toggle and a slider, driven by ↑/↓, ←/→ and Enter (or the mouse); a bar of hearts (hud:bar with
-- icons from the tiles atlas) that Space takes half a heart from and "Heal" refills; a coin icon with
-- a counter in a group pill. Scenarios read data-sel (the selected item), data-on (the toggle) and
-- data-value (the slider and the bar).
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local MAX_HP = 5
local HEARTS = { full = "tiles/heart", half = "tiles/heart_half", empty = "tiles/heart_empty" }
local BAR_OPTS: { [string]: any } = { at = "top-right", icons = HEARTS }
local PURSE_OPTS: { [string]: any } = { at = "bottom" }

local page: kit.Page = {
	feature = 11,
	title = "HUD and menus",
	scene = "g_hud",
	hint = "Arrows Enter, Space hurt",
	define = function(game: plunge.Game)
		local s = game:scene("g_hud")

		function s.enter(self: plunge.Scene)
			self.hp = MAX_HP
			self.coins = 0
			self.heals = 0
			self.crt = true
			self.volume = 0.6
			self.settings = self:menu("g-hud-menu", {
				title = "Settings",
				select = "ok",
				items = {
					{ id = "heal", text = "Heal" },
					{ id = "crt", text = "CRT", toggle = true, value = true },
					{ id = "vol", text = "Volume", slider = true, value = 0.6 },
				},
			})
		end

		function s.step(self: plunge.Scene, _dt: number)
			local m = self.settings
			for _, id in m:chosen() do
				if id == "heal" then
					self.hp = MAX_HP
					self.heals += 1
				end
			end
			for _, id in m:changed() do
				if id == "crt" then
					self.crt = m:value("crt")
				elseif id == "vol" then
					self.volume = m:value("vol")
				end
			end
			if self.input:pressed("action") then
				self.hp = math.max(0, self.hp - 0.5)
				self.coins += 1
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:bar("g-hud-hp", self.hp, MAX_HP, BAR_OPTS)
			local coins = self.coins
			hud:group("g-hud-purse", PURSE_OPTS, function(g: any)
				g:icon("g-hud-coin", "tiles/coin")
				g:text("g-hud-coins", `x{coins}`)
			end)
			hud:text("g-hud-state", `crt={if self.crt then "on" else "off"} volume={self.volume} heals={self.heals}`, kit.TOP_RIGHT)
		end
	end,
}

return page
