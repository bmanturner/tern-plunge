--!strict
-- Determinism and replay (feature 15): recordings of everything that reaches a game from outside
-- (input events, host messages), exact replays, and state hashes that show where a replay diverged.
--
--   local rec = plunge.record(game, { every = 60 })   -- or game:record{…}; restarts the game
--   … play (game:input / game:receive / game:step / game:advance as usual) …
--   local data = rec:data()                            -- plain data, JSON-safe
--   local run = plunge.replay(game, data)              -- restarts and re-applies it
--   local result = run:verify()                        -- { ok, steps, step?, tick, expected?, got? }
--   plunge.hash(value)                                 -- deterministic hash of plain data
--
-- The kernel calls the active recording or replay through `game._tap` (see game.luau): input and
-- messages from outside a step, and the end of every step. See docs/engine/replay.md.

local registry = require("./registry")
local plaindata = require("./plaindata")
local rng = require("./rng")

local TWO32 = 4294967296
local mul32 = rng.mul32

local replay = {}

local Recording: { [string]: any } = {}
local Replay: { [string]: any } = {}

local function fmix(h: number): number
	h = bit32.bxor(h, bit32.rshift(h, 16))
	h = mul32(h, 0x85EBCA6B)
	h = bit32.bxor(h, bit32.rshift(h, 13))
	h = mul32(h, 0xC2B2AE35)
	return bit32.bxor(h, bit32.rshift(h, 16))
end

-- 64-bit hash of a string as 16 hex digits: two 32-bit lanes (MurmurHash3-style and FNV-1a), both
-- over little-endian 4-byte words. Exact in doubles, so identical under the `luau` CLI and in Tern.
local function hashString(s: string): string
	local b = buffer.fromstring(s)
	local n = #s
	local h1, h2 = 0x9747B28C, 2166136261
	local i = 0
	while i + 4 <= n do
		local w = buffer.readu32(b, i)
		local k = mul32(bit32.lrotate(mul32(w, 0xCC9E2D51), 15), 0x1B873593)
		h1 = bit32.lrotate(bit32.bxor(h1, k), 13)
		h1 = (h1 * 5 + 0xE6546B64) % TWO32
		h2 = mul32(bit32.bxor(h2, w), 16777619)
		i += 4
	end
	if i < n then
		local w = 0
		local scale = 1
		while i < n do
			w += buffer.readu8(b, i) * scale
			scale *= 256
			i += 1
		end
		h1 = bit32.bxor(h1, mul32(bit32.lrotate(mul32(w, 0xCC9E2D51), 15), 0x1B873593))
		h2 = mul32(bit32.bxor(h2, w), 16777619)
	end
	h1 = fmix(bit32.bxor(h1, n % TWO32))
	h2 = fmix(bit32.bxor(h2, n % TWO32))
	return string.format("%08x%08x", h1, h2)
end
replay.hashString = hashString

-- A deterministic hash of plain data (16 hex digits): the hash of its canonical JSON (sorted keys,
-- exact numbers; see plaindata.json). Equal data gives equal hashes in every run and VM.
function replay.hash(value: any): string
	return hashString(plaindata.json(value))
end

-- The hash recordings and replays compare: the snapshot without `clock` (real-time stats).
local function stateHash(game: any): string
	local snap = game:snapshot()
	snap.clock = nil
	return hashString(plaindata.json(snap))
end
replay.stateHash = stateHash

-- A recording or replay is active or about to start.
local function busy(game: any): boolean
	return game._tap ~= nil or game._tapPending == true
end

-- Runs `fn` now between steps, or at the end of the current step (game:restart and game:restore,
-- which recordings and replays start with, belong between steps).
local function betweenSteps(game: any, fn: () -> ())
	if game._stepping then
		game._tapPending = true
		table.insert(game._later, function(_g: any)
			game._tapPending = nil
			fn()
		end)
	else
		fn()
	end
end

local function checkEvery(every: any): number
	if type(every) ~= "number" or every < 0 or every ~= math.floor(every) then
		error(`plunge.record: every must be a whole number of steps (0 = no checkpoints), got {tostring(every)}`, 3)
	end
	return every
end

