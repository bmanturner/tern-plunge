--!strict
-- Menus (feature 11, docs/engine/hud.md): a keyboard/pad/pointer-navigable list of items drawn as HUD
-- nodes in a panel. A scene makes one with `scene:menu(key, opts)`, usually in `enter`; the feature
-- steps every visible menu of the top scene before its `step` (actions with repeat-on-hold, clicks
-- and changes from the HUD as `{type = "hud"}` input events) and draws every visible menu of every
-- scene on the stack after the scene's own `hud`. All state is plain data (in snapshots).
--
-- Also: `scene:hudClicked(key)` and `scene:hudChanged(key)` read this step's HUD events for any node,
-- and the game hook lets `hud:icon` read atlases from `game.assets`.

local registry = require("./registry")

export type Item = {
	id: string,
	text: string,
	toggle: boolean?,
	slider: boolean?,
	value: any,
	disabled: boolean?,
	hidden: boolean?,
	class: string?,
	step: number?,
	[string]: any,
}

export type Actions = {
	up: string?,
	down: string?,
	left: string?,
	right: string?,
	select: string?,
	back: string?,
}

export type Menu = {
	key: string,
	items: { Item },
	index: number,
	visible: boolean,
	title: string?,
	at: string,
	x: number?,
	y: number?,
	class: string?,
	wrap: boolean,
	delay: number,
	rate: number,
	step: number,
	actions: Actions,
	chosen: (self: Menu) -> { string },
	changed: (self: Menu) -> { string },
	back: (self: Menu) -> boolean,
	selected: (self: Menu) -> string?,
	select: (self: Menu, id: string) -> (),
	item: (self: Menu, id: string) -> Item?,
	value: (self: Menu, id: string) -> any,
	set: (self: Menu, id: string, value: any) -> (),
	setItems: (self: Menu, items: { any }) -> (),
	show: (self: Menu) -> (),
	hide: (self: Menu) -> (),
	[string]: any,
}

type State = { scenes: { any } }

local DEFAULT_ACTIONS: { [string]: string } = {
	up = "up",
	down = "down",
	left = "left",
	right = "right",
	select = "confirm",
	back = "back",
}
local ACTION_KEYS = { "up", "down", "left", "right", "select", "back" }

local Methods: { [string]: any } = {}

local function usable(item: Item): boolean
	return not item.disabled and not item.hidden
end

local function indexOf(m: any, id: string): number?
	for i, item in m.items do
		if item.id == id then
			return i
		end
	end
	return nil
end

local function need(m: any, id: any, what: string): number
	local i = if type(id) == "string" then indexOf(m, id) else nil
	if i ~= nil then
		return i
	end
	local ids = {}
	for _, item in m.items do
		table.insert(ids, item.id)
	end
	error(`menu "{m.key}": {what}: no item "{tostring(id)}" (items: {table.concat(ids, ", ")})`, 3)
end

local function round(v: number): number
	return math.round(v * 1e6) / 1e6
end

local function copyItems(key: string, list: any): { Item }
	if type(list) ~= "table" then
		error(`menu "{key}": items must be a list of \{ id = …, text = … }`, 3)
	end
	local out: { Item } = {}
	local seen: { [string]: boolean } = {}
	for i, spec in list do
		if type(spec) ~= "table" or type(spec.id) ~= "string" or spec.id == "" then
			error(`menu "{key}": item {i} needs a non-empty string id`, 3)
		end
		local id: string = spec.id
		if seen[id] then
			error(`menu "{key}": item id "{id}" is used twice`, 3)
		end
		seen[id] = true
		local item: Item = { id = id, text = "" }
		for k, v in spec do
			item[k] = v
		end
		item.text = if spec.text ~= nil then tostring(spec.text) else id
		if spec.toggle and spec.slider then
			error(`menu "{key}": item "{id}" cannot be both a toggle and a slider`, 3)
		elseif spec.toggle then
			item.value = spec.value == true
		elseif spec.slider then
			item.value = math.clamp(tonumber(spec.value) or 0, 0, 1)
		end
		item._key = key .. "/" .. id
		table.insert(out, item)
	end
	return out
end

-- Moves the selection by `dir` (±1) to the next usable item, wrapping when the menu wraps.
local function move(m: any, dir: number)
	local items = m.items
	local n = #items
	local i = m.index
	for _ = 1, n do
		i += dir
		if i < 1 then
			if not m.wrap then
				return
			end
			i = n
		elseif i > n then
			if not m.wrap then
				return
			end
			i = 1
		end
		if usable(items[i]) then
			m.index = i
			return
		end
	end
end

local function firstUsable(items: { Item }): number
	for i, item in items do
		if usable(item) then
			return i
		end
	end
	return if #items > 0 then 1 else 0
end

