--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/assets")
require("../src/tilemap")
t.guard(plunge.registry.get("tilemap"))

-- A 10×8 map of 8×8 tiles in the plunge-tilemap format (docs/engine/tilemap-format.md), as the build
-- hands it to the engine: a Luau table. Two tilesets: "terrain" (8×8, margin 1, spacing 1, 4 columns,
-- tiles 1-2 solid, tile 3 animated 3 → 4 every 100 ms) and "props" (16×16, overhanging the grid).
local COLS, ROWS = 10, 8

local function cells(v: number): { number }
	return table.create(COLS * ROWS, v)
end

local function put(list: { number }, x: number, y: number, v: number)
	list[y * COLS + x + 1] = v
end

local function layerBase(kind: string, id: number, name: string): { [string]: any }
	return {
		type = kind,
		id = id,
		name = name,
		visible = true,
		opacity = 1,
		parallaxX = 1,
		parallaxY = 1,
		properties = {},
	}
end

local function sampleMap(): any
	-- Ground: tile 5 everywhere, a solid floor of tile 1 on the last row; (2,0) flipped H, (3,0) rotated 90°.
	local ground = cells(5)
	local groundFlips = cells(0)
	local solid = cells(0)
	for x = 0, COLS - 1 do
		put(ground, x, ROWS - 1, 1)
		put(solid, x, ROWS - 1, 1)
	end
	put(groundFlips, 2, 0, 1)
	put(groundFlips, 3, 0, 5)
	-- Walls, one Tiled layer split per tileset: terrain walls (tile 2) and the animated tile 3, plus one
	-- props tile.
	local walls1 = cells(0)
	put(walls1, 0, 1, 2)
	put(walls1, 9, 1, 2)
	put(walls1, 4, 4, 3)
	put(solid, 0, 1, 1)
	put(solid, 9, 1, 1)
	local walls2 = cells(0)
	put(walls2, 5, 5, 1)

	local groundLayer = layerBase("tiles", 1, "Ground")
	groundLayer.offsetX, groundLayer.offsetY, groundLayer.tileset = 0, 0, 1
	groundLayer.data, groundLayer.flips = ground, groundFlips
	local wallsA = layerBase("tiles", 2, "Walls")
	wallsA.offsetX, wallsA.offsetY, wallsA.tileset, wallsA.data = 0, 0, 1, walls1
	local wallsB = layerBase("tiles", 2, "Walls")
	wallsB.offsetX, wallsB.offsetY, wallsB.tileset, wallsB.data = 0, 0, 2, walls2
	local things = layerBase("objects", 3, "Things")
	things.objects = {
		{ id = 1, name = "start", type = "spawn", shape = "point", x = 12, y = 20, width = 0, height = 0, rotation = 0, visible = true },
		{
			id = 2,
			name = "c1",
			type = "coin",
			shape = "rect",
			x = 40,
			y = 8,
			width = 8,
			height = 8,
			rotation = 0,
			visible = true,
			properties = { value = 5 },
		},
		{
			id = 3,
			name = "c2",
			type = "coin",
			shape = "tile",
			x = 48,
			y = 24,
			width = 8,
			height = 8,
			rotation = 0,
			visible = true,
			tileset = 1,
			tile = 6,
		},
	}
	return {
		format = "plunge-tilemap",
		version = 1,
		name = "sample",
		width = COLS,
		height = ROWS,
		tileWidth = 8,
		tileHeight = 8,
		properties = { music = "cave" },
		tilesets = {
			{
				name = "terrain",
				image = "terrain",
				imageWidth = 37,
				imageHeight = 19,
				tileWidth = 8,
				tileHeight = 8,
				spacing = 1,
				margin = 1,
				columns = 4,
				count = 8,
				offsetX = 0,
				offsetY = 0,
				properties = {},
				tiles = { ["3"] = { animation = { { tile = 3, ms = 100 }, { tile = 4, ms = 100 } } } },
				solid = { 1, 2 },
			},
			{
				name = "props",
				image = "props",
				imageWidth = 32,
				imageHeight = 32,
				tileWidth = 16,
				tileHeight = 16,
				spacing = 0,
				margin = 0,
				columns = 2,
				count = 4,
				offsetX = 0,
				offsetY = 0,
				properties = {},
				tiles = {},
				solid = {},
			},
		},
		layers = { groundLayer, wallsA, wallsB, things },
		solid = solid,
	}
