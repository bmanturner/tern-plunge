--!strict
-- The HUD builder handed to `scene:hud(hud)` each frame (feature 11, docs/engine/hud.md). It produces
-- `frame.hud`: a list of plain HudNode tables in order, which the Tern adapter turns into native UI
-- elements (not canvas) and diffs by key. Kinds: text, icon, group, panel, bar, button, toggle, slider;
-- any other kind through `hud:node(kind, key, fields)`. Features add builder methods through
-- `methods.hud` in the registry.
--
-- HudNode: { kind = string, key = string, … } with, on every kind:
--   at = "top-left" | "top" | "top-right" | "left" | "center" | "right" | "bottom-left" | "bottom" |
--        "bottom-right" | nil (top-level nodes only), x?, y? (offsets in virtual px), class?,
--   selected? (class pl-sel), disabled? (class pl-dis, no clicks), sel? (mirrored into data-sel)
-- plus per kind: text (text, button, toggle, slider), frame/w/h/items (icon: canvas items of one atlas
-- frame at 0,0 in virtual px), children (group, panel, bar of icons), value/max (bar), on (toggle),
-- value/steps (slider). Node tables are reused across frames (keyed by key); they stay valid until the
-- next frame(). No metatables (the Tern UI bundle has none): the builder carries its methods as fields.

local registry = require("./registry")

export type Hud = {
	nodes: { any },
	text: (self: Hud, key: string, text: any, opts: { [string]: any }?) -> { [string]: any },
	node: (self: Hud, kind: string, key: string, fields: { [string]: any }?) -> { [string]: any },
	icon: (self: Hud, key: string, frame: string, opts: { [string]: any }?) -> { [string]: any },
	group: (self: Hud, key: string, opts: { [string]: any }?, body: any) -> { [string]: any },
	panel: (self: Hud, key: string, opts: { [string]: any }?, body: any) -> { [string]: any },
	bar: (self: Hud, key: string, value: number, max: number, opts: { [string]: any }?) -> { [string]: any },
	button: (self: Hud, key: string, text: any, opts: { [string]: any }?) -> { [string]: any },
	toggle: (self: Hud, key: string, text: any, on: boolean, opts: { [string]: any }?) -> { [string]: any },
	slider: (self: Hud, key: string, text: any, value: number, opts: { [string]: any }?) -> { [string]: any },
	[string]: any,
}

-- A resolved icon frame, cached per "atlas/frame" spec while the atlas table stays the same.
type Icon = { data: any, w: number, h: number, items: { any } }

local hud = {}

local Methods = {}

local DEFAULT_STEPS = 20 -- slider positions (0 … 100 % in 5 % steps)

function hud.new(): Hud
	local root = {} :: { any }
	local self: any = {
		nodes = root,
		_root = root, -- the top-level list (nodes points into a container while its body runs)
		_cache = {} :: { [string]: any }, -- key -> the node reused for it
		_used = {} :: { [string]: number }, -- key -> stamp of the frame that last used the cached node
		_kids = {} :: { [string]: { any } }, -- container key -> its children list, reused
		_icons = {} :: { [string]: Icon },
		_stamp = 0,
		_game = nil, -- set by the menu feature's game hook: icons read atlases from game.assets
	}
	for k, fn in registry.hudMethods do
		self[k] = fn
	end
	return self
end

-- Starts a new frame: empties the node list.
function hud.reset(self: any)
	self.nodes = self._root
	table.clear(self._root)
	self._stamp += 1
end

-- Appends a node of `kind` keyed `key`, reusing last frame's table for that key; copies `fields` on.
function Methods.node(self: any, kind: string, key: string, fields: { [string]: any }?): any
	if type(key) ~= "string" then
		error(`hud:{kind} needs a string key, got {tostring(key)}`, 3)
	end
	local node = self._cache[key]
	if node == nil then
		node = {}
		self._cache[key] = node
		self._used[key] = self._stamp
	elseif self._used[key] == self._stamp then
		node = {} -- the key is used twice this frame: a fresh node for the second
	else
		table.clear(node)
		self._used[key] = self._stamp
	end
	if fields then
		for k, v in fields do
			node[k] = v
		end
	end
	node.kind = kind
	node.key = key
	table.insert(self.nodes, node)
	return node
end

-- A line of text. `opts.at` anchors it to the screen (see the list above); `x`, `y` offset it in
-- virtual pixels; `class` adds a CSS class.
function Methods.text(self: any, key: string, text: any, opts: { [string]: any }?): any
	local node = Methods.node(self, "text", key, opts)
	node.text = tostring(text)
	return node
end

-- Containers --------------------------------------------------------------------------------------

