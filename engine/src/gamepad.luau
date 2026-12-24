--!strict
-- Gamepad (feature 24): analog sticks and controller tracking on top of the kernel's pad buttons.
--
-- The kernel already turns `pad` messages into `pad`/`padaxis` input events and binds `pad:<button>` /
-- `pad<n>:<button>`. This feature adds, on the game's input state (`game.controls`, `scene.input`):
--   * stick bindings `pad:lx-`, `pad:lx+`, `pad:ly-`, `pad:ly+` (also `rx`/`ry`, triggers `lt+`/`rt+`,
--     and `pad<n>:…` for one pad): they press like buttons past `threshold`, and make
--     `input:axis(neg, pos)` analog (keys and buttons give -1/0/1; the larger magnitude wins);
--   * a radial deadzone for sticks (`input.deadzone`), `input:stick("left"|"right", n?) -> x, y`;
--   * connection tracking from helper lines (`pad <n> connected <name>`, `pad <n> disconnected`) or
--     `{kind="pad", pad, connected, name}` messages: `padconnected`/`paddisconnected` input events,
--     `game.pads[n] = {name, connected}`, and `scene:onPad(n, connected, name)`;
--   * `input:lastDevice() -> "keyboard" | "pointer" | "pad"`;
--   * the host request `{kind="audio", line="pads on"}`, sent once when any action binds a pad.
-- It wraps the input state's `begin`, `apply`, `axis` and `bind` fields (methods are plain fields; no
-- metatables). See docs/engine/gamepad.md.

local registry = require("./registry")

export type PadInfo = { name: string, connected: boolean }

export type Options = {
	deadzone: number?, -- radial deadzone for sticks, axial for other axes (default 0.15)
	threshold: number?, -- a stick binding presses at this deflection (default 0.5)
	release: number?, -- … and releases below this one (default 0.8 × threshold)
}

type AxisBinding = { pad: number?, axis: string, sign: number }

type State = {
	input: any,
	game: any,
	pads: { [number]: PadInfo },
	padList: { number }, -- every pad seen (connected or reporting axes), ascending
	axes: { [number]: { [string]: number } }, -- pad -> axis -> raw value
	synth: { [string]: boolean }, -- stick-button sources this feature pressed
	sources: { [number]: { [string]: string } }, -- pad -> button -> "pad<n>:<button>" (cache)
	ev: { type: string, pad: number, button: string, down: boolean }, -- scratch event
	device: string,
	padsSent: boolean, -- `pads on` was requested (some action binds a pad)
	helperSeen: boolean, -- a helper `ready` or `exit` arrived (the next `ready` is a new process)
	origApply: (any, any) -> (),
}

local gamepad = {}

-- Stick axes and their partner (radial deadzone); other axes (triggers) get an axial deadzone.
local PARTNER: { [string]: string } = { lx = "ly", ly = "lx", rx = "ry", ry = "rx" }
local STICKS: { [string]: { string } } = { left = { "lx", "ly" }, right = { "rx", "ry" } }

-- Binding name -> parsed stick binding, or false when it is not one ("pad:a", "ArrowLeft", …).
local parsed: { [string]: AxisBinding | false } = {}

local function axisBinding(b: string): AxisBinding?
	local p = parsed[b]
	if p == nil then
		local n, axis, sign = string.match(b, "^pad(%d*):(%a+)([%+%-])$")
		local made: AxisBinding | false = false
		if n ~= nil and axis ~= nil and sign ~= nil then
			made = { pad = tonumber(n), axis = axis, sign = if sign == "+" then 1 else -1 }
		end
		parsed[b] = made
		p = made
	end
	if not p then
		return nil
	end
	return p
end

-- Axis name -> { "<axis>+", "<axis>-" } (the stick-button names).
local buttonNames: { [string]: { string } } = {}

local function buttonsOf(axis: string): { string }
	local names = buttonNames[axis]
	if names == nil then
		names = { axis .. "+", axis .. "-" }
		buttonNames[axis] = names
	end
	return names
end

