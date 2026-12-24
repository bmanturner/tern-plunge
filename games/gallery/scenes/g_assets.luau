--!strict
-- Feature 7, assets: the engine's loading scene (game:loadingScene) preloads everything the generated
-- manifest (games/gallery/gen/assets.luau, from game.json's "assets" section) names, one asset per
-- step, with a progress bar; then g_assets_done shows what loaded: the batch's progress, the cached
-- assets, the manifest's names and a sprite from each atlas. Open this page first in a fresh block to
-- see the cache filled from empty (cached=7: 3 atlases, 1 map, 3 sounds).
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")
local manifest = require("../gen/assets")

local BAR_X, BAR_Y, BAR_W, BAR_H = 60, 100, 200, 10

local barBack: { any } = {
	{ "rect", BAR_X - 2, BAR_Y - 2, BAR_W + 4, BAR_H + 4, fill = kit.PANEL, stroke = kit.LINE, width = 1, radius = 3 },
}

local page: kit.Page = {
	feature = 7,
	title = "Assets",
	scene = "g_assets",
	scenes = { "g_assets", "g_assets_done" },
	hint = "loads once per game, then cached",
	define = function(game: plunge.Game)
		-- everything the generated manifest names (other pages add maps made in code; those are left out)
		local list: { [string]: { string } } = {}
		for _, kind in { "atlases", "maps", "sounds", "data" } do
			local names = {}
			for name in (manifest :: any)[kind] or {} do
				table.insert(names, name)
			end
			table.sort(names)
			list[kind] = names
		end
		local loading = game:loadingScene({ name = "g_assets", next = "g_assets_done", perStep = 1, list = list })
		local preload = loading.enter
		loading.enter = function(self: plunge.Scene)
			preload(self)
			self:spawn("barback", { layer = "ui", draw = kit.drawItems(barBack) })
			self.fill = { "rect", BAR_X, BAR_Y, 0, BAR_H, fill = kit.GOLD, radius = 2 }
			local fill = self.fill
			self:spawn("bar", {
				layer = "ui",
				draw = function(_e: any, items: { any })
					table.insert(items, fill)
				end,
			})
		end
		local proceed = loading.step
		loading.step = function(self: plunge.Scene, dt: number)
			proceed(self, dt)
			local loaded, total = self.assets:progress()
			self.fill[4] = if total > 0 then BAR_W * loaded / total else BAR_W
		end
		loading.hud = function(self: plunge.Scene, hud: plunge.Hud)
			local loaded, total = self.assets:progress()
			hud:text("g-as-progress", `progress={loaded}/{total}`, kit.CENTER)
		end

		loading.restored = kit.reenter -- a new game's cache is empty: preload again

		local done = game:scene("g_assets_done")

		function done.enter(self: plunge.Scene)
			local a = self.assets
			local loaded, total = a:progress()
			self.progress = `{loaded}/{total}`
			local features = self.game:snapshot().features
			self.cached = #features.assets.cached
			self.atlases = table.concat(a:names("atlas"), ",")
			self.maps = table.concat(list.maps, ",")
			self.sounds = table.concat(a:names("sound"), ",")
			local map = a:get("map", "sample")
			self.mapSize = `{map.width}x{map.height}`
			local sheet = a:get("image", "dungeon")
			self.sheet = `{sheet.width}x{sheet.height}`
			self.images = #a:names("image")
			self:spawn("hero", { x = 60, y = 130, scale = 2, sprite = "chars/run" })
			self:spawn("coin", { x = 120, y = 130, scale = 2, sprite = "tiles/coin" })
			self:spawn("mimic", { x = 180, y = 130, scale = 2, sprite = "dungeon/mimic" })
		end

		function done.hud(self: plunge.Scene, hud: plunge.Hud)
			hud:text("g-as-progress", `progress={self.progress}`, kit.TOP_RIGHT)
			hud:text("g-as-cached", `cached={self.cached}`, kit.TOP_RIGHT)
			hud:text("g-as-atlases", `atlases={self.atlases}`, kit.TOP_RIGHT)
			hud:text("g-as-maps", `maps={self.maps} ({self.mapSize} tiles)`, kit.TOP_RIGHT)
			hud:text("g-as-sounds", `sounds={self.sounds}`, kit.TOP_RIGHT)
			hud:text("g-as-images", `images={self.images} dungeon={self.sheet}`, kit.TOP_RIGHT)
		end
	end,
}

return page
