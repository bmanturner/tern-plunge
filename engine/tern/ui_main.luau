--!strict
-- The UI adapter: the UI bundle entry that tools/build.py bundles with a game (docs/engine/tern-adapter.md).
-- It mounts a stage that fills the pane, measures the pane with scroll sensors and places the game box
-- at a whole-number scale, advances the game from the host half's heartbeat (`update`), draws
-- `game:frame()` into canvas nodes and HUD elements, feeds Tern's events to `game:input`, delivers the
-- model's queued host messages to `game:receive`, and relays `game:drain()` messages to the host half by
-- moving focus between two hidden spans (`ui.send` only works inside an event). The build points the
-- require on the line marked `plunge:game` at the game's entry (docs/engine/building.md); here it names
-- games/hello so the file type-checks on its own.

local benchmeter = require("./benchmeter")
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
	filterTime: string?,
	["debug"]: { [string]: any }?,
}
type Game = {
	advance: (self: Game, ms: number) -> number,
	input: (self: Game, ev: { [string]: any }) -> (),
	frame: (self: Game) -> Frame,
	drain: (self: Game) -> { any },
	receive: (self: Game, msg: { [string]: any }) -> (),
	snapshot: (self: Game) -> any,
	restore: (self: Game, snap: any) -> (),
	setFocus: (self: Game, focused: boolean) -> (),
	tick: number,
	rate: number,
	paused: boolean,
	autoPaused: boolean,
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
	insert: (key: string, parent: string, before: string?) -> (),
	slider: (key: string, opts: { [string]: any }) -> (),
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
	id: string, -- the HudNode key (what HUD input events name)
	parent: string, -- the element it sits in (a corner or a container node)
	kind: string,
	box: boolean, -- has children (re-created when kind, parent or this changes)
	cls: string?, -- class list last set (nil: never set)
	class: any,
	off: boolean,
	selected: boolean,
	disabled: boolean,
	on: boolean,
	bare: boolean,
	click: boolean,
	bound: boolean, -- `click` bound on the element
	text: string?,
	x: any,
	y: any,
	sel: string?,
	value: number?, -- bar: fill fraction shown
	bv: string?, -- bar: raw value mirrored into data-value
	sv: number?, -- slider: step shown
	steps: number, -- slider: step count shown
	sdis: boolean, -- slider: disabled as shown
	slabel: string?, -- slider: label as shown
	items: any, -- icon: items drawn
	s: number, -- icon: scale drawn at
	root: { Item }?, -- icon: { {"transform", scale, items} }
	w: any,
	h: any,
	subs: { string }?, -- inner elements (bar fill, slider label and track), removed before the node
	stamp: number,
}
-- Children order of one HUD parent (a corner or a container), to re-insert them when it changes.
type HudOrder = { keys: { string }, n: number, old: number, changed: boolean, stamp: number }

local game = (require("../../games/hello/main") :: any) :: Game -- plunge:game

local STAGE = "stage"
local BOX = "game"
local STACK = "pl-stack"
local PILL = "pl-paused" -- the "paused" pill, shown while the game is auto-paused (no focus)
local RELAY_A, RELAY_B = "pl-ra", "pl-rb"
local SENSOR_GROW, SENSOR_SHRINK = "pl-sc", "pl-ss"
local WATCHDOG_MS = 16 -- ui.every's smallest delay
local MEASURE_TICKS = 60 -- watchdog ticks between re-measures (about a second)
local MAX_ITEMS = 4000 -- per canvas node (Tern takes 4,096 per ui.canvas call), the scale transform included
local FAR = 1e6 -- scroll target past any range: lands on the end
local POSITIONS = { "top-left", "top", "top-right", "left", "center", "right", "bottom-left", "bottom", "bottom-right" }
local CORNER: { [string]: string } = {} -- HUD position -> its container element
for _, p in POSITIONS do
	CORNER[p] = "pl-hud-" .. p
end
local EMPTY: { Item } = {}

