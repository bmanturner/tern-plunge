--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/camera")

-- A game whose first scene ("level") runs `enter`; returns the game and the entered instance.
local function start(config: { [string]: any }?, enter: ((any) -> ())?): (any, any)
	local game = plunge.game(config)
	local s = game:scene("level")
	if enter then
		s.enter = enter
	end
	game:step()
	return game, game:current()
end

t.test("a camera at home (identity) leaves layers unwrapped; moving away wraps, coming home unwraps", function()
	local game, inst = start(nil, function(self: any)
		self:spawn("box", { x = 100, y = 50, rect = { w = 10, h = 10 } })
	end)
	local cam = inst.camera
	t.eq(cam.x, 160)
	t.eq(cam.y, 90)
	t.eq(cam.zoom, 1)
	t.eq(game:frame().layers[1].items, { { "rect", 95, 45, 10, 10 } })
	cam:moveTo(150, 90)
	t.eq(game:frame().layers[1].items, { { "transform", { 1, 0, 0, 1, 10, 0 }, { { "rect", 95, 45, 10, 10 } } } })
	cam:moveTo(160, 90)
	t.eq(game:frame().layers[1].items, { { "rect", 95, 45, 10, 10 } })
	cam:moveTo(150, 90)
	t.eq(game:frame().layers[1].items, { { "transform", { 1, 0, 0, 1, 10, 0 }, { { "rect", 95, 45, 10, 10 } } } })
	t.eq(game:frame().layers[1].items, { { "transform", { 1, 0, 0, 1, 10, 0 }, { { "rect", 95, 45, 10, 10 } } } })
end)

local function lerpRun(): { number }
	local game, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero", { x = 160, y = 90 })
		self.camera:follow(self.hero, { lerp = 0.5, snap = false })
	end)
	inst.hero.x = 260
	local xs = {}
	for _ = 1, 30 do
		game:step()
		table.insert(xs, inst.camera.x)
	end
	t.eq(inst.camera.y, 90)
	return xs
end

t.test("follow with lerp closes a fixed fraction per step and settles exactly", function()
	local xs = lerpRun()
	t.eq(xs[1], 210)
	t.eq(xs[2], 235)
	t.eq(xs[3], 247.5)
	t.eq(xs[30], 260)
	t.eq(lerpRun(), xs, "same inputs, same path")
end)

t.test("follow snaps to the target by default and applies the offset", function()
	local _, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero", { x = 400, y = 300 })
		self.camera:follow(self.hero, { lerp = 0.1, offset = { 0, -20 } })
	end)
	t.eq(inst.camera.x, 400)
	t.eq(inst.camera.y, 280)
end)

t.test("deadzone: the target moves freely inside, the camera trails at its edge", function()
	local game, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero", { x = 100, y = 100 })
		self.camera:follow(self.hero, { deadzone = { 40, 20 } })
	end)
	local cam, hero = inst.camera, inst.hero
	hero.x, hero.y = 115, 95
	game:step()
	t.eq({ cam.x, cam.y }, { 100, 100 })
	hero.x, hero.y = 130, 80
	game:step()
	t.eq({ cam.x, cam.y }, { 110, 90 })
	hero.x = 60
	game:step()
	t.eq(cam.x, 80)
end)

t.test("a removed target is dropped and the camera stays put", function()
	local game, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero", { x = 50, y = 60 })
		self.camera:follow(self.hero)
	end)
	inst.hero:remove()
	game:step()
	game:step()
	t.eq(inst.camera.target, nil)
	t.eq({ inst.camera.x, inst.camera.y }, { 50, 60 })
end)

t.test("bounds clamp at the map edges, center maps smaller than the view, and hold while following", function()
	local game, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero", { x = 10, y = 10 })
	end)
	local cam = inst.camera
	cam:clampTo(0, 0, 1000, 500)
	cam:moveTo(0, 0)
	t.eq({ cam.x, cam.y }, { 160, 90 })
	cam:moveTo(2000, 2000)
	t.eq({ cam.x, cam.y }, { 840, 410 })
	cam.zoom = 2
	cam:moveTo(0, 0)
	t.eq({ cam.x, cam.y }, { 80, 45 })
	cam:clampTo(0, 0, 100, 50)
	t.eq({ cam.x, cam.y }, { 50, 25 })
	cam.zoom = 1
	cam:clampTo(0, 0, 1000, 500)
	cam:follow(inst.hero, { lerp = 0.25 })
	t.eq({ cam.x, cam.y }, { 160, 90 })
	inst.hero.x = 990
	for _ = 1, 60 do
		game:step()
	end
	t.eq(cam.x, 840)
	cam:clampTo()
	for _ = 1, 60 do
		game:step()
	end
	t.eq(cam.x, 990)