-- A container node whose children are built by `body`: a function(hud) that adds nodes (they go into
-- the container), or a list of nodes already built this frame (moved into the container, in order).
local function container(self: any, kind: string, key: string, opts: { [string]: any }?, body: any): any
	local node = Methods.node(self, kind, key, opts)
	local kids: { any }
	if self._cache[key] == node then
		local cached = self._kids[key]
		if cached == nil then
			cached = {}
			self._kids[key] = cached
		else
			table.clear(cached)
		end
		kids = cached
	else
		kids = {} -- a second use of the key this frame
	end
	node.children = kids
	if type(body) == "function" then
		local saved = self.nodes
		self.nodes = kids
		local fn: any = body
		fn(self)
		self.nodes = saved
	elseif type(body) == "table" then
		local list = self.nodes
		for _, child in body do
			local at = table.find(list, child)
			if at ~= nil then
				table.remove(list, at)
			end
			table.insert(kids, child)
		end
	elseif body ~= nil then
		error(`hud:{kind}("{key}"): the body must be a function or a list of nodes, got {typeof(body)}`, 3)
	end
	return node
end

-- A row of nodes in one small dark pill (`opts.bare = true`: no background). Children ignore `at`.
function Methods.group(self: any, key: string, opts: { [string]: any }?, body: any): any
	return container(self, "group", key, opts, body)
end

-- A centered box (menus, dialogs): a column of nodes. `opts.title` adds a first text child
-- "<key>/title" with class pl-title. `at` defaults to "center".
function Methods.panel(self: any, key: string, opts: { [string]: any }?, body: any): any
	local node = container(self, "panel", key, opts, body)
	local title = node.title
	if title ~= nil then
		node.title = nil
		local kids = node.children
		local saved = self.nodes
		self.nodes = kids
		Methods.text(self, key .. "/title", title, { class = "pl-title" })
		self.nodes = saved
		table.insert(kids, 1, table.remove(kids))
	end
	if node.at == nil then
		node.at = "center"
	end
	return node
end

-- Icons -------------------------------------------------------------------------------------------

