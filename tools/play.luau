--!strict
-- Agent playtesting: drives a Plunge game headless from command-line commands and prints one JSON
-- object per line, so an agent (or a person) can play, inspect and replay a game without Tern.
--
--   luau tools/play.luau -a <game> <command> [<command> …]        (run from the repo root)
--   luau tools/play.luau -a games/hello "press right" "steps 30" "snapshot @box.x"
--
-- <game> is the game's directory (its main.luau) or a module path, relative to the repo root.
-- Each argument is one command; `python3 tools/play.py` wraps this with "a; b; c" command lists,
-- regenerates the game's data modules first and reads and writes recording files.
-- See docs/engine/agents.md for every command.

local plunge = require("../engine/src/plunge")
local replay = require("../engine/src/replay")
local plaindata = require("../engine/src/plaindata")

local HELP = {
	"seed <n|text>            restart the game with this seed",
	"press <action|key>       press (applies at the next step)",
	"release <action|key>     release",
	"tap <action|key> [n]     press, run n steps (default 1), release",
	"pointer <x> <y> [down|up]  move the pointer; down/up presses/releases the primary button",
	"input <json>             a raw input event",
	"receive <json>           a message from the host side",
	"steps [n]                run n fixed steps (default 1)",
	"advance <ms>             feed real milliseconds (0..maxCatchUp steps)",
	"until <cond> [max]       step until cond holds, at most max steps (default 600)",
	"snapshot [path]          the state (or a part of it) as JSON",
	"frame [path]             the draw description (or a part of it)",
	"sounds                   audio lines sent since the last `sounds`",
	"messages                 other host messages sent since the last `messages`",
	"save                     the emulated host's save slots and the save feature's state",
	"store <slot> <json>      put data in an emulated save slot",
	"hash                     the state hash (what recordings compare)",
	"record [every]           restart and record (checkpoint hash every n steps, default 60)",
	"recording [file]         the recording so far as JSON (play.py writes it to file)",
	"replay <json>            restart and replay recording data (play.py reads files)",
	"verify                   run the rest of the replay and compare hashes",
	"help                     this list",
	"paths: dotted keys into the snapshot (state.score, entities.1.x); @name = the entity",
	"with that name (else the first of that kind): @hero.x. conditions: path, path=v, path!=v,",
	"path<n, path<=n, path>n, path>=n (e.g. until scene=gameover 1200)",
}

local function emit(value: { [string]: any })
	print(plaindata.json(value))
end

----------------------------------------------------------------------------------------------------
-- JSON decoding (the luau CLI has no JSON library)

local ESC: { [string]: string } = {
	['"'] = '"',
	["\\"] = "\\",
	["/"] = "/",
	b = "\b",
	f = "\f",
	n = "\n",
	r = "\r",
	t = "\t",
}

