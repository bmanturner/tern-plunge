--!strict
-- The UI adapter: the UI bundle entry that tools/build.py bundles with a game (docs/engine/tern-adapter.md).
-- It mounts a stage that fills the pane, measures the pane with scroll sensors and places the game box
-- at a whole-number scale, advances the game from the host half's heartbeat (`update`), draws
-- `game:frame()` into canvas nodes and HUD elements, feeds Tern's events to `game:input`, delivers the
-- model's queued host messages to `game:receive`, and relays `game:drain()` messages to the host half by
-- moving focus between two hidden spans (`ui.send` only works inside an event). The build points the
-- require on the line marked `plunge:game` at the game's entry (docs/engine/building.md); here it names
-- games/hello so the file type-checks on its own.

local canvassplit = require("./canvassplit")
local codec = require("./codec")
local heartbeat = require("./heartbeat")
local outbox = require("./outbox")
local panefit = require("./panefit")

type Item = { any }
type Layer = { name: string, items: { Item }, class: string? }
type HudNode = { [string]: any }
type Frame = {
	size: { number },
	clear: string?,
	layers: { Layer },
	hud: { HudNode }?,
	filter: string?,
	["debug"]: { [string]: any }?,
}
type Game = {
	advance: (self: Game, ms: number) -> number,
	input: (self: Game, ev: { [string]: any }) -> (),
	frame: (self: Game) -> Frame,
	drain: (self: Game) -> { any },
	receive: (self: Game, msg: { [string]: any }) -> (),
	tick: number,
	paused: boolean,
	config: { [string]: any },
}
type UI = {
	el: (key: string, parent: string, tag: string) -> (),
	text: (key: string, value: string) -> (),
	attr: (key: string, name: string, value: string) -> (),
	unset: (key: string, name: string) -> (),
	classes: (key: string, classes: string) -> (),
	bind: (key: string, event: string) -> (),
	focus: (key: string) -> (),
	every: (ms: number, fn: (ui: UI) -> ()) -> number,
	canvas: (key: string, items: { Item }) -> (),
	remove: (key: string) -> (),
	scroll: (key: string, left: number, top: number) -> (),
	send: (key: string, event: string, value: string) -> (),
}
type Event = {
	key: string,
	ev: string,
	value: string,
	x: number?,
	y: number?,
	dx: number?,
	dy: number?,
	button: string?,
	clientWidth: number?,
	clientHeight: number?,
}
type Entry = { n: number, m: string }
type Model = {
	kind: string?,
	t: number?,
	hb: number?,
	boot: string?,
	q: { Entry }?,
	qn: number?,
}
type LayerNodes = {
	keys: { string }, -- canvas node keys, one per chunk
	wraps: { Item }, -- per node: the scale transform around its items
	roots: { { Item } }, -- per node: { wrap }
	z: { number }, -- per node: its --z
	cls: { string }, -- per node: its class list
	shown: number, -- nodes holding items
	items: { Item }?, -- the item list drawn last
	tick: number, -- game tick drawn last
	stamp: number, -- draw() that last saw the layer
	split: canvassplit.Splitter,
}
type HudLive = {
	at: string,
	kind: string,
	class: any,
	text: string?,
	x: any,
	y: any,
	stamp: number,
}

local game = (require("../../games/hello/main") :: any) :: Game -- plunge:game

local STAGE = "stage"
local BOX = "game"
local STACK = "pl-stack"
local RELAY_A, RELAY_B = "pl-ra", "pl-rb"
local SENSOR_GROW, SENSOR_SHRINK = "pl-sc", "pl-ss"
local WATCHDOG_MS = 16 -- ui.every's smallest delay
local MEASURE_TICKS = 60 -- watchdog ticks between re-measures (about a second)
local MAX_ITEMS = 4000 -- per canvas node (Tern takes 4,096 per ui.canvas call), the scale transform included
local FAR = 1e6 -- scroll target past any range: lands on the end
local POSITIONS = { "top-left", "top", "top-right", "left", "center", "right", "bottom-left", "bottom", "bottom-right" }
local POSITION: { [string]: boolean } = {}
for _, p in POSITIONS do
	POSITION[p] = true
end
local EMPTY: { Item } = {}