-- Instance state (each pane instance has its own VM; mount resets it).
local clk = heartbeat.new()
local box = outbox.new(RELAY_A, RELAY_B)
local fit = panefit.new(320, 180)
local scale = { 1, 0, 0, 1, 0, 0 } -- shared by every node's scale transform
local layers: { [string]: LayerNodes } = {}
local hud: { [string]: HudLive } = {}
local hudOrder: { [string]: HudOrder } = {} -- parent element -> its HUD children in order
local hudKeys: { [string]: string } = {} -- clickable element or slider track -> HudNode key
local stepLabels: { [number]: { string } } = {} -- slider step texts per step count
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
local pauseShown: string? = nil -- the stage's data-paused: "auto" (pill shown), "game" or nil
local meter: benchmeter.Meter? = nil -- bench instrumentation, only when the game config has `bench = true`
local ticks = 0
local shown: { [string]: any } = {} -- attribute mirrors: "key name" -> value last set
local sendBuf: { [string]: any } = {}
-- Hot reload (docs/engine/hot-reload.md, "Tern side"): a snapshot of the game goes to the host half about
-- once a second of game time when it changed; after a reload the model carries it back.
local MAX_SNAPSHOT = 256 * 1024 -- bytes of encoded snapshot relayed; bigger ones are skipped
local hotReload = true
local snapTick = 0 -- game tick of the last snapshot taken
local snapSent: string? = nil -- the last snapshot relayed (only changes are sent)
local snapPending: string? = nil -- a snapshot waiting for the next relay
local restoredId: number? = nil -- the model's snapId this instance restored (or declined): tells the host
local viewScale = 0 -- the scale last given to game.post:view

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

-- HUD (docs/engine/hud.md): each HudNode is an element "hud/<key>" in its corner container or, for a
-- child, in its container node's element; diffed by key and kept in frame order.

-- Records `key` as the next child of `parent` this frame; returns the parent's order record.
local function slot(parent: string, key: string): HudOrder
	local o = hudOrder[parent]
	if o == nil then
		local fresh: HudOrder = { keys = {}, n = 0, old = 0, changed = false, stamp = stamp }
		hudOrder[parent] = fresh
		o = fresh
	elseif o.stamp ~= stamp then
		o.stamp = stamp
		o.old = #o.keys
		o.n = 0
		o.changed = false
	end
	o.n += 1
	if o.keys[o.n] ~= key then
		o.keys[o.n] = key
		if o.n <= o.old then
			o.changed = true -- not a plain append: the order moved
		end
	end
	return o
end

-- After a parent's children were drawn: forget the ones past the end; re-insert all in order when
-- the order changed (new elements are appended, so a pure append needs nothing).
local function settle(ui: UI, parent: string)
	local o = hudOrder[parent]
	if o == nil then
		return
	end
	if o.stamp ~= stamp then -- no children this frame
		o.stamp = stamp
		o.n = 0
		o.changed = false
	end
	local keys = o.keys
	for i = #keys, o.n + 1, -1 do
		keys[i] = nil
	end
	if o.changed then
		o.changed = false
		for i = 1, o.n do
			ui.insert(keys[i], parent, nil)
		end
	end
end

-- Removes a HUD element: its children and inner elements first.
local function dropHud(ui: UI, key: string)
	local live = hud[key]
	if live == nil then
		return
	end
	hud[key] = nil
	local o = hudOrder[key]
	if o ~= nil then
		hudOrder[key] = nil
		for _, child in o.keys do
			local c = hud[child]
			if c ~= nil and c.parent == key then -- a child that moved was re-created elsewhere already
				dropHud(ui, child)
			end
		end
	end
	local subs = live.subs
	if subs ~= nil then
		for _, sub in subs do
			hudKeys[sub] = nil
			ui.remove(sub)
		end
	end
	hudKeys[key] = nil
	ui.remove(key)
end

local function newHud(ui: UI, key: string, id: string, kind: string, box: boolean, parent: string): HudLive
	ui.el(key, parent, "div")
	local live: HudLive = {
		id = id,
		parent = parent,
		kind = kind,
		box = box,
		cls = nil,
		class = nil,
		off = false,
		selected = false,
		disabled = false,
		on = false,
		bare = false,
		click = false,
		bound = false,
		text = nil,
		x = nil,
		y = nil,
		sel = nil,
		value = nil,
		bv = nil,
		sv = nil,
		steps = 0,
		sdis = false,
		slabel = nil,
		items = nil,
		s = 0,
		root = nil,
		w = nil,
		h = nil,
		subs = nil,
		stamp = stamp,
	}
	if kind == "icon" then
		live.root = { { "transform", scale, EMPTY } }
	elseif kind == "bar" and not box then
		local fill = key .. "/~f"
		ui.el(fill, key, "div")
		ui.classes(fill, "pl-fill")
		live.subs = { fill }
	elseif kind == "slider" then
		local label, track = key .. "/~l", key .. "/~t"
		ui.el(label, key, "span")
		ui.classes(label, "pl-label")
		ui.el(track, key, "div")
		ui.classes(track, "pl-track")
		hudKeys[track] = id -- a native slider reports `step` and `change` by itself (no bind; "change" is not bindable)
		live.subs = { label, track }
	end
	hud[key] = live
	return live