local function setValue(m: any, item: Item, value: any)
	local v: any
	if item.toggle then
		v = value == true
	elseif item.slider then
		v = round(math.clamp(tonumber(value) or 0, 0, 1))
	else
		v = value
	end
	if item.value ~= v then
		item.value = v
		if (item.toggle or item.slider) and not table.find(m._changed, item.id) then
			table.insert(m._changed, item.id)
		end
	end
end

-- Activates an item (select pressed or clicked): toggles flip, plain items are chosen.
local function activate(m: any, item: Item)
	if item.toggle then
		setValue(m, item, not item.value)
	elseif not item.slider then
		table.insert(m._chosen, item.id)
	end
end

-- Whether a direction action fires this step: on the press, then after `delay` held every `rate`.
local function fire(m: any, input: any, action: string?, dt: number): boolean
	if action == nil then
		return false
	end
	local hold = m._hold
	if input:pressed(action) then
		hold[action] = m.delay
		return true
	end
	if input:held(action) then
		local left = (hold[action] or m.delay) - dt
		if left <= 1e-9 then
			hold[action] = left + m.rate
			return true
		end
		hold[action] = left
		return false
	end
	hold[action] = nil
	return false
end

-- One step of a visible menu: navigation, adjustment, select, back, then HUD events.
local function update(m: any, input: any, dt: number)
	local items = m.items
	local a = m.actions
	local current = items[m.index]
	if current ~= nil and not usable(current) then
		move(m, 1)
	end
	local up = fire(m, input, a.up, dt)
	local down = fire(m, input, a.down, dt)
	if up and not down then
		move(m, -1)
	elseif down and not up then
		move(m, 1)
	end
	local left = fire(m, input, a.left, dt)
	local right = fire(m, input, a.right, dt)
	local item = items[m.index]
	if item ~= nil and usable(item) then
		if item.slider and left ~= right then
			local step = if type(item.step) == "number" then item.step else m.step
			setValue(m, item, item.value + (if right then step else -step))
		elseif item.toggle and ((a.left ~= nil and input:pressed(a.left)) or (a.right ~= nil and input:pressed(a.right))) then
			setValue(m, item, not item.value)
		end
		if a.select ~= nil and input:pressed(a.select) then
			activate(m, item)
		end
	end
	if a.back ~= nil and input:pressed(a.back) then
		m._back = true
	end
	local prefix = m._prefix
	local n = #prefix
	for _, ev in input.applied do
		local key = ev.key
		if ev.type == "hud" and type(key) == "string" and string.sub(key, 1, n) == prefix then
			local i = indexOf(m, string.sub(key, n + 1))
			local hit = if i ~= nil then items[i] else nil
			if i ~= nil and hit ~= nil and usable(hit) then
				m.index = i
				if ev.action == "click" then
					activate(m, hit)
				elseif ev.action == "change" and (hit.toggle or hit.slider) then
					setValue(m, hit, ev.value)
				end
			end
		end
	end
end

-- Draws the menu's items into its panel (the panel body; bound once per menu).
local function drawItems(m: any, h: any)
	local io = m._io
	for i, item in m.items do
		if not item.hidden then
			io.selected = if i == m.index then true else nil
			io.disabled = if item.disabled then true else nil
			io.class = item.class
			if item.toggle then
				h:toggle(item._key, item.text, item.value == true, io)
			elseif item.slider then
				h:slider(item._key, item.text, item.value, io)
			else
				h:button(item._key, item.text, io)
			end
		end
	end
end

local function draw(m: any, h: any)
	local po = m._po
	po.at = m.at
	po.x = m.x
	po.y = m.y
	po.class = m.class
	po.title = m.title
	local sel = m.items[m.index]
	po.sel = if sel ~= nil then sel.id else nil
	h:panel(m.key, po, m._body)
end

-- Menu methods ------------------------------------------------------------------------------------

-- The ids of plain items chosen this step (select pressed on them, or clicked), in order.
function Methods.chosen(self: any): { string }
	return self._chosen
end

-- The ids of toggle and slider items whose value changed this step.
function Methods.changed(self: any): { string }
	return self._changed
end

-- The back action was pressed this step (while the menu was visible).
function Methods.back(self: any): boolean
	return self._back
end

-- The id of the selected item (nil for an empty menu).
function Methods.selected(self: any): string?
	local item = self.items[self.index]
	return if item ~= nil then item.id else nil
end

-- Moves the selection to item `id`.
function Methods.select(self: any, id: string)
	self.index = need(self, id, "select")
end

-- The item table of `id` (plain data: set `disabled`, `hidden`, `text` on it directly), or nil.
function Methods.item(self: any, id: string): Item?
	local i = indexOf(self, id)
	return if i ~= nil then self.items[i] else nil
end

