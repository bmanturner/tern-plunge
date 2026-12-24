--!nocheck
-- Host half: one long-lived echo child per block, a 60 Hz ticker on demand, one afplay on demand.
-- Times its own legs with os.clock (the bundle has no clock).
local OUT = "/tmp/tern-engine-spike/bridge/out/"
local children = {}
local init_calls = {} -- pane ids, one per init call (lifecycle probe)

local function clk(): number
	return os.clock()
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
	local p95 = s[math.max(1, math.ceil(#s * 0.95))]
	local p50 = s[math.max(1, math.ceil(#s * 0.5))]
	return string.format("n=%d mean=%.3f p50=%.3f p95=%.3f max=%.3f min=%.3f", #s, sum / #s, p50, p95, s[#s], s[1])
end

tern.block.define("bridge", {
	init = function(cx, _args, _saved)
		table.insert(init_calls, tostring(cx.pane))
		local state = {
			echo = "", echoes = 0, tick = 0, ticks = 0, tick_done = false,
			play_pid = nil, play_spawn_ms = nil, play_exit = nil, play_event_to_spawned_ms = nil, err = nil,
			echo_pid = nil, host_os = tern.runtime and tern.runtime.os or "?",
			-- leg timings (ms, host os.clock)
			leg_child = {}, -- event write -> child's stdout line callback
			leg_ui = {}, -- stdout callback (render) -> next ping event from the bundle
			tick_gaps = {}, -- between ticker stdout callbacks
			t_write = nil, t_out = nil, clk0 = clk(), clk_first = nil, clk_last = nil,
			tern_now0 = tern.now(),
		}
		local ok, err = pcall(function()
			local child = tern.process.spawn({ "perl", "bin/echo.pl", OUT }, {
				stdout = function(line)
					local t = clk()
					if state.t_write then
						table.insert(state.leg_child, (t - state.t_write) * 1000)
						state.t_write = nil
					end
					state.t_out = t
					state.clk_last = t
					state.echo = line
					state.echoes += 1
					cx:render()
				end,
				stderr = function(line)
					state.err = "echo stderr: " .. line
					cx:render()
				end,
				exit = function(r)
					state.err = "echo exited " .. tostring(r.status)
					cx:render()
				end,
			})
			state.echo_pid = child.pid
			state.child = child
			table.insert(children, child)
		end)
		if not ok then
			state.err = "spawn failed: " .. tostring(err)
		end
		-- Packaging probe: can a package-relative executable be started directly?
		local probe = { "dir=" .. tostring(tern.plugin.dir) }
		for _, prog in { "bin/tick.pl", tern.plugin.dir .. "/bin/tick.pl" } do
			local okp, errp = pcall(tern.process.run, { prog, "1000", "0.001" }, nil, function(r)
				table.insert(probe, prog .. " exit=" .. r.status .. " out=" .. string.sub(r.stdout, 1, 8))
				cx:render()
			end)
			if not okp then
				table.insert(probe, prog .. " raised " .. tostring(errp))
			end
		end
		state.probe = probe
		return state
	end,

	model = function(state, _cx)
		return {
			echo = state.echo, echoes = state.echoes, echo_pid = state.echo_pid,
			tick = state.tick, ticks = state.ticks, tick_done = state.tick_done,
			play_pid = state.play_pid, play_spawn_ms = state.play_spawn_ms, play_exit = state.play_exit,
			err = state.err, host_os = state.host_os, probe = "inits[" .. table.concat(init_calls, ",") .. "] " .. table.concat(state.probe, " ; "),
			leg_child = stats(state.leg_child), leg_ui = stats(state.leg_ui), tick_gaps = stats(state.tick_gaps),
			clk_span_ms = if state.clk_first and state.clk_last then (state.clk_last - state.clk_first) * 1000 else nil,
			tern_now_span = tern.now() - state.tern_now0,
		}
	end,

	event = function(state, ev, cx)
		local t = clk()
		if ev.ev == "ping" then
			if state.t_out then
				table.insert(state.leg_ui, (t - state.t_out) * 1000)
			end
			state.clk_first = state.clk_first or t
			state.t_write = t
			state.child:write(ev.value .. "\n")
		elseif ev.ev == "tickseen" then
			state.child:write("S " .. ev.value .. "\n")
		elseif ev.ev == "tick" then
			local last = nil
			local child = tern.process.spawn({ "perl", "bin/tick.pl", string.match(ev.value, "^(%S+)"), string.match(ev.value, "(%S+)$") }, {
				stdout = function(line)
					local tt = clk()
					if last then
						table.insert(state.tick_gaps, (tt - last) * 1000)
					end
					last = tt
					state.child:write(line .. "\n")
					state.tick = tonumber(string.match(line, "^T (%d+)")) or -1
					state.ticks += 1
					cx:render()
				end,
				exit = function(_r)
					state.tick_done = true
					cx:render()
				end,
			})
			table.insert(children, child)
		elseif ev.ev == "sleeper" then
			-- lifecycle probe: a child that ignores stdin EOF
			local c = tern.process.spawn({ "perl", "-e", "sleep 20", "bridgespike-sleeper" }, {})
			table.insert(children, c)
			state.err = "sleeper pid " .. c.pid
		elseif ev.ev == "play" then
			state.child:write("PLAYEV\n")
			local child = tern.process.spawn({ "afplay", "-v", "0.05", "/System/Library/Sounds/Tink.aiff" }, {
				exit = function(r)
					state.play_exit = r.status
					cx:render()
				end,
			})
			state.play_spawn_ms = (clk() - t) * 1000
			state.play_pid = child.pid
			-- tell the echo child too, so its wall clock stamps the moment the host acted
			state.child:write("PLAYED " .. tostring(child.pid) .. "\n")
		end
	end,
})

tern.on("unload", function()
	for _, c in children do
		pcall(function()
			c:kill()
		end)
	end
end)
