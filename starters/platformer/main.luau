--!strict
-- {{name}}: a little platformer. Run with ← → (or A/D), jump with Space (or ↑, W, Z; a tap is a short
-- hop), collect the coins, jump on the blue walker, and reach the flag. Falling in the pit or bumping the
-- walker sends you back to the start; R starts over. The level is in level.luau, drawn as text; the
-- pictures are named in art.luau.
--
-- Change a number and save: the running game picks up the new code and keeps going from where it was
-- (docs/engine/hot-reload.md). The guides are in the Plunge folder under docs/engine/: core.md (games,
-- scenes, entities), sprites.md (pictures), physics.md (gravity, jumping), camera.md, hud.md.
local plunge = require("@plunge")
local level = require("./level")
local art = require("./art")

local RUN = 100 -- pixels per second
local JUMP = 330 -- take-off speed: about 3 tiles high with the gravity below
local HOP = 0.45 -- letting go of jump while rising keeps this much of the speed (a short hop)
local WALKER_SPEED = 30
local HAZE = "#c2e3e8" -- below the hills; the sky above is `clear` in plunge.game
-- The band of clouds and hills between them is a picture, not a color: frames 9-12 of
-- assets/backgrounds.png, spawned in play.enter ("hills"). Delete that loop to remove it, or use
-- frames 13-14 (desert) or 15-16 (green) and match HAZE and `clear` to them. Recoloring the PNG
-- itself: `tools/atlas.py tint` (docs/engine/sprites.md, "Tint").

local game = plunge.game({
	size = { 320, 180 },
	clear = "#dff6f5", -- the sky
	actions = {
		left = { "ArrowLeft", "a" },
		right = { "ArrowRight", "d" },
		jump = { " ", "ArrowUp", "w", "z" }, -- " " is Space
		restart = { "r" },
	},
	layers = { "bg", "world" }, -- drawn in this order
	layer = "world", -- where things go unless they say otherwise
	camera = { parallax = { bg = { 0.25, 0.25 } } }, -- the far hills move at a quarter of the speed
	physics = { gravity = 1000, maxFall = 420 }, -- px/s² and px/s, for every body (docs/engine/physics.md)
	assets = {
		atlases = { characters = art.characters, tiles = art.tiles, backgrounds = art.backgrounds },
		maps = { level = level.map },
	},
})
game.post:preset("crt") -- the old-TV look; delete this line for crisp pixels (docs/engine/post-effects.md)

local play = game:scene("play")

function play.enter(self: plunge.Scene)
	self.map = self:tilemap("level", { layers = { Ground = "world" } }) -- map layer → our layer
	self.camera:clampTo(0, 0, self.map.width, self.map.height) -- never show past the level's edges
	for i = 0, 19 do -- the band of clouds and trees, and the haze below it
		self:spawn("hills", { layer = "bg", x = i * 24 + 12, y = 108, sprite = `backgrounds/{9 + i % 4}` })
	end
	self:spawn("haze", { layer = "bg", x = 240, y = 150, rect = { w = 480, h = 60, fill = HAZE } })
	self.coins = 0
	self.won = false
	self.ouch = 0 -- steps left of the "ouch" message
	for _, thing in level.things do
		local x, feet = thing.x, thing.y
		if thing.kind == "coin" then
			self:spawn("coin", { x = x, y = feet - 9, sprite = "tiles/spin", hitbox = { r = 5 } })
		elseif thing.kind == "flag" then
			self:spawn("flag", { x = x, y = feet - 9, sprite = "tiles/wave", hitbox = { w = 6, h = 36, ox = -5, oy = 9 } })
		elseif thing.kind == "enemy" then
			-- a body falls and stops at solid tiles; `oy` lines the frame's bottom up with the hitbox's
			self:spawn("walker", {
				x = x,
				y = feet - 6,
				sprite = { atlas = "characters", anim = "walk", oy = 18 },
				body = { w = 14, h = 12 },
				dir = -1, -- walking left
			})
		elseif thing.kind == "hero" then
			self.start = { x = x, y = feet - 8 }
		end
	end
	self.hero = self:spawn("hero", {
		x = self.start.x,
		y = self.start.y,
		sprite = { atlas = "characters", anim = "idle", oy = 16 },
		body = { w = 12, h = 16 },
	})
	self.camera:follow(self.hero, { lerp = 0.2 })
end

local function backToStart(self: plunge.Scene)
	self.hero.x, self.hero.y = self.start.x, self.start.y
	self.hero.vx, self.hero.vy = 0, 0
	self.ouch = 90
end

function play.step(self: plunge.Scene, dt: number)
	if self.input:pressed("restart") then
		self.game:restart()
		return
	end
	local hero, input = self.hero, self.input
	local dir: number = if self.won then 0 else input:axis("left", "right")
	hero.vx = dir * RUN -- physics moves the hero after this step (docs/engine/physics.md)
	if dir ~= 0 then
		hero:flip(dir < 0)
	end
	-- coyote: on the ground, or only just walked off it (a forgiving jump)
	if not self.won and input:pressed("jump") and hero.body:coyote(0.1) then
		hero.vy = -JUMP
	end
	if input:released("jump") and hero.vy < 0 then
		hero.vy *= HOP
	end
	if not hero.body.grounded then
		hero:play("jump")
	elseif dir ~= 0 then
		hero:play("run")
	else
		hero:play("idle")
	end

	for _, coin in self:overlaps(hero, "coin") do
		coin:remove()
		self.coins += 1
	end
	for _, walker in self:each("walker") do
		-- turn around at walls and at edges (no ground just ahead of its front foot)
		local ahead = walker.x + walker.dir * 8
		if walker.body.onWall == walker.dir or not self:solidAt(ahead, walker.y + 8) then
			walker.dir = -walker.dir
		end
		walker.vx = walker.dir * WALKER_SPEED
		walker:flip(walker.dir > 0)
	end
	local walker = self:firstOverlap(hero, "walker")
	if walker ~= nil then
		if hero.vy > 0 and hero.y < walker.y then -- falling onto it: stomp
			walker:remove()
			hero.vy = -JUMP * 0.6
		else
			backToStart(self)
		end
	end
	if hero.y > self.map.height - 12 then -- down the pit
		backToStart(self)
	end
	if self:firstOverlap(hero, "flag") then
		self.won = true
	end
	self.ouch = math.max(self.ouch - 1, 0)
end

function play.hud(self: plunge.Scene, hud: plunge.Hud)
	hud:group("coins", { at = "top-right" }, function(g)
		g:icon("icon", "tiles/coin")
		g:text("n", `×{self.coins}`)
	end)
	if self.won then
		hud:text("won", `You made it with {self.coins} coins! R plays again.`, { at = "top" })
	elseif self.ouch > 0 then
		hud:text("ouch", "Ouch! Back to the start.", { at = "top" })
	end
end

return game
