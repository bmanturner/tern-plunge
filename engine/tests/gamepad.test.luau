--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local gamepad = require("../src/gamepad")

t.guard(gamepad)

local ACTIONS = {
	left = { "ArrowLeft", "pad:left", "pad:lx-" },
	right = { "ArrowRight", "pad:right", "pad:lx+" },
	up = { "ArrowUp", "pad:ly-" },
	down = { "ArrowDown", "pad:ly+" },
	jump = { " ", "pad:a" },
}

local function newGame(extra: { [string]: any }?): any
	local cfg: { [string]: any } = { actions = ACTIONS }
	if extra then
		for k, v in extra do
			cfg[k] = v
		end
	end
	return plunge.game(cfg)
end

local function axis(game: any, name: string, value: number, pad: number?)
	game:receive({ kind = "pad", pad = pad or 0, axis = name, value = value })
end

local function button(game: any, name: string, down: boolean, pad: number?)
	game:receive({ kind = "pad", pad = pad or 0, button = name, down = down })
end

local function audioLines(game: any): { string }
	local out = {}
	for _, m in game:drain() do
		if m.kind == "audio" then
			table.insert(out, m.line)
		end
	end
	return out
end

t.test("a stick drives input:axis with analog values", function()
	local game = newGame({ gamepad = { deadzone = 0.2 } })
	local input = game.controls
	axis(game, "lx", 0.6) -- (0.6 - 0.2) / 0.8 = 0.5
	game:step()
	t.near(input:axis("left", "right"), 0.5)
	axis(game, "lx", -1)
	game:step()
	t.near(input:axis("left", "right"), -1)
	axis(game, "lx", 0)
	axis(game, "ly", 0.6)
	game:step()
	t.near(input:axis("up", "down"), 0.5, 1e-6, "stick y positive is down")
	t.near(input:axis("left", "right"), 0)
end)

t.test("radial deadzone for sticks", function()
	local game = newGame({ gamepad = { deadzone = 0.2 } })
	local input = game.controls
	axis(game, "lx", 0.1)
	axis(game, "ly", 0.1)
	game:step()
	local x, y = input:stick("left")
	t.eq({ x, y }, { 0, 0 }, "inside the circle")
	t.eq(input:axis("left", "right"), 0)
	-- 0.1 alone would be inside an axial deadzone; the stick's length (≈ 0.51) is past the radial one.
	axis(game, "ly", 0.5)
	game:step()
	x, y = input:stick("left")
	t.truthy(x > 0, "the small x component survives with a deflected y")
	t.truthy(y > 0)
	-- Full deflection reads 1, direction kept.
	axis(game, "lx", 0.6)
	axis(game, "ly", 0.8)
	game:step()
	x, y = input:stick("left", 0)
	t.near(x, 0.6)
	t.near(y, 0.8)
	t.eq({ input:stick("right") }, { 0, 0 })
	t.eq({ input:stick("left", 3) }, { 0, 0 }, "an unknown pad reads 0")
	t.errors(function()
		input:stick("middle")
	end, "left")
end)

t.test("stick() without a pad picks the most deflected one", function()
	local game = newGame({ gamepad = { deadzone = 0 } })
	axis(game, "lx", 0.3, 0)
	axis(game, "lx", -0.9, 1)
	game:step()
	local x = game.controls:stick("left")
	t.near(x, -0.9)
	t.near(game.controls:axis("left", "right"), -0.9, 1e-6, "any-pad bindings take the strongest pad")
end)

