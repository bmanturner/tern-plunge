--!strict
-- Plunge Bench: the block the live real-window check measures (docs/engine/tern-adapter.md, "Bench").
-- `bench = true` turns on the adapter's counters (the `.bench-status` line). Keys, or the controls in
-- `.bench-bar`: 1 idle (no sprites, no sound), 2 2000 moving Kenney sprites, 3 busy host for 300 ms,
-- 4 a timed `ping` to the helper on every step (silent: no `play` lines), 5 heartbeat 16 ms,
-- 6 heartbeat 8 ms, R reset the counters (bundle and host).
local plunge = require("../../engine/src/plunge")

local SPRITES = 2000
local SHEET = "bench_dungeon" -- assets/bench_dungeon.png: Kenney Tiny Dungeon, 12 x 11 tiles of 16 px
local SHEET_W, SHEET_H = 192, 176
local TILE = 16
local TILES = 12 * 11
local W, H = 320, 180

local game = plunge.game({
	size = { W, H },
	tick = 60,
	seed = 1,
	bench = true,
	hotReload = false, -- measurements start clean on every load
	layers = { "sprites" },
	clear = "#14101c",
})

-- Reused canvas items: each sprite is a clip of one tile around the whole sheet, offset to that tile.
local clips: { { any } } = {}
local images: { { any } } = {}
local sx: { number } = {}
local sy: { number } = {}
local x0: { number } = {}
local y0: { number } = {}
local vx: { number } = {}
local vy: { number } = {}
for i = 1, SPRITES do
	local tile = (i * 7) % TILES
	sx[i] = (tile % 12) * TILE
	sy[i] = (tile // 12) * TILE
	x0[i] = (i * 37) % (W + TILE)
	y0[i] = (i * 53) % (H + TILE)
	vx[i] = ((i * 13) % 9 - 4) * 0.25 + 0.125 -- px per step, never 0
	vy[i] = ((i * 29) % 7 - 3) * 0.25
	local image: { any } = { "image", 0, 0, SHEET_W, SHEET_H, SHEET }
	images[i] = image
	clips[i] = { "clip", 0, 0, TILE, TILE, { image } }
end

-- The swarm's draw: positions follow the tick (deterministic), wrapping around the screen.
local function drawSwarm(_e: any, items: { any })
	local t = game.tick
	for i = 1, SPRITES do
		local x = math.floor((x0[i] + vx[i] * t) % (W + TILE)) - TILE
		local y = math.floor((y0[i] + vy[i] * t) % (H + TILE)) - TILE
		local clip = clips[i]
		clip[2], clip[3] = x, y
		local image = images[i]
		image[2], image[3] = x - sx[i], y - sy[i]
		table.insert(items, clip)
	end
end

local main = game:scene("main")

function main:enter()
	self.mode = "idle"
	self.sound = false
	self.pings = 0
	self.swarm = self:spawn("swarm", { x = 0, y = 0, draw = drawSwarm, visible = false })
end

function main.step(self: plunge.Scene, _dt: number)
	local input = self.input
	if input:keyPressed("1") then
		self.mode = "idle"
		self.sound = false
	end
	if input:keyPressed("2") then
		self.mode = "sprites"
	end
	if input:keyPressed("3") then
		game:send({ kind = "bench", op = "busy", ms = 300 })
	end
	if input:keyPressed("4") then
		self.sound = true
	end
	if input:keyPressed("5") then
		game:send({ kind = "bench", op = "period", ms = 16 })
	end
	if input:keyPressed("6") then
		game:send({ kind = "bench", op = "period", ms = 8 })
	end
	if input:keyPressed("r") then
		game:send({ kind = "bench", op = "reset" })
	end
	self.swarm.visible = self.mode == "sprites"
	if self.sound then
		self.pings += 1
		game:send({ kind = "audio", line = "ping " .. self.pings })
	end
end

function main:hud(hud)
	hud:text("tick", "tick " .. game.tick, { at = "top-right" })
	hud:text("mode", tostring(self.mode) .. (if self.sound then " + sound" else ""), { at = "top-left" })
end

return game
