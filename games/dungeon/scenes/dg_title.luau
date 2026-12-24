--!strict
-- Title: a "mode 7" flyover (feature 23, perspective planes) low over the Crypt's floor plan, rendered to
-- one texture (assets/dg_floor.png), with billboard torches and a few monsters standing on it. The menu
-- (Start, Settings) sits over it; the best run so far shows at the bottom.
local plunge = require("../../../engine/src/plunge")
local common = require("./dg_common")

local M = {}

local FLOOR_OPTS = {
	image = "dg_floor",
	layer = "floor",
	horizon = 46,
	height = 56,
	near = 48, -- billboards closer than this are culled (they would fill the screen)
	fov = 1.2,
	bands = 64,
	far = 900,
	fill = "#2a1b26",
	sky = "#0b0810",
}

local MENU_ITEMS = {
	{ id = "start", text = "Start" },
	{ id = "settings", text = "Settings" },
}

local LOGO = { at = "top", y = 10, class = "dg-logo" }
local SUB = { at = "top", y = 12, class = "dg-sub" }
local BEST = { at = "bottom", y = -2 }
local KEYS = { at = "bottom", y = -2, class = "dg-dim" }

-- The flyover path: a slow orbit around the middle of the 640x384 texture, looking in across the
-- crypt (a little ahead of the centre, so the view drifts as it turns).
local function fly(self: any)
	local plane = self._floor
	if plane == nil then
		return
	end
	local a = self.t * 0.07
	local x, y = 320 + 230 * math.cos(a), 192 + 150 * math.sin(a)
	local lx, ly = 320 + 60 * math.cos(a + 1.2), 192 + 40 * math.sin(a + 1.2)
	plane:view(x, y, math.atan2(lx - x, -(ly - y)))
end

local function makeFloor(self: any)
	self._floor = self.planes:floor(FLOOR_OPTS)
	fly(self)
end

local function makeMenu(self: any, saved: any)
	self.main = common.menu(self, "main", { items = MENU_ITEMS, at = "center" }, saved)
end

-- A torch on the floor plan: pole, flame and core as three rect billboards at rising elevations.
local function spawnTorch(self: any, x: number, y: number)
	self:spawn("pole", { x = x, y = y, layer = "bill", billboard = true, elevation = 5, rect = { w = 2, h = 10, fill = "#5a3b2b" } })
	self:spawn("flame", { x = x, y = y, layer = "bill", billboard = true, elevation = 12, rect = { w = 5, h = 6, fill = "#ff8c2a" } })
	self:spawn("core", { x = x, y = y, layer = "bill", billboard = true, elevation = 12, rect = { w = 3, h = 3, fill = "#ffe48a" } })
end

-- The monsters of the Crypt, standing on their spawn points (feet on the floor: anchor at the bottom).
local CAST: { [string]: string } = { slime = "slime", spider = "spider", bat = "bat", ghost = "ghost" }

function M.define(game: plunge.Game, _session: common.Session)
	local title = game:scene("title")
	title.layers = { "floor", "bill" }
	title.clear = "#0b0810"

	function title.enter(self: plunge.Scene)
		self.t = 0
		makeFloor(self)
		makeMenu(self, nil)
		local data: any = self.assets:get("map", "dg_room2")
		for _, layer in data.layers do
			if layer.type == "objects" then
				for _, obj in layer.objects do
					if obj.type == "torch" then
						spawnTorch(self, obj.x, obj.y + 12)
					elseif CAST[obj.type] ~= nil then
						self:spawn("monster", {
							x = obj.x,
							y = obj.y + 6,
							layer = "bill",
							billboard = true,
							elevation = if obj.type == "bat" then 10 else 0,
							sprite = { atlas = "dgn", anim = CAST[obj.type], ox = 8, oy = 16 },
						})
					end
				end
			end
		end
		self.audio:music("music_title", { fade = 1 })
	end

	-- After a hot reload: the plane and the menu hold functions, so they are made again.
	function title.restored(self: plunge.Scene, state: any)
		makeFloor(self)
		makeMenu(self, state.main)
	end

	function title.step(self: plunge.Scene, dt: number)
		self.t += dt
		fly(self)
		-- torch flames flicker by alternating size and colour (plain fields: replays and reloads keep them)
		local beat = self.ticks // 5
		for _, f in self:each("flame") do
			local hi = (beat + f.id) % 3 ~= 0
			f.rect.h = if hi then 7 else 5
			f.rect.fill = if hi then "#ff9a36" else "#ff7424"
		end
		local m = self.main
		common.menuSounds(self, m, "sel")
		for _, id in m:chosen() do
			self.audio:play("menu_ok")
			if id == "start" then
				if self.save:ready() then
					self.save.runs += 1
				end
				self.game:go("level", { room = 1, fade = 0.6 })
			elseif id == "settings" then
				m:hide() -- one menu at a time: it comes back when settings pops (resume)
				self.game:push("settings")
			end
		end
	end

	function title.resume(self: plunge.Scene)
		self.main:show()
	end

	function title.hud(self: plunge.Scene, hud: plunge.Hud)
		hud:text("logo", "PLUNGE DUNGEON", LOGO)
		hud:text("tagline", "three rooms · one way out", SUB)
		local save = self.save
		local best = if save.bestTicks > 0
			then `Best {common.formatTime(save.bestTicks, self.game.rate)}  ·  coins {save.bestCoins}/{common.TOTAL_COINS}`
			else "No escapes yet"
		hud:text("best", best, BEST)
		hud:text("keys", "WASD/arrows move · Space attack · Esc pause", KEYS)
	end
end

return M