end

-- The step texts of a slider with `steps` steps: "0%" … "100%".
local function labelsFor(steps: number): { string }
	local found = stepLabels[steps]
	if found ~= nil then
		return found
	end
	local list = {}
	for i = 0, steps do
		list[i + 1] = math.round(i / steps * 100) .. "%"
	end
	stepLabels[steps] = list
	return list
end

local function drawHudNode(ui: UI, node: HudNode, parent: string, index: number)
	local id = tostring(node.key or index)
	local key = "hud/" .. id
	local kind = if type(node.kind) == "string" then node.kind else "text"
	local children = node.children
	local kids: { HudNode }? = if type(children) == "table" then children else nil
	local box = kids ~= nil
	local o = slot(parent, key)
	local old = hud[key]
	if old ~= nil and (old.parent ~= parent or old.kind ~= kind or old.box ~= box) then
		dropHud(ui, key)
	end
	local live = hud[key]
	if live == nil then
		live = newHud(ui, key, id, kind, box, parent)
		if o.n <= o.old then
			o.changed = true -- re-created in place: it now sits last
		end
	end
	live.stamp = stamp

	local click = kind == "button" or kind == "toggle" or node.click == true
	if live.click ~= click then
		if click and not live.bound then
			live.bound = true
			ui.bind(key, "click")
		end
		hudKeys[key] = if click then id else nil
	end
	local class = node.class
	local off = node.x ~= nil or node.y ~= nil
	local selected = node.selected == true
	local disabled = node.disabled == true
	local on = kind == "toggle" and node.on == true
	local bare = node.bare == true
	if
		live.cls == nil
		or live.class ~= class
		or live.off ~= off
		or live.selected ~= selected
		or live.disabled ~= disabled
		or live.on ~= on
		or live.bare ~= bare
		or live.click ~= click
	then
		live.class, live.off, live.selected, live.disabled, live.on, live.bare, live.click =
			class, off, selected, disabled, on, bare, click
		local c = if kind == "text" then "pl-pill" else "pl-node pl-" .. kind
		if box then
			c ..= " pl-box"
		end
		if click then
			c ..= " pl-click"
		end
		if selected then
			c ..= " pl-sel"
		end
		if disabled then
			c ..= " pl-dis"
		end
		if on then
			c ..= " pl-on"
		end
		if bare then
			c ..= " pl-bare"
		end
		if off then
			c ..= " pl-off"
		end
		if class ~= nil then
			c ..= " " .. tostring(class)
		end
		live.cls = c
		ui.classes(key, c)
		if kind == "toggle" then
			ui.attr(key, "data-on", if on then "1" else "0")
		end
	end
	if live.x ~= node.x then
		live.x = node.x
		ui.attr(key, "--hx", tostring(node.x or 0))
	end
	if live.y ~= node.y then
		live.y = node.y
		ui.attr(key, "--hy", tostring(node.y or 0))
	end
	local sel = node.sel
	local selText = if sel == nil or sel == false then nil elseif sel == true then "1" else tostring(sel)
	if live.sel ~= selText then
		live.sel = selText
		if selText ~= nil then
			ui.attr(key, "data-sel", selText)
		else
			ui.unset(key, "data-sel")
		end
	end
	local text = if node.text ~= nil then tostring(node.text) else nil
	if live.text ~= text then
		live.text = text
		if kind == "slider" then
			ui.text(key .. "/~l", text or "")
		elseif not box then -- a container's text would replace its children
			ui.text(key, text or "")
		end
		if text ~= nil then
			ui.attr(key, "data-text", text)
		else
			ui.unset(key, "data-text")
		end
	end
	if live.w ~= node.w then
		live.w = node.w
		if node.w ~= nil then
			ui.attr(key, "--w", tostring(node.w))
		else
			ui.unset(key, "--w")
		end
	end
	if live.h ~= node.h then
		live.h = node.h
		if node.h ~= nil then
			ui.attr(key, "--h", tostring(node.h))
		else
			ui.unset(key, "--h")
		end
	end

	if kind == "icon" then
		local items = node.items
		local root = live.root
		if root ~= nil and (live.items ~= items or live.s ~= scale[1]) then
			live.items = items
			live.s = scale[1]
			root[1][3] = if type(items) == "table" then items else EMPTY
			ui.canvas(key, root)
		end
	elseif kind == "bar" then
		local max = tonumber(node.max) or 1
		local f = if max > 0 then math.clamp((tonumber(node.value) or 0) / max, 0, 1) else 0
		local bv = tostring(node.value)
		if live.bv ~= bv then -- 3/5 -> 6/10 keeps the fill but not the value
			live.bv = bv
			ui.attr(key, "data-value", bv)
		end
		if live.value ~= f then
			live.value = f
			local subs = live.subs
			if subs ~= nil then
				ui.attr(subs[1], "--f", string.format("%.4f", f))
			end
		end
	elseif kind == "slider" then
		local steps = math.max(1, math.floor(tonumber(node.steps) or 20))
		local sv = math.round(math.clamp(tonumber(node.value) or 0, 0, 1) * steps)
		local subs = live.subs
		if subs ~= nil and (live.sv ~= sv or live.steps ~= steps or live.sdis ~= disabled or live.slabel ~= text) then
			live.sv, live.steps, live.sdis, live.slabel = sv, steps, disabled, text
			ui.slider(subs[2], { label = text or "", steps = labelsFor(steps), value = sv, disabled = disabled })
		end
		local frac = sv / steps
		if live.value ~= frac then
			live.value = frac
			ui.attr(key, "data-value", string.format("%.2f", frac))
		end
	end

	if kids ~= nil then
		for i, child in kids do
			drawHudNode(ui, child, key, i)
		end
		settle(ui, key)
	end
