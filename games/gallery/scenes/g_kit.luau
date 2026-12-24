--!strict
-- Gallery kit: what every page shares. A page is one feature: a module in games/gallery/scenes/ that
-- returns a Page (below). gallery.luau lists the pages; the menu opens a page by its key, which follows
-- the feature's number in longshot/brief.md (1-9, then a = 10 … p = 25), so keys never move when pages
-- are added. See docs/engine/gallery.md.
local plunge = require("../../../engine/src/plunge")

export type Page = {
	feature: number, -- the feature's number in the brief (1..25)
	title: string, -- shown in the menu and as the page's caption
	scene: string, -- the scene the menu opens (unique stem-like name, e.g. "g_loop")
	scenes: { string }?, -- every scene of the page that gets the caption (default { scene })
	hint: string?, -- the page's keys, shown bottom-left
	machines: { [string]: any }?, -- animation state machines for the game config, by entity kind
	define: (game: plunge.Game) -> (), -- defines the page's scenes on a game
}

local kit = {}

-- Actions shared by every page. Menu keys are read raw (input:keyPressed) and are never actions.
kit.ACTIONS = {
	left = { "ArrowLeft" },
	right = { "ArrowRight" },
	up = { "ArrowUp" },
	down = { "ArrowDown" },
	ok = { "Enter" },
	action = { " " },
	fire = { "pointer:primary", "x" },
	pause = { "p" },
	zoom = { "z" },
	detach = { "d" },
	objects = { "o" },
	carts = { "c" },
	solid = { "s" },
}

-- Layers of every gallery scene: bg and fg scroll with the camera, ui stays on screen.
kit.LAYERS = { "bg", "world", "fg", "ui" }

-- Colours shared by the pages.
kit.INK = "#1a1424"
kit.PANEL = "#2a2238"
kit.LINE = "#5a4a6a"
kit.GOLD = "#e8b04a"
kit.RED = "#e04040"
kit.GREEN = "#5ab060"
kit.BLUE = "#4a90e0"
kit.WHITE = "#f4ecf8"

-- HUD placements (tables reused every frame; hud:text copies their fields).
type Opts = { [string]: any }
local TOP_RIGHT: Opts = { at = "top-right" }
local TOP_LEFT: Opts = { at = "top-left" }
local BOTTOM_LEFT: Opts = { at = "bottom-left", class = "g-hint" }
local BOTTOM_RIGHT: Opts = { at = "bottom-right", class = "g-hint" }
local CENTER: Opts = { at = "center" }
local CAPTION: Opts = { at = "top-left", class = "g-cap" }
kit.TOP_RIGHT = TOP_RIGHT
kit.TOP_LEFT = TOP_LEFT
kit.BOTTOM_LEFT = BOTTOM_LEFT
kit.BOTTOM_RIGHT = BOTTOM_RIGHT
kit.CENTER = CENTER

-- The menu key of feature n: "1".."9", then "a" (10) … "p" (25).
function kit.key(n: number): string
	if n <= 9 then
		return tostring(n)
	end
	return string.char(string.byte("a") + n - 10)
end

-- The caption of a page: "#12 Tweens and timers".
function kit.caption(page: Page): string
	return `#{page.feature} {page.title}`
end

-- Rounds to the nearest whole number (halves up), for HUD values.
function kit.round(x: number): number
	return math.floor(x + 0.5)
end

-- "yes" / "no" for HUD values.
function kit.yes(v: any): string
	return if v then "yes" else "no"
end

-- A `restored` function for scenes whose state is more than plain data (closures, menus, inner games,
-- tween callbacks): after game:restore (a hot reload; the Tern test harness also reloads a fresh package
-- once) the scene starts over instead of running with pieces missing. Scenes whose state is plain data
-- (and maps loaded by asset name) need no `restored` at all.
function kit.reenter(self: plunge.Scene, _state: any)
	self.game:go(self.name, self.params)
end