-- Instance state (each pane instance has its own VM; mount resets it).
local clk = heartbeat.new()
local box = outbox.new(RELAY_A, RELAY_B)
local fit = panefit.new(320, 180)
local scale = { 1, 0, 0, 1, 0, 0 } -- shared by every node's scale transform
local layers: { [string]: LayerNodes } = {}
local hud: { [string]: HudLive } = {}
local stamp = 0
local lastT: number? = nil
local boot: string? = nil
local qlast: number? = nil -- last queue entry delivered
local qlost = 0 -- queue entries the host trimmed before they arrived
local drawnTick = -1
local dirty = true -- draw at the next chance even if the game did not step
local layersDirty = true -- redraw every layer (scale changed)
local blurPending = false -- a real blur waits for the next callback (a focus inside cancels it)
local paused = false -- last pause state reported to the host
local pads = false -- the game binds gamepad buttons
local ticks = 0
local shown: { [string]: any } = {} -- attribute mirrors: "key name" -> value last set
local sendBuf: { [string]: any } = {}

-- Sets an attribute on the stage or game box only when its value changes (nil unsets).
local function mirror(ui: UI, key: string, name: string, value: string?)
	local id = key .. " " .. name
	if shown[id] == value then
		return
	end
	shown[id] = value
	if value == nil then
		ui.unset(key, name)
	else
		ui.attr(key, name, value)
	end
end

local function nodesOf(name: string): LayerNodes
	local found = layers[name]
	if found ~= nil then
		return found
	end
	local st: LayerNodes = {
		keys = {},
		wraps = {},
		roots = {},
		z = {},
		cls = {},
		shown = 0,
		items = nil,
		tick = -1,
		stamp = 0,
		split = canvassplit.new(MAX_ITEMS - 1),
	}
	layers[name] = st
	return st
end

local function drawLayer(ui: UI, index: number, layer: Layer)
	local st = nodesOf(layer.name)
	st.stamp = stamp
	local cls = if layer.class then "cv " .. layer.class else "cv"
	for i = 1, #st.keys do -- a class change applies even when the items are skipped
		if st.cls[i] ~= cls then
			st.cls[i] = cls
			ui.classes(st.keys[i], cls)
		end
	end
	if not layersDirty and st.items == layer.items and st.tick == game.tick then
		return
	end
	st.items = layer.items
	st.tick = game.tick
	local n = canvassplit.split(st.split, layer.items)
	local out = st.split.out
	for i = 1, n do
		local key = st.keys[i]
		if key == nil then
			key = "cv:" .. layer.name .. ":" .. i
			ui.el(key, STACK, "div")
			ui.classes(key, cls)
			local wrap: Item = { "transform", scale, EMPTY }
			st.keys[i] = key
			st.wraps[i] = wrap
			st.roots[i] = { wrap }
			st.z[i] = -1
			st.cls[i] = cls
		end
		local z = index * 64 + i
		if st.z[i] ~= z then
			st.z[i] = z
			ui.attr(key, "--z", tostring(z))
		end
		st.wraps[i][3] = out[i]
		ui.canvas(key, st.roots[i])
	end
	for i = n + 1, st.shown do
		st.wraps[i][3] = EMPTY
		ui.canvas(st.keys[i], EMPTY)
	end
	st.shown = n
end

local function drawHud(ui: UI, nodes: { HudNode }?)
	if nodes then
		for index, node in nodes do
			local key = "hud/" .. tostring(node.key or index)
			local kind = if type(node.kind) == "string" then node.kind else "text"
			local at = node.at
			if type(at) ~= "string" or not POSITION[at] then
				at = "top-left"
			end
			local old = hud[key]
			if old ~= nil and (old.at ~= at or old.kind ~= kind) then
				ui.remove(key)
				hud[key] = nil
			end
			local live = hud[key]
			if live == nil then
				ui.el(key, "pl-hud-" .. at, "div")
				local fresh: HudLive = { at = at, kind = kind, class = false, text = nil, x = nil, y = nil, stamp = stamp }
				hud[key] = fresh
				live = fresh
			end
			local offset = node.x ~= nil or node.y ~= nil
			local class = node.class
			if live.class ~= class or (live.x ~= nil or live.y ~= nil) ~= offset then
				live.class = class
				local base = if kind == "text" then "pl-pill" else "pl-node pl-" .. kind
				if class ~= nil then
					base ..= " " .. tostring(class)
				end
				if offset then
					base ..= " pl-off"
				end
				ui.classes(key, base)
			end
			if live.x ~= node.x then
				live.x = node.x
				ui.attr(key, "--hx", tostring(node.x or 0))
			end
			if live.y ~= node.y then
				live.y = node.y
				ui.attr(key, "--hy", tostring(node.y or 0))
			end
			local text = if node.text ~= nil then tostring(node.text) else nil
			if live.text ~= text then
				live.text = text
				ui.text(key, text or "")
				if text ~= nil then
					ui.attr(key, "data-text", text)
				else
					ui.unset(key, "data-text")
				end
			end
			live.stamp = stamp
		end
	end
	for key, live in hud do
		if live.stamp ~= stamp then
			ui.remove(key)
			hud[key] = nil
		end
	end
