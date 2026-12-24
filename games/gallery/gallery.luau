--!strict
-- Plunge Gallery: every engine feature on its own page, each with a Tern scenario that drives it and
-- takes a screenshot (games/gallery/tests/*.txt) and a headless test (tests/gallery.test.luau).
--
--   local game = require("./gallery").new()                       -- starts at the menu
--   local game = require("./gallery").new({ start = "g_sprites" }) -- starts on a page (tests)
--
-- A page is one module in scenes/ returning a kit.Page; add it to PAGES below (docs/engine/gallery.md).
local plunge = require("../../engine/src/plunge")
local manifest = require("./gen/assets")
local kit = require("./scenes/g_kit")
local menu = require("./scenes/g_menu")

local PAGES: { kit.Page } = {
	require("./scenes/g_loop"),
	require("./scenes/g_tree"),
	require("./scenes/g_sprites"),
	require("./scenes/g_camera"),
	require("./scenes/g_input"),
	require("./scenes/g_collide"),
	require("./scenes/g_assets"),
	require("./scenes/g_scenes"),
	require("./scenes/g_tilemap"),
	require("./scenes/g_audio"),
	require("./scenes/g_hud"),
	require("./scenes/g_tweens"),
	require("./scenes/g_particles"),
	require("./scenes/g_save"),
	require("./scenes/g_replay"),
	require("./scenes/g_agents"),
	require("./scenes/g_debug"),
	require("./scenes/g_post"),
	require("./scenes/g_animstates"),
	require("./scenes/g_physics"),
	require("./scenes/g_paths"),
	require("./scenes/g_lighting"),
	require("./scenes/g_planes"),
	require("./scenes/g_gamepad"),
	require("./scenes/g_reload"),
}
table.sort(PAGES, function(a: kit.Page, b: kit.Page): boolean
	return a.feature < b.feature
end)

local gallery = {}

gallery.PAGES = PAGES

-- A fresh gallery game. opts.start names the first scene (default "menu").
function gallery.new(opts: { start: string? }?): plunge.Game
	local start = if opts ~= nil and opts.start ~= nil then opts.start else "menu"
	local machines: { [string]: any } = {}
	for _, page in PAGES do
		for kind, m in page.machines or {} do
			machines[kind] = m
		end
	end
	local game = plunge.game({
		size = { 320, 180 },
		tick = 60,
		seed = 1,
		actions = kit.ACTIONS,
		layers = kit.LAYERS,
		layer = "world",
		start = start,
		clear = kit.INK,
		assets = manifest,
		machines = machines,
		-- the save page's slot (feature 14): loaded from the host at start, written within half a second
		save = { slot = "gallery", defaults = { presses = 0 }, every = 0.5 },
	})
	menu.define(game, PAGES)
	for _, page in PAGES do
		page.define(game)
		kit.decorate(game, page)
	end
	kit.hookKeys(game)
	kit.hookHelper(game, 4)
	return game
end

return gallery
