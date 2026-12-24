--!strict
-- Named actions over keys, pointer buttons and gamepad buttons, with per-step edges.
--
-- Events are queued with `push` between steps and applied in order by `begin` at the start of a step,
-- so a press and a release that both arrive before one step register as pressed and released in that
-- step. Repeated keydowns without a keyup are not new presses. A `blur` releases everything.
--
-- Binding names: DOM key names ("ArrowLeft", "a", " " for Space; single characters are lowercased so
-- Shift does not strand a key), "pointer:primary" / "pointer:middle" / "pointer:secondary",
-- "pad:<button>" (any pad) and "pad<n>:<button>" (pad n).

export type Input = {
	pointer: { x: number, y: number },
	wheel: { dx: number, dy: number },
	applied: { any },
	pressed: (self: Input, action: string) -> boolean,
	held: (self: Input, action: string) -> boolean,
	released: (self: Input, action: string) -> boolean,
	axis: (self: Input, negative: string, positive: string) -> number,
	keyPressed: (self: Input, binding: string) -> boolean,
	keyHeld: (self: Input, binding: string) -> boolean,
	keyReleased: (self: Input, binding: string) -> boolean,
	pointerPressed: (self: Input, button: string?) -> boolean,
	pointerHeld: (self: Input, button: string?) -> boolean,
	pointerReleased: (self: Input, button: string?) -> boolean,
	padaxis: (self: Input, axis: string, pad: number?) -> number,
	bind: (self: Input, action: string, list: { string }) -> (),
	unbind: (self: Input, action: string) -> (),
	bindingsOf: (self: Input, action: string) -> { string },
	actions: (self: Input) -> { string },
	snapshot: (self: Input) -> { [string]: any },
	reset: (self: Input) -> (),
	restore: (self: Input, state: { [string]: any }) -> (),
	push: (self: Input, ev: any) -> (),
	begin: (self: Input) -> (),
	apply: (self: Input, ev: any) -> (),
	[string]: any,
}

local input = {}

-- Methods, copied onto each input state at creation (no metatables in the Tern UI bundle).
local Input: { [string]: any } = {}

local BUTTONS = { [0] = "primary", [1] = "middle", [2] = "secondary" }

local function normalize(name: string): string
	if #name == 1 then
		return string.lower(name)
	end
	return name
end
input.normalize = normalize

local function pointerSource(button: any): string
	local b = if button == nil then 0 else button
	return "pointer:" .. (BUTTONS[b] or tostring(b))
end

local function sortedKeys(set: { [string]: any }): { string }
	local out = {}
	for k in set do
		table.insert(out, k)
	end
	table.sort(out)
	return out
end

local function rebuild(self: any)
	local reverse: { [string]: { string } } = {}
	for _, action in sortedKeys(self.bindings) do
		for _, b in self.bindings[action] do
			local list = reverse[b]
			if list == nil then
				list = {}
				reverse[b] = list
			end
			if not table.find(list, action) then
				table.insert(list, action)
			end
		end
	end
	self.reverse = reverse
	-- Recount held actions from the sources that are down now (no edges on rebinding).
	table.clear(self.count)
	for src in self.down do
		self.stamp += 1
		for _, alias in self:_aliases(src) do
			local actions = reverse[alias]
			if actions then
				for _, a in actions do
					if self.mark[a] ~= self.stamp then
						self.mark[a] = self.stamp
						self.count[a] = (self.count[a] or 0) + 1
					end
				end
			end
		end
	end
end

local function checkBindings(action: string, list: any): { string }
	if type(list) ~= "table" then
		error(`bindings for action "{action}" must be a list of key names`, 3)
	end
	local out = {}
	for i, b in list do
		if type(b) ~= "string" or b == "" then
			error(`action "{action}": binding {i} must be a non-empty string`, 3)
		end
		table.insert(out, normalize(b))
	end
	return out
end

-- A new input state over `actions` ({ action = { binding, … } }).
function input.new(actions: { [string]: { string } }?): Input
	local self: any = {
		bindings = {} :: { [string]: { string } },
		reverse = {} :: { [string]: { string } },
		down = {} :: { [string]: boolean }, -- physical sources held now
		aliasCount = {} :: { [string]: number }, -- binding name -> sources down
		aliasPressed = {} :: { [string]: boolean },
		aliasReleased = {} :: { [string]: boolean },
		count = {} :: { [string]: number }, -- action -> sources down
		pressedSet = {} :: { [string]: boolean },
		releasedSet = {} :: { [string]: boolean },
		mark = {} :: { [string]: number },
		stamp = 0,
		aliasCache = {} :: { [string]: { string } },
		queue = {} :: { any },
		applied = {} :: { any }, -- the events applied at the start of the current step (the replay record)
		pointer = { x = 0, y = 0 },
		wheel = { dx = 0, dy = 0 },
		axes = {} :: { [string]: number }, -- "pad<n>:<axis>" -> value
	}
	for k, fn in Input do
		self[k] = fn
	end
	if actions then
		for action, list in actions do
			self.bindings[action] = checkBindings(action, list)
		end
	end
	rebuild(self)
	return self
