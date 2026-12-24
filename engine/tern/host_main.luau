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
	padsOn: boolean, -- `pads on` was forwarded to the running helper
	basePeriod: number, -- heartbeat period while running (the bench changes it)
	snap: string?, -- the game's latest snapshot (codec string), kept across reloads by `save`
	snapId: number, -- numbers the snapshot offered after a reload
	offer: boolean, -- the model carries `snap` until the bundle answers with `rs`
	bench: Bench?, -- measurements, once the bundle reports a bench game
}
-- Bench measurements (docs/engine/tern-adapter.md, "Bench"): heartbeat times by number, and samples.
type Bench = {
	ringHb: { number },
	ringT: { number },
	samples: { [string]: { number } },
	counts: { [string]: number },
	stats: { [string]: string }, -- cached "p50/p95/max" per sample name
	sent: { [string]: number }, -- ping id -> tern.now() when written to the helper
	hb0: number,
	skipped0: number,
	busy: string,
}

local BLOCKS: { Block } = { { id = "game", kind = "game" } } -- plunge:blocks
local HELPER_ARGS: { string } = {} -- plunge:helper

local PERIOD = 16 -- heartbeat while the game runs (ms)
local PAUSED_PERIOD = 250 -- while the game reports paused
local QUEUE_CAP = 256 -- queued messages kept for the bundle
local ACK_TTL = 5000 -- a client silent this long no longer holds the queue
local MAX_SAVE = 512 * 1024 -- bytes of encoded save data per slot (tern.kv rewrites its whole file per set)
local SAVE_PREFIX = "plunge.save."
local HELPER = "bin/plunge-helper"
local BENCH_RING = 1024 -- heartbeat times kept
local BENCH_SAMPLES = 2048 -- samples kept per measurement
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

local function newBench(state: State): Bench
	local samples: { [string]: { number } } = {}
	for _, name in { "relay", "relayBeats", "stale", "rtt" } do
		samples[name] = {}
	end
	return {
		ringHb = {},
		ringT = {},
		samples = samples,
		counts = {},
		stats = {},
		sent = {},
		hb0 = state.hb,
		skipped0 = state.skipped,
		busy = "-",
	}
end

local function benchSample(b: Bench, name: string, v: number)
	local n = b.counts[name] or 0
	b.samples[name][(n % BENCH_SAMPLES) + 1] = v
	b.counts[name] = n + 1
	b.stats[name] = nil
end

local function benchStats(b: Bench, name: string): string
	local cached = b.stats[name]
	if cached then
		return cached
	end
	local n = math.min(b.counts[name] or 0, BENCH_SAMPLES)
	local text = "-"
	if n > 0 then
		local s = table.clone(b.samples[name])
		table.sort(s)
		local function pct(p: number): number
			return s[math.max(1, math.ceil(n * p))]
		end
		text = string.format("%.2f/%.2f/%.2f", pct(0.5), pct(0.95), s[n])
	end
	b.stats[name] = text
	return text
end

-- Host time of heartbeat `hb`, if still in the ring.
local function beatTime(b: Bench, hb: any): number?
	if type(hb) ~= "number" then
		return nil
	end
	local i = (hb % BENCH_RING) + 1
	if b.ringHb[i] == hb then
		return b.ringT[i]
	end
	return nil
end

-- The bench measurements fed back in the model (`model.bench`); times are tern.now() ms.
local function benchModel(state: State, b: Bench): { [string]: any }
	return {
		relay = benchStats(b, "relay"), -- heartbeat whose update queued a message -> host event
		relayBeats = benchStats(b, "relayBeats"), -- the same in heartbeats
		stale = benchStats(b, "stale"), -- latest heartbeat the bundle saw -> host event
		staleN = b.counts.stale or 0, -- staleness samples taken since the reset
		rtt = benchStats(b, "rtt"), -- helper `ping` write -> `pong`
		beats = state.hb - b.hb0,
		period = state.period,
		skipped = state.skipped - b.skipped0,
		busy = b.busy,
	}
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
		local b = state.bench
		if b then
			local i = (state.hb % BENCH_RING) + 1
			b.ringHb[i] = state.hb
			b.ringT[i] = now
		end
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
	state.period = if paused then PAUSED_PERIOD else state.basePeriod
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
		local argv = { path }
		for _, a in HELPER_ARGS do
			table.insert(argv, a)
		end
		child = tern.process.spawn(argv, {
			cwd = tern.plugin.dir,
			stdout = function(line: string)
				if state.dead then
					return
				end
				local b = state.bench
				if b then -- bench: `pong <n>` answers a timed `ping <n>`; not queued
					local id = string.match(line, "^pong (%S+)$")
					if id then
						local sent = b.sent[id]
						if sent then
							b.sent[id] = nil
							benchSample(b, "rtt", tern.now() - sent)
						end
						return
					end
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
		local line = msg.line
		if type(line) ~= "string" or state.helper == nil then
			return
		end
		if line == "pads on" then -- each one restarts controller reporting: forward the first only
			if state.padsOn then
				return
			end
			state.padsOn = true
		elseif line == "pads off" then
			state.padsOn = false
		end
		local b = state.bench
		if b then
			local id = string.match(line, "^ping (%S+)$")
			if id then
				b.sent[id] = tern.now()
			end
		end
		writeHelper(state, line)
	elseif kind == "bench" then
		local b = state.bench
		if b == nil then
			return
		end
		if msg.op == "reset" then
			state.bench = newBench(state)
		elseif msg.op == "period" and type(msg.ms) == "number" then
			state.basePeriod = math.clamp(msg.ms, 4, 1000)
			if not state.paused then
				state.period = state.basePeriod
				startBeat(state)
			end
		elseif msg.op == "busy" and type(msg.ms) == "number" then -- spin the host's thread (wall time)
			local ms = math.clamp(msg.ms, 0, 1500)
			local t0 = os.clock()
			while (os.clock() - t0) * 1000 < ms do
			end
			b.busy = string.format("%.0fms@hb%d", (os.clock() - t0) * 1000, state.hb)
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
		init = function(cx: any, _args: { string }, saved: any): State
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
				basePeriod = PERIOD,
				bench = nil,
				snap = nil,
				snapId = 0,
				offer = false,
			}
			if type(saved) == "table" and type(saved.snap) == "string" then -- a reload: offer the game back
				state.snap = saved.snap
				state.snapId = 1
				state.offer = true
			end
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
				bench = if state.bench then benchModel(state, state.bench) else nil,
				snap = if state.offer then state.snap else nil,
				snapId = if state.offer then state.snapId else nil,
			}
		end,
		save = function(state: State): any
			if state.snap == nil then
				return nil
			end
			return { snap = state.snap }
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
			if payload.bench == true and state.bench == nil then
				state.bench = newBench(state)
			end
			local b = state.bench
			if b then
				local now = tern.now()
				local queued = beatTime(b, payload.bh)
				if queued and payload.m ~= nil then
					benchSample(b, "relay", now - queued)
					benchSample(b, "relayBeats", state.hb - payload.bh)
				end
				local seen = beatTime(b, payload.bs)
				if seen then
					benchSample(b, "stale", now - seen)
				end
			end
			if payload.b == BOOT and type(payload.a) == "number" then
				ack(state, tostring(ev.client or 0), payload.a)
			end
			if payload.rs ~= nil and payload.rs == state.snapId then
				state.offer = false
			end
			if type(payload.s) == "string" then -- a newer snapshot: persist it now (a reload may come any time)
				state.snap = payload.s
				pcall(function()
					state.cx:save()
				end)
			end
			if payload.p ~= nil then
				setPaused(state, payload.p == true)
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
