--!strict
-- Watch: plays the last run back (feature 15). The recording was made with plunge.record from room 1's
-- entry; a replay restores that start snapshot and re-applies every recorded input step by step. A
-- replay takes over the game it runs on, and a restore cannot happen inside a step, so the viewer builds
-- a second game from the same definitions (dg_game.new), replays the run there with plunge.replay, and
-- shows that game's canvas layers in its own, one replayed step per step, until the recording ends (or
-- Enter / Escape). Then it goes back to the result screen. Sounds of the replay are passed on.
local plunge = require("../../../engine/src/plunge")
local common = require("./dg_common")

local M = {}

local VIEW_LAYERS = { "floor", "world", "light", "fx" }
local HEARTS = {
	at = "top-left",
	per = 2,
	icons = { full = "pix/heart", half = "pix/heart_half", empty = "pix/heart_empty" },
}
local BANNER = { at = "top", class = "dg-replay" }
local PURSE = { at = "top-right" }
local SKIP = { at = "bottom", y = -4, class = "dg-dim" }

-- Draws the replayed game's layer `e.src` (its items are final: camera and lighting already applied).
local function drawView(e: any, items: { any })
	local frame = e.scene._gframe
	if frame == nil then
		return
	end
	for _, layer in frame.layers do
		if layer.name == e.src then
			for _, item in layer.items do
				table.insert(items, item)
			end
		end
	end
end

local function goBack(self: any)
	if self.leaving then
		return
	end
	self.leaving = true
	local res = self.res or {}
	self.game:go(self.back, {
		time = res.time,
		coins = res.coins,
		kills = res.kills,
		room = res.room,
		best = res.best,
		quiet = true,
		fade = 0.4,
	})
end

function M.define(game: plunge.Game, session: common.Session, build: (opts: { viewer: boolean? }?) -> plunge.Game)
	local watch = game:scene("watch")
	watch.lighting = false

	function watch.enter(self: plunge.Scene, params: any)
		local p: any = if type(params) == "table" then params else {}
		self.back = if type(p.back) == "string" then p.back else "title"
		self.res = if type(p.res) == "table" then p.res else {}
		self.played = 0
		self.total = 0
		local last = session.last
		if last == nil then
			goBack(self)
			return
		end
		self.total = last.data.steps
		self.result = last.result
		local ghost = build({ viewer = true })
		ghost:drain() -- its start-up messages (pads, save loads) are not ours to send
		self._ghost = ghost
		self._run = plunge.replay(ghost, last.data)
		for _, name in VIEW_LAYERS do
			self:spawn("view", { layer = name, src = name, draw = drawView })
		end
		self._gframe = ghost:frame()
		self.audio:music("music_level", { fade = 0.5 })
	end

	-- The replayed game is not part of a snapshot: after a hot reload, go back to the result screen.
	function watch.restored(self: plunge.Scene, _state: any)
		self.leaving = false
		goBack(self)
	end

	function watch.step(self: plunge.Scene, _dt: number)
		local run = self._run
		if run == nil or self.leaving then
			return
		end
		local input = self.input
		local skip = input:pressed("confirm") or input:pressed("back") or input:pressed("pause")
		if not run.done and not skip then
			local ghost = self._ghost
			ghost:step()
			self.played += 1
			for _, msg in ghost:drain() do
				local line = msg.line
				if msg.kind == "audio" and type(line) == "string" and string.sub(line, 1, 5) == "play " then
					self.game:send(msg)
				end
			end
			self._gframe = ghost:frame()
		end
		if run.done or skip then
			goBack(self)
		end
	end

	function watch.hud(self: plunge.Scene, hud: plunge.Hud)
		local rate = self.game.rate
		hud:text("replay", `REPLAY  {common.formatTime(self.played, rate)} / {common.formatTime(self.total, rate)}`, BANNER)
		local ghost = self._ghost
		local top: any = if ghost ~= nil then ghost:current() else nil
		if top ~= nil and top.name == "level" then
			hud:bar("r-hp", top.hp, common.MAX_HP, HEARTS)
			hud:group("r-purse", PURSE, function(g: any)
				g:icon("r-coin", "pix/coin")
				g:text("r-coins", common.count(top.coins))
			end)
		end
		hud:text("skip", "Enter / Esc: stop watching", SKIP)
	end
end

return M