end)

t.test("bounds from config", function()
	local _, inst = start({ camera = { bounds = { 0, 0, 640, 360 } } })
	inst.camera:moveTo(-50, 1000)
	t.eq({ inst.camera.x, inst.camera.y }, { 160, 270 })
end)

t.test("view rect at zoom 1 and 2, snapped to whole virtual px while x stays fractional", function()
	local _, inst = start()
	local cam = inst.camera
	cam:moveTo(100, 50)
	t.eq({ cam:view() }, { -60, -40, 320, 180 })
	cam.zoom = 2
	t.eq({ cam:view() }, { 20, 5, 160, 90 })
	cam.zoom = 1
	cam:moveTo(100.4, 50)
	t.eq(cam.x, 100.4)
	t.eq({ cam:view() }, { -60, -40, 320, 180 })
end)

t.test("toWorld and toScreen round-trip; pointerWorld goes through the camera", function()
	local game, inst = start()
	local cam = inst.camera
	cam.zoom = 2
	cam:moveTo(123.25, 77.5)
	local wx, wy = cam:toWorld(17, 33)
	local sx, sy = cam:toScreen(wx, wy)
	t.near(sx, 17)
	t.near(sy, 33)
	cam.zoom = 1
	cam:moveTo(100, 50)
	t.eq({ cam:toScreen(100, 50) }, { 160, 90 })
	t.eq({ cam:toWorld(0, 0) }, { -60, -40 })
	game:input({ type = "pointermove", x = 170, y = 95 })
	game:step()
	t.eq({ inst:pointerWorld() }, { 110, 55 })
end)

local function shakeRun(seed: number): ({ number }, number, number)
	local game, inst = start({ seed = seed })
	local cam = inst.camera
	cam:shake(4, 10)
	local xs = {}
	for _ = 1, 12 do
		game:step()
		table.insert(xs, cam.shaking.x)
		table.insert(xs, cam.shaking.y)
	end
	return xs, cam.x, cam.y
end

t.test("shake is deterministic for a seed, stays within amplitude, and ends", function()
	local xs, x, y = shakeRun(7)
	t.eq(shakeRun(7), xs)
	for i = 1, 20 do
		t.truthy(xs[i] ~= 0 and math.abs(xs[i]) <= 4, `offset {i} is {xs[i]}`)
	end
	t.eq({ xs[21], xs[22], xs[23], xs[24] }, { 0, 0, 0, 0 })
	t.eq({ x, y }, { 160, 90 }, "shake never moves the camera itself")
	local other = shakeRun(8)
	t.truthy(other[1] ~= xs[1] or other[2] ~= xs[2], "another seed shakes differently")
end)

t.test("shake offsets the drawn transform", function()
	local game, inst = start()
	local cam = inst.camera
	cam:moveTo(100, 50)
	cam:shake(3, 5)
	game:step()
	local m = game:frame().layers[1].items[1][2]
	t.eq(m[5], 60 + math.floor(cam.shaking.x + 0.5))
	t.eq(m[6], 40 + math.floor(cam.shaking.y + 0.5))
	t.eq({ cam:view() }, { -m[5], -m[6], 320, 180 })
end)

t.test("frame wraps world layers in one transform and leaves screen layers alone", function()
	local game = start({ layers = { "bg", "world", "ui" } }, function(self: any)
		self:spawn("box", { x = 100, y = 50, rect = { w = 10, h = 10 }, layer = "world" })
		self:spawn("label", { x = 20, y = 10, rect = { w = 4, h = 4 }, layer = "ui" })
		self.camera:moveTo(200, 90)
	end)
	local fr = game:frame()
	local world = fr.layers[2]
	t.eq(world.name, "world")
	t.eq(world.items, { { "transform", { 1, 0, 0, 1, -40, 0 }, { { "rect", 95, 45, 10, 10 } } } })
	t.eq(fr.layers[1].items, { { "transform", { 1, 0, 0, 1, -40, 0 }, {} } })
	t.eq(fr.layers[3].items, { { "rect", 18, 8, 4, 4 } })
end)