end

local function drawHud(ui: UI, nodes: { HudNode }?)
	if nodes then
		for index, node in nodes do
			local at = node.at
			local corner = if type(at) == "string" then CORNER[at] else nil
			drawHudNode(ui, node, corner or CORNER["top-left"], index)
		end
	end
	for _, p in POSITIONS do
		settle(ui, CORNER[p])
	end
	for key, live in hud do
		if live.stamp ~= stamp then
			dropHud(ui, key)
		end
	end
end

-- A click on a HUD control or a slider change: a `{type = "hud"}` input event for the game.
local function hudInput(ui: UI, ev: Event)
	local id = hudKeys[ev.key]
	local live = if id ~= nil then hud["hud/" .. id] else nil
	if id == nil or live == nil or live.disabled then
		return
	end
	if ev.ev == "click" then
		if live.kind == "toggle" then
			game:input({ type = "hud", key = id, action = "change", value = not live.on })
		else
			game:input({ type = "hud", key = id, action = "click" })
		end
	elseif ev.ev == "change" and live.kind == "slider" then
		local sv = tonumber(ev.value)
		if sv ~= nil then
			live.sv = sv -- the slider shows it already: restating the old step would move it back
			game:input({ type = "hud", key = id, action = "change", value = sv / live.steps })
			ui.focus(STAGE) -- a native slider keeps focus after a drag: give the keys back to the game
		end
	end
end

local function draw(ui: UI, frame: Frame)
	stamp += 1
	drawnTick = game.tick
	dirty = false
	mirror(ui, BOX, "--pl-clear", frame.clear)
	mirror(ui, BOX, "--pl-filter", frame.filter)
	mirror(ui, BOX, "--pl-ftime", frame.filterTime)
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
	local post = (game :: any).post
	if post ~= nil and viewScale ~= fit.s then -- post effects sized in pane px (the CRT grid)
		viewScale = fit.s
		post:view(fit.s)
		dirty = true
	end
end

-- Scrolling the sensors to their end reports `scroll` with the pane size; left at the end, the grow
-- sensor (huge child) reports when the pane grows and the shrink sensor (200% child) when it shrinks.
local function arm(ui: UI)
	ui.scroll(SENSOR_GROW, FAR, FAR)
	ui.scroll(SENSOR_SHRINK, FAR, FAR)
end

local function encodes(msg: any): boolean
	return (pcall(codec.encode, msg))
end

local function encodeBatch(): (boolean, string)
	sendBuf.m = if #box.items > 0 then box.items else nil
	sendBuf.s = snapPending
	local ok, payload = pcall(codec.encode, sendBuf)
	sendBuf.m = nil
	sendBuf.s = nil
	return ok, payload
end

