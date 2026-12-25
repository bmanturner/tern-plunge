--!strict
-- The Plunge launcher's window half: it opens panes and copies, which only a window can do. It long-polls the
-- host half for requests and carries each one out, reporting the result with its next poll:
--   { op = "open", kind, pane }  -> the game in the launcher's slot until it closes (`over`)
--   { op = "code", path, line? } -> the file beside the focused pane
--   { op = "copy", text }        -> the clipboard (with the test switch `recordCopy`, only reported back;
--                                   `failCopy` reports a failure instead)
-- The entry runs again on every reload, so polling starts again by itself. A poll lasts 5 s at most: one
-- that a reloaded host half dropped would otherwise hang until it timed out.
local settings: any = require("./settings")

local POLL_MS = 5000
local DECLINE_BACKOFF_MS = 2000
local declinedOnce = false
local WINDOW_VM = string.gsub(tostring({}), "%W", "")
local OPEN_RETRY_MS = settings.openRetryMs or 10000
local OPEN_EVERY_MS = 250

local logLines: { string } = {}
local function dlog(...: any)
	if not settings.debugLog then
		return
	end
	local parts = {}
	for i = 1, select("#", ...) do
		parts[i] = tostring((select(i, ...)))
	end
	table.insert(logLines, string.format("%.3f window ", tern.now() / 1000) .. table.concat(parts, " "))
	pcall(tern.fs.write, settings.debugLog .. ".window-" .. WINDOW_VM, table.concat(logLines, "\n") .. "\n")
end

local done: any = nil
local poll: (cx: any) -> ()

local function finish(cx: any, result: any)
	dlog("finish", result.id, result.ok, result.err)
	done = result
	poll(cx)
end

-- `beside` may put the file under the whole row of panes (measured headless, with the game in a wide pane):
-- the code goes to the game's right instead, moved there as soon as its pane exists.
local besideGame: any = nil

local function paneSet(cx: any): { [number]: boolean }
	local set = {}
	for _, p in cx.session:panes() do
		set[p.pane] = true
	end
	return set
end

local function placeBeside(cx: any)
	local want = besideGame
	if want == nil then
		return
	end
	for _, p in cx.session:panes() do
		if not want.before[p.pane] then
			besideGame = nil
			pcall(function()
				cx.layout:move(p.pane, want.game, "right")
			end)
			dlog("code pane", p.pane, "moved beside", want.game)
			return
		end
	end
end

tern.on("pane_created", function(_ev: any, cx: any)
	placeBeside(cx)
end)

-- A freshly linked game may not be Ready in this window yet: `new_block` returns nil until it is.
local function openOver(cx: any, ans: any, started: number)
	local ok, pane = pcall(function()
		return cx:new_block(ans.kind, nil, "over", { target = ans.pane })
	end)
	if not ok then
		finish(cx, { id = ans.id, ok = false, err = tostring(pane) })
	elseif pane ~= nil then
		finish(cx, { id = ans.id, ok = true, pane = pane })
	elseif tern.now() - started >= OPEN_RETRY_MS then
		finish(cx, { id = ans.id, ok = false, err = "no Ready plugin defines " .. tostring(ans.kind) })
	else
		tern.timer(OPEN_EVERY_MS, function(cx2: any)
			openOver(cx2, ans, started)
		end)
	end
end

-- Only the window that shows the launcher acts on its requests, and only on the local host. The host half is
-- addressed as "local" (never the window's current host, which may be a remote machine). A request is this
-- window's when the window's current host is the local one and its target pane (the launcher's, or the game's
-- for code beside it) is among this window's panes on that host.
local function localHost(cx: any): any
	for _, h in cx.hosts:list() do
		if h.kind == "local" then
			return h
		end
	end
	return nil
end

local function mine(cx: any, target: any): (boolean, string?)
	local ok, why = pcall(function(): string?
		local current = cx.hosts:current()
		if current == nil or current.kind ~= "local" then
			return "this window shows a remote host"
		end
		local host = localHost(cx)
		local onHost = false
		for _, p in (host and host.panes or {}) :: { any } do
			if p == target then
				onHost = true
			end
		end
		if not onHost then
			return "pane " .. tostring(target) .. " is not on this window's local host"
		end
		for _, p in cx.session:panes() do
			if p.pane == target then
				return nil
			end
		end
		return "pane " .. tostring(target) .. " is not in this window"
	end)
	if not ok then
		return false, tostring(why)
	end
	return why == nil, why
end

local function carry(cx: any, ans: any)
	if ans.op == "open" or ans.op == "code" or ans.op == "copy" then
		local yes, why = mine(cx, ans.target)
		if settings.declineFirst and not declinedOnce then
			-- Test switch: act as another window would for the first request (the same path, no action).
			declinedOnce = true
			yes, why = false, "test switch declineFirst"
		end
		if not yes then
			-- Not this window's: say so without acting, and wait before polling again so the host half can hand
			-- the request to the window that shows the launcher.
			dlog("not mine", ans.id, why)
			done = { id = ans.id, ok = false, notMine = true, err = why }
			tern.timer(DECLINE_BACKOFF_MS, poll)
			return
		end
	end
	if ans.op == "open" then
		openOver(cx, ans, tern.now())
	elseif ans.op == "code" then
		local target = ans.path
		if ans.line then
			target = "file://" .. ans.path .. "#L" .. ans.line
		end
		local ok, err = pcall(function()
			local before = if ans.beside then paneSet(cx) else nil
			cx:open(target, "beside")
			if ans.beside and before then
				besideGame = { game = ans.beside, before = before }
				placeBeside(cx)
			end
		end)
		finish(cx, { id = ans.id, ok = ok, err = if ok then nil else tostring(err) })
	elseif ans.op == "copy" then
		if settings.failCopy then
			finish(cx, { id = ans.id, ok = false, err = "the clipboard refused (test switch failCopy)" })
		elseif settings.recordCopy then
			finish(cx, { id = ans.id, ok = true, recorded = true })
		else
			local ok, err = pcall(function()
				cx:copy(ans.text)
			end)
			finish(cx, { id = ans.id, ok = ok, err = if ok then nil else tostring(err) })
		end
	else
		poll(cx) -- "idle": nothing to do this time
	end
end

-- Measured headless: a poll that reached a host half which a reload then retired is never answered, and its
-- timeout does not fire either. So each poll has a watchdog; a poll given up on is ignored if it ever answers
-- (the host half hands its request out again when this window's next poll comes without a report for it).
local generation = 0

poll = function(cx: any)
	generation += 1
	local mine = generation
	local msg = { op = "next", done = done }
	done = nil
	tern.timer(POLL_MS + 1500, function(cx2: any)
		if mine == generation then
			dlog("poll lost; polling again")
			done = done or msg.done
			poll(cx2)
		end
	end)
	cx.hosts:send("local", msg, { timeout_ms = POLL_MS }):next(function(ans: any, err: any, cx2: any)
		dlog("answer", mine, generation, err, type(ans) == "table" and ans.op, type(ans) == "table" and ans.id)
		if mine ~= generation then
			return
		end
		generation += 1 -- answered: this poll's watchdog stands down
		if err or type(ans) ~= "table" then
			-- No host half to answer (reloading, or no block open yet): try again shortly, keeping the result.
			done = done or msg.done
			tern.timer(if err then 500 else 0, poll)
			return
		end
		carry(cx2, ans)
	end)
end

dlog("load")
if settings.debugLog then
	local function beat()
		dlog("tick", generation)
		tern.timer(1000, beat)
	end
	tern.timer(1000, beat)
end
tern.timer(0, poll)