local function hasPadBinding(list: any): boolean
	if type(list) ~= "table" then
		return false
	end
	for _, b in list do
		if type(b) == "string" and string.match(b, "^pad%d*:") then
			return true
		end
	end
	return false
end

local function anyPadBinding(actions: any): boolean
	if type(actions) ~= "table" then
		return false
	end
	for _, list in actions do
		if hasPadBinding(list) then
			return true
		end
	end
	return false
end

local function padNumber(p: any): number
	return tonumber(p) or 1
end

local function track(st: State, n: number)
	if not table.find(st.padList, n) then
		table.insert(st.padList, n)
		table.sort(st.padList)
	end
end

local function axesOf(st: State, n: number): { [string]: number }
	local axes = st.axes[n]
	if axes == nil then
		axes = {}
		st.axes[n] = axes
		track(st, n)
	end
	return axes
end

local function sourceName(st: State, n: number, button: string): string
	local per = st.sources[n]
	if per == nil then
		per = {}
		st.sources[n] = per
	end
	local s = per[button]
	if s == nil then
		s = `pad{n}:{button}`
		per[button] = s
	end
	return s
end

-- Presses or releases a pad source through the kernel (edges included), bypassing this feature.
local function setButton(st: State, n: number, button: string, down: boolean)
	local ev = st.ev
	ev.pad, ev.button, ev.down = n, button, down
	st.origApply(st.input, ev)
end

-- (x, y) with a radial deadzone, rescaled so the edge of the deadzone is 0 and full deflection is 1.
local function radial(dz: number, x: number, y: number): (number, number)
	local m = math.sqrt(x * x + y * y)
	if m <= dz then
		return 0, 0
	end
	local s = math.min((m - dz) / (1 - dz), 1) / m
	return x * s, y * s
end

-- How far pad axes `axes` push `axis` in direction `sign`, after the deadzone (0..1).
local function component(dz: number, axes: { [string]: number }, axis: string, sign: number): number
	local v = axes[axis] or 0
	local partner = PARTNER[axis]
	if partner then
		local x = radial(dz, v, axes[partner] or 0)
		v = x
	else
		local m = math.abs(v)
		if m <= dz then
			return 0
		end
		v = math.sign(v) * math.min((m - dz) / (1 - dz), 1)
	end
	local c = v * sign
	return if c > 0 then c else 0
end

-- 1 if a key or button binding of the action is held (stick bindings do not count), else 0.
local function digitalOf(input: any, action: string): number
	for _, b in input.bindings[action] do
		if axisBinding(b) == nil and input.aliasCount[b] ~= nil then
			return 1
		end
	end
	return 0
end

-- How far pad `n` (axes `axes`) pushes the action through its stick bindings, after the deadzone (0..1).
local function analogOf(input: any, action: string, n: number, axes: { [string]: number }): number
	local dz = input.deadzone
	local analog = 0
	for _, b in input.bindings[action] do
		local ab = axisBinding(b)
		if ab then
			local pad = ab.pad
			if pad == nil or pad == n then
				analog = math.max(analog, component(dz, axes, ab.axis, ab.sign))
			end
		end
	end
	return analog
end

-- Stick-as-button: press `<axis>+`/`<axis>-` past the threshold, release below the release point.
local function stickButtons(st: State, n: number, axis: string, value: number)
	local input = st.input
	local names = buttonsOf(axis)
	for i = 1, 2 do
		local sign = if i == 1 then 1 else -1
		local button = names[i]
		local src = sourceName(st, n, button)
		local c = value * sign
		local isDown = input.down[src] == true
		if not isDown and c >= input.threshold then
			setButton(st, n, button, true)
			st.synth[src] = true
		elseif isDown and c < input.release then
			setButton(st, n, button, false)
			st.synth[src] = nil
		end
	end
end

local function notify(st: State, n: number, connected: boolean, name: string)
	local game = st.game
	if game == nil then
		return
	end
	local top = game:current()
	local onPad = if top then top.onPad else nil
	if type(onPad) == "function" then
		(onPad :: any)(top, n, connected, name)
	end
end