end

-- The binding names a physical source satisfies.
function Input._aliases(self: any, src: string): { string }
	local cached = self.aliasCache[src]
	if cached then
		return cached
	end
	local list: { string }
	local n, button = string.match(src, "^pad(%d+):(.+)$")
	if n and button then
		list = { "pad:" .. button, src }
	else
		list = { src }
	end
	self.aliasCache[src] = list
	return list
end

local function setSource(self: any, src: string, isDown: boolean)
	if (self.down[src] == true) == isDown then
		return -- key repeat, or a release of something not held
	end
	self.down[src] = if isDown then true else nil
	local delta = if isDown then 1 else -1
	self.stamp += 1
	local stamp = self.stamp
	for _, alias in self:_aliases(src) do
		local before = self.aliasCount[alias] or 0
		local after = before + delta
		self.aliasCount[alias] = if after > 0 then after else nil
		if before == 0 and after > 0 then
			self.aliasPressed[alias] = true
		elseif before > 0 and after == 0 then
			self.aliasReleased[alias] = true
		end
		local actions = self.reverse[alias]
		if actions then
			for _, a in actions do
				if self.mark[a] ~= stamp then
					self.mark[a] = stamp
					local b = self.count[a] or 0
					local c = b + delta
					self.count[a] = if c > 0 then c else nil
					if b == 0 and c > 0 then
						self.pressedSet[a] = true
					elseif b > 0 and c == 0 then
						self.releasedSet[a] = true
					end
				end
			end
		end
	end
end

local function releaseAll(self: any)
	for _, src in sortedKeys(self.down) do
		setSource(self, src, false)
	end
end

-- Applies one event now (the kernel calls this from `begin`; tests may call it directly).
function Input.apply(self: any, ev: any)
	local kind = ev.type
	if kind == "keydown" or kind == "keyup" then
		if type(ev.key) == "string" and ev.key ~= "" then
			setSource(self, normalize(ev.key), kind == "keydown")
		end
	elseif kind == "pointerdown" or kind == "pointerup" or kind == "pointermove" then
		if type(ev.x) == "number" and type(ev.y) == "number" then
			self.pointer.x, self.pointer.y = ev.x, ev.y
		end
		if kind ~= "pointermove" then
			setSource(self, pointerSource(ev.button), kind == "pointerdown")
		end
	elseif kind == "wheel" then
		self.wheel.dx += tonumber(ev.dx) or 0
		self.wheel.dy += tonumber(ev.dy) or 0
	elseif kind == "pad" then
		if type(ev.button) == "string" then
			setSource(self, `pad{ev.pad or 1}:{ev.button}`, ev.down == true)
		end
	elseif kind == "padaxis" then
		if type(ev.axis) == "string" then
			self.axes[`pad{ev.pad or 1}:{ev.axis}`] = tonumber(ev.value) or 0
		end
	elseif kind == "blur" then
		releaseAll(self)
	end
end

-- Queues an event for the next step.
function Input.push(self: any, ev: any)
	table.insert(self.queue, ev)
end

-- Starts a step: clears last step's edges, then applies every queued event in order.
-- Afterwards `self.applied` lists exactly those events (valid until the next `begin`).
function Input.begin(self: any)
	table.clear(self.pressedSet)
	table.clear(self.releasedSet)
	table.clear(self.aliasPressed)
	table.clear(self.aliasReleased)
	self.wheel.dx, self.wheel.dy = 0, 0
	local events = self.queue
	self.queue = self.applied
	table.clear(self.queue)
	self.applied = events
	for _, ev in events do
		Input.apply(self, ev)
	end
end

local function check(self: any, action: string)
	if self.bindings[action] == nil then
		local names = sortedKeys(self.bindings)
		local known = if #names > 0 then table.concat(names, ", ") else "none defined"
		error(`unknown action "{tostring(action)}" (actions: {known})`, 3)
	end
end

-- The action went down during this step.
function Input.pressed(self: any, action: string): boolean
	check(self, action)
	return self.pressedSet[action] == true