-- Sends everything queued for the host half; only valid inside an `event` handler.
local function flush(ui: UI, key: string)
	if not outbox.pending(box) then
		return
	end
	sendBuf.b = boot
	sendBuf.a = qlast or 0
	sendBuf.p = paused
	if meter then
		benchmeter.payload(meter, sendBuf)
	end
	sendBuf.rs = restoredId
	local encoded, payload = encodeBatch()
	if not encoded then -- a message that is not plain data: drop it (and only it) rather than retry it forever
		mirror(ui, STAGE, "data-send-error", tostring(payload))
		outbox.prune(box, encodes)
		encoded, payload = encodeBatch()
		if not encoded then -- each message encodes alone but not together: give the batch up
			outbox.clear(box)
			return
		end
	end
	if pcall(ui.send, key, "msg", payload) then
		outbox.clear(box)
		snapPending = nil
		restoredId = nil
		sendBuf.rs = nil
	end
end

-- About once a second of game time, while no relay is in flight: snapshot the game and, when it changed
-- and fits, queue it for the host half.
local function snapshotTick()
	if not hotReload then
		return
	end
	if game.tick < snapTick then -- the game restarted: what waits is the old run, and the new one is due now
		snapPending = nil
		snapTick = game.tick - game.rate
	end
	if snapPending ~= nil or box.inflight ~= nil or game.tick - snapTick < game.rate then
		return
	end
	snapTick = game.tick
	local ok, text = pcall(function(): string
		return codec.encode(game:snapshot())
	end)
	if ok and text ~= snapSent and #text <= MAX_SNAPSHOT then
		snapSent = text
		snapPending = text
		box.ctl = true
	end
end

-- After a reload the host offers the last snapshot: restore it before the first step (or start fresh
-- if the new code cannot take it).
local function restoreFrom(model: Model)
	local id = (model :: any).snapId
	local text = (model :: any).snap
	if type(id) ~= "number" or type(text) ~= "string" then
		return
	end
	restoredId = id
	box.ctl = true
	if not hotReload then
		return
	end
	local ok, snap = pcall(codec.decode, text)
	if ok and type(snap) == "table" then
		local g: any = game
		local restored = pcall(function()
			g:restore(snap)
		end)
		if not restored and g.restart ~= nil then
			(g.restart :: any)(g) -- the new code cannot take the old state: start fresh
		end
		-- The snapshot holds the keys and buttons that were down when it was taken; their releases since
		-- went to the old instance. Release them before the first step (game:restore itself stays exact
		-- for replays).
		game:input({ type = "blur" })
		snapSent = text
		snapTick = game.tick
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

-- Focus left the instance: held input is released and the game auto-pauses (game:setFocus).
local function lostFocus()
	game:input({ type = "blur" })
	game:setFocus(false)
end

-- A real blur since the last callback (no focus inside the instance cancelled it): the game gets it
-- before the callback advances, so no catch-up step runs with keys held after focus left.
local function settleBlur()
	if blurPending then
		blurPending = false
		lostFocus()
	end
end

-- Reports a pause change to the host (on the next send) and shows the auto-pause pill.
local function syncPaused(ui: UI)
	if game.paused ~= paused then
		paused = game.paused
		box.ctl = true
		if not paused then
			heartbeat.hold(clk) -- the slow paused beats must not replay as a burst
		end
	end
	local state = if game.autoPaused then "auto" elseif paused then "game" else nil
	if state ~= pauseShown then
		pauseShown = state
		mirror(ui, STAGE, "data-paused", state)
	end
end

-- After every update or watchdog callback: draw, collect outgoing messages, relay them.
local function pump(ui: UI)
	if game.paused ~= paused then -- paused or resumed without a step: show it
		dirty = true
	end
	render(ui)
	snapshotTick()
	local m = meter
	if m and benchmeter.echo(m) then -- a bench timestamp echo: the host samples staleness even when idle
		box.ctl = true
	end
	for _, msg in game:drain() do
		outbox.push(box, msg)
		if m then
			benchmeter.queued(m)
			if msg.kind == "bench" and msg.op == "reset" then
				m.resetPending = true
			end
		end
	end
	if m then
		local force = m.resetPending
		if force then
			benchmeter.reset(m, game.tick, box.requested, box.fired)
		end
		benchmeter.publish(m, ui, force, game.tick, box.requested, box.fired, panefit.label(fit), fit.n)
	end
	syncPaused(ui)
	local span, left = outbox.request(box)
	if left then
		lostFocus()
		syncPaused(ui)
	end
	if span then
		ui.focus(span)
	end
