--!strict
-- Plunge API sketch: what a small platformer reads like. Shown to the user during longshot-aim.
-- It fixes the feel (plain scenes and entities, named actions, fixed steps), not every name.

local plunge = require("plunge")

local game = plunge.game({
	size = { 320, 180 }, -- virtual pixels, scaled to the pane with hard edges
	tick = 60, -- fixed steps per second; the simulation never sees real time
	seed = 1, -- every run with the same seed and inputs replays exactly
	assets = { atlases = { "hero", "tiles" }, maps = { "level1" }, sounds = { "jump", "coin" } },
	actions = {
		left = { "ArrowLeft", "a", "pad:left" },
		right = { "ArrowRight", "d", "pad:right" },
		jump = { " ", "pad:a" },
	},
})

local level = game:scene("level")

function level:enter()
	self.map = self:tilemap("level1") -- a Tiled JSON export; solid tiles collide
	self.hero = self:spawn("hero", {
		x = 40,
		y = 120,
		body = { w = 10, h = 14, gravity = 900 },
		states = { idle = "hero/idle", run = "hero/run", jump = "hero/jump" },
	})
	self.camera:follow(self.hero, { lerp = 0.15 })
end

function level:step(dt: number)
	local hero, input = self.hero, self.input
	hero.vx = input:axis("left", "right") * 90
	if input:pressed("jump") and hero.body.grounded then
		hero.vy = -260
		self.audio:play("jump")
		self.particles:burst("dust", hero.x, hero.y + 7, { count = 8 })
	end
	if input:released("jump") and hero.vy < 0 then
		hero.vy *= 0.4 -- a short hop when the key comes up early
	end
	hero:state(if not hero.body.grounded then "jump" elseif hero.vx ~= 0 then "run" else "idle")

	for _, coin in self:overlaps(hero, "coin") do
		coin:remove()
		self.save.coins += 1 -- `save` persists by itself
		self.audio:play("coin")
	end
	if hero.y > self.map.height then
		game:go("gameover", { fade = 0.3 })
	end
end

function level:hud(hud)
	hud:text("coins", `Coins {self.save.coins}`, { at = "top-left" })
end

-- The same game runs without Tern, for tests, replays and agents:
--   local run = plunge.headless(game, { seed = 7 })
--   run:press("right"); run:steps(30); run:press("jump"); run:steps(20)
--   assert(run:scene().hero.y < 120)
--   print(run:snapshot()) -- the whole game state as plain data

return game