t.test("a stick presses like a button past the threshold", function()
	local game = newGame()
	local input = game.controls
	axis(game, "lx", 0.45)
	game:step()
	t.eq(input:held("right"), false, "below the default threshold 0.5")
	axis(game, "lx", 0.6)
	game:step()
	t.eq(input:pressed("right"), true)
	t.eq(input:held("right"), true)
	t.eq(input:keyHeld("pad:lx+"), true)
	axis(game, "lx", 0.42) -- above the release point (0.4): no chatter
	game:step()
	t.eq(input:held("right"), true)
	t.eq(input:released("right"), false)
	axis(game, "lx", 0.3)
	game:step()
	t.eq(input:held("right"), false)
	t.eq(input:released("right"), true)
	axis(game, "lx", -0.7)
	game:step()
	t.eq(input:pressed("left"), true)

	local strict = newGame({ gamepad = { threshold = 0.8 } })
	axis(strict, "lx", 0.7)
	strict:step()
	t.eq(strict.controls:held("right"), false, "custom threshold")
	axis(strict, "lx", 0.85)
	strict:step()
	t.eq(strict.controls:pressed("right"), true)
	t.errors(function()
		newGame({ gamepad = { threshold = 2 } })
	end, "threshold")
end)

t.test("keys and stick combine: the larger magnitude wins", function()
	local game = newGame({ gamepad = { deadzone = 0 } })
	local input = game.controls
	game:input({ type = "keydown", key = "ArrowRight" })
	axis(game, "lx", -0.5)
	game:step()
	t.eq(input:axis("left", "right"), 1, "the key's full 1 beats the stick's -0.5")
	game:input({ type = "keyup", key = "ArrowRight" })
	game:step()
	t.near(input:axis("left", "right"), -0.5)
	game:input({ type = "keydown", key = "ArrowLeft" })
	axis(game, "lx", 0.3)
	game:step()
	t.eq(input:axis("left", "right"), -1)
	button(game, "right", true) -- d-pad is digital: left key and right d-pad cancel
	game:step()
	t.near(input:axis("left", "right"), 0.3, 1e-6, "digital cancels to 0, the stick's 0.3 is larger")
end)

t.test("press and release from a pad inside one step register both edges", function()
	local game = newGame()
	local input = game.controls
	button(game, "a", true)
	button(game, "a", false)
	game:step()
	t.eq(input:pressed("jump"), true)
	t.eq(input:released("jump"), true)
	t.eq(input:held("jump"), false)
	axis(game, "lx", 0.9)
	axis(game, "lx", 0)
	game:step()
	t.eq(input:pressed("right"), true)
	t.eq(input:released("right"), true)
	t.eq(input:held("right"), false)
	t.eq(input:axis("left", "right"), 0)
	game:step()
	t.eq(input:pressed("right"), false)
	t.eq(input:released("right"), false)
end)

t.test("connect and disconnect tracking, from helper lines and pad messages", function()
	local game = newGame()
	local s = game:scene("s")
	function s.enter(self: any)
		self.log = {}
	end
	function s.onPad(self: any, n: number, connected: boolean, name: string)
		table.insert(self.log, `{n} {connected} {name}`)
	end
	game:step()
	game:receive({ kind = "helper", line = "pad 0 connected Xbox Wireless Controller" })
	t.eq(game.pads[0], nil, "applies at the next step")
	game:step()
	t.eq(game.pads[0], { name = "Xbox Wireless Controller", connected = true })
	t.eq(game.controls.applied[1].type, "padconnected")
	button(game, "a", true)
	axis(game, "lx", 0.9)
	game:step()
	t.eq(game.controls:held("jump"), true)
	t.eq(game.controls:held("right"), true)
	game:receive({ kind = "pad", pad = 0, connected = false })
	game:step()
	t.eq(game.pads[0], { name = "Xbox Wireless Controller", connected = false })
	t.eq(game.controls:held("jump"), false, "a disconnect releases the pad's buttons")
	t.eq(game.controls:released("jump"), true)
	t.eq(game.controls:held("right"), false, "… and its stick buttons")
	t.eq(game.controls:axis("left", "right"), 0, "… and zeroes its sticks")
	t.eq(game.controls:padaxis("lx", 0), 0)
	game:receive({ kind = "pad", pad = 1, connected = true, name = "Pro Controller" })
	game:receive({ kind = "helper", line = "pad 2 connected" })
	game:receive({ kind = "helper", line = "pad 1 disconnected" })
	game:receive({ kind = "helper", line = "pong 3" })
	game:step()
	t.eq(game.pads[1], { name = "Pro Controller", connected = false })
	t.eq(game.pads[2], { name = "gamepad", connected = true })
	t.eq(game:current().log, {
		"0 true Xbox Wireless Controller",
		"0 false Xbox Wireless Controller",
		"1 true Pro Controller",
		"2 true gamepad",
		"1 false Pro Controller",
	})
	t.eq(game:snapshot().features.gamepad.pads, {
		{ pad = 0, name = "Xbox Wireless Controller", connected = false },
		{ pad = 1, name = "Pro Controller", connected = false },
		{ pad = 2, name = "gamepad", connected = true },
	})
end)

