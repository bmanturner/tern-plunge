--!strict
-- The Plunge launcher's host half: block `launcher` ("Plunge"). It owns the data (from `plunge list`), runs
-- the CLI with `tern.process.run`, and turns actions into window requests (open a game over the launcher,
-- open code beside it, copy the agent prompt), which the window half takes with a long poll.
--
-- Linking a game reloads every plugin, this one included, so the block's `save` holds everything needed to
-- carry on: the screen state, the action in progress and the requests not yet done. Nothing reads the output
-- of a process that may outlive a reload: `play --detach` returns at once, builds report through `plunge list`.
-- The one exception is the update check a launcher starts when it opens (`plunge update --auto`): updating
-- Plunge rebuilds and relinks this launcher, so its end reaches the reloaded VM as `process_exit`.
local settings: any = require("./settings")

local POLL_IDLE_MS = 4000 -- a waiting window poll is answered "idle" after this (the window waits 5 s at most)
local LIST_EVERY_MS = settings.listEveryMs or 2000
local CLI_TIMEOUT_MS = 120000
local UPDATE_TIMEOUT_MS = 3600000 -- an update of Plunge may rebuild the sound helper with cargo
local BUILD_GIVE_UP_S = 120

type Req = { id: string?, op: string, kind: string?, pane: number?, path: string?, line: number?, text: string?,
	beside: number? }
type State = { [string]: any }

-- Plugin-wide: window polls waiting for a request, requests waiting for a poll, the running blocks.
local waiting: { { ev: any, timer: any, window: string } } = {}
local queue: { { req: Req, state: State } } = {}
local handed: { any } = {} -- requests a window got and has not reported yet
local blocks: { State } = {}
local serial = 0

-- Test switch `debugLog`: a file both halves append their story to (headless debugging only).
local logLines: { string } = {}
local HOST_VM = tostring(math.floor(os.clock() * 1000)) .. string.gsub(tostring({}), "%W", "")
local function dlog(...: any)
	if not settings.debugLog then
		return
	end
	local parts = {}
	for i = 1, select("#", ...) do
		parts[i] = tostring((select(i, ...)))
	end
	table.insert(logLines, string.format("%.3f host ", os.clock()) .. table.concat(parts, " "))
	pcall(tern.fs.write, settings.debugLog .. ".host-" .. HOST_VM, table.concat(logLines, "\n") .. "\n")
end

local function now(): number
	return os.time()
end

local function render(state: State)
	if not state.dead then
		pcall(function()
			state.cx:render()
		end)
	end
end

-- --- the CLI -----------------------------------------------------------------------------------

local function gamesDirEnv(): string?
	local override = tern.kv.get("gamesDir")
	if type(override) == "string" and override ~= "" then
		return override
	end
	return settings.gamesDir
end

