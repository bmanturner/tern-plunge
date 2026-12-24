--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/collide")
require("../src/camera")
local debugtools = require("../src/debugtools")
t.guard(debugtools)

local STEP_MS = 1000 / 60

-- A game whose "level" scene spawns a box with a 10×10 hitbox at (100, 50) and counts its own steps.
-- The `menu` action is bound to F1 (a debug key) to show debug keys never reach actions.
local function start(debugCfg: any?): (any, any)
	local game = plunge.game({
		actions = { menu = { "F1" }, jump = { " " } },
		debug = debugCfg,
	})
	local level = game:scene("level")
	level.enter = function(self: any)
		self.stepsSeen = 0
		self.box = self:spawn("box", { x = 100, y = 50, rect = { w = 10, h = 10 }, hitbox = { w = 10, h = 10 } })
	end
	level.step = function(self: any, _dt: number)
		self.stepsSeen += 1
	end
	game:step()
	return game, plunge.headless(game)
end

local function layerNamed(frame: any, name: string): any
	for _, layer in frame.layers do
		if layer.name == name then
			return layer
		end
	end
	return nil
end

local function debugNode(frame: any): any
	for _, node in frame.hud do
		if node.key == debugtools.hudKey then
			return node
		end
	end
	return nil
end

local BOX_OUTLINE = { "rect", 95, 45, 10, 10, stroke = "#0f0", width = 1 }

t.test("the overlay is off by default: no debug layer, no debug HUD node", function()
	local game = start()
	local frame = game:frame()
	t.eq(layerNamed(frame, debugtools.layer), nil)
	t.eq(debugNode(frame), nil)
	t.eq(frame.debug.overlay, false)
	t.eq(game.debugtools.enabled, false)
end)

t.test("F1 toggles the overlay and is swallowed (no action, no input source)", function()
	local game, run = start()
	run:press("F1")
	t.eq(game.debugtools.enabled, true, "acts at once, before any step")
	run:steps(1)
	t.eq(game.controls:held("menu"), false)
	t.eq(game.controls:pressed("menu"), false)
	t.eq(game.controls.down["F1"], nil)
	local frame = game:frame()
	t.eq(layerNamed(frame, debugtools.layer).items, { BOX_OUTLINE })
	local node = debugNode(frame)
	t.truthy(node)
	t.eq(node.kind, "text")
	t.eq(node.class, "pl-debug")
	t.eq(node.at, "bottom-left")
	run:release("F1"):press("F1")
	t.eq(game.debugtools.enabled, false)
	frame = game:frame()
	t.eq(layerNamed(frame, debugtools.layer), nil)
	t.eq(debugNode(frame), nil)
end)

t.test("a repeated keydown acts once; other keys still reach the game", function()
	local game, run = start()
	run:press("F1"):press("F1")
	t.eq(game.debugtools.enabled, true)
	run:press("jump"):steps(1)
	t.eq(game.controls:held("jump"), true)
end)

t.test("F2 shows the overlay with hitboxes, then flips the outlines only", function()
	local game, run = start()
	run:press("F2")
	t.eq(game.debugtools.enabled, true)
	t.eq(game.debugtools.showHitboxes, true)
	run:release("F2"):press("F2")
	t.eq(game.debugtools.enabled, true)
	t.eq(game.debugtools.showHitboxes, false)
	local frame = game:frame()
	t.eq(layerNamed(frame, debugtools.layer), nil)
	t.truthy(debugNode(frame), "the counters stay")
end)