-- Releases everything pad `n` holds (with released edges) and forgets its axes.
local function releasePad(st: State, n: number)
	local input = st.input
	local prefix = `pad{n}:`
	local held: { string } = {}
	for src in input.down do
		if string.sub(src, 1, #prefix) == prefix then
			table.insert(held, src)
		end
	end
	table.sort(held)
	for _, src in held do
		setButton(st, n, string.sub(src, #prefix + 1), false)
		st.synth[src] = nil
	end
	local axes = st.axes[n]
	if axes then
		for axis in axes do
			input.axes[`{prefix}{axis}`] = nil
		end
		table.clear(axes)
	end
end

-- The helper reports every button and axis from 0 again after a connect (and after each `pads on`),
-- so a connect starts the pad from rest. onPad hears only real changes.
local function connect(st: State, n: number, name: string)
	releasePad(st, n)
	local info = st.pads[n]
	local was = info ~= nil and info.connected and info.name == name
	if info == nil then
		info = { name = name, connected = true }
		st.pads[n] = info
	else
		info.name = name
		info.connected = true
	end
	track(st, n)
	if not was then
		notify(st, n, true, name)
	end
end

local function disconnect(st: State, n: number)
	releasePad(st, n)
	local info = st.pads[n]
	if info == nil then
		info = { name = "gamepad", connected = false }
		st.pads[n] = info
		track(st, n)
		return
	end
	if info.connected then
		info.connected = false
		notify(st, n, false, info.name)
	end
end

-- Releases the stick buttons this feature holds (a blur; the kernel released the rest).
local function releaseSticks(st: State)
	local input = st.input
	local held: { string } = {}
	for src in st.synth do
		if input.down[src] then
			table.insert(held, src)
		end
	end
	table.sort(held)
	for _, src in held do
		local n, button = string.match(src, "^pad(%d+):(.+)$")
		if n and button then
			setButton(st, padNumber(n), button, false)
		end
	end
	table.clear(st.synth)
end

-- This feature's view of one input event, after the kernel applied it.
local function process(st: State, ev: any)
	local kind = ev.type
	if kind == "keydown" then
		st.device = "keyboard"
	elseif kind == "pointerdown" or kind == "pointermove" or kind == "wheel" then
		st.device = "pointer"
	elseif kind == "pad" then
		if ev.down == true and type(ev.button) == "string" then
			st.device = "pad"
		end
	elseif kind == "padaxis" then
		local axis = ev.axis
		if type(axis) == "string" then
			local input = st.input
			local n = padNumber(ev.pad)
			local value = tonumber(ev.value) or 0
			axesOf(st, n)[axis] = value
			input.axes[sourceName(st, n, axis)] = value -- same key as the kernel's
			if math.abs(value) > input.deadzone then
				st.device = "pad"
			end
			stickButtons(st, n, axis, value)
		end
	elseif kind == "padconnected" then
		local name = ev.name
		connect(st, padNumber(ev.pad), if type(name) == "string" and name ~= "" then name else "gamepad")
	elseif kind == "paddisconnected" then
		disconnect(st, padNumber(ev.pad))
	elseif kind == "blur" then
		releaseSticks(st)
	end
end

local function setting(opts: { [string]: any }, key: string, default: number, lo: number, hi: number): number
	local v = opts[key]
	if v == nil then
		return default
	end
	if type(v) ~= "number" or v ~= v or v < lo or v > hi then
		error(`gamepad option "{key}" must be a number from {lo} to {hi}, got {tostring(v)}`, 3)
	end
	return v
end

-- Adds the gamepad layer to an input state (the feature does this to `game.controls`; call it yourself
-- on a standalone `plunge.input.new` state). Returns the feature state.
function gamepad.attach(input: any, opts: Options?): any
	if type(input) ~= "table" or type(input.begin) ~= "function" then
		error("gamepad.attach needs an input state", 2)
	end
	if input._gamepad ~= nil then
		error("gamepad.attach: this input state already has the gamepad layer", 2)
	end
	local o: { [string]: any } = (opts :: any) or {}
	if type(o) ~= "table" then
		error("gamepad options must be a table { deadzone, threshold, release }", 2)
	end
	input.deadzone = setting(o, "deadzone", 0.15, 0, 0.99)
	input.threshold = setting(o, "threshold", 0.5, 0.01, 1)
	input.release = setting(o, "release", input.threshold * 0.8, 0, input.threshold)

	local st: State = {
		input = input,
		game = nil,
		pads = {},
		padList = {},
		axes = {},
		synth = {},
		sources = {},
		ev = { type = "pad", pad = 1, button = "", down = false },
		device = "keyboard",
		padsSent = false,
		helperSeen = false,
		origApply = input.apply,
	}
	input._gamepad = st
	input.pads = st.pads

	local origBegin: (any) -> () = input.begin
	local origAxis: (any, string, string) -> number = input.axis
	local origBind: (any, string, { string }) -> () = input.bind

	-- The kernel's begin clears the edges and applies the queue; it runs here on an empty queue so that
	-- each event is applied and then seen by this feature in order (a connect resets a pad, then the
	-- presses after it in the same step count). `applied` keeps its meaning: this step's events.
	local spare: { any } = {}
	input.begin = function(self: any)
		local events = self.queue
		self.queue = spare
		origBegin(self)
		spare = self.applied
		self.applied = events
		for _, ev in events do
			st.origApply(self, ev)
			process(st, ev)
		end
	end

	input.apply = function(self: any, ev: any)
		st.origApply(self, ev)
		process(st, ev)
	end

	-- Analog when a stick drives it: -1..1. Keys and buttons give -1/0/1. Each pad's sticks give
	-- positive minus negative; the largest magnitude wins, across pads and against the keys.
	input.axis = function(self: any, negative: string, positive: string): number
		if self.bindings[negative] == nil or self.bindings[positive] == nil then
			return origAxis(self, negative, positive) -- raises the unknown-action error
		end
		local d = digitalOf(self, positive) - digitalOf(self, negative)
		local a = 0
		for _, n in st.padList do
			local axes = st.axes[n]
			if axes then
				local v = analogOf(self, positive, n, axes) - analogOf(self, negative, n, axes)
				if math.abs(v) > math.abs(a) then
					a = v
				end
			end
		end
		if math.abs(a) > math.abs(d) then
			return a
		end
		return d
	end

	input.bind = function(self: any, action: string, list: { string })
		origBind(self, action, list)
		if not st.padsSent and st.game ~= nil and hasPadBinding(list) then
			st.padsSent = true
			st.game:send({ kind = "audio", line = "pads on" })
		end
	end

	-- A stick after the radial deadzone, each -1..1 (y positive = down). Pad n, or the most deflected.
	input.stick = function(self: any, side: string, n: number?): (number, number)
		local names = STICKS[side]
		if names == nil then
			error(`input:stick: side must be "left" or "right", got {tostring(side)}`, 2)
		end
		local xa, ya = names[1], names[2]
		local axes: { [string]: number }? = nil
		if n ~= nil then
			axes = st.axes[n]
		else
			local best = -1
			for _, p in st.padList do
				local a = st.axes[p]
				if a then
					local x, y = a[xa] or 0, a[ya] or 0
					local m = x * x + y * y
					if m > best then
						best = m
						axes = a
					end
				end
			end
		end
		if axes == nil then
			return 0, 0
		end
		return radial(self.deadzone, axes[xa] or 0, axes[ya] or 0)
	end

	-- The device of the last deliberate input: "keyboard" (the default), "pointer" or "pad".
	input.lastDevice = function(_self: any): string
		return st.device
	end

	return st
end

-- The connection event for a host message, or nil.
local function connectionEvent(msg: any): { [string]: any }?
	local kind = msg.kind
	if kind == "helper" then
		local line = msg.line
		if type(line) ~= "string" then
			return nil
		end
		local n, rest = string.match(line, "^pad (%d+) (.*)$")
		if n == nil or rest == nil then
			return nil
		end
		if rest == "disconnected" then
			return { type = "paddisconnected", pad = tonumber(n) }
		end
		local name = string.match(rest, "^connected (.*)$")
		if name ~= nil or rest == "connected" then
			return { type = "padconnected", pad = tonumber(n), name = name or "gamepad" }
		end
	elseif kind == "pad" and msg.button == nil and msg.axis == nil then
		local c, event = msg.connected, msg.event
		if c == true or event == "connected" then
			return { type = "padconnected", pad = msg.pad, name = msg.name }
		elseif c == false or event == "disconnected" then
			return { type = "paddisconnected", pad = msg.pad }
		end
	end
	return nil
end

registry.feature({
	name = "gamepad",
	order = 8,
	game = function(game: any): any
		local st = gamepad.attach(game.controls, game.config.gamepad)
		st.game = game
		game.pads = st.pads
		if anyPadBinding(game.config.actions) then
			st.padsSent = true
			game:send({ kind = "audio", line = "pads on" })
		end
		return st
	end,
	-- Connection lines become input events, so they apply at the next step (and replay with it).
	-- A helper that exits takes its controllers with it; a `ready` after an earlier `ready` or `exit` is
	-- a new helper process, which knows nothing until it gets `pads on` again (it then announces the
	-- controllers that are plugged in).
	receive = function(game: any, msg: any, st: any)
		local ev = connectionEvent(msg)
		if ev then
			game:input(ev)
			return
		end
		local line = msg.line
		if msg.kind ~= "helper" or type(line) ~= "string" then
			return
		end
		local exited = string.sub(line, 1, 5) == "exit "
		local ready = line == "ready" or string.sub(line, 1, 6) == "ready "
		if not exited and not ready then
			return
		end
		if exited or st.helperSeen then
			for _, n in st.padList do
				local info = st.pads[n]
				if info and info.connected then
					game:input({ type = "paddisconnected", pad = n })
				end
			end
		end
		if ready and st.helperSeen and st.padsSent then
			game:send({ kind = "audio", line = "pads on" })
		end
		st.helperSeen = true
	end,
	snapshot = function(_game: any, st: any): any
		local list = {}
		for _, n in st.padList do
			local info = st.pads[n]
			if info then
				table.insert(list, { pad = n, name = info.name, connected = info.connected })
			end
		end
		local synth = {}
		for src in st.synth do
			table.insert(synth, src)
		end
		table.sort(synth)
		return { lastDevice = st.device, pads = list, sticks = synth }
	end,
	-- After the kernel restored the input state (held sources and axes): pads, the stick buttons this
	-- feature holds and the last device; the per-pad axis view is rebuilt from the restored axes.
	restore = function(_game: any, data: any, st: any)
		table.clear(st.pads)
		table.clear(st.padList)
		table.clear(st.axes)
		table.clear(st.synth)
		st.device = "keyboard"
		if type(data) == "table" then
			local device = data.lastDevice
			if device == "keyboard" or device == "pointer" or device == "pad" then
				st.device = device
			end
			local pads: any = data.pads
			if type(pads) == "table" then
				for _, p in pads do
					local n = if type(p) == "table" then tonumber(p.pad) else nil
					if n ~= nil then
						st.pads[n] = {
							name = if type(p.name) == "string" then p.name else "gamepad",
							connected = p.connected == true,
						}
						track(st, n)
					end
				end
			end
			local sticks: any = data.sticks
			if type(sticks) == "table" then
				for _, src in sticks do
					if type(src) == "string" and st.input.down[src] then
						st.synth[src] = true
					end
				end
			end
		end
		for key, value in st.input.axes do
			local n, axis = string.match(key, "^pad(%d+):(.+)$")
			if n and axis and type(value) == "number" then
				axesOf(st, padNumber(n))[axis] = value
			end
		end
	end,
	-- The kernel cleared the input state; controllers stay connected (they still are), the rest resets.
	restart = function(_game: any, st: any)
		table.clear(st.axes)
		table.clear(st.synth)
		table.clear(st.padList)
		for n in st.pads do
			track(st, n)
		end
		st.device = "keyboard"
	end,
})

return gamepad
