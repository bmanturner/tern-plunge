--!strict
-- Feature 25, hot reload that keeps state: game:restore(snapshot) rebuilds a game from another game's
-- snapshot, which is what the Tern adapter does when the plugin's code is reloaded (it snapshots the
-- game about once a second and restores the newest snapshot after the reload). Here R does the same in
-- place: snapshot, then restore into the running game, between steps. The counter, the orbiting gems
-- and the entity references survive; `enter` does not run again, `restored` does (restored=n). A real
-- reload (palette "Reload plugins") keeps them the same way.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local page: kit.Page = {
	feature = 25,
	title = "Hot reload",
	scene = "g_reload",
	hint = "Space +1  R reload in place",
	define = function(game: plunge.Game)
		local s = game:scene("g_reload")

		function s.enter(self: plunge.Scene)
			self.counter = 0
			self.reloads = 0 -- restores (R, or the adapter after a real reload)
			self.inPlace = 0 -- R presses
			self.hub = self:spawn("hub", { x = 160, y = 96, sprite = "dungeon/mimic", scale = 2 })
			self.gems = {}
			for i = 0, 3 do
				table.insert(self.gems, self:spawn("gem", { parent = self.hub, x = math.cos(i * math.pi / 2) * 20, y = math.sin(i * math.pi / 2) * 20, sprite = "tiles/gem", scale = 0.5 }))
			end
		end

		-- After game:restore: the saved fields and entities are back; count the reload.
		function s.restored(self: plunge.Scene, _state: any)
			self.reloads += 1
		end

		-- R: snapshot and restore between steps (game:restore refuses to run inside a step).
		s.onKeyNow = function(self: plunge.Scene, key: string): boolean
			if key ~= "r" then
				return false
			end
			self.inPlace += 1
			local g = self.game
			g:restore(g:snapshot())
			return true
		end

		function s.step(self: plunge.Scene, dt: number)
			if self.input:pressed("action") then
				self.counter += 1
			end
			self.hub.rotation += dt
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-hr-counter", `counter={self.counter}`, kit.TOP_RIGHT)
			hud:text("g-hr-reloads", `in place={self.inPlace} restored={self.reloads}`, kit.TOP_RIGHT)
			hud:text("g-hr-gems", `gems attached={#self.hub.children}`, kit.TOP_RIGHT)
			hud:text("g-hr-ticks", `scene ticks={self.ticks}`, kit.TOP_RIGHT)
		end
	end,
}

return page