t.test("screen layers come from game config, and a scene's camera config overrides it", function()
	local cfg: { [string]: any } =
		{ layers = { "world", "fx_screen", "ui" }, camera = { screenLayers = { "fx_screen" }, zoom = 2 } }
	local game, inst = start(cfg)
	t.eq(inst.camera.zoom, 2)
	local fr = game:frame()
	t.eq(fr.layers[1].items[1][1], "transform")
	t.eq(fr.layers[1].items[1][2], { 2, 0, 0, 2, -160, -90 })
	t.eq(fr.layers[2].items, {})
	t.eq(fr.layers[3].items[1][1], "transform")

	local game2 = plunge.game(cfg)
	local s = game2:scene("level")
	s.camera = { screenLayers = {} }
	game2:step()
	local fr2 = game2:frame()
	t.eq(fr2.layers[2].items[1][1], "transform")
	t.eq(game2:current().camera.zoom, 2, "unset keys fall back to the game config")
end)

t.test("parallax factors scale the scroll per layer", function()
	local game, inst = start({ layers = { "bg", "world" } }, function(self: any)
		self.camera:parallax("bg", 0.5)
		self.camera:moveTo(260, 190)
	end)
	local fr = game:frame()
	t.eq(fr.layers[1].items[1][2], { 1, 0, 0, 1, -50, -50 })
	t.eq(fr.layers[2].items[1][2], { 1, 0, 0, 1, -100, -100 })

	inst.camera:parallax("bg", 0, 1)
	inst.camera.zoom = 2
	fr = game:frame()
	t.eq(fr.layers[1].items[1][2], { 2, 0, 0, 2, -160, -290 })

	local game2 = start({ layers = { "bg", "world" }, camera = { parallax = { bg = { 0, 0 } } } }, function(self: any)
		self:spawn("sky", { x = 160, y = 90, rect = { w = 320, h = 180 }, layer = "bg" })
		self.camera:moveTo(500, 500)
	end)
	local fr2 = game2:frame()
	t.eq(fr2.layers[1].items, { { "rect", 0, 0, 320, 180 } }, "factor 0 at zoom 1 is the identity: unwrapped")
	t.eq(fr2.layers[2].items[1][2], { 1, 0, 0, 1, -340, -410 })
end)

