--!strict
-- The UI adapter (engine/tern/ui_main.luau) driven with a fake `ui` and hand-made host models: the
-- heartbeat clock, pane fit, drawing, HUD mirrors, the focus relay and the model queue.
local t = require("./testkit")
local codec = require("../tern/codec")
local adapter = require("../tern/ui_main") :: any
local game = require("../../games/hello/main") :: any
t.guard(adapter)

type Fake = {
	attrs: { [string]: any },
	texts: { [string]: any },
	cls: { [string]: string },
	parents: { [string]: any },
	canvases: { [string]: { any } },
	sends: { string },
	focusLog: { string },
	scrolls: { string },
	tick: any,
	[string]: any,
}

local function fakeUI(): Fake
	local ui: Fake = {
		attrs = {},
		texts = {},
		cls = {},
		parents = {},
		canvases = {},
		sends = {},
		focusLog = {},
		scrolls = {},
		tick = nil,
	}
	ui.el = function(key: string, parent: string, _tag: string)
		ui.parents[key] = parent
	end
	ui.text = function(key: string, value: string)
		ui.texts[key] = value
	end
	ui.attr = function(key: string, name: string, value: string)
		ui.attrs[key .. " " .. name] = value
	end
	ui.unset = function(key: string, name: string)
		ui.attrs[key .. " " .. name] = nil
	end
	ui.classes = function(key: string, value: string)
		ui.cls[key] = value
	end
	ui.bind = function(_key: string, _ev: string) end
	ui.focus = function(key: string)
		table.insert(ui.focusLog, key)
	end
	ui.every = function(_ms: number, fn: any): number
		ui.tick = fn
		return 1
	end
	ui.canvas = function(key: string, items: { any })
		ui.canvases[key] = items
	end
	ui.remove = function(key: string)
		ui.parents[key] = nil
	end
	ui.scroll = function(key: string, _l: number, _t: number)
		table.insert(ui.scrolls, key)
	end
	ui.send = function(_key: string, ev: string, value: string)
		assert(ev == "msg")
		table.insert(ui.sends, value)
	end
	return ui
end

local STEP = 1000 / 60

local function host(): any
	return { kind = "hello", t = 5000, hb = 0, boot = "vm1", q = {}, qn = 0 }
end

-- n heartbeats of one 60 Hz step each.
local function beats(ui: Fake, model: any, n: number)
	for _ = 1, n do
		model.t += STEP
		model.hb += 1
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