-- Adds the caption, the page's hint and the way back to every scene of the page (wraps each scene's hud).
function kit.decorate(game: plunge.Game, page: Page)
	local caption = kit.caption(page)
	local hint = page.hint
	for _, name in page.scenes or { page.scene } do
		local def = game:scene(name)
		local inner: any = def.hud
		def.hud = function(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-caption", caption, CAPTION)
			if hint ~= nil then
				hud:text("g-hint", hint, kit.BOTTOM_LEFT)
			end
			hud:text("g-back", "Esc menu", kit.BOTTOM_RIGHT)
			if inner ~= nil then
				(inner :: any)(self, hud)
			end
		end
	end
end

-- Keys that act the moment they arrive, between steps (so also while the game is paused, when no step
-- runs and actions see nothing): Escape goes back to the menu from any page (resuming first), and the
-- top scene's `onKeyNow(self, key) -> boolean` field, if any, gets every other key press (repeats of a
-- held key left out); returning true swallows the key. Pages use it for pause/single-step and for
-- game:restore, which must run between steps.
function kit.hookKeys(game: plunge.Game)
	local rawInput = game.input
	local held: { [string]: boolean } = {}
	game.input = function(self: plunge.Game, ev: { [string]: any })
		local k = ev.key
		if ev.type == "keyup" and type(k) == "string" then
			held[if #k == 1 then string.lower(k) else k] = nil
		elseif ev.type == "blur" then
			table.clear(held)
		elseif ev.type == "keydown" and type(k) == "string" then
			local key: string = if #k == 1 then string.lower(k) else k
			local cur = self:current()
			if key == "Escape" then
				if cur ~= nil and cur.name ~= "menu" then
					if self.paused then
						self:resume()
					end
					self:go("menu")
				end
			else
				local repeated = held[key] == true
				held[key] = true
				local hook = if cur ~= nil and not repeated then cur.onKeyNow else nil
				if type(hook) == "function" and (hook :: any)(cur, key) then
					return
				end
			end
		end
		rawInput(self, ev)
	end
end

-- Keeps the last `n` helper output lines ({kind = "helper"} messages from the host half) in the game
-- service `helperlog` (`self.helperlog.lines`, oldest first, and `count`).
function kit.hookHelper(game: plunge.Game, n: number)
	local log = { lines = {} :: { string }, count = 0 }
	game:service("helperlog", log)
	local rawReceive = game.receive
	game.receive = function(self: plunge.Game, msg: { [string]: any })
		if msg.kind == "helper" and type(msg.line) == "string" then
			table.insert(log.lines, msg.line)
			if #log.lines > n then
				table.remove(log.lines, 1)
			end
			log.count += 1
		end
		rawReceive(self, msg)
	end
end

-- A walled room as a plunge-tilemap table (docs/engine/tilemap-format.md) over the dungeon sheet:
-- `cols` x `rows` 16 px cells, walls (solid, id 41) around the edge and on each { x, y } of `cells`,
-- floor (id 49) elsewhere. One tile layer named "Arena". Add it as a map asset (game.assets:add) and load
-- it by name, so the tilemap feature can load it again after a hot reload.
function kit.arena(name: string, cols: number, rows: number, cells: { { number } }): { [string]: any }
	local FLOOR, WALL = 49, 41
	local data = table.create(cols * rows, FLOOR)
	local solid = table.create(cols * rows, 0)
	local function wall(x: number, y: number)
		data[y * cols + x + 1] = WALL
		solid[y * cols + x + 1] = 1
	end
	for x = 0, cols - 1 do
		wall(x, 0)
		wall(x, rows - 1)
	end
	for y = 0, rows - 1 do
		wall(0, y)
		wall(cols - 1, y)
	end
	for _, c in cells do
		wall(c[1], c[2])
	end
	return {
		format = "plunge-tilemap",
		version = 1,
		name = name,
		width = cols,
		height = rows,
		tileWidth = 16,
		tileHeight = 16,
		properties = {},
		tilesets = {
			{
				name = "dungeon",
				image = "dungeon",
				imageWidth = 203,
				imageHeight = 186,
				tileWidth = 16,
				tileHeight = 16,
				spacing = 1,
				margin = 0,
				columns = 12,
				count = 132,
				offsetX = 0,
				offsetY = 0,
				properties = {},
				tiles = {},
				solid = { WALL },
			},
		},
		layers = {
			{
				type = "tiles",
				id = 1,
				name = "Arena",
				visible = true,
				opacity = 1,
				parallaxX = 1,
				parallaxY = 1,
				properties = {},
				offsetX = 0,
				offsetY = 0,
				tileset = 1,
				data = data,
			},
		},
		solid = solid,
	}
end

-- An entity draw function that appends a fixed list of canvas items (built once, reused every frame).
function kit.drawItems(list: { any }): (any, { any }) -> ()
	return function(_e: any, items: { any })
		for _, item in list do
			table.insert(items, item)
		end
	end
end

return kit
