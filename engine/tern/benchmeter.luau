--!strict
-- Bench instrumentation for the UI adapter (docs/engine/tern-adapter.md, "Bench"). The adapter creates a
-- meter only when the game config has `bench = true`, so other games pay nothing. It counts callbacks,
-- beats, simulated vs host time, relays and keys, takes the host half's measurements from `model.bench`,
-- and mirrors everything into `.bench-status` elements: their texts, joined, are `key=value` pairs (read
-- with `tern ctl tree .bench-status`; each text stays within CHUNK chars because `tree` truncates a node's
-- text at about 200), and each value is also a `data-<key>` attribute of the first one (for `expect-node`).
-- Clickable controls in `.bench-bar` stand for the bench game's keys.

export type UI = {
	el: (key: string, parent: string, tag: string) -> (),
	text: (key: string, value: string) -> (),
	attr: (key: string, name: string, value: string) -> (),
	classes: (key: string, classes: string) -> (),
	bind: (key: string, event: string) -> (),
}

export type Meter = {
	every: number, -- watchdog calls
	upd: number, -- update calls
	beats: number, -- new heartbeat times seen
	gaps: number, -- heartbeats merged away (hb jumped by more than one)
	dts: { number }, -- ring of consecutive t deltas
	dtn: number,
	sim: number, -- ms handed to game:advance
	t0: number?, -- host time at the reset
	tLast: number?,
	hbLast: number?,
	tick0: number,
	req0: number,
	fired0: number,
	kdx: number, -- keydown / keyup of "x"
	kux: number,
	firstHb: number?, -- heartbeat at which the outbox got its first message since the last send
	host: { [string]: any }, -- the host half's model.bench
	nextPublish: number,
	lastEcho: number?, -- host time of the last timestamp echo
	resetPending: boolean,
	shown: { [string]: string },
	texts: { string }, -- text shown per status element
}

local M = {}

M.STATUS = "bench-status" -- the first status element (it carries the data attributes); then bench-status-2, …
M.PANEL = "bench-panel"
M.CHUNK = 150 -- most chars of status text per element
M.BAR = "bench-bar"
M.PUBLISH_MS = 250 -- host ms between status updates
M.ECHO_MS = 100 -- host ms between timestamp echoes (a relay carrying only `bs`, so idle windows have staleness samples)
local RING = 4096
local STEP_MS = 1000 / 60

-- Controls: element key suffix, game key, label.
M.CONTROLS = {
	{ "1", "idle" },
	{ "2", "2000 sprites" },
	{ "3", "busy 300" },
	{ "4", "sound" },
	{ "5", "P16" },
	{ "6", "P8" },
	{ "r", "reset" },
}

function M.new(): Meter
	return {
		every = 0,
		upd = 0,
		beats = 0,
		gaps = 0,
		dts = {},
		dtn = 0,
		sim = 0,
		t0 = nil,
		tLast = nil,
		hbLast = nil,
		tick0 = 0,
		req0 = 0,
		fired0 = 0,
		kdx = 0,
		kux = 0,
		firstHb = nil,
		host = {},
		nextPublish = -math.huge,
		lastEcho = nil,
		resetPending = true,
		shown = {},
		texts = {},
	}
end

-- Zeroes the counters; host-time based ones restart at the next beat.
function M.reset(m: Meter, tick: number, requested: number, fired: number)
	m.every, m.upd, m.beats, m.gaps = 0, 0, 0, 0
	table.clear(m.dts)
	m.dtn = 0
	m.sim = 0
	m.t0 = m.tLast
	m.tick0 = tick
	m.req0, m.fired0 = requested, fired
	m.kdx, m.kux = 0, 0
	m.nextPublish = -math.huge
	m.resetPending = false
end

-- An `update` call with the host model.
function M.update(m: Meter, model: { [string]: any })
	m.upd += 1
	local t = model.t
	if type(t) == "number" and t ~= m.tLast then
		m.beats += 1
		local last = m.tLast
		if last ~= nil and t > last then
			m.dts[(m.dtn % RING) + 1] = t - last
			m.dtn += 1
		end
		m.tLast = t
		if m.t0 == nil then
			m.t0 = t
		end
	end
	local hb = model.hb
	if type(hb) == "number" then
		local hbLast = m.hbLast
		if hbLast ~= nil and hb > hbLast + 1 then
			m.gaps += hb - hbLast - 1
		end
		m.hbLast = hb
	end
	if type(model.bench) == "table" then
		m.host = model.bench
	end
end

-- True when a timestamp echo is due (every ECHO_MS of host time; at once after the host's clock went
-- back, as after a host reload): the adapter then relays even with nothing queued, and the payload's
-- `bs` gives the host a staleness sample.
function M.echo(m: Meter): boolean
	local t = m.tLast
	if t == nil then
		return false
	end
	local last = m.lastEcho
	if last ~= nil and t >= last and t - last < M.ECHO_MS then
		return false
	end
	m.lastEcho = t
	return true
end

-- A message entered the outbox.
function M.queued(m: Meter)
	if m.firstHb == nil then
		m.firstHb = m.hbLast
	end
end

-- Adds the bench fields to a relay payload: `bh` the heartbeat whose callback queued the first message
-- of this batch (host: relay delay), `bs` the latest heartbeat seen (host: staleness of `t`).
function M.payload(m: Meter, buf: { [string]: any })
	buf.bench = true
	buf.bh = m.firstHb
	buf.bs = m.hbLast
	m.firstHb = nil
