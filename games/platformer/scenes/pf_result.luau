--!strict
-- The two result screens, "win" and "over": the run's time and coins (and the best time after a win), and
-- a menu: Play again / Try again, Watch replay, Title. Entering one ends the run's recording (kept for
-- Watch replay); after a replay the game arrives here again, live.
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")

local result = {}

local function menuOpts(won: boolean, canReplay: boolean): { [string]: any }
	return {
		at = "center",
		items = {
			{ id = "again", text = if won then "Play again" else "Try again" },
			{ id = "replay", text = "Watch replay", disabled = not canReplay },
			{ id = "title", text = "Title" },
		},
	}
end

local function define(game: plunge.Game, ctx: common.Ctx, name: string, won: boolean)
	local scene = game:scene(name)

	function scene.enter(self: plunge.Scene, params: any)
		local p: any = if type(params) == "table" then params else {}
		self.result = {
			time = tonumber(p.time) or 0,
			coins = tonumber(p.coins) or 0,
			total = tonumber(p.total) or 0,
			best = tonumber(p.best) or 0,
			newBest = p.newBest == true,
		}
		local flow = ctx.flow
		if flow.rec ~= nil then
			flow.last = flow.rec:stop():data()
			flow.rec = nil
		end
		if flow.watching ~= nil then -- the replay has run its course: the game is live again
			flow.watching:stop()
			flow.watching = nil
		end
		self.map = common.map(self)
		self.camera:clampTo(0, 0, self.map.width, self.map.height)
		common.backdrop(self)
		self.camera:moveTo(if won then self.map.width - 160 else 160, self.map.height - 90)
		self.menu = self:menu(name, menuOpts(won, flow.last ~= nil))
		self.audio:stopMusic({ fade = 0.3 })
		self.audio:play(if won then "jingle_win" else "jingle_over")
	end

	function scene.step(self: plunge.Scene, _dt: number)
		common.scrollSky(self)
		local m = self.menu
		common.menuSounds(self, m)
		for _, id in m:chosen() do
			if id == "again" then
				self.game:go("reel", { mode = "record" })
			elseif id == "replay" then
				self.game:go("reel", { mode = "replay" })
			elseif id == "title" then
				self.game:go("title", { fade = common.FADE })
			end
		end
	end

	function scene.hud(self: plunge.Scene, hud: plunge.Hud)
		local r = self.result
		local rate: number = self.game.rate
		hud:panel("result", { title = if won then "LEVEL CLEAR!" else "GAME OVER", at = "center" }, function(p: plunge.Hud)
			p:text("result-time", "Time   " .. common.clock(r.time, rate))
			p:text("result-coins", string.format("Coins  %d/%d", r.coins, r.total))
			if won then
				local best = common.clock(r.best, rate)
				p:text("result-best", if r.newBest then "New best! " .. best else "Best   " .. best, {
					class = if r.newBest then "pf-gold" else nil,
				})
			end
		end)
	end
end

function result.define(game: plunge.Game, ctx: common.Ctx)
	define(game, ctx, "win", true)
	define(game, ctx, "over", false)
end

return result
