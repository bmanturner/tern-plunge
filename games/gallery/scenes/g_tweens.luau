--!strict
-- Feature 12, tweens and timers: six boxes race from x=104 to x=290 over 120 steps (2 s), each with
-- another easing curve (the labels on the left carry the box's colour and its current x). A timer
-- ticks every 0.5 s four times, a one-shot timer fires at 2.5 s, and a sequence moves the bottom box
-- out, waits, and brings it back with a bounce. Space starts everything over.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local FROM, TO = 104, 290
local DURATION = { ticks = 120 }
local EASES = { "linear", "outQuad", "inOutCubic", "outBack", "outElastic", "outBounce" }
local COLORS = { "#ff7a7a", "#ffb84a", "#f4e05a", "#7ee07a", "#6ac8ff", "#c89aff" }
-- Row centres line up with the HUD's "left" column of six labels (11.2 px lines, 2 px gaps, centred).
local ROW_Y = { 57, 70, 83, 97, 110, 123 }
local SEQ_Y = 150

local LABELS: { { [string]: any } } = {}
for i = 1, #EASES do
	LABELS[i] = { at = "left", class = `g-c{i}` }
end

-- Starts (or restarts) every tween and timer of the page.
local function start(self: plunge.Scene)
	self.tweens:cancelAll()
	self.timers:cancelAll()
	self.done = 0
	self.fired = 0
	self.after = false
	self.seqDone = false
	for i, box in self.boxes do
		box.x = FROM
		self.tweens:to(box, DURATION, { x = TO }, {
			ease = EASES[i],
			onDone = function()
				self.done += 1
			end,
		})
	end
	self.timers:every(0.5, function()
		self.fired += 1
		return nil
	end, { count = 4 })
	self.timers:after(2.5, function()
		self.after = true
	end)
	local seq = self.seqBox
	seq.x = FROM
	seq.y = SEQ_Y
	self.tweens:sequence({
		{ seq, 0.75, { x = TO }, { ease = "inOutSine" } },
		0.25,
		{ seq, 1, { x = FROM }, { ease = "outBounce" } },
	}, {
		onDone = function()
			self.seqDone = true
		end,
	})
end

local page: kit.Page = {
	feature = 12,
	title = "Tweens and timers",
	scene = "g_tweens",
	hint = "Space restart",
	define = function(game: plunge.Game)
		local s = game:scene("g_tweens")

		s.restored = kit.reenter -- its state is more than plain data (see kit.reenter)

		function s.enter(self: plunge.Scene)
			self.boxes = {}
			for i = 1, #EASES do
				self:spawn("rail", { layer = "bg", x = (FROM + TO) / 2, y = ROW_Y[i], rect = { w = TO - FROM, h = 1, fill = kit.LINE } })
				self.boxes[i] = self:spawn("box", { x = FROM, y = ROW_Y[i], rect = { w = 8, h = 8, fill = COLORS[i], radius = 2 } })
			end
			self.seqBox = self:spawn("seq", { x = FROM, y = SEQ_Y, rect = { w = 10, h = 10, fill = kit.WHITE, radius = 5 } })
			start(self)
		end

		function s.step(self: plunge.Scene, _dt: number)
			if self.input:pressed("action") then
				start(self)
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			for i, box in self.boxes do
				hud:text(`g-tw-{i}`, `{EASES[i]} x={kit.round(box.x)}`, LABELS[i])
			end
			hud:text("g-tw-done", `done={self.done}/{#EASES}`, kit.TOP_RIGHT)
			hud:text("g-tw-timer", `timer={self.fired}/4`, kit.TOP_RIGHT)
			hud:text("g-tw-after", `after 2.5s={kit.yes(self.after)}`, kit.TOP_RIGHT)
			hud:text("g-tw-seq", `sequence={if self.seqDone then "done" else "running"}`, kit.TOP_RIGHT)
		end
	end,
}

return page
