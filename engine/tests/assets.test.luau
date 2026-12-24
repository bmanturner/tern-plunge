--!strict
local t = require("./testkit")
require("../src/assets")
local plunge = require("../src/plunge")

local function counting(value: { [string]: any }): (() -> { [string]: any }, () -> number)
	local calls = 0
	return function(): { [string]: any }
		calls += 1
		return value
	end, function(): number
		return calls
	end
end

local function audioLines(game: any): { string }
	local out: { string } = {}
	for _, msg in game:drain() do
		if msg.kind == "audio" then
			table.insert(out, msg.line)
		end
	end
	return out
end

t.test("add, has and get with tables and loaders; scenes see the same service", function()
	local game = plunge.game()
	t.eq(game.assets:has("map", "level1"), false)
	game.assets:add("map", "level1", { width = 4 })
	game.assets:add("data", "waves", function()
		return { 1, 2, 3 }
	end)
	t.eq(game.assets:has("map", "level1"), true)
	t.eq(game.assets:get("map", "level1").width, 4)
	t.eq(game.assets:get("data", "waves"), { 1, 2, 3 })
	t.eq(game.assets:names("map"), { "level1" })
	game:scene("level")
	game:step()
	t.truthy(game:current().assets == game.assets, "scene.assets is game.assets")
end)

t.test("a loader runs once per game and its table is cached", function()
	local loader, calls = counting({ image = "hero" })
	local game = plunge.game({ assets = { atlases = { hero = loader } } })
	t.eq(calls(), 0, "nothing loads before first use")
	t.eq(game.assets:loaded("atlas", "hero"), false)
	t.eq(game.assets:loaded("atlas", "villain"), false, "unknown names are not loaded")
	local a = game.assets:get("atlas", "hero")
	t.eq(game.assets:loaded("atlas", "hero"), true)
	local b = game.assets:get("atlas", "hero")
	t.truthy(a == b, "same table")
	t.eq(calls(), 1)
	local other = plunge.game({ assets = { atlases = { hero = loader } } })
	other.assets:get("atlas", "hero")
	t.eq(calls(), 2, "another game loads its own")
end)

t.test("add replaces an entry; the next get loads the new one", function()
	local game = plunge.game()
	game.assets:add("data", "cfg", { v = 1 })
	t.eq(game.assets:get("data", "cfg").v, 1)
	game.assets:add("data", "cfg", { v = 2 })
	t.eq(game.assets:get("data", "cfg").v, 2)
end)

t.test("unknown names, kinds and bad sources are explained", function()
	local game = plunge.game({ assets = { maps = { level1 = { w = 1 }, level2 = { w = 2 } } } })
	t.errors(function()
		game.assets:get("map", "level3")
	end, 'no map named "level3" (known: level1, level2)')
	t.errors(function()
		game.assets:get("atlas", "hero")
	end, "none known")
	t.errors(function()
		game.assets:get("sprite", "hero")
	end, 'unknown kind "sprite" (kinds: data, atlas, map, sound, image)')
	t.errors(function()
		game.assets:add("map", "x", 5)
	end, "expected a table or a function")
	game.assets:add("data", "broken", function(): any
		return nil
	end)
	t.errors(function()
		game.assets:get("data", "broken")
	end, 'data "broken" loaded as nil')
	t.errors(function()
		plunge.game({ assets = { sprites = { "hero" } } })
	end, 'unknown key "sprites"')
end)

t.test("name lists resolve against config.manifest or later adds", function()
	local loader, calls = counting({ image = "hero" })
	local manifest = {
		atlases = { hero = loader, tiles = { image = "tiles" } },
		sounds = { jump = { id = "jump", path = "sounds/jump.ogg" } },
	}
	local game = plunge.game({ assets = { atlases = { "hero" }, maps = { "level1" } }, manifest = manifest })
	t.eq(game.assets:has("atlas", "tiles"), true)
	t.errors(function()
		game.assets:preload()
	end, 'no map named "level1"')
	game.assets:add("map", "level1", { width = 3 })
	game.assets:preload(nil, { perStep = 5 })
	t.eq({ game.assets:progress() }, { 0, 2 }, "only the listed names")
	game:scene("level")
	game:step()
	t.eq(calls(), 1)
	t.eq(game.assets:ready(), true)
	t.eq(audioLines(game), {}, "sounds not listed are not loaded")
end)

