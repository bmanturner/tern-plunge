--!nocheck
-- Runtime spike, UI bundle. Modes come from the host model's `cfg`:
--   driver "update": the fake simulation advances in `update` by model.t deltas (host heartbeat);
--   driver "every":  it advances in a ui.every(16) callback by the latest model.t seen;
--   relay: how a step's outgoing messages reach ui.send outside an input event
--          ("focus1": focus a hidden node, send in its focus event, refocus the stage;
--           "focus2": alternate two hidden nodes, never refocus; "scroll": ui.scroll a hidden scroller);
--   fit: measure the pane through a scroll event and draw a test pattern at a whole-number scale.
local TICK = 1000 / 60
local MAX_STEPS = 5
local VW, VH = 320, 180

local S = {
	cfg = nil, ready = false,
	every_n = 0, upd_n = 0, seq = 0, seq_gaps = 0, every_same = 0, every_lastSeen = -1,
	lastT = nil, latestT = nil, everyT = nil,
	simA = 0, simB = 0, -- ms advanced by the update method and by the every-reads-latest-T method
	acc = 0, steps = 0, snd = 0, sndEvery = 6,
	pending = {}, relayReq = 0, relayFired = 0, sendErr = "",
	kd = 0, ku = 0, kdx = 0, kux = 0, kdTargets = {}, stageFocus = 0, stageBlur = 0, flip = false, sy = 1,
	qlast = 0, qlost = 0, acks = 0, evs = 0,
	fitW = 0, fitH = 0, fitS = 0, fitN = 0, sens = 0, rs = 0, scrollEv = 0,
}

local function setv(ui, k, v)
	ui.attr("hud", "data-" .. k, tostring(v))
end

local function line(ui, i, text)
	local key = "l" .. i
	if not S["line" .. i] then
		S["line" .. i] = true
		ui.el(key, "hud", "div")
	end
	ui.text(key, text)
end

