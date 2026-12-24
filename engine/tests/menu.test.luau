--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/menu")

local ACTIONS = {
	up = { "ArrowUp" },
	down = { "ArrowDown" },
	left = { "ArrowLeft" },
	right = { "ArrowRight" },
	confirm = { "Enter" },
	back = { "Escape" },
}

local function items(): { any }
	return {
		{ id = "start", text = "Start" },
		{ id = "cont", text = "Continue", disabled = true },
		{ id = "crt", text = "CRT", toggle = true, value = true },
		{ id = "vol", text = "Volume", slider = true, value = 0.6 },
		{ id = "quit", text = "Quit" },
	}
end

-- A game whose title scene makes menu "main" in enter (extra options merged in) and logs, each step,
-- what the menu reports. Returns the run (one step done) and the scene.
local function setup(extra: { [string]: any }?): (any, any)
	local game = plunge.game({ actions = ACTIONS })
	local title: any = game:scene("title")
	title.enter = function(self: any)
		local opts: { [string]: any } = { items = items(), title = "Plunge" }
		if extra then
			for k, v in extra do
				opts[k] = v
			end
		end
		self.main = self:menu("main", opts)
		self.chosen = {}
		self.changed = {}
		self.backs = 0
	end
	title.step = function(self: any)
		for _, id in self.main:chosen() do
			table.insert(self.chosen, id)
		end
		for _, id in self.main:changed() do
			table.insert(self.changed, id)
		end
		if self.main:back() then
			self.backs += 1
		end
	end
	local run = plunge.headless(game)
	run:steps(1)
	return run, run:scene()
end

local function sel(sc: any): string?
	return sc.main:selected()
end

t.test("the first usable item starts selected; the panel lists the items with the selection marked", function()
	local run, sc = setup({ items = {
		{ id = "cont", text = "Continue", disabled = true },
		{ id = "start", text = "Start" },
	} })
	t.eq(sel(sc), "start")
	local panel = run:frame().hud[1]
	t.eq(panel.kind, "panel")
	t.eq(panel.key, "main")
	t.eq(panel.at, "center")
	t.eq(panel.sel, "start")
	t.eq(panel.children[1], { kind = "text", key = "main/title", text = "Plunge", class = "pl-title" })
	t.eq(panel.children[2], { kind = "button", key = "main/cont", text = "Continue", disabled = true })
	t.eq(panel.children[3], { kind = "button", key = "main/start", text = "Start", selected = true })
end)

t.test("toggles and sliders draw as their HUD kinds", function()
	local run = setup()
	local kids = run:frame().hud[1].children
	t.eq(kids[4], { kind = "toggle", key = "main/crt", text = "CRT", on = true })
	t.eq(kids[5], { kind = "slider", key = "main/vol", text = "Volume", value = 0.6, steps = 20 })
end)

t.test("down and up move over disabled items and wrap around", function()
	local run, sc = setup()
	t.eq(sel(sc), "start")
	run:tap("down"):steps(1)
	t.eq(sel(sc), "crt", "skips the disabled Continue")
	run:tap("down"):tap("down"):steps(1)
	t.eq(sel(sc), "quit")
	run:tap("down"):steps(1)
	t.eq(sel(sc), "start", "wraps to the top")
	run:tap("up"):steps(1)
	t.eq(sel(sc), "quit", "wraps to the bottom")
end)

t.test("without wrap the selection stops at the ends", function()
	local run, sc = setup({ wrap = false })
	run:tap("up"):steps(1)
	t.eq(sel(sc), "start")
	for _ = 1, 6 do
		run:tap("down"):steps(1)
	end
	t.eq(sel(sc), "quit")
end)

t.test("a held key repeats after the delay, then at the rate", function()
	local run, sc = setup({ items = {
		{ id = "a" },
		{ id = "b" },
		{ id = "c" },
		{ id = "d" },
		{ id = "e" },
	}, wrap = false })
	run:press("down"):steps(1)
	t.eq(sel(sc), "b", "moves on the press")
	run:steps(23)
	t.eq(sel(sc), "b", "nothing during the 0.4 s delay")
	run:steps(1)
	t.eq(sel(sc), "c", "first repeat 24 steps (0.4 s) after the press")
	run:steps(5)
	t.eq(sel(sc), "c")
	run:steps(1)
	t.eq(sel(sc), "d", "then every 6 steps (0.1 s)")
	run:release("down"):steps(10)
	t.eq(sel(sc), "d", "a release stops it")
	run:press("down"):steps(1)
	t.eq(sel(sc), "e", "a new press moves at once")
	run:release("down"):steps(1)
end)

