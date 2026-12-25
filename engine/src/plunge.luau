--!strict
-- Plunge: a 2D game engine for Tern plugins. The public entry point.
--
--   local plunge = require("../engine/src/plunge")
--   local game = plunge.game({ size = { 320, 180 }, tick = 60, seed = 1, actions = { … } })
--   local run = plunge.headless(game, { seed = 7 })
--
-- Features register themselves with the registry when required. Adding a feature is one line in the
-- list below: `require("./<feature>")`.

local registry = require("./registry")
local rng = require("./rng")
local game = require("./game")
local headless = require("./headless")
local input = require("./input")
local scene = require("./scene")
local entity = require("./entity")
local hud = require("./hud")
local palettes = require("./palettes")

-- Types for game code, e.g. `function level.step(self: plunge.Scene, dt: number)`.
export type Game = game.Game
export type Scene = scene.Scene
export type Entity = entity.Entity
export type Input = input.Input
export type Hud = hud.Hud
export type Rng = rng.Rng

-- Features (each module calls registry.feature{…} when loaded):
local replay = require("./replay")
require("./gamepad")
local assets = require("./assets")
local save = require("./save")
require("./audio")
require("./tween")
require("./sprite")
require("./animstates")
require("./tilemap")
require("./physics")
require("./collide")
require("./paths")
require("./particles")
require("./lighting")
require("./menu")
require("./camera")
require("./planes")
require("./post")
require("./debugtools")

local plunge = {
	version = "0.1.0",
	-- plunge.game(config) -> Game
	game = game.new,
	-- plunge.headless(game, { seed = n }) -> Run
	headless = headless.new,
	-- plunge.rng.new(seed) -> Rng (the game's own is game.rng)
	rng = rng,
	-- plunge.feature{ name = …, order = …, <hooks> } registers an extension (see docs/engine/core.md)
	feature = registry.feature,
	registry = registry,
	-- plunge.input.new(actions) -> a standalone input state (the game's own is game.controls)
	input = input,
	-- plunge.loadingScene(game, { next = "menu" }) -> a scene that preloads assets, then goes on
	loadingScene = assets.loadingScene,
	-- plunge.saveHost(run) -> an in-memory host answering save/load messages (tests, agents)
	saveHost = save.memoryHost,
	-- plunge.record(game, { every = 60 }) -> a recorder; rec:data() is plain data
	record = replay.record,
	-- plunge.replay(game, data) -> a replay run (steps, finish, verify)
	replay = replay.replay,
	-- plunge.hash(value) -> 16 hex digits over canonical JSON
	hash = replay.hash,
	-- plunge.palettes.tiny: 16 "#rrggbb" colors (names in plunge.palettes.tinyNames), see tiny.md
	palettes = palettes,
}

return plunge