end

-- The action is down now (after this step's events).
function Input.held(self: any, action: string): boolean
	check(self, action)
	return self.count[action] ~= nil
end

-- The action came up during this step.
function Input.released(self: any, action: string): boolean
	check(self, action)
	return self.releasedSet[action] == true
end

-- -1, 0 or 1 from two held actions (both held cancel out).
function Input.axis(self: any, negative: string, positive: string): number
	check(self, negative)
	check(self, positive)
	local v = 0
	if self.count[negative] ~= nil then
		v -= 1
	end
	if self.count[positive] ~= nil then
		v += 1
	end
	return v
end

-- Raw binding names (a key, "pointer:primary", "pad:a", "pad2:a") without an action.
function Input.keyPressed(self: any, binding: string): boolean
	return self.aliasPressed[normalize(binding)] == true
end

function Input.keyHeld(self: any, binding: string): boolean
	return self.aliasCount[normalize(binding)] ~= nil
end

function Input.keyReleased(self: any, binding: string): boolean
	return self.aliasReleased[normalize(binding)] == true
end

-- Pointer buttons: "primary" (default), "middle", "secondary".
function Input.pointerPressed(self: any, button: string?): boolean
	return self.aliasPressed["pointer:" .. (button or "primary")] == true
end

function Input.pointerHeld(self: any, button: string?): boolean
	return self.aliasCount["pointer:" .. (button or "primary")] ~= nil
end

function Input.pointerReleased(self: any, button: string?): boolean
	return self.aliasReleased["pointer:" .. (button or "primary")] == true
end

-- Last reported value of a gamepad axis (-1..1), 0 if never reported.
function Input.padaxis(self: any, axis: string, pad: number?): number
	return self.axes[`pad{pad or 1}:{axis}`] or 0
end

-- Replaces the bindings of an action (creating it if new). Held state is recounted, without edges.
function Input.bind(self: any, action: string, list: { string })
	if type(action) ~= "string" or action == "" then
		error("input:bind needs an action name", 2)
	end
	self.bindings[action] = checkBindings(action, list)
	rebuild(self)
end

-- Removes an action.
function Input.unbind(self: any, action: string)
	check(self, action)
	self.bindings[action] = nil
	self.pressedSet[action] = nil
	self.releasedSet[action] = nil
	rebuild(self)
end

-- A copy of an action's bindings.
function Input.bindingsOf(self: any, action: string): { string }
	check(self, action)
	return table.clone(self.bindings[action])
end

-- Sorted action names.
function Input.actions(self: any): { string }
	return sortedKeys(self.bindings)
end

-- Plain-data view for snapshots: held actions, down sources, pointer, gamepad axes ("pad<n>:<axis>").
function Input.snapshot(self: any): { [string]: any }
	return {
		held = sortedKeys(self.count),
		down = sortedKeys(self.down),
		pointer = { x = self.pointer.x, y = self.pointer.y },
		axes = table.clone(self.axes),
	}
end

-- Forgets everything but the bindings: held sources, queued and applied events, edges, pointer,
-- wheel and axes (game:restart).
function Input.reset(self: any)
	table.clear(self.queue)
	table.clear(self.applied)
	table.clear(self.down)
	table.clear(self.aliasCount)
	table.clear(self.aliasPressed)
	table.clear(self.aliasReleased)
	table.clear(self.count)
	table.clear(self.pressedSet)
	table.clear(self.releasedSet)
	table.clear(self.axes)
	self.pointer.x, self.pointer.y = 0, 0
	self.wheel.dx, self.wheel.dy = 0, 0
end

-- Back to a state from `snapshot()` (game:restore): the held sources and actions, pointer and axes,
-- without edges. Sources no binding uses are kept (bindings may come later).
function Input.restore(self: any, state: { [string]: any })
	Input.reset(self)
	local down = state.down
	if type(down) == "table" then
		for _, src in down do
			if type(src) == "string" and not self.down[src] then
				self.down[src] = true
				for _, alias in self:_aliases(src) do
					self.aliasCount[alias] = (self.aliasCount[alias] or 0) + 1
				end
			end
		end
	end
	rebuild(self) -- recounts held actions from the sources down
	local p = state.pointer
	if type(p) == "table" then
		self.pointer.x, self.pointer.y = tonumber(p.x) or 0, tonumber(p.y) or 0
	end
	local axes = state.axes
	if type(axes) == "table" then
		for k, v in axes do
			if type(k) == "string" and type(v) == "number" then
				self.axes[k] = v
			end
		end
	end
end

return input
