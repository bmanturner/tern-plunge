--!strict
-- Feature 15, determinism and replay: a small game of its own (six balls with random velocities from
-- its seeded RNG, kicked upward while its "push" key is down) runs inside the page. The page records
-- 180 steps of it with scripted key presses (plunge.record), then replays the recording on the same
-- game (plunge.replay) and verifies every checkpoint hash: verify=ok. D replays a copy with one key
-- press dropped, which verify reports as diverged at the first checkpoint after it.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local STEPS = 180
local EVERY = 30
-- Scripted input for the recording: step -> key event.
local SCRIPT: { [number]: { [string]: any } } = {
	[30] = { type = "keydown", key = "p" },
	[55] = { type = "keyup", key = "p" },
	[100] = { type = "keydown", key = "p" },
	[120] = { type = "keyup", key = "p" },
}
local COLORS = { kit.RED, kit.GOLD, kit.GREEN, kit.BLUE, kit.WHITE, "#c89aff" }
local BOX_X, BOX_Y, BOX_W, BOX_H = 60, 40, 200, 110

-- The recorded game: balls bouncing in a box, all randomness from its seeded RNG.
local function newSub(): plunge.Game
	local sub = plunge.game({ size = { 320, 180 }, seed = 7, actions = { push = { "p" } } })
	local arena = sub:scene("arena")
	function arena.enter(self: plunge.Scene)
		self.balls = {}
		for i = 1, #COLORS do
			table.insert(self.balls, self:spawn("ball", {
				x = self.rng:float(BOX_X + 10, BOX_X + BOX_W - 10),
				y = self.rng:float(BOX_Y + 10, BOX_Y + BOX_H - 10),
				vx = self.rng:float(-80, 80),
				vy = self.rng:float(-80, 80),
			}))
		end
	end
	function arena.step(self: plunge.Scene, dt: number)
		local push = self.input:held("push")
		for _, b in self.balls do
			b.vy += (if push then -400 else 200) * dt
			b.x += b.vx * dt
			b.y += b.vy * dt
			if b.x < BOX_X + 4 or b.x > BOX_X + BOX_W - 4 then
				b.vx = -b.vx
				b.x = math.clamp(b.x, BOX_X + 4, BOX_X + BOX_W - 4)
			end
			if b.y < BOX_Y + 4 or b.y > BOX_Y + BOX_H - 4 then
				b.vy = -b.vy * 0.9
				b.y = math.clamp(b.y, BOX_Y + 4, BOX_Y + BOX_H - 4)
			end
		end
	end
	return sub
end

-- Starts replaying `data` on the page's game.
local function startReplay(self: any, data: { [string]: any }, label: string)
	self._run = plunge.replay(self._sub, data)
	self.phase = label
	self.result = "-"
end

local page: kit.Page = {
	feature = 15,
	title = "Replay",
	scene = "g_replay",
	hint = "D replay with a dropped key",
	define = function(game: plunge.Game)
		local s = game:scene("g_replay")

		s.restored = kit.reenter -- its state is more than plain data (see kit.reenter)

		function s.enter(self: plunge.Scene)
			self:spawn("box", { layer = "bg", x = BOX_X + BOX_W / 2, y = BOX_Y + BOX_H / 2, rect = { w = BOX_W, h = BOX_H, stroke = kit.LINE, width = 1 } })
			self.dots = {}
			for i, c in COLORS do
				self.dots[i] = self:spawn("dot", { rect = { w = 6, h = 6, fill = c, radius = 3 } })
			end
			self._sub = newSub()
			self._rec = plunge.record(self._sub, { every = EVERY })
			self.phase = "record"
			self.recorded = 0
			self.result = "-"
			self.hash = "-"
		end

		function s.step(self: plunge.Scene, _dt: number)
			local sub = self._sub
			if self.phase == "record" then
				local ev = SCRIPT[self.recorded]
				if ev ~= nil then
					sub:input(ev)
				end
				sub:step()
				self.recorded += 1
				if self.recorded >= STEPS then
					self._data = self._rec:stop():data()
					self.hash = string.sub(self._data.final, 1, 8)
					startReplay(self, self._data, "replay")
				end
			elseif self._run ~= nil then
				local run = self._run
				if not run.done then
					run:steps(1)
				end
				if run.done then
					local r = run:verify()
					self.result = if r.ok then "ok" else `diverged at step {r.step}`
					self._run = nil
				end
			end
			if self.phase ~= "record" and self._run == nil and self.input:pressed("detach") then
				local copy = table.clone(self._data)
				copy.events = table.clone(copy.events)
				table.remove(copy.events, 1) -- the first push key press
				startReplay(self, copy, "replay without a key")
			end
			local cur = sub:current()
			if cur ~= nil then
				for i, b in cur.balls do
					self.dots[i].x = b.x
					self.dots[i].y = b.y
				end
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local run = self._run
			local played = if run ~= nil then run.played else STEPS
			hud:text("g-rp-phase", `phase={self.phase}`, kit.TOP_RIGHT)
			hud:text("g-rp-steps", if self.phase == "record" then `recorded={self.recorded}/{STEPS}` else `replayed={played}/{STEPS}`, kit.TOP_RIGHT)
			hud:text("g-rp-hash", `final hash={self.hash}`, kit.TOP_RIGHT)
			hud:text("g-rp-verify", `verify={self.result}`, kit.TOP_RIGHT)
		end
	end,
}

return page
