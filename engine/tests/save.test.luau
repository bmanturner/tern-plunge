--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local save = require("../src/save")
t.guard(save)

-- A game at 10 steps per second (so `every = 1` checks every 10 steps) with one scene "play".
local function make(cfg: any?, scene: { [string]: any }?): any
	local game = plunge.game({ tick = 10, save = if cfg == nil then { defaults = { coins = 0 } } else cfg })
	local s = game:scene("play")
	if scene ~= nil then
		for k, v in scene do
			s[k] = v
		end
	end
	return game
end

-- The save messages queued since the last drain.
local function saves(game: any): { any }
	local out: { any } = {}
	for _, m in game:drain() do
		if m.kind == "save" then
			table.insert(out, m)
		end
	end
	return out
end

-- A game whose main slot has loaded `data` (nil: nothing stored); the queue is drained.
local function loaded(cfg: any?, data: any?): any
	local game = make(cfg)
	game:receive({ kind = "loaded", slot = "main", data = data })
	game:drain()
	return game
end

t.test("without config.save there is no save service and no load", function()
	local game = plunge.game({})
	game:scene("play")
	game:step()
	t.eq(game.save, nil)
	t.eq(game:drain(), {})
	t.eq(game:snapshot().features.save, nil)
end)

t.test("defaults, the load request, and scene.save is the same table", function()
	local game = make({ defaults = { coins = 0, opts = { music = 1 } } })
	t.eq(game.save.coins, 0)
	t.eq(game.save.opts, { music = 1 })
	t.eq(game.save:ready(), false)
	t.eq(game:drain(), { { kind = "load", slot = "main" } })
	game:step()
	t.truthy(game:current().save == game.save)
	t.eq(game:snapshot().state.save, nil)
end)

t.test("nothing is written before the load arrives", function()
	local game = make()
	game:drain()
	for _ = 1, 30 do
		game.save.coins += 1
		game:step()
	end
	t.eq(game.save:flush(), false)
	t.eq(saves(game), {})
	t.eq(game.save.coins, 30)
end)

t.test("one save per change window, none while unchanged", function()
	local game = loaded()
	local sv = game.save
	t.eq(sv:ready(), true)
	for _ = 1, 10 do
		game:step()
	end
	t.eq(saves(game), {})
	sv.coins += 1
	for _ = 1, 3 do
		game:step()
	end
	sv.coins += 2
	for _ = 1, 6 do
		game:step()
	end
	t.eq(saves(game), {}, "still inside the window")
	game:step()
	t.eq(saves(game), { { kind = "save", slot = "main", data = { coins = 3, _version = 1 } } })
	for _ = 1, 10 do
		game:step()
	end
	t.eq(saves(game), {}, "unchanged")
	sv.coins = 4
	sv.coins = 3
	for _ = 1, 10 do
		game:step()
	end
	t.eq(saves(game), {}, "changed and changed back")
end)

