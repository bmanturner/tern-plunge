--!strict
-- Loading (the start scene): preloads every atlas, map and sound of the manifest, two per step, then goes
-- on to the title, or straight into the level when a run (or its replay) restarted the game.
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")

local loading = {}

function loading.define(game: plunge.Game, ctx: common.Ctx)
	local scene = game:scene("loading")
	scene.clear = common.SKY -- the same sky as the scenes around it, so a restart does not flash

	function scene.enter(self: plunge.Scene)
		self.assets:preload(nil, { perStep = 2 })
	end

	-- The switch applies at the next step, so this runs once after everything has loaded (also when a
	-- hot reload dropped a switch that was still pending).
	function scene.step(self: plunge.Scene, _dt: number)
		if self.assets:ready() then
			local flow = ctx.flow
			local nextScene = flow.next or "title"
			flow.next = nil
			self.game:go(nextScene, { fade = common.FADE })
		end
	end

	function scene.hud(self: plunge.Scene, hud: plunge.Hud)
		local loaded, total = self.assets:progress()
		hud:text("loading", `LOADING {loaded}/{total}`, { at = "center", class = "pf-loadtext" })
	end
end

return loading