t.test("preload spreads loading over steps by perStep", function()
	local calls: { string } = {}
	local maps: { [string]: any } = {}
	for _, name in { "a", "b", "c", "d", "e" } do
		maps[name] = function(): any
			table.insert(calls, name)
			return { name = name }
		end
	end
	local game = plunge.game({ assets = { maps = maps } })
	game:scene("level")
	t.eq(game.assets:ready(), true, "nothing queued")
	game.assets:preload(nil, { perStep = 2 })
	t.eq({ game.assets:progress() }, { 0, 5 })
	t.eq(game.assets:ready(), false)
	game:step()
	t.eq(calls, { "a", "b" })
	t.eq({ game.assets:progress() }, { 2, 5 })
	game.assets:get("map", "d") -- loaded early: the queue skips it without spending budget
	game:step()
	t.eq(calls, { "a", "b", "d", "c", "e" })
	t.eq({ game.assets:progress() }, { 5, 5 })
	t.eq(game.assets:ready(), true)
	game:step()
	t.eq(#calls, 5, "each loads once")
	local snap = game:snapshot().features.assets
	t.eq(snap, { loaded = 5, total = 5, ready = true, cached = { "map:a", "map:b", "map:c", "map:d", "map:e" } })

	-- a new batch after the last one is ready counts on its own
	game.assets:add("data", "more", { 1 })
	game.assets:preload({ data = { "more" } })
	t.eq({ game.assets:progress() }, { 0, 1 })
	game:step()
	t.eq({ game.assets:progress() }, { 1, 1 })
	t.errors(function()
		game.assets:preload(nil, { perStep = 0 })
	end, "perStep")
	t.errors(function()
		game.assets:preload({ tiles = { "x" } })
	end, 'unknown key "tiles"')
end)

t.test("a sound sends one audio load line, by preload or by get", function()
	local game = plunge.game({
		assets = {
			sounds = {
				jump = { id = "jump", path = "sounds/jump.ogg", volume = 0.5 },
				coin = { path = "sounds/coin.ogg" },
			},
		},
	})
	game:scene("level")
	game.assets:preload({ sounds = { "jump" } })
	game:step()
	t.eq(audioLines(game), { "load jump sounds/jump.ogg" })
	t.eq(game.assets:loaded("sound", "jump"), true, "the load line was sent")
	t.eq(game.assets:loaded("sound", "coin"), false)
	local jump = game.assets:get("sound", "jump")
	t.eq(jump, { id = "jump", path = "sounds/jump.ogg", volume = 0.5 })
	game.assets:preload({ sounds = { "jump" } })
	game:step()
	t.eq(audioLines(game), {}, "already loaded")
	t.eq(game.assets:get("sound", "coin").id, "coin", "id defaults to the name")
	t.eq(audioLines(game), { "load coin sounds/coin.ogg" })
	game.assets:get("sound", "coin")
	t.eq(audioLines(game), {})
	game.assets:add("sound", "bad", { id = "bad" })
	t.errors(function()
		game.assets:get("sound", "bad")
	end, 'sound "bad" has no path')
end)

t.test("the loading scene preloads, shows progress and goes to next", function()
	local game = plunge.game({
		assets = {
			atlases = { hero = { image = "hero" } },
			maps = { level1 = { width = 2 } },
			sounds = { jump = { id = "jump", path = "sounds/jump.ogg" } },
		},
	})
	local def = game:loadingScene({ next = "menu", params = { from = "loading" } })
	t.eq(def.name, "loading")
	local menu = game:scene("menu")
	function menu.enter(self: any, params: any)
		self.from = params.from
	end
	local run = plunge.headless(game)
	run:steps(1)
	t.eq(game:current().name, "loading")
	t.eq({ game.assets:progress() }, { 1, 3 })
	local frame = run:frame()
	t.eq(frame.hud[1].text, "Loading 1/3")
	t.eq(frame.hud[1].at, "center")
	t.eq(frame.hud[1].class, "pl-loadtext")
	run:steps(2)
	t.eq({ game.assets:progress() }, { 3, 3 })
	t.eq(game:current().name, "loading", "the switch happens at the next step boundary")
	run:steps(1)
	t.eq(game:current().name, "menu")
	t.eq(run:snapshot().state.from, "loading")
	t.eq(audioLines(game), { "load jump sounds/jump.ogg" })
end)

t.test("the loading scene is also a module function and takes a list and perStep", function()
	local assets = require("../src/assets")
	local game = plunge.game({ assets = { data = { a = { 1 }, b = { 2 }, c = { 3 } } } })
	assets.loadingScene(game, { name = "boot", next = "play", list = { data = { "a", "c" } }, perStep = 2 })
	game:scene("play")
	game:step()
	t.eq(game:current().name, "boot")
	t.eq({ game.assets:progress() }, { 2, 2 })
	game:step()
	t.eq(game:current().name, "play")
	t.errors(function()
		assets.loadingScene(game, {} :: any)
	end, "next")
end)

t.done()
