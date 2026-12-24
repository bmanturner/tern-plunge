--!strict
-- The UI adapter's HUD rendering (engine/tern/ui_main.luau) driven with a fake `ui` that keeps a real
-- element tree: every node kind, diffing by key, children order, removal, and HUD input events.
local t = require("./testkit")
local registry = require("../src/registry")
require("../src/menu")
local adapter = require("../tern/ui_main") :: any
local game = require("../../games/hello/main") :: any
t.guard(adapter)

-- A fake `ui` with an element tree: `el` on a live key, `insert` or `remove` of a missing key fail;
-- `remove` takes the whole subtree, like the DOM. Every call is logged as "<op> <key>".
local function fakeUI(): any
	local ui: any = {
		attrs = {},
		texts = {},
		cls = {},
		parents = {},
		kids = {},
		canvases = {},
		sliders = {},
		binds = {},
		focusLog = {},
		log = {},
		tick = nil,
	}
	local function detach(key: string)
		local p = ui.parents[key]
		local list = if p ~= nil then ui.kids[p] else nil
		local i = if list ~= nil then table.find(list, key) else nil
		if i ~= nil then
			table.remove(list, i)
		end
	end
	local function drop(key: string)
		local list = ui.kids[key]
		if list ~= nil then
			for _, child in table.clone(list) do
				drop(child)
			end
		end
		ui.kids[key] = nil
		detach(key)
		ui.parents[key] = nil
	end
	local function append(key: string, parent: string, before: string?)
		local list = ui.kids[parent]
		if list == nil then
			list = {}
			ui.kids[parent] = list
		end
		local i = if before ~= nil then table.find(list, before) else nil
		if i ~= nil then
			table.insert(list, i, key)
		else
			table.insert(list, key)
		end
	end
	ui.el = function(key: string, parent: string, _tag: string)
		assert(ui.parents[key] == nil, "el on a live key " .. key)
		ui.parents[key] = parent
		append(key, parent, nil)
		table.insert(ui.log, "el " .. key)
	end
	ui.insert = function(key: string, parent: string, before: string?)
		assert(ui.parents[key] ~= nil, "insert of a missing key " .. key)
		detach(key)
		ui.parents[key] = parent
		append(key, parent, before)
		table.insert(ui.log, "insert " .. key)
	end
	ui.remove = function(key: string)
		assert(ui.parents[key] ~= nil, "remove of a missing key " .. key)
		drop(key)
		table.insert(ui.log, "remove " .. key)
	end
	ui.text = function(key: string, value: string)
		ui.texts[key] = value
		table.insert(ui.log, "text " .. key)
	end
	ui.attr = function(key: string, name: string, value: string)
		ui.attrs[key .. " " .. name] = value
		table.insert(ui.log, "attr " .. key .. " " .. name)
	end
	ui.unset = function(key: string, name: string)
		ui.attrs[key .. " " .. name] = nil
		table.insert(ui.log, "unset " .. key .. " " .. name)
	end
	ui.classes = function(key: string, value: string)
		ui.cls[key] = value
		table.insert(ui.log, "classes " .. key)
	end
	ui.bind = function(key: string, name: string)
		ui.binds[key .. " " .. name] = true
	end
	ui.focus = function(key: string)
		table.insert(ui.focusLog, key)
	end
	ui.every = function(_ms: number, fn: any): number
		ui.tick = fn
		return 1
	end
	ui.canvas = function(key: string, items: { any })
		ui.canvases[key] = items
		table.insert(ui.log, "canvas " .. key)
	end
	ui.slider = function(key: string, opts: { [string]: any })
		ui.sliders[key] = opts
		table.insert(ui.log, "slider " .. key)
	end
	ui.scroll = function(_key: string, _l: number, _t: number) end
	ui.send = function(_key: string, _ev: string, _value: string) end
	return ui
end

-- Exactly n game steps, each followed by an adapter update (same host time: no clock advance) that
-- draws the frame.
local function steps(ui: any, model: any, n: number)
	for _ = 1, n do
		game:step()
		adapter.update(ui, model)
	end
