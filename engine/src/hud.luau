--!strict
-- The minimal HUD builder handed to `scene:hud(hud)` each frame. It produces `frame.hud`: a list of
-- plain HudNode tables in order. Feature 11 (HUD and menus) adds node kinds through
-- `methods.hud` in the registry, building nodes with `hud:node(kind, key, fields)`.
--
-- HudNode: { kind = string, key = string, … } — the text node is
-- { kind = "text", key, text, at = "top-left" | "top" | "top-right" | "left" | "center" | "right" |
--   "bottom-left" | "bottom" | "bottom-right" | nil, x?, y?, class? } plus any other option given.
-- Node tables are reused across frames (keyed by key); they stay valid until the next frame().
-- No metatables (the Tern UI bundle has none): the builder carries registry.hudMethods as fields.

local registry = require("./registry")

export type Hud = {
	nodes: { any },
	text: (self: Hud, key: string, text: any, opts: { [string]: any }?) -> { [string]: any },
	node: (self: Hud, kind: string, key: string, fields: { [string]: any }?) -> { [string]: any },
	[string]: any,
}

local hud = {}

local Methods = {}

function hud.new(): Hud
	local self: any = {
		nodes = {} :: { any },
		_cache = {} :: { [string]: any }, -- key -> the node reused for it
		_used = {} :: { [string]: number }, -- key -> stamp of the frame that last used the cached node
		_stamp = 0,
	}
	for k, fn in registry.hudMethods do
		self[k] = fn
	end
	return self
end

-- Starts a new frame: empties the node list.
function hud.reset(self: any)
	table.clear(self.nodes)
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

registry.define("hud", Methods)

return hud
