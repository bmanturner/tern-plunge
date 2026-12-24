--!strict
-- Plunge launcher mock: list and preview on a 320x180 virtual stage at a whole-number scale, CRT glass on.
-- Static data, no linking or building: Enter shows a one-line "would ..." toast instead.
-- Keys: Up/Down move, Enter acts, E edit (own games), N new game, Esc back/close, typing names a game.
-- F9 (mock only) swaps the first-run data for a returning user's.
local art = require("art")

local VW, VH = 320, 180
local FAR = 1e7
local BLINK_MS = 17 -- one frame at 60 Hz

type Entry = {
	id: string,
	label: string,
	kind: string, -- demo | own | new | tutorial | agent
	icon: { any },
	badge: string?,
	caption: string?,
	shot: string?, -- preview image (demos)
	starter: string?, -- own games
	errAt: string?, -- own game that failed to build: where
	err: string?, -- and what
}

local STARTERS = {
	blank = { label = "Blank", caption = "An empty screen, one sprite.", icon = { "platformer", 6 } },
	topdown = { label = "Top-down", caption = "Walk a room, open a chest.", icon = { "dungeon", 97 } },
	platformer = { label = "Platformer", caption = "Run, jump, grab the coins.", icon = { "platformer", 151 } },
	tiny = { label = "Tiny", caption = "160x90 pixels, 16 colors.", icon = { "dungeon", 114 } },
}

local PLAY: { Entry } = {
	{ id = "dungeon", label = "Plunge Dungeon", kind = "demo", icon = { "dungeon", 108 },
		caption = "Three rooms, one way out.", shot = "shot-dungeon" },
	{ id = "platformer", label = "Plunge Platformer", kind = "demo", icon = { "platformer", 10 },
		caption = "Run, jump, mind the gap.", shot = "shot-platformer" },
	{ id = "gallery", label = "Feature gallery", kind = "demo", icon = { "dungeon", 89 }, badge = "25 pages",
		caption = "Every feature, one page each.", shot = "shot-gallery" },
}
local OWN: { Entry } = {
	{ id = "moon", label = "Moon Miner", kind = "own", starter = "platformer", icon = {},
		caption = "played 2 h ago" },
	{ id = "slime", label = "Slime Garden", kind = "own", starter = "topdown", icon = {}, badge = "error",
		caption = "played yesterday", errAt = "main.luau:42", err = "unknown field 'speeed'" },
	{ id = "tinytest", label = "tiny-test", kind = "own", starter = "tiny", icon = {},
		caption = "played 3 days ago" },
}
local NEW: Entry = { id = "new", label = "+ New game", kind = "new", icon = { "dungeon", 117 }, badge = "4 starters",
	caption = "Pick a starter, name it, play." }
local LEARN: { Entry } = {
	{ id = "tutorial", label = "First game in 10 minutes", kind = "tutorial", icon = { "platformer", 86 },
		caption = "From zero to your own game." },
	{ id = "agent", label = "Ask your agent", kind = "agent", icon = { "dungeon", 84 }, badge = "copy",
		caption = "A prompt to hand your agent." },
}
for _, g in OWN do
	local s = STARTERS[g.starter :: string]
	g.icon = s.icon
end

local TUTORIAL = {
	{ "1. Make a game", false },
	{ "   plunge new moon-miner", true },
	{ "2. Play it beside your code", false },
	{ "   plunge play moon-miner", true },
	{ "3. Change one number", false },
	{ "4. Save. It reloads, still", false },
	{ "   running.", false },
}
local PROMPT = {
	"You're helping me make a small",
	"game with Plunge: pixel games",
	"that run in a Tern pane.",
	"1. plunge new NAME",
	"2. plunge play NAME",
	"3. edit main.luau; it reloads",
	"4. plunge test NAME",
	"Keep it small enough to finish.",
}

-- State.
local returning = false
local screen = "home" -- home | starter | name
local list: { Entry } = {}
local groups: { { title: string, from: number, to: number } } = {}
local focus = 1
local starterIdx = 1
local name = ""
local toast: string? = nil
local copied = false
local s = 1
local blinkTimer: number? = nil