end

local function ev(key: string, name: string, fields: { [string]: any }?): any
	local e: { [string]: any } = { key = key, ev = name, value = "" }
	if fields then
		for k, v in fields do
			e[k] = v
		end
	end
	return e
end

-- The logged calls since `from` that touch HUD node elements.
local function hudOps(ui: any, from: number): { string }
	local out = {}
	for i = from + 1, #ui.log do
		local op = ui.log[i]
		if string.find(op, " hud/", 1, true) then
			table.insert(out, op)
		end
	end
	return out
end

local function has(list: { string }, prefix: string): boolean
	for _, s in list do
		if string.sub(s, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

-- The `{type = "hud"}` events the game applied in its last step.
local function hudEvents(): { any }
	local out = {}
	for _, e in game.controls.applied do
		if e.type == "hud" then
			table.insert(out, e)
		end
	end
	return out
end

-- The test's HUD: a feature hook that calls `draw` for every scene (after the scene's own nodes).
local draw: any = function(_h: any, _scene: any) end
registry.feature({
	name = "hudtest",
	hud = function(scene: any, h: any, _state: any)
		draw(h, scene)
	end,
})

game.assets:add("atlas", "ui", {
	format = "plunge-atlas",
	version = 1,
	image = "tiles",
	imageWidth = 64,
	imageHeight = 32,
	tileWidth = 16,
	tileHeight = 16,
	columns = 4,
	count = 8,
	frames = { coin = { x = 48, y = 16, w = 8, h = 8 } },
})

local ui = fakeUI()
local model = { kind = "hello", t = 5000, hb = 0, boot = "vm1", q = {}, qn = 0 }
adapter.mount(ui, model)

local vol = 0.6
local hp, hpMax = 3, 5
local crtOn = true
local playOff = false

local function controls(h: any)
	h:panel("menu", { title = "Paused", sel = "play" }, function(g: any)
		g:button("play", "Play", { selected = true, disabled = playOff })
		g:toggle("crt", "CRT", crtOn)
		g:slider("vol", "Volume", vol)
	end)
end

draw = function(h: any)
	h:group("purse", { at = "top-right" }, function(g: any)
		g:icon("coin", "ui/coin")
		g:text("count", "x12")
	end)
	h:bar("hp", hp, hpMax, { at = "bottom-right", w = 30 })
	controls(h)
end

