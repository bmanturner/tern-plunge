--!strict
-- Feature 19, animation state machines: the hero has states idle, run, jump and dance. ←/→ run (the
-- page asks for "run" or "idle" every step; asking for the current state changes nothing), Space jumps
-- (at least 0.3 s, then a transition lands it), X dances: a locked state that ignores every other
-- request until its animation has finished, then moves on to idle by itself.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local GROUND = 126
local STATES = { "idle", "run", "jump", "dance" }

-- Counts each state entered in the scene's plain `entered` table (so the counts survive a hot reload).
local function count(e: any, _from: string?)
	local entered = e.scene.entered
	entered[e.stateName] += 1
end

-- The hero's machine lives in the game config (page.machines, merged by gallery.luau) rather than in a
-- spawn field: config machines keep their functions (enter, when) across game:restore.
local MACHINE = {
	states = {
		idle = { anim = "chars/idle", enter = count },
		run = { anim = "chars/run", enter = count },
		jump = { anim = "chars/jump", min = 0.3, enter = count },
		dance = { anim = "chars/dance", lock = true, next = "idle", enter = count },
	},
	transitions = {
		{ from = "jump", to = "idle", when = function(e: any): boolean
			return e.air <= 0
		end },
	},
}

local page: kit.Page = {
	feature = 19,
	title = "Anim states",
	scene = "g_animstates",
	hint = "Left/Right run  Space jump  X dance",
	machines = { g_dancer = MACHINE },
	define = function(game: plunge.Game)
		local s = game:scene("g_animstates")
		s.clear = "#7ec8e8"

		function s.enter(self: plunge.Scene)
			for c = 0, 17 do
				local x = c * 18 + 9
				self:spawn("grass", { layer = "bg", x = x, y = 150 + 9, sprite = "tiles/grass" })
				self:spawn("dirt", { layer = "bg", x = x, y = 150 + 27, sprite = "tiles/dirt" })
			end
			self.entered = { idle = 0, run = 0, jump = 0, dance = 0 }
			self.hero = self:spawn("g_dancer", {
				x = 160,
				y = GROUND,
				scale = 2,
				air = 0, -- jump height, px
				vy = 0,
			})
		end

		function s.step(self: plunge.Scene, dt: number)
			local hero, input = self.hero, self.input
			local dir: number = input:axis("left", "right")
			if input:pressed("fire") then
				hero:state("dance")
			elseif input:pressed("action") and not hero:inState("jump") then
				if hero:state("jump") then
					hero.vy = 220
				end
			elseif not hero:inState("jump") then
				hero:state(if dir ~= 0 then "run" else "idle")
			end
			if hero:inState("run") or hero:inState("jump") then
				hero.x = math.clamp(hero.x + dir * 90 * dt, 24, 296)
				if dir ~= 0 then
					hero:flip(dir < 0)
				end
			end
			if hero:inState("jump") then
				hero.air = math.max(0, hero.air + hero.vy * dt)
				hero.vy -= 700 * dt
			else
				hero.air = 0
			end
			hero.y = GROUND - hero.air
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local hero = self.hero
			hud:text("g-st-state", `state={hero.stateName} ticks={hero.stateTicks}`, kit.TOP_RIGHT)
			local parts = {}
			for _, name in STATES do
				table.insert(parts, `{name}={self.entered[name]}`)
			end
			hud:text("g-st-entered", `entered {table.concat(parts, " ")}`, kit.TOP_RIGHT)
			hud:text("g-st-anim", `anim={hero.sprite.anim}`, kit.TOP_RIGHT)
		end
	end,
}

return page