t.test("every sets the window; every = 0 checks every step", function()
	local game = loaded({ defaults = { coins = 0 }, every = 0.5 })
	game.save.coins = 1
	for _ = 1, 4 do
		game:step()
	end
	t.eq(#saves(game), 0)
	game:step()
	t.eq(#saves(game), 1)
	local fast = loaded({ defaults = { coins = 0 }, every = 0 })
	fast.save.coins = 1
	fast:step()
	t.eq(#saves(fast), 1)
	fast.save.coins = 2
	fast:step()
	t.eq(#saves(fast), 1)
end)

t.test("touch checks at the end of the step; flush writes at once", function()
	local game = loaded()
	local sv = game.save
	sv.coins = 1
	sv:touch()
	game:step()
	t.eq(#saves(game), 1)
	sv.coins = 2
	t.eq(sv:flush(), true)
	t.eq(saves(game), { { kind = "save", slot = "main", data = { coins = 2, _version = 1 } } })
	t.eq(sv:flush(), false)
	t.eq(saves(game), {})
end)

t.test("the save message carries a copy", function()
	local game = loaded({ defaults = { bag = { "rope" } } })
	table.insert(game.save.bag, "lamp")
	game.save:flush()
	local msg = saves(game)[1]
	t.eq(msg.data.bag, { "rope", "lamp" })
	t.truthy(msg.data.bag ~= game.save.bag)
end)

t.test("loaded data merges over defaults: new default keys stay, unknown keys stay", function()
	local game = make({ defaults = { coins = 0, lives = 3, opts = { music = 1, sfx = 1 }, bag = { "rope" } } })
	game:drain()
	game:receive({
		kind = "loaded",
		slot = "main",
		data = { coins = 5, gems = 2, opts = { music = 0.5 }, bag = { "lamp" }, _version = 1 },
	})
	local sv = game.save
	t.eq(sv:ready(), true)
	t.eq(sv.coins, 5)
	t.eq(sv.lives, 3)
	t.eq(sv.gems, 2)
	t.eq(sv.opts, { music = 0.5, sfx = 1 })
	t.eq(sv.bag, { "lamp" })
	t.eq(sv._version, nil)
	-- The merged data differs from what is stored (new defaults), so the next window writes it once.
	for _ = 1, 10 do
		game:step()
	end
	local out = saves(game)
	t.eq(#out, 1)
	t.eq(out[1].data.lives, 3)
	t.eq(out[1].data.gems, 2)
end)

t.test("loaded data equal to the merged result writes nothing", function()
	local game = loaded(nil, { coins = 8, _version = 1 })
	t.eq(game.save.coins, 8)
	for _ = 1, 30 do
		game:step()
	end
	t.eq(saves(game), {})
end)

t.test("writes made before the load are kept over the stored values", function()
	local game = make({ defaults = { coins = 0, name = "hero", best = 0 } })
	game:drain()
	game.save.name = "Ada"
	game.save.extra = true
	game:receive({ kind = "loaded", slot = "main", data = { coins = 7, name = "Bob", best = 4, _version = 1 } })
	local sv = game.save
	t.eq(sv.coins, 7)
	t.eq(sv.best, 4)
	t.eq(sv.name, "Ada")
	t.eq(sv.extra, true)
	t.eq(sv:flush(), true)
	t.eq(saves(game)[1].data, { coins = 7, name = "Ada", best = 4, extra = true, _version = 1 })
end)

t.test("a second loaded message for a ready slot is ignored", function()
	local game = loaded(nil, { coins = 2 })
	game.save.coins = 3
	game:receive({ kind = "loaded", slot = "main", data = { coins = 9 } })
	t.eq(game.save.coins, 3)
end)

t.test("migrate upgrades older data, which is then written with the new version", function()
	local calls: { number } = {}
	local cfg = {
		version = 2,
		defaults = { gold = 0, level = 1 },
		migrate = function(data: any, from: number): any
			table.insert(calls, from)
			data.gold = data.coins
			data.coins = nil
			return data
		end,
	}
	local game = loaded(cfg, { coins = 4, _version = 1 })
	t.eq(calls, { 1 })
	t.eq(game.save.gold, 4)
	t.eq(game.save.coins, nil)
	t.eq(game.save.level, 1)
	t.eq(game.save:flush(), true)
	t.eq(saves(game)[1].data, { gold = 4, level = 1, _version = 2 })
	local current = loaded(cfg, { gold = 6, level = 2, _version = 2 })
	t.eq(calls, { 1 }, "current data is not migrated")
	t.eq(current.save.gold, 6)
	t.eq(current.save:flush(), false)
	local unversioned = loaded(cfg, { coins = 1 })
	t.eq(calls, { 1, 0 }, "data without a version migrates from 0")
	t.eq(unversioned.save.gold, 1)
end)

t.test("reset puts fresh defaults back and writes them", function()
	local game = loaded({ defaults = { coins = 0, bag = {} } }, { coins = 9, bag = { "key" }, _version = 1 })
	local sv = game.save
	local bag = sv.bag
	sv:reset()
	t.eq(sv.coins, 0)
	t.eq(sv.bag, {})
	t.truthy(sv.bag ~= bag)
	table.insert(sv.bag, "x")
	t.eq(game.features.save.slots.main._defaults.bag, {}, "defaults are not shared")
	sv.bag = {}
	game:step()
	t.eq(saves(game), { { kind = "save", slot = "main", data = { coins = 0, bag = {}, _version = 1 } } })
end)

t.test("reset before the load ignores the stored data", function()
	local game = make()
	game:drain()
	game.save:reset()
	game.save.coins = 1
	game:receive({ kind = "loaded", slot = "main", data = { coins = 50, _version = 1 } })
	t.eq(game.save.coins, 1)
	t.eq(game.save:flush(), true)
	t.eq(saves(game)[1].data, { coins = 1, _version = 1 })
end)

t.test("save data must be plain", function()
	t.errors(function()
		make({ defaults = { f = function() end } })
	end, "config.save.defaults: f is a function")
	t.errors(function()
		make({ defaults = { reset = 1 } })
	end, "reserved")
	t.errors(function()
		make({ defaults = { _hidden = 1 } })
	end, "reserved")
	t.errors(function()
		make({ defaults = {}, colour = "red" })
	end, 'unknown key "colour"')
	local game = loaded()
	local sv = game.save
	sv.hero = { stats = { onHit = function() end } }
	t.errors(function()
		sv:flush()
	end, 'save slot "main": hero.stats.onHit is a function')
	local loop: any = {}
	loop.again = loop
	sv.hero = { loop }
	t.errors(function()
		sv:flush()
	end, "hero[1].again contains itself (a cycle)")
	sv.hero = { [{}] = 1 }
	t.errors(function()
		sv:flush()
	end, "hero has a table key")
	sv.hero = nil
	sv.touch = 5
	t.errors(function()
		sv:flush()
	end, '"touch" is a save method name')
end)

t.test("loaded calls onLoad and the top scene's loaded(save)", function()
	local seen: { any } = {}
	local game = make({
		defaults = { coins = 0 },
		onLoad = function(sv: any, g: any)
			table.insert(seen, { "onLoad", sv.coins, g ~= nil })
		end,
	}, {
		loaded = function(_self: any, sv: any)
			table.insert(seen, { "scene", sv.coins })
		end,
	})
	game:step()
	game:receive({ kind = "loaded", slot = "main", data = { coins = 3 } })
	t.eq(seen, { { "onLoad", 3, true }, { "scene", 3 } })
end)

t.test("slots: config.save.slots load at start, save:slot makes more", function()
	local game = make({ slot = "hero", defaults = { coins = 0 }, slots = { settings = { volume = 1 } } })
	t.eq(game:drain(), { { kind = "load", slot = "hero" }, { kind = "load", slot = "settings" } })
	local sv = game.save
	local settings = sv:slot("settings")
	t.eq(settings.volume, 1)
	t.eq(settings.coins, nil)
	t.truthy(sv:slot("hero") == sv)
	local second = sv:slot("slot2")
	t.eq(second.coins, 0, "main defaults")
	t.truthy(settings:slot("slot2") == second)
	local custom = sv:slot("custom", { n = 1 })
	t.eq(custom.n, 1)
	t.eq(game:drain(), { { kind = "load", slot = "slot2" }, { kind = "load", slot = "custom" } })
	game:receive({ kind = "loaded", slot = "settings", data = { volume = 0.25 } })
	t.eq(settings:ready(), true)
	t.eq(sv:ready(), false)
	settings.volume = 0.5
	t.eq(settings:flush(), true)
	t.eq(saves(game), { { kind = "save", slot = "settings", data = { volume = 0.5, _version = 1 } } })
	t.errors(function()
		sv:slot("")
	end, "save:slot needs a slot name")
end)

t.test("snapshot includes every slot's data", function()
	local game = loaded({ defaults = { coins = 0, opts = { music = 1 } } }, { coins = 2 })
	game:step()
	game.save.coins = 5
	game.save:flush()
	local snap = game:snapshot().features.save
	t.eq(snap.order, { "main" })
	local main = snap.slots.main
	t.eq(main.ready, true)
	t.eq(main.writes, 1)
	t.eq(main.data, { coins = 5, opts = { music = 1 } })
	t.eq(main.defaults, { coins = 0, opts = { music = 1 } })
end)

t.test("restore rebuilds every slot exactly; both games then write the same saves", function()
	local cfg = { defaults = { coins = 0, bag = {} }, slots = { settings = { volume = 1 } } }
	local function build(): any
		return make(cfg, {
			step = function(self: any, _dt: number)
				local sv = self.save
				sv.coins += 1
				if sv.coins % 7 == 0 then
					table.insert(sv.bag, sv.coins)
				end
			end,
		})
	end
	local a = build()
	a:receive({ kind = "loaded", slot = "main", data = { coins = 3, _version = 1 } })
	local extra = a.save:slot("extra", { n = 1 })
	a:receive({ kind = "loaded", slot = "extra", data = { n = 4 } })
	extra.n = 5
	a.save:slot("later") -- made at run time, never answered
	for _ = 1, 13 do
		a:step()
	end
	a.save:touch()
	a:drain()
	local snap = a:snapshot()
	local b = build()
	b:restore(snap)
	t.eq(b:snapshot().features.save, snap.features.save)
	t.eq(b.save:slot("extra").n, 5)
	t.eq(b.save:slot("later"):ready(), false)
	t.eq(b:drain(), { { kind = "load", slot = "main" }, { kind = "load", slot = "settings" }, { kind = "load", slot = "later" } })
	for _, g in { a, b } do
		for _ = 1, 25 do
			g:step()
		end
	end
	local sa, sb = saves(a), saves(b)
	t.truthy(#sa >= 3, "touch, window and forced writes happened")
	t.eq(sb, sa)
	t.eq(b:snapshot().features.save, a:snapshot().features.save)
end)

t.test("restart keeps the save data: saves outlive runs", function()
	local game = loaded(nil, { coins = 2, _version = 1 })
	local sv = game.save
	game:step()
	sv.coins = 5
	t.eq(sv:flush(), true)
	game:restart()
	game:step()
	t.truthy(game.save == sv)
	t.eq(sv:ready(), true)
	t.eq(sv.coins, 5)
	t.eq(sv:flush(), false, "nothing new to write")
end)

t.test("memoryHost answers loads at the next step and keeps saves across games", function()
	local game = make({ defaults = { coins = 0 } })
	local run = plunge.headless(game)
	local host = save.memoryHost(run)
	t.eq(game.save:ready(), false)
	run:steps(1)
	t.eq(game.save:ready(), true)
	run:scene().save.coins = 5
	run:steps(10)
	t.eq(host.writes, 1)
	t.eq(host.store.main, { coins = 5, _version = 1 })
	local later = make({ defaults = { coins = 0, lives = 3 } })
	local again = save.memoryHost(plunge.headless(later), host.store)
	later:step()
	t.eq(later.save.coins, 5)
	t.eq(later.save.lives, 3)
	local other = later.save:slot("other")
	later:step()
	t.eq(other:ready(), true)
	t.eq(other.coins, 0)
	t.eq(again.writes, 0)
	t.errors(function()
		save.memoryHost(plunge.game({}))
	end, "config.save")
end)

t.done()