t.test("each kind becomes elements in its corner or container, in order, with mirrors", function()
	steps(ui, model, 1)
	t.eq(ui.parents["hud/purse"], "pl-hud-top-right")
	t.eq(ui.kids["hud/purse"], { "hud/coin", "hud/count" })
	t.eq(ui.cls["hud/purse"], "pl-node pl-group pl-box")
	t.eq(ui.cls["hud/count"], "pl-pill")
	t.eq(ui.texts["hud/count"], "x12")
	t.eq(ui.attrs["hud/count data-text"], "x12")

	t.eq(ui.cls["hud/coin"], "pl-node pl-icon")
	t.eq({ ui.attrs["hud/coin --w"], ui.attrs["hud/coin --h"] }, { "8", "8" })
	t.eq(ui.canvases["hud/coin"], {
		{ "transform", { 1, 0, 0, 1, 0, 0 }, { { "clip", 0, 0, 8, 8, { { "image", -48, -16, 64, 32, "tiles" } } } } },
	})

	t.eq(ui.cls["hud/hp"], "pl-node pl-bar")
	t.eq(ui.parents["hud/hp/~f"], "hud/hp")
	t.eq(ui.attrs["hud/hp/~f --f"], "0.6000")
	t.eq(ui.attrs["hud/hp data-value"], "3")
	t.eq(ui.attrs["hud/hp --w"], "30")

	t.eq(ui.parents["hud/menu"], "pl-hud-center")
	t.eq(ui.kids["hud/menu"], { "hud/menu/title", "hud/play", "hud/crt", "hud/vol" })
	t.eq(ui.cls["hud/menu"], "pl-node pl-panel pl-box")
	t.eq(ui.attrs["hud/menu data-sel"], "play")
	t.eq(ui.cls["hud/menu/title"], "pl-pill pl-title")
	t.eq(ui.texts["hud/menu/title"], "Paused")

	t.eq(ui.cls["hud/play"], "pl-node pl-button pl-click pl-sel")
	t.eq(ui.binds["hud/play click"], true)
	t.eq(ui.attrs["hud/play data-text"], "Play")
	t.eq(ui.cls["hud/crt"], "pl-node pl-toggle pl-click pl-on")
	t.eq(ui.attrs["hud/crt data-on"], "1")

	t.eq(ui.cls["hud/vol"], "pl-node pl-slider")
	t.eq(ui.kids["hud/vol"], { "hud/vol/~l", "hud/vol/~t" })
	t.eq(ui.texts["hud/vol/~l"], "Volume")
	t.eq(ui.attrs["hud/vol data-text"], "Volume")
	t.eq(ui.binds["hud/vol/~t change"], nil, "a native slider reports change by itself; binding it faults")
	local s = ui.sliders["hud/vol/~t"]
	t.eq({ s.label, s.value, s.disabled, #s.steps, s.steps[1], s.steps[11], s.steps[21] }, {
		"Volume",
		12,
		false,
		21,
		"0%",
		"50%",
		"100%",
	})
	t.eq(ui.attrs["hud/vol data-value"], "0.60")
end)

t.test("an unchanged frame makes no HUD calls; a new scale redraws icons", function()
	local n = #ui.log
	steps(ui, model, 2)
	t.eq(hudOps(ui, n), {})
	n = #ui.log
	adapter.event(ui, ev("pl-ss", "scroll", { clientWidth = 796, clientHeight = 959 }))
	t.eq(hudOps(ui, n), { "canvas hud/coin" })
	t.eq(ui.canvases["hud/coin"][1][2], { 2, 0, 0, 2, 0, 0 })
end)

