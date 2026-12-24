--!nocheck
-- Runtime spike, host half. One heartbeat per block (tern.timer chain, drift-free), a helper
-- stand-in child (bin/helper.pl), an event queue in the model, and the host's own measurements:
-- virtual time (tern.now, the run's clock headless) and wall time (os.clock).
local OUT = tern.getenv("PLUNGE_RT_OUT") or (tern.plugin.dir .. "/../../../../out/spikes/runtime/logs")
local children = {}
local INITS = 0 -- init calls in this VM (a reload starts a new VM at 0)
local VM = string.format("%.3f", os.clock())

local CONFIGS = {
	clock = { driver = "update", relay = "none" },
	relay1 = { driver = "update", relay = "focus1" },
	relay2 = { driver = "update", relay = "focus2" },
	relaysc = { driver = "update", relay = "scroll" },
	everyrelay = { driver = "every", relay = "focus1" },
	fit = { driver = "none", relay = "none", fit = true },
}

local function wall(): number
	return os.clock() * 1000
end

local function push(a, v, cap)
	table.insert(a, v)
	if #a > (cap or 4096) then
		table.remove(a, 1)
	end
end

local function stats(a)
	if #a == 0 then
		return "n=0"
	end
	local s = table.clone(a)
	table.sort(s)
	local sum = 0
	for _, v in s do
		sum += v
	end
	local function pct(p)
		return s[math.max(1, math.ceil(#s * p))]
	end
	return string.format("n=%d mean=%.3f p50=%.3f p95=%.3f max=%.3f min=%.3f", #s, sum / #s, pct(0.5), pct(0.95), s[#s], s[1])
end

local function qpush(state, kind, v)
	state.qn += 1
	push(state.q, { n = state.qn, k = kind, v = v }, 64)
end

local function summary(state)
	return table.concat({
		string.format("host beats=%d P=%d span_v=%.1f span_w=%.1f late_skips=%d", state.seq - (state.seq0 or 0), state.P,
			state.t - state.t0, wall() - state.w0, state.skips),
		"beat_gap_v " .. stats(state.gap_v),
		"beat_gap_w " .. stats(state.gap_w),
		"beat_cost_w " .. stats(state.cost_beat),
		"model_cost_w " .. stats(state.cost_model),
		"seen_stale_v " .. stats(state.stale_v),
		"seen_stale_w " .. stats(state.stale_w),
		"snd_delay_v " .. stats(state.snd_v),
		"snd_delay_w " .. stats(state.snd_w),
		"snd_delay_beats " .. stats(state.snd_b),
		"helper_rtt_w " .. stats(state.rtt),
		string.format("snd_recv=%d acks=%d qn=%d qack=%d cols=%s rows=%s rs=%d busy=%s",
			state.snd_n, state.acks, state.qn, state.qack, tostring(state.cols), tostring(state.rows), state.rs,
			tostring(state.busy)),
		string.format("init#%d vm=%s pane=%s saved=%s", state.init, state.vm, tostring(state.pane), tostring(state.saved)),
		"bundle " .. tostring(state.bundle),
		"mounts " .. tostring(state.mounts) .. " (model seq at mount @ host seq when heard):" .. tostring(state.mountSeqs),
	}, "\n")
end

local function dump(state)
	state.sum = summary(state)
	pcall(tern.fs.write, OUT .. "/summary-" .. state.id .. ".txt", state.sum .. "\n")
end

local function startBeat(state, cx)
	state.running = true
	state.next = tern.now() + state.P
	local function beat()
		if state.dead or not state.running then
			return
		end
		local w = wall()
		local now = tern.now()
		if state.seq > 0 then
			push(state.gap_v, now - state.t)
			push(state.gap_w, w - state.tw)
		end
		state.seq += 1
		state.t = now
		state.tw = w
		state.beat_v[state.seq % 1024] = now
		state.beat_w[state.seq % 1024] = w
		cx:render()
		state.next += state.P
		if state.next < now then -- late by more than a period (busy host): skip, do not burst
			state.skips += 1
			state.next = now + state.P
		end
		state.timer = tern.timer(state.next - now, beat)
		push(state.cost_beat, wall() - w)
		if state.seq % 60 == 0 then
			dump(state)
		end
	end
	state.timer = tern.timer(state.P, beat)
end

local function stopBeat(state)
	state.running = false
	if state.timer then
		state.timer:cancel()
		state.timer = nil
	end
end

local function handleMsg(state, line)
	local kind, a, b = string.match(line, "^(%S+)%s*(%S*)%s*(%S*)")
	local now, w = tern.now(), wall()
	if kind == "snd" then
		-- a = sound id, b = beat seq whose update ran the step that played it
		local seq = tonumber(b)
		state.snd_n += 1
		if seq and state.beat_v[seq % 1024] then
			push(state.snd_v, now - state.beat_v[seq % 1024])
			push(state.snd_w, w - state.beat_w[seq % 1024])
			push(state.snd_b, state.seq - seq)
		end
		if state.helper then
			state.sent[a] = wall()
			state.helper:write("play " .. a .. " seq=" .. tostring(b) .. "\n")
		end
	elseif kind == "seen" then
		local seq = tonumber(a)
		if seq and state.beat_v[seq % 1024] then
			push(state.stale_v, now - state.beat_v[seq % 1024])
			push(state.stale_w, w - state.beat_w[seq % 1024])
		end
	elseif kind == "mounted" then
		state.mounts = (state.mounts or 0) + 1
		state.mountSeqs = (state.mountSeqs or "") .. " " .. a .. "@" .. state.seq
	elseif kind == "cnt" then
		state.bundle = a
	elseif kind == "ack" then
		local n = tonumber(a) or 0
		if n > state.qack then
			state.qack = n
			local keep = {}
			for _, e in state.q do
				if e.n > n then
					table.insert(keep, e)
				end
			end
			state.q = keep
		end
	elseif kind == "ctl" then
		if a == "stop" then
			stopBeat(state)
		elseif a == "start" then
			if not state.running then
				startBeat(state, state.cx)
			end
		elseif string.sub(a, 1, 1) == "p" then
			state.P = tonumber(string.sub(a, 2)) or state.P
			for _, k in { "gap_v", "gap_w", "cost_beat", "cost_model", "stale_v", "stale_w", "snd_v", "snd_w", "snd_b" } do
				state[k] = {}
			end
			state.seq0, state.t0, state.w0, state.skips = state.seq, tern.now(), wall(), 0
			stopBeat(state)
			startBeat(state, state.cx)
		elseif string.sub(a, 1, 4) == "busy" then
			local ms = tonumber(string.sub(a, 5)) or 100
			local t0 = wall()
			while wall() - t0 < ms do
			end
			state.busy = string.format("%.0fms@seq%d", wall() - t0, state.seq)
		elseif string.sub(a, 1, 5) == "burst" then
			state.helper:write("burst " .. string.sub(a, 6) .. "\n")
		end
	end
end

local function define(id, cfg)
	tern.block.define(id, {
		init = function(cx, _args, saved)
			INITS += 1
			local state = {
				init = INITS, vm = VM, pane = cx.pane, saved = saved ~= nil,
				id = id, cx = cx, cfg = cfg, P = 16, seq = 0, t = tern.now(), tw = wall(), t0 = tern.now(), w0 = wall(),
				skips = 0, running = false, dead = false,
				beat_v = {}, beat_w = {}, gap_v = {}, gap_w = {}, cost_beat = {}, cost_model = {},
				stale_v = {}, stale_w = {}, snd_v = {}, snd_w = {}, snd_b = {}, rtt = {}, sent = {},
				snd_n = 0, acks = 0, q = {}, qn = 0, qack = 0, rs = 0, cols = cx.cols, rows = cx.rows, sum = "",
			}
			local ok, err = pcall(function()
				local child = tern.process.spawn({ "perl", "bin/helper.pl", OUT .. "/helper-" .. id .. ".log" }, {
					stdout = function(line)
						if state.dead then
							return
						end
						local w = wall()
						local kind, v = string.match(line, "^(%S+)%s*(%S*)")
						if kind == "ack" then
							state.acks += 1
							if state.sent[v] then
								push(state.rtt, w - state.sent[v])
								state.sent[v] = nil
							end
							qpush(state, "ack", v)
						elseif kind == "ev" then
							qpush(state, "ev", v)
						end
						cx:render()
					end,
					exit = function(r)
						state.helper = nil
						if not state.dead then -- cx:render() after unmount raises "plugin pane instance was unmounted"
							qpush(state, "helper-exit", tostring(r.status))
							cx:render()
						end
					end,
				})
				state.helper = child
				table.insert(children, child)
			end)
			if not ok then
				state.sum = "spawn failed: " .. tostring(err)
			end
			if not cfg.fit then
				startBeat(state, cx)
			end
			return state
		end,

		model = function(state, _cx)
			local w = wall()
			local m = {
				cfg = state.cfg, t = state.t, seq = state.seq, P = state.P, qn = state.qn, q = state.q,
				cols = state.cols, rows = state.rows, rs = state.rs, sum = state.sum,
			}
			push(state.cost_model, wall() - w)
			return m
		end,

		event = function(state, ev, _cx)
			if ev.ev == "msg" then
				for line in string.gmatch(ev.value, "[^;]+") do
					handleMsg(state, line)
				end
				dump(state)
			end
		end,

		resize = function(state, cols, rows, _cx)
			state.cols, state.rows = cols, rows
			state.rs += 1
			dump(state)
		end,

		unmount = function(state, _cx)
			state.dead = true
			stopBeat(state)
			if state.helper then
				pcall(function()
					state.helper:kill()
				end)
			end
		end,
	})
end

for id, cfg in CONFIGS do
	define(id, cfg)
end

tern.on("unload", function()
	for _, c in children do
		pcall(function()
			c:kill()
		end)
	end
end)