t.test("hitbox items follow the scene's camera and are drawn after the world layers", function()
	local game = start({ enabled = true })
	local inst = game:current()
	local frame = game:frame()
	t.eq(frame.layers[#frame.layers].name, debugtools.layer)
	t.eq(layerNamed(frame, debugtools.layer).items, { BOX_OUTLINE })
	inst.camera:moveTo(150, 90)
	frame = game:frame()
	t.eq(layerNamed(frame, debugtools.layer).items, { { "transform", { 1, 0, 0, 1, 10, 0 }, { BOX_OUTLINE } } })
	inst.box:remove()
	game:step()
	t.eq(layerNamed(game:frame(), debugtools.layer).items, {})
end)

t.test("F3 pauses: advance runs no steps; F3 again resumes", function()
	local game, run = start()
	local inst = game:current()
	t.eq(game:advance(STEP_MS * 3), 3)
	t.eq(game.tick, 4)
	run:press("F3")
	t.eq(game.paused, true)
	t.eq(game:advance(STEP_MS * 5), 0)
	t.eq(game.tick, 4)
	t.eq(inst.stepsSeen, 4)
	run:release("F3"):press("F3")
	t.eq(game.paused, false)
	t.eq(game:advance(STEP_MS), 1)
	t.eq(game.tick, 5)
end)

t.test("F4 while paused advances exactly one tick; while running it pauses first", function()
	local game, run = start()
	local inst = game:current()
	run:press("F3")
	run:press("F4")
	t.eq(game.tick, 2)
	t.eq(inst.stepsSeen, 2)
	t.eq(game:advance(STEP_MS * 4), 0)
	t.eq(game.tick, 2)
	run:release("F4"):press("F4")
	t.eq(game.tick, 3)
	t.eq(game.debugtools.stepped, 2)
	t.eq(game:frame().debug.stepped, 2)

	local game2, run2 = start()
	run2:press("F4")
	t.eq(game2.paused, true)
	t.eq(game2.tick, 2)
end)

t.test("service: toggle, hitboxes, pause, resume, step(n)", function()
	local game = start()
	local svc = game.debugtools
	t.eq(game:current().debugtools, svc)
	t.eq(svc:toggle(), true)
	t.eq(svc:toggle(false), false)
	t.eq(svc:hitboxes(false), false)
	t.eq(svc:hitboxes(), true)
	svc:pause()
	t.eq(game.paused, true)
	t.eq(svc:step(3), 4)
	t.eq(game.paused, true)
	svc:resume()
	t.eq(game.paused, false)
	t.eq(svc:step(0), 4)
	t.eq(game.paused, true)
	t.errors(function()
		svc:step(1.5)
	end, "whole number")
end)

t.test("counters after N advances with one frame each", function()
	local game = start({ enabled = true })
	local svc = game.debugtools
	game:frame() -- starts the frames-per-60-ticks window at tick 1
	for _ = 1, 59 do
		game:advance(STEP_MS)
		game:frame()
	end
	t.eq(svc.framesPer60, nil, "not a full window yet")
	game:advance(STEP_MS)
	local frame = game:frame()
	t.eq(game.tick, 61)
	t.eq(frame.debug.frames, 61)
	t.eq(frame.debug.framesPer60, 60)
	local c = svc:counters()
	t.eq(c.tick, 61)
	t.eq(c.steps, 1)
	t.eq(c.frames, 61)
	t.eq(c.framesPer60, 60)
	t.eq(c.entities, 1)
	t.eq(c.paused, false)
	t.eq(c.stepped, 0)
	t.eq(debugNode(frame).text, "tick 61 +1\nframes 61 (60/60t)\nents 1 drop 0ms")
	-- Two ticks per frame for the next window: 30 frames per 60 ticks.
	for _ = 1, 30 do
		game:advance(STEP_MS * 2)
		game:frame()
	end
	t.eq(svc.framesPer60, 30)
	svc:pause()
	-- `steps` is the last advance's count until an advance runs while paused.
	t.eq(debugNode(game:frame()).text, "tick 121 +2\nframes 92 (30/60t)\nents 1 drop 0ms\nPAUSED")
	game:advance(STEP_MS)
	t.eq(debugNode(game:frame()).text, "tick 121 +0\nframes 93 (30/60t)\nents 1 drop 0ms\nPAUSED")
end)

t.test("frames drawn while paused do not count towards frames per 60 ticks", function()
	local game = start()
	local svc = game.debugtools
	game:frame()
	svc:pause()
	for _ = 1, 500 do
		game:frame()
	end
	svc:resume()
	for _ = 1, 60 do
		game:advance(STEP_MS)
		game:frame()
	end
	t.eq(svc.framesPer60, 60)
end)

t.test("custom keys, keys = false, and the snapshot", function()
	local game, run = start({ keys = { toggle = "d", step = false } })
	run:press("F1")
	t.eq(game.debugtools.enabled, false, "F1 is no longer a debug key")
	run:press("D")
	t.eq(game.debugtools.enabled, true, "single letters match case-insensitively")
	run:press("F4")
	t.eq(game.paused, false)
	t.eq(run:snapshot().features.debug, { enabled = true, hitboxes = true, stepped = 0 })

	local game3 = start({ enabled = true, at = "top-right" })
	t.eq(debugNode(game3:frame()).at, "top-right")

	local game2, run2 = start({ keys = false })
	run2:press("F1"):steps(1)
	t.eq(game2.debugtools.enabled, false)
	t.eq(game2.controls:held("menu"), true)
end)

t.test("bad config", function()
	t.errors(function()
		plunge.game({ debug = 1 })
	end, "config.debug must be a table")
	t.errors(function()
		plunge.game({ debug = { keys = { jump = "F5" } } })
	end, "unknown action")
	t.errors(function()
		plunge.game({ debug = { keys = { toggle = "F2" } } })
	end, "bound to both")
	t.errors(function()
		plunge.game({ debug = { enabled = "yes" } })
	end, "enabled")
	t.errors(function()
		plunge.game({ debug = { colour = "#f00" } })
	end, "unknown key")
	t.errors(function()
		plunge.game({ debug = { at = "middle" } })
	end, "config.debug.at")
end)

t.done()