t.test("wrappers are reused: no new tables per frame after the first", function()
	local game, inst = start(nil, function(self: any)
		self.a = self:spawn("a", { x = 10, y = 10, rect = { w = 2, h = 2 } })
		self.b = self:spawn("b", { x = 20, y = 10, rect = { w = 2, h = 2 } })
		self.camera:follow(self.a)
	end)
	local first = game:frame().layers[1]
	local item = first.items[1]
	local m = item[2]
	local lists: { [any]: boolean } = {}
	for i = 1, 6 do
		inst.a.x += 5
		game:step()
		local layer = game:frame().layers[1]
		t.truthy(layer == first)
		t.eq(#layer.items, 1)
		t.truthy(layer.items[1] == item, "same transform item")
		t.truthy(item[2] == m, "same matrix table")
		t.eq(#item[3], 2, "the drawn list does not grow")
		t.eq(item[3][1][2], 10 + 5 * i - 1)
		t.eq(m[5], 160 - (10 + 5 * i))
		lists[layer.items] = true
		lists[item[3]] = true
	end
	local n = 0
	for _ in lists do
		n += 1
	end
	t.eq(n, 2, "two lists trade roles")
end)

t.test("a pushed scene keeps the world layer on the scene below's camera", function()
	local game, inst = start(nil, function(self: any)
		self.camera:moveTo(200, 90)
	end)
	local pause = game:scene("pause")
	pause.layers = { "world", "menu" }
	game:push("pause")
	game:step()
	t.truthy(game:current() ~= inst)
	local fr = game:frame()
	t.eq(fr.layers[1].items[1][2], { 1, 0, 0, 1, -40, 0 })
	t.eq(fr.layers[2].name, "menu")
	t.eq(fr.layers[2].items, {}, "the pause scene's home camera leaves its layer alone")
	game:pop()
	game:step()
	t.eq(game:frame().layers[1].items[1][2], { 1, 0, 0, 1, -40, 0 })
end)

t.test("snapshot holds x, y, zoom and the follow target id", function()
	local game, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero", { x = 30, y = 40 })
		self.camera:follow(self.hero)
	end)
	local snap = game:snapshot()
	local c = snap.features.camera
	t.eq({ c.x, c.y, c.zoom, c.target, c.shake }, { 30, 40, 1, inst.hero.id, 0 })
	t.eq(#c.scenes, 1)
	t.eq(c.scenes[1].target, inst.hero.id)
	t.eq(snap.state.camera, nil, "the camera is not scene state")
end)

-- A level whose hero walks right under a following, clamped, zoomed, parallaxed camera, and a pause
-- scene with its own shaking camera.
local function makeRestoreGame(): any
	local game = plunge.game({ layers = { "bg", "world", "ui" }, seed = 3 })
	local level = game:scene("level")
	function level.enter(self: any)
		self.hero = self:spawn("hero", { x = 40, y = 100, rect = { w = 4, h = 4 } })
		self:spawn("tree", { x = 300, y = 120, rect = { w = 8, h = 16 }, layer = "bg" })
		local cam = self.camera
		cam.zoom = 2
		cam:clampTo(0, 0, 2000, 400)
		cam:follow(self.hero, { lerp = 0.2, deadzone = { 16, 8 }, offset = { 4, -10 } })
		cam:parallax("bg", 0.5, 0.25)
		cam.screen.ui = nil
		cam:shake(5, 30)
	end
	function level.step(self: any)
		self.hero.x += 3
	end
	local pause = game:scene("pause")
	pause.layers = { "world", "menu" }
	function pause.enter(self: any)
		self.camera:moveTo(100, 60)
		self.camera:shake(2, 50)
	end
	return game
end

t.test("restore brings every scene's camera back; both games then step identically", function()
	local a = makeRestoreGame()
	for _ = 1, 12 do
		a:step()
	end
	a:push("pause")
	for _ = 1, 4 do
		a:step()
	end
	local snap = a:snapshot()
	local b = makeRestoreGame()
	b:restore(snap)
	t.eq(b:snapshot(), snap)

	local level = b._stack[1]
	local cam = level.camera
	t.truthy(cam.target == level.hero, "the follow target is the restored game's entity")
	t.eq(cam.zoom, 2)
	t.eq(cam.bounds, { x = 0, y = 0, w = 2000, h = 400 })
	t.eq(cam.deadzone, { w = 16, h = 8 })
	t.eq(cam.offset, { x = 4, y = -10 })
	t.eq(cam.lerp, 0.2)
	t.eq(cam.factors.bg, { 0.5, 0.25 })
	t.eq(cam.screen, { hud = true })
	t.truthy(cam.shaking.ticks > 0)

	for _, g in { a, b } do
		for _ = 1, 3 do
			g:step()
		end
		g:pop()
		for _ = 1, 40 do
			g:step()
		end
	end
	t.eq(b:snapshot(), a:snapshot())
	local fa, fb = a:frame(), b:frame()
	for i = 1, 3 do
		t.eq(fb.layers[i].items, fa.layers[i].items, `layer {i}`)
	end
end)

t.test("bad arguments", function()
	local _, inst = start(nil, function(self: any)
		self.hero = self:spawn("hero")
	end)
	local cam = inst.camera
	t.errors(function()
		cam:follow({})
	end, "needs an entity")
	t.errors(function()
		cam:follow(inst.hero, { lerp = 0 })
	end, "lerp")
	t.errors(function()
		cam:follow(inst.hero, { deadzone = 3 })
	end, "deadzone")
	t.errors(function()
		cam:clampTo(0, 0)
	end, "clampTo")
	t.errors(function()
		local g = plunge.game({ camera = { zoom = 0 } })
		g:scene("x")
		g:step()
	end, "zoom")
end)

t.done()
