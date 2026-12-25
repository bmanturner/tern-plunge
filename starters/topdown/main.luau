--!strict
-- {{name}}: a top-down room. Walk with the arrow keys (or WASD), pick up the potions, open the chest, and
-- keep away from the slime: it sends you back to the start. R starts over. The room itself is in
-- room.luau, drawn as text.
--
-- Change a number and save: the running game picks up the new code and keeps going from where it was
-- (docs/engine/hot-reload.md). The guides are in the Plunge folder under docs/engine/: core.md (games,
-- scenes, entities), sprites.md (pictures), physics.md and collision.md (moving and bumping), hud.md.
local plunge = require("@plunge")
local room = require("./room")

local SPEED = 70 -- the hero's walking speed, pixels per second
local SLIME_SPEED = 28
local CHEST_POINTS = 5

-- An atlas names pictures on a sheet (docs/engine/atlas-format.md). This one covers assets/dungeon.png,
-- Kenney's Tiny Dungeon: frames are tile numbers, 1 at the top left, 12 per row. `image` is the PNG's
-- file name without ".png"; game.json lists the PNG under "images" so it ships with the game.
local DUNGEON = {
	format = "plunge-atlas",
	version = 1,
	image = "dungeon",
	imageWidth = 192,
	imageHeight = 176,
	tileWidth = 16,
	tileHeight = 16,
	columns = 12,
	count = 132,
	frames = { knight = 98, slime = 109, chest = 90, chest_open = 92, green = 115, red = 116, blue = 117 },
	animations = {},
}

local game = plunge.game({
	size = { 320, 180 }, -- pixels; the pane scales them up by whole numbers
	clear = "#472d3c", -- the dark around the room
	actions = { -- action = the keys that do it (browser key names)
		left = { "ArrowLeft", "a" },
		right = { "ArrowRight", "d" },
		up = { "ArrowUp", "w" },
		down = { "ArrowDown", "s" },
		restart = { "r" },
	},
	assets = { atlases = { dungeon = DUNGEON }, maps = { room = room.map } },
})
game.post:preset("crt") -- the old-TV look; delete this line for crisp pixels (docs/engine/post-effects.md)

local POTIONS = { "red", "green", "blue" }

local play = game:scene("play")

function play.enter(self: plunge.Scene)
	self.map = self:tilemap("room")
	self.camera:clampTo(0, 0, self.map.width, self.map.height) -- centers the room on screen
	self.score = 0
	self.potionsLeft = 0
	self.opened = false -- the chest
	self.ouch = 0 -- steps left of the "ouch" message
	local start = { x = 0, y = 0 }
	for _, thing in room.things do
		if thing.kind == "potion" then
			self.potionsLeft += 1
			local color = POTIONS[(self.potionsLeft - 1) % #POTIONS + 1]
			-- a hitbox makes it something the hero can touch (docs/engine/collision.md)
			self:spawn("potion", { x = thing.x, y = thing.y, sprite = "dungeon/" .. color, hitbox = { r = 5 } })
		elseif thing.kind == "chest" then
			self.chest = self:spawn("chest", { x = thing.x, y = thing.y, sprite = "dungeon/chest", hitbox = { w = 12, h = 10 } })
		elseif thing.kind == "slime" then
			-- a body moves by its vx, vy and stops at solid tiles; bounce = 1 turns it around at walls
			self:spawn("slime", {
				x = thing.x,
				y = thing.y,
				vx = SLIME_SPEED,
				vy = SLIME_SPEED,
				sprite = "dungeon/slime",
				body = { w = 10, h = 8, oy = 4, bounce = 1 },
				turn = 120, -- steps until it picks a new direction
			})
		elseif thing.kind == "hero" then
			start = { x = thing.x, y = thing.y }
		end
	end
	-- spawned last, so it draws over everything else. The hitbox covers its feet only.
	self.hero = self:spawn("hero", { x = start.x, y = start.y, sprite = "dungeon/knight", body = { w = 10, h = 8, oy = 4 } })
	self.start = start
end

function play.step(self: plunge.Scene, dt: number)
	if self.input:pressed("restart") then
		self.game:restart()
		return
	end
	local hero = self.hero
	local dx: number = self.input:axis("left", "right")
	local dy: number = self.input:axis("up", "down")
	local len = math.sqrt(dx * dx + dy * dy)
	if len > 0 then
		dx, dy = dx / len, dy / len -- diagonals are no faster
	end
	-- physics moves the hero by vx, vy after this step and stops it at walls (docs/engine/physics.md)
	hero.vx = dx * SPEED
	hero.vy = dy * SPEED
	if dx ~= 0 then
		hero:flip(dx < 0)
	end

	for _, potion in self:overlaps(hero, "potion") do
		potion:remove()
		self.score += 1
		self.potionsLeft -= 1
	end
	if not self.opened and self:firstOverlap(hero, "chest") then
		self.opened = true
		self.chest:setFrame("dungeon/chest_open")
		self.score += CHEST_POINTS
	end

	for _, slime in self:each("slime") do
		slime.sy = 1 + 0.12 * math.sin(self.ticks / 8) -- a little squish as it goes
		slime.turn -= 1
		if slime.turn <= 0 then -- every so often, a new direction from the game's dice
			local rng = self.game.rng
			slime.vx = rng:pick({ -SLIME_SPEED, SLIME_SPEED })
			slime.vy = rng:pick({ -SLIME_SPEED, SLIME_SPEED })
			slime.turn = rng:int(60, 180)
		end
	end
	if self:firstOverlap(hero, "slime") then
		hero.x, hero.y = self.start.x, self.start.y
		hero.vx, hero.vy = 0, 0 -- no sliding on from the start this step
		self.ouch = 90
	end
	self.ouch = math.max(self.ouch - 1, 0)
end

function play.hud(self: plunge.Scene, hud: plunge.Hud)
	hud:group("score", { at = "top-right" }, function(g)
		g:icon("icon", "dungeon/red")
		g:text("n", `×{self.score}`)
	end)
	if self.potionsLeft == 0 and self.opened then
		hud:text("won", "All the treasure! R plays again.", { at = "bottom" })
	elseif self.ouch > 0 then
		hud:text("ouch", "Slimed! Back to the start.", { at = "bottom" })
	end
end

return game
