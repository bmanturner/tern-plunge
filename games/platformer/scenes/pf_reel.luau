--!strict
-- The reel: the one step between a menu and a run. It starts recording a new run (Start, Play again,
-- Restart) or starts replaying the last one (Watch replay). Both restart the game at the end of this
-- step; the loading scene then goes straight to the level (flow.next), so a replay re-runs exactly the
-- steps that were recorded and the game is live again at the result screen where it began.
--
-- The reel holds nothing of its own, so the feature data a recording keeps from its start (and a replay
-- puts back first) is the same small state on both sides.
local plunge = require("../../../engine/src/plunge")
local common = require("./pf_common")

local reel = {}

function reel.define(game: plunge.Game, ctx: common.Ctx)
	local scene = game:scene("reel")
	scene.clear = common.SKY

	function scene.enter(self: plunge.Scene, params: any)
		self.mode = if type(params) == "table" and params.mode == "replay" then "replay" else "record"
		self.started = false
	end

	function scene.step(self: plunge.Scene, _dt: number)
		if self.started then
			return
		end
		self.started = true
		local flow = ctx.flow
		if flow.rec ~= nil then
			flow.rec:stop()
			flow.rec = nil
		end
		if flow.watching ~= nil then
			flow.watching:stop()
			flow.watching = nil
		end
		flow.next = "level"
		local ok: boolean, handle: any
		if self.mode == "replay" and flow.last ~= nil then
			ok, handle = pcall(plunge.replay, self.game, flow.last)
			flow.watching = if ok then handle else nil
		else
			-- every = 0: no checkpoint hashes while playing (one hash when the run ends)
			ok, handle = pcall(plunge.record, self.game, { every = 0 })
			flow.rec = if ok then handle else nil
		end
		if not ok then
			-- Something outside already records or replays the game (tools/play.py, a test): play on
			-- without a recording of our own.
			flow.next = nil
			self.game:go("level", { fade = common.FADE })
		end
	end
end

return reel
