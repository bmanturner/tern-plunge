--!strict
-- The Plunge launcher's UI bundle: list and preview on a 320x180 virtual stage at a whole-number scale, CRT
-- glass on the preview only. The bundle owns the screen state (so every key answers at once); the host half
-- owns the data (`plunge list`), runs the CLI and turns actions into window requests. Every change of screen
-- state goes to the host with the action, so the block's `save` can bring the launcher back after a reload.
-- Keys: Up/Down move, Enter acts, E edit (own games), N new game, Esc back/close, Down to the folder (name step),
-- typing names a game (or a folder). Every action pill is clickable and does what its key does.
local art = require("art")

local VW, VH = 320, 180
local FAR = 1e7
local BLINK_MS = 17 -- one frame at 60 Hz
local NAME_MAX = 16
local FOLDER_MAX = 120
local FIELD_CHARS = 24 -- what the 126 px list column shows of a field or a folder line (8 px bold mono)
local MSG_CHARS = 30 -- one line inside the preview's 170 px under the CRT grid

type Entry = {
	id: string,
	label: string,
	kind: string, -- demo | friend | own | new | tutorial | agent
	icon: { any },
	badge: string?,
	caption: string?,
	shot: string?, -- preview image (demos)
	starter: string?, -- own games
	errAt: string?, -- own game that failed to build: where
	err: string?, -- and what
	building: boolean?,
	slug: string?, -- own games: what scenarios name them by (the id is the folder)
}

local STARTERS: { [string]: { label: string, caption: string, icon: { any } } } = {
	blank = { label = "Blank", caption = "An empty screen, one sprite.", icon = { "platformer", 6 } },
	topdown = { label = "Top-down", caption = "Walk a room, open a chest.", icon = { "dungeon", 97 } },
	platformer = { label = "Platformer", caption = "Run, jump, grab the coins.", icon = { "platformer", 151 } },
	tiny = { label = "Tiny", caption = "160x90 pixels, 16 colors.", icon = { "dungeon", 114 } },
}

-- Demo art by demo name: the caption icon and the 170x96 preview resampled from the demo's own screenshot.
local DEMO_ART: { [string]: { icon: { any }, shot: string? } } = {
	dungeon = { icon = { "dungeon", 108 }, shot = "shot-dungeon" },
	platformer = { icon = { "platformer", 10 }, shot = "shot-platformer" },
	gallery = { icon = { "dungeon", 89 }, shot = "shot-gallery" },
}

-- Games friends shared (installed with `tern plugin install`): one face for all, since they carry no art here.
local FRIEND_ICON: { any } = { "dungeon", 99 }

local NEW: Entry = { id = "new", label = "+ New game", kind = "new", icon = { "dungeon", 117 }, badge = "4 starters",
	caption = "Pick a starter, name it, play." }
local LEARN: { Entry } = {
	{ id = "tutorial", label = "First game in 10 minutes", kind = "tutorial", icon = { "platformer", 86 },
		caption = "From zero to your own game." },
	{ id = "agent", label = "Ask your agent", kind = "agent", icon = { "dungeon", 84 }, badge = "copy",
		caption = "A prompt to hand your agent." },
}

local TUTORIAL = {
	{ "1. Make a game", false },
	{ "   plunge new moon-miner", true },
	{ "2. Play it beside your code", false },
	{ "   plunge play moon-miner", true },
	{ "3. Change one number", false },
	{ "4. Save. It reloads, still", false },
	{ "   running.", false },
}

local NAME_ERRORS = {
	empty = "Type a name first.",
	exists = "That folder exists.",
	["bad-name"] = "Start with a letter.",
	reserved = "That name is taken.",
}
local FOLDER_ERRORS = {
	empty = "Type a folder first.",
	["bad-value"] = "That's a file.",
}

-- What the host half sends (see host.luau `model`).
type Model = { [string]: any }

-- Screen state (mirrored to the host with every action).
local screen = "home" -- home | starter | name | folder
local focusId = "" -- the focused entry's id on home; rows keep it as they reorder
local focus = 1
local moved = false -- the user picked a row: data arriving later no longer moves the focus
local starterIdx = 1
local name = ""
local folder = ""
local goSeen = 0
local focusSeen = 0