-- The value of item `id` (toggle: boolean, slider: 0..1).
function Methods.value(self: any, id: string): any
	return self.items[need(self, id, "value")].value
end

-- Sets the value of item `id` (does not count as a change by the player).
function Methods.set(self: any, id: string, value: any)
	local item = self.items[need(self, id, "set")]
	if item.toggle then
		item.value = value == true
	elseif item.slider then
		item.value = round(math.clamp(tonumber(value) or 0, 0, 1))
	else
		item.value = value
	end
end

-- Replaces the items, keeping the selection on the same id when it is still there.
function Methods.setItems(self: any, items: { any })
	local was = Methods.selected(self)
	self.items = copyItems(self.key, items)
	local i = if was ~= nil then indexOf(self, was) else nil
	self.index = if i ~= nil and usable(self.items[i]) then i else firstUsable(self.items)
end

function Methods.show(self: any)
	self.visible = true
end

function Methods.hide(self: any)
	self.visible = false
	table.clear(self._hold)
end

-- Scene methods -----------------------------------------------------------------------------------

local function actionName(scene: any, key: string, opts: any, which: string): string?
	local given = opts[which]
	if given == false then
		return nil
	end
	local known = scene.input:actions()
	if given == nil then
		local name = DEFAULT_ACTIONS[which]
		return if table.find(known, name) then name else nil
	end
	if type(given) ~= "string" or not table.find(known, given) then
		error(`menu "{key}": {which} = {tostring(given)} is not an action (actions: {table.concat(known, ", ")})`, 3)
	end
	return given
end

local function number(key: string, opts: any, name: string, default: number): number
	local v = opts[name]
	if v == nil then
		return default
	end
	if type(v) ~= "number" or v <= 0 then
		error(`menu "{key}": {name} must be a number above 0`, 3)
	end
	return v
end

local function offset(key: string, opts: any, name: string): number?
	local v = opts[name]
	if v ~= nil and type(v) ~= "number" then
		error(`menu "{key}": {name} must be a number (virtual px)`, 3)
	end
	return v
end

-- A live menu from checked plain fields (key, items already copied, index, visible, title, at, x, y,
-- class, wrap, delay, rate, step, actions, hold), registered on the scene.
local function make(menus: any, f: any): Menu
	local m: any = {
		key = f.key,
		items = f.items,
		index = f.index,
		visible = f.visible,
		title = f.title,
		at = f.at,
		x = f.x,
		y = f.y,
		class = f.class,
		wrap = f.wrap,
		delay = f.delay,
		rate = f.rate,
		step = f.step,
		actions = f.actions,
		_chosen = {} :: { string },
		_changed = {} :: { string },
		_back = false,
		_hold = f.hold or {} :: { [string]: number }, -- direction action -> seconds to its next repeat
		_prefix = f.key .. "/",
		_po = {} :: { [string]: any }, -- panel options, reused each frame
		_io = {} :: { [string]: any }, -- item options, reused each frame
	}
	for k, fn in Methods do
		m[k] = fn
	end
	m._body = function(h: any)
		drawItems(m, h)
	end
	menus.byKey[f.key] = m
	table.insert(menus.list, m)
	return m
end

-- scene:menu(key, opts) -> Menu: the scene's menu `key`, made on the first call (later calls return
-- it as it is; change it with its methods). See docs/engine/hud.md for the options.
local function newMenu(self: any, key: string, opts: { [string]: any }?): Menu
	if type(key) ~= "string" or key == "" then
		error(`scene:menu needs a non-empty string key, got {tostring(key)}`, 2)
	end
	local menus = self._menus
	if menus == nil then
		error("scene:menu: the menu feature is not registered for this scene", 2)
	end
	local existing = menus.byKey[key]
	if existing ~= nil then
		return existing
	end
	local o: any = opts or {}
	local actions: Actions = {}
	for _, which in ACTION_KEYS do
		(actions :: any)[which] = actionName(self, key, o, which)
	end
	local items = copyItems(key, o.items or {})
	return make(menus, {
		key = key,
		items = items,
		index = firstUsable(items),
		visible = o.visible ~= false,
		title = if o.title ~= nil then tostring(o.title) else nil,
		at = if type(o.at) == "string" then o.at else "center",
		x = offset(key, o, "x"),
		y = offset(key, o, "y"),
		class = o.class,
		wrap = o.wrap ~= false,
		delay = number(key, o, "delay", 0.4),
		rate = number(key, o, "rate", 0.1),
		step = number(key, o, "step", 0.1),
		actions = actions,
	})
end

