--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local registry = plunge.registry

local log: { string } = {}

-- A late-ordered feature: a per-scene service, an entity field, a scene method, a game method,
-- a draw contribution, a HUD node, messages and snapshot data.
plunge.feature({
	name = "zeta",
	order = 200,
	game = function(game: any): any
		game:service("bank", { coins = 0 })
		return { spawned = 0, received = {} }
	end,
	scene = function(scene: any, _state: any)
		scene.marker = { scene = scene.name }
		table.insert(log, "zeta.scene")
	end,
	exit = function(scene: any, _state: any)
		table.insert(log, `zeta.exit {scene.name}`)
	end,
	spawn = function(e: any, fields: any, state: any)
		if fields.glow then
			e.glow = { radius = fields.glow }
			state.spawned += 1
		end
	end,
	remove = function(e: any, _state: any)
		table.insert(log, `zeta.remove {e.kind}`)
	end,
	prestep = function(_scene: any, _dt: number, _state: any)
		table.insert(log, "zeta.prestep")
	end,
	poststep = function(_scene: any, _dt: number, _state: any)
		table.insert(log, "zeta.poststep")
	end,
	draw = function(scene: any, layers: any, _state: any)
		for _, e in scene:each() do
			if e.glow then
				table.insert(layers.world, { "rect", e.x, e.y, e.glow.radius, e.glow.radius, fill = "#ff0" })
			end
		end
	end,
	hud = function(_scene: any, hud: any, state: any)
		hud:text("glows", `glows {state.spawned}`)
	end,
	frame = function(_game: any, frame: any, _state: any)
		frame.filter = "blur(1px)"
	end,
	receive = function(_game: any, msg: any, state: any)
		table.insert(state.received, msg.kind)
	end,
	snapshot = function(_game: any, state: any): any
		return { spawned = state.spawned, fn = function() end }
	end,
	methods = {
		scene = {
			glowing = function(self: any): number
				local n = 0
				for _, e in self:each() do
					if e.glow then
						n += 1
					end
				end
				return n
			end,
		},
		entity = {
			brighten = function(self: any)
				self.glow.radius += 1
			end,
		},
		game = {
			bankCoins = function(self: any): number
				return self.bank.coins
			end,
		},
	},
})

-- An early-ordered feature: its hooks run first.
plunge.feature({
	name = "alpha",
	order = 50,
	prestep = function(_scene: any, _dt: number, _state: any)
		table.insert(log, "alpha.prestep")
	end,
	poststep = function(_scene: any, _dt: number, _state: any)
		table.insert(log, "alpha.poststep")
	end,
})

t.test("hooks run in order around the scene's step", function()
	table.clear(log)
	local game = plunge.game()
	local s = game:scene("s")
	function s.step(_self: any)
		table.insert(log, "scene.step")
	end
	game:step()
	t.eq(log, { "zeta.scene", "alpha.prestep", "zeta.prestep", "scene.step", "alpha.poststep", "zeta.poststep" })
	-- other engine features register too; only the relative order of this file's two matters
	local ia, iz = 0, 0
	for i, f in registry.list do
		if f.name == "alpha" then
			ia = i
		elseif f.name == "zeta" then
			iz = i
		end
	end
	t.truthy(ia > 0 and ia < iz, "alpha (order 50) sorts before zeta")
end)

t.test("services, spawn fields, methods, draw, hud, frame, receive and snapshot", function()
	table.clear(log)
	local game = plunge.game()
	local s = game:scene("s")
	function s.enter(self: any)
		self.lamp = self:spawn("lamp", { x = 1, y = 2, glow = 3 })
		self:spawn("rock")
	end
	game:step()
	local inst = game:current()
	t.eq(game.bank.coins, 0)
	t.eq(inst.bank, game.bank)
	t.eq(inst.marker, { scene = "s" })
	t.eq(game:bankCoins(), 0)
	t.eq(inst.lamp.glow.radius, 3)
	t.eq(inst:glowing(), 1)
	inst.lamp:brighten()
	t.eq(inst.lamp.glow.radius, 4)
	t.eq(game.features.zeta.spawned, 1)

	local fr = game:frame()
	t.eq(fr.layers[1].items[1], { "rect", 1, 2, 4, 4, fill = "#ff0" })
	t.eq(fr.hud[1].text, "glows 1")
	t.eq(fr.filter, "blur(1px)")

	game:receive({ kind = "save", data = {} })
	t.eq(game.features.zeta.received, { "save" })

	local snap = game:snapshot()
	t.eq(snap.features.zeta, { spawned = 1 })
	t.eq(snap.state.lamp, inst.lamp.id, "entity references become ids")
	t.eq(snap.state.bank, nil, "services are not scene state")
	t.eq(snap.state.marker, nil, "per-scene services are not scene state")

	inst.lamp:remove()
	game:step()
	t.eq(log[#log], "zeta.remove lamp")
	game:scene("other")
	game:go("other")
	game:step()
	t.truthy(table.find(log, "zeta.exit s") ~= nil)
end)

t.test("registration errors", function()
	t.errors(function()
		plunge.feature({ name = "zeta" })
	end, "already registered")
	t.errors(function()
		plunge.feature({ name = "typo", prestpe = function() end } :: any)
	end, 'unknown key "prestpe"')
	t.errors(function()
		plunge.feature({ name = "notfn", draw = 3 } :: any)
	end, "must be a function")
	t.errors(function()
		plunge.feature({ name = "clash", methods = { scene = { spawn = function() end } } })
	end, 'scene method "spawn" is already defined')
	t.errors(function()
		plunge.feature({ order = 1 } :: any)
	end, "name")
end)

t.test("game services cannot shadow game fields", function()
	local game = plunge.game()
	t.errors(function()
		game:service("tick", {})
	end, "already")
	t.errors(function()
		game:service("step", {})
	end, "already")
end)

t.done()