end

-- A key event the adapter gave the game.
function M.key(m: Meter, kind: string, key: string)
	if key == "x" or key == "X" then
		if kind == "keydown" then
			m.kdx += 1
		else
			m.kux += 1
		end
	end
end

-- The game key a bench control stands for, or nil.
function M.clicked(key: string): string?
	local suffix = string.match(key, "^bench%-k%-(.+)$")
	if suffix == nil then
		return nil
	end
	for _, c in M.CONTROLS do
		if c[1] == suffix then
			return suffix
		end
	end
	return nil
end

local function fmt(v: number): string
	if v == math.floor(v) and math.abs(v) < 1e15 then
		return string.format("%d", v)
	end
	return string.format("%.1f", v)
end

-- "p50/p95/max" of the first n values of a list.
function M.stats(list: { number }, n: number): string
	if n == 0 then
		return "-"
	end
	local s = table.create(n, 0)
	for i = 1, n do
		s[i] = list[i]
	end
	table.sort(s)
	local function pct(p: number): number
		return s[math.max(1, math.ceil(n * p))]
	end
	return `{fmt(pct(0.5))}/{fmt(pct(0.95))}/{fmt(s[n])}`
end

-- The status as ordered key/value pairs.
function M.values(m: Meter, tick: number, requested: number, fired: number, fit: string, fitn: number): { { string } }
	local hostMs = if m.t0 ~= nil and m.tLast ~= nil then (m.tLast :: number) - (m.t0 :: number) else 0
	local h = m.host
	local function hv(k: string): string
		local v = h[k]
		if v == nil then
			return "-"
		end
		return if type(v) == "number" then fmt(v) else tostring(v)
	end
	return {
		{ "tick", fmt(tick) },
		{ "every", fmt(m.every) },
		{ "upd", fmt(m.upd) },
		{ "beats", fmt(m.beats) },
		{ "gaps", fmt(m.gaps) },
		{ "dt", M.stats(m.dts, math.min(m.dtn, RING)) },
		{ "sim", fmt(m.sim) },
		{ "host", fmt(hostMs) },
		{ "simhost", if hostMs > 0 then string.format("%.3f", m.sim / hostMs) else "-" },
		{ "count", fmt(m.every * STEP_MS) },
		{ "steps", fmt(tick - m.tick0) },
		{ "relay-req", fmt(requested - m.req0) },
		{ "relay-fired", fmt(fired - m.fired0) },
		{ "relay-ms", hv("relay") },
		{ "relay-beats", hv("relayBeats") },
		{ "stale-ms", hv("stale") },
		{ "stale-n", hv("staleN") },
		{ "rtt-ms", hv("rtt") },
		{ "hbeats", hv("beats") },
		{ "period", hv("period") },
		{ "skips", hv("skipped") },
		{ "busy", hv("busy") },
		{ "kdx", fmt(m.kdx) },
		{ "kux", fmt(m.kux) },
		{ "fit", fit },
		{ "fitn", fmt(fitn) },
	}
end

local function statusKey(i: number): string
	return if i == 1 then M.STATUS else M.STATUS .. "-" .. i
end

-- Creates the status panel and the controls under `parent`.
function M.mount(m: Meter, ui: UI, parent: string)
	ui.el(M.PANEL, parent, "div")
	ui.classes(M.PANEL, "bench-panel")
	ui.el(M.STATUS, M.PANEL, "div")
	ui.classes(M.STATUS, "bench-status")
	table.clear(m.texts)
	m.texts[1] = ""
	ui.el(M.BAR, parent, "div")
	ui.classes(M.BAR, "bench-bar")
	for _, c in M.CONTROLS do
		local key = "bench-k-" .. c[1]
		ui.el(key, M.BAR, "div")
		ui.classes(key, "bench-btn")
		ui.text(key, c[1] .. " " .. c[2])
		ui.bind(key, "click")
	end
end

-- Mirrors the status when due (every PUBLISH_MS of host time) or when `force`.
function M.publish(m: Meter, ui: UI, force: boolean, tick: number, requested: number, fired: number, fit: string, fitn: number)
	local t = m.tLast or 0
	if not force and t < m.nextPublish then
		return
	end
	m.nextPublish = t + M.PUBLISH_MS
	local lines: { string } = {}
	local line = ""
	for _, kv in M.values(m, tick, requested, fired, fit, fitn) do
		local k, v = kv[1], kv[2]
		local pair = k .. "=" .. v
		if #line == 0 then
			line = pair
		elseif #line + 1 + #pair > M.CHUNK then
			table.insert(lines, line)
			line = pair
		else
			line ..= " " .. pair
		end
		if m.shown[k] ~= v then
			m.shown[k] = v
			ui.attr(M.STATUS, "data-" .. k, v)
		end
	end
	table.insert(lines, line)
	local texts = m.texts
	for i = 1, math.max(#lines, #texts) do
		local text = lines[i] or ""
		local key = statusKey(i)
		if texts[i] == nil then
			ui.el(key, M.PANEL, "div")
			ui.classes(key, "bench-status")
			texts[i] = ""
		end
		if texts[i] ~= text then
			texts[i] = text
			ui.text(key, text)
		end
	end
end

return M