local function show(ui, model)
	local tk = {}
	for k, n in S.kdTargets do
		table.insert(tk, k .. ":" .. n)
	end
	local ls = {
		string.format("every=%d upd=%d seq=%d gaps=%d", S.every_n, S.upd_n, S.seq, S.seq_gaps),
		string.format("every_same=%d steps=%d", S.every_same, S.steps),
		string.format("simA=%.1f simB=%.1f", S.simA, S.simB),
		string.format("count16=%.1f", S.every_n * TICK),
		string.format("snd=%d req=%d fired=%d", S.snd, S.relayReq, S.relayFired),
		string.format("reissue=%d waitmax=%d", S.reissue or 0, S.waitMax or 0),
		string.format("kd=%d ku=%d kdx=%d kux=%d", S.kd, S.ku, S.kdx, S.kux),
		"kdtgt " .. table.concat(tk, ","),
		string.format("sfocus=%d sblur=%d", S.stageFocus, S.stageBlur),
		string.format("q=%d lost=%d acks=%d evs=%d", S.qlast, S.qlost, S.acks, S.evs),
		string.format("fit %dx%d s=%d n=%d sens=%d %s", S.fitW, S.fitH, S.fitS, S.fitN, S.sens, S.fitMode or "canvas"),
		string.format("measreq=%d senshit=%d rs=%d", S.measureReq or 0, S.sensHit or 0, S.rs),
		"err " .. string.sub(S.sendErr, 1, 50),
	}
	if S.ftrace then
		for i = 1, #S.ftrace, 3 do
			table.insert(ls, "ft " .. table.concat(S.ftrace, " ", i, math.min(i + 2, #S.ftrace)))
		end
	end
	if S.trace then
		local by = {}
		for k, n in S.scrollBy do
			table.insert(by, k .. "=" .. n)
		end
		table.insert(ls, "scrolls " .. table.concat(by, " "))
		for _, t in S.trace do
			table.insert(ls, "tr " .. t)
		end
	end
	for i, t in ls do
		line(ui, i, t)
	end
	setv(ui, "every", S.every_n)
	setv(ui, "upd", S.upd_n)
	setv(ui, "steps", S.steps)
	setv(ui, "snd", S.snd)
	setv(ui, "fired", S.relayFired)
	setv(ui, "kdx", S.kdx)
	setv(ui, "kux", S.kux)
	setv(ui, "evs", S.evs)
	setv(ui, "fit", string.format("%dx%d s=%d", S.fitW, S.fitH, S.fitS))
	setv(ui, "fitn", S.fitN)
	setv(ui, "sens", S.sens)
	setv(ui, "rs", S.rs)
end

local function counters()
	return string.format("every=%d,upd=%d,seq=%d,gaps=%d,same=%d,simA=%.1f,simB=%.1f,steps=%d,snd=%d,req=%d,fired=%d,kdx=%d,kux=%d,sfocus=%d,sblur=%d,qlost=%d,evs=%d",
		S.every_n, S.upd_n, S.seq, S.seq_gaps, S.every_same, S.simA, S.simB, S.steps, S.snd, S.relayReq, S.relayFired,
		S.kdx, S.kux, S.stageFocus, S.stageBlur, S.qlost, S.evs)
end

local function requestRelay(ui)
	if #S.pending == 0 then
		return
	end
	if S.outstanding then -- one relay in flight at a time; the pending lines ride on it or the next
		S.outstanding += 1
		S.waitMax = math.max(S.waitMax or 0, S.outstanding)
		if S.outstanding <= 2 then
			return
		end
		S.reissue = (S.reissue or 0) + 1 -- unanswered for 2 callbacks: ask again
	end
	S.outstanding = 0
	local relay = S.cfg.relay
	S.relayReq += 1
	if relay == "focus1" then
		ui.focus("ra")
	elseif relay == "focus2" then
		S.flip = not S.flip
		ui.focus(if S.flip then "ra" else "rb")
	elseif relay == "scroll" then
		ui.scroll("sc", 0, 1e6) -- a scroll to (past) the end always reports `scroll`, even without movement
	end
end

local function flush(ui, key)
	table.insert(S.pending, "seen " .. S.seq)
	table.insert(S.pending, "ack " .. S.qlast)
	table.insert(S.pending, "cnt " .. counters())
	local ok, err = pcall(ui.send, key, "msg", table.concat(S.pending, ";"))
	if not ok then
		S.sendErr = tostring(err)
	end
	S.pending = {}
	S.relayFired += 1
	S.outstanding = nil
end

-- The fake simulation: fixed 60 Hz steps; every `sndEvery` steps it "plays a sound".
local function advance(ui, ms)
	if ms < 0 then
		ms = 0
	elseif ms > 250 then
		ms = 250
	end
	S.acc += ms
	local n = 0
	while S.acc >= TICK and n < MAX_STEPS do
		S.acc -= TICK
		n += 1
		S.steps += 1
		if S.steps % S.sndEvery == 0 then
			S.snd += 1
			table.insert(S.pending, "snd " .. S.snd .. " " .. S.seq)
		end
	end
	if S.acc > TICK then
		S.acc = TICK -- catch-up limit reached: drop the rest
	end
	if n > 0 then
		requestRelay(ui)
	end
end

local function consumeQueue(model)
	for _, e in model.q do
		if e.n > S.qlast then
			if e.n > S.qlast + 1 then
				S.qlost += e.n - S.qlast - 1
			end
			S.qlast = e.n
			if e.k == "ack" then
				S.acks += 1
			elseif e.k == "ev" then
				S.evs += 1
			end
		end
	end
end

------------------------------------------------------------------------------------------------
-- Fit
local function pattern()
	local items = { { "rect", 0, 0, VW, VH, fill = "#203040" } }
	for j = 0, 31 do
		for i = 0, 31 do
			table.insert(items, { "rect", 8 + i, 8 + j, 1, 1, fill = if (i + j) % 2 == 0 then "#ffffff" else "#000000" })
		end
	end
	table.insert(items, { "image", 48, 8, 16, 16, "tile" })
	table.insert(items, { "rect", 0, VH - 1, VW, 1, fill = "#ff0000" })
	table.insert(items, { "rect", VW - 1, 0, 1, VH, fill = "#00ff00" })
	return items
end
local PATTERN = nil

local function applyFit(ui, w, h)
	S.fitW, S.fitH = w, h
	S.fitN += 1
	local s = math.max(1, math.floor(math.min(w / VW, h / VH)))
	local ox = math.floor((w - VW * s) / 2)
	local oy = math.floor((h - VH * s) / 2)
	if ox < 0 then
		ox = 0
	end
	if oy < 0 then
		oy = 0
	end
	ui.attr("game", "--s", tostring(s))
	ui.attr("game", "--ox", ox .. "px")
	ui.attr("game", "--oy", oy .. "px")
	local mode = S.fitMode or "canvas"
	ui.classes("game", "game " .. mode .. " s" .. s)
	if s ~= S.fitS or mode ~= S.drawnMode then
		S.fitS = s
		S.drawnMode = mode
		PATTERN = PATTERN or pattern()
		-- "canvas": scale inside the canvas (transform item); "zoom"/"css": draw at 1x, scale the node with CSS
		local k = if mode == "canvas" then s else 1
		ui.canvas("cv", { { "transform", { k, 0, 0, k, 0, 0 }, PATTERN } })
	end
end

local function measure(ui)
	S.measureReq = (S.measureReq or 0) + 1
	ui.scroll("sc", 0, 1e6)
end

local function armSensors(ui)
	ui.scroll("sg", 1e6, 1e6)
	ui.scroll("ss", 1e6, 1e6)
end

------------------------------------------------------------------------------------------------

local function button(ui, key, label)
	ui.el(key, "bar", "button")
	ui.classes(key, "b b-" .. key)
	ui.text(key, label)
	ui.bind(key, "click")
end

return {
	mount = function(ui, model)
		S.cfg = model.cfg
		table.insert(S.pending, "mounted " .. tostring(model.seq)) -- rides on the first relay
		local fit = S.cfg.fit
		ui.el("stage", "", "div")
		ui.classes("stage", if fit then "stage fit" else "stage")
		ui.attr("stage", "tabindex", "0")
		for _, e in { "keydown", "keyup", "focus", "blur", "focusin", "focusout" } do
			ui.bind("stage", e)
		end
		-- relay nodes (inside the stage)
		for _, k in { "ra", "rb" } do
			ui.el(k, "stage", "span")
			ui.classes(k, "relay")
			ui.attr(k, "tabindex", "-1")
			ui.bind(k, "focus")
			ui.bind(k, "blur")
		end
		-- measuring scroller and resize sensors
		ui.el("sc", "stage", "div")
		ui.classes("sc", "probe")
		ui.el("scin", "sc", "div")
		ui.classes("scin", "probe-huge")
		ui.bind("sc", "scroll")
		ui.el("sg", "stage", "div")
		ui.classes("sg", "probe")
		ui.el("sgin", "sg", "div")
		ui.classes("sgin", "probe-huge")
		ui.bind("sg", "scroll")
		ui.el("ss", "stage", "div")
		ui.classes("ss", "probe")
		ui.el("ssin", "ss", "div")
		ui.classes("ssin", "probe-double")
		ui.bind("ss", "scroll")
		-- game box
		ui.el("game", "stage", "div")
		ui.classes("game", "game")
		ui.el("cv", "game", "div")
		ui.classes("cv", "cv")
		-- readout
		ui.el("hud", "stage", "div")
		ui.classes("hud", if fit then "hud small" else "hud")
		if not fit then
			ui.el("bar", "stage", "div")
			ui.classes("bar", "bar")
			for _, b in { "p8", "p16", "p33", "busy300", "busy1500", "burst50", "burst200", "stop", "start", "s1", "s2", "s3", "s6", "report" } do
				button(ui, b, b)
			end
		end
		ui.focus("stage")
		S.rs = model.rs or 0
		if fit then
			measure(ui)
			armSensors(ui)
			ui.every(16, function(u)
				S.every_n += 1
				local r = S.probeReq
				S.probeReq = nil
				if r == "1" then
					S.sy = if S.sy == 1 then 2 else 1
					u.scroll("sc", 0, S.sy)
				elseif r == "2" then
					S.sy = if S.sy == 500 then 0 else 500
					u.scroll("sc", 0, S.sy)
				elseif r == "3" then
					u.scroll("sc", 1e6, 1e6)
				elseif r == "4" then
					u.scroll("sc", 0, 1e6)
				elseif r == "5" then
					u.scroll("sc", 0, 0)
				end
				if r or S.every_n % 30 == 0 then
					show(u, nil)
				end
			end)
		else
			ui.every(16, function(u)
				S.every_n += 1
				if S.latestT == S.everyT then
					S.every_same += 1
				end
				if S.cfg.driver == "every" and S.latestT then
					local ms = if S.everyT then S.latestT - S.everyT else 0
					S.simB += ms
					advance(u, ms)
				elseif S.latestT then
					S.simB += if S.everyT then S.latestT - S.everyT else 0
				end
				S.everyT = S.latestT
				if S.every_n % 15 == 0 then
					show(u, nil)
				end
			end)
		end
		S.ready = true
		show(ui, model)
		setv(ui, "ready", "1")
	end,

	update = function(ui, model)
		S.upd_n += 1
		if S.cfg.fit then
			if model.rs ~= S.rs then
				S.rs = model.rs
				measure(ui)
			end
			show(ui, model)
			return
		end
		if model.seq ~= S.seq then
			if S.seq > 0 and model.seq > S.seq + 1 then
				S.seq_gaps += model.seq - S.seq - 1
			end
			S.seq = model.seq
		end
		S.latestT = model.t
		consumeQueue(model)
		if S.cfg.driver == "update" then
			local ms = if S.lastT then model.t - S.lastT else 0
			S.simA += ms
			advance(ui, ms)
		elseif S.lastT then
			S.simA += model.t - S.lastT
		end
		S.lastT = model.t
		if S.upd_n % 15 == 0 then
			show(ui, model)
		end
	end,

	event = function(ui, ev)
		local e, k = ev.ev, ev.key
		if e == "scroll" then
			S.trace = S.trace or {}
			table.insert(S.trace, string.format("%s:%s,%s", k, tostring(ev.scrollLeft), tostring(ev.scrollTop)))
			if #S.trace > 6 then
				table.remove(S.trace, 1)
			end
			S.scrollBy = S.scrollBy or {}
			S.scrollBy[k] = (S.scrollBy[k] or 0) + 1
		end
		if e == "focus" or e == "blur" or e == "focusin" or e == "focusout" then
			S.ftrace = S.ftrace or {}
			table.insert(S.ftrace, k .. "." .. e .. (if ev.target ~= k then ">" .. tostring(ev.target) else ""))
			if #S.ftrace > 12 then
				table.remove(S.ftrace, 1)
			end
		end
		if S.cfg.fit and e == "keydown" then
			S.probeReq = ev.value
			local m = ({ z = "zoom", t = "css", c = "canvas" })[ev.value]
			if m then
				S.fitMode = m
				applyFit(ui, S.fitW, S.fitH)
				S.fitN -= 1
			end
		end
		if e == "keydown" then
			S.kd += 1
			if ev.value == "x" then
				S.kdx += 1
			end
			S.kdTargets[ev.target] = (S.kdTargets[ev.target] or 0) + 1
		elseif e == "keyup" then
			S.ku += 1
			if ev.value == "x" then
				S.kux += 1
			end
		elseif e == "focus" and k == "stage" then
			S.stageFocus += 1
		elseif e == "blur" and k == "stage" then
			S.stageBlur += 1
		elseif e == "focus" and (k == "ra" or k == "rb") then
			flush(ui, k)
			if S.cfg.relay == "focus1" then
				ui.focus("stage")
			end
		elseif e == "scroll" and k == "sc" then
			S.scrollEv += 1
			if S.cfg.fit then
				applyFit(ui, ev.clientWidth or 0, ev.clientHeight or 0)
				local ok, err = pcall(ui.send, "sc", "msg", string.format("cnt fit=%dx%d,s=%d,n=%d,sens=%d,scrollTop=%s",
					S.fitW, S.fitH, S.fitS, S.fitN, S.sens, tostring(ev.scrollTop)))
				if not ok then
					S.sendErr = tostring(err)
				end
			elseif #S.pending > 0 then
				flush(ui, k)
			end
		elseif e == "scroll" and (k == "sg" or k == "ss") then
			S.sens += 1
			if S.cfg.fit then
				local w, h = ev.clientWidth or 0, ev.clientHeight or 0
				if w ~= S.fitW or h ~= S.fitH then
					S.sensHit = (S.sensHit or 0) + 1
					applyFit(ui, w, h)
					armSensors(ui) -- re-arm only after a real change, else the pair pings each other forever
				end
			end
		elseif e == "click" then
			if k == "s1" then
				S.sndEvery = 1
			elseif k == "s2" or k == "s3" or k == "s6" then
				S.sndEvery = tonumber(string.sub(k, 2))
			elseif k == "report" then
				table.insert(S.pending, "cnt " .. counters())
				pcall(ui.send, k, "msg", table.concat(S.pending, ";"))
				S.pending = {}
			else
				if string.match(k, "^p%d+$") then -- new heartbeat period: restart the counters
					S.every_n, S.upd_n, S.seq_gaps, S.every_same, S.simA, S.simB = 0, 0, 0, 0, 0, 0
				end
				pcall(ui.send, k, "msg", "ctl " .. k)
			end
			ui.focus("stage")
		end
		show(ui, nil)
	end,
}