-- Runs `plunge ARGS --json`; `cb(obj)` on `{"ok": true}`, else `cb(nil, {code, message})`.
local function cli(args: { string }, cb: (any, any) -> (), timeoutMs: number?)
	local argv = { settings.python, settings.plunge }
	for _, a in args do
		argv[#argv + 1] = a
	end
	argv[#argv + 1] = "--json"
	local env: { [string]: string } = { PLUNGE_HOME = settings.plungeHome, PLUNGE_ID = settings.idBase }
	local dir = gamesDirEnv()
	if dir then
		env.PLUNGE_GAMES_DIR = dir
	end
	local opts = { env = env, timeout_ms = timeoutMs or CLI_TIMEOUT_MS }
	local ok, err = pcall(tern.process.run, argv, opts, function(r: any)
		local decoded, obj = pcall(tern.json.decode, r.stdout or "")
		if not decoded or type(obj) ~= "table" then
			local why = string.match(r.stderr or "", "([^\n]+)\n?$") or ("exit " .. tostring(r.status))
			cb(nil, { code = "no-plunge", message = why })
		elseif obj.ok then
			cb(obj, nil)
		else
			cb(nil, if type(obj.error) == "table" then obj.error else { code = "failed", message = "" })
		end
	end)
	if not ok then
		cb(nil, { code = "no-plunge", message = tostring(err) })
	end
end

-- A problem the user can't fix in the launcher, as the start of one line ("<problem>. Try plunge doctor").
local function problemFor(err: any): string
	local code, msg = tostring(err.code or ""), string.lower(tostring(err.message or ""))
	if code == "no-plunge" then
		return "Can't run plunge"
	elseif code == "no-tern" then
		return "No tern here"
	elseif string.find(msg, "luau%-analyze") then
		return "No luau-analyze"
	elseif string.find(msg, "luau") and (string.find(msg, "not found") or string.find(msg, "missing")) then
		return "No luau here"
	end
	return "Something broke"
end

local function setProblem(state: State, err: any)
	state.problem = problemFor(err)
	state.problemDetail = tostring(err.code or "") .. ": " .. tostring(err.message or "")
end

-- --- the list -----------------------------------------------------------------------------------

local function ago(t: number?): string
	if t == nil or t <= 0 then
		return "not played yet"
	end
	local d = math.max(0, now() - t)
	if d < 60 then
		return "played just now"
	elseif d < 3600 then
		return "played " .. d // 60 .. " min ago"
	elseif d < 86400 then
		return "played " .. d // 3600 .. " h ago"
	elseif d < 2 * 86400 then
		return "played yesterday"
	end
	return "played " .. d // 86400 .. " days ago"
end

-- Each own game's key is its folder: `plunge list` gives real, deduplicated paths, so a row keeps its key (and
-- the focus) however the list reorders. The bundle's rows, focus and actions all use it ("|" separates the
-- bundle's message fields, so it is escaped).
local function gameKey(dir: string): string
	return "g:" .. (string.gsub(dir, "|", "%%7C"))
end

local function keyed(list: any): { any }
	local out = {}
	for _, g in (if type(list) == "table" then list.games or {} else {}) :: { any } do
		out[#out + 1] = { key = gameKey(tostring(g.dir)), game = g }
	end
	return out
end

local function findGame(state: State, key: string?): any
	for _, k in keyed(state.list) do
		if k.key == key then
			return k.game
		end
	end
	return nil
end

local function findDir(state: State, dir: string?): (any, string?)
	for _, k in keyed(state.list) do
		if k.game.dir == dir then
			return k.game, k.key
		end
	end
	return nil, nil
end

local function findDemo(state: State, demo: string): any
	local list: any = state.list
	local demos: { any } = if type(list) == "table" then list.demos or {} else {}
	for _, d in demos do
		if d.demo == demo then
			return d
		end
	end
	return nil
end

local function findFriend(state: State, id: string): any
	local list: any = state.list
	for _, f in (if type(list) == "table" then list.friends or {} else {}) :: { any } do
		if f.id == id then
			return f
		end
	end
	return nil
end

-- Where a friend's game came from, as the caption says it: its repository, else its version. `updated`: this
-- launcher's update check just installed it again.
local function friendCaption(f: any, updated: boolean): string
	local from = if type(f.from) == "string" then string.gsub(f.from, "^github%.com/", "") else nil
	if from then
		return (if updated then "Updated from " else "From ") .. from .. "."
	end
	if updated then
		return "A friend's game, updated."
	end
	return "A friend's game" .. (if type(f.version) == "string" then ", v" .. f.version else "") .. "."
end

local function demoKind(demo: string): string
	local d = nil
	for _, s in settings.demos do
		if s.demo == demo then
			d = s
		end
	end
	return if d then d.kind else settings.idBase .. "-" .. demo .. "." .. demo
end

-- --- window requests ----------------------------------------------------------------------------

local function describe(req: Req): string
	if req.op == "open" then
		return "open " .. tostring(req.kind) .. " over"
	elseif req.op == "code" then
		return "code " .. tostring(req.path) .. (if req.line then ":" .. req.line else "")
	end
	return "copy " .. (utf8.len(req.text or "") or #(req.text or "")) .. " chars"
end

-- `target` is the pane the receiving window must hold before it acts: the game's pane for code beside it, else
-- the launcher's own pane.
local function payload(req: Req, state: State): any
	return { op = req.op, id = req.id, kind = req.kind, pane = state.cx.pane, path = req.path, line = req.line,
		text = req.text, beside = req.beside, target = req.beside or state.cx.pane }
end

-- Hands queued requests to waiting polls. Every Tern window runs a window half and polls, so a request goes to
-- a window that has not declined it: the window acts only when the request's target pane is in its own layout
-- on the local host, and otherwise answers "not mine" without acting. A declined request waits for another
-- window's poll (a decline is forgotten after DECLINE_MS, in case the layout changed).
-- A request stays the window's until the window reports it: each window carries out one request at a time and
-- polls again only after reporting it, so a new poll from the window that holds an unreported request means
-- that window never got it (its VM was reloaded, or the answer went to a poll it had given up on), and the
-- request goes out again.
local DECLINE_MS = 10000

local function declinedBy(item: any, window: string): boolean
	local t = item.req.declined and item.req.declined[window]
	return t ~= nil and tern.now() - t < DECLINE_MS
end

local function pump()
	local i = 1
	while i <= #queue and #waiting > 0 do
		local item = queue[i] :: any
		if item.state.dead or item.req.done then
			table.remove(queue, i)
		else
			local wi = nil
			for j, w in waiting do
				if not declinedBy(item, w.window) then
					wi = j
					break
				end
			end
			if wi then
				table.remove(queue, i)
				local w = table.remove(waiting, wi) :: any
				w.timer:cancel()
				item.handedTo = w.window
				item.req.handed = true
				dlog("hand", item.req.id, item.req.op, "to window", w.window)
				w.ev:reply(payload(item.req, item.state))
				table.insert(handed, item)
			else
				i += 1
			end
		end
	end
end

local function request(state: State, req: Req)
	serial += 1
	req.id = string.format("%d-%d-%d", now(), state.cx.pane, serial)
	table.insert(state.reqs, req)
	dlog("request", req.id, describe(req))
	state.request = describe(req)
	state.requestN = (state.requestN or 0) + 1
	state.requestOk = "sent"
	table.insert(queue, { req = req, state = state })
	pump()
end

local function goHome(state: State, key: string?)
	state.goN = (state.goN or 0) + 1
	state.go = { n = state.goN, screen = "home", focus = key }
	state.ui.screen = "home"
	if key then
		state.ui.focus = key
	end
end

local function openGame(state: State, kind: string)
	request(state, { op = "open", kind = kind })
end

local function codeFor(game: any, err: any): Req
	if type(err) == "table" then
		local file = err.file
		return { op = "code", path = if file then game.dir .. "/" .. file else game.main, line = err.line }
	end
	return { op = "code", path = game.main }
end

-- A window that does not hold the request's target pane declined it without acting: queue it again for
-- another window's poll.
local function declined(done: any, window: string)
	for i, h in handed do
		if h.req.id == done.id then
			table.remove(handed, i)
			h.req.handed = false
			h.req.declined = h.req.declined or {}
			h.req.declined[window] = tern.now()
			dlog("declined", done.id, "by window", window, done.err)
			h.state.declines = (h.state.declines or 0) + 1
			render(h.state)
			table.insert(queue, { req = h.req, state = h.state })
			return
		end
	end
end

-- What the window reports after carrying a request out.
local function finished(done: any)
	for _, state in blocks do
		for i, req in state.reqs do
			if req.id == done.id then
				table.remove(state.reqs, i)
				req.done = true
				state.requestOk = if done.ok then (if done.recorded then "recorded" else "ok")
					else "failed: " .. tostring(done.err)
				if req.op == "code" then
					state.placement = done.placed -- beside a game: "beside", or why the file was not moved
				end
				local p = state.pending
				if req.op == "copy" then
					state.copied = done.ok == true
					state.copyFailed = not done.ok
				elseif req.op == "open" and p and p.stage == "open" then
					if not done.ok then
						setProblem(state, { code = "open", message = tostring(done.err) })
						state.problem = "It didn't open"
						state.pending = nil
					elseif p.code and p.dir then
						local game = findDir(state, p.dir)
						if game then
							local req = codeFor(game, nil)
							req.beside = done.pane -- the game's pane: the code goes beside it
							request(state, req)
						end
						p.stage = "code"
					else
						state.pending = nil
						goHome(state, p.key)
					end
				elseif req.op == "code" and p and p.stage == "code" then
					state.pending = nil
					goHome(state, p.key)
				end
				pcall(function()
					state.cx:save()
				end)
				render(state)
				return
			end
		end
	end
end

tern.on("message", function(ev: any, _cx: any): any
	local d = ev.data
	if type(d) == "table" and d.op == "focused" then
		for _, state in blocks do
			if state.cx.pane == d.pane then
				state.focusN = (state.focusN or 0) + 1
				render(state)
			end
		end
		return { op = "ok" }
	end
	if type(d) ~= "table" or d.op ~= "next" then
		return { op = "idle" }
	end
	local window = tostring(ev.window or "")
	dlog("poll from", window, "done", d.done and d.done.id, d.done and tostring(d.done.ok), d.done and d.done.err)
	if type(d.done) == "table" then
		if d.done.notMine then
			declined(d.done, window)
		else
			finished(d.done)
		end
	end
	for i = #handed, 1, -1 do
		local h = handed[i]
		if h.req.done or h.state.dead then
			table.remove(handed, i)
		elseif h.handedTo == window then
			table.remove(handed, i)
			h.req.handed = false
			table.insert(queue, 1, { req = h.req, state = h.state })
		end
	end
	for i = #waiting, 1, -1 do -- a window has one poll out at a time: an older one from it is stale
		local w = waiting[i]
		if w.window == window then
			table.remove(waiting, i)
			w.timer:cancel()
			w.ev:reply({ op = "idle" })
		end
	end
	local item: any = { ev = ev, window = window }
	item.timer = tern.timer(POLL_IDLE_MS, function()
		for i, w in waiting do
			if w == item then
				table.remove(waiting, i)
				ev:reply({ op = "idle" })
				return
			end
		end
	end)
	table.insert(waiting, item)
	pump()
	return nil
end)

-- --- actions and their progress -------------------------------------------------------------------

local refresh: (State) -> ()

local function needsPoll(state: State): boolean
	if state.pending then
		return true
	end
	for _, k in keyed(state.list) do
		local g = k.game
		if g.status == "building" or (g.status == "error" and g.watching) then
			return true
		end
	end
	return false
end

local function schedule(state: State)
	if state.timer or state.dead or not needsPoll(state) then
		return
	end
	state.timer = tern.timer(LIST_EVERY_MS, function()
		state.timer = nil
		refresh(state)
	end)
end

local function playDetached(state: State, dir: string)
	cli({ "play", dir, "--detach", "--no-open" }, function(_obj, err)
		if err then
			setProblem(state, err)
			state.pending = nil
			render(state)
		end
	end)
end

-- After each fresh list: move the action in progress along.
local function advance(state: State)
	local p = state.pending
	if p == nil then
		return
	end
	if p.stage == "cli" and p.resumed then
		-- A reload cut `plunge new` off: the game is there (carry on) or it isn't (ask again).
		p.resumed = nil
		local dir = (state.list and state.list.gamesDir or "") .. "/" .. tostring(p.slug)
		local game = findDir(state, dir)
		if game then
			p.dir, p.stage = game.dir, "build"
			playDetached(state, game.dir)
		else
			state.pending = nil
		end
		return
	end
	if p.stage ~= "build" then
		return
	end
	if now() - (p.since or now()) > BUILD_GIVE_UP_S then
		state.pending = nil
		state.problem = "Still building"
		state.problemDetail = "no ok build after " .. BUILD_GIVE_UP_S .. " s"
		return
	end
	if p.op == "demo" then
		local d = findDemo(state, p.demo)
		if d and d.linked then
			p.stage = "open"
			openGame(state, d.kind)
		end
		return
	end
	local game, key = findDir(state, p.dir)
	if game == nil then
		return
	end
	p.key = key
	if game.status == "error" then
		state.pending = nil -- the error shows on its row; Enter there opens the code
		goHome(state, key)
	elseif game.status == "ok" and game.linked then
		p.stage = "open"
		openGame(state, game.kind)
	end
end

-- A game's last build error stays on its row while a rebuild runs; only a build that succeeds clears it.
local function remember(state: State)
	state.errors = state.errors or {}
	for _, k in keyed(state.list) do
		local g = k.game
		if g.status == "error" and type(g.error) == "table" then
			state.errors[k.key] = g.error
		elseif g.status ~= "building" then
			state.errors[k.key] = nil
		end
	end
end

refresh = function(state: State)
	if state.listing or state.dead then
		return
	end
	state.listing = true
	cli({ "list", "--all" }, function(obj, err)
		state.listing = false
		if state.dead then
			return
		end
		if obj then
			state.list = obj
			state.listGen = (state.listGen or 0) + 1 -- lists fetched by this VM (not saved: a kv list is not fresh)
			remember(state)
			if state.problemFrom == "list" then
				state.problem, state.problemDetail, state.problemFrom = nil, nil, nil
			end
			pcall(tern.kv.set, "list", obj)
			advance(state)
		else
			setProblem(state, err)
			state.problemFrom = "list"
		end
		pcall(function()
			state.cx:save()
		end)
		render(state)
		schedule(state)
	end)
end

-- --- updates ----------------------------------------------------------------------------------------

-- The last `plunge update` result a reload cut off (its `process_exit` may come before the block's init).
local lastUpdate: any = nil

local function isUpdate(obj: any): boolean
	return type(obj) == "table" and obj.ok == true and type(obj.plunge) == "table" and type(obj.friends) == "table"
end

-- What the launcher's update check changed, kept with the block (saved) so the note outlives reloads: Plunge's
-- new version (the note by the logo) and the friends' games installed again (their rows' badges and captions).
local function updated(state: State, obj: any)
	state.updating = nil
	if state.dead or not isUpdate(obj) then
		return -- skipped (recent, off, busy) or failed: a background check says nothing
	end
	local p = obj.plunge
	local u = { plunge = if p.state == "updated" then tostring(p.to or "") else nil, friends = {} }
	for _, f in obj.friends do
		if type(f) == "table" and f.state == "updated" then
			table.insert(u.friends, tostring(f.id))
		end
	end
	if u.plunge or #u.friends > 0 then
		state.updates = u
		refresh(state)
	end
	pcall(function()
		state.cx:save()
	end)
	render(state)
end

tern.on("process_exit", function(ev: any, _cx: any)
	local ok, obj = pcall(tern.json.decode, ev.stdout or "")
	if not ok or not isUpdate(obj) then
		return
	end
	dlog("update ended after a reload", ev.pid)
	lastUpdate = obj
	for _, state in blocks do
		if state.updating then
			updated(state, obj)
		end
	end
end)

-- A launcher that just opened checks for updates in the background (`--auto`: at most once a day, never two
-- at once, not at all when auto-update is off).
local function checkUpdates(state: State)
	state.updating = true
	cli({ "update", "--auto" }, function(obj, _err)
		updated(state, obj)
	end, UPDATE_TIMEOUT_MS)
end

local function startNew(state: State, starter: string, name: string)
	local dir = gamesDirEnv() or (state.list and state.list.gamesDir)
	if dir == nil then
		state.problem, state.problemDetail = "Can't run plunge", "no games folder yet (plunge list failed)"
		return
	end
	state.pending = { op = "new", stage = "cli", name = name, starter = starter, since = now(), code = true }
	local p = state.pending
	cli({ "new", name, "--starter", starter, "--dir", dir }, function(obj, err)
		if state.pending ~= p then
			return -- cancelled meanwhile
		end
		if err then
			state.pending = nil
			if err.code == "exists" or err.code == "bad-name" or err.code == "reserved" then
				state.nameError = err.code
			else
				state.nameError = "failed"
				setProblem(state, err)
			end
		else
			local g = obj.game
			p.dir, p.slug, p.stage, p.since = g.dir, g.slug, "build", now()
			p.key = gameKey(tostring(g.dir))
			playDetached(state, g.dir)
			refresh(state)
		end
		pcall(function()
			state.cx:save()
		end)
		render(state)
	end)
end

local function play(state: State, key: string, code: boolean)
	local friend = string.match(key, "^f:(.+)$")
	if friend then
		-- Installed, so already loaded: open it, as a linked demo.
		local f = findFriend(state, friend)
		if f then
			openGame(state, f.kind)
		end
		return
	end
	local demo = string.match(key, "^d:(.+)$")
	if demo then
		local d = findDemo(state, demo)
		if d == nil or d.linked then
			openGame(state, if d then d.kind else demoKind(demo))
			return
		end
		-- Not linked yet: build and link it, then open it once `plunge list` says it is linked.
		state.pending = { op = "demo", stage = "build", demo = demo, key = key, since = now() }
		cli({ "play", "--demo", demo, "--once", "--no-open" }, function(_obj, err)
			local p: any = state.pending
			if err and p and p.key == key then
				state.pending = nil
				setProblem(state, err)
				render(state)
			end
		end)
		refresh(state)
		return
	end
	local game = findGame(state, key)
	if game == nil then
		return
	end
	if game.status == "ok" and game.linked then
		-- Built and linked: open it now; the watcher (started or reused) keeps it fresh and stamps lastPlayed.
		state.pending = { op = if code then "edit" else "play", stage = "open", dir = game.dir, key = key,
			code = code, since = now() }
		openGame(state, game.kind)
		playDetached(state, game.dir)
		return
	end
	state.pending = { op = if code then "edit" else "play", stage = "build", dir = game.dir, key = key,
		code = code, since = now() }
	playDetached(state, game.dir)
	refresh(state)
end

-- Enter or E on a game whose last build failed: its code at the failing line, never a rebuild. A watcher is
-- started only when none runs, so the fix the user saves gets built and clears the error.
local function fix(state: State, key: string)
	local game = findGame(state, key)
	if game == nil then
		return
	end
	local errors: any = state.errors or {}
	request(state, codeFor(game, if type(game.error) == "table" then game.error else errors[key]))
	if not game.watching then
		playDetached(state, game.dir)
		refresh(state)
	end
end

local function setFolder(state: State, path: string)
	if string.sub(path, 1, 1) == "~" and settings.home then
		path = settings.home .. string.sub(path, 2)
	end
	state.folderError = nil
	cli({ "config", "games-dir", path }, function(obj, err)
		if err then
			state.folderError = if err.code == "bad-value" then "bad-value" else "failed"
		else
			local dir = obj.config and obj.config["games-dir"] or path
			pcall(tern.kv.set, "gamesDir", path)
			state.list = state.list or {}
			state.list.gamesDir = if gamesDirEnv() == path then path else dir
			state.ui.screen = "name"
			state.goN = (state.goN or 0) + 1
			state.go = { n = state.goN, screen = "name" }
			refresh(state)
		end
		pcall(function()
			state.cx:save()
		end)
		render(state)
	end)
end

-- --- the model --------------------------------------------------------------------------------------

local function short(path: string?): string?
	if path and settings.home and string.sub(path, 1, #settings.home + 1) == settings.home .. "/" then
		return "~" .. string.sub(path, #settings.home + 1)
	end
	return path
end

local function model(state: State): any
	local p = state.pending
	local games = {}
	local errors: any = state.errors or {}
	for _, k in keyed(state.list) do
		local g = k.game
		local err = if g.status == "error" and type(g.error) == "table" then g.error
			elseif g.status == "building" then errors[k.key]
			else nil
		games[#games + 1] = {
			key = k.key, slug = g.slug, name = g.name, starter = g.starter, status = g.status,
			caption = ago(g.lastPlayed), building = g.status == "building",
			errAt = if err then (err.file or "main.luau") .. (if err.line then ":" .. err.line else "") else nil,
			err = if err then err.message else nil,
		}
	end
	local demos = {}
	for _, s in settings.demos do
		local d = findDemo(state, s.demo)
		demos[#demos + 1] = { demo = s.demo, name = s.name, caption = s.caption, badge = s.badge,
			linked = d and d.linked or false }
	end
	local ups: any = state.updates or {}
	local fresh: { [string]: boolean } = {}
	for _, id in (ups.friends or {}) :: { any } do
		fresh[tostring(id)] = true
	end
	local friends = {}
	for _, f in (if type(state.list) == "table" then state.list.friends or {} else {}) :: { any } do
		local new = fresh[tostring(f.id)] == true
		friends[#friends + 1] = { id = f.id, name = f.name, caption = friendCaption(f, new), updated = new }
	end
	return {
		demos = demos,
		friends = friends,
		plungeVersion = if type(ups.plunge) == "string" then ups.plunge else nil,
		games = games,
		listed = state.list ~= nil,
		listGen = state.listGen or 0,
		declines = state.declines or 0,
		placement = state.placement,
		focusN = state.focusN or 0,
		gamesDir = short(gamesDirEnv() or (state.list and state.list.gamesDir)),
		prompt = settings.promptLines,
		ui = state.ui,
		go = state.go,
		pending = if p then { op = p.op, stage = p.stage, key = p.key } else nil,
		problem = state.problem,
		problemDetail = state.problemDetail,
		nameError = state.nameError,
		folderError = state.folderError,
		copied = state.copied,
		copyFailed = state.copyFailed,
		request = state.request,
		requestN = state.requestN,
		requestOk = state.requestOk,
		restored = state.restored,
	}
end

-- --- the block --------------------------------------------------------------------------------------

local SAVED = { "ui", "pending", "reqs", "copied", "copyFailed", "request", "requestN", "requestOk", "goN", "go", "nameError",
	"folderError", "errors", "placement", "updating", "updates" }

tern.block.define("launcher", {
	init = function(cx: any, _args: { string }, saved: any): State
		local state: State = { cx = cx, dead = false, reqs = {}, ui = { screen = "home" } }
		dlog("init pane", cx.pane, "saved", type(saved))
		if type(saved) == "table" then
			state.restored = true
			for _, k in SAVED do
				state[k] = saved[k]
			end
			state.reqs = state.reqs or {}
			state.ui = state.ui or { screen = "home" }
			if state.pending and state.pending.stage == "cli" then
				state.pending.resumed = true
			end
		end
		-- The last list, so a returning user's games show at once; a fresh one follows.
		local ok, cached = pcall(tern.kv.get, "list")
		if ok and type(cached) == "table" then
			state.list = cached
		end
		table.insert(blocks, state)
		for _, req in state.reqs do -- requests a reload cut off go out again (declines were this VM's clock)
			req.declined = nil
			table.insert(queue, { req = req, state = state })
		end
		pump()
		refresh(state)
		if state.updating and lastUpdate then
			updated(state, lastUpdate)
		elseif type(saved) ~= "table" then
			checkUpdates(state)
		end
		return state
	end,
	model = function(state: State, _cx: any): any
		return model(state)
	end,
	title = function(_state: State): string
		return "Plunge"
	end,
	save = function(state: State): any
		local out = {}
		for _, k in SAVED do
			out[k] = state[k]
		end
		return out
	end,
	event = function(state: State, ev: any, cx: any)
		if ev.ev ~= "act" or type(ev.value) ~= "string" then
			return
		end
		local f = string.split(ev.value, "|")
		local u = state.ui
		if u.name ~= f[4] then
			state.nameError = nil
		end
		if u.screen ~= f[1] or u.folder ~= f[5] then
			state.folderError = nil
		end
		state.ui = { screen = f[1], focus = f[2], starter = tonumber(f[3]) or 1, name = f[4] or "",
			folder = f[5] or "" }
		if f[1] ~= "home" or f[2] ~= "agent" then -- the copy's confirmation (or failure) stays with its row
			state.copied, state.copyFailed = false, false
		end
		local op, a, b = f[6], f[7] or "", f[8] or ""
		if op == "play" then
			play(state, a, false)
		elseif op == "edit" then
			play(state, a, true)
		elseif op == "fix" then
			fix(state, a)
		elseif op == "new" then
			state.nameError = nil
			startNew(state, a, b)
		elseif op == "noname" then
			state.nameError = "empty"
		elseif op == "nofolder" then
			state.folderError = "empty"
		elseif op == "cancel" then
			state.pending = nil
		elseif op == "copy" then
			state.copied, state.copyFailed = false, false
			request(state, { op = "copy", text = settings.prompt })
		elseif op == "tutorial" then
			request(state, { op = "code", path = settings.tutorial })
		elseif op == "folder" then
			setFolder(state, a)
		elseif op == "close" then
			state.pending = nil
			state.closed = true
			cx:exit(0)
		end
		schedule(state)
	end,
	unmount = function(state: State, _cx: any)
		dlog("unmount pane", state.cx.pane)
		state.dead = true
		if state.timer then
			state.timer:cancel()
			state.timer = nil
		end
		for i, s in blocks do
			if s == state then
				table.remove(blocks, i)
				break
			end
		end
	end,
})
