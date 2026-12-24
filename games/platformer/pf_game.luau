--!strict
-- Plunge Platformer: one side-scrolling level built on Kenney's Pixel Platformer pack. Run, jump (a tap
-- is a short hop), stomp walkers, collect coins, reach the flag. See docs/engine/demo-platformer.md.
--
--   local game = require("./pf_game").new()                     -- starts at the loading screen
--   local game = require("./pf_game").new({ start = "level" })  -- straight into the level (tests)
--
-- Scenes: loading → title (→ settings) → reel → loading → level (→ pause → settings) → win | over → …
local plunge = require("../../engine/src/plunge")
local manifest = require("./gen/assets")
local common = require("./scenes/pf_common")
local hero = require("./scenes/pf_hero")
local loading = require("./scenes/pf_loading")
local title = require("./scenes/pf_title")
local settings = require("./scenes/pf_settings")
local reel = require("./scenes/pf_reel")
local play = require("./scenes/pf_play")
local pause = require("./scenes/pf_pause")
local result = require("./scenes/pf_result")

local pf = {}

-- Keys, d-pad and the left stick for every action (the stick's x drives the run speed analog).
pf.ACTIONS = {
	left = { "ArrowLeft", "a", "pad:left", "pad:lx-" },
	right = { "ArrowRight", "d", "pad:right", "pad:lx+" },
	up = { "ArrowUp", "w", "pad:up", "pad:ly-" },
	down = { "ArrowDown", "s", "pad:down", "pad:ly+" },
	jump = { " ", "z", "ArrowUp", "w", "pad:a" },
	confirm = { "Enter", " ", "z", "pad:a" },
	back = { "Escape", "x", "Backspace", "pad:b" },
	pause = { "Escape", "p", "pad:start" },
}

-- A fresh game. opts.start names the first scene (default "loading").
function pf.new(opts: { start: string? }?): plunge.Game
	local ctx: common.Ctx = { flow = { rec = nil, last = nil, watching = nil, next = nil } }
	local game = plunge.game({
		size = { 320, 180 },
		tick = 60,
		seed = 1,
		start = if opts ~= nil and opts.start ~= nil then opts.start else "loading",
		actions = pf.ACTIONS,
		layers = common.LAYERS,
		layer = "world",
		clear = common.SKY,
		assets = manifest,
		physics = { gravity = 1000, maxFall = 420 },
		-- every "hero" entity gets the hero's state machine (kept across hot reloads)
		machines = { hero = { states = hero.STATES } },
		particles = common.PARTICLES,
		save = {
			defaults = {
				bestTime = 0, -- steps; 0 = no finished run yet
				bestCoins = 0,
				runs = 0,
				wins = 0,
				settings = {
					crt = common.DEFAULT_SETTINGS.crt,
					music = common.DEFAULT_SETTINGS.music,
					sfx = common.DEFAULT_SETTINGS.sfx,
				},
			},
			onLoad = function(_save: any, g: any)
				common.apply(g, common.settings(g))
			end,
		},
	})
	loading.define(game, ctx)
	title.define(game, ctx)
	settings.define(game, ctx)
	reel.define(game, ctx)
	play.define(game, ctx)
	pause.define(game, ctx)
	result.define(game, ctx)
	common.apply(game, common.settings(game))
	return game
end

return pf