local function buildList()
	list, groups = {}, {}
	local function group(title: string, entries: { Entry })
		local from = #list + 1
		for _, e in entries do
			list[#list + 1] = e
		end
		groups[#groups + 1] = { title = title, from = from, to = #list }
	end
	group("PLAY", PLAY)
	local yours: { Entry } = {}
	if returning then
		for _, g in OWN do
			yours[#yours + 1] = g
		end
	end
	yours[#yours + 1] = NEW
	group("YOURS", yours)
	group("LEARN", LEARN)
	focus = if returning then #PLAY + 1 else 1
end

local function scaled(items: { any }): { any }
	return { { "transform", { s, 0, 0, s, 0, 0 }, items } }
end

local function slug(text: string): string
	local out = string.lower(text)
	out = string.gsub(out, "[%s_]+", "-")
	out = string.gsub(out, "[^%w%-]", "")
	return out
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
local function arrows(): { any }
	local items: { any } = {}
	for pass = 1, 2 do
		local ink, dy = if pass == 1 then "#000000" else "#f4d35e", if pass == 1 then 1 else 0
		for r, row in ARROW_UP do
			for c = 1, 5 do
				if string.sub(row, c, c) == "#" then
					local x = c - 1
					items[#items + 1] = { "rect", x, 2 + r - 1 + dy, 1, 1, fill = ink }
					items[#items + 1] = { "rect", 6 + x, 2 + (6 - r) + dy, 1, 1, fill = ink }
				end
			end
		end
	end
	return items
end

-- Clickable pills, by element key: the key name a click on each dispatches (rebuilt with the pills).
local pillKeys: { [string]: string } = {}

local function keyPill(ui, key: string, parent: string, cap: string, label: string, extra: string?, press: string?)
	el(ui, key, parent, "div", "lc-k" .. (if extra then " " .. extra else "") .. (if press then " lc-act" else ""))
	if press then
		pillKeys[key] = press
		ui.bind(key, "click")
	end
	if cap == "updown" then
		el(ui, key .. "/c", key, "div", "lc-arw")
		ui.canvas(key .. "/c", scaled(arrows()))
	else
		el(ui, key .. "/c", key, "span", "lc-kc", cap)
	end
	el(ui, key .. "/t", key, "span", "", " " .. label)
end

-- The parts that change with state.
local function drawList(ui)
	ui.remove("list")
	el(ui, "list", "game", "div", "lc-list")
	if screen == "home" then
		for gi, g in groups do
			el(ui, "h" .. gi, "list", "div", "lc-h" .. (if gi > 1 then " lc-gap" else ""), g.title)
			for i = g.from, g.to do
				local e = list[i]
				local key = "r/" .. e.id
				el(ui, key, "list", "div", "lc-r" .. (if i == focus then " lc-on" else ""))
				ui.bind(key, "click")
				el(ui, key .. "/l", key, "span", "", e.label)
				local badge = if e.kind == "agent" and copied then "copied" else e.badge
				if badge then
					el(ui, key .. "/b", key, "span", "lc-b" .. (if e.err then " lc-err" else ""), badge)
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
	else
		el(ui, "h1", "list", "div", "lc-h", "NAME IT")
		el(ui, "field", "list", "div", "lc-r lc-on lc-field")
		el(ui, "field/t", "field", "span", "", name)
		el(ui, "field/c", "field", "span", "lc-caret")
		el(ui, "folder", "list", "div", "lc-small", "~/Plunge/" .. (if name == "" then "…" else slug(name)))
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
		local e = list[focus]
		if e.kind == "demo" then
			items = art.shot(e.shot :: string)
		elseif e.kind == "own" then
			items = art.full(e.starter :: string)
			if e.err then
				el(ui, "pvx/e", "pvx", "div", "lc-center")
				el(ui, "pvx/e/p", "pvx/e", "div", "lc-panel")
				el(ui, "pvx/e/p/at", "pvx/e/p", "div", "lc-at", e.errAt)
				el(ui, "pvx/e/p/m", "pvx/e/p", "div", "", e.err)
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
			lines(PROMPT)
		end
	else
		local kind = art.STARTERS[starterIdx]
		items = art.full(kind)
		if screen == "name" then
			namePill(if name == "" then " " else name)
		end
	end
	ui.canvas("pvc", scaled(items))
end

local function drawCaption(ui)
	ui.remove("cap")
	el(ui, "cap", "game", "div", "lc-cap")
	local icon: { any }?, text: string
	if toast then
		icon, text = nil, toast :: string
	elseif screen == "home" then
		local e = list[focus]
		icon = e.icon
		text = if e.kind == "agent" and copied then "Prompt copied. Paste away." else e.caption :: string
	else
		local st = STARTERS[art.STARTERS[starterIdx]]
		icon = st.icon
		text = if screen == "name" then "Game here, code beside it." else st.caption
	end
	if icon then
		el(ui, "cap/i", "cap", "div", "lc-ic")
		ui.canvas("cap/i", scaled(art.icon(icon[1], icon[2])))
	end
	el(ui, "cap/t", "cap", "div", "lc-pill", text)
end

local function drawActions(ui)
	ui.remove("acts")
	el(ui, "acts", "game", "div", "lc-acts")
	ui.remove("hl")
	ui.remove("hr")
	pillKeys = {}
	if screen == "home" then
		local e = list[focus]
		if e.err then
			keyPill(ui, "acts/e", "acts", "E", "edit to fix", nil, "e")
		elseif e.kind == "new" then
			keyPill(ui, "acts/n", "acts", "Enter", "new game", nil, "Enter")
		else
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
	else
		keyPill(ui, "acts/a", "acts", "Enter", "create", nil, "Enter")
		el(ui, "hl", "game", "div", "lc-k lc-hint lc-hint-l", "type a name")
		keyPill(ui, "hr", "game", "Esc", "back", "lc-hint lc-hint-r", "Escape")
	end
end

local function stateLabel(): string
	if screen == "home" then
		local e = list[focus]
		return "home:" .. e.id .. (if copied and e.kind == "agent" then ":copied" else "")
			.. (if toast then ":toast" else "")
	elseif screen == "starter" then
		return "starter:" .. art.STARTERS[starterIdx]
	end
	return "name:" .. name
end

local function render(ui)
	drawList(ui)
	drawPreview(ui)
	drawCaption(ui)
	drawActions(ui)
	ui.attr("root", "data-v", stateLabel())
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

local function moveFocus(ui, d: number)
	if screen == "home" then
		local f = math.clamp(focus + d, 1, #list)
		if f == focus then
			return
		end
		focus = f
	elseif screen == "starter" then
		local f = math.clamp(starterIdx + d, 1, #art.STARTERS)
		if f == starterIdx then
			return
		end
		starterIdx = f
	else
		return
	end
	toast = nil
	render(ui)
	blink(ui)
end

local function goScreen(ui, to: string)
	screen = to
	toast = nil
	render(ui)
	blink(ui)
end

-- E: an own game's code opens beside the pane; a broken game's opens at the failing line.
local function edit(ui)
	local e = list[focus]
	if screen ~= "home" or e.kind ~= "own" then
		return
	end
	toast = if e.errAt then "would open " .. e.errAt .. " beside" else "would open main.luau beside"
	render(ui)
end

local function enter(ui)
	if screen == "starter" then
		goScreen(ui, "name")
		return
	elseif screen == "name" then
		if slug(name) ~= "" then
			toast = "would make " .. slug(name) .. " here"
			render(ui)
		end
		return
	end
	local e = list[focus]
	if e.kind == "new" then
		goScreen(ui, "starter")
		return
	elseif e.kind == "agent" then
		copied = true
		toast = nil
	elseif e.err then
		edit(ui) -- a broken game has nothing to play: Enter (or a click) takes its one recovery, Edit
		return
	elseif e.kind == "tutorial" then
		toast = "would open the tutorial beside"
	else
		toast = "would open " .. e.label .. " here"
	end
	render(ui)
end

local function onKey(ui, k: string)
	if k == "ArrowDown" then
		moveFocus(ui, 1)
	elseif k == "ArrowUp" then
		moveFocus(ui, -1)
	elseif k == "Enter" then
		enter(ui)
	elseif k == "Escape" then
		if screen == "name" then
			goScreen(ui, "starter")
		elseif screen == "starter" then
			goScreen(ui, "home")
		else
			toast = "would close the launcher here"
			render(ui)
		end
	elseif k == "F9" and screen == "home" then
		returning = not returning
		copied = false
		toast = nil
		buildList()
		render(ui)
		blink(ui)
	elseif screen == "name" then
		if k == "Backspace" then
			name = string.sub(name, 1, -2)
			render(ui)
		elseif #k == 1 and string.find(k, "^[%w%s%-_]$") and #name < 16 then
			name ..= k
			render(ui)
		end
	elseif screen == "home" and (k == "n" or k == "N") then
		goScreen(ui, "starter")
	elseif screen == "home" and (k == "e" or k == "E") then
		edit(ui)
	end
end

return {
	mount = function(ui, _model)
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
		ui.bind("root", "keydown")
		ui.focus("root")
		arm(ui)
		ui.attr("root", "data-loaded", "1")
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
					end
				end
			end
		end
	end,
}
