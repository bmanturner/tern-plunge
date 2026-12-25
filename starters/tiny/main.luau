--!strict
-- {{name}}: a tiny game. 160×90 pixels and the 16 colors of plunge.palettes.tiny, like a fantasy console.
-- Run with ← → (or A/D), jump with Space (or ↑, W, Z) and catch the fireflies. The bat wants them too:
-- when it touches you, you drop one. R starts over.
--
-- Change a number and save: the running game picks up the new code and keeps going from where it was
-- (docs/engine/hot-reload.md). The guides are in the Plunge folder under docs/engine/: core.md (games,
-- scenes, entities), sprites.md (pictures), physics.md (gravity, jumping), hud.md, tiny.md.
local plunge = require("@plunge")

-- The palette: C[1] … C[16] are "#rrggbb" strings (names in plunge.palettes.tinyNames):
--    1 night    2 slate    3 stone    4 paper    5 wine     6 red      7 orange   8 gold
--    9 skin    10 bark    11 forest  12 grass   13 lime    14 navy    15 blue    16 sky
-- Everything this game draws uses them: the clear color, the rects below, and assets/tiny.png (three
-- Kenney Tiny Dungeon tiles recolored to the palette; assets/License.txt).
local C = plunge.palettes.tiny
local NIGHT, STONE, PAPER, GOLD, LIME = C[1], C[3], C[4], C[8], C[13]

local RUN = 60 -- pixels per second
local JUMP = 190 -- take-off speed: about 30 pixels high with the gravity below
local FLOOR = 64 -- the top of the bricks

local game = plunge.game({
	size = { 160, 90 },
	clear = NIGHT,
	actions = {
		left = { "ArrowLeft", "a" },
		right = { "ArrowRight", "d" },
		jump = { " ", "ArrowUp", "w", "z" }, -- " " is Space
		restart = { "r" },
	},
	physics = { gravity = 600 }, -- px/s² (docs/engine/physics.md)
	assets = {
		atlases = { -- one 48×16 sheet, three 16×16 frames (docs/engine/atlas-format.md)
			tiny = {
				format = "plunge-atlas",
				version = 1,
				image = "tiny", -- assets/tiny.png, listed under "images" in game.json
				imageWidth = 48,
				imageHeight = 16,
				tileWidth = 16,
				tileHeight = 16,
				columns = 3,
				count = 3,
				frames = { hero = 1, bat = 2, brick = 3 },
				animations = {},
			},
		},
	},
})
game.post:preset("crt") -- the old-TV look; delete this line for crisp pixels (docs/engine/post-effects.md)

local play = game:scene("play")

-- A firefly somewhere above the floor, placed by the game's dice (seeded: the same every run).
local function newFirefly(self: plunge.Scene)
	local rng = self.game.rng
	self:spawn("firefly", { x = rng:int(8, 152), y = rng:int(16, 50), rect = { w = 2, h = 2, fill = GOLD }, hitbox = { r = 4 } })
end

function play.enter(self: plunge.Scene)
	-- the sky: a round moon (a rect with a radius) and a few stars
	self:spawn("moon", { x = 22, y = 14, rect = { w = 10, h = 10, radius = 5, fill = PAPER } })
	for _, star in { { 50, 8 }, { 71, 22 }, { 98, 6 }, { 121, 17 }, { 146, 9 }, { 37, 30 } } do
		self:spawn("star", { x = star[1], y = star[2], rect = { w = 1, h = 1, fill = STONE } })
	end
	-- the floor: one solid body you stand on, and bricks drawn over it
	self:spawn("floor", { x = 80, y = FLOOR + 16, body = { w = 160, h = 32, static = true } })
	for col = 0, 9 do
		for row = 0, 1 do
			self:spawn("brick", { x = col * 16 + 8, y = FLOOR + row * 16 + 8, sprite = "tiny/brick" })
		end
	end
	self.bat = self:spawn("bat", { x = 80, y = 26, sprite = "tiny/bat", hitbox = { w = 12, h = 8 } })
	-- the hero's hitbox is its body; `oy` puts the frame's bottom on the hitbox's bottom
	self.hero = self:spawn("hero", {
		x = 30,
		y = FLOOR - 6,
		sprite = { atlas = "tiny", frame = "hero", oy = 10 },
		body = { w = 8, h = 12 },
	})
	self.caught = 0
	self.safe = 0 -- steps the bat cannot take another firefly (the hero blinks)
	newFirefly(self)
end

function play.step(self: plunge.Scene, dt: number)
	if self.input:pressed("restart") then
		self.game:restart()
		return
	end
	local hero, bat, input = self.hero, self.bat, self.input
	local dir: number = input:axis("left", "right")
	hero.vx = dir * RUN
	hero.x = math.clamp(hero.x, 4, 156)
	if dir ~= 0 then
		hero:flip(dir < 0)
	end
	if input:pressed("jump") and hero.body.grounded then
		hero.vy = -JUMP
	end

	-- the bat loops over the floor on two waves; its whole path comes from the scene's step count
	local t = self.ticks / 60 -- seconds
	bat.x = 80 + 62 * math.sin(t * 0.9)
	bat.y = 28 + 12 * math.sin(t * 2.3)
	bat:flip(math.cos(t * 0.9) < 0) -- face the way it flies
	bat.sy = if self.ticks % 12 < 6 then 1 else 0.75 -- flap

	for _, firefly in self:each("firefly") do
		firefly.rect.fill = if self.ticks % 40 < 20 then GOLD else LIME -- blink
		if self:firstOverlap(firefly, "hero") then
			firefly:remove()
			self.caught += 1
			newFirefly(self)
		end
	end
	if self.safe > 0 then
		self.safe -= 1
	elseif self:firstOverlap(hero, "bat") and self.caught > 0 then
		self.caught -= 1
		self.safe = 90
	end
	hero.visible = self.safe % 10 < 5
end

function play.hud(self: plunge.Scene, hud: plunge.Hud)
	hud:text("caught", `{self.caught} caught`, { at = "top-right" })
	if self.ticks < 300 then
		hud:text("help", "Arrows run, Space jumps", { at = "bottom" })
	end
end

return game