end

local function draw(ui: UI, frame: Frame)
	stamp += 1
	drawnTick = game.tick
	dirty = false
	mirror(ui, BOX, "--pl-clear", frame.clear)
	mirror(ui, BOX, "--pl-filter", frame.filter)
	for index, layer in frame.layers do
		drawLayer(ui, index, layer)
	end
	for _, st in layers do
		if st.stamp ~= stamp and st.shown > 0 then -- a layer no scene draws any more
			for i = 1, st.shown do
				st.wraps[i][3] = EMPTY
				ui.canvas(st.keys[i], EMPTY)
			end
			st.shown = 0
			st.items = nil
		end
	end
	layersDirty = false
	drawHud(ui, frame.hud)
	mirror(ui, STAGE, "data-tick", tostring(game.tick))
	local stats = frame.debug
	local scene = if stats then stats.scene else nil
	mirror(ui, STAGE, "data-scene", if scene ~= nil then tostring(scene) else nil)
end

-- Draws when the game stepped since the last draw or something else changed.
local function render(ui: UI)
	if dirty or game.tick ~= drawnTick then
		draw(ui, game:frame())
	end
end

local function applyFit(ui: UI)
	mirror(ui, BOX, "--s", tostring(fit.s))
	mirror(ui, BOX, "--ox", fit.ox .. "px")
	mirror(ui, BOX, "--oy", fit.oy .. "px")
	mirror(ui, STAGE, "data-fit", panefit.label(fit))
	if scale[1] ~= fit.s then
		scale[1] = fit.s
		scale[4] = fit.s
		layersDirty = true
		dirty = true
	end
end

-- Scrolling the sensors to their end reports `scroll` with the pane size; left at the end, the grow
-- sensor (huge child) reports when the pane grows and the shrink sensor (200% child) when it shrinks.
local function arm(ui: UI)
	ui.scroll(SENSOR_GROW, FAR, FAR)
	ui.scroll(SENSOR_SHRINK, FAR, FAR)
end

-- Sends everything queued for the host half; only valid inside an `event` handler.
local function flush(ui: UI, key: string)
	if not outbox.pending(box) then
		return
	end
	sendBuf.b = boot
	sendBuf.a = qlast or 0
	sendBuf.p = paused
	sendBuf.pads = if pads then true else nil
	sendBuf.m = if #box.items > 0 then box.items else nil
	local encoded, payload = pcall(codec.encode, sendBuf)
	sendBuf.m = nil
	if not encoded then -- a message that is not plain data: drop the batch rather than retry it forever
		mirror(ui, STAGE, "data-send-error", tostring(payload))
		outbox.clear(box)
		return
	end
	if pcall(ui.send, key, "msg", payload) then
		outbox.clear(box)
	end
end

-- Host messages queued in the model, in order, each delivered once.
local function consume(model: Model)
	local q = model.q
	if q == nil then
		return
	end
	if qlast == nil then
		qlast = if #q > 0 then q[1].n - 1 else (model.qn or 0)
	end
	for _, entry in q do
		local n = entry.n
		local last = qlast or 0
		if n > last then
			if n > last + 1 then
				qlost += n - last - 1
			end
			qlast = n
			box.ctl = true -- the ack rides on the next relay
			dirty = true
			local ok, msg = pcall(codec.decode, entry.m)
			if ok and type(msg) == "table" and type(msg.kind) == "string" then
				game:receive(msg)
			end
		end
	end
end

-- After every update or watchdog callback: draw, collect outgoing messages, relay them.
local function pump(ui: UI)
	render(ui)
	for _, msg in game:drain() do
		outbox.push(box, msg)
	end
	if game.paused ~= paused then
		paused = game.paused
		box.ctl = true
		if not paused then
			heartbeat.hold(clk) -- the slow paused beats must not replay as a burst
		end
	end
	local span, left = outbox.request(box)
	if blurPending or left then
		blurPending = false
		game:input({ type = "blur" })
	end
	if span then
		ui.focus(span)
	end
end

local function watchdog(ui: UI)
	local ms = heartbeat.tick(clk)
	if ms > 0 then
		game:advance(ms)
	end
	ticks += 1
	if ticks % MEASURE_TICKS == 0 then
		ui.scroll(SENSOR_GROW, FAR, FAR)
		mirror(
			ui,
			STAGE,
			"data-relay",
			`{box.requested}/{box.fired}/{box.unanswered} dropped={box.dropped} qlost={qlost}`
		)
	end
	pump(ui)
end

