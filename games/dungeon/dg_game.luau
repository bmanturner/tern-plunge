--!strict
-- Plunge Dungeon: the game definition. `new()` builds a fresh game (config, scenes, settings); main.luau
-- returns one, and the replay viewer builds a second one to play a recorded run back in (see dg_watch).
--
-- Scenes: loading → title → level (rooms 1–3) → win / gameover → title, with pause and settings pushed
-- on top, and watch (replay viewer) reachable from win and game over.
local plunge = require("../../engine/src/plunge")
local manifest = require("./gen/assets")
local common = require("./scenes/dg_common")
local title = require("./scenes/dg_title")
local level = require("./scenes/dg_level")
local menus = require("./scenes/dg_menus")
local watch = require("./scenes/dg_watch")

local M = {}

function M.new(opts: { viewer: boolean? }?): plunge.Game
	local game = plunge.game({
		size = { 320, 180 },
		tick = 60,
		seed = 1,
		start = "loading",
		layers = { "floor", "world", "light", "fx" },
		layer = "world",
		clear = "#472d3c",
		assets = manifest,
		actions = {
			up = { "ArrowUp", "w", "pad:up", "pad:ly-" },
			down = { "ArrowDown", "s", "pad:down", "pad:ly+" },
			left = { "ArrowLeft", "a", "pad:left", "pad:lx-" },
			right = { "ArrowRight", "d", "pad:right", "pad:lx+" },
			attack = { " ", "z", "x", "pad:a", "pad:x" },
			confirm = { "Enter", " ", "z", "pad:a" },
			back = { "Backspace", "Escape", "pad:b" },
			pause = { "Escape", "p", "pad:start" },
		},
		audio = { music = common.SAVE_DEFAULTS.music, sfx = common.SAVE_DEFAULTS.sfx },
		save = {
			defaults = common.SAVE_DEFAULTS,
			onLoad = function(save: any, g: any)
				common.applySettings(g, save)
			end,
		},
	})
	local session: common.Session = { rec = nil, last = nil, viewer = opts ~= nil and opts.viewer == true }

	local loading = game:loadingScene({ next = "title", perStep = 2 })
	loading.clear = "#0b0810"
	function loading.hud(self: plunge.Scene, hud: plunge.Hud)
		local loaded, total = self.assets:progress()
		hud:text("loading", `Loading {loaded}/{total}`, { at = "center" })
		hud:bar("loadbar", loaded, math.max(total, 1), { at = "center", w = 96 })
	end

	title.define(game, session)
	level.define(game, session)
	menus.define(game, session)
	watch.define(game, session, M.new)

	-- The approved look: CRT on by default; the saved setting replaces it once the save has loaded.
	game.post:preset("crt")
	return game
end

return M
