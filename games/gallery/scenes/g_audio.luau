--!strict
-- Feature 10, audio: Space plays a click (with pitch variance), X a laser panned left/center/right in
-- turn, M starts and stops the jingle as music, ↑/↓ change the master volume. Every call becomes a
-- helper protocol line; the HUD shows the last lines sent (audio.log) and the last lines the helper sent
-- back (`loaded click …` once it decoded the file). The gallery runs its helper with --max-gain 0, so
-- tests are silent.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local PANS = { -0.8, 0, 0.8 }
local BAR_X, BAR_Y, BAR_W = 40, 150, 120

local page: kit.Page = {
	feature = 10,
	title = "Audio",
	scene = "g_audio",
	hint = "Space click  X laser  M music  Up/Down volume",
	define = function(game: plunge.Game)
		local s = game:scene("g_audio")

		function s.enter(self: plunge.Scene)
			self.clicks = 0
			self.lasers = 0
			self.speaker = self:spawn("speaker", { x = 160, y = 80, rect = { w = 24, h = 24, fill = kit.PANEL, radius = 4 } })
			self.pulse = self:spawn("pulse", { x = 160, y = 80, rect = { w = 24, h = 24, stroke = kit.GOLD, width = 1, radius = 12 } })
			self:spawn("volback", { layer = "ui", x = BAR_X + BAR_W / 2, y = BAR_Y, rect = { w = BAR_W, h = 6, fill = kit.PANEL, radius = 3 } })
			self.volbar = self:spawn("volbar", { layer = "ui", x = BAR_X, y = BAR_Y, rect = { w = 0, h = 6, fill = kit.GOLD, radius = 3 } })
		end

		function s.step(self: plunge.Scene, _dt: number)
			local input, audio = self.input, self.audio
			if input:pressed("action") then
				audio:play("click", { pitchVar = 0.1 })
				self.clicks += 1
				self.pulse.sx, self.pulse.sy = 1, 1
			end
			if input:pressed("fire") then
				self.lasers += 1
				local pan = PANS[(self.lasers - 1) % #PANS + 1]
				audio:play("laser", { pan = pan, vol = 0.8 })
				self.pulse.x = 160 + pan * 100
				self.pulse.sx, self.pulse.sy = 1, 1
			end
			if input:keyPressed("m") then
				if audio.track == nil then
					audio:music("jingle", { loop = false })
				else
					audio:stopMusic({ fade = 0.5 })
				end
			end
			-- edges, not held state: a key tapped within one step is pressed but no longer held
			local up = (if input:pressed("up") then 1 else 0) - (if input:pressed("down") then 1 else 0)
			if up ~= 0 then
				local v: number = audio:volume("master")
				audio:volume("master", math.clamp(math.round((v + up * 0.1) * 10) / 10, 0, 1))
			end
			-- the ring grows after each sound
			local p = self.pulse
			if p.sx < 4 then
				p.sx += 0.05
				p.sy = p.sx
			end
			local v: number = audio:volume("master")
			self.volbar.rect.w = BAR_W * v
			self.volbar.x = BAR_X + BAR_W * v / 2
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local audio = self.audio
			hud:text("g-au-plays", `clicks={self.clicks} lasers={self.lasers}`, kit.TOP_RIGHT)
			hud:text("g-au-music", `music={audio.track or "off"}`, kit.TOP_RIGHT)
			hud:text("g-au-volume", `master={audio:volume("master")}`, kit.TOP_RIGHT)
			-- the last three plays and helper lines, newest first
			local log = audio.log
			for i = 1, math.min(3, #log) do
				local e = log[#log + 1 - i]
				hud:text(`g-au-log{i}`, `sent {e.kind} {e.name} t={e.tick}`, kit.TOP_RIGHT)
			end
			local lines = self.helperlog.lines
			for i = 1, math.min(3, #lines) do
				hud:text(`g-au-helper{i}`, `helper: {lines[#lines + 1 - i]}`, kit.TOP_RIGHT)
			end
		end
	end,
}

return page