end

local function watchdog(ui: UI)
	local ms = heartbeat.tick(clk)
	local m = meter
	if m then
		m.every += 1
	end
	settleBlur()
	if ms > 0 then
		game:advance(ms)
		if m then
			m.sim += ms
		end
	end
	ticks += 1
	if ticks % MEASURE_TICKS == 0 then
		ui.scroll(SENSOR_GROW, FAR, FAR)
		mirror(
			ui,
			STAGE,
			"data-relay",
			`{box.requested}/{box.fired}/{box.unanswered} dropped={box.dropped} rejected={box.rejected} qlost={qlost}`
		)
	end
	pump(ui)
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
	hudOrder, hudKeys = {}, {}
	stamp, ticks, qlost, drawnTick = 0, 0, 0, -1
	lastT, boot, qlast = nil, nil, nil
	dirty, layersDirty, blurPending = true, true, false
	scale[1], scale[4] = 1, 1
	paused = game.paused
	pauseShown = nil
	meter = if game.config.bench == true then benchmeter.new() else nil
	box.ctl = true -- the first relay reports the pause state and the queue cursor
	hotReload = game.config.hotReload ~= false
	snapTick, snapSent, snapPending, restoredId, viewScale = game.tick, nil, nil, nil, 0
	restoreFrom(model)

	local first = game:frame()
	fit = panefit.new(first.size[1] or 320, first.size[2] or 180)

	ui.el(STAGE, "", "div")
	ui.classes(STAGE, "pl-root")
	ui.attr(STAGE, "tabindex", "0")
	ui.attr(STAGE, "data-kind", model.kind or "")
	ui.attr(STAGE, "data-loaded", "1")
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
	ui.el(PILL, BOX, "div")
	ui.classes(PILL, "pl-paused")
	ui.el(PILL .. "/t", PILL, "span")
	ui.classes(PILL .. "/t", "pl-pill")
	ui.text(PILL .. "/t", "paused")
	applyFit(ui)

	for _, e in { "keydown", "keyup", "pointerdown", "pointermove", "pointerup", "wheel", "focus", "blur" } do
		ui.bind(STAGE, e)
	end
	if meter then
		benchmeter.mount(meter, ui, STAGE)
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
	local m = meter
	if m then
		benchmeter.update(m, model :: any)
	end
	if model.boot ~= boot then -- the host half restarted: its queue numbering starts over
		boot = model.boot
		qlast = nil
	end
	consume(model)
	settleBlur()
	local t = model.t
	if t ~= nil and t ~= lastT then
		lastT = t
		local ms = heartbeat.beat(clk, t, model.boot)
		if ms > 0 then
			game:advance(ms)
			if m then
				m.sim += ms
			end
		end
	end
	pump(ui)
end

local function event(ui: UI, ev: Event)
	local kind = ev.ev
	if kind == "focus" or kind == "keydown" or kind == "keyup" or kind == "pointerdown" then
		game:setFocus(true) -- focus is inside the instance: an auto-pause ends before the input lands
	end
	if kind == "keydown" or kind == "keyup" then
		outbox.back(box)
		game:input({ type = kind, key = ev.value })
		if meter then
			benchmeter.key(meter, kind, ev.value)
		end
	elseif (kind == "click" or kind == "change") and hudKeys[ev.key] ~= nil then
		outbox.back(box)
		hudInput(ui, ev)
	elseif kind == "click" then
		local key = if meter then benchmeter.clicked(ev.key) else nil
		if key then -- a bench control: the key it stands for
			outbox.back(box)
			game:input({ type = "keydown", key = key })
			game:input({ type = "keyup", key = key })
		end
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
	-- Input can change what shows without a step (a debug key pausing the game, a HUD toggle the game
	-- answers at once): draw again after input events. Not after pointer moves, nor a slider `change`: the
	-- game takes the value at the next step, and drawing now would restate the old step.
	if kind == "keydown" or kind == "keyup" or kind == "click" or kind == "pointerdown"
		or kind == "pointerup" or kind == "wheel" or game.paused ~= paused
	then
		dirty = true
		render(ui)
	end
	syncPaused(ui) -- a resume rides on this send: the host's heartbeat speeds up at once
	flush(ui, ev.key)
end

return {
	mount = mount,
	update = update,
	event = event,
	unmount = function(_ui: UI) end,
}