-- Starts recording `game`. opts:
--   every = 60     a checkpoint hash every this many steps (1 = every step, 0 = only the final hash)
--   seed = n       restart with this seed (default game.seed)
--   from = "start" restart the game first (default); "here" records from the current state instead
--                  (the recording then carries a snapshot, and a replay restores it: see game:restore)
-- Records every game:input and game:receive made from outside a step (with the number of steps
-- recorded so far), and the hashes. One recording or replay per game at a time.
-- Called inside a step (a scene's enter, step or menu handler), the recording starts at the end of that
-- step, after its input has been applied (rec.pending until then).
function replay.record(game: any, opts: { [string]: any }?): any
	if type(game) ~= "table" or type(game.step) ~= "function" then
		error("plunge.record needs a game made by plunge.game", 2)
	end
	if busy(game) then
		error("plunge.record: the game is already recording or replaying (stop that first)", 2)
	end
	local o: { [string]: any } = opts or {}
	local every = checkEvery(if o.every == nil then 60 else o.every)
	local from = o.from or "start"
	if from == "here" then
		if o.seed ~= nil then
			error('plunge.record: seed only applies with from = "start"', 2)
		end
	elseif from ~= "start" then
		error(`plunge.record: from must be "start" or "here", got {tostring(from)}`, 2)
	end
	local rec: any = {
		game = game,
		every = every,
		seed = game.seed,
		rate = game.rate,
		steps = 0, -- steps recorded so far
		active = true,
		pending = true, -- not started yet (asked for inside a step)
		events = {} :: { any },
		hashes = {} :: { string },
		start = nil :: { [string]: any }?,
		features = nil :: any,
		final = nil :: string?,
	}
	for k, fn in Recording do
		rec[k] = fn
	end
	local events, hashes = rec.events, rec.hashes
	rec._tap = {
		input = function(_game: any, ev: any): boolean
			table.insert(events, { t = rec.steps, input = plaindata.copy(ev) })
			return true
		end,
		receive = function(_game: any, msg: any): boolean
			table.insert(events, { t = rec.steps, msg = plaindata.copy(msg) })
			return true
		end,
		stepped = function(g: any)
			local n = rec.steps + 1
			rec.steps = n
			if every > 0 and n % every == 0 then
				table.insert(hashes, stateHash(g))
			end
		end,
	}
	betweenSteps(game, function()
		if not rec.active then
			return -- stopped before it started
		end
		rec.pending = false
		if from == "start" then
			game:restart(o.seed)
			-- Game-level feature data at the start (save data, volumes, …): replays restore it.
			rec.features = game:snapshot().features
		else
			rec.start = game:snapshot()
			-- Input queued but not applied yet is not in the snapshot: it goes in before the first step.
			for _, ev in game.controls.queue do
				table.insert(events, { t = 0, input = plaindata.copy(ev) })
			end
		end
		rec.seed = game.seed
		game._tap = rec._tap
	end)
	return rec
end

-- Stops recording (later input is not recorded). Returns the recording.
function Recording.stop(self: any): any
	if self.active then
		self.active = false
		if not self.pending then
			self.final = stateHash(self.game)
		end
		if self.game._tap == self._tap then
			self.game._tap = nil
		end
	end
	return self
end

-- The recording as plain data (a fresh copy; JSON-safe):
-- { format = "plunge-replay", version = 1, seed, rate, every, steps, events, hashes, final,
--   features? | start? }
-- events: { { t = steps, input = ev } | { t = steps, msg = msg } } in arrival order;
-- hashes[i]: the state hash after i * every steps; final: the hash now (or when stopped);
-- features: snapshot.features right after the restart; start: the snapshot recorded from (from = "here").
function Recording.data(self: any): { [string]: any }
	if self.pending then
		error("rec:data(): the recording has not started (it starts at the end of the current step)", 2)
	end
	return {
		format = "plunge-replay",
		version = 1,
		seed = self.seed,
		rate = self.rate,
		every = self.every,
		steps = self.steps,
		events = plaindata.copy(self.events),
		hashes = table.clone(self.hashes),
		final = if self.active then stateHash(self.game) else self.final,
		features = plaindata.copy(self.features),
		start = plaindata.copy(self.start),
	}
end

local function inject(run: any)
	local events = run.data.events
	local game = run.game
	local at = run.played
	run.injecting = true
	while run.index <= #events do
		local ev = events[run.index]
		local t = tonumber(ev.t) or 0
		if t > at then
			break
		end
		run.index += 1
		if t == at then
			if type(ev.input) == "table" then
				game:input(ev.input)
			elseif type(ev.msg) == "table" then
				game:receive(plaindata.copy(ev.msg))
			end
		end
	end
	run.injecting = false
end

local function mismatch(run: any, expected: string, got: string)
	if run.diverged == nil then
		run.diverged = { step = run.played, tick = run.game.tick, expected = expected, got = got }
	end
end

local function finish(run: any)
	run.done = true
	local game = run.game
	if game._tap == run._tap then
		game._tap = nil
	end
	local got = stateHash(game)
	run.hash = got
	local want = run.data.final
	if type(want) == "string" and want ~= got then
		mismatch(run, want, got)
	end
end

-- Replays a recording on `game` (the same game definitions): restarts it with the recorded seed (or
-- restores the recorded start snapshot), then re-applies each event before the same step it came
-- before originally. Steps run however the caller likes: run:steps(n), run:finish(), or
-- game:step()/game:advance() (watch a replay live). While replaying, input and messages from
-- anywhere else are ignored; after the last recorded step the game is live again.
-- Called inside a step (a scene's step or menu handler), the replay starts at the end of that step
-- (run.pending until then); run:steps/finish/verify step the game into it.
function replay.replay(game: any, data: { [string]: any }): any
	if type(game) ~= "table" or type(game.step) ~= "function" then
		error("plunge.replay needs a game made by plunge.game", 2)
	end
	if type(data) ~= "table" or data.format ~= "plunge-replay" then
		error("plunge.replay needs recording data from rec:data() (format = \"plunge-replay\")", 2)
	end
	if data.version ~= 1 then
		error(`plunge.replay: unsupported recording version {tostring(data.version)}`, 2)
	end
	if type(data.events) ~= "table" or type(data.steps) ~= "number" then
		error("plunge.replay: recording data without events or steps", 2)
	end
	if data.rate ~= nil and data.rate ~= game.rate then
		error(`plunge.replay: recorded at {tostring(data.rate)} steps/s, the game runs at {game.rate}`, 2)
	end
	if busy(game) then
		error("plunge.replay: the game is already recording or replaying (stop that first)", 2)
	end
	local run: any = {
		game = game,
		data = data,
		played = 0, -- steps replayed so far
		pending = true, -- not started yet (asked for inside a step)
		done = false,
		diverged = nil,
		hash = nil :: string?,
		index = 1,
		injecting = false,
	}
	for k, fn in Replay do
		run[k] = fn
	end
	local every: number = tonumber(data.every) or 0
	local hashes: any = if type(data.hashes) == "table" then data.hashes else {}
	local total: number = data.steps
	run._tap = {
		input = function(_game: any, _ev: any): boolean
			return run.injecting
		end,
		receive = function(_game: any, _msg: any): boolean
			return run.injecting
		end,
		stepped = function(g: any)
			local n = run.played + 1
			run.played = n
			if every > 0 and n % every == 0 then
				local want = hashes[n // every]
				if type(want) == "string" then
					local got = stateHash(g)
					if got ~= want then
						mismatch(run, want, got)
					end
				end
			end
			inject(run)
			if n >= total then
				finish(run)
			end
		end,
	}
	betweenSteps(game, function()
		if run.done then
			return -- stopped before it started
		end
		run.pending = false
		if type(data.start) == "table" then
			game:restore(data.start)
		else
			game:restart(data.seed)
			local saved = data.features
			if type(saved) == "table" then
				for _, f in registry.hooks.restore do
					(f :: any).restore(game, plaindata.copy(saved[f.name]), game.features[f.name])
				end
			end
		end
		game._tap = run._tap
		inject(run)
		if total <= 0 then
			finish(run)
		end
	end)
	return run
end

-- Runs up to n more replayed steps (default 1); stops at the end of the recording.
function Replay.steps(self: any, n: number?): any
	for _ = 1, n or 1 do
		if self.done then
			break
		end
		self.game:step()
	end
	return self
end

-- Runs the rest of the recording.
function Replay.finish(self: any): any
	while not self.done do
		self.game:step()
	end
	return self
end

-- Runs the rest of the recording and compares state hashes with the recorded ones.
-- Returns { ok = true, steps, tick, hash } or { ok = false, steps, step, tick, expected, got }:
-- step = replayed steps when the first difference showed (at a checkpoint or the end), tick = game.tick then.
function Replay.verify(self: any): { [string]: any }
	Replay.finish(self)
	local d = self.diverged
	if d == nil then
		return { ok = true, steps = self.played, tick = self.game.tick, hash = self.hash }
	end
	return { ok = false, steps = self.played, step = d.step, tick = d.tick, expected = d.expected, got = d.got }
end

-- Stops replaying now; the game is live again.
function Replay.stop(self: any): any
	if not self.done then
		self.done = true
		if self.game._tap == self._tap then
			self.game._tap = nil
		end
	end
	return self
end

function Replay.snapshot(self: any): { [string]: any }
	return self.game:snapshot()
end

registry.feature({
	name = "replay",
	order = 5,
	methods = {
		game = {
			-- game:record(opts) = plunge.record(game, opts)
			record = function(self: any, opts: { [string]: any }?): any
				return replay.record(self, opts)
			end,
		},
	},
})

return replay
