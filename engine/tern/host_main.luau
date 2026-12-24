--!strict
-- The host half (docs/engine/tern-adapter.md). tools/build.py writes it to the package as host.luau
-- with the line marked `plunge:blocks` replaced by the game's blocks (docs/engine/building.md).
--
-- Per open block: a drift-free heartbeat (`t = tern.now()` in the model every 16 ms, 250 ms while the
-- game reports paused) that clocks the UI bundle; the bundle's relayed messages (`audio` lines to the
-- helper, `save`/`load` through `tern.kv`); the helper process (`bin/plunge-helper`, when the package
-- ships it) whose stdout lines become queued messages; and a sequenced queue in the model (`q`, `qn`)
-- for everything event-like, trimmed by the bundle's acks. The model carries `boot`, this VM's id, so
-- the bundle notices a reload.

type Block = { id: string, kind: string }
type Entry = { n: number, m: string }
type Ack = { n: number, at: number }
type State = {
	kind: string,
	cx: any,
	dead: boolean,
	t: number, -- tern.now() of the latest beat
	hb: number, -- beats so far
	period: number,
	due: number, -- when the pending beat is due
	timer: any?,
	skipped: number, -- late beats skipped instead of bursting
	q: { Entry },
	qn: number,
	acks: { [string]: Ack },
	paused: boolean,
	helper: any?,
	helperStatus: string, -- "none", "starting", "ready <version>", "exited <status>", "failed"
	padsOn: boolean,
}

local BLOCKS: { Block } = { { id = "game", kind = "game" } } -- plunge:blocks

local PERIOD = 16 -- heartbeat while the game runs (ms)
local PAUSED_PERIOD = 250 -- while the game reports paused
local QUEUE_CAP = 256 -- queued messages kept for the bundle
local ACK_TTL = 5000 -- a client silent this long no longer holds the queue
local MAX_SAVE = 512 * 1024 -- bytes of encoded save data per slot (tern.kv rewrites its whole file per set)
local SAVE_PREFIX = "plunge.save."
local HELPER = "bin/plunge-helper"
local BOOT = string.format("%x-%x", math.floor(tern.now()), math.random(0, 0x7fffffff))

local children: { [any]: boolean } = {} -- running helpers, killed on unload

-- Shared with the UI bundle; tools/build.py ships engine/tern/codec.luau beside host.luau.
local codec = require("./codec")

-- The drift-free timer chain (engine/tern/heartbeat.luau `schedule`).
local function schedule(due: number, now: number, period: number): (number, number, boolean)
	local nextDue = due + period
	local skipped = false
	if nextDue < now then
		nextDue = now + period
		skipped = true
	end
	return nextDue, nextDue - now, skipped
end

local function render(state: State)
	if not state.dead then -- cx:render() after unmount raises
		state.cx:render()
	end
end

-- Queues a message for the bundle (delivered to game:receive in order).
local function push(state: State, msg: { [string]: any })
	state.qn += 1
	table.insert(state.q, { n = state.qn, m = codec.encode(msg) })
	while #state.q > QUEUE_CAP do
		table.remove(state.q, 1)
	end
end

local function startBeat(state: State)
	local old = state.timer
	if old then
		old:cancel()
	end
	local function beat()
		if state.dead then
			return
		end
		local now = tern.now()
		state.t = now
		state.hb += 1
		state.cx:render()
		local due, delay, skipped = schedule(state.due, now, state.period)
		state.due = due
		if skipped then
			state.skipped += 1
		end
		state.timer = tern.timer(delay, beat)
	end
	state.due = tern.now() + state.period
	state.timer = tern.timer(state.period, beat)
end

local function stopBeat(state: State)
	local old = state.timer
	state.timer = nil
	if old then
		old:cancel()
	end
end

local function setPaused(state: State, paused: boolean)
	if paused == state.paused then
		return
	end
	state.paused = paused
	state.period = if paused then PAUSED_PERIOD else PERIOD
	if not state.dead then
		startBeat(state)
	end
end

local function writeHelper(state: State, line: string)
	local helper = state.helper
	if helper == nil then
		return
	end
	local clean = string.gsub(line, "[\r\n]", " ")
	local ok, err = pcall(function()
		helper:write(clean .. "\n")
	end)
	if not ok then
		tern.log.warn("plunge: helper write failed", err)
	end
end

-- A helper stdout line -> a message for the game.
local function helperMessage(line: string): { [string]: any }
	local pad, rest = string.match(line, "^pad (%d+) (.*)$")
	if pad and rest then
		local button, down = string.match(rest, "^button (%S+) (%S+)$")
		if button then
			return { kind = "pad", pad = tonumber(pad), button = button, down = down == "1" }
		end
		local axis, value = string.match(rest, "^axis (%S+) (%S+)$")
		if axis then
			return { kind = "pad", pad = tonumber(pad), axis = axis, value = tonumber(value) or 0 }
		end
	end
	return { kind = "helper", line = line }
end