t.test("custom delay and rate in seconds", function()
	local run, sc = setup({ items = { { id = "a" }, { id = "b" }, { id = "c" } }, delay = 0.1, rate = 0.05, wrap = false })
	run:press("down"):steps(1)
	t.eq(sel(sc), "b")
	run:steps(6)
	t.eq(sel(sc), "c")
	run:release("down"):steps(1)
end)

t.test("select chooses plain items during that step's step()", function()
	local run, sc = setup()
	run:tap("confirm")
	t.eq(sc.chosen, { "start" })
	t.eq(sc.main:chosen(), { "start" })
	run:steps(1)
	t.eq(sc.main:chosen(), {}, "only for one step")
	t.eq(sc.chosen, { "start" })
end)

t.test("toggles flip on select and on left/right; they report changes, not choices", function()
	local run, sc = setup()
	sc.main:select("crt")
	run:tap("confirm")
	t.eq(sc.main:value("crt"), false)
	t.eq(sc.changed, { "crt" })
	t.eq(sc.chosen, {})
	run:steps(1):tap("right")
	t.eq(sc.main:value("crt"), true)
	run:steps(1):tap("left")
	t.eq(sc.main:value("crt"), false)
	t.eq(sc.changed, { "crt", "crt", "crt" })
end)

t.test("sliders step on left/right with repeat and stay within 0..1", function()
	local run, sc = setup()
	sc.main:select("vol")
	run:tap("right")
	t.eq(sc.main:value("vol"), 0.7)
	run:steps(1):tap("left"):steps(1):tap("left")
	t.eq(sc.main:value("vol"), 0.5)
	run:press("right"):steps(40) -- moves at held steps 1, 25, 31 and 37
	t.eq(sc.main:value("vol"), 0.9)
	run:steps(6)
	t.eq(sc.main:value("vol"), 1)
	run:steps(12)
	t.eq(sc.main:value("vol"), 1, "clamped")
	run:release("right"):steps(1)
	run:tap("confirm")
	t.eq(sc.chosen, {}, "select on a slider chooses nothing")
end)

t.test("back is reported for the step it is pressed in", function()
	local run, sc = setup()
	run:tap("back")
	t.eq(sc.backs, 1)
	t.eq(sc.main:back(), true)
	run:steps(1)
	t.eq(sc.main:back(), false)
end)

t.test("HUD events: clicks choose and select, changes set toggles and sliders", function()
	local run, sc = setup()
	run:input({ type = "hud", key = "main/quit", action = "click" }):steps(1)
	t.eq(sc.chosen, { "quit" })
	t.eq(sel(sc), "quit", "the selection follows the click")
	run:input({ type = "hud", key = "main/vol", action = "change", value = 0.25 }):steps(1)
	t.eq(sc.main:value("vol"), 0.25)
	t.eq(sel(sc), "vol")
	run:input({ type = "hud", key = "main/crt", action = "change", value = false }):steps(1)
	t.eq(sc.main:value("crt"), false)
	run:input({ type = "hud", key = "main/crt", action = "click" }):steps(1)
	t.eq(sc.main:value("crt"), true, "a click on a toggle flips it")
	t.eq(sc.changed, { "vol", "crt", "crt" })
	run:input({ type = "hud", key = "main/cont", action = "click" }):steps(1)
	t.eq(sc.chosen, { "quit" }, "disabled items ignore clicks")
	t.eq(sel(sc), "crt")
	run:input({ type = "hud", key = "other/start", action = "click" }):steps(1)
	t.eq(sc.chosen, { "quit" }, "events for other nodes are not the menu's")
end)

t.test("scene:hudClicked and scene:hudChanged read this step's HUD events", function()
	local game = plunge.game()
	local s: any = game:scene("s")
	s.step = function(self: any)
		self.clicked = self:hudClicked("play")
		self.vol = self:hudChanged("vol")
	end
	local run = plunge.headless(game)
	run:steps(1)
	local sc = run:scene()
	t.eq({ sc.clicked, sc.vol }, { false, nil })
	run:input({ type = "hud", key = "play", action = "click" })
	run:input({ type = "hud", key = "vol", action = "change", value = 0.2 })
	run:input({ type = "hud", key = "vol", action = "change", value = 0.3 }):steps(1)
	t.eq({ sc.clicked, sc.vol }, { true, 0.3 })
	run:steps(1)
	t.eq({ sc.clicked, sc.vol }, { false, nil })
end)

