--!nocheck
-- UI bundle. The bundle VM has no clock (os.clock is absent), so timing is done by the host
-- (os.clock) and by the echo child (wall clock, out/echo.log). The bundle drives the loop:
-- each echoed ping that reaches `update` sends the next one with ui.send.
local N = 200

local S = {
	mode = "idle", seq = 0, got = 0, lastEcho = nil, sendErr = nil,
	lastTick = 0, tickUpdates = 0, tickSkipped = 0, tickDone = false,
	playSent = false, playSeen = false, updates = 0, clickEv = "",
}

local function show(ui, model)
	local lines = {
		"bundle: os=" .. type(os) .. " os.clock=" .. type(os and os.clock) .. " mode=" .. S.mode
			.. " updates=" .. S.updates .. " echoes_seen=" .. S.got .. " strategy=" .. tostring(S.strategy),
		"sendErr=" .. string.sub(string.gsub(tostring(S.sendErr), "\n", " | "), 1, 160),
		"bundle: tick updates=" .. S.tickUpdates .. " lastTick=" .. S.lastTick .. " skipped=" .. S.tickSkipped,
		"bundle: click ev " .. S.clickEv,
	}
	if model then
		table.insert(lines, "host: echoes=" .. tostring(model.echoes) .. " echo_pid=" .. tostring(model.echo_pid)
			.. " os=" .. tostring(model.host_os) .. " err=" .. tostring(model.err))
		table.insert(lines, "host probe " .. tostring(model.probe))
		table.insert(lines, "host leg_child_ms " .. tostring(model.leg_child))
		table.insert(lines, "host leg_ui_ms " .. tostring(model.leg_ui))
		table.insert(lines, "host clk_span_ms=" .. tostring(model.clk_span_ms) .. " tern_now_span=" .. tostring(model.tern_now_span))
		table.insert(lines, "host ticks=" .. tostring(model.ticks) .. " tick_gaps_ms " .. tostring(model.tick_gaps))
		table.insert(lines, "host play_pid=" .. tostring(model.play_pid) .. " play_spawn_ms=" .. tostring(model.play_spawn_ms)
			.. " play_exit=" .. tostring(model.play_exit))
	end
	ui.text("status", table.concat(lines, "\n"))
end

local function sendPing(ui)
	S.seq += 1
	ui.send("go", "ping", tostring(S.seq))
end

local function fail(err)
	S.sendErr = tostring(err)
	S.mode = "stalled"
end

-- Ask for the next ping from outside an event handler, by the chosen strategy.
local function drive(ui)
	if S.strategy == "update" then
		local ok, err = pcall(sendPing, ui)
		if not ok then fail(err) end
	elseif S.strategy == "after" then
		local ok, err = pcall(ui.after, 0, function(u)
			local ok2, err2 = pcall(sendPing, u)
			if not ok2 then fail(err2) end
		end)
		if not ok then fail(err) end
	elseif S.strategy == "focus" then
		S.focusA = not S.focusA
		local ok, err = pcall(ui.focus, if S.focusA then "fa" else "fb")
		if not ok then fail(err) end
	end
end

local function button(ui, key, label, class)
	ui.el(key, "", "button")
	ui.classes(key, class)
	ui.text(key, label)
	ui.bind(key, "click")
end

local last = nil
local flags = {}
local function flag(ui, name)
	flags[name] = true
	local c = "flag"
	for k in flags do
		c ..= " " .. k
	end
	ui.classes("flag", c)
end

return {
	mount = function(ui, model)
		button(ui, "go", "RTT x200 (send in update)", "go-btn")
		button(ui, "goafter", "RTT x200 (ui.after 0)", "goafter-btn")
		button(ui, "gofocus", "RTT x200 (focus event)", "gofocus-btn")
		button(ui, "gosoak", "ping loop until ticks end (keeps headless loop awake)", "gosoak-btn")
		button(ui, "fa", "focus A", "fa")
		button(ui, "fb", "focus B", "fb")
		ui.bind("fa", "focus")
		ui.bind("fb", "focus")
		button(ui, "tick", "60 Hz (report each via focus)", "tick-btn")
		button(ui, "tickq", "60 Hz (count only)", "tickq-btn")
		button(ui, "burst", "180 lines in a burst", "burst-btn")
		button(ui, "play", "play", "play-btn")
		button(ui, "sleeper", "spawn sleeper", "sleeper-btn")
		ui.el("flag", "", "span")
		ui.classes("flag", "flag")
		ui.el("status", "", "pre")
		ui.classes("status", "status")
		last = model
		show(ui, model)
	end,

	update = function(ui, model)
		S.updates += 1
		last = model
		if model.echo ~= S.lastEcho then
			S.lastEcho = model.echo
			if S.mode == "rtt" and tonumber(model.echo) == S.seq then
				S.got += 1
				if S.got < N or (S.soak and not S.tickDone) then
					drive(ui)
				else
					S.mode = "rttdone"
					flag(ui, "done-rtt")
				end
			end
		end
		if model.tick ~= S.lastTick then
			if model.tick > S.lastTick + 1 then
				S.tickSkipped += model.tick - S.lastTick - 1
			end
			S.lastTick = model.tick
			S.tickUpdates += 1
			-- report arrival through a focus event (ui.send is refused inside update)
			if S.reportTicks then
			S.pendingTick = model.tick
			S.focusA = not S.focusA
			pcall(ui.focus, if S.focusA then "fa" else "fb")
			end
		end
		if model.tick_done and not S.tickDone then
			S.tickDone = true
			flag(ui, "done-tick")
		end
		if model.play_pid and S.playSent and not S.playSeen then
			S.playSeen = true
			flag(ui, "done-play")
		end
		show(ui, model)
	end,

	event = function(ui, ev)
		if ev.ev == "focus" then
			if S.mode == "tick" and S.pendingTick then
				ui.send("tick", "tickseen", tostring(S.pendingTick))
				S.pendingTick = nil
			end
			if S.soak and S.lastTick ~= S.reportedTick then
				S.reportedTick = S.lastTick
				ui.send("tick", "tickseen", tostring(S.lastTick))
			end
			if S.mode == "rtt" and S.strategy == "focus" and (ev.key == "fa" or ev.key == "fb") then
				local ok, err = pcall(sendPing, ui)
				if not ok then fail(err) end
			end
			return
		end
		if ev.ev ~= "click" then
			return
		end
		S.clickEv = "time=" .. tostring(ev.time) .. " pointerType=" .. tostring(ev.pointerType)
		if ev.key == "gosoak" then
			S.soak = true
			S.strategy = "focus"
			S.mode = "rtt"
			S.got = 0
			sendPing(ui)
		elseif ev.key == "go" or ev.key == "goafter" or ev.key == "gofocus" then
			S.strategy = if ev.key == "go" then "update" elseif ev.key == "goafter" then "after" else "focus"
			S.mode = "rtt"
			S.got = 0
			sendPing(ui)
		elseif ev.key == "tick" or ev.key == "tickq" or ev.key == "burst" then
			S.mode = "tick"
			S.reportTicks = ev.key == "tick"
			ui.send("tick", "tick", if ev.key == "burst" then "60000 0.003" else "60 3")
		elseif ev.key == "sleeper" then
			ui.send("sleeper", "sleeper", "")
		elseif ev.key == "play" then
			S.playSent = true
			ui.send("play", "play", "")
		end
		show(ui, last)
	end,
}