local function spawnHelper(state: State)
	local path = tern.plugin.dir .. "/" .. HELPER
	if not tern.fs.exists(path) then
		state.helperStatus = "none"
		return
	end
	state.helperStatus = "starting"
	local child: any = nil
	local ok, err = pcall(function()
		child = tern.process.spawn({ path }, {
			cwd = tern.plugin.dir,
			stdout = function(line: string)
				if state.dead then
					return
				end
				local version = string.match(line, "^ready%s*(.*)$")
				if version then
					state.helperStatus = "ready " .. version
				end
				push(state, helperMessage(line))
				render(state)
			end,
			stderr = function(line: string)
				tern.log.debug("plunge-helper", line)
			end,
			exit = function(r: any)
				if child ~= nil then
					children[child] = nil
				end
				state.helper = nil
				state.padsOn = false
				state.helperStatus = "exited " .. tostring(r.status)
				if not state.dead then
					push(state, { kind = "helper", line = "exit " .. tostring(r.status) })
					render(state)
				end
			end,
		})
	end)
	if not ok or child == nil then
		state.helperStatus = "failed"
		tern.log.warn("plunge: could not start the helper", err)
		return
	end
	state.helper = child
	children[child] = true
end

local function stopHelper(state: State)
	local helper = state.helper
	state.helper = nil
	if helper ~= nil then
		children[helper] = nil
		pcall(function()
			helper:close_stdin()
		end)
		pcall(function()
			helper:kill()
		end)
	end
end

local function saveSlot(state: State, slot: string, data: any)
	local key = SAVE_PREFIX .. slot
	local ok, err = pcall(function()
		if data == nil then
			tern.kv.set(key, nil)
			return
		end
		local text = codec.encode(data)
		if #text > MAX_SAVE then
			error(`save data for slot {slot} is {#text} bytes, more than {MAX_SAVE}`, 0)
		end
		tern.kv.set(key, text)
	end)
	if not ok then
		tern.log.warn("plunge: save failed", err)
		push(state, { kind = "error", what = "save", slot = slot, text = tostring(err) })
	end
end

local function loadSlot(state: State, slot: string)
	local ok, data = pcall(function(): any
		local text = tern.kv.get(SAVE_PREFIX .. slot)
		if type(text) ~= "string" then
			return nil
		end
		return codec.decode(text)
	end)
	if not ok then
		tern.log.warn("plunge: load failed", data)
		push(state, { kind = "error", what = "load", slot = slot, text = tostring(data) })
		data = nil
	end
	push(state, { kind = "loaded", slot = slot, data = data })
end

local function handle(state: State, msg: any)
	if type(msg) ~= "table" then
		return
	end
	local kind = msg.kind
	if kind == "audio" then
		if type(msg.line) == "string" then
			writeHelper(state, msg.line)
		end
	elseif kind == "save" then
		if type(msg.slot) == "string" and msg.slot ~= "" then
			saveSlot(state, msg.slot, msg.data)
		end
	elseif kind == "load" then
		if type(msg.slot) == "string" and msg.slot ~= "" then
			loadSlot(state, msg.slot)
		end
	elseif kind == "log" then
		tern.log.info("plunge", msg.text or msg.line)
	end
end

-- The bundle consumed the queue up to `n`: trim it to the lowest cursor of the clients still acking.
local function ack(state: State, client: string, n: number)
	local now = tern.now()
	local mine = state.acks[client]
	if mine == nil then
		state.acks[client] = { n = n, at = now }
	else
		mine.n = math.max(mine.n, n)
		mine.at = now
	end
	local low = math.huge
	for id, a in state.acks do
		if now - a.at > ACK_TTL then
			state.acks[id] = nil
		elseif a.n < low then
			low = a.n
		end
	end
	local q = state.q
	local drop = 0
	while drop < #q and q[drop + 1].n <= low do
		drop += 1
	end
	if drop > 0 then
		table.move(q, drop + 1, #q + drop, 1)
	end
end

for _, block in BLOCKS do
	local kind = block.kind
	tern.block.define(block.id, {
		init = function(cx: any, _args: { string }, _saved: any): State
			local state: State = {
				kind = kind,
				cx = cx,
				dead = false,
				t = tern.now(),
				hb = 0,
				period = PERIOD,
				due = 0,
				timer = nil,
				skipped = 0,
				q = {},
				qn = 0,
				acks = {},
				paused = false,
				helper = nil,
				helperStatus = "none",
				padsOn = false,
			}
			startBeat(state)
			spawnHelper(state)
			return state
		end,
		model = function(state: State, _cx: any): { [string]: any }
			return {
				kind = state.kind,
				t = state.t,
				hb = state.hb,
				boot = BOOT,
				q = state.q,
				qn = state.qn,
				helper = state.helperStatus,
			}
		end,
		event = function(state: State, ev: any, _cx: any)
			if ev.ev ~= "msg" or type(ev.value) ~= "string" then
				return
			end
			local ok, payload = pcall(codec.decode, ev.value)
			if not ok or type(payload) ~= "table" then
				tern.log.warn("plunge: bad message from the bundle", payload)
				return
			end
			local qn = state.qn
			if payload.b == BOOT and type(payload.a) == "number" then
				ack(state, tostring(ev.client or 0), payload.a)
			end
			if payload.p ~= nil then
				setPaused(state, payload.p == true)
			end
			if payload.pads == true and not state.padsOn and state.helper ~= nil then
				state.padsOn = true
				writeHelper(state, "pads on")
			end
			if type(payload.m) == "table" then
				for _, msg in payload.m do
					handle(state, msg)
				end
			end
			if state.qn ~= qn then
				render(state)
			end
		end,
		unmount = function(state: State, _cx: any)
			state.dead = true
			stopBeat(state)
			stopHelper(state)
		end,
	})
end

tern.on("unload", function()
	for child in children do
		pcall(function()
			child:close_stdin()
		end)
		pcall(function()
			child:kill()
		end)
	end
	table.clear(children)
end)