t.test("the snapshot holds each menu's selection and values", function()
	local run, sc = setup()
	run:tap("down"):steps(1)
	local snap = run:snapshot()
	local m = snap.features.menu.title.main
	t.eq({ m.selected, m.index, m.visible, m.values }, { "crt", 3, true, { crt = true, vol = 0.6 } })
	t.eq(snap.state.main.index, 3, "a menu kept in a scene field shows as plain data")
	t.eq(sc.main.items[1].text, "Start")
end)

t.test("restore brings menus back live: selection, values, visibility, held-key repeat, scene fields", function()
	local a, sc = setup({ delay = 0.2 })
	sc:menu("extra", { items = { { id = "x" } }, visible = false, at = "top-left", y = 9 })
	a:tap("down"):steps(1)
	sc.main:select("vol")
	a:tap("left"):steps(1)
	a:press("down"):steps(5) -- held: the repeat timer is running
	local snap = a:snapshot()

	local b = setup()
	b.game:restore(snap)
	t.eq(b:snapshot().features.menu, snap.features.menu)
	t.eq(b:snapshot().state, snap.state)
	local live = b:scene()
	t.eq(live.main:selected(), "quit")
	t.eq(live.main:value("vol"), 0.5)
	t.truthy(live.main == live:menu("main"), "the scene field is the live menu again")
	t.eq(live:menu("extra").visible, false)
	t.eq(live:menu("extra").y, 9)

	a:steps(12):release("down"):steps(1):tap("confirm")
	b:steps(12):release("down"):steps(1):tap("confirm")
	t.eq(b:snapshot().features.menu, a:snapshot().features.menu, "stepping on stays identical")
	t.eq(live.chosen, sc.chosen)
	t.eq(#b:frame().hud, 1, "the hidden menu stays hidden")
end)

t.test("x and y offset the menu's panel like any HUD node", function()
	local run, sc = setup({ at = "top", x = 4, y = 12 })
	local panel = run:frame().hud[1]
	t.eq({ panel.at, panel.x, panel.y }, { "top", 4, 12 })
	sc.main.y = 20
	t.eq(run:frame().hud[1].y, 20)
	t.errors(function()
		sc:menu("bad", { y = "low" })
	end, "y must be a number")
end)

t.test("a hidden menu draws nothing and ignores input", function()
	local run, sc = setup()
	sc.main:hide()
	run:tap("down"):steps(1)
	t.eq(sel(sc), "start")
	t.eq(#run:frame().hud, 0)
	sc.main:show()
	run:tap("down"):steps(1)
	t.eq(sel(sc), "crt")
	t.eq(#run:frame().hud, 1)
end)

t.test("items can change: setItems keeps the selection, item() edits one in place", function()
	local run, sc = setup()
	sc.main:select("quit")
	sc.main:setItems({ { id = "new" }, { id = "quit", text = "Leave" } })
	t.eq(sc.main.index, 2)
	t.eq(sc.main.items[1].text, "new", "the text defaults to the id")
	sc.main:item("new").disabled = true
	run:tap("up"):steps(1)
	t.eq(sel(sc), "quit", "the only usable item")
	sc.main:set("quit", 5)
	t.eq(sc.main:value("quit"), 5)
	t.eq(sc.main:item("nope"), nil)
	t.errors(function()
		sc.main:select("nope")
	end, "no item \"nope\"")
end)

t.test("the same key returns the same menu; bad options are errors", function()
	local _, sc = setup()
	t.truthy(sc:menu("main") == sc.main)
	t.errors(function()
		sc:menu("dup", { items = { { id = "a" }, { id = "a" } } })
	end, "used twice")
	t.errors(function()
		sc:menu("noid", { items = { { text = "x" } } })
	end, "non-empty string id")
	t.errors(function()
		sc:menu("act", { up = "jump" })
	end, "not an action")
	t.errors(function()
		sc:menu("both", { items = { { id = "x", toggle = true, slider = true } } })
	end, "both")
	t.errors(function()
		sc:menu(5 :: any)
	end, "string key")
end)

t.test("actions default to up/down/left/right/confirm/back when the game has them; false turns one off", function()
	local _, sc = setup()
	t.eq(sc.main.actions, { up = "up", down = "down", left = "left", right = "right", select = "confirm", back = "back" })
	local m = sc:menu("other", { items = { { id = "a" } }, back = false, select = "back" })
	t.eq(m.actions.back, nil)
	t.eq(m.actions.select, "back")
	local game = plunge.game()
	game:scene("s")
	local run = plunge.headless(game)
	run:steps(1)
	t.eq(run:scene():menu("m").actions, {}, "no actions: pointer only")
end)

t.done()