t.test("a bar mirrors its raw value even when the fill fraction stays", function()
	hp, hpMax = 6, 10
	local n = #ui.log
	steps(ui, model, 1)
	t.eq(ui.attrs["hud/hp data-value"], "6")
	t.eq(ui.attrs["hud/hp/~f --f"], "0.6000")
	t.eq(hudOps(ui, n), { "attr hud/hp data-value" }, "the fill is not rewritten")
	hp = 5
	n = #ui.log
	steps(ui, model, 1)
	t.eq(ui.attrs["hud/hp data-value"], "5")
	t.eq(ui.attrs["hud/hp/~f --f"], "0.5000")
	t.eq(#hudOps(ui, n), 2)
end)

t.test("clicks and slider changes become {type = 'hud'} input events", function()
	adapter.event(ui, ev("hud/play", "click"))
	steps(ui, model, 1)
	t.eq(hudEvents(), { { type = "hud", key = "play", action = "click" } })
	adapter.event(ui, ev("hud/crt", "click"))
	steps(ui, model, 1)
	t.eq(hudEvents(), { { type = "hud", key = "crt", action = "change", value = false } }, "a toggle asks for the other state")

	local focused = #ui.focusLog
	adapter.event(ui, ev("hud/vol/~t", "change", { value = "5" }))
	t.eq(ui.focusLog[focused + 1], "stage", "the keys go back to the game")
	local n = #ui.log
	steps(ui, model, 1)
	t.eq(hudEvents(), { { type = "hud", key = "vol", action = "change", value = 0.25 } })
	t.eq(ui.sliders["hud/vol/~t"].value, 12, "the game kept 0.6: the slider is restated")
	t.truthy(has(hudOps(ui, n), "slider hud/vol/~t"))

	adapter.event(ui, ev("hud/vol/~t", "change", { value = "5" }))
	vol = 0.25
	n = #ui.log
	steps(ui, model, 1)
	t.eq(has(hudOps(ui, n), "slider "), false, "the game took the value: nothing to restate")
	t.eq(ui.attrs["hud/vol data-value"], "0.25")
	t.eq(ui.sliders["hud/vol/~t"].value, 12, "the call from before stands")

	playOff = true
	steps(ui, model, 1)
	t.eq(ui.cls["hud/play"], "pl-node pl-button pl-click pl-sel pl-dis")
	adapter.event(ui, ev("hud/play", "click"))
	steps(ui, model, 1)
	t.eq(hudEvents(), {}, "a disabled button sends nothing")
end)

t.test("children order follows the frame; removals take children first; kind and parent changes re-create", function()
	local order = { "a", "b", "c" }
	local cInGroup = false
	local aKind = "text"
	draw = function(h: any)
		for _, k in order do
			if k == "a" and aKind == "button" then
				h:button("a", "A", { at = "bottom-left" })
			elseif k == "c" and cInGroup then
				h:group("g", { at = "bottom-left" }, function(g: any)
					g:text("c", "c")
				end)
			else
				h:text(k, k, { at = "bottom-left" })
			end
		end
	end
	local n = #ui.log
	steps(ui, model, 1)
	for _, gone in { "hud/purse", "hud/coin", "hud/hp", "hud/hp/~f", "hud/menu", "hud/vol", "hud/vol/~t" } do
		t.eq(ui.parents[gone], nil, gone .. " removed")
	end
	t.eq(ui.kids["pl-hud-bottom-left"], { "hud/a", "hud/b", "hud/c" })
	t.eq(has(hudOps(ui, n), "insert "), false, "appends need no re-insert")

	order = { "c", "a", "b" }
	steps(ui, model, 1)
	t.eq(ui.kids["pl-hud-bottom-left"], { "hud/c", "hud/a", "hud/b" })

	order = { "a", "c" }
	steps(ui, model, 1)
	t.eq(ui.kids["pl-hud-bottom-left"], { "hud/a", "hud/c" })
	t.eq(ui.parents["hud/b"], nil)

	aKind = "button"
	steps(ui, model, 1)
	t.eq(ui.kids["pl-hud-bottom-left"], { "hud/a", "hud/c" }, "re-created in place")
	t.eq(ui.cls["hud/a"], "pl-node pl-button pl-click")
	t.eq(ui.texts["hud/a"], "A")

	cInGroup = true
	steps(ui, model, 1)
	t.eq(ui.kids["pl-hud-bottom-left"], { "hud/a", "hud/g" })
	t.eq(ui.parents["hud/c"], "hud/g")
	t.eq(ui.texts["hud/c"], "c")

	order = {}
	steps(ui, model, 1)
	t.eq(ui.kids["pl-hud-bottom-left"], {})
	t.eq(ui.parents["hud/c"], nil)
end)

t.test("a menu renders its selection into data-sel and pl-sel; a click selects and chooses", function()
	local menu: any = nil
	draw = function(_h: any, scene: any)
		menu = scene:menu("opts", { items = { { id = "a", text = "A" }, { id = "b", text = "B" } } })
	end
	steps(ui, model, 2) -- made in the first frame, drawn by the menu feature from the next
	t.eq(ui.attrs["hud/opts data-sel"], "a")
	t.eq(ui.cls["hud/opts/a"], "pl-node pl-button pl-click pl-sel")
	t.eq(ui.cls["hud/opts/b"], "pl-node pl-button pl-click")
	adapter.event(ui, ev("hud/opts/b", "click"))
	steps(ui, model, 1)
	t.eq(menu:selected(), "b")
	t.eq(menu:chosen(), { "b" })
	t.eq(ui.attrs["hud/opts data-sel"], "b")
	t.eq(ui.cls["hud/opts/b"], "pl-node pl-button pl-click pl-sel")
	menu:hide()
	steps(ui, model, 1)
	t.eq(ui.parents["hud/opts"], nil)
end)

t.done()