local function wantsPads(): boolean
	local actions = game.config.actions
	if type(actions) ~= "table" then
		return false
	end
	for _, bindings in actions do
		if type(bindings) == "table" then
			for _, b in bindings do
				if type(b) == "string" and string.match(b, "^pad%d*:") then
					return true
				end
			end
		end
	end
	return false
end

local function probe(ui: UI, key: string, inner: string)
	ui.el(key, STAGE, "div")
	ui.classes(key, "pl-probe")
	ui.el(key .. "/in", key, "div")
	ui.classes(key .. "/in", inner)
	ui.bind(key, "scroll")
end

local function mount(ui: UI, model: Model)
	clk = heartbeat.new()
	box = outbox.new(RELAY_A, RELAY_B)
	layers, hud, shown = {}, {}, {}
	stamp, ticks, qlost, drawnTick = 0, 0, 0, -1
	lastT, boot, qlast = nil, nil, nil
	dirty, layersDirty, blurPending = true, true, false
	scale[1], scale[4] = 1, 1
	paused = game.paused
	pads = wantsPads()
	box.ctl = true -- the first relay reports the pause state, pads and the queue cursor

	local first = game:frame()
	fit = panefit.new(first.size[1] or 320, first.size[2] or 180)

	ui.el(STAGE, "", "div")
	ui.classes(STAGE, "pl-root")
	ui.attr(STAGE, "tabindex", "0")
	ui.attr(STAGE, "data-kind", model.kind or "")
	for _, k in { RELAY_A, RELAY_B } do
		ui.el(k, STAGE, "span")
		ui.classes(k, "pl-relay")
		ui.attr(k, "tabindex", "-1")
		ui.bind(k, "focus")
		ui.bind(k, "blur")
	end
	probe(ui, SENSOR_GROW, "pl-probe-huge")
	probe(ui, SENSOR_SHRINK, "pl-probe-double")
	ui.el(BOX, STAGE, "div")
	ui.classes(BOX, "pl-game")
	ui.attr(BOX, "--vw", fit.vw .. "px")
	ui.attr(BOX, "--vh", fit.vh .. "px")
	ui.el(STACK, BOX, "div")
	ui.classes(STACK, "pl-stack")
	ui.el("pl-hud", BOX, "div")
	ui.classes("pl-hud", "pl-hud")
	for _, p in POSITIONS do
		ui.el("pl-hud-" .. p, "pl-hud", "div")
		ui.classes("pl-hud-" .. p, "pl-corner pl-" .. p)
	end
	applyFit(ui)

	for _, e in { "keydown", "keyup", "pointerdown", "pointermove", "pointerup", "wheel", "focus", "blur" } do
		ui.bind(STAGE, e)
	end
	ui.focus(RELAY_A)
	arm(ui)

	local t = model.t
	if t ~= nil then
		lastT = t
		heartbeat.beat(clk, t, model.boot)
	end
	boot = model.boot
	consume(model)
	draw(ui, first)
	ui.every(WATCHDOG_MS, watchdog)
end

local function update(ui: UI, model: Model)
	if model.boot ~= boot then -- the host half restarted: its queue numbering starts over
		boot = model.boot
		qlast = nil
	end
	consume(model)
	local t = model.t
	if t ~= nil and t ~= lastT then
		lastT = t
		local ms = heartbeat.beat(clk, t, model.boot)
		if ms > 0 then
			game:advance(ms)
		end
	end
	pump(ui)
end

local function event(ui: UI, ev: Event)
	local kind = ev.ev
	if kind == "keydown" or kind == "keyup" then
		outbox.back(box)
		game:input({ type = kind, key = ev.value })
	elseif kind == "pointerdown" or kind == "pointermove" or kind == "pointerup" then
		outbox.back(box)
		local x, y = panefit.toVirtual(fit, ev.x or 0, ev.y or 0)
		game:input({ type = kind, x = x, y = y, button = ev.button })
	elseif kind == "wheel" then
		outbox.back(box)
		game:input({ type = "wheel", dx = ev.dx or 0, dy = ev.dy or 0 })
	elseif kind == "focus" then
		if ev.key == RELAY_A or ev.key == RELAY_B then
			outbox.focused(box, ev.key)
		else
			outbox.back(box)
		end
		blurPending = false -- focus moved inside the instance
	elseif kind == "blur" then
		if outbox.blurred(box) then
			blurPending = true
		end
	elseif kind == "scroll" then
		if panefit.measure(fit, ev.clientWidth or 0, ev.clientHeight or 0) then
			applyFit(ui)
			arm(ui) -- re-arm only after a change, or the two sensors would ping each other
			render(ui)
		end
	end
	flush(ui, ev.key)
end

return {
	mount = mount,
	update = update,
	event = event,
	unmount = function(_ui: UI) end,
}
