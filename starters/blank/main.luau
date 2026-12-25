--!strict
-- {{name}}: the smallest complete Plunge game. One sprite you move with the arrow keys (or WASD), standing
-- on a crate, and a line of text. Change a number below and save: the running game picks up the new code
-- and keeps going from where it was (docs/engine/hot-reload.md).
--
-- The guides live in the Plunge folder under docs/engine/: core.md (games, scenes, entities), sprites.md
-- and atlas-format.md (pictures), input.md (keys), hud.md (text over the game).
local plunge = require("@plunge")

local SPEED = 90 -- pixels per second
local SKY = "#dff6f5"

-- Pictures come from atlases: a PNG cut into a grid of frames numbered 1, 2, 3… left to right, top to
-- bottom (docs/engine/atlas-format.md). Both sheets are Kenney's Pixel Platformer (assets/License.txt).
-- `image` is the PNG's file name without ".png"; game.json lists the PNG under "images" so it ships.
local CHARACTERS = {
	format = "plunge-atlas",
	version = 1,
	image = "characters",
	imageWidth = 216,
	imageHeight = 72,
	tileWidth = 24,
	tileHeight = 24,
	columns = 9,
	count = 27,
	frames = { alien = 1, alien_step = 2 }, -- try 5 and 6 for the pink one
	animations = {
		stand = { frames = { "alien" }, fps = 1 },
		walk = { frames = { "alien", "alien_step" }, fps = 8 },
	},
}
local TILES = {
	format = "plunge-atlas",
	version = 1,
	image = "tiles",
	imageWidth = 360,
	imageHeight = 162,
	tileWidth = 18,
	tileHeight = 18,
	columns = 20,
	count = 180,
	frames = { crate = 7 },
	animations = {},
}

-- The game: a 320×180 pixel screen (scaled up by whole numbers to fit the pane), 60 steps a second, the
-- keys each action listens to ("a" and "ArrowLeft" are key names as the browser spells them), and the
-- atlases by name.
local game = plunge.game({
	size = { 320, 180 },
	clear = SKY,
	actions = {
		left = { "ArrowLeft", "a" },
		right = { "ArrowRight", "d" },
		up = { "ArrowUp", "w" },
		down = { "ArrowDown", "s" },
	},
	assets = { atlases = { characters = CHARACTERS, tiles = TILES } },
})
game.post:preset("crt") -- the old-TV look; delete this line for crisp pixels (docs/engine/post-effects.md)

-- A scene is one screen of the game (a title, a level, a menu). This game has one.
local play = game:scene("play")

-- enter runs once when the scene starts: spawn what is in it. x, y is where a sprite's center goes;
-- scale = 2 draws it twice as big (whole numbers keep the pixels crisp).
function play.enter(self: plunge.Scene)
	self:spawn("crate", { x = 160, y = 126, scale = 2, sprite = "tiles/crate" })
	self.alien = self:spawn("alien", { x = 160, y = 84, scale = 2, sprite = "characters/stand" })
end

-- step runs 60 times a second. dt is the time of one step in seconds (1/60), so SPEED * dt is how far the
-- alien goes in one step.
function play.step(self: plunge.Scene, dt: number)
	local alien = self.alien
	local dx: number = self.input:axis("left", "right") -- -1, 0 or 1
	local dy: number = self.input:axis("up", "down")
	alien.x = math.clamp(alien.x + dx * SPEED * dt, 24, 296) -- stay on screen
	alien.y = math.clamp(alien.y + dy * SPEED * dt, 24, 156)
	if dx ~= 0 or dy ~= 0 then
		alien:play("walk")
	else
		alien:play("stand")
	end
	if dx ~= 0 then
		alien:flip(dx < 0) -- face the way it walks
	end
end

-- hud runs every frame: text and icons drawn over the game in small dark pills (docs/engine/hud.md).
function play.hud(self: plunge.Scene, hud: plunge.Hud)
	hud:text("hello", "Hi from {{name}}! Arrows or WASD move me.", { at = "top" })
end

return game
