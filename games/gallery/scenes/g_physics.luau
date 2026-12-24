--!strict
-- Feature 20, physics: bodies with gravity, friction and bounce in a walled room (a tile map built in
-- code). Five crates drop in one after another, bounce and settle on the floor and on each other (solid
-- dynamic bodies); the hero runs (←/→, ground friction) and jumps (Space, a short hop when released
-- early); a one-way ledge can be jumped through from below, and a kinematic lift moves side to side and
-- carries whatever stands on it. The HUD reports grounded bodies, landings and the hero's contacts.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local CRATES = 5
local GRAVITY = 700
local SHELF = { { 14, 4 }, { 15, 4 }, { 16, 4 }, { 17, 4 }, { 18, 4 } } -- wall cells: a shelf on the right
local CRATE_BODY = { w = 14, h = 14, gravity = GRAVITY, bounce = 0.35, friction = 400 }
local HERO_BODY = { w = 10, h = 20, gravity = GRAVITY, friction = 900, airFriction = 200, maxFall = 400 }

local page: kit.Page = {
	feature = 20,
	title = "Physics",
	scene = "g_physics",
	hint = "Left/Right run  Space jump",
	define = function(game: plunge.Game)
		local s = game:scene("g_physics")
		-- the room is an asset like any map, so a hot reload can load it again by name
		game.assets:add("map", "g_room", kit.arena("room", 20, 11, SHELF))

		function s.enter(self: plunge.Scene)
			self.map = self:tilemap("g_room", { layers = { Arena = "bg" } })
			self.crates = {}
			self.landings = 0
			self.jumps = 0
			self.hero = self:spawn("hero", {
				x = 60,
				y = 140,
				sprite = "chars/idle",
				body = HERO_BODY,
			})
			self:spawn("ledge", {
				x = 120,
				y = 104,
				rect = { w = 48, h = 4, fill = kit.GOLD },
				body = { w = 48, h = 4, static = true, oneWay = true },
			})
			self.lift = self:spawn("lift", {
				x = 220,
				y = 128,
				vx = 40,
				rect = { w = 40, h = 6, fill = kit.BLUE, radius = 2 },
				body = { w = 40, h = 6, kinematic = true },
			})
		end

		function s.step(self: plunge.Scene, _dt: number)
			local hero, input = self.hero, self.input
			-- a crate every half second until there are five
			if #self.crates < CRATES and self.ticks % 30 == 0 then
				local i = #self.crates
				table.insert(self.crates, self:spawn("crate", {
					x = 100 + i * 22,
					y = 30,
					solid = true,
					sprite = "dungeon/chest",
					body = CRATE_BODY,
				}))
			end
			for _, c in self.crates do
				if c.body.landed then
					self.landings += 1
				end
			end
			hero.vx = input:axis("left", "right") * 90
			if hero.vx ~= 0 then
				hero:flip(hero.vx < 0)
			end
			if input:pressed("action") and hero.body:coyote(0.1) then
				hero.vy = -300
				self.jumps += 1
			end
			if input:released("action") and hero.vy < 0 then
				hero.vy *= 0.4
			end
			hero:play(if not hero.body.grounded then "jump" elseif hero.vx ~= 0 then "run" else "idle")
			-- the lift turns at the room's sides
			local lift = self.lift
			if lift.x > 270 then
				lift.vx = -40
			elseif lift.x < 190 then
				lift.vx = 40
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local grounded = 0
			for _, c in self.crates do
				if c.body.grounded then
					grounded += 1
				end
			end
			local b = self.hero.body
			hud:text("g-ph-crates", `crates grounded={grounded}/{CRATES}`, kit.TOP_RIGHT)
			hud:text("g-ph-landings", `crate landings={self.landings}`, kit.TOP_RIGHT)
			hud:text("g-ph-hero", `hero grounded={kit.yes(b.grounded)} jumps={self.jumps}`, kit.TOP_RIGHT)
		end
	end,
}

return page