-- Answers a pending relay (the focus event of the span the adapter focused).
local function answer(ui: Fake)
	local span = ui.focusLog[#ui.focusLog]
	adapter.event(ui, ev(span, "focus"))
end

-- n heartbeats in a pane that has focus: each relay the adapter asks for arrives (an unanswered relay
-- means focus left, and the game would auto-pause).
local function live(ui: Fake, model: any, n: number)
	for _ = 1, n do
		beats(ui, model, 1)
		answer(ui)
	end
end

local function hudText(ui: Fake, key: string): string?
	return ui.attrs["hud/" .. key .. " data-text"]
end

-- The box's x as the HUD shows it.
local function xOf(ui: Fake): number
	return tonumber(string.match(hudText(ui, "x") or "", "^x=(%-?%d+)$")) or -1
end

local ui = fakeUI()
local model = host()
adapter.mount(ui, model)

t.test("mount builds the stage, focuses a relay span and arms the size sensors", function()
	t.eq(ui.parents["pl-ra"], "stage")
	t.eq(ui.parents["pl-rb"], "stage")
	t.eq(ui.focusLog[1], "pl-ra")
	t.truthy(table.find(ui.scrolls, "pl-sc") and table.find(ui.scrolls, "pl-ss"), "both sensors armed")
	t.eq(ui.attrs["stage data-fit"], "0x0@1")
	t.eq(ui.attrs["stage data-kind"], "hello")
	t.truthy(ui.tick ~= nil, "the watchdog runs")
end)

t.test("a sensor scroll fits the game box at a whole scale and redraws inside one scale transform", function()
	beats(ui, model, 1) -- the first step enters the start scene
	local before = #ui.scrolls
	adapter.event(ui, ev("pl-ss", "scroll", { clientWidth = 796, clientHeight = 959 }))
	t.eq(ui.attrs["stage data-fit"], "796x959@2")
	t.eq(ui.attrs["game --s"], "2")
	t.eq(ui.attrs["game --ox"], "78px")
	t.eq(ui.attrs["game --oy"], "299px")
	t.eq(#ui.scrolls, before + 2, "re-armed after the change")
	local root = ui.canvases["cv:world:1"]
	t.eq(#root, 1)
	t.eq(root[1][1], "transform")
	t.eq(root[1][2], { 2, 0, 0, 2, 0, 0 })
	adapter.event(ui, ev("pl-sc", "scroll", { clientWidth = 796, clientHeight = 959 }))
	t.eq(#ui.scrolls, before + 2, "no re-arm without a change")
end)

t.test("heartbeats advance the game by host time: 60 beats of 16.7 ms = 60 steps", function()
	local tick0 = game.tick
	live(ui, model, 60)
	t.near(game.tick - tick0, 60, 1)
	t.eq(ui.attrs["stage data-tick"], tostring(game.tick))
	t.eq(hudText(ui, "x"), "x=160")
	-- an update with the same t (a queue change) does not step
	local tick1 = game.tick
	adapter.update(ui, model)
	t.eq(game.tick, tick1)
end)

t.test("keys reach the game; a real blur releases them", function()
	adapter.event(ui, ev("stage", "keydown", { value = "ArrowRight" }))
	beats(ui, model, 10)
	t.near(xOf(ui), 180, 1)
	adapter.event(ui, ev("pl-ra", "blur")) -- no relay in flight: focus really left
	local x0 = xOf(ui)
	beats(ui, model, 10)
	t.eq(xOf(ui), x0, "released before the next step: no step ran with the key held")
	adapter.event(ui, ev("stage", "keyup", { value = "ArrowRight" }))
end)

t.test("a blur followed by a focus inside the instance is no blur", function()
	adapter.event(ui, ev("stage", "focus"))
	adapter.event(ui, ev("stage", "keydown", { value = "ArrowRight" }))
	beats(ui, model, 1)
	adapter.event(ui, ev("stage", "blur"))
	adapter.event(ui, ev("hud/x", "focus")) -- focus moved to another element of the instance
	local x0 = xOf(ui)
	beats(ui, model, 3)
	t.near(xOf(ui), x0 + 6, 1, "still held")
	adapter.event(ui, ev("stage", "keyup", { value = "ArrowRight" }))
	beats(ui, model, 1)
end)

t.test("a save from a step is relayed through the other span in one ui.send", function()
	adapter.event(ui, ev("stage", "focus")) -- the user clicked back into the game
	local sent = #ui.sends
	adapter.event(ui, ev("stage", "keydown", { value = "s" }))
	adapter.event(ui, ev("stage", "keyup", { value = "s" }))
	beats(ui, model, 2)
	local span = ui.focusLog[#ui.focusLog]
	t.truthy(span == "pl-ra" or span == "pl-rb", "a relay span was focused")
	answer(ui)
	t.eq(#ui.sends, sent + 1)
	local payload = codec.decode(ui.sends[#ui.sends])
	t.eq(payload.b, "vm1")
	t.eq(payload.m, { { kind = "save", slot = "hello", data = { x = xOf(ui) } } })
	beats(ui, model, 3)
	t.eq(#ui.sends, sent + 1, "nothing more to send")
end)

t.test("queued host messages reach game:receive once, in order, and are acked", function()
	model.q = {
		{ n = 1, m = codec.encode({ kind = "helper", line = "ready 1.0" }) },
		{ n = 2, m = codec.encode({ kind = "loaded", slot = "hello", data = { x = 182 } }) },
	}
	model.qn = 2
	adapter.update(ui, model)
	t.eq(hudText(ui, "loaded"), "loaded=182")
	beats(ui, model, 1)
	answer(ui)
	local payload = codec.decode(ui.sends[#ui.sends])
	t.eq(payload.a, 2, "the ack carries the last entry delivered")
	model.q = {}
	beats(ui, model, 1)
end)

t.test("an unanswered relay counts as focus leaving: the game gets a blur", function()
	adapter.event(ui, ev("stage", "keydown", { value = "ArrowLeft" }))
	adapter.event(ui, ev("stage", "keydown", { value = "s" }))
	beats(ui, model, 1) -- the save step requests a relay
	local x0 = hudText(ui, "x")
	beats(ui, model, 6) -- never answered
	local x1 = hudText(ui, "x")
	beats(ui, model, 5)
	t.eq(hudText(ui, "x"), x1, "the blur released ArrowLeft")
	t.truthy(x0 ~= x1, "it moved before")
	adapter.event(ui, ev("stage", "keyup", { value = "s" }))
	t.eq(codec.decode(ui.sends[#ui.sends]).m[1].kind, "save", "the next event sent the waiting save")
	adapter.event(ui, ev("stage", "keyup", { value = "ArrowLeft" }))
end)

t.test("pointer events map to virtual px", function()
	adapter.event(ui, ev("stage", "pointermove", { x = 78 + 41, y = 299 + 21 }))
	live(ui, model, 2) -- the first beat after the auto-pause above ended advances nothing
	t.eq(game.controls.pointer.x, 20)
	t.eq(game.controls.pointer.y, 10)
end)

t.test("a host reload (new boot) restarts the clock and the queue cursor", function()
	local tick0 = game.tick
	local reloaded = { kind = "hello", t = 10, hb = 1, boot = "vm2", q = {
		{ n = 1, m = codec.encode({ kind = "loaded", slot = "hello", data = { x = 7 } }) },
	}, qn = 1 }
	adapter.update(ui, reloaded)
	t.eq(game.tick, tick0, "the first beat of the new VM advances nothing")
	t.eq(hudText(ui, "loaded"), "loaded=7", "entry 1 of the new VM is delivered")
	beats(ui, reloaded, 3)
	t.near(game.tick - tick0, 3, 1)
end)

-- A fresh instance (a remount) with its own fake ui and host model; the game keeps its state.
local function remount(boot: string, extra: { [string]: any }?): (Fake, any)
	local u = fakeUI()
	local m = host()
	m.boot = boot
	if extra then
		for k, v in extra do
			m[k] = v
		end
	end
	adapter.mount(u, m)
	return u, m
end

t.test("a message that cannot be encoded is dropped alone; the save and load beside it are sent", function()
	local u, m = remount("vm3")
	beats(u, m, 1)
	answer(u) -- the mount's first relay
	local sent = #u.sends
	game:send({ kind = "save", slot = "a", data = { x = 1 } })
	game:send({ kind = "text", f = function() end }) -- not plain data
	game:send({ kind = "load", slot = "a" })
	beats(u, m, 1)
	answer(u)
	t.eq(#u.sends, sent + 1)
	t.eq(codec.decode(u.sends[#u.sends]).m, { { kind = "save", slot = "a", data = { x = 1 } }, { kind = "load", slot = "a" } })
	t.truthy(u.attrs["stage data-send-error"] ~= nil, "the error shows")
end)

t.test("a live remount restores the snapshot but not the keys held in it", function()
	local u, m = remount("vm4")
	beats(u, m, 1)
	adapter.event(u, ev("stage", "focus"))
	adapter.event(u, ev("stage", "keydown", { value = "ArrowRight" }))
	beats(u, m, 3)
	local snap = codec.encode(game:snapshot()) -- the key is down in it; its keyup goes to the old instance
	local x0 = xOf(u)
	local u2, m2 = remount("vm5", { snap = snap, snapId = 1 })
	t.eq(xOf(u2), x0, "restored")
	beats(u2, m2, 5)
	t.eq(xOf(u2), x0, "ArrowRight is not held after the remount")
	adapter.event(u2, ev("stage", "focus"))
	t.eq(codec.decode(u2.sends[#u2.sends]).rs, 1, "the host hears the snapshot was taken")
end)

t.test("a restart drops the old run's pending snapshot and snapshots the new run", function()
	local u, m = remount("vm6")
	beats(u, m, game.rate + 10) -- the relay goes unanswered (focus away); a snapshot waits
	game:restart()
	beats(u, m, 2)
	local sent = #u.sends
	adapter.event(u, ev("stage", "focus")) -- focus back: the waiting relay goes
	t.eq(#u.sends, sent + 1)
	local payload = codec.decode(u.sends[#u.sends])
	t.truthy(type(payload.s) == "string", "a snapshot rides on the relay")
	t.truthy(codec.decode(payload.s).tick <= 2, "of the new run")
end)

t.test("a real blur auto-pauses with the pill; focus back resumes and tells the host at once", function()
	local u, m = remount("vm7")
	live(u, m, 2)
	adapter.event(u, ev("pl-ra", "blur")) -- no relay in flight: focus really left
	beats(u, m, 1)
	t.eq(game.autoPaused, true)
	t.eq(u.attrs["stage data-paused"], "auto", "the pill shows")
	t.eq(u.texts["pl-paused"], "paused")
	t.eq(u.parents["pl-paused"], "pl-hud-bottom", "in the bottom anchor, clear of the play area's middle")
	local tick0 = game.tick
	beats(u, m, 10)
	t.eq(game.tick, tick0, "no steps without focus")
	local sent = #u.sends
	adapter.event(u, ev("stage", "focus")) -- a click back into the game
	t.eq(game.paused, false)
	t.eq(u.attrs["stage data-paused"], nil, "the pill hides")
	t.eq(#u.sends, sent + 1)
	t.eq(codec.decode(u.sends[#u.sends]).p, false, "the resume rides on the focus event's send")
	live(u, m, 3)
	t.truthy(game.tick > tick0, "steps again")
end)

t.test("an unanswered relay auto-pauses; a key press brings focus back", function()
	local u, m = remount("vm8")
	beats(u, m, 6) -- the mount's relay is never answered
	t.eq(game.autoPaused, true)
	t.eq(u.attrs["stage data-paused"], "auto")
	adapter.event(u, ev("stage", "keydown", { value = "ArrowRight" }))
	t.eq(game.paused, false, "resumed before the key lands")
	adapter.event(u, ev("stage", "keyup", { value = "ArrowRight" }))
end)

t.test("a pause the game made stays paused after focus returns (no pill)", function()
	local u, m = remount("vm9")
	live(u, m, 2)
	game:pause()
	adapter.event(u, ev("pl-ra", "blur"))
	beats(u, m, 1)
	t.eq(game.autoPaused, false)
	t.eq(u.attrs["stage data-paused"], "game", "no pill for the game's own pause")
	adapter.event(u, ev("stage", "focus"))
	t.eq(game.paused, true, "still paused")
	game:resume()
	live(u, m, 1)
	t.eq(u.attrs["stage data-paused"], nil)
end)

t.test("pauseOnBlur = false: a blur releases keys but the game runs on", function()
	local u, m = remount("vm10")
	live(u, m, 2)
	game.config.pauseOnBlur = false
	adapter.event(u, ev("pl-ra", "blur"))
	local tick0 = game.tick
	beats(u, m, 2)
	t.eq(game.paused, false)
	t.truthy(game.tick > tick0, "still stepping")
	t.eq(u.attrs["stage data-paused"], nil)
	game.config.pauseOnBlur = nil
	adapter.event(u, ev("stage", "focus"))
end)

t.done()