local function decode(s: string): any
	local pos = 1
	local function fail(msg: string)
		error(`JSON: {msg} at character {pos}`, 0)
	end
	local function ws()
		pos = string.find(s, "[^ \t\r\n]", pos) or #s + 1
	end
	local function str(): string
		pos += 1 -- the opening quote
		local parts: { string } = {}
		while true do
			local c = string.sub(s, pos, pos)
			if c == "" then
				fail("unterminated string")
			elseif c == '"' then
				pos += 1
				break
			elseif c == "\\" then
				local e = string.sub(s, pos + 1, pos + 1)
				if e == "u" then
					local code = tonumber(string.sub(s, pos + 2, pos + 5), 16)
					if code == nil then
						fail("bad \\u escape")
					end
					local cp = code :: number
					pos += 6
					if cp >= 0xD800 and cp <= 0xDBFF and string.sub(s, pos, pos + 1) == "\\u" then
						local lo = tonumber(string.sub(s, pos + 2, pos + 5), 16)
						if lo ~= nil and lo >= 0xDC00 and lo <= 0xDFFF then
							cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
							pos += 6
						end
					end
					table.insert(parts, utf8.char(cp))
				else
					local r = ESC[e]
					if r == nil then
						fail("bad escape")
					end
					table.insert(parts, r)
					pos += 2
				end
			else
				local j = string.find(s, '["\\]', pos)
				if j == nil then
					fail("unterminated string")
				end
				local stop = j :: number
				table.insert(parts, string.sub(s, pos, stop - 1))
				pos = stop
			end
		end
		return table.concat(parts)
	end
	local value: () -> any
	value = function(): any
		ws()
		local c = string.sub(s, pos, pos)
		if c == "{" then
			pos += 1
			local out: { [any]: any } = {}
			ws()
			if string.sub(s, pos, pos) == "}" then
				pos += 1
				return out
			end
			while true do
				ws()
				if string.sub(s, pos, pos) ~= '"' then
					fail("expected a key")
				end
				local k = str()
				ws()
				if string.sub(s, pos, pos) ~= ":" then
					fail("expected :")
				end
				pos += 1
				out[k] = value()
				ws()
				local d = string.sub(s, pos, pos)
				pos += 1
				if d == "}" then
					return out
				elseif d ~= "," then
					fail("expected , or }")
				end
			end
		elseif c == "[" then
			pos += 1
			local out: { any } = {}
			ws()
			if string.sub(s, pos, pos) == "]" then
				pos += 1
				return out
			end
			local n = 0
			while true do
				n += 1
				out[n] = value()
				ws()
				local d = string.sub(s, pos, pos)
				pos += 1
				if d == "]" then
					return out
				elseif d ~= "," then
					fail("expected , or ]")
				end
			end
		elseif c == '"' then
			return str()
		elseif string.sub(s, pos, pos + 3) == "true" then
			pos += 4
			return true
		elseif string.sub(s, pos, pos + 4) == "false" then
			pos += 5
			return false
		elseif string.sub(s, pos, pos + 3) == "null" then
			pos += 4
			return nil
		end
		local num = string.match(s, "^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
		local n = if num then tonumber(num) else nil
		if num == nil or n == nil then
			fail("unexpected text")
		end
		pos += #(num :: string)
		return n
	end
	local v = value()
	ws()
	if pos <= #s then
		fail("trailing text")
	end
	return v
end

----------------------------------------------------------------------------------------------------
-- Paths and conditions

local function key(seg: string): any
	return tonumber(seg) or seg
end

local function findEntity(snap: any, name: string): any
	if type(snap.entities) ~= "table" then
		return nil
	end
	for _, e in snap.entities do
		if e.name == name then
			return e
		end
	end
	for _, e in snap.entities do
		if e.kind == name then
			return e
		end
	end
	return nil
end

-- The value at a dotted path in `root` (a snapshot or frame). "@name" as the first segment is the
-- entity with that name (else the first of that kind).
local function resolve(root: any, path: string?): any
	if path == nil or path == "" then
		return root
	end
	local v = root
	local first = true
	for seg in string.gmatch(path :: string, "[^%.]+") do
		if type(v) ~= "table" then
			return nil
		end
		if first and string.sub(seg, 1, 1) == "@" then
			v = findEntity(root, string.sub(seg, 2))
		else
			local k = key(seg)
			local x = v[k]
			if x == nil and type(k) == "number" then
				x = v[seg]
			end
			v = x
		end
		first = false
	end
	return v
end

local function literal(text: string): any
	local n = tonumber(text)
	if n ~= nil then
		return n
	elseif text == "true" then
		return true
	elseif text == "false" then
		return false
	elseif text == "nil" or text == "null" then
		return nil
	end
	local q = string.match(text, '^"(.*)"$') or string.match(text, "^'(.*)'$")
	return q or text
end

-- A predicate on a snapshot: "path", "path=v", "path==v", "path!=v", "path~=v", "path<n", …
local function condition(source: string): (any) -> boolean
	local text = (string.gsub(source, "%s+", ""))
	local path, op, rhs = string.match(text, "^([^<>=!~]+)([<>=!~]=?)(.*)$")
	if path == nil then
		return function(snap: any): boolean
			local v = resolve(snap, text)
			return v ~= nil and v ~= false
		end
	end
	local want = literal(rhs :: string)
	local function equal(v: any): boolean
		if type(want) == "number" then
			return v == want
		end
		return v == want or (v ~= nil and want ~= nil and tostring(v) == tostring(want))
	end
	return function(snap: any): boolean
		local v = resolve(snap, path)
		if op == "=" or op == "==" then
			return equal(v)
		elseif op == "!=" or op == "~=" then
			return not equal(v)
		end
		if type(v) ~= "number" or type(want) ~= "number" then
			return false
		end
		if op == "<" then
			return v < want
		elseif op == "<=" then
			return v <= want
		elseif op == ">" then
			return v > want
		elseif op == ">=" then
			return v >= want
		end
		error(`until: unknown operator {tostring(op)}`, 0)
	end
end

----------------------------------------------------------------------------------------------------
-- The session

local args = { ... }
if #args == 0 then
	emit({ cmd = "usage", value = "luau tools/play.luau -a <game> <command>…", commands = HELP })
	return
end

local function modulePath(p: string): string
	p = (string.gsub(p, "\\", "/"))
	p = (string.gsub(p, "^%./", ""))
	p = (string.gsub(p, "/+$", ""))
	if string.sub(p, 1, 1) == "/" then
		error(`play: the game path must be relative to the repo root, got {p}`, 0)
	end
	if string.sub(p, -5) == ".luau" then
		return string.sub(p, 1, -6)
	end
	if string.match(p, "([^/]+)$") == "main" then
		return p
	end
	return p .. "/main"
end

local gameArg: string = args[1]
local mod = modulePath(gameArg)
local loaded = (require :: any)("../" .. mod)
if type(loaded) ~= "table" or type(loaded.step) ~= "function" then
	error(`play: {mod}.luau must return the game (plunge.game)`, 0)
end
local game: any = loaded
local run = plunge.headless(game)

local sounds: { any } = {}
local messages: { any } = {}
local store: { [string]: any } = {}
local rec: any = nil
local rep: any = nil

-- Acts as the host for queued messages: audio lines are kept for `sounds`, saves go to the emulated
-- store, loads are answered at once (between steps, as the Tern host half does).
local function pump()
	for _, msg in game:drain() do
		local kind = msg.kind
		if kind == "audio" then
			table.insert(sounds, if msg.line ~= nil then msg.line else plaindata.copy(msg))
		elseif kind == "save" and type(msg.slot) == "string" then
			store[msg.slot] = plaindata.copy(msg.data)
		elseif kind == "load" and type(msg.slot) == "string" then
			game:receive({ kind = "loaded", slot = msg.slot, data = plaindata.copy(store[msg.slot]) })
		else
			table.insert(messages, plaindata.copy(msg))
		end
	end
end

local function stepN(n: number)
	for _ = 1, n do
		game:step()
		pump()
	end
end

local function where(out: { [string]: any }): { [string]: any }
	local top = game:current()
	out.tick = game.tick
	out.scene = if top then top.name else nil
	return out
end

local function count(text: string?, default: number): number
	if text == nil or text == "" then
		return default
	end
	local n = tonumber(text)
	if n == nil or n < 0 or n ~= math.floor(n) then
		error(`expected a whole number, got {text}`, 0)
	end
	return n :: number
end

local function need(text: string?, what: string): string
	if text == nil or text == "" then
		error(`missing {what}`, 0)
	end
	return text :: string
end

local commands: { [string]: (rest: string, words: { string }) -> { [string]: any } } = {}

function commands.seed(rest: string): { [string]: any }
	local text = need(rest, "seed")
	local seed: any = tonumber(text) or text
	game:restart(seed)
	return where({ seed = seed })
end

function commands.press(_rest: string, words: { string }): { [string]: any }
	run:press(need(words[1], "action or key"))
	return where({ name = words[1] })
end

function commands.release(_rest: string, words: { string }): { [string]: any }
	run:release(need(words[1], "action or key"))
	return where({ name = words[1] })
end

function commands.tap(_rest: string, words: { string }): { [string]: any }
	local name = need(words[1], "action or key")
	run:press(name)
	stepN(count(words[2], 1))
	run:release(name)
	return where({ name = name })
end

function commands.pointer(_rest: string, words: { string }): { [string]: any }
	local x, y = tonumber(words[1]), tonumber(words[2])
	if x == nil or y == nil then
		error("pointer needs x and y", 0)
	end
	local how = words[3]
	local down: boolean? = if how == "down" then true elseif how == "up" then false else nil
	run:pointer(x :: number, y :: number, down)
	return where({ x = x, y = y, down = down })
end

function commands.input(rest: string): { [string]: any }
	game:input(decode(need(rest, "event JSON")))
	return where({})
end

function commands.receive(rest: string): { [string]: any }
	game:receive(decode(need(rest, "message JSON")))
	pump()
	return where({})
end

function commands.steps(_rest: string, words: { string }): { [string]: any }
	local n = count(words[1], 1)
	stepN(n)
	return where({ n = n })
end

function commands.advance(_rest: string, words: { string }): { [string]: any }
	local ms = tonumber(words[1])
	if ms == nil then
		error("advance needs milliseconds", 0)
	end
	local n = game:advance(ms)
	pump()
	return where({ n = n })
end

commands["until"] = function(rest: string): { [string]: any }
	local text = need(rest, "condition")
	local cond, maxText = string.match(text, "^(.-)%s+(%d+)$")
	local limit = 600
	if cond ~= nil and not string.match(cond, "[<>=!~]%s*$") then
		text = cond
		limit = count(maxText, 600)
	end
	local pred = condition(text)
	for i = 0, limit do
		if pred(game:snapshot()) then
			return where({ cond = text, met = true, n = i })
		end
		if i < limit then
			stepN(1)
		end
	end
	return where({ cond = text, met = false, n = limit })
end

function commands.snapshot(rest: string): { [string]: any }
	local v = resolve(game:snapshot(), rest)
	return where({ path = rest, found = v ~= nil, value = v })
end

function commands.frame(rest: string): { [string]: any }
	local v = resolve(game:frame(), rest)
	return where({ path = rest, found = v ~= nil, value = plaindata.copy(v) })
end

function commands.sounds(): { [string]: any }
	local out = sounds
	sounds = {}
	return where({ value = out })
end

function commands.messages(): { [string]: any }
	local out = messages
	messages = {}
	return where({ value = out })
end

function commands.save(): { [string]: any }
	return where({ slots = store, state = game:snapshot().features.save })
end

function commands.store(rest: string, words: { string }): { [string]: any }
	local slot = need(words[1], "slot")
	local _, stop = string.find(rest, "%S+%s*")
	store[slot] = decode(need(string.sub(rest, (stop or 0) + 1), "data JSON"))
	return where({ slot = slot })
end

function commands.hash(): { [string]: any }
	return where({ value = replay.stateHash(game) })
end

function commands.record(_rest: string, words: { string }): { [string]: any }
	if rec ~= nil then
		rec:stop()
	end
	rec = replay.record(game, { every = count(words[1], 60) })
	return where({ seed = game.seed, every = rec.every })
end

function commands.recording(rest: string): { [string]: any }
	if rec == nil then
		error("no recording: use `record` first", 0)
	end
	return where({ file = if rest ~= "" then rest else nil, value = rec:data() })
end

function commands.replay(rest: string): { [string]: any }
	local text = need(rest, "recording JSON")
	if string.sub(text, 1, 1) ~= "{" then
		error("replay takes recording JSON here (tools/play.py reads a file: replay <file>)", 0)
	end
	if rec ~= nil then
		rec:stop()
		rec = nil
	end
	if rep ~= nil then
		rep:stop()
	end
	local data = decode(text)
	rep = replay.replay(game, data)
	pump()
	return where({ steps = data.steps, seed = game.seed })
end

function commands.verify(): { [string]: any }
	if rep == nil then
		error("nothing to verify: use `replay` first", 0)
	end
	while not rep.done do
		stepN(1)
	end
	return where({ value = rep:verify() })
end

function commands.help(): { [string]: any }
	return { value = HELP }
end

emit(where({
	cmd = "start",
	game = mod,
	seed = game.seed,
	rate = game.rate,
	size = game.size,
	scenes = game._order,
	actions = game.controls:actions(),
}))

for i = 2, #args do
	local line: string = args[i]
	local name, rest = string.match(line, "^%s*(%S+)%s*(.-)%s*$")
	if name ~= nil then
		local fn = commands[name :: string]
		local words: { string } = {}
		for w in string.gmatch(rest :: string, "%S+") do
			table.insert(words, w)
		end
		local ok, result = pcall(function(): { [string]: any }
			if fn == nil then
				error(`unknown command "{name}" (try help)`, 0)
			end
			return fn(rest :: string, words)
		end)
		if not ok then
			emit({ cmd = name, error = tostring(result), tick = game.tick })
			error(`play: command {i - 1} ({line}) failed: {tostring(result)}`, 0)
		end
		result.cmd = name
		emit(result)
	end
end
