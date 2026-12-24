--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/lighting")

local HALF = "#00000080" -- ambient 0.5

local function R(x: number, y: number, w: number, h: number, fill: string?): any
	return { "rect", x, y, w, h, fill = fill or HALF }
end

-- One light r = 8 at (160, 90), band 4, rings 1, view 0..320 × 0..180.
local ONE = {
	R(0, 0, 320, 84),
	R(0, 84, 153, 4),
	R(167, 84, 153, 4),
	R(0, 88, 152, 4),
	R(168, 88, 152, 4),
	R(0, 92, 153, 4),
	R(167, 92, 153, 4),
	R(0, 96, 320, 84),
}

-- A game with layers world + light whose first scene runs `enter`; returns the game and the instance.
local function start(config: { [string]: any }, enter: (any) -> ()): (any, any)
	if config.layers == nil then
		config.layers = { "world", "light" }
	end
	local game = plunge.game(config)
	local s = game:scene("level")
	s.enter = enter
	game:step()
	return game, game:current()
end

local function lightItems(game: any): { any }
	return game:frame().layers[2].items
end

-- The rects inside the light layer's clip.
local function rects(game: any): { any }
	local items = lightItems(game)
	t.eq(#items, 1)
	t.eq(items[1][1], "clip")
	return items[1][6]
end

local function lit(enter: (any) -> ()): any
	local game = start({ lighting = { ambient = 0.5, rings = 1, tint = 0 } }, enter)
	return game
end

t.test("one light: dark rects around its disc, banded and merged, in a clip at the view", function()
	local game = lit(function(self: any)
		self:spawn("torch", { x = 160, y = 90, light = { r = 8 } })
	end)
	t.eq(lightItems(game), { { "clip", 0, 0, 320, 180, ONE } })
	t.eq(game:current().lighting.drawn, 1)
end)

t.test("a static light and an offset entity light draw the same", function()
	local a = lit(function(self: any)
		self.lighting:add(160, 90, 8)
	end)
	local b = lit(function(self: any)
		self:spawn("torch", { x = 150, y = 100, light = { r = 8, offset = { 10, -10 } } })
	end)
	t.eq(rects(a), ONE)
	t.eq(rects(b), ONE)
end)

t.test("two lights: overlapping ones share one hole, apart ones leave a dark span between", function()
	local pair = lit(function(self: any)
		self.lighting:add(150, 90, 8)
		self.lighting:add(160, 90, 8)
	end)
	t.eq(rects(pair), {
		R(0, 0, 320, 84),
		R(0, 84, 143, 4),
		R(167, 84, 153, 4),
		R(0, 88, 142, 4),
		R(168, 88, 152, 4),
		R(0, 92, 143, 4),
		R(167, 92, 153, 4),
		R(0, 96, 320, 84),
	})
	local apart = lit(function(self: any)
		self.lighting:add(100, 90, 8)
		self.lighting:add(200, 90, 8)
	end)
	t.eq(rects(apart), {
		R(0, 0, 320, 84),
		R(0, 84, 93, 4),
		R(107, 84, 86, 4),
		R(207, 84, 113, 4),
		R(0, 88, 92, 4),
		R(108, 88, 84, 4),
		R(208, 88, 112, 4),
		R(0, 92, 93, 4),
		R(107, 92, 86, 4),
		R(207, 92, 113, 4),
		R(0, 96, 320, 84),
	})
end)

t.test("equal lights count once; a light inside another adds nothing", function()
	local same = lit(function(self: any)
		self.lighting:add(160, 90, 8)
		self.lighting:add(160, 90, 8)
	end)
	t.eq(rects(same), ONE)
	local nested = lit(function(self: any)
		self.lighting:add(160, 90, 8)
		self.lighting:add(161, 90, 3)
	end)
	t.eq(rects(nested), ONE)
end)

t.test("rings: each span drawn once at its level's alpha, inner rings at r·(n+i)/(2n)", function()
	local game = start({ lighting = { ambient = 0.5, rings = 2, tint = 0 } }, function(self: any)
		self.lighting:add(160, 90, 8)
	end)
	local Q = "#00000040" -- level 1 of 2: ambient / 2
	t.eq(rects(game), {
		R(0, 0, 320, 84),
		R(0, 84, 153, 4),
		R(153, 84, 3, 4, Q),
		R(164, 84, 3, 4, Q),
		R(167, 84, 153, 4),
		R(0, 88, 152, 4),
		R(152, 88, 2, 4, Q),
		R(166, 88, 2, 4, Q),
		R(168, 88, 152, 4),
		R(0, 92, 153, 4),
		R(153, 92, 3, 4, Q),
		R(164, 92, 3, 4, Q),
		R(167, 92, 153, 4),
		R(0, 96, 320, 84),
	})
end)

t.test("glow: a round translucent rect per coloured light, under the darkness", function()
	local game = start({ lighting = { ambient = 0.5, rings = 1, tint = 0.2 } }, function(self: any)
		self.lighting:add(160, 90, 8, { color = "#fc8" })
	end)
	local list = rects(game)
	t.eq(#list, 9)
	t.eq(list[1], { "rect", 152, 82, 16, 16, radius = 8, fill = "#ffcc8833" })
	t.eq(list[2], ONE[1])
	t.eq(list[9], ONE[8])
end)

t.test("culling: lights outside the camera view are skipped; the camera view moves the clip", function()
	local game, inst = start({ lighting = { ambient = 0.85, rings = 1 } }, function(self: any)
		self.lighting:add(1000, 90, 4)
	end)
	local D = "#000000d9"
	t.eq(lightItems(game), { { "rect", 0, 0, 320, 180, fill = D } })
	t.eq(inst.lighting.drawn, 0)
	inst.camera:moveTo(1000, 90)
	local wrapped = lightItems(game)[1]
	t.eq(wrapped[1], "transform")
	t.eq(wrapped[3], {
		{
			"clip",
			840,
			0,
			320,
			180,
			{ R(840, 0, 320, 88, D), R(840, 88, 156, 4, D), R(1004, 88, 156, 4, D), R(840, 92, 320, 88, D) },
		},
	})
	t.eq(inst.lighting.drawn, 1)
	-- a disc that only touches the view edge is culled; one reaching in is drawn
	inst.lighting:add(836, 20, 4)
	inst.lighting:add(837, 20, 4)
	game:frame()
	t.eq(inst.lighting.drawn, 2)
end)

t.test("ambient 0 (the default, or lighting = false) draws nothing", function()
	local function torch(self: any)
		self:spawn("torch", { x = 160, y = 90, light = { r = 20 } })
	end
	t.eq(lightItems((start({}, torch))), {})
	t.eq(lightItems((start({ lighting = { ambient = 0 } }, torch))), {})
	local game = plunge.game({ layers = { "world", "light" }, lighting = { ambient = 0.9 } })
	local s = game:scene("level")
	s.lighting = false
	s.enter = torch
	game:step()
	t.eq(lightItems(game), {})
	local _, inst = start({ lighting = { ambient = 0.9 } }, torch)
	inst.lighting.ambient = 0
	t.eq(lightItems(inst.game), {})
end)

t.test("item count: one clip; 30 lights stay far below the cap", function()
	local colors = { "#ffcc88", "#88ccff", "#ff8888" }
	local game = start({ lighting = { ambient = 0.85, rings = 3, tint = 0.2 } }, function(self: any)
		for k = 0, 29 do
			self:spawn("torch", {
				x = 20 + (k % 10) * 31,
				y = 30 + (k // 10) * 55,
				light = { r = 24, color = colors[k % 3 + 1] },
			})
		end
	end)
	local list = rects(game)
	t.eq(#list, 30 + 604)
	t.eq({ list[1].fill, list[2].fill, list[3].fill }, { "#ffcc8833", "#88ccff33", "#ff888833" })
	t.eq(game:current().lighting.drawn, 30)
	t.eq(game:current().lighting.bandUsed, 4)
end)

t.test("above maxItems the band height doubles until the rects fit", function()
	local game, inst = start({ lighting = { ambient = 0.85, rings = 3, maxItems = 100 } }, function(self: any)
		for k = 0, 9 do
			self.lighting:add(20 + k * 30, 90, 12)
		end
	end)
	local list = rects(game)
	t.eq(inst.lighting.bandUsed, 16)
	t.eq(#list, 53)
	inst.lighting.maxItems = 2000
	t.eq(#rects(game), 237)
	t.eq(inst.lighting.bandUsed, 4)
end)

t.test("rects are rebuilt when a light moves or switches off", function()
	local game, inst = start({ lighting = { ambient = 0.5, rings = 1, tint = 0 } }, function(self: any)
		self.torch = self.lighting:add(160, 90, 8)
	end)
	t.eq(rects(game)[4], R(0, 88, 152, 4))
	t.eq(rects(game)[4], R(0, 88, 152, 4))
	inst.torch.x = 150
	t.eq(rects(game)[4], R(0, 88, 142, 4))
	inst.torch.on = false
	t.eq(lightItems(game), { R(0, 0, 320, 180) })
	t.eq(inst.lighting:remove(inst.torch), true)
	t.eq(inst.lighting:remove(inst.torch), false)
end)

local function flickerRun(seed: number, withLight: boolean): ({ number }, any)
	local game = plunge.game({ seed = seed, layers = { "world", "light" }, lighting = { ambient = 0.8 } })
	local s = game:scene("level")
	s.enter = function(self: any)
		if withLight then
			self.torch = self:spawn("torch", { x = 100, y = 90, light = { r = 40, flicker = 1 } })
			self.lighting:add(200, 90, 30, { flicker = 0.5 })
		end
	end
	game:step()
	local levels: { number } = {}
	for _ = 1, 30 do
		game:step()
		if withLight then
			table.insert(levels, game:current().torch.light.level)
		end
	end
	return levels, game
end

t.test("flicker is seeded, bounded and leaves the game RNG alone", function()
	local a, ga = flickerRun(7, true)
	local b, gb = flickerRun(7, true)
	local c = flickerRun(8, true)
	t.eq(a, b)
	local differs = false
	for i, v in a do
		if c[i] ~= v then
			differs = true
		end
	end
	t.truthy(differs, "another seed flickers differently")
	local moved = false
	for _, v in a do
		t.truthy(v >= 0.75 and v <= 1, `level {v} out of range`)
		if v < 1 then
			moved = true
		end
	end
	t.truthy(moved)
	local _, plain = flickerRun(7, false)
	t.eq(ga.rng:state(), plain.rng:state())
	t.eq(ga:snapshot().features.lighting.scenes[1].rng, gb:snapshot().features.lighting.scenes[1].rng)
end)

t.test("a pushed scene does not darken the light layer twice", function()
	local game = start({ lighting = { ambient = 0.5 } }, function(self: any)
		self.lighting:add(160, 90, 20)
	end)
	game:scene("pause")
	game:push("pause")
	game:step()
	t.eq(game:current().name, "pause")
	t.eq(#lightItems(game), 1)
end)

t.test("snapshot: per scene settings, static lights, drawn count, rng state", function()
	local game = start({ lighting = { ambient = 0.5 } }, function(self: any)
		self.lighting:add(160, 90, 20, { color = "#FFCC88" })
	end)
	game:frame()
	local scenes = game:snapshot().features.lighting.scenes
	t.eq(#scenes, 1)
	local snap = scenes[1]
	t.eq(snap.scene, "level")
	t.eq({ snap.ambient, snap.rings, snap.layer, snap.band }, { 0.5, 3, "light", 4 })
	t.eq(snap.drawn, 1)
	t.eq(#snap.lights, 1)
	t.eq(snap.lights[1].color, "#ffcc88")
	t.eq(snap.lights[1].x, 160)
	t.eq(#snap.rng, 4)
end)

-- A flickering level (entity and static lights) with a pause scene; same definitions every call.
local function flickerGame(): any
	local game = plunge.game({ seed = 5, layers = { "world", "light" }, lighting = { ambient = 0.8, rings = 2 } })
	local level = game:scene("level")
	function level.enter(self: any)
		self.torch = self:spawn("torch", { x = 100, y = 90, light = { r = 40, flicker = 1, color = "#fc8" } })
		self.lighting:add(200, 90, 30, { flicker = 0.5 })
	end
	function level.step(self: any, _dt: number)
		self.torch.x += 1
	end
	game:scene("pause")
	return game
end

local function lightState(game: any): any
	local snap = game:snapshot()
	return { features = snap.features.lighting, entities = snap.entities, rng = snap.rng }
end

t.test("restore: a fresh game restored from a snapshot matches it, and stepping both stays identical", function()
	local a = flickerGame()
	for _ = 1, 20 do
		a:step()
	end
	local lvl = a:current()
	lvl.lighting.ambient = 0.6
	lvl.lighting:add(50, 40, 16, { color = "#88ccff" })
	a:push("pause")
	a:step()
	a:frame()
	local snap = a:snapshot()
	local b = flickerGame()
	b:restore(snap)
	t.eq(lightState(b), lightState(a))
	t.eq(b._stack[1].torch.light.level, lvl.torch.light.level)
	a:pop()
	b:pop()
	for _ = 1, 15 do
		a:step()
		b:step()
	end
	t.eq(lightState(b), lightState(a))
	t.eq(lightItems(b), lightItems(a))
end)

t.test("restart: lighting starts over like a fresh game (scene re-entry rebuilds it)", function()
	local a = flickerGame()
	for _ = 1, 25 do
		a:step()
	end
	a:current().lighting.ambient = 0.3
	a:restart()
	local b = flickerGame()
	for _ = 1, 12 do
		a:step()
		b:step()
	end
	t.eq(lightState(a), lightState(b))
	t.eq(a:current().lighting.ambient, 0.8)
	t.eq(lightItems(a), lightItems(b))
end)

t.test("bad config and light specs fail with a clear message", function()
	t.errors(function()
		start({ layers = { "world" }, lighting = { ambient = 0.5 } }, function(_self: any) end):frame()
	end, 'does not draw layer "light"')
	t.errors(function()
		start({ lighting = { ambient = 2 } }, function(_self: any) end)
	end, "ambient")
	t.errors(function()
		start({ lighting = { rings = 0 } }, function(_self: any) end)
	end, "rings")
	t.errors(function()
		start({ lighting = { band = 0.5 } }, function(_self: any) end)
	end, "band")
	local _, inst = start({}, function(_self: any) end)
	t.errors(function()
		inst.lighting:add(0, 0, 10, { color = "orange" })
	end, "color")
	t.errors(function()
		inst:spawn("torch", { light = { r = 0 } })
	end, "positive")
	t.errors(function()
		inst:spawn("torch", { light = { r = 4, flicker = 2 } })
	end, "flicker")
end)

t.done()