t.test("lastDevice follows deliberate input", function()
	local game = newGame()
	local input = game.controls
	t.eq(input:lastDevice(), "keyboard")
	button(game, "a", true)
	game:step()
	t.eq(input:lastDevice(), "pad")
	game:input({ type = "keydown", key = " " })
	game:step()
	t.eq(input:lastDevice(), "keyboard")
	button(game, "a", false) -- a release is not a deliberate use
	game:step()
	t.eq(input:lastDevice(), "keyboard")
	axis(game, "lx", 0.05) -- drift inside the deadzone
	game:step()
	t.eq(input:lastDevice(), "keyboard")
	game:input({ type = "pointermove", x = 10, y = 10 })
	game:step()
	t.eq(input:lastDevice(), "pointer")
	axis(game, "lx", 0.7)
	game:step()
	t.eq(input:lastDevice(), "pad")
	t.eq(game:snapshot().features.gamepad.lastDevice, "pad")
end)

t.test("pads on is sent once, only when a pad is bound", function()
	local game = newGame()
	t.eq(audioLines(game), { "pads on" })
	game:step()
	game.controls:bind("fire", { "pad:x" })
	t.eq(audioLines(game), {}, "not again")

	local keys = plunge.game({ actions = { left = { "ArrowLeft" } } })
	keys:step()
	t.eq(audioLines(keys), {}, "no pad binding, no request")
	keys.controls:bind("jump", { " " })
	t.eq(audioLines(keys), {})
	keys.controls:bind("jump", { " ", "pad2:a" })
	t.eq(audioLines(keys), { "pads on" }, "a pad binding added later asks then")
	keys.controls:bind("fire", { "pad:lx+" })
	t.eq(audioLines(keys), {})
end)

t.test("a new helper process gets pads on again; the old one's controllers go away", function()
	local game = newGame()
	local s = game:scene("s")
	function s.enter(self: any)
		self.log = {}
	end
	function s.onPad(self: any, n: number, connected: boolean, _name: string)
		table.insert(self.log, `{n} {connected}`)
	end
	t.eq(audioLines(game), { "pads on" })
	game:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(audioLines(game), {}, "the first helper got the request already")
	game:receive({ kind = "helper", line = "pad 0 connected Pad" })
	button(game, "a", true)
	game:step()
	t.eq(game.controls:held("jump"), true)
	game:receive({ kind = "helper", line = "exit 1" })
	game:step()
	t.eq(game.pads[0].connected, false)
	t.eq(game.controls:released("jump"), true)
	game:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(audioLines(game), { "pads on" })
	game:receive({ kind = "helper", line = "pad 0 connected Pad" })
	game:step()
	t.eq(game.pads[0].connected, true)
	-- A restart without an `exit` line (hot reload of the helper): the same, ready alone suffices.
	game:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(audioLines(game), { "pads on" })
	game:step()
	t.eq(game.pads[0].connected, false)
	t.eq(game:current().log, { "0 true", "0 false", "0 true", "0 false" })

	local keys = plunge.game({ actions = { left = { "ArrowLeft" } } })
	keys:receive({ kind = "helper", line = "ready 0.1.0" })
	keys:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(audioLines(keys), {}, "nothing bound, nothing asked")
end)