-- Data from the model.
local m: Model = {}
local list: { Entry } = {}
-- Once the user has games, YOURS leads, then PLAY (friends' games, then the demos), then LEARN; before that
-- (first run) PLAY leads, so the demos are the first thing to try.
-- PLAY shows at most 3 games (friends' first, then the demos) and YOURS at most 3 own games (then "+ New game"),
-- so every group stays on screen however many games there are: a window over each that follows the focus, with
-- counts of the rows above and below. `last` is the last windowed row (YOURS: its last own game), `top` the
-- first one shown.
type Group = { title: string, from: number, to: number, rows: number?, last: number, top: number }
local groups: { Group } = {}
local ROWS = 3
local tops: { [string]: number } = {} -- each windowed group's first shown row, from its start (kept across lists)
local own: Group? = nil -- YOURS

local s = 1
local blinkTimer: number? = nil
local ticker: number? = nil
local dots = 0

local function slug(text: string): string
	local out = string.lower(text)
	out = string.gsub(out, "[%s_]+", "-")
	out = string.gsub(out, "[^a-z0-9%-]", "")
	out = string.gsub(out, "%-+", "-")
	out = string.gsub(out, "^%-", "")
	out = string.gsub(out, "%-$", "")
	return out
end

-- The tail of a long path, so the end (the part that changes) stays in sight.
local function tail(text: string, n: number): string
	if #text <= n then
		return text
	end
	return "…" .. string.sub(text, #text - n + 2)
end

-- Words into lines of at most `n` characters, at most `max` lines (the last one cut with an ellipsis).
local function wrap(text: string, n: number, max: number): { string }
	local lines: { string } = {}
	local line: string = ""
	for word in string.gmatch(text, "%S+") do
		while #word > n do
			if line ~= "" then
				lines[#lines + 1] = line
				line = ""
			end
			lines[#lines + 1] = string.sub(word, 1, n)
			word = string.sub(word, n + 1)
		end
		if line == "" then
			line = word
		elseif #line + 1 + #word <= n then
			line = line .. " " .. word
		else
			lines[#lines + 1] = line
			line = word
		end
	end
	if line ~= "" then
		lines[#lines + 1] = line
	end
	if #lines > max then
		local last = string.sub(lines[max], 1, n - 1) .. "…"
		local cut: { string } = {}
		for i = 1, max - 1 do
			cut[i] = lines[i]
		end
		cut[max] = last
		return cut
	end
	return lines
end

local function pending(): { [string]: any }?
	return m.pending
end

local function buildList()
	list, groups = {}, {}
	local function group(title: string, entries: { Entry }, windowed: number?): Group
		local from = #list + 1
		for _, e in entries do
			list[#list + 1] = e
		end
		local g: Group = { title = title, from = from, to = #list, rows = if windowed then ROWS else nil,
			last = from + (windowed or 0) - 1, top = from }
		groups[#groups + 1] = g
		return g
	end
	local play: { Entry } = {}
	for _, f in (m.friends or {}) :: { any } do
		local e: Entry = { id = "f:" .. tostring(f.id), slug = tostring(f.id), label = tostring(f.name),
			kind = "friend", icon = FRIEND_ICON, caption = f.caption, badge = if f.updated then "updated" else nil }
		play[#play + 1] = e
	end
	local demos: { any } = m.demos or {}
	for _, d in demos do
		local a: any = DEMO_ART[d.demo] or { icon = { "dungeon", 89 } }
		local e: Entry = { id = "d:" .. tostring(d.demo), label = tostring(d.name), kind = "demo", icon = a.icon,
			shot = a.shot, caption = d.caption, badge = d.badge, building = d.building == true }
		play[#play + 1] = e
	end
	local yours: { Entry } = {}
	for _, g in (m.games or {}) :: { any } do
		local st = STARTERS[g.starter] or STARTERS.blank
		local kind = if STARTERS[g.starter] then g.starter else "blank"
		local e: Entry = {
			id = tostring(g.key), slug = g.slug, label = tostring(g.name), kind = "own", starter = kind, icon = st.icon,
			caption = g.caption, errAt = g.errAt, err = g.err, building = g.building == true,
			badge = if g.errAt then "error" elseif g.building then "building" else nil,
		}
		yours[#yours + 1] = e
	end
	local owned = #yours
	yours[#yours + 1] = NEW
	if owned > 0 then
		own = group("YOURS", yours, owned)
		group("PLAY", play, #play)
	else
		group("PLAY", play, #play)
		own = group("YOURS", yours, owned)
	end
	group("LEARN", LEARN)
	-- Keep the focus on the same entry as rows come and go; before the user moves, the default follows the data.
	local found = nil
	for i, e in list do
		if e.id == focusId then
			found = i
		end
	end
	if not moved then
		focus = 1 -- the most recently played game, else the first thing to play
	elseif found then
		focus = found
	else
		focus = math.clamp(focus, 1, #list)
	end
	focusId = list[focus].id
	-- Keep each window around the focus.
	for _, g in groups do
		if g.rows then
			local rows = g.rows :: number
			local top = g.from + (tops[g.title] or 0)
			if focus >= g.from and focus <= g.last then
				if focus < top then
					top = focus
				elseif focus > top + rows - 1 then
					top = focus - rows + 1
				end
			end
			g.top = math.max(g.from, math.min(top, g.last - rows + 1))
			tops[g.title] = g.top - g.from
		end
	end
end

local function windowOf(i: number): Group?
	for _, g in groups do
		if g.rows and i >= g.from and i <= g.last then
			return g
		end
	end
	return nil
end

local function shown(i: number): boolean
	local g = windowOf(i)
	return g == nil or (i >= g.top and i < g.top + (g.rows :: number))
end

local function scaled(items: { any }): { any }
	return { { "transform", { s, 0, 0, s, 0, 0 }, items } }
end

-- Element helpers.
local function el(ui, key: string, parent: string, tag: string, classes: string, text: string?)
	ui.el(key, parent, tag)
	ui.classes(key, classes)
	if text ~= nil then
		ui.text(key, text)
	end
end

-- Up/down arrows as an authored pixel key cap (gold, with the 1 px black drop), not a font glyph.
local ARROW_UP = { "..#..", ".###.", "#####", "..#..", "..#..", "..#.." }
local function arrows(downOnly: boolean?): { any }
	local items: { any } = {}
	for pass = 1, 2 do
		local ink, dy = if pass == 1 then "#000000" else "#f4d35e", if pass == 1 then 1 else 0
		for r, row in ARROW_UP do
			for c = 1, 5 do
				if string.sub(row, c, c) == "#" then
					local x = c - 1
					if downOnly then
						items[#items + 1] = { "rect", x, 2 + (6 - r) + dy, 1, 1, fill = ink }
					else
						items[#items + 1] = { "rect", x, 2 + r - 1 + dy, 1, 1, fill = ink }
						items[#items + 1] = { "rect", 6 + x, 2 + (6 - r) + dy, 1, 1, fill = ink }
					end
				end
			end
		end
	end
	return items
end

-- A 5x3 pixel triangle (Menu Lavender) for the "more games" counts.
local function triangle(up: boolean): { any }
	local items: { any } = {}
	for r = 0, 2 do
		local y = if up then 2 + r else 4 - r
		items[#items + 1] = { "rect", 2 - r, y, 1 + 2 * r, 1, fill = "#d8d4e8" }
	end
	return items
end

-- Clickable elements, by element key: the key name a click on each dispatches (rebuilt with them).
local pillKeys: { [string]: string } = {}

local function keyPill(ui, key: string, parent: string, cap: string, label: string, extra: string?, press: string?)
	el(ui, key, parent, "div", "lc-k" .. (if extra then " " .. extra else "") .. (if press then " lc-act" else ""))
	if press then
		pillKeys[key] = press
		ui.bind(key, "click")
	end
	if cap == "updown" or cap == "down" then
		el(ui, key .. "/c", key, "div", if cap == "down" then "lc-arw lc-arw1" else "lc-arw")
		ui.canvas(key .. "/c", scaled(arrows(cap == "down")))
	else
		el(ui, key .. "/c", key, "span", "lc-kc", cap)
	end
	el(ui, key .. "/t", key, "span", "", " " .. label)
end

local function entry(): Entry
	return list[focus]
end

-- Is the host making or opening this entry right now?
local function busy(e: Entry?): boolean
	local p = pending()
	if p == nil then
		return false
	end
	if e == nil then
		return p.op == "new"
	end
	return p.key == e.id
end

local function nameError(): string?
	local code = m.nameError
	if code == nil then
		return nil
	end
	return NAME_ERRORS[code] or "Couldn't make it."
end

local function folderShown(): string
	local dir = m.gamesDir or "~/Plunge"
	return tail(dir .. "/" .. (if name == "" then "…" else slug(name)), FIELD_CHARS)
end

-- The parts that change with state.
local function drawList(ui)
	ui.remove("list")
	el(ui, "list", "game", "div", "lc-list")
	if screen == "home" then
		for gi, g in groups do
			local hk = "h" .. gi
			local above, below = 0, 0
			if g.rows then
				above = g.top - g.from
				below = math.max(0, g.last - (g.top + (g.rows :: number) - 1))
			end
			if above + below == 0 then
				el(ui, hk, "list", "div", "lc-h" .. (if gi > 1 then " lc-gap" else ""), g.title)
			else
				-- More games than fit: how many sit above and below, each a click away.
				el(ui, hk, "list", "div", "lc-h lc-hx" .. (if gi > 1 then " lc-gap" else ""))
				el(ui, hk .. "/t", hk, "span", "", g.title)
				el(ui, hk .. "/m", hk, "span", "lc-mores")
				for _, side in { "up", "down" } do
					local n = if side == "up" then above else below
					if n > 0 then
						local mk = hk .. "/m/" .. side
						el(ui, mk, hk .. "/m", "span", "lc-more lc-act")
						el(ui, mk .. "/a", mk, "span", "lc-tri")
						ui.canvas(mk .. "/a", scaled(triangle(side == "up")))
						el(ui, mk .. "/n", mk, "span", "", tostring(n) .. " more")
						pillKeys[mk] = (if side == "up" then "MoreUp" else "MoreDown") .. gi
						ui.bind(mk, "click")
					end
				end
			end
			for i = g.from, g.to do
				local e = list[i]
				if not shown(i) then
					continue
				end
				local key = "r/" .. e.id
				el(ui, key, "list", "div", "lc-r" .. (if i == focus then " lc-on" else ""))
				ui.bind(key, "click")
				el(ui, key .. "/l", key, "span", "", e.label)
				local failed = e.kind == "agent" and m.copyFailed
				local badge = if e.kind == "agent" and m.copied then "copied"
					elseif failed then "failed"
					elseif busy(e) and not e.errAt then "building"
					else e.badge
				if badge then
					el(ui, key .. "/b", key, "span", "lc-b" .. (if e.errAt or failed then " lc-err" else ""), badge)
				end
			end
		end
	elseif screen == "starter" then
		el(ui, "h1", "list", "div", "lc-h", "PICK A STARTER")
		for i, kind in art.STARTERS do
			local key = "r/" .. kind
			el(ui, key, "list", "div", "lc-r" .. (if i == starterIdx then " lc-on" else ""))
			ui.bind(key, "click")
			el(ui, key .. "/l", key, "span", "", STARTERS[kind].label)
		end
	elseif screen == "name" then
		local making = busy(nil)
		el(ui, "h1", "list", "div", "lc-h", "NAME IT")
		el(ui, "field", "list", "div", "lc-r lc-on lc-field")
		el(ui, "field/t", "field", "span", "", name)
		if not making then
			el(ui, "field/c", "field", "span", "lc-caret")
		end
		el(ui, "folder", "list", "div", "lc-small lc-act", folderShown())
		if not making then
			pillKeys.folder = "ArrowDown"
			ui.bind("folder", "click")
		end
		local err = nameError()
		if err and not making then
			el(ui, "nerr", "list", "div", "lc-small lc-bad", err)
		end
	else
		el(ui, "h1", "list", "div", "lc-h", "GAMES GO IN")
		el(ui, "field", "list", "div", "lc-r lc-on lc-field")
		el(ui, "field/t", "field", "span", "", tail(folder, FIELD_CHARS - 1))
		el(ui, "field/c", "field", "span", "lc-caret")
		el(ui, "folder", "list", "div", "lc-small", "New games land here.")
		local code = m.folderError
		if code then
			el(ui, "ferr", "list", "div", "lc-small lc-bad", FOLDER_ERRORS[code] or "Can't use that folder.")
		end
	end
end

local function drawPreview(ui)
	ui.remove("pvx")
	el(ui, "pvx", "pv", "div", "lc-pvx")
	local items: { any }
	local function namePill(text: string)
		el(ui, "pvx/n", "pvx", "div", "lc-name")
		el(ui, "pvx/n/p", "pvx/n", "div", "lc-name-pill", text)
	end
	local function lines(rows: { any })
		el(ui, "pvx/l", "pvx", "div", "lc-lines")
		for i, row in rows do
			local text, cmd = row, false
			if type(row) == "table" then
				text, cmd = row[1], row[2]
			end
			el(ui, "pvx/l/" .. i, "pvx/l", "div", if cmd then "lc-cmd" else "", text)
		end
	end
	if screen == "home" then
		local e = entry()
		if e.kind == "demo" then
			items = if e.shot then art.shot(e.shot :: string) else art.page()
		elseif e.kind == "friend" then
			items = art.full("blank")
			namePill(e.label)
		elseif e.kind == "own" then
			items = art.full(e.starter :: string)
			if e.errAt then
				el(ui, "pvx/e", "pvx", "div", "lc-center")
				el(ui, "pvx/e/p", "pvx/e", "div", "lc-panel")
				el(ui, "pvx/e/p/at", "pvx/e/p", "div", "lc-at", e.errAt)
				for i, line in wrap(e.err or "", MSG_CHARS, 3) do
					el(ui, "pvx/e/p/m" .. i, "pvx/e/p", "div", "", line)
				end
			else
				namePill(e.label)
			end
		elseif e.kind == "new" then
			items = art.thumbs()
			local t = art.THUMB
			for i, kind in art.STARTERS do
				local c, r = (i - 1) % 2, (i - 1) // 2
				local key = "pvx/t" .. i
				el(ui, key, "pvx", "div", "lc-tl", string.lower(STARTERS[kind].label))
				ui.attr(key, "--x", tostring(c * (t.w + t.gap) + 2))
				ui.attr(key, "--y", tostring(r * (t.h + t.gap) + t.h - 10))
			end
		elseif e.kind == "tutorial" then
			items = art.page()
			lines(TUTORIAL)
		else
			items = art.page()
			lines(m.prompt or {})
		end
	else
		local kind = art.STARTERS[starterIdx]
		items = art.full(kind)
		if screen ~= "starter" and string.find(name, "%S") then
			namePill(name)
		end
	end
	ui.canvas("pvc", scaled(items))
end

local function progress(label: string): string
	return "Building " .. label .. string.sub("...", 1, dots) .. string.rep(" ", 3 - dots)
end

local function drawCaption(ui)
	ui.remove("cap")
	el(ui, "cap", "game", "div", "lc-cap")
	if m.problem and screen ~= "folder" then
		-- A CLI or Tern problem: one line naming it, and the command that says what to do.
		el(ui, "cap/t", "cap", "div", "lc-pill lc-bad")
		el(ui, "cap/t/a", "cap/t", "span", "", m.problem .. ". Try ")
		el(ui, "cap/t/b", "cap/t", "span", "", "plunge doctor")
		return
	end
	local icon: { any }?, text: string
	local bad = false
	if screen == "home" then
		local e = entry()
		icon = e.icon
		if busy(e) then
			text = progress(e.label)
		elseif e.kind == "agent" and m.copied then
			text = "Prompt copied. Paste away."
		elseif e.kind == "agent" and m.copyFailed then
			bad = true
			text = "The copy failed. Try again."
		else
			text = e.caption or ""
		end
	else
		local st = STARTERS[art.STARTERS[starterIdx]]
		icon = st.icon
		if screen == "name" and busy(nil) then
			text = progress(slug(name))
		elseif screen == "name" then
			text = "Game here, code beside it."
		elseif screen == "folder" then
			text = "Where your games live."
		else
			text = st.caption
		end
	end
	if icon then
		el(ui, "cap/i", "cap", "div", "lc-ic")
		ui.canvas("cap/i", scaled(art.icon(icon[1], icon[2])))
	end
	el(ui, "cap/t", "cap", "div", if bad then "lc-pill lc-bad" else "lc-pill", text)
end

local function drawActions(ui)
	ui.remove("acts")
	el(ui, "acts", "game", "div", "lc-acts")
	ui.remove("hl")
	ui.remove("hr")
	if screen == "home" then
		local e = entry()
		if e.errAt then
			keyPill(ui, "acts/e", "acts", "E", "edit to fix", nil, "e")
		elseif e.kind == "new" then
			keyPill(ui, "acts/n", "acts", "Enter", "new game", nil, "Enter")
		elseif not busy(e) then
			local verb = if e.kind == "tutorial" then "read" elseif e.kind == "agent" then "copy prompt" else "play"
			keyPill(ui, "acts/a", "acts", "Enter", verb, nil, "Enter")
			if e.kind == "own" then
				keyPill(ui, "acts/e", "acts", "E", "edit", nil, "e")
			end
		end
		if e.kind ~= "new" then
			keyPill(ui, "acts/n", "acts", "N", "new game", nil, "n")
		end
		keyPill(ui, "hl", "game", "updown", "pick a game", "lc-hint lc-hint-l")
		keyPill(ui, "hr", "game", "Esc", "close", "lc-hint lc-hint-r", "Escape")
	elseif screen == "starter" then
		keyPill(ui, "acts/a", "acts", "Enter", "next", nil, "Enter")
		keyPill(ui, "hl", "game", "updown", "pick a starter", "lc-hint lc-hint-l")
		keyPill(ui, "hr", "game", "Esc", "back", "lc-hint lc-hint-r", "Escape")
	elseif screen == "name" then
		if not busy(nil) then
			keyPill(ui, "acts/a", "acts", "Enter", "create", nil, "Enter")
			keyPill(ui, "acts/f", "acts", "down", "folder", nil, "ArrowDown")
			el(ui, "hl", "game", "div", "lc-k lc-hint lc-hint-l", "type a name")
		end
		keyPill(ui, "hr", "game", "Esc", "back", "lc-hint lc-hint-r", "Escape")
	else
		keyPill(ui, "acts/a", "acts", "Enter", "keep", nil, "Enter")
		el(ui, "hl", "game", "div", "lc-k lc-hint lc-hint-l", "type a folder")
		keyPill(ui, "hr", "game", "Esc", "back", "lc-hint lc-hint-r", "Escape")
	end
end

-- Plunge updated itself to a new release (the launcher's update check, which reloads the launcher): a note
-- by the logo naming the version.
local function drawNews(ui)
	ui.remove("news")
	if m.plungeVersion then
		el(ui, "news", "game", "div", "lc-news", "Plunge " .. tostring(m.plungeVersion))
	end
end

local function stateLabel(): string
	if screen == "home" then
		local e = entry()
		local id = e.slug or string.gsub(e.id, "^[dg]:", "")
		return "home:" .. id .. (if m.copied and e.kind == "agent" then ":copied" else "")
	elseif screen == "starter" then
		return "starter:" .. art.STARTERS[starterIdx]
	elseif screen == "folder" then
		return "folder:" .. folder
	end
	return "name:" .. name
end

-- Status for scenarios (`plugins expect` cannot see bundle text): every request the launcher caused, what
-- the host is doing, and each own game's state.
local function mirror(ui)
	local p = pending()
	local games: { string } = {}
	for _, g in (m.games or {}) :: { any } do
		games[#games + 1] = (g.slug or g.key) .. ":" .. (g.status or "?")
	end
	local e = if screen == "home" then entry() else nil
	ui.attr("root", "data-v", stateLabel())
	ui.attr("root", "data-request", m.request or "")
	ui.attr("root", "data-request-n", tostring(m.requestN or 0))
	ui.attr("root", "data-request-ok", m.requestOk or "")
	ui.attr("root", "data-status", if p then p.op .. ":" .. p.stage else "idle")
	ui.attr("root", "data-problem", m.problem or "")
	ui.attr("root", "data-problem-detail", m.problemDetail or "")
	ui.attr("root", "data-name-error", m.nameError or "")
	ui.attr("root", "data-folder-error", m.folderError or "")
	ui.attr("root", "data-games-dir", m.gamesDir or "")
	ui.attr("root", "data-games", table.concat(games, ","))
	ui.attr("root", "data-listed", if m.listed then "1" else "0")
	-- Set only once this VM's host half fetched a list (`data-listed` is also set by the list cached in kv).
	ui.attr("root", "data-listed-fresh", if (m.listGen or 0) > 0 then "1" else "0")
	ui.attr("root", "data-list-gen", tostring(m.listGen or 0))
	ui.attr("root", "data-declined", tostring(m.declines or 0))
	ui.attr("root", "data-placement", m.placement or "")
	ui.attr("root", "data-restored", if m.restored then "1" else "0")
	ui.attr("root", "data-err", if e and e.errAt then e.errAt else "")
	local friends: { string } = {}
	for _, f in (m.friends or {}) :: { any } do
		friends[#friends + 1] = tostring(f.id)
	end
	ui.attr("root", "data-friends", table.concat(friends, ","))
	local updated: { string } = if m.plungeVersion then { "plunge@" .. tostring(m.plungeVersion) } else {}
	for _, f in (m.friends or {}) :: { any } do
		if f.updated then
			updated[#updated + 1] = tostring(f.id)
		end
	end
	ui.attr("root", "data-updated", table.concat(updated, ","))
	ui.attr("root", "data-own-window", if own and own.last >= own.from
		then string.format("%d-%d/%d", own.top - own.from + 1, math.min(own.last, own.top + ROWS - 1) - own.from + 1,
			own.last - own.from + 1)
		else "")
	ui.attr("root", "data-copy", if m.copied then "copied" elseif m.copyFailed then "failed" else "")
end

local function render(ui)
	pillKeys = {}
	drawList(ui)
	drawPreview(ui)
	drawCaption(ui)
	drawActions(ui)
	drawNews(ui)
	mirror(ui)
end

-- The signature move: the new picture is already drawn; one frame of blank glass sits over it.
local function blink(ui)
	if blinkTimer then
		ui.cancel(blinkTimer :: number)
	end
	ui.classes("pv", "lc-pv lc-blink")
	blinkTimer = ui.after(BLINK_MS, function(u)
		blinkTimer = nil
		u.classes("pv", "lc-pv")
	end)
end

-- While the host builds, the caption's dots count up (after an action only; nothing waits before one).
local function tick(ui)
	if pending() and ticker == nil then
		dots = 0
		ticker = ui.every(350, function(u)
			dots = (dots + 1) % 4
			drawCaption(u)
		end)
	elseif pending() == nil and ticker then
		ui.cancel(ticker :: number)
		ticker = nil
	end
end

local function drawStage(ui)
	ui.canvas("bg", scaled(art.stage()))
end

-- Pane fit: the largest whole scale that fits, centred on whole CSS px.
local paneW, paneH = 0, 0
local function measure(ui, w: number, h: number): boolean
	w, h = math.floor(w), math.floor(h)
	if w == paneW and h == paneH then
		return false
	end
	paneW, paneH = w, h
	s = math.max(1, math.floor(math.min(w / VW, h / VH)))
	ui.attr("game", "--s", tostring(s))
	ui.attr("game", "--ox", math.max(0, (w - VW * s) // 2) .. "px")
	ui.attr("game", "--oy", math.max(0, (h - VH * s) // 2) .. "px")
	ui.attr("pv", "--f", `retro({s}px 12 .3) crt(.25 .3 .3)`)
	ui.attr("root", "data-fit", `{w}x{h}@{s}`)
	return true
end

local function arm(ui)
	ui.scroll("probe-grow", FAR, FAR)
	ui.scroll("probe-shrink", FAR, FAR)
end

local function probe(ui, key: string, inner: string)
	el(ui, key, "root", "div", "lc-probe")
	el(ui, key .. "/in", key, "div", inner)
	ui.bind(key, "scroll")
end

-- To the host: the screen state, then an action and its arguments, joined by "|" (names and folders
-- cannot hold one). `ui.send` only works inside an event handler, which is where this runs.
local function send(ui, op: string, a: string?, b: string?)
	local msg = table.concat({ screen, focusId, tostring(starterIdx), name, folder, op, a or "", b or "" }, "|")
	pcall(ui.send, "root", "act", msg)
end

local function moveFocus(ui, d: number)
	if screen == "home" then
		local f = math.clamp(focus + d, 1, #list)
		if f == focus then
			return
		end
		focus = f
		focusId = list[f].id
		moved = true
	elseif screen == "starter" then
		local f = math.clamp(starterIdx + d, 1, #art.STARTERS)
		if f == starterIdx then
			return
		end
		starterIdx = f
	else
		return
	end
	render(ui)
	blink(ui)
	send(ui, "ui")
end

local function goScreen(ui, to: string, op: string?)
	screen = to
	render(ui)
	blink(ui)
	send(ui, op or "ui")
end

-- E: an own game's code opens beside it (a broken game's at the failing line).
local function edit(ui)
	local e = entry()
	if screen ~= "home" or e.kind ~= "own" or busy(e) then
		return
	end
	send(ui, if e.errAt then "fix" else "edit", e.id)
end

local function enter(ui)
	if screen == "starter" then
		goScreen(ui, "name")
		return
	elseif screen == "name" then
		if busy(nil) then
			return
		end
		if slug(name) == "" then
			send(ui, "noname") -- nothing to ask the CLI: the host only shows the error
			return
		end
		send(ui, "new", art.STARTERS[starterIdx], name)
		return
	elseif screen == "folder" then
		send(ui, if string.find(folder, "%S") then "folder" else "nofolder", folder)
		return
	end
	local e = entry()
	if e.kind == "new" then
		goScreen(ui, "starter")
	elseif e.kind == "agent" then
		send(ui, "copy")
	elseif e.kind == "tutorial" then
		send(ui, "tutorial")
	elseif e.errAt then
		edit(ui) -- a broken game has nothing to play: Enter (or a click) takes its one recovery, Edit
	elseif not busy(e) then
		send(ui, "play", e.id)
	end
end

local function onKey(ui, k: string)
	local more, gi = string.match(k, "^More(%a+)(%d+)$")
	if screen == "home" and more then
		local g = groups[tonumber(gi) :: number]
		local target = if more == "Up" then g.top - 1 else g.top + (g.rows :: number)
		if target >= g.from and target <= g.last then
			moveFocus(ui, target - focus)
		end
	elseif screen == "folder" and k == "ArrowUp" then
		goScreen(ui, "name")
	elseif screen == "name" and k == "ArrowDown" and not busy(nil) then
		folder = m.gamesDir or ""
		goScreen(ui, "folder")
	elseif k == "ArrowDown" then
		moveFocus(ui, 1)
	elseif k == "ArrowUp" then
		moveFocus(ui, -1)
	elseif k == "Enter" then
		enter(ui)
	elseif k == "Escape" then
		if screen == "folder" then
			goScreen(ui, "name")
		elseif screen == "name" then
			goScreen(ui, if busy(nil) then "home" else "starter", if busy(nil) then "cancel" else nil)
		elseif screen == "starter" then
			goScreen(ui, "home")
		else
			send(ui, "close")
		end
	elseif screen == "name" and not busy(nil) then
		if k == "Backspace" then
			name = string.sub(name, 1, -2)
			render(ui)
			send(ui, "ui")
		elseif #k == 1 and string.find(k, "^[%w%s%-_]$") and #name < NAME_MAX then
			name ..= k
			render(ui)
			send(ui, "ui")
		end
	elseif screen == "folder" then
		if k == "Backspace" then
			folder = string.sub(folder, 1, -2)
			render(ui)
			send(ui, "ui")
		elseif #k == 1 and string.byte(k) >= 32 and k ~= "|" and #folder < FOLDER_MAX then
			folder ..= k
			render(ui)
			send(ui, "ui")
		end
	elseif screen == "home" and (k == "n" or k == "N") then
		goScreen(ui, "starter")
	elseif screen == "home" and (k == "e" or k == "E") then
		edit(ui)
	end
end

-- The host steers the screen when an action finishes (after New: home, on the new game).
local function steer(model: Model)
	local go = model.go
	if type(go) ~= "table" or (go.n or 0) <= goSeen then
		return
	end
	goSeen = go.n
	if go.screen then
		screen = go.screen
	end
	if go.focus then
		focusId = go.focus
		moved = true
	end
end

local function restore(model: Model)
	local u = model.ui
	if type(u) ~= "table" then
		return
	end
	screen = u.screen or "home"
	focusId = u.focus or ""
	moved = focusId ~= ""
	starterIdx = math.clamp(math.floor(tonumber(u.starter) or 1), 1, #art.STARTERS)
	name = u.name or ""
	folder = u.folder or ""
end

return {
	mount = function(ui, model: Model)
		m = model or {}
		restore(m)
		local go: any = m.go
		goSeen = if type(go) == "table" then go.n or 0 else 0
		focusSeen = m.focusN or 0
		buildList()
		el(ui, "root", "", "div", "lc-root")
		ui.attr("root", "tabindex", "0")
		probe(ui, "probe-grow", "lc-probe-huge")
		probe(ui, "probe-shrink", "lc-probe-double")
		el(ui, "game", "root", "div", "lc-game")
		el(ui, "bg", "game", "div", "lc-cv")
		el(ui, "logo", "game", "div", "lc-logo", "PLUNGE")
		el(ui, "frame", "game", "div", "lc-frame")
		el(ui, "pv", "frame", "div", "lc-pv")
		el(ui, "pvc", "pv", "div", "lc-cv lc-pvc")
		el(ui, "flash", "pv", "div", "lc-flash")
		el(ui, "flash/l", "flash", "div", "lc-flash-line")
		measure(ui, VW, VH)
		drawStage(ui)
		render(ui)
		tick(ui)
		ui.bind("root", "keydown")
		ui.focus("root")
		arm(ui)
		ui.attr("root", "data-loaded", "1")
	end,
	update = function(ui, model: Model)
		local before = list[focus].id
		if (model.focusN or 0) ~= focusSeen then -- the pane took focus again: take the keys back
			focusSeen = model.focusN or 0
			ui.focus("root")
			ui.attr("root", "data-refocused", tostring(focusSeen))
		end
		m = model or {}
		steer(m)
		buildList()
		render(ui)
		tick(ui)
		if list[focus].id ~= before then
			blink(ui)
		end
	end,
	event = function(ui, ev)
		if ev.ev == "keydown" then
			local k = tostring(ev.value)
			if ev.primary or ev.secondary then
				return -- ⌘/⌃ chords belong to Tern
			end
			if ev.shift and #k == 1 then
				k = string.upper(k)
			end
			onKey(ui, k)
		elseif ev.ev == "scroll" then
			if measure(ui, ev.clientWidth or 0, ev.clientHeight or 0) then
				arm(ui)
				drawStage(ui)
				render(ui)
			end
		elseif ev.ev == "click" then
			local press = pillKeys[ev.key or ""]
			if press then
				onKey(ui, press)
				return
			end
			local id = string.match(ev.key or "", "^r/(.+)$")
			if id == nil then
				return
			end
			if screen == "home" then
				for i, e in list do
					if e.id == id then
						if i == focus then
							enter(ui)
						else
							moveFocus(ui, i - focus)
						end
						return
					end
				end
			elseif screen == "starter" then
				for i, kind in art.STARTERS do
					if kind == id then
						if i == starterIdx then
							enter(ui)
						else
							moveFocus(ui, i - starterIdx)
						end
						return
					end
				end
			end
		end
	end,
}
