--!strict
-- The hero: spawn fields, the state machine (idle / run / jump / fall / land / hurt) and the run-and-jump
-- controller. Units: virtual px, px/s, px/s² (gravity comes from config.physics).
local plunge = require("../../../engine/src/plunge")

local hero = {}

hero.W = 12 -- hitbox
hero.H = 16
hero.RUN = 105 -- top speed on keys; a stick gives a share of it (analog)
hero.ACCEL = 900 -- toward the target speed while a direction is held, on the ground
hero.AIR_ACCEL = 700
hero.FRICTION = 700 -- body friction: slows the hero once the keys come up
hero.AIR_FRICTION = 120
hero.JUMP = 350 -- take-off speed: about 58 px (3.2 tiles) at full height
hero.CUT = 0.45 -- jump key up while rising: upward speed times this (short hop)
hero.COYOTE = 0.1 -- seconds after walking off an edge that a jump still counts
hero.BUFFER = 6 -- steps a jump press is remembered before landing
hero.STOMP = 230 -- bounce off a stomped enemy
hero.STOMP_HELD = 330 -- … with the jump key held

hero.STATES = {
	idle = "pf_chars/idle",
	run = "pf_chars/run",
	jump = "pf_chars/jump",
	fall = "pf_chars/fall",
	land = { anim = "pf_chars/land", next = "idle", min = 0.08 },
	hurt = "pf_chars/hurt",
}

-- `v` moved toward `target` by at most `delta`.
function hero.approach(v: number, target: number, delta: number): number
	if v < target then
		return math.min(v + delta, target)
	end
	return math.max(v - delta, target)
end

-- Spawns the hero standing with its feet at (x, feet).
function hero.spawn(scene: plunge.Scene, x: number, feet: number): plunge.Entity
	return scene:spawn("hero", {
		x = x,
		y = feet - hero.H / 2,
		-- the 24x24 frame's bottom edge sits on the hitbox's bottom edge
		sprite = { atlas = "pf_chars", anim = "idle", oy = 24 - hero.H / 2 },
		body = { w = hero.W, h = hero.H, friction = hero.FRICTION, airFriction = hero.AIR_FRICTION },
		buffer = 0, -- steps left of a buffered jump press
		invuln = 0, -- steps left of blinking invulnerability after a respawn
		dead = false,
	})
end

-- One step of control: run (analog on a stick), jump with coyote time and a buffered press, and the
-- key-up cut that makes a tap a short hop. Returns true when the hero took off this step.
function hero.control(e: any, input: plunge.Input, dt: number): boolean
	local body = e.body
	local axis = input:axis("left", "right")
	if axis ~= 0 then
		local accel = if body.grounded then hero.ACCEL else hero.AIR_ACCEL
		e.vx = hero.approach(e.vx, axis * hero.RUN, accel * dt)
		e.sprite.flipX = axis < 0
	end
	if input:pressed("jump") then
		e.buffer = hero.BUFFER
	end
	local took = false
	if e.buffer > 0 and body:coyote(hero.COYOTE) then
		e.buffer = 0
		e.vy = -hero.JUMP
		took = true
		if not input:held("jump") then
			e.vy *= hero.CUT -- the press already came up (a buffered tap): short hop
		end
	elseif e.buffer > 0 then
		e.buffer -= 1
	end
	if not took and input:released("jump") and e.vy < 0 then
		e.vy *= hero.CUT
	end
	return took
end

-- The animation state for this step (after control and collisions).
function hero.animate(e: any)
	local body = e.body
	if not body.grounded then
		e:state(if e.vy < 0 then "jump" else "fall")
	elseif body.landed then
		e:state("land")
	elseif math.abs(e.vx) > 6 then
		if e:state("run") then
			e.sprite.speed = math.max(0.4, math.abs(e.vx) / hero.RUN)
		end
	else
		e:state("idle")
	end
end

return hero