t.test("a repeated connect starts the pad from rest; onPad hears only changes", function()
	local game = newGame()
	local s = game:scene("s")
	function s.enter(self: any)
		self.calls = 0
	end
	function s.onPad(self: any)
		self.calls += 1
	end
	game:receive({ kind = "helper", line = "pad 0 connected Pad" })
	button(game, "a", true)
	axis(game, "lx", 0.9)
	game:step()
	t.eq(game.controls:held("jump"), true)
	game:receive({ kind = "helper", line = "pad 0 connected Pad" }) -- e.g. after `pads on` was sent again
	game:step()
	t.eq(game.controls:held("jump"), false, "the helper reports held buttons again after a connect")
	t.eq(game.controls:held("right"), false)
	t.eq({ game.controls:stick("left") }, { 0, 0 })
	t.eq(game:current().calls, 1)
end)

local function restoreGame(): any
	local game = newGame()
	local s = game:scene("s")
	function s.enter(self: any)
		self.x = 0
	end
	function s.step(self: any)
		self.x += self.input:axis("left", "right")
		if self.input:pressed("right") then
			self.presses = (self.presses or 0) + 1
		end
	end
	return game
end

local function view(snap: any): any
	return { tick = snap.tick, state = snap.state, input = snap.input, gamepad = snap.features.gamepad }
end

t.test("restore rebuilds pads, sticks and stick buttons; both games then step alike", function()
	local a = restoreGame()
	a:receive({ kind = "helper", line = "pad 0 connected Pad" })
	a:receive({ kind = "helper", line = "pad 1 connected Other" })
	a:step()
	axis(a, "lx", 0.9, 0)
	axis(a, "ly", 0.3, 0)
	button(a, "a", true, 1)
	a:step()
	a:receive({ kind = "pad", pad = 1, connected = false })
	a:step()
	local snap = a:snapshot()
	local b = restoreGame()
	b:restore(snap)
	t.eq(view(b:snapshot()), view(snap))
	t.eq(b.pads, a.pads)
	t.eq({ b.controls:stick("left") }, { a.controls:stick("left") })
	t.eq(b.controls:lastDevice(), "pad")
	for _, g in { a, b } do
		axis(g, "lx", 0.2, 0) -- below the release point: the restored stick button releases
		g:step()
		t.eq(g.controls:released("right"), true)
		axis(g, "lx", 0.8, 0)
		g:input({ type = "blur" })
		g:step()
		axis(g, "lx", 1, 0)
		g:step()
	end
	t.eq(view(b:snapshot()), view(a:snapshot()))
end)

t.test("restart keeps controllers, clears sticks and the last device", function()
	local game = newGame()
	game:receive({ kind = "helper", line = "pad 0 connected Pad" })
	axis(game, "lx", 0.9)
	game:step()
	t.eq(game.controls:held("right"), true)
	game:restart()
	game:step()
	t.eq(game.controls:held("right"), false)
	t.eq({ game.controls:stick("left") }, { 0, 0 })
	t.eq(game.controls:axis("left", "right"), 0)
	t.eq(game.controls:lastDevice(), "keyboard")
	t.eq(game.pads[0], { name = "Pad", connected = true })
	axis(game, "lx", 0.9)
	game:step()
	t.eq(game.controls:pressed("right"), true, "stick buttons work again")
end)

t.test("blur releases stick buttons; standalone attach", function()
	local input = plunge.input.new({ right = { "pad:lx+" } })
	gamepad.attach(input, { deadzone = 0 })
	input:apply({ type = "padaxis", pad = 0, axis = "lx", value = 0.9 })
	t.eq(input:held("right"), true)
	t.near(input:axis("right", "right"), 0, 1e-6)
	input:push({ type = "blur" })
	input:begin()
	t.eq(input:held("right"), false)
	t.eq(input:released("right"), true)
	t.near((input:stick("left")), 0.9, 1e-6, "the analog value stays (the helper reports only changes)")
	input:push({ type = "padaxis", pad = 0, axis = "lx", value = 0.8 })
	input:begin()
	t.eq(input:pressed("right"), true, "the next report presses again")
	t.errors(function()
		gamepad.attach(input)
	end, "already")
end)

t.done()
