--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")

local function boxGame(): any
	local game = plunge.game({
		size = { 320, 180 },
		clear = "#102030",
		layers = { "bg", "world" },
		actions = { jump = { " " }, left = { "ArrowLeft" }, right = { "ArrowRight" } },
	})
	local s = game:scene("s")
	function s.enter(self: any)
		self.box = self:spawn("box", { x = 160, y = 90, rect = { w = 32, h = 16, fill = "#e04040" } })
		self.sky = self:spawn("sky", { layer = "bg", rect = { w = 320, h = 180, fill = "#000" }, x = 160, y = 90 })
		self.pressedAt = -1
	end
	function s.step(self: any, _dt: number)
		self.box.x += self.input:axis("left", "right")
		if self.input:pressed("jump") then
			self.pressedAt = self.ticks
		end
	end
	function s.hud(self: any, hud: any)
		hud:text("x", `x={self.box.x}`, { at = "top-left" })
	end
	return game
end

t.test("frame: size, clear, ordered layers, rect items, hud, debug", function()
	local game = boxGame()
	game:step()
	local fr = game:frame()
	t.eq(fr.size, { 320, 180 })
	t.eq(fr.clear, "#102030")
	t.eq(#fr.layers, 2)
	t.eq(fr.layers[1].name, "bg")
	t.eq(fr.layers[1].items[1], { "rect", 0, 0, 320, 180, fill = "#000" })
	t.eq(fr.layers[2].name, "world")
	t.eq(fr.layers[2].items[1], { "rect", 144, 82, 32, 16, fill = "#e04040" })
	t.eq(fr.hud[1], { kind = "text", key = "x", text = "x=160", at = "top-left" })
	t.eq(fr.debug.tick, 1)
	t.eq(fr.debug.entities, 2)
	t.eq(fr.debug.scene, "s")
end)

t.test("frame tables are reused and refilled", function()
	local game = boxGame()
	game:step()
	local a = game:frame()
	local item = a.layers[2].items[1]
	game:current().box.x = 170
	local b = game:frame()
	t.eq(a, b)
	t.eq(#b.layers[2].items, 1, "no stale items")
	t.eq(b.layers[2].items[1], item)
	t.eq(item[2], 154)
	t.eq(b.hud[1].text, "x=170")
end)

t.test("rotated or scaled rects become transform items; hidden and removed entities do not draw", function()
	local game = boxGame()
	game:step()
	local s = game:current()
	s.box.rotation = math.pi
	s.sky.visible = false
	local fr = game:frame()
	t.eq(#fr.layers[1].items, 0)
	local item = fr.layers[2].items[1]
	t.eq(item[1], "transform")
	t.near(item[2][1], -1)
	t.eq(item[2][5], 160)
	t.eq(item[3][1], { "rect", -16, -8, 32, 16, fill = "#e04040" })
	s.box:remove()
	t.eq(#game:frame().layers[2].items, 0)
end)

t.test("entities with a draw method append their own items", function()
	local game = plunge.game()
	local s = game:scene("s")
	function s.enter(self: any)
		local e = self:spawn("dot", { x = 3, y = 4 })
		function e.draw(me: any, items: { any })
			table.insert(items, { "rect", me.x, me.y, 1, 1, fill = "#fff" })
		end
	end
	game:step()
	t.eq(game:frame().layers[1].items, { { "rect", 3, 4, 1, 1, fill = "#fff" } })
end)

t.test("input applies at step boundaries and is recorded per step", function()
	local game = boxGame()
	game:step()
	game:input({ type = "keydown", key = "ArrowRight" })
	t.eq(game:current().box.x, 160, "nothing between steps")
	game:step()
	t.eq(game:current().box.x, 161)
	t.eq(game.controls.applied, { { type = "keydown", key = "ArrowRight" } })
	game:step()
	t.eq(game:current().box.x, 162)
	t.eq(game.controls.applied, {})
	game:input({ type = "keydown", key = " " })
	game:input({ type = "keyup", key = " " })
	game:step()
	t.eq(game:current().pressedAt, 3)
	t.eq(#game.controls.applied, 2)
end)

t.test("input events are copied", function()
	local game = boxGame()
	local ev = { type = "keydown", key = "ArrowLeft" }
	game:input(ev)
	ev.key = "ArrowRight"
	game:step()
	game:step()
	t.eq(game:current().box.x, 158)
	t.errors(function()
		game:input({ key = "x" } :: any)
	end, "type")
end)

t.test("messages: send, drain, receive", function()
	local game = plunge.game()
	local s = game:scene("s")
	local got = {}
	function s.step(_self: any)
		game:send({ kind = "audio", id = "jump" })
	end
	function s.receive(_self: any, msg: any)
		table.insert(got, msg.kind)
	end
	game:step()
	game:step()
	local out = game:drain()
	t.eq(out, { { kind = "audio", id = "jump" }, { kind = "audio", id = "jump" } })
	t.eq(game:drain(), {})
	game:receive({ kind = "load", data = 1 })
	t.eq(got, { "load" })
	t.errors(function()
		game:send({ id = 1 } :: any)
	end, "kind")
end)

t.test("pad messages become input", function()
	local game = plunge.game({ actions = { jump = { "pad:a" } } })
	local s = game:scene("s")
	function s.step(self: any)
		self.jumped = self.jumped or self.input:pressed("jump")
	end
	game:receive({ kind = "pad", pad = 1, button = "a", down = 1 })
	game:receive({ kind = "pad", pad = 1, axis = "leftx", value = 0.25 })
	game:step()
	t.eq(game:current().jumped, true)
	t.eq(game.controls:padaxis("leftx"), 0.25)
end)

t.test("snapshot is plain data", function()
	local game = boxGame()
	game:input({ type = "keydown", key = "ArrowRight" })
	game:step()
	local s = game:current()
	local child = s:spawn("hat", { parent = s.box, x = 0, y = -10, tags = { "wearable" } })
	local snap = game:snapshot()
	t.eq(snap.tick, 1)
	t.eq(snap.scene, "s")
	t.eq(snap.stack, { "s" })
	t.eq(snap.seed, 1)
	t.eq(snap.rng, game.rng:state())
	t.eq(snap.input.held, { "right" })
	t.eq(snap.state, { box = s.box.id, sky = s.sky.id, pressedAt = -1, ticks = 1 })
	t.eq(#snap.entities, 3)
	local box, hat = snap.entities[1], snap.entities[3]
	t.eq(box.kind, "box")
	t.eq(box.x, 161)
	t.eq(box.children, { child.id })
	t.eq(box.rect, { w = 32, h = 16, fill = "#e04040" })
	t.eq(box.scene, "s")
	t.eq(box.layer, "world")
	t.eq(hat.parent, s.box.id)
	t.eq(hat.tags, { "wearable" })
	-- no functions or tables shared with live state
	local function check(v: any, depth: number)
		t.truthy(type(v) ~= "function", "function in snapshot")
		if type(v) == "table" then
			t.truthy(depth < 20, "cycle in snapshot")
			for _, x in v do
				check(x, depth + 1)
			end
		end
	end
	check(snap, 0)
end)

t.test("same seed and inputs give the same snapshot", function()
	local function run(): any
		local game = plunge.game({ seed = 9, actions = { go = { "g" } } })
		local s = game:scene("s")
		function s.step(self: any)
			if self.input:held("go") then
				self:spawn("p", { x = self.rng:int(0, 100), y = self.rng:float(0, 10) })
			end
		end
		for i = 1, 30 do
			if i % 7 == 0 then
				game:input({ type = if i % 14 == 0 then "keyup" else "keydown", key = "g" })
			end
			game:step()
		end
		return game:snapshot()
	end
	t.eq(run(), run())
end)

t.done()