-- The rectangle of a frame by name, grid index or numeric string (docs/engine/atlas-format.md).
local function plainRect(data: any, key: any): (number?, number?, number?, number?)
	local v = key
	if type(key) == "string" then
		local named = data.frames
		v = if type(named) == "table" then named[key] else nil
		if v == nil then
			v = tonumber(key)
		end
	end
	if type(v) == "number" then
		local cols, tw, th = data.columns, data.tileWidth, data.tileHeight
		if type(cols) ~= "number" or type(tw) ~= "number" or type(th) ~= "number" then
			return nil, nil, nil, nil
		end
		local count = data.count
		if v ~= math.floor(v) or v < 1 or (type(count) == "number" and v > count) then
			return nil, nil, nil, nil
		end
		local spacing: number = data.spacing or 0
		local margin: number = data.margin or 0
		local i = v - 1
		return margin + (i % cols) * (tw + spacing), margin + (i // cols) * (th + spacing), tw, th
	elseif type(v) == "table" then
		local x: any, y: any, w: any, h: any = v.x, v.y, v.w, v.h
		if type(x) == "number" and type(y) == "number" and type(w) == "number" and type(h) == "number" then
			return x, y, w, h
		end
	end
	return nil, nil, nil, nil
end

-- A frame, or the first frame of an animation of that name.
local function rectOf(data: any, key: any): (number?, number?, number?, number?)
	local x, y, w, h = plainRect(data, key)
	if x == nil and type(key) == "string" then
		local anims = data.animations
		local a = if type(anims) == "table" then anims[key] else nil
		if type(a) == "table" and type(a.frames) == "table" and a.frames[1] ~= nil then
			x, y, w, h = plainRect(data, a.frames[1])
		end
	end
	return x, y, w, h
end

local function resolveIcon(self: any, spec: string): Icon
	local slash = string.find(spec, "/", 1, true)
	if slash == nil then
		error(`hud:icon: frame "{spec}" must be "<atlas>/<frame>"`, 3)
	end
	local game: any = self._game
	local assets: any = if game ~= nil then game.assets else nil
	if type(assets) ~= "table" or type(assets.get) ~= "function" then
		error("hud:icon needs the assets service (game.assets): require the assets and menu features", 3)
	end
	local atlasName = string.sub(spec, 1, slash - 1)
	local data: any = (assets :: any):get("atlas", atlasName)
	local cached: Icon? = self._icons[spec]
	if cached ~= nil and cached.data == data then
		return cached
	end
	if type(data) ~= "table" or type(data.image) ~= "string" then
		error(`hud:icon: atlas "{atlasName}" has no image (docs/engine/atlas-format.md)`, 3)
	end
	local frame = string.sub(spec, slash + 1)
	local x, y, w, h = rectOf(data, frame)
	if x ~= nil and y ~= nil and w ~= nil and h ~= nil then
		local icon: Icon = {
			data = data,
			w = w,
			h = h,
			items = { { "clip", 0, 0, w, h, { { "image", -x, -y, data.imageWidth, data.imageHeight, data.image } } } },
		}
		self._icons[spec] = icon
		return icon
	end
	error(`hud:icon: atlas "{atlasName}" has no frame or animation "{frame}"`, 3)
end

-- One atlas frame ("<atlas>/<frame or animation>") drawn in a tiny canvas the size of the frame (in
-- virtual px, scaled like the game). The node carries the canvas items: `items`, `w`, `h`.
function Methods.icon(self: any, key: string, frame: string, opts: { [string]: any }?): any
	if type(frame) ~= "string" then
		error(`hud:icon("{tostring(key)}") needs a frame "<atlas>/<frame>", got {typeof(frame)}`, 2)
	end
	local icon = resolveIcon(self, frame)
	local node = Methods.node(self, "icon", key, opts)
	node.frame = frame
	node.w = icon.w
	node.h = icon.h
	node.items = icon.items
	return node
end

-- Bars --------------------------------------------------------------------------------------------

-- A value out of `max`. Without `opts.icons`: a meter (`opts.w` its length in virtual px, default 40;
-- the fill is value/max). With `opts.icons = { full = "a/f", half = "a/h"?, empty = "a/e"? }`: a row
-- of icons keyed "<key>/1" …, one per `opts.per` (default 1) of `max` (hearts). A partial icon shows
-- `half` when given (else `full` from half a unit up); a missing `empty` leaves empty units out.
function Methods.bar(self: any, key: string, value: number, max: number, opts: { [string]: any }?): any
	if type(value) ~= "number" or type(max) ~= "number" or max <= 0 then
		error(`hud:bar("{tostring(key)}") needs a number value and a max above 0`, 2)
	end
	local icons = if opts then opts.icons else nil
	if icons == nil then
		local node = Methods.node(self, "bar", key, opts)
		node.value = value
		node.max = max
		return node
	end
	if type(icons) ~= "table" or type(icons.full) ~= "string" then
		error(`hud:bar("{key}"): icons needs at least full = "<atlas>/<frame>"`, 2)
	end
	local per = if opts and type(opts.per) == "number" and opts.per > 0 then opts.per else 1
	local count = math.ceil(max / per - 1e-9)
	local full: string, half: string?, empty: string? = icons.full, icons.half, icons.empty
	local node = container(self, "bar", key, opts, function(h: any)
		for i = 1, count do
			local filled = value - (i - 1) * per
			local frame: string?
			if filled >= per then
				frame = full
			elseif filled > 0 and half ~= nil then
				frame = half
			elseif filled * 2 >= per then
				frame = full
			else
				frame = empty
			end
			if frame ~= nil then
				Methods.icon(h, key .. "/" .. i, frame)
			end
		end
	end)
	node.icons = nil
	node.value = value
	node.max = max
	return node
end

-- Controls ----------------------------------------------------------------------------------------

-- A clickable label. A click arrives as the input event { type = "hud", key = key, action = "click" }
-- (read it with scene:hudClicked(key)). `opts.disabled` grays it and drops clicks.
function Methods.button(self: any, key: string, text: any, opts: { [string]: any }?): any
	local node = Methods.node(self, "button", key, opts)
	node.text = tostring(text)
	return node
end

-- An on/off switch with a label. A click arrives as { type = "hud", key, action = "change",
-- value = not on } (scene:hudChanged(key)); the game decides and shows the new state next frame.
function Methods.toggle(self: any, key: string, text: any, on: boolean, opts: { [string]: any }?): any
	local node = Methods.node(self, "toggle", key, opts)
	node.text = tostring(text)
	node.on = on == true
	return node
end

-- A native slider over 0..1 with a label, in `opts.steps` positions (default 20). A user change
-- arrives as { type = "hud", key, action = "change", value = 0..1 } (scene:hudChanged(key)).
function Methods.slider(self: any, key: string, text: any, value: number, opts: { [string]: any }?): any
	local steps = if opts then opts.steps else nil
	if steps == nil then
		steps = DEFAULT_STEPS
	elseif type(steps) ~= "number" or steps ~= math.floor(steps) or steps < 1 or steps > 1000 then
		error(`hud:slider("{tostring(key)}"): steps must be a whole number 1..1000`, 2)
	end
	local node = Methods.node(self, "slider", key, opts)
	node.text = tostring(text)
	node.value = math.clamp(tonumber(value) or 0, 0, 1)
	node.steps = steps
	return node
end

registry.define("hud", Methods)

return hud
