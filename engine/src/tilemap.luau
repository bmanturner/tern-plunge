--!strict
-- Tilemaps (feature 9): layered tile grids with collision flags, loaded from Tiled maps converted to the
-- `plunge-tilemap` format (docs/engine/tilemap-format.md) and reaching the engine as Luau tables.
--
--   self.map = self:tilemap("level1", { layers = { Ground = "bg", Decor = "fg" } })
--
-- A map draws each visible tile layer into a frame layer (beneath everything else in that layer), culled to
-- the camera view and cached per visible tile window; it registers a collision grid in `scene.grids`
-- (the tile grid interface: tileWidth, tileHeight, width, height, grid:solidAt(tx, ty)); it can spawn
-- entities from object layers; tile and solid edits show up in snapshots and can be restored.
-- See docs/engine/tilemaps.md. No metatables: maps and grids carry their methods as function fields.

local registry = require("./registry")

-- Flip bits (1 horizontal, 2 vertical, 4 diagonal) → transform {a, b, c, d}, indexed by bits + 1.
local FLIPS: { { number } } = {
	{ 1, 0, 0, 1 },
	{ -1, 0, 0, 1 },
	{ 1, 0, 0, -1 },
	{ -1, 0, 0, -1 },
	{ 0, 1, 1, 0 },
	{ 0, 1, -1, 0 },
	{ 0, -1, 1, 0 },
	{ 0, -1, -1, 0 },
}

