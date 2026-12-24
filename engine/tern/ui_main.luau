--!strict
-- Stub UI adapter (cycle 1; the real adapter replaces it). This is the UI bundle entry that
-- tools/build.py bundles with a game: it mounts a focused root, a game box at a whole-number scale,
-- canvas nodes and HUD elements, feeds Tern's events to `game:input`, advances the game every 16 ms
-- and draws `game:frame()`. The build points the require marked `plunge:game` at the game's entry
-- (docs/engine/building.md); here it names games/hello so the file type-checks on its own.

type Item = { any }
type Layer = { name: string, items: { Item } }
type HudNode = { [string]: any }
type Frame = {
	size: { number },
	clear: string?,
	layers: { Layer },
	hud: { HudNode }?,
}
type Game = {
	advance: (self: Game, ms: number) -> (),
	input: (self: Game, ev: { [string]: any }) -> (),
	frame: (self: Game) -> Frame,
	drain: (self: Game) -> { any },
}
type UI = {
	el: (key: string, parent: string, tag: string) -> (),
	text: (key: string, value: string) -> (),
	attr: (key: string, name: string, value: string) -> (),
	classes: (key: string, classes: string) -> (),
	bind: (key: string, event: string) -> (),
	focus: (key: string) -> (),
	every: (ms: number, fn: (ui: UI) -> ()) -> number,
	canvas: (key: string, items: { Item }) -> (),
	remove: (key: string) -> (),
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
}

local game = (require("../../games/hello/main") :: any) :: Game -- plunge:game

local SCALE = 2 -- whole-number scale; fitting the pane comes with the real adapter
local STEP_MS = 16 -- ui.every's smallest delay
local MAX_ITEMS = 4000 -- per canvas node (Tern takes at most 4,096 items per ui.canvas call)
local CORNERS = { "top-left", "top", "top-right", "center", "bottom-left", "bottom", "bottom-right" }
local EMPTY: { Item } = {}

local width, height = 320, 180
local ticks = 0
local canvases: { string } = {} -- canvas node keys, in drawing order
local lists: { { Item } } = {} -- the items each canvas node draws (reused every frame)
local roots: { { Item } } = {} -- per node: { transform item wrapping its list }
local counts: { number } = {} -- items each node's list held after the last frame
local clearItem: any = { "rect", 0, 0, 320, 180, fill = "#000000" }
local hudLive: { [string]: string } = {} -- HUD node key -> its corner
local hudText: { [string]: string } = {}
local hudSeen: { [string]: boolean } = {}

-- Items a canvas item counts for: containers count their children too.
local function cost(item: Item): number
	local kind = item[1]
	local inner: any = nil
	if kind == "clip" then
		inner = item[6]
	elseif kind == "transform" then
		inner = item[3]
	end
	if type(inner) ~= "table" then
		return 1
	end
	local n = 1
	for _, child in inner do
		n += cost(child)
	end
	return n
end

local function canvasAt(ui: UI, i: number): { Item }
	local list = lists[i]
	if list == nil then
		local key = "cv" .. i
		ui.el(key, "stack", "div")
		ui.classes(key, "cv")
		list = {}
		local wrap: Item = { "transform", { SCALE, 0, 0, SCALE, 0, 0 }, list }
		canvases[i] = key
		lists[i] = list
		roots[i] = { wrap }
		counts[i] = 0
	end
	return list
end

local function flush(ui: UI, i: number, used: number)
	local list = lists[i]
	for j = used + 1, counts[i] do
		list[j] = nil
	end
	counts[i] = used
	ui.canvas(canvases[i], roots[i])
end

