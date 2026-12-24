--!strict
-- Feature 9, tilemaps: the Tiny Dungeon sample map (Tiled .tmx, converted at build time with the wall
-- ids marked solid; game.json "assets.maps.sample") with its three layers: Dungeon (floors and walls,
-- the collision layer), Objects (props and characters) and Carts. O and C show/hide the Objects and Carts
-- layers, S overlays the solid cells, the arrows pan the camera. The HUD reads the map: size, layers,
-- solid cell count, two probe cells through map:tileAt/solidAt, and the cell under the pointer.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local PAN_SPEED = 120
local LAYER_NAMES = { "Dungeon", "Objects", "Carts" }
local MAP_OPTS = { layers = { Dungeon = "bg", Objects = "bg", Carts = "bg" }, collide = { "Dungeon" } }
local PROBES = { { 13, 9 }, { 6, 10 } } -- a wall cell and a floor cell

local function cellText(map: any, tx: number, ty: number): string
	local id = map:tileAt("Dungeon", tx, ty)
	return `cell {tx},{ty} id={id} solid={kit.yes(map:solidAt(tx, ty))}`
end

-- Loads the map into the scene (self.map) and counts its solid cells (self.solid).
local function loadMap(self: any)
	local map = self:tilemap("sample", MAP_OPTS)
	self.map = map
	local solid = 0
	for ty = 0, map.rows - 1 do
		for tx = 0, map.cols - 1 do
			if map:solidAt(tx, ty) then
				solid += 1
			end
		end
	end
	self.solid = solid
end

-- The solid overlay's draw function: one translucent rect per solid cell, built once.
local function overlayDraw(map: any): (any, { any }) -> ()
	local overlay: { any } = {}
	for ty = 0, map.rows - 1 do
		for tx = 0, map.cols - 1 do
			if map:solidAt(tx, ty) then
				local x, y = map:toWorld(tx, ty)
				table.insert(overlay, { "rect", x + 1, y + 1, map.tileWidth - 2, map.tileHeight - 2, fill = "#ff303060" })
			end
		end
	end
	return kit.drawItems(overlay)
end

local page: kit.Page = {
	feature = 9,
	title = "Tilemaps",
	scene = "g_tilemap",
	hint = "O objects  C carts  S solid  arrows pan",
	define = function(game: plunge.Game)
		local s = game:scene("g_tilemap")
		s.clear = "#472d3c"

		function s.enter(self: plunge.Scene)
			self.showObjects = true
			self.showCarts = true
			loadMap(self)
			self.camera:clampTo(0, 0, self.map.width, self.map.height)
			self.overlay = self:spawn("overlay", { layer = "fg", visible = false, draw = overlayDraw(self.map) })
			local names = {}
			for _, name in LAYER_NAMES do
				if self.map:layer(name) ~= nil then
					table.insert(names, name)
				end
			end
			self.layerNames = table.concat(names, ",")
			self.probes = {}
			for _, p in PROBES do
				table.insert(self.probes, cellText(self.map, p[1], p[2]))
			end
		end

		-- After a hot reload the map, the shown layers, the overlay switch and the camera are back; the
		-- overlay's draw function (not plain data) is made again.
		function s.restored(self: plunge.Scene, _state: any)
			self.overlay.draw = overlayDraw(self.map)
		end

		function s.step(self: plunge.Scene, dt: number)
			local input = self.input
			local map = self.map
			if input:pressed("objects") then
				self.showObjects = not self.showObjects
			end
			if input:pressed("carts") then
				self.showCarts = not self.showCarts
			end
			map:layer("Objects").visible = self.showObjects
			map:layer("Carts").visible = self.showCarts
			if input:pressed("solid") then
				self.overlay.visible = not self.overlay.visible
			end
			local dx: number = input:axis("left", "right")
			local dy: number = input:axis("up", "down")
			if dx ~= 0 or dy ~= 0 then
				local cam = self.camera
				cam:moveTo(cam.x + dx * PAN_SPEED * dt, cam.y + dy * PAN_SPEED * dt)
			end
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local map = self.map
			hud:text("g-tm-size", `map={map.cols}x{map.rows} solid={self.solid}`, kit.TOP_RIGHT)
			hud:text("g-tm-layers", `layers={self.layerNames}`, kit.TOP_RIGHT)
			for i, text in self.probes do
				hud:text(`g-tm-probe{i}`, text, kit.TOP_RIGHT)
			end
			local objects = if self.showObjects then "on" else "off"
			local carts = if self.showCarts then "on" else "off"
			local overlay = if self.overlay.visible then "on" else "off"
			hud:text("g-tm-shown", `objects={objects} carts={carts} solid={overlay}`, kit.TOP_RIGHT)
			local wx, wy = self:pointerWorld()
			local tx, ty = map:toTile(wx, wy)
			hud:text("g-tm-pointer", `pointer {cellText(map, tx, ty)}`, kit.TOP_RIGHT)
		end
	end,
}

return page