-- Layer properties that say whether a tile layer makes up the collision grid (the converter's rule).
local COLLIDE_KEYS = { "collision", "collides", "solid" }

local MapMethods: { [string]: any } = {}

----------------------------------------------------------------------------------------------------
-- Tilesets

local function prepTileset(src: any, index: number): any
	local ts: any = {
		index = index,
		name = src.name or "",
		image = src.image or "",
		imageWidth = src.imageWidth or 0,
		imageHeight = src.imageHeight or 0,
		tileWidth = src.tileWidth,
		tileHeight = src.tileHeight,
		spacing = src.spacing or 0,
		margin = src.margin or 0,
		columns = math.max(src.columns or 1, 1),
		count = src.count or 0,
		offsetX = src.offsetX or 0,
		offsetY = src.offsetY or 0,
		properties = src.properties or {},
		tiles = src.tiles or {},
		solid = {} :: { [number]: boolean },
		anims = {} :: { [number]: any },
		origin = {} :: { [number]: any },
	}
	for _, id in src.solid or {} do
		ts.solid[id] = true
	end
	for key, tile in ts.tiles do
		local id = tonumber(key)
		local anim = tile.animation
		if id ~= nil and type(anim) == "table" and #anim > 0 then
			local frames: { number } = {}
			local ends: { number } = {}
			local total = 0
			for i, fr in anim do
				frames[i] = fr.tile
				total += math.max(fr.ms or 0, 0)
				ends[i] = total
			end
			if total > 0 then
				ts.anims[id] = { frames = frames, ends = ends, total = total }
			end
		end
	end
	return ts
end

local function srcX(ts: any, id: number): number
	return ts.margin + ((id - 1) % ts.columns) * (ts.tileWidth + ts.spacing)
end

local function srcY(ts: any, id: number): number
	return ts.margin + ((id - 1) // ts.columns) * (ts.tileHeight + ts.spacing)
end

-- The tile shown by an animation at `ms` (scene time in milliseconds).
local function animFrame(anim: any, ms: number): number
	local t = ms % anim.total
	local ends = anim.ends
	for i = 1, #ends do
		if t < ends[i] then
			return anim.frames[i]
		end
	end
	return anim.frames[#ends]
end

-- Shared children for a flipped tile: the tile clipped at the origin (a transform places it).
local function originChildren(ts: any, id: number): any
	local c = ts.origin[id]
	if c == nil then
		c = {
			{
				"clip",
				0,
				0,
				ts.tileWidth,
				ts.tileHeight,
				{ { "image", -srcX(ts, id), -srcY(ts, id), ts.imageWidth, ts.imageHeight, ts.image } },
			},
		}
		ts.origin[id] = c
	end
	return c
end

----------------------------------------------------------------------------------------------------
-- Layers

local function collideProperty(props: any): boolean?
	for _, k in COLLIDE_KEYS do
		local v = props[k]
		if type(v) == "boolean" then
			return v
		end
	end
	return nil
end

-- Widens the layer's draw extents (relative to a cell) for tiles of tileset `ts`.
local function useTileset(L: any, ts: any)
	if L._used[ts.index] then
		return
	end
	L._used[ts.index] = true
	local left = L.offsetX + ts.offsetX
	local bottom = L.offsetY + ts.offsetY
	L._minLeft = math.min(L._minLeft, left)
	L._maxRight = math.max(L._maxRight, left + ts.tileWidth)
	L._minTop = math.min(L._minTop, bottom - ts.tileHeight)
	L._maxBottom = math.max(L._maxBottom, bottom)
end

local function newLayer(src: any): any
	return {
		type = src.type,
		id = src.id,
		name = src.name or "",
		group = src.group,
		visible = src.visible ~= false,
		opacity = src.opacity or 1,
		parallaxX = src.parallaxX or 1,
		parallaxY = src.parallaxY or 1,
		tint = src.tint,
		properties = src.properties or {},
		offsetX = src.offsetX or 0,
		offsetY = src.offsetY or 0,
		target = nil :: string?,
	}
end

local function newTileLayer(src: any, cells: number): any
	local L = newLayer(src)
	L.collide = false
	L._ids = table.create(cells, 0)
	L._sets = table.create(cells, 0)
	L._flips = table.create(cells, 0)
	L._default = 0
	L._used = {} :: { [number]: boolean }
	L._minLeft = math.huge
	L._maxRight = -math.huge
	L._minTop = math.huge
	L._maxBottom = -math.huge
	L._edited = {} :: { [number]: boolean }
	-- Draw cache: the items for the built window, pooled item tables, animated cells in the window.
	L._items = {} :: { any }
	L._clips = {} :: { any }
	L._xforms = {} :: { any }
	L._dirty = true
	L._bx0, L._bx1, L._by0, L._by1 = 0, -1, 0, -1
	L._nAnim = 0
	L._animItems = {} :: { any }
	L._animTs = {} :: { any }
	L._animIds = {} :: { number }
	L._animLeft = {} :: { number }
	L._animTop = {} :: { number }
	return L
end

local function mergePart(map: any, L: any, part: any, cells: number)
	local set = part.tileset or 0
	if set == 0 then
		return
	end
	local ts = map._tilesets[set]
	if ts == nil then
		error(`tilemap "{map.name}": layer "{L.name}" uses tileset {set}, but the map has {#map._tilesets}`, 0)
	end
	local data = part.data
	if type(data) ~= "table" or #data ~= cells then
		error(`tilemap "{map.name}": layer "{L.name}" data must hold {cells} cells`, 0)
	end
	local flips = part.flips
	local ids, sets, fl = L._ids, L._sets, L._flips
	for c = 1, cells do
		local id = data[c]
		if id ~= 0 then
			ids[c] = id
			sets[c] = set
			fl[c] = if flips then flips[c] else 0
		end
	end
	if L._default == 0 then
		L._default = set
	end
	useTileset(L, ts)
end

-- The frame layer a map layer draws into: opts.layers[name] (false: not drawn), else the layer's own
-- name when the scene has a layer of that name, else the scene's first layer.
local function targetFor(mapName: string, name: string, mapping: any, names: { string }): string?
	local m = if mapping then mapping[name] else nil
	if m == false then
		return nil
	elseif type(m) == "string" then
		if not table.find(names, m) then
			error(
				`tilemap "{mapName}": opts.layers.{name} = "{m}" is not a scene layer (layers: {table.concat(names, ", ")})`,
				0
			)
		end
		return m
	elseif table.find(names, name) then
		return name
	end
	return names[1]
end

----------------------------------------------------------------------------------------------------
-- The collision grid (tile grid interface)

local function gridSolidAt(self: any, tx: number, ty: number): boolean
	if tx < 0 or ty < 0 or tx >= self.width or ty >= self.height then
		return self.solidOutside
	end
	return self._solid[ty * self.width + tx + 1] == 1
end

-- Recomputes a cell's solid flag from the collision layers' tiles (after setTile).
local function recomputeSolid(map: any, c: number)
	local solid = 0
	for _, L in map._tileLayers do
		if L.collide then
			local id = L._ids[c]
			if id ~= 0 and map._tilesets[L._sets[c]].solid[id] then
				solid = 1
				break
			end
		end
	end
	map._solid[c] = solid
	map._solidEdited[c] = true
end

----------------------------------------------------------------------------------------------------
-- Drawing

-- Fills the layer's item list for cells x0..x1, y0..y1, reusing pooled item tables.
local function build(map: any, L: any, x0: number, x1: number, y0: number, y1: number, ms: number)
	local items = L._items
	local clips, xforms = L._clips, L._xforms
	local ids, sets, flips = L._ids, L._sets, L._flips
	local tilesets = map._tilesets
	local cols, tw, th = map.cols, map.tileWidth, map.tileHeight
	local ox, oy = L.offsetX, L.offsetY
	local n, nClip, nXform, nAnim = 0, 0, 0, 0
	for cy = y0, y1 do
		local row = cy * cols + 1
		local bottom = (cy + 1) * th + oy
		for cx = x0, x1 do
			local c = row + cx
			local id = ids[c]
			if id ~= 0 then
				local ts = tilesets[sets[c]]
				local w, h = ts.tileWidth, ts.tileHeight
				local left = cx * tw + ox + ts.offsetX
				local top = bottom - h + ts.offsetY
				local anim = ts.anims[id]
				local shown = if anim then animFrame(anim, ms) else id
				local f = flips[c]
				local item: any
				if f == 0 then
					nClip += 1
					item = clips[nClip]
					if item == nil then
						item = { "clip", 0, 0, 0, 0, { { "image", 0, 0, 0, 0, "" } } }
						clips[nClip] = item
					end
					item[2] = left
					item[3] = top
					item[4] = w
					item[5] = h
					local img = item[6][1]
					img[2] = left - srcX(ts, shown)
					img[3] = top - srcY(ts, shown)
					img[4] = ts.imageWidth
					img[5] = ts.imageHeight
					img[6] = ts.image
				else
					nXform += 1
					item = xforms[nXform]
					if item == nil then
						item = { "transform", { 1, 0, 0, 1, 0, 0 }, {} }
						xforms[nXform] = item
					end
					local m = FLIPS[bit32.band(f, 7) + 1]
					local a, b, cc, d = m[1], m[2], m[3], m[4]
					local px, py = w / 2, h / 2
					local mat = item[2]
					mat[1] = a
					mat[2] = b
					mat[3] = cc
					mat[4] = d
					mat[5] = left + px - (a * px + cc * py)
					mat[6] = top + py - (b * px + d * py)
					item[3] = originChildren(ts, shown)
				end
				n += 1
				items[n] = item
				if anim then
					nAnim += 1
					L._animItems[nAnim] = item
					L._animTs[nAnim] = ts
					L._animIds[nAnim] = id
					L._animLeft[nAnim] = left
					L._animTop[nAnim] = top
				end
			end
		end
	end
	for i = #items, n + 1, -1 do
		items[i] = nil
	end
	L._nAnim = nAnim
	L._bx0, L._bx1, L._by0, L._by1 = x0, x1, y0, y1
	L._dirty = false
	map._rebuilds += 1
end

-- Moves animated cells in the cached window to their current frame.
local function animate(L: any, ms: number)
	local items, tss, ids, lefts, tops = L._animItems, L._animTs, L._animIds, L._animLeft, L._animTop
	for i = 1, L._nAnim do
		local ts = tss[i]
		local shown = animFrame(ts.anims[ids[i]], ms)
		local item = items[i]
		if item[1] == "clip" then
			local img = item[6][1]
			img[2] = lefts[i] - srcX(ts, shown)
			img[3] = tops[i] - srcY(ts, shown)
		else
			item[3] = originChildren(ts, shown)
		end
	end
end

local function drawTiles(map: any, L: any, out: { any }, vx: number, vy: number, vw: number, vh: number, ms: number)
	if L._minLeft == math.huge then
		return -- no tiles ever
	end
	local tw, th = map.tileWidth, map.tileHeight
	local lastX, lastY = map.cols - 1, map.rows - 1
	-- Cells whose drawn rectangle overlaps the view (tiles may overhang their cell).
	local x0 = math.max(math.floor((vx - L._maxRight) / tw) + 1, 0)
	local x1 = math.min(math.ceil((vx + vw - L._minLeft) / tw) - 1, lastX)
	local y0 = math.max(math.floor((vy - L._maxBottom) / th), 0)
	local y1 = math.min(math.ceil((vy + vh - L._minTop) / th) - 2, lastY)
	if x0 > x1 or y0 > y1 then
		return
	end
	if L._dirty or x0 < L._bx0 or x1 > L._bx1 or y0 < L._by0 or y1 > L._by1 then
		-- One tile of margin, so small moves (and camera shake) reuse the cached items.
		build(map, L, math.max(x0 - 1, 0), math.min(x1 + 1, lastX), math.max(y0 - 1, 0), math.min(y1 + 1, lastY), ms)
	elseif L._nAnim > 0 then
		animate(L, ms)
	end
	local items = L._items
	local n = #items
	if n > 0 then
		table.move(items, 1, n, #out + 1, out)
	end
end

local function drawImage(L: any, out: { any }, vx: number, vy: number, vw: number, vh: number)
	local w, h = L.imageWidth, L.imageHeight
	if L.image == "" or w <= 0 or h <= 0 then
		return
	end
	local ox, oy = L.offsetX, L.offsetY
	local i0, i1, j0, j1 = 0, 0, 0, 0
	if L.repeatX then
		i0 = math.floor((vx - ox) / w)
		i1 = math.ceil((vx + vw - ox) / w) - 1
	end
	if L.repeatY then
		j0 = math.floor((vy - oy) / h)
		j1 = math.ceil((vy + vh - oy) / h) - 1
	end
	local pool = L._pool
	local n = 0
	for j = j0, j1 do
		local y = oy + j * h
		for i = i0, i1 do
			local x = ox + i * w
			if x < vx + vw and x + w > vx and y < vy + vh and y + h > vy then
				n += 1
				local item = pool[n]
				if item == nil then
					item = { "image", 0, 0, 0, 0, "" }
					pool[n] = item
				end
				item[2] = x
				item[3] = y
				item[4] = w
				item[5] = h
				item[6] = L.image
				table.insert(out, item)
			end
		end
	end
end

-- The world rect a scene shows: the camera's view when there is one, else the screen at (0, 0).
local function sceneView(scene: any): (number, number, number, number)
	local cam = scene.camera
	if cam ~= nil and type(cam.view) == "function" then
		return (cam :: any):view()
	end
	local size = scene.game.size
	return 0, 0, size[1], size[2]
end

----------------------------------------------------------------------------------------------------
-- Map methods

local function tileLayer(self: any, name: string, fn: string): any
	local L = self._byName[name]
	if L == nil or L.type ~= "tiles" then
		local names = {}
		for _, t in self._tileLayers do
			table.insert(names, t.name)
		end
		error(`map:{fn}: "{tostring(name)}" is not a tile layer of map "{self.name}" (tile layers: {table.concat(names, ", ")})`, 3)
	end
	return L
end

local function cellIndex(self: any, tx: number, ty: number, fn: string): number
	if tx < 0 or ty < 0 or tx >= self.cols or ty >= self.rows or tx % 1 ~= 0 or ty % 1 ~= 0 then
		error(`map:{fn}: tile ({tx}, {ty}) is outside map "{self.name}" ({self.cols}x{self.rows} tiles)`, 3)
	end
	return ty * self.cols + tx + 1
end

-- A layer by name (tile, object or image layer; the first of that name), or nil.
function MapMethods.layer(self: any, name: string): any
	return self._byName[name]
end

-- The tile in a cell of a tile layer: id (1-based within its tileset, 0 = empty), tileset index, flip bits.
-- Cells outside the map are empty.
function MapMethods.tileAt(self: any, layer: string, tx: number, ty: number): (number, number, number)
	local L = tileLayer(self, layer, "tileAt")
	if tx < 0 or ty < 0 or tx >= self.cols or ty >= self.rows then
		return 0, 0, 0
	end
	local c = ty * self.cols + tx + 1
	return L._ids[c], L._sets[c], L._flips[c]
end

-- Sets a cell of a tile layer. `tileset` defaults to the cell's current tileset, else the layer's;
-- `flips` to 0. On a collision layer the cell's solid flag follows the tiles. Invalidates the draw cache.
function MapMethods.setTile(self: any, layer: string, tx: number, ty: number, id: number, tileset: number?, flips: number?)
	local L = tileLayer(self, layer, "setTile")
	local c = cellIndex(self, tx, ty, "setTile")
	if type(id) ~= "number" or id < 0 or id % 1 ~= 0 then
		error(`map:setTile: tile id must be a whole number >= 0, got {tostring(id)}`, 2)
	end
	local set = 0
	if id ~= 0 then
		set = tileset or (if L._sets[c] ~= 0 then L._sets[c] elseif L._default ~= 0 then L._default else 1)
		local ts = self._tilesets[set]
		if ts == nil then
			error(`map:setTile: map "{self.name}" has no tileset {set} (it has {#self._tilesets})`, 2)
		end
		if id > ts.count then
			error(`map:setTile: tileset "{ts.name}" has tiles 1..{ts.count}, got {id}`, 2)
		end
		useTileset(L, ts)
		if L._default == 0 then
			L._default = set
		end
	end
	L._ids[c] = id
	L._sets[c] = set
	L._flips[c] = if id == 0 then 0 else bit32.band(flips or 0, 7)
	L._edited[c] = true
	L._dirty = true
	if L.collide then
		recomputeSolid(self, c)
	end
end

-- Whether a tile is solid (outside the map: grid.solidOutside).
function MapMethods.solidAt(self: any, tx: number, ty: number): boolean
	return gridSolidAt(self.grid, tx, ty)
end

-- Overrides a cell's solid flag.
function MapMethods.setSolid(self: any, tx: number, ty: number, solid: boolean)
	local c = cellIndex(self, tx, ty, "setSolid")
	self._solid[c] = if solid then 1 else 0
	self._solidEdited[c] = true
end

-- The tile containing world point (wx, wy).
function MapMethods.toTile(self: any, wx: number, wy: number): (number, number)
	return math.floor(wx / self.tileWidth), math.floor(wy / self.tileHeight)
end

-- The world position of a tile's top-left corner.
function MapMethods.toWorld(self: any, tx: number, ty: number): (number, number)
	return tx * self.tileWidth, ty * self.tileHeight
end

-- Objects of every object layer in map order; with `kind`, those whose type (Tiled class) or name is
-- `kind`; with `layer`, only that object layer's.
function MapMethods.objects(self: any, kind: string?, layer: string?): { any }
	local out = {}
	for _, L in self._layers do
		if L.type == "objects" and (layer == nil or L.name == layer) then
			for _, obj in L.objects do
				if kind == nil or obj.type == kind or obj.name == kind then
					table.insert(out, obj)
				end
			end
		end
	end
	return out
end

-- The first object named `name`, or nil.
function MapMethods.object(self: any, name: string): any
	for _, L in self._layers do
		if L.type == "objects" then
			for _, obj in L.objects do
				if obj.name == name then
					return obj
				end
			end
		end
	end
	return nil
end

-- An object's centre in world px (rect, ellipse, text: box centre; tile objects: anchored bottom-left;
-- points, polygons, polylines: their position). Rotation is ignored.
function MapMethods.center(_self: any, obj: any): (number, number)
	local w, h = obj.width or 0, obj.height or 0
	if obj.shape == "tile" then
		return obj.x + w / 2, obj.y - h / 2
	end
	return obj.x + w / 2, obj.y + h / 2
end

-- Spawns entities from objects. `spec` is a function(scene, obj) called for every object, or a table
-- from object type (Tiled class; else the object's name) to a function(scene, obj) or an entity kind
-- string (spawned at the object's centre with its name and its custom properties as fields).
-- Returns the spawned entities (non-nil function results).
function MapMethods.spawnObjects(self: any, spec: any): { any }
	local scene = self._scene
	local out = {}
	for _, obj in self:objects() do
		local how: any = spec
		if type(spec) == "table" then
			how = if obj.type ~= nil and obj.type ~= "" and spec[obj.type] ~= nil then spec[obj.type] else spec[obj.name]
		end
		local e: any = nil
		if type(how) == "function" then
			e = (how :: any)(scene, obj)
		elseif type(how) == "string" then
			local fields: { [string]: any } = {}
			for k, v in obj.properties or {} do
				fields[k] = v
			end
			fields.x, fields.y = self:center(obj)
			if obj.name ~= nil and obj.name ~= "" then
				fields.name = obj.name
			end
			e = scene:spawn(how, fields)
		elseif how ~= nil then
			error(`map:spawnObjects: spawn for "{obj.type}" must be a function or an entity kind, got {type(how)}`, 2)
		end
		if e ~= nil then
			table.insert(out, e)
		end
	end
	return out
end

-- Draws the visible tile and image layers into `layers` ({ [frameLayer] = items }, appended) for the
-- world rect (vx, vy, vw, vh). The scene's draw hook calls this with the camera view each frame.
function MapMethods.draw(self: any, layers: { [string]: { any } }, vx: number, vy: number, vw: number, vh: number)
	local scene = self._scene
	local ms = scene.ticks * 1000 / scene.game.rate
	for _, L in self._layers do
		local target = L.target
		if target ~= nil and L.visible then
			local out = layers[target]
			if out ~= nil then
				local lx, ly = vx, vy
				-- A parallax layer scrolls by factor × the camera; see the view it shows.
				if L.parallaxX ~= 1 then
					lx = vx + (vx + vw / 2) * (L.parallaxX - 1)
				end
				if L.parallaxY ~= 1 then
					ly = vy + (vy + vh / 2) * (L.parallaxY - 1)
				end
				if L.type == "tiles" then
					drawTiles(self, L, out, lx, ly, vw, vh, ms)
				else
					drawImage(L, out, lx, ly, vw, vh)
				end
			end
		end
	end
end

-- Tile and solid changes against the source data, as plain data (what snapshots store).
function MapMethods.edits(self: any): { [string]: any }
	local cols = self.cols
	local tiles = {}
	for _, L in self._tileLayers do
		local keys: { number } = {}
		for c in L._edited do
			table.insert(keys, c)
		end
		table.sort(keys)
		local ids, sets, flips = L._ids, L._sets, L._flips
		local sIds, sSets, sFlips = L._srcIds, L._srcSets, L._srcFlips
		for _, c in keys do
			if ids[c] ~= sIds[c] or sets[c] ~= sSets[c] or flips[c] ~= sFlips[c] then
				table.insert(tiles, {
					layer = L.name,
					x = (c - 1) % cols,
					y = (c - 1) // cols,
					id = ids[c],
					tileset = sets[c],
					flips = flips[c],
				})
			end
		end
	end
	local solid = {}
	local keys: { number } = {}
	for c in self._solidEdited do
		table.insert(keys, c)
	end
	table.sort(keys)
	for _, c in keys do
		local now = self._solid[c]
		if now ~= (self._srcSolid[c] or 0) then
			table.insert(solid, { x = (c - 1) % cols, y = (c - 1) // cols, solid = now == 1 })
		end
	end
	return { tiles = tiles, solid = solid }
end

-- Resets every edit, then applies `edits` (from map:edits() or a snapshot's entry).
function MapMethods.restore(self: any, edits: any)
	for _, L in self._tileLayers do
		for c in L._edited do
			L._ids[c] = L._srcIds[c]
			L._sets[c] = L._srcSets[c]
			L._flips[c] = L._srcFlips[c]
		end
		table.clear(L._edited)
		L._dirty = true
	end
	for _, e in edits.tiles or {} do
		self:setTile(e.layer, e.x, e.y, e.id, if e.id ~= 0 then e.tileset else nil, e.flips)
	end
	for c in self._solidEdited do
		self._solid[c] = self._srcSolid[c] or 0
	end
	table.clear(self._solidEdited)
	for _, e in edits.solid or {} do
		self:setSolid(e.x, e.y, e.solid)
	end
end

local function removeValue(list: { any }, v: any)
	local i = table.find(list, v)
	if i then
		table.remove(list, i)
	end
end

-- Takes the map out of its scene: no more drawing, collision or snapshot entry.
function MapMethods.remove(self: any)
	local scene = self._scene
	removeValue(scene._tilemaps, self)
	removeValue(scene.grids, self.grid)
end

----------------------------------------------------------------------------------------------------
-- Loading

local function load(scene: any, data: any, opts: any, asset: string?): any
	if type(data) ~= "table" or data.format ~= "plunge-tilemap" then
		error(`scene:tilemap: "{asset or "?"}" is not a plunge-tilemap (format = {tostring(type(data) == "table" and data.format)}); convert it with tools/tmx2json.py`, 0)
	end
	if data.version ~= 1 then
		error(`scene:tilemap: "{asset or data.name}" is plunge-tilemap version {tostring(data.version)}; this engine reads version 1`, 0)
	end
	local cols, rows = data.width, data.height
	local tw, th = data.tileWidth, data.tileHeight
	local cells = cols * rows
	local map: any = {}
	for k, fn in MapMethods do
		map[k] = fn
	end
	map.name = opts.name or data.name or asset or "map"
	map.asset = asset
	map.cols, map.rows = cols, rows
	map.tileWidth, map.tileHeight = tw, th
	map.width, map.height = cols * tw, rows * th
	map.properties = data.properties or {}
	map.background = data.background
	map.origin = data.origin
	map._scene = scene
	map._rebuilds = 0
	map._tilesets = {}
	for i, src in data.tilesets or {} do
		map._tilesets[i] = prepTileset(src, i)
	end

	-- Layers: tile layer parts with the same id (one per tileset) merge into one layer.
	local layers: { any } = {}
	local tileLayers: { any } = {}
	local byName: { [string]: any } = {}
	local srcLayers = data.layers or {}
	local i = 1
	while i <= #srcLayers do
		local src = srcLayers[i]
		local L: any
		if src.type == "tiles" then
			L = newTileLayer(src, cells)
			while i <= #srcLayers and srcLayers[i].type == "tiles" and srcLayers[i].id == src.id do
				mergePart(map, L, srcLayers[i], cells)
				i += 1
			end
			L._srcIds = table.clone(L._ids)
			L._srcSets = table.clone(L._sets)
			L._srcFlips = table.clone(L._flips)
			table.insert(tileLayers, L)
		else
			L = newLayer(src)
			if src.type == "objects" then
				L.objects = src.objects or {}
			elseif src.type == "image" then
				L.image = src.image or ""
				L.imageWidth = src.imageWidth or 0
				L.imageHeight = src.imageHeight or 0
				L.repeatX = src.repeatX == true
				L.repeatY = src.repeatY == true
				L._pool = {}
			end
			i += 1
		end
		table.insert(layers, L)
		if byName[L.name] == nil then
			byName[L.name] = L
		end
	end
	map._layers = layers
	map._tileLayers = tileLayers
	map._byName = byName

	-- Draw targets.
	local mapping = opts.layers
	if mapping ~= nil then
		for name in mapping do
			if byName[name] == nil then
				error(`tilemap "{map.name}": opts.layers names "{tostring(name)}", which is not a layer of the map`, 0)
			end
		end
	end
	local names: { string } = scene.layers or scene.game.layers
	for _, L in layers do
		if L.type ~= "objects" then
			L.target = targetFor(map.name, L.name, mapping, names)
		end
	end

	-- Collision layers (whose tiles decide solid flags when setTile changes them): opts.collide (names),
	-- else the converter's default rule (layers whose collision property is true, else every tile layer
	-- whose collision property is not false).
	if opts.collide ~= nil then
		for _, L in tileLayers do
			L.collide = table.find(opts.collide, L.name) ~= nil
		end
	else
		local marked = false
		for _, L in tileLayers do
			if collideProperty(L.properties) == true then
				marked = true
			end
		end
		for _, L in tileLayers do
			local p = collideProperty(L.properties)
			L.collide = if marked then p == true else p ~= false
		end
	end

	-- Collision grid.
	local srcSolid = data.solid or {}
	local solid = table.create(cells, 0)
	for c = 1, math.min(#srcSolid, cells) do
		solid[c] = if srcSolid[c] ~= 0 then 1 else 0
	end
	map._srcSolid = srcSolid
	map._solid = solid
	map._solidEdited = {} :: { [number]: boolean }
	map.grid = {
		tileWidth = tw,
		tileHeight = th,
		width = cols,
		height = rows,
		x = 0,
		y = 0,
		solidOutside = opts.solidOutside ~= false,
		_solid = solid,
		solidAt = gridSolidAt,
	}

	-- Tiled parallax goes to the camera, per frame layer (give parallax layers their own frame layer).
	local cam = scene.camera
	if opts.parallax ~= false and cam ~= nil and type(cam.parallax) == "function" then
		for _, L in layers do
			if L.target ~= nil and (L.parallaxX ~= 1 or L.parallaxY ~= 1) then
				(cam :: any):parallax(L.target, L.parallaxX, L.parallaxY)
			end
		end
	end
	return map
end

local SceneMethods = {}

-- Loads a map (an asset name for game.assets:get("map", name), or the map table itself) into the scene.
-- opts: layers ({ [mapLayer] = frameLayer | false }), solidOutside (default true), collide ({ layer names }),
-- spawn (as map:spawnObjects), parallax (default true), name.
function SceneMethods.tilemap(self: any, source: any, opts: { [string]: any }?): any
	local o: { [string]: any } = opts or {}
	if self._tilemaps == nil then
		error("scene:tilemap must be called on an entered scene (self inside enter/step), not the definition", 2)
	end
	local data: any
	local asset: string? = nil
	if type(source) == "string" then
		local assets = self.game.assets
		if type(assets) ~= "table" or type(assets.get) ~= "function" then
			error(`scene:tilemap("{source}") needs the assets feature (game.assets:get); or pass the map table itself`, 2)
		end
		data = assets:get("map", source)
		asset = source
	elseif type(source) == "table" then
		data = source
	else
		error(`scene:tilemap needs a map name or a map table, got {type(source)}`, 2)
	end
	local map = load(self, data, o, asset)
	-- The plain-data options, kept for snapshots so game:restore can load the map the same way.
	map._opts = { layers = o.layers, solidOutside = o.solidOutside, collide = o.collide, parallax = o.parallax, name = o.name }
	table.insert(self._tilemaps, map)
	table.insert(self.grids, map.grid)
	if o.spawn ~= nil then
		map:spawnObjects(o.spawn)
	end
	return map
end

----------------------------------------------------------------------------------------------------
-- Restore

-- Whether `v` is a plain copy of a Map (what game:restore puts back into a scene field).
local function isMapCopy(v: any): boolean
	if type(v) ~= "table" then
		return false
	end
	local m: any = v
	return m._entity == nil
		and type(m.setTile) ~= "function"
		and type(m.name) == "string"
		and m.cols ~= nil
		and m.tileWidth ~= nil
		and type(m.grid) == "table"
end

-- Scene fields that held a map come back as plain copies: point them at the live maps (by name, in order).
local function relinkFields(inst: any)
	local used: { [any]: boolean } = {}
	for k, v in inst do
		if type(k) == "string" and isMapCopy(v) then
			for _, m in inst._tilemaps do
				if not used[m] and m.name == v.name then
					used[m] = true
					inst[k] = m
					break
				end
			end
		end
	end
end

-- Loads the maps of a snapshot (snapshot.features.tilemap) into the restored scene stack.
local function restoreMaps(game: any, data: any)
	if type(data) ~= "table" then
		return
	end
	local entries: any = data.maps
	if type(entries) ~= "table" then
		return
	end
	local stack = game._stack
	local assets: any = game.assets
	local touched: { any } = {}
	for _, item in entries do
		local entry: any = item
		local inst = stack[entry.stack]
		if inst ~= nil and inst._tilemaps ~= nil then
			local source: any = entry.asset or entry.name
			if
				type(source) ~= "string"
				or type(assets) ~= "table"
				or type(assets.has) ~= "function"
				or not (assets :: any):has("map", source)
			then
				error(
					`game:restore: map "{tostring(entry.name)}" was not loaded by an asset name; add it with game.assets:add("map", name, data) and load it by name to restore it`,
					0
				)
			end
			local opts: any = if type(entry.opts) == "table" then entry.opts else {}
			local map = load(inst, assets:get("map", source), opts, entry.asset)
			map._opts = opts
			table.insert(inst._tilemaps, map)
			table.insert(inst.grids, map.grid)
			map:restore(entry)
			if not table.find(touched, inst) then
				table.insert(touched, inst)
			end
		end
	end
	for _, inst in touched do
		relinkFields(inst)
	end
end

----------------------------------------------------------------------------------------------------
-- Feature

registry.feature({
	name = "tilemap",
	order = 40,
	game = function(_game: any): any
		return { before = {} :: { [any]: number }, scratch = {} :: { any } }
	end,
	scene = function(scene: any, _state: any)
		scene._tilemaps = {}
		if scene.grids == nil then
			scene.grids = {}
		end
	end,
	draw = function(scene: any, layers: { [string]: { any } }, state: any)
		local maps = scene._tilemaps
		if maps == nil or #maps == 0 then
			return
		end
		-- Tiles go beneath what the layer already holds: note each target's length, draw, then rotate.
		local before = state.before
		for _, map in maps do
			for _, L in map._layers do
				local target = L.target
				if target ~= nil then
					local out = layers[target]
					if out ~= nil and before[out] == nil then
						before[out] = #out
					end
				end
			end
		end
		local vx, vy, vw, vh = sceneView(scene)
		for _, map in maps do
			map:draw(layers, vx, vy, vw, vh)
		end
		local scratch = state.scratch
		for out, n0 in before do
			local n = #out
			if n0 > 0 and n > n0 then
				table.move(out, 1, n0, 1, scratch)
				table.move(out, n0 + 1, n, 1, out)
				table.move(scratch, 1, n0, n - n0 + 1, out)
			end
		end
		table.clear(before)
	end,
	-- Every scene on the stack (bottom first), each map in load order.
	snapshot = function(game: any, _state: any): any
		local maps = {}
		for i, inst in game._stack do
			local list = inst._tilemaps
			if list ~= nil then
				for _, map in list do
					local e = map:edits()
					table.insert(maps, {
						scene = inst.name,
						stack = i,
						name = map.name,
						asset = map.asset,
						opts = map._opts,
						tiles = e.tiles,
						solid = e.solid,
					})
				end
			end
		end
		return { maps = maps }
	end,
	-- Maps belong to scene instances, so game:restart (which discards the scenes) needs no hook.
	restore = function(game: any, data: any, _state: any)
		restoreMaps(game, data)
	end,
	methods = { scene = SceneMethods },
})

return {}