end

-- Enters a scene whose enter() is `enter`; returns the scene instance and the headless run.
local function start(enter: (scene: any) -> (), layers: { string }?): (any, any)
	local game = plunge.game({ size = { 32, 24 }, layers = layers or { "bg", "world", "fg" }, layer = "world" })
	local level: any = game:scene("level")
	level.enter = enter
	local run = plunge.headless(game)
	run:steps(1)
	return run:scene(), run
end

local function buckets(): { [string]: { any } }
	return { bg = {}, world = {}, fg = {} }
end

local SPLIT = { Ground = "bg", Walls = "world" }

-- A frame layer's items, unwrapped from the camera's single transform when the camera feature runs.
local function itemsOf(frame: any, name: string): { any }
	local items: any = nil
	for _, layer in frame.layers do
		if layer.name == name then
			items = layer.items
		end
	end
	assert(items, `no frame layer {name}`)
	if
		plunge.registry.get("camera") ~= nil
		and #items == 1
		and items[1][1] == "transform"
		and type(items[1][3]) == "table"
		and type(items[1][3][1]) == "table"
	then
		return items[1][3]
	end
	return items
end

t.test("a map table loads as is: sizes, layers, objects, properties", function()
	local data = sampleMap()
	local s = start(function(self: any)
		self.map = self:tilemap(data)
	end)
	local map = s.map
	t.eq({ map.width, map.height, map.cols, map.rows, map.tileWidth, map.tileHeight }, { 80, 64, 10, 8, 8, 8 })
	t.eq(map.name, "sample")
	t.eq(map.properties.music, "cave")
	t.eq(map:layer("Ground").type, "tiles")
	t.eq(map:layer("Walls").type, "tiles")
	t.eq(map:layer("Things").type, "objects")
	t.eq(map:layer("Nope"), nil)
	t.eq(#map:objects(), 3)
	t.eq(#map:objects("coin"), 2)
	t.eq(#map:objects(nil, "Things"), 3)
	t.eq(#map:objects(nil, "Ground"), 0)
	t.eq(map:object("start").x, 12)
	t.eq(map:object("nobody"), nil)
	t.eq({ map:toTile(17, 8) }, { 2, 1 })
	t.eq({ map:toTile(-1, 0) }, { -1, 0 })
	t.eq({ map:toWorld(2, 1) }, { 16, 8 })
	-- Nothing is converted or written back: the source table keeps its own arrays.
	local before = table.clone(data.layers[2].data)
	map:setTile("Walls", 0, 1, 0)
	t.eq(data.layers[2].data, before)
	t.eq(map:tileAt("Walls", 0, 1), 0)
end)

t.test("loads by asset name and rejects other formats", function()
	local s = start(function(self: any)
		self.assets:add("map", "level1", sampleMap)
		self.map = self:tilemap("level1")
	end)
	t.eq(s.map.asset, "level1")
	t.eq(s.map.name, "sample")
	t.eq(s.map.height, 64)
	t.errors(function()
		s:tilemap({ format = "tiled" })
	end, "not a plunge-tilemap")
	t.errors(function()
		local data = sampleMap()
		data.version = 2
		s:tilemap(data)
	end, "version 2")
end)

t.test("tileAt and setTile across merged tileset parts", function()
	local s = start(function(self: any)
		self.map = self:tilemap(sampleMap())
	end)
	local map = s.map
	t.eq({ map:tileAt("Ground", 2, 0) }, { 5, 1, 1 })
	t.eq({ map:tileAt("Ground", 3, 0) }, { 5, 1, 5 })
	t.eq({ map:tileAt("Walls", 0, 1) }, { 2, 1, 0 })
	t.eq({ map:tileAt("Walls", 5, 5) }, { 1, 2, 0 })
	t.eq({ map:tileAt("Walls", -1, 0) }, { 0, 0, 0 })
	t.eq({ map:tileAt("Walls", 10, 0) }, { 0, 0, 0 })
	map:setTile("Walls", 6, 6, 2, 2, 3)
	t.eq({ map:tileAt("Walls", 6, 6) }, { 2, 2, 3 })
	map:setTile("Walls", 1, 1, 7)
	t.eq({ map:tileAt("Walls", 1, 1) }, { 7, 1, 0 })
	map:setTile("Walls", 1, 1, 0)
	t.eq({ map:tileAt("Walls", 1, 1) }, { 0, 0, 0 })
	t.errors(function()
		map:tileAt("Things", 0, 0)
	end, "not a tile layer")
	t.errors(function()
		map:setTile("Walls", 10, 0, 1)
	end, "outside map")
	t.errors(function()
		map:setTile("Walls", 0, 0, 9)
	end, "has tiles 1..8")
	t.errors(function()
		map:setTile("Walls", 0, 0, 1, 3)
	end, "no tileset 3")
end)

t.test("solidAt from the collision flags, outside the map, setSolid and setTile", function()
	local s = start(function(self: any)
		self.map = self:tilemap(sampleMap())
	end)
	local map = s.map
	local g = s.grids[1]
	t.eq(#s.grids, 1)
	t.truthy(g == map.grid)
	t.eq({ g.width, g.height, g.tileWidth, g.tileHeight }, { 10, 8, 8, 8 })
	t.eq(g:solidAt(0, 7), true)
	t.eq(g:solidAt(0, 1), true)
	t.eq(g:solidAt(1, 1), false)
	t.eq(g:solidAt(4, 4), false)
	t.eq(g:solidAt(-1, 3), true)
	t.eq(g:solidAt(10, 3), true)
	t.eq(g:solidAt(3, 8), true)
	map:setSolid(1, 1, true)
	t.eq(map:solidAt(1, 1), true)
	map:setTile("Walls", 0, 1, 0) -- the wall goes: Ground's tile 5 below is not solid
	t.eq(map:solidAt(0, 1), false)
	map:setTile("Walls", 3, 3, 2)
	t.eq(map:solidAt(3, 3), true)

	local open = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { solidOutside = false })
	end)
	t.eq(open.grids[1]:solidAt(-1, 0), false)
	t.eq(open.grids[1]:solidAt(0, 7), true)

	-- Only Ground decides solidity: Walls edits leave the flags alone.
	local ground = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { collide = { "Ground" } })
	end)
	ground.map:setTile("Walls", 3, 3, 2)
	t.eq(ground.map:solidAt(3, 3), false)
	ground.map:setTile("Ground", 0, 7, 5)
	t.eq(ground.map:solidAt(0, 7), false)
end)

t.test("draws the view's tiles plus a margin, with tileset geometry and flips", function()
	local s = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { layers = SPLIT })
	end)
	local map = s.map
	local out = buckets()
	map:draw(out, 0, 0, 32, 24)
	-- Ground: view cells x 0..3, y 0..2, plus one tile of margin (clamped at the map edge): 5 × 4.
	t.eq(#out.bg, 20)
	t.eq(out.bg[1], { "clip", 0, 0, 8, 8, { { "image", -1, -10, 37, 19, "terrain" } } })
	t.eq(out.bg[2], { "clip", 8, 0, 8, 8, { { "image", 7, -10, 37, 19, "terrain" } } })
	local tile5 = { { "clip", 0, 0, 8, 8, { { "image", -1, -10, 37, 19, "terrain" } } } }
	t.eq(out.bg[3], { "transform", { -1, 0, 0, 1, 24, 0 }, tile5 }) -- mirrored left-right in 16..24
	t.eq(out.bg[4], { "transform", { 0, 1, -1, 0, 32, 0 }, tile5 }) -- rotated 90° clockwise in 24..32
	t.eq(out.bg[6], { "clip", 0, 8, 8, 8, { { "image", -1, -2, 37, 19, "terrain" } } })
	-- Walls: the props tile's overhang widens the window, which then holds the wall and the animated tile.
	t.eq(#out.world, 2)
	t.eq(out.world[1], { "clip", 0, 8, 8, 8, { { "image", -10, 7, 37, 19, "terrain" } } })
	t.eq(out.world[2], { "clip", 32, 32, 8, 8, { { "image", 13, 31, 37, 19, "terrain" } } })
	t.eq(#out.fg, 0)

	-- Elsewhere: cells x 5..8, y 4..6 plus margin; the 16×16 props tile overhangs up and right.
	out = buckets()
	map:draw(out, 40, 32, 32, 24)
	t.eq(#out.bg, 30)
	t.eq(out.bg[1][2], 32)
	t.eq(out.bg[1][3], 24)
	t.eq(#out.world, 2)
	t.eq(out.world[2], { "clip", 40, 32, 16, 16, { { "image", 40, 32, 32, 32, "props" } } })

	-- Off the map: nothing.
	out = buckets()
	map:draw(out, -100, -100, 10, 10)
	t.eq(#out.bg + #out.world, 0)
end)

t.test("the item cache is reused inside the tile window and rebuilt past it or after setTile", function()
	local s = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { layers = SPLIT })
	end)
	local map = s.map
	local first = buckets()
	map:draw(first, 0, 0, 32, 24)
	local builds = map._rebuilds
	t.eq(builds, 2)
	local moved = buckets()
	map:draw(moved, 3, 2, 32, 24)
	t.eq(map._rebuilds, builds)
	t.eq(#moved.bg, 20)
	t.truthy(moved.bg[1] == first.bg[1], "same item tables")
	map:draw(buckets(), 8, 0, 32, 24) -- one whole tile: still inside the margin
	t.eq(map._rebuilds, builds)
	map:draw(buckets(), 16, 0, 32, 24)
	t.eq(map._rebuilds, builds + 2)
	map:setTile("Ground", 3, 1, 6)
	local after = buckets()
	map:draw(after, 16, 0, 32, 24)
	t.eq(map._rebuilds, builds + 3)
	-- Cell (3,1) in the window x 1..6: row 2 of the items, third column; tile 6 is at (10, 10).
	t.eq(after.bg[6 + 3], { "clip", 24, 8, 8, 8, { { "image", 14, -2, 37, 19, "terrain" } } })
end)

t.test("animated tiles advance with the scene's ticks", function()
	local s, run = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { layers = SPLIT })
	end)
	local seen: { [number]: boolean } = {}
	for _ = 1, 14 do
		local out = buckets()
		s.map:draw(out, 0, 0, 32, 24)
		local ms = (s.ticks * 1000 / 60) % 200
		local want = if ms < 100 then 32 - 19 else 32 - 28 -- tile 3 at sx 19, tile 4 at sx 28
		t.eq(out.world[2][6][1][2], want, `tick {s.ticks}`)
		seen[want] = true
		run:steps(1)
	end
	t.truthy(seen[13] and seen[4], "both frames shown")
end)

t.test("frame: tiles go beneath the entities of a shared layer, culled to the scene view", function()
	local s, run = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { layers = SPLIT })
		self:spawn("box", { x = 4, y = 12, rect = { w = 2, h = 2, fill = "#fff" } })
	end)
	local fr = run:frame()
	local bg, world = itemsOf(fr, "bg"), itemsOf(fr, "world")
	local vx, vy, vw, vh = 0, 0, 32, 24
	if s.camera ~= nil then
		vx, vy, vw, vh = s.camera:view()
	end
	local ref = buckets()
	s.map:draw(ref, vx, vy, vw, vh)
	t.truthy(#ref.bg > 1)
	t.eq(#bg, #ref.bg)
	t.eq(#world, #ref.world + 1)
	t.eq(world[#world][1], "rect")
	if #ref.world > 0 then
		t.truthy(world[1] == ref.world[1], "tiles first")
	end
	-- A second frame draws the same, from the cache.
	local builds = s.map._rebuilds
	fr = run:frame()
	t.eq(#itemsOf(fr, "bg"), #ref.bg)
	t.eq(s.map._rebuilds, builds)
end)

t.test("layer targets: defaults, mapping, hiding and errors", function()
	-- Default: the Tiled layer's own name when the scene has it, else the scene's first layer.
	local s = start(function(self: any)
		self.map = self:tilemap(sampleMap())
	end, { "Ground", "world" })
	t.eq(s.map:layer("Ground").target, "Ground")
	t.eq(s.map:layer("Walls").target, "Ground")
	local hidden = start(function(self: any)
		self.map = self:tilemap(sampleMap(), { layers = { Ground = "bg", Walls = false } })
	end)
	local out = buckets()
	hidden.map:draw(out, 0, 0, 32, 24)
	t.eq(#out.bg, 20)
	t.eq(#out.world, 0)
	hidden.map:layer("Ground").visible = false
	out = buckets()
	hidden.map:draw(out, 0, 0, 32, 24)
	t.eq(#out.bg, 0)
	t.errors(function()
		hidden:tilemap(sampleMap(), { layers = { Ground = "nope" } })
	end, "is not a scene layer")
	t.errors(function()
		hidden:tilemap(sampleMap(), { layers = { Nope = "bg" } })
	end, "not a layer of the map")
end)

t.test("image layers draw culled copies", function()
	local data = sampleMap()
	local sky = layerBase("image", 9, "Sky")
	sky.offsetX, sky.offsetY, sky.image, sky.imageWidth, sky.imageHeight = 0, 0, "sky", 20, 10
	sky.repeatX, sky.repeatY = true, false
	table.insert(data.layers, 1, sky)
	local s = start(function(self: any)
		self.map = self:tilemap(data, { layers = { Sky = "bg", Ground = false, Walls = false } })
	end)
	local out = buckets()
	s.map:draw(out, 5, 0, 32, 24)
	t.eq(out.bg, { { "image", 0, 0, 20, 10, "sky" }, { "image", 20, 0, 20, 10, "sky" } })
end)

t.test("spawns entities from objects", function()
	local s = start(function(self: any)
		self.map = self:tilemap(sampleMap(), {
			spawn = {
				coin = "coin",
				spawn = function(scene: any, obj: any): any
					return scene:spawn("hero", { x = obj.x, y = obj.y })
				end,
			},
		})
	end)
	t.eq(s:count("coin"), 2)
	local hero = s:first("hero")
	t.eq({ hero.x, hero.y }, { 12, 20 })
	local c1 = s:named("c1")
	t.eq({ c1.x, c1.y, c1.value }, { 44, 12, 5 })
	local c2 = s:named("c2")
	t.eq({ c2.x, c2.y }, { 52, 20 })
	local seen: { string } = {}
	local spawned = s.map:spawnObjects(function(_scene: any, obj: any): any
		table.insert(seen, obj.name)
		return nil
	end)
	t.eq(seen, { "start", "c1", "c2" })
	t.eq(#spawned, 0)
end)

t.test("snapshots hold tile and solid edits; restore replays them", function()
	local s, run = start(function(self: any)
		self.map = self:tilemap(sampleMap())
	end)
	local map = s.map
	map:setTile("Walls", 2, 2, 6, 1, 2)
	map:setTile("Ground", 0, 0, 5) -- same as the source: no edit
	map:setTile("Walls", 0, 1, 0) -- the wall and its solid flag go
	map:setSolid(5, 5, true)
	local snap = run:snapshot().features.tilemap
	t.eq(#snap.maps, 1)
	local entry = snap.maps[1]
	t.eq(entry.name, "sample")
	t.eq(entry.scene, "level")
	t.eq(entry.tiles, {
		{ layer = "Walls", x = 0, y = 1, id = 0, tileset = 0, flips = 0 },
		{ layer = "Walls", x = 2, y = 2, id = 6, tileset = 1, flips = 2 },
	})
	t.eq(entry.solid, { { x = 0, y = 1, solid = false }, { x = 5, y = 5, solid = true } })

	local fresh = start(function(self: any)
		self.map = self:tilemap(sampleMap())
	end)
	fresh.map:setTile("Ground", 4, 4, 1) -- an edit the restore undoes
	fresh.map:restore(entry)
	t.eq(fresh.map:edits(), map:edits())
	t.eq({ fresh.map:tileAt("Walls", 2, 2) }, { 6, 1, 2 })
	t.eq({ fresh.map:tileAt("Ground", 4, 4) }, { 5, 1, 0 })
	t.eq(fresh.map:solidAt(4, 4), false)
	t.eq(fresh.map:solidAt(0, 1), false)
	t.eq(fresh.map:solidAt(5, 5), true)

	map:remove()
	t.eq(#s.grids, 0)
	t.eq(#run:snapshot().features.tilemap.maps, 0)
end)

-- A game whose scene loads "level1" by asset name and edits it while it runs.
local function editingGame(): any
	local game = plunge.game({ size = { 32, 24 }, layers = { "bg", "world", "fg" }, layer = "world" })
	game.assets:add("map", "level1", sampleMap)
	local level: any = game:scene("level")
	function level.enter(self: any)
		self.map = self:tilemap("level1", { layers = SPLIT, solidOutside = false, collide = { "Walls" } })
		self.hero = self:spawn("hero", { x = 4, y = 12, rect = { w = 2, h = 2 } })
	end
	function level.step(self: any, _dt: number)
		local n = self.ticks
		if n == 2 then
			self.map:setTile("Walls", 2, 2, 6, 1, 2)
			self.map:setSolid(5, 5, true)
		elseif n == 4 then
			self.map:setTile("Walls", 0, 1, 0)
		elseif n == 9 then
			self.map:setTile("Ground", 1, 1, 2)
		end
	end
	return game
end

local function tileParts(snap: any): any
	return { tick = snap.tick, state = snap.state, entities = snap.entities, tilemap = snap.features.tilemap }
end

t.test("game:restore brings maps back: edits, grids, scene fields, drawing", function()
	local a = editingGame()
	for _ = 1, 6 do
		a:step()
	end
	local snap = a:snapshot()
	t.eq(snap.features.tilemap.maps[1].stack, 1)
	t.eq(snap.features.tilemap.maps[1].opts.solidOutside, false)

	local b = editingGame()
	b:restore(snap)
	t.eq(tileParts(b:snapshot()), tileParts(snap))
	local sb = b:current()
	t.eq(type(sb.map.setTile), "function") -- the live map, not a plain copy
	t.eq(#sb._tilemaps, 1)
	t.truthy(sb._tilemaps[1] == sb.map)
	t.eq(#sb.grids, 1)
	t.truthy(sb.grids[1] == sb.map.grid)
	t.eq(sb.map:solidAt(-1, 0), false)
	t.eq({ sb.map:tileAt("Walls", 2, 2) }, { 6, 1, 2 })
	t.eq(sb.map:solidAt(0, 1), false)
	t.eq(sb.map:solidAt(5, 5), true)
	t.eq(sb.map:layer("Walls").target, "world")

	for _ = 1, 6 do
		a:step()
		b:step()
	end
	t.eq(tileParts(b:snapshot()), tileParts(a:snapshot()))
	t.eq({ b:current().map:tileAt("Ground", 1, 1) }, { 2, 1, 0 })
	t.eq(b:frame().layers, a:frame().layers)

	-- A map loaded from a table (not by asset name) cannot be loaded again.
	local c = plunge.game({ size = { 32, 24 } })
	local level: any = c:scene("level")
	function level.enter(self: any)
		self.map = self:tilemap(sampleMap())
	end
	c:step()
	local other = plunge.game({ size = { 32, 24 } })
	other:scene("level")
	t.errors(function()
		other:restore(c:snapshot())
	end, "not loaded by an asset name")
end)

-- No converted Kenney sample ships as a Luau module yet (tools/tests/fixtures holds .tmx only); the
-- build's generated map modules get their own test when a game uses one.

t.done()