local function drawHud(ui: UI, nodes: { HudNode }?)
	for key in hudSeen do
		hudSeen[key] = nil
	end
	if nodes then
		for index, node in nodes do
			local key = "hud/" .. tostring(node.key or index)
			local text = tostring(node.text or "")
			local at = tostring(node.at or "top-left")
			if hudLive[key] ~= nil and hudLive[key] ~= at then
				ui.remove(key)
				hudLive[key] = nil
				hudText[key] = nil
			end
			if hudLive[key] == nil then
				local corner = "hud-" .. at
				if table.find(CORNERS, at) == nil then
					corner = "hud-top-left"
				end
				ui.el(key, corner, "div")
				ui.classes(key, if node.class then "pl-pill " .. tostring(node.class) else "pl-pill")
				hudLive[key] = at
			end
			if hudText[key] ~= text then
				ui.text(key, text)
				ui.attr(key, "data-text", text)
				hudText[key] = text
			end
			hudSeen[key] = true
		end
	end
	for key in hudLive do
		if not hudSeen[key] then
			ui.remove(key)
			hudLive[key] = nil
			hudText[key] = nil
		end
	end
end

local function draw(ui: UI, frame: Frame)
	local i = 1
	local list = canvasAt(ui, 1)
	local used, load = 0, 0
	if frame.clear then
		clearItem.fill = frame.clear
		clearItem[4] = width
		clearItem[5] = height
		used, load = 1, 1
		list[1] = clearItem
	end
	for _, layer in frame.layers do
		for _, item in layer.items do
			local c = cost(item)
			if load + c > MAX_ITEMS and used > 0 then
				flush(ui, i, used)
				i += 1
				list = canvasAt(ui, i)
				used, load = 0, 0
			end
			used += 1
			list[used] = item
			load += c
		end
	end
	flush(ui, i, used)
	for j = i + 1, #canvases do
		if counts[j] > 0 then
			local stale = lists[j]
			for k = 1, counts[j] do
				stale[k] = nil
			end
			counts[j] = 0
			ui.canvas(canvases[j], EMPTY)
		end
	end
	drawHud(ui, frame.hud)
end

local function tick(ui: UI)
	game:advance(STEP_MS)
	draw(ui, game:frame())
	game:drain() -- the stub drops outgoing messages; the real adapter forwards them to the host half
	ticks += 1
	ui.attr("root", "data-tick", tostring(ticks))
end

local function mount(ui: UI, _model: any)
	canvases, lists, roots, counts = {}, {}, {}, {}
	hudLive, hudText, hudSeen = {}, {}, {}
	ticks = 0
	local first = game:frame()
	width, height = first.size[1] or 320, first.size[2] or 180

	ui.el("root", "", "div")
	ui.classes("root", "pl-root")
	ui.attr("root", "tabindex", "0")
	ui.attr("root", "data-tick", "0")
	ui.el("game", "root", "div")
	ui.classes("game", "pl-game pl-s" .. SCALE)
	ui.attr("game", "--w", width .. "px")
	ui.attr("game", "--h", height .. "px")
	ui.el("stack", "game", "div")
	ui.classes("stack", "pl-stack")
	ui.el("hud", "game", "div")
	ui.classes("hud", "pl-hud")
	for _, corner in CORNERS do
		ui.el("hud-" .. corner, "hud", "div")
		ui.classes("hud-" .. corner, "pl-corner pl-" .. corner)
	end

	ui.bind("root", "keydown")
	ui.bind("root", "keyup")
	ui.bind("root", "blur")
	ui.bind("game", "pointerdown")
	ui.bind("game", "pointermove")
	ui.bind("game", "pointerup")
	ui.bind("game", "wheel")
	ui.focus("root")

	draw(ui, first)
	ui.every(STEP_MS, tick)
end

local function event(ui: UI, ev: Event)
	local kind = ev.ev
	if kind == "keydown" or kind == "keyup" then
		game:input({ type = kind, key = ev.value })
	elseif kind == "pointerdown" or kind == "pointermove" or kind == "pointerup" then
		if kind == "pointerdown" then
			ui.focus("root")
		end
		game:input({
			type = kind,
			x = math.floor((ev.x or 0) / SCALE),
			y = math.floor((ev.y or 0) / SCALE),
			button = ev.button,
		})
	elseif kind == "wheel" then
		game:input({ type = "wheel", dx = ev.dx or 0, dy = ev.dy or 0 })
	elseif kind == "blur" then
		game:input({ type = "blur" })
	end
end

return {
	mount = mount,
	update = function(_ui: UI, _model: any) end,
	event = event,
	unmount = function(_ui: UI) end,
}