-- game:restore: rebuilds one scene's menus from its snapshot entry, in their creation order, and swaps
-- the plain copies kept in the scene's own fields for the live menus.
local function restoreScene(inst: any, saved: any)
	local menus = inst._menus
	if menus == nil or type(saved) ~= "table" then
		return
	end
	local list: { any } = {}
	for key, entry in saved do
		if type(key) == "string" and type(entry) == "table" then
			entry.key = key
			table.insert(list, entry)
		end
	end
	table.sort(list, function(a: any, b: any): boolean
		return (tonumber(a.order) or 0) < (tonumber(b.order) or 0)
	end)
	for _, e in list do
		if menus.byKey[e.key] == nil then
			local actions: any = {}
			if type(e.actions) == "table" then
				for _, which in ACTION_KEYS do
					local name = e.actions[which]
					actions[which] = if type(name) == "string" then name else nil
				end
			end
			local items = copyItems(e.key, if type(e.items) == "table" then e.items else {})
			local index = tonumber(e.index) or firstUsable(items)
			make(menus, {
				key = e.key,
				items = items,
				index = if items[index] ~= nil then index else firstUsable(items),
				visible = e.visible ~= false,
				title = e.title,
				at = if type(e.at) == "string" then e.at else "center",
				x = tonumber(e.x),
				y = tonumber(e.y),
				class = e.class,
				wrap = e.wrap ~= false,
				delay = tonumber(e.delay) or 0.4,
				rate = tonumber(e.rate) or 0.1,
				step = tonumber(e.step) or 0.1,
				actions = actions,
				hold = if type(e.hold) == "table" then e.hold else nil,
			})
		end
	end
	for k, v in inst do
		if type(v) == "table" and not v._entity and type(v.key) == "string" and type(v.items) == "table" and type(v.actions) == "table" then
			local live = menus.byKey[v.key]
			if live ~= nil and live ~= v then
				inst[k] = live
			end
		end
	end
end

-- The value of the last `change` HUD event for node `key` this step (toggle: boolean, slider: 0..1),
-- or nil when there was none.
local function hudChanged(self: any, key: string): any
	local out: any = nil
	for _, ev in self.input.applied do
		if ev.type == "hud" and ev.key == key and ev.action == "change" then
			out = ev.value
		end
	end
	return out
end

-- HUD node `key` (a button or any clickable node) was clicked this step.
local function hudClicked(self: any, key: string): boolean
	for _, ev in self.input.applied do
		if ev.type == "hud" and ev.key == key and ev.action == "click" then
			return true
		end
	end
	return false
end

registry.feature({
	name = "menu",
	order = 80,
	game = function(game: any): any
		local h = game._hud
		if type(h) == "table" then
			h._game = game -- hud:icon reads atlases from game.assets
		end
		local state: State = { scenes = {} }
		return state
	end,
	scene = function(scene: any, state: State)
		scene._menus = { list = {}, byKey = {} }
		table.insert(state.scenes, scene)
	end,
	exit = function(scene: any, state: State)
		local i = table.find(state.scenes, scene)
		if i ~= nil then
			table.remove(state.scenes, i)
		end
	end,
	prestep = function(scene: any, dt: number, _state: State)
		local menus = scene._menus
		if menus == nil then
			return
		end
		for _, m in menus.list do
			table.clear(m._chosen)
			table.clear(m._changed)
			m._back = false
			if m.visible then
				update(m, scene.input, dt)
			end
		end
	end,
	hud = function(scene: any, h: any, _state: State)
		local menus = scene._menus
		if menus == nil then
			return
		end
		for _, m in menus.list do
			if m.visible then
				draw(m, h)
			end
		end
	end,
	snapshot = function(_game: any, state: State): any
		local out: { [string]: any } = {}
		for _, scene in state.scenes do
			local list = scene._menus.list
			if #list > 0 then
				local per: { [string]: any } = {}
				for i, m in list do
					local values: { [string]: any } = {}
					for _, item in m.items do
						if item.toggle or item.slider then
							values[item.id] = item.value
						end
					end
					per[m.key] = {
						selected = Methods.selected(m),
						index = m.index,
						visible = m.visible,
						values = values,
						-- the rest is for game:restore
						order = i,
						items = m.items,
						title = m.title,
						at = m.at,
						x = m.x,
						y = m.y,
						class = m.class,
						wrap = m.wrap,
						delay = m.delay,
						rate = m.rate,
						step = m.step,
						actions = m.actions,
						hold = m._hold,
					}
				end
				out[scene.name] = per
			end
		end
		return out
	end,
	-- game:restart discards the scenes (their menus go with them); game:restore rebuilds each scene's.
	restore = function(game: any, data: any, _state: State)
		if type(data) ~= "table" then
			return
		end
		for _, inst in game._stack do
			restoreScene(inst, data[inst.name])
		end
	end,
	methods = {
		scene = {
			menu = newMenu,
			hudClicked = hudClicked,
			hudChanged = hudChanged,
		},
	},
})

return {}
