--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/camera")
require("../src/planes")

-- A 320×180 game with layers floor, world, bg whose "level" scene runs `enter`; returns game and scene.
local function start(enter: (any) -> ()): (any, any)
	local game = plunge.game({ size = { 320, 180 }, layers = { "floor", "world", "bg" }, layer = "world" })
	local s = game:scene("level")
	s.enter = enter
	game:step()
	return game, game:current()
end

-- The items of layer `name` in a fresh frame.
local function layer(game: any, name: string): { any }
	for _, l in game:frame().layers do
		if l.name == name then
			return l.items
		end
	end
	error(`no layer {name}`)
end

-- Bands the plane named `name` drew in the last frame.
local function drawn(game: any, name: string): number?
	return game:current().planes.stats.bands[name]
end

-- Items counted with their children, and the deepest nesting level.
local function countItems(items: { any }): (number, number)
	local n, depth = 0, 0
	for _, it in items do
		n += 1
		local kids = if it[1] == "clip" then it[6] elseif it[1] == "transform" then it[3] else nil
		local d = 1
		if kids ~= nil then
			local cn, cd = countItems(kids)
			n += cn
			d = 1 + cd
		end
		depth = math.max(depth, d)
	end
	return n, depth
end

local function nearList(actual: { number }, expected: { number }, msg: string?)
	t.eq(#actual, #expected, msg)
	for i, v in expected do
		t.near(actual[i], v, 1e-9, msg)
	end
end

-- The reference floor: 512² texture, horizon at row 80, eye 10 above the floor, focal length 100,
-- ten bands of ten rows over rows 80..180.
local function refFloor(self: any, extra: { [string]: any }?): any
	local opts: { [string]: any } = {
		image = "floor",
		w = 512,
		h = 512,
		horizon = 80,
		height = 10,
		focal = 100,
		bands = 10,
		layer = "floor",
	}
	for k, v in extra or {} do
		opts[k] = v
	end
	return self.planes:floor(opts)
end

t.test("floor bands: one clip per band around the band's perspective transform of the texture", function()
	local plane: any
	local game = start(function(self: any)
		plane = refFloor(self):view(256, 400, 0)
	end)
	local items = layer(game, "floor")
	t.eq(#items, 10)
	t.eq(drawn(game, "floor"), 10)
	for i, clip in items do
		t.eq(clip[1], "clip")
		t.eq({ clip[2], clip[3], clip[4], clip[5] }, { 0, 70 + 10 * i, 320, 10 })
		local tf = clip[6][1]
		t.eq(tf[1], "transform")
		t.eq(tf[3], { { "image", 0, 0, 512, 512, "floor" } })
	end
	-- Far band (rows 80..90, middle row 85 = 5 px below the horizon): depth 10·100/5 = 200, so 0.5 px per
	-- texel across and 5²/(10·100) = 0.025 px per texel of depth.
	nearList(items[1][6][1][2], { 0.5, 0, 0, 0.025, 32, 80 })
	-- Near band (rows 170..180, 95 px below the horizon): 9.5 px per texel across, 9.025 down.
	nearList(items[10][6][1][2], { 9.5, 0, 0, 9.025, 160 - 9.5 * 256, -3340 })
	t.near(plane:focalLength(), 100)
end)

t.test("each band's matrix agrees with project() on the band's middle row", function()
	local plane: any
	local game = start(function(self: any)
		plane = refFloor(self, { bands = 7 }):view(300, 250, 0.7)
	end)
	local items = layer(game, "floor")
	t.eq(#items, 7)
	for _, clip in items do
		local ym = clip[3] + clip[5] / 2
		for _, sx in { 20, 160, 290 } do
			local wx, wy = plane:unproject(sx, ym)
			assert(wx ~= nil and wy ~= nil)
			local m = clip[6][1][2]
			t.near(m[1] * wx + m[3] * wy + m[5], sx, 1e-6)
			t.near(m[2] * wx + m[4] * wy + m[6], ym, 1e-6)
			local _, _, s = plane:project(wx, wy)
			t.near(math.sqrt(m[1] * m[1] + m[3] * m[3]), s, 1e-9)
		end
	end
end)

t.test("defaults: horizon at a third of the view, fov 1 radian, bands capped at one per row", function()
	local plane: any
	start(function(self: any)
		plane = self.planes:floor({ image = "floor", w = 64, h = 64 })
	end)
	t.eq(plane.horizon, 60)
	t.eq(plane.layer, "floor")
	t.eq(plane.name, "floor")
	t.eq({ plane.height, plane.bands, plane.near, plane.far }, { 32, 60, 1, math.huge })
	t.near(plane:focalLength(), 160 / math.tan(0.5))
	t.eq({ plane.x, plane.y, plane.angle }, { 32, 32, 0 })
	local game = start(function(self: any)
		refFloor(self, { bands = 500 }):view(256, 400, 0)
	end)
	local items = layer(game, "floor")
	-- 100 one-row bands; rows 80 and 81 lie at depths beyond 500, past the texture's top edge (400 ahead).
	t.eq(drawn(game, "floor"), 98)
	t.eq(#items, 98)
	t.eq(items[1][3], 82)
	for _, clip in items do
		t.eq(clip[5], 1)
	end
end)

t.test("bands whose footprint misses the texture are culled; fill and sky add one rect each", function()
	local plane: any
	local game = start(function(self: any)
		plane = refFloor(self, { fill = "#123", sky = "#89a" }):view(256, 600, math.pi) -- facing away
	end)
	t.eq(layer(game, "floor"), {
		{ "rect", 0, 80, 320, 100, fill = "#123" },
		{ "rect", 0, 0, 320, 80, fill = "#89a" },
	})
	t.eq(drawn(game, "floor"), 0)
	-- Just below the texture's bottom edge, facing it: only the two far bands reach the texture.
	plane:view(256, 600, 0)
	local items = layer(game, "floor")
	t.eq(#items, 4)
	t.eq({ items[3][3], items[4][3] }, { 80, 90 })
	t.eq(drawn(game, "floor"), 2)
end)

t.test("a wrapping floor tiles the texture over each band's footprint, up to `far`", function()
	local game = start(function(self: any)
		refFloor(self, { image = "tile", w = 64, h = 64, wrap = true, far = 150 }):view(0, 0, 0)
	end)
	local items = layer(game, "floor")
	t.eq(drawn(game, "floor"), 9) -- the far band's middle row lies at depth 200 > 150
	t.eq(items[1][3], 90)
	-- The near band covers texels x -16.8..16.8, y -11.1..-10: two tiles.
	t.eq(items[9][6][1][3], { { "image", -64, -64, 64, 64, "tile" }, { "image", 0, -64, 64, 64, "tile" } })
	local default: any = nil
	start(function(self: any)
		default = self.planes:floor({ image = "tile", w = 64, h = 32, wrap = true })
	end)
	t.eq(default.far, 192)
	t.errors(function()
		start(function(self: any)
			self.planes:floor({ image = "tile", w = 64, h = 64, wrap = true, far = math.huge })
		end)
	end, "finite far")
end)

t.test("project and unproject are inverses; behind the camera and above the horizon are refused", function()
	local plane: any
	start(function(self: any)
		plane = refFloor(self):view(100, 100, math.pi / 2) -- facing east (+x)
	end)
	local sx, sy, s, z = plane:project(200, 100)
	t.near(sx, 160)
	t.near(sy, 90)
	t.near(s, 1)
	t.near(z, 100)
	sx, sy, s = plane:project(200, 150) -- 50 to the right (south, +y, when facing east)
	t.near(sx, 210)
	t.near(sy, 90)
	t.near(s, 1)
	local wx, wy = plane:unproject(210, 90)
	t.near(wx :: number, 200)
	t.near(wy :: number, 150)
	local _, raised = plane:project(200, 100, 4) -- 4 units above the floor
	t.near(raised, 86)
	t.eq({ plane:project(50, 100) }, { 0, 0, 0, -50 })
	t.eq({ plane:project(101, 100) }, { 0, 0, 0, 1 }) -- at the near distance
	t.eq({ plane:unproject(160, 80) }, { nil, nil })
	t.eq({ plane:unproject(160, 20) }, { nil, nil })
	plane:view(37, -12, 2.1)
	for _, p in { { 0, 100 }, { 319, 81 }, { 160, 179.5 }, { 7, 133 } } do
		local ux, uy = plane:unproject(p[1], p[2])
		assert(ux ~= nil and uy ~= nil)
		local px, py = plane:project(ux, uy)
		t.near(px, p[1], 1e-6)
		t.near(py, p[2], 1e-6)
	end
end)

t.test("ceiling: the texture above the horizon, mirrored projection", function()
	local plane: any
	local game = start(function(self: any)
		plane = self.planes:ceiling({
			image = "roof",
			w = 256,
			h = 256,
			horizon = 100,
			height = 10,
			focal = 100,
			bands = 5,
			layer = "bg",
		})
		plane:view(128, 250, 0)
	end)
	local items = layer(game, "bg")
	t.eq(drawn(game, "bg"), 5)
	for i, clip in items do
		t.eq({ clip[2], clip[3], clip[4], clip[5] }, { 0, 20 * (i - 1), 320, 20 })
	end
	-- The band next to the horizon (rows 80..100): depth 100, 1 px per texel across, and depth runs
	-- downward toward the horizon (-0.1 px per texel).
	nearList(items[5][6][1][2], { 1, 0, 0, -0.1, 32, 105 })
	local _, sy, s = plane:project(128, 150)
	t.near(s, 1)
	t.near(sy, 90)
	t.eq({ plane:unproject(160, 120) }, { nil, nil })
	local wx, wy = plane:unproject(160, 90)
	t.near(wx :: number, 128)
	t.near(wy :: number, 150)
end)

t.test("move and turn follow the heading (angle 0 = up the map, clockwise positive)", function()
	local plane: any
	start(function(self: any)
		plane = refFloor(self):view(0, 0, 0)
	end)
	plane:move(10)
	t.near(plane.x, 0)
	t.near(plane.y, -10)
	plane:turn(math.pi / 2):move(5)
	t.near(plane.x, 5)
	t.near(plane.y, -10)
	plane:move(0, 2)
	t.near(plane.x, 5)
	t.near(plane.y, -8)
	local fx, fy = plane:forward()
	t.near(fx, 1)
	t.near(fy, 0)
	local rx, ry = plane:right()
	t.near(rx, 0)
	t.near(ry, 1)
end)

t.test("billboards: projected, scaled by depth, sorted far to near (ties by id), culled behind and aside", function()
	local game, inst = start(function(self: any)
		refFloor(self):view(0, 0, 0)
		local function box(x: number, y: number, fill: string, bb: boolean?)
			self:spawn("thing", { x = x, y = y, rect = { w = 10, h = 10, fill = fill }, billboard = bb })
		end
		box(5, 5, "flat")
		box(0, -50, "b", true) -- depth 50
		box(0, -200, "c", true) -- depth 200
		box(0, -100, "a", true) -- depth 100
		box(0, 50, "behind", true)
		box(2000, -100, "aside", true)
		box(10, -100, "g", true) -- depth 100, spawned after a
	end)
	local items = layer(game, "world")
	t.eq(items[1], { "rect", 0, 0, 10, 10, fill = "flat" })
	local fills: { any }, scales: { any } = {}, {}
	for i = 2, #items do
		local it = items[i]
		t.eq(it[1], "transform")
		table.insert(fills, it[3][1].fill)
		table.insert(scales, it[2][1])
	end
	t.eq(fills, { "c", "a", "g", "b" })
	t.eq(scales, { 0.5, 1, 1, 2 })
	-- c: depth 200 → scale 0.5, its foot (0, -200) lands at (160, 80 + 10·0.5).
	t.eq(items[2], { "transform", { 0.5, 0, 0, 0.5, 160, 185 }, { { "rect", -5, -205, 10, 10, fill = "c" } } })
	t.eq({ inst.planes.stats.billboards, inst.planes.stats.culled }, { 4, 2 })
end)

t.test("billboards: own draw, elevation, hidden, switched off, and the camera leaves their layer alone", function()
	local game, inst = start(function(self: any)
		refFloor(self):view(0, 0, 0)
		self.custom = self:spawn("thing", {
			x = 0,
			y = -100,
			elevation = 4,
			billboard = "floor",
			draw = function(e: any, items: { any })
				table.insert(items, { "rect", e.x, e.y, 1, 1, fill = "own" })
			end,
		})
		self.hidden = self:spawn("thing", { x = 0, y = -60, rect = { w = 2, h = 2 }, billboard = true, visible = false })
		self.off = self:spawn("thing", { x = 3, y = 4, rect = { w = 2, h = 2, fill = "off" }, billboard = true })
		self.off.billboard = false
	end)
	inst.camera:moveTo(40, 40)
	local items = layer(game, "world")
	-- Flat drawing happens in spawn order; billboards follow, after the layer's flat items.
	t.eq(items, {
		{ "rect", 2, 3, 2, 2, fill = "off" },
		{ "transform", { 1, 0, 0, 1, 160, 186 }, { { "rect", 0, -100, 1, 1, fill = "own" } } },
	})
	-- Plane and billboard layers are screen layers: the moved camera wraps neither (the floor, facing
	-- away from its texture, draws nothing rather than one camera transform).
	t.eq(layer(game, "floor"), {})
	t.eq(inst.camera.screen.floor, true)
	t.eq(inst.camera.screen.world, true)
end)

t.test("a billboard needs a floor or ceiling plane; bad billboard values are refused", function()
	local game = start(function(self: any)
		self:spawn("thing", { x = 0, y = 0, rect = { w = 2, h = 2 }, billboard = true })
	end)
	t.errors(function()
		game:frame()
	end, "billboard needs a floor or ceiling plane")
	t.errors(function()
		start(function(self: any)
			self:spawn("thing", { billboard = 3 })
		end)
	end, "billboard must be true or a plane name")
end)

t.test("deterministic frames, reused tables, item count and nesting within budget", function()
	local function build(): any
		local game = start(function(self: any)
			refFloor(self, { fill = "#000" }):view(200, 300, 0.4)
			for i = 1, 12 do
				self:spawn("tree", { x = 150 + i * 9, y = 260 - i * 7, rect = { w = 6, h = 12 }, billboard = true })
			end
		end)
		return game
	end
	local g1, g2 = build(), build()
	t.eq(g1:frame(), g2:frame())
	local floor1 = layer(g1, "floor")
	local first = floor1[2]
	local n, depth = countItems(floor1)
	local plane = g1:current().planes:get("floor")
	t.eq(n, 1 + 3 * (drawn(g1, plane.name) :: number)) -- fill + (clip, transform, image) per band
	t.eq(depth, 3)
	t.truthy(layer(g1, "floor")[2] == first, "band items are reused frame to frame")
	local _, bdepth = countItems(layer(g1, "world"))
	t.eq(bdepth, 2)
	t.eq(g1:current().planes.stats.billboards + g1:current().planes.stats.culled, 12)
end)

t.test("strips: rows scroll at a parallax factor from far (top) to near (bottom), whole px", function()
	local strip: any
	local game = start(function(self: any)
		strip = self.planes:strips({ image = "hills", w = 64, h = 40, layer = "bg", bands = 4, near = 1, far = 0 })
	end)
	t.eq(strip.screen, { x = 0, y = 140, w = 320, h = 40 })
	t.eq(strip:factorAt(140), 0)
	t.eq(strip:factorAt(180), 1)
	local items = layer(game, "bg")
	t.eq(#items, 4)
	t.eq(#items[1][6], 5)
	strip:view(100)
	items = layer(game, "bg")
	local offsets = { 13, 38, 63, 24 } -- round(100 × 0.125, 0.375, 0.625, 0.875) mod 64
	for i, clip in items do
		t.eq({ clip[1], clip[2], clip[3], clip[4], clip[5] }, { "clip", 0, 130 + 10 * i, 320, 10 })
		t.eq(#clip[6], 6)
		t.eq(clip[6][1], { "image", -offsets[i], 140, 64, 40, "hills" })
		t.eq(clip[6][2][2], 64 - offsets[i])
	end
end)

t.test("snapshot lists the top scene's planes; remove() drops one", function()
	local game, inst = start(function(self: any)
		refFloor(self):view(256, 400, 0)
		self.planes:strips({ image = "hills", w = 64, h = 40, layer = "bg" }):view(100)
	end)
	t.eq(game:snapshot().features.planes.planes, {
		{ name = "floor", kind = "floor", x = 256, y = 400, angle = 0, height = 10, horizon = 80 },
		{ name = "bg", kind = "strips", scroll = 100 },
	})
	inst.planes:remove("floor")
	t.eq(inst.planes.main, nil)
	t.eq(#layer(game, "floor"), 0)
end)

t.test("bad options are refused with the option's name", function()
	local function floorWith(opts: { [string]: any }, pattern: string)
		t.errors(function()
			start(function(self: any)
				self.planes:floor(opts)
			end)
		end, pattern)
	end
	floorWith({ image = "f", w = 8, h = 8, layer = "nope" }, 'unknown layer "nope"')
	floorWith({ image = 3, w = 8, h = 8 }, "image must be")
	floorWith({ image = "f", w = -8, h = 8 }, "w (texture width) must be positive")
	floorWith({ image = "f", w = 8, h = 8, fov = 4 }, "fov must be between")
	floorWith({ image = "f", w = 8, h = 8, bands = 2.5 }, "bands must be a whole number")
	t.errors(function()
		start(function(self: any)
			self.planes:floor({ image = "f", w = 8, h = 8 })
			self.planes:floor({ image = "g", w = 8, h = 8 })
		end)
	end, 'a plane named "floor" already exists')
end)

t.test("restore: planes come back with options and view, scene fields point at them, billboards draw", function()
	local function make(): any
		local game = plunge.game({ size = { 320, 180 }, layers = { "floor", "world", "bg" }, layer = "world", seed = 5 })
		local s = game:scene("level")
		s.enter = function(self: any)
			self.ground = refFloor(self, { image = "tile", w = 64, h = 64, wrap = true, far = 300, fill = "#000", sky = "#111" })
			self.ground:view(40, 50, 0.3)
			self.roof = self.planes:ceiling({ image = "roof", w = 128, h = 128, layer = "bg", name = "roof", horizon = 100 })
			self.roof.visible = false
			self.hills = self.planes:strips({ image = "hills", w = 64, h = 40, layer = "bg", name = "hills", near = 0.9 })
			self.hills:view(30)
			for i = 1, 6 do
				self:spawn("tree", { x = 30 + i * 7, y = 10 - i * 9, rect = { w = 4, h = 8 }, billboard = true, elevation = i })
			end
		end
		s.step = function(self: any, _dt: number)
			self.ground:turn(0.02):move(1.5)
			self.hills:view(self.hills.scroll + 2)
		end
		return game
	end
	local a = make()
	for _ = 1, 3 do
		a:step()
	end
	a:frame()
	local snap = a:snapshot()
	local b = make()
	b:restore(snap)
	t.eq(b:snapshot(), snap)
	local inst = b:current()
	t.truthy(inst.ground == inst.planes:get("floor"), "scene field holds the live floor")
	t.truthy(inst.roof == inst.planes:get("roof"), "scene field holds the live ceiling")
	t.truthy(inst.hills == inst.planes:get("hills"), "scene field holds the live strips")
	t.truthy(inst.planes.main == inst.ground)
	t.eq({ inst.ground.far, inst.ground.wrap, inst.roof.visible, inst.hills.near }, { 300, true, false, 0.9 })
	t.eq(b:frame().layers, a:frame().layers)
	t.truthy(inst.planes.stats.billboards > 0, "billboards draw after restore")
	for _ = 1, 4 do
		a:step()
		b:step()
	end
	t.eq(b:snapshot(), a:snapshot())
	t.eq(b:frame().layers, a:frame().layers)
	t.eq(inst.planes.stats, a:current().planes.stats)
end)

t.done()
