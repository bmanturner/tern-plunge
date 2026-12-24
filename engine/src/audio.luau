--!strict
-- Audio (feature 10): sound effects and music with volume control, through the Rust helper's line
-- protocol (docs/design/architecture.md). Game service `game.audio` (also `scene.audio`).
-- See docs/engine/audio.md.
--
--   self.audio:play("jump")                                -- `play jump`
--   self.audio:play("coin", { vol = 0.6, pitchVar = 0.05 }) -- `play coin vol=0.6 pitch=1.021`
--   self.audio:music("theme", { fade = 1 })                -- crossfades from the current track
--   self.audio:volume("music", 0.5)   self.audio:mute(true)
--
-- Sounds resolve through `game.assets:get("sound", name)`, which sends the helper's `load` line the
-- first time, so a sound's `load` always comes before its first `play`. The same sound plays at most
-- once per `gap` ticks (default 1) and at most `perStep` effects (default 16) start per tick.
-- `audio.log` keeps the last `logSize` plays for tests and agents (also in the snapshot).

local registry = require("./registry")
local rngmod = require("./rng")
require("./assets") -- sounds resolve through game.assets

export type Settings = { master: number, sfx: number, music: number, muted: boolean }

export type Audio = {
	play: (self: Audio, name: string, opts: { [string]: any }?) -> boolean,
	stop: (self: Audio, voice: string) -> (),
	music: (self: Audio, name: string, opts: { [string]: any }?) -> boolean,
	stopMusic: (self: Audio, opts: { [string]: any }?) -> boolean,
	volume: (self: Audio, bus: string, value: number?) -> number,
	mute: (self: Audio, on: boolean?) -> boolean,
	settings: (self: Audio) -> Settings,
	apply: (self: Audio, settings: { [string]: any }) -> (),
	played: (self: Audio, name: string) -> number,
	gap: number, -- ticks between two plays of the same sound (0: no limit)
	perStep: number, -- most effects started per tick
	logSize: number, -- entries kept in `log`
	log: { { [string]: any } }, -- recent plays, oldest first
	volumes: { [string]: number }, -- master, sfx, music (0..1)
	muted: boolean,
	track: string?, -- the music playing, by name
	limited: number, -- plays dropped by the per-sound gap
	capped: number, -- plays dropped by the per-tick cap
	[string]: any,
}

-- Ranges the helper accepts (helper/src/protocol.rs); values outside are clamped here so the line
-- states what is heard.
local MAX_VOL = 4
local MIN_PITCH = 0.05
local MAX_PITCH = 8
local MAX_FADE = 60

local BUSES = { "master", "sfx", "music" }

local PLAY_KEYS: { [string]: boolean } =
	{ vol = true, pan = true, pitch = true, pitchVar = true, voice = true, gap = true }
local MUSIC_KEYS: { [string]: boolean } = { vol = true, loop = true, fade = true, restart = true }
local STOP_KEYS: { [string]: boolean } = { fade = true }
local CONFIG_KEYS: { [string]: boolean } = {
	gap = true,
	perStep = true,
	logSize = true,
	master = true,
	sfx = true,
	music = true,
	muted = true,
}

local function round3(v: number): number
	return math.round(v * 1000) / 1000
end

-- Compact, deterministic number text: at most 3 decimals, no trailing zeros ("0.5", "1.021", "2").
local function fmt(v: number): string
	local s = string.format("%.3f", v)
	s = (string.gsub(s, "0+$", ""))
	s = (string.gsub(s, "%.$", ""))
	if s == "-0" then
		return "0"
	end
	return s
end

local function checkKeys(opts: any, known: { [string]: boolean }, where: string)
	if opts == nil then
		return
	end
	if type(opts) ~= "table" then
		error(`{where}: options must be a table, got {typeof(opts)}`, 3)
	end
	for k in opts do
		if not known[k] then
			local names: { string } = {}
			for name in known do
				table.insert(names, name)
			end
			table.sort(names)
			error(`{where}: unknown option "{tostring(k)}" (known: {table.concat(names, ", ")})`, 3)
		end
	end
end

local function optNumber(opts: any, key: string, default: number, where: string): number
	if opts == nil then
		return default
	end
	local v = opts[key]
	if v == nil then
		return default
	end
	if type(v) ~= "number" or v ~= v then
		error(`{where}: {key} must be a number, got {tostring(v)}`, 3)
	end
	return v
end

local function optBool(opts: any, key: string, default: boolean, where: string): boolean
	if opts == nil then
		return default
	end
	local v = opts[key]
	if v == nil then
		return default
	end
	if type(v) ~= "boolean" then
		error(`{where}: {key} must be true or false, got {tostring(v)}`, 3)
	end
	return v
end

local function isWord(s: any): boolean
	return type(s) == "string" and s ~= "" and string.find(s, "%s") == nil
end

local function wholeAtLeast(v: any, min: number): boolean
	return type(v) == "number" and v >= min and v == math.floor(v)
end

local function send(self: any, line: string)
	self._game:send({ kind = "audio", line = line })
end

-- The helper id of a sound, loading it on first use (assets sends `load` then). After a helper restart
-- (see the receive hook) a sound is loaded again before its first use in the new helper.
local function resolve(self: any, name: any, where: string): string
	if type(name) ~= "string" then
		error(`{where}: sound name must be a string, got {tostring(name)}`, 3)
	end
	local assets = self._game.assets
	local fresh = not assets:loaded("sound", name) -- assets sends `load` itself on first use
	local snd = assets:get("sound", name)
	local id = snd.id
	if not isWord(id) then
		error(`{where}: sound "{name}" has id {tostring(id)}, expected a word without spaces`, 3)
	end
	local gen = self._gen
	if gen > 0 and self._sent[id] ~= gen then
		self._sent[id] = gen
		if not fresh then
			send(self, `load {id} {snd.path}`)
		end
	end
	return id
end

-- The pitch-variance stream: forked from the game's seed, so it changes with the seed but never
-- draws from (or shifts) the gameplay RNG.
local function pitchRng(self: any): any
	local seed = self._game.seed
	if self._rng == nil or self._rngSeed ~= seed then
		self._rng = rngmod.new(seed):fork("audio")
		self._rngSeed = seed
	end
	return self._rng
end

-- A cleared log entry, appended to `log` (the oldest is evicted and reused when the log is full).
local function record(self: any, kind: string, name: string): { [string]: any }
	local log = self.log
	local size = self.logSize
	local entry: { [string]: any }
	if size <= 0 then
		table.clear(log)
		entry = self._scratch
		table.clear(entry)
	else
		while #log > size do
			table.remove(log, 1)
		end
		if #log == size then
			entry = table.remove(log, 1) :: any
			table.clear(entry)
		else
			entry = {}
		end
		table.insert(log, entry)
	end
	entry.tick = self._game.tick
	entry.kind = kind
	entry.name = name
	return entry
end

local function musicLine(id: string, vol: number, loop: boolean, fade: number): string
	local line = "music " .. id
	if vol ~= 1 then
		line ..= " vol=" .. fmt(vol)
	end
	if not loop then
		line ..= " loop=0"
	end
	if fade ~= 0 then
		line ..= " fade=" .. fmt(fade)
	end
	return line
end

local Methods: { [string]: any } = {}

-- Starts a sound effect. opts: vol (0..4, default 1), pan (-1..1), pitch (0.05..8, default 1),
-- pitchVar (pitch is scaled by a random 1 ± pitchVar), voice (a handle for stop), gap (ticks before
-- this sound may play again, default audio.gap). Returns whether a play line was sent: false when
-- rate-limited, capped for this tick, or muted.
function Methods.play(self: any, name: string, opts: { [string]: any }?): boolean
	checkKeys(opts, PLAY_KEYS, "audio:play")
	local id = resolve(self, name, "audio:play")
	local tick = self._game.tick
	local gap = optNumber(opts, "gap", self.gap, "audio:play")
	local last = self._last[name]
	if last ~= nil and tick - last < gap then
		self.limited += 1
		return false
	end
	if self._capTick ~= tick then
		self._capTick = tick
		self._capCount = 0
	end
	if self._capCount >= self.perStep then
		self.capped += 1
		return false
	end
	local vol = round3(math.clamp(optNumber(opts, "vol", 1, "audio:play"), 0, MAX_VOL))
	local pan = round3(math.clamp(optNumber(opts, "pan", 0, "audio:play"), -1, 1))
	local pitch = optNumber(opts, "pitch", 1, "audio:play")
	local var = optNumber(opts, "pitchVar", 0, "audio:play")
	if var ~= 0 then
		local v = math.abs(var)
		pitch *= 1 + pitchRng(self):float(-v, v)
	end
	pitch = round3(math.clamp(pitch, MIN_PITCH, MAX_PITCH))
	local voice: any = if opts then opts.voice else nil
	if voice ~= nil and not isWord(voice) then
		error(`audio:play: voice must be a word without spaces, got {tostring(voice)}`, 2)
	end
	self._last[name] = tick
	local entry = record(self, "sfx", name)
	entry.vol = vol
	entry.pan = pan
	entry.pitch = pitch
	entry.voice = voice
	if self.muted then
		entry.muted = true
		return false
	end
	self._capCount += 1
	local line = "play " .. id
	if vol ~= 1 then
		line ..= " vol=" .. fmt(vol)
	end
	if pan ~= 0 then
		line ..= " pan=" .. fmt(pan)
	end
	if pitch ~= 1 then
		line ..= " pitch=" .. fmt(pitch)
	end
	if voice ~= nil then
		line ..= " voice=" .. voice
	end
	send(self, line)
	return true
end

-- Stops the effects started with this voice handle.
function Methods.stop(self: any, voice: string)
	if not isWord(voice) then
		error(`audio:stop: voice must be a word without spaces, got {tostring(voice)}`, 2)
	end
	send(self, "stop " .. voice)
end

-- Starts a music track, crossfading from the current one over opts.fade seconds (default 0).
-- opts: vol (0..4, default 1), loop (default true), fade, restart. The track already playing is left
-- alone (returns false) unless restart = true.
function Methods.music(self: any, name: string, opts: { [string]: any }?): boolean
	checkKeys(opts, MUSIC_KEYS, "audio:music")
	local vol = round3(math.clamp(optNumber(opts, "vol", 1, "audio:music"), 0, MAX_VOL))
	local fade = round3(math.clamp(optNumber(opts, "fade", 0, "audio:music"), 0, MAX_FADE))
	local loop = optBool(opts, "loop", true, "audio:music")
	local restart = optBool(opts, "restart", false, "audio:music")
	if type(name) ~= "string" then
		error(`audio:music: track name must be a string, got {tostring(name)}`, 2)
	end
	if self.track == name and not restart then
		return false
	end
	local id = resolve(self, name, "audio:music")
	local m = self._music
	m.vol = vol
	m.loop = loop
	self.track = name
	local entry = record(self, "music", name)
	entry.vol = vol
	entry.loop = loop
	entry.fade = fade
	send(self, musicLine(id, vol, loop, fade))
	return true
end

-- Stops the music, fading out over opts.fade seconds. Returns false (and sends nothing) when no
-- track is playing.
function Methods.stopMusic(self: any, opts: { [string]: any }?): boolean
	checkKeys(opts, STOP_KEYS, "audio:stopMusic")
	local fade = round3(math.clamp(optNumber(opts, "fade", 0, "audio:stopMusic"), 0, MAX_FADE))
	if self.track == nil then
		return false
	end
	self.track = nil
	send(self, if fade ~= 0 then "music-stop fade=" .. fmt(fade) else "music-stop")
	return true
end

-- Sets a bus volume ("master", "sfx", "music"; clamped to 0..1) and returns it; without a value,
-- returns the current one. Sends a `volume` line when the value changes (master: not while muted).
function Methods.volume(self: any, bus: string, value: number?): number
	local vols = self.volumes
	local cur = vols[bus]
	if cur == nil then
		error(`audio:volume: unknown bus "{tostring(bus)}" (buses: master, sfx, music)`, 2)
	end
	if value == nil then
		return cur
	end
	if type(value) ~= "number" or value ~= value then
		error(`audio:volume: value must be a number, got {tostring(value)}`, 2)
	end
	local v = round3(math.clamp(value, 0, 1))
	if v ~= cur then
		vols[bus] = v
		if not (bus == "master" and self.muted) then
			send(self, `volume {bus} {fmt(v)}`)
		end
	end
	return v
end

-- Mutes or unmutes everything (master to 0 and back; the stored master volume is kept). While muted,
-- effects send no play line (they still enter the log, marked `muted`). Without an argument, returns
-- whether audio is muted.
function Methods.mute(self: any, on: boolean?): boolean
	if on == nil then
		return self.muted
	end
	if type(on) ~= "boolean" then
		error(`audio:mute: expected true or false, got {tostring(on)}`, 2)
	end
	if on ~= self.muted then
		self.muted = on
		send(self, "volume master " .. (if on then "0" else fmt(self.volumes.master)))
	end
	return on
end

-- The player's audio settings as plain data, for saving: { master, sfx, music, muted }.
function Methods.settings(self: any): Settings
	local vols = self.volumes
	return { master = vols.master, sfx = vols.sfx, music = vols.music, muted = self.muted }
end

-- Applies saved settings (any of master, sfx, music, muted; other keys are ignored), sending only
-- the lines that change something.
function Methods.apply(self: any, settings: { [string]: any })
	if type(settings) ~= "table" then
		error(`audio:apply: expected a settings table, got {typeof(settings)}`, 2)
	end
	local muted = settings.muted
	if muted ~= nil and type(muted) ~= "boolean" then
		error(`audio:apply: muted must be true or false, got {tostring(muted)}`, 2)
	end
	for _, bus in BUSES do
		local v = settings[bus]
		if v ~= nil and (type(v) ~= "number" or v ~= v) then
			error(`audio:apply: {bus} must be a number, got {tostring(v)}`, 2)
		end
	end
	-- mute first and unmute last, so the master volume is sent at most once
	if muted == true then
		Methods.mute(self, true)
	end
	for _, bus in BUSES do
		local v = settings[bus]
		if v ~= nil then
			Methods.volume(self, bus, v)
		end
	end
	if muted == false then
		Methods.mute(self, false)
	end
end

-- How many entries of the log (effects and music) have this name.
function Methods.played(self: any, name: string): number
	local n = 0
	for _, e in self.log do
		if e.name == name then
			n += 1
		end
	end
	return n
end

-- After a helper restart, the new helper knows nothing: send the non-default volumes, and restart the
-- current track (loading it again); effects load again on their next play (see resolve).
local function resync(self: any)
	self._gen += 1
	local vols = self.volumes
	for _, bus in BUSES do
		local v = if bus == "master" and self.muted then 0 else vols[bus]
		if v ~= 1 then
			send(self, `volume {bus} {fmt(v)}`)
		end
	end
	local track = self.track
	if track ~= nil then
		local id = resolve(self, track, "audio")
		local m = self._music
		send(self, musicLine(id, m.vol, m.loop, 0))
	end
end

-- Forgets the per-run state: log, rate-limit history, the pitch stream (re-forked on next use).
local function clearRun(self: any)
	table.clear(self.log)
	table.clear(self._last)
	self._capTick = -1
	self._capCount = 0
	self.limited = 0
	self.capped = 0
	self._rng = nil
	self._rngSeed = nil
end

local function new(game: any): any
	local self: any = {
		gap = 1,
		perStep = 16,
		logSize = 16,
		log = {},
		volumes = { master = 1, sfx = 1, music = 1 },
		muted = false,
		track = nil,
		limited = 0,
		capped = 0,
		_game = game,
		_last = {} :: { [string]: number },
		_capTick = -1,
		_capCount = 0,
		_rng = nil,
		_rngSeed = nil,
		_gen = 0,
		_sent = {} :: { [string]: number },
		_music = { vol = 1, loop = true },
		_scratch = {},
		_helperSeen = false,
		_restored = false,
	}
	for k, fn in Methods do
		self[k] = fn
	end
	return self
end

-- config.audio = { gap?, perStep?, logSize?, master?, sfx?, music?, muted? }
local function configure(self: any, cfg: any)
	if type(cfg) ~= "table" then
		error(`plunge.game: config.audio must be a table, got {typeof(cfg)}`, 0)
	end
	for k in cfg do
		if not CONFIG_KEYS[k] then
			error(
				`plunge.game: config.audio: unknown key "{tostring(k)}" (known: gap, perStep, logSize, master, sfx, music, muted)`,
				0
			)
		end
	end
	for _, key in { "gap", "perStep", "logSize" } do
		local v = cfg[key]
		if v ~= nil then
			if not wholeAtLeast(v, 0) then
				error(`plunge.game: config.audio.{key} must be a whole number >= 0, got {tostring(v)}`, 0)
			end
			self[key] = v
		end
	end
	Methods.apply(self, cfg)
end

registry.feature({
	name = "audio",
	order = 15,
	game = function(game: any): any
		local svc = new(game)
		local cfg = game.config.audio
		if cfg ~= nil then
			configure(svc, cfg)
		end
		game:service("audio", svc)
		return svc
	end,
	-- The host forwards helper output as { kind = "helper", line }. A `ready` after an earlier `ready`
	-- or `exit` means a new helper process: send it the current state. So does the first `ready` after a
	-- restore: after a hot reload the restored game talks to a new helper that never heard the track.
	-- A restore without a later `ready` (a replay in the same process) sends nothing: that helper is
	-- still playing.
	receive = function(_game: any, msg: any, svc: any)
		if msg.kind ~= "helper" then
			return
		end
		local line = msg.line
		if type(line) ~= "string" then
			return
		end
		if string.sub(line, 1, 5) == "exit " then
			svc._helperSeen = true
		elseif line == "ready" or string.sub(line, 1, 6) == "ready " then
			if svc._helperSeen or svc._restored then
				resync(svc)
			end
			svc._helperSeen = true
			svc._restored = false
		end
	end,
	snapshot = function(game: any, svc: any): any
		local m = svc._music
		local rng = svc._rng
		return {
			volumes = svc.volumes,
			muted = svc.muted,
			track = svc.track,
			music = if svc.track ~= nil then { vol = m.vol, loop = m.loop } else nil,
			recent = svc.log,
			limited = svc.limited,
			capped = svc.capped,
			last = svc._last,
			cap = if svc._capCount > 0 then { tick = svc._capTick, count = svc._capCount } else nil,
			-- the pitch-variance stream, while it belongs to the current seed
			rng = if rng ~= nil and svc._rngSeed == game.seed then rng:state() else nil,
		}
	end,
	-- A new run: no log, no rate-limit history, a fresh pitch stream from the (new) seed. Volumes, mute
	-- and the music playing are the player's and stay.
	restart = function(_game: any, svc: any)
		clearRun(svc)
	end,
	-- Back to a snapshot's state. Volumes and mute go through apply, so the helper hears what changes.
	restore = function(game: any, data: any, svc: any)
		clearRun(svc)
		svc._restored = true
		if data == nil then
			return
		end
		local vols = data.volumes or {}
		Methods.apply(svc, { master = vols.master, sfx = vols.sfx, music = vols.music, muted = data.muted })
		local track = data.track
		-- A track removed or renamed during a hot reload is dropped: no music rather than an error.
		if type(track) ~= "string" or not game.assets:has("sound", track) then
			track = nil
		end
		svc.track = track
		local music = data.music
		if music ~= nil then
			svc._music.vol = music.vol
			svc._music.loop = music.loop
		end
		for _, e in data.recent or {} do
			table.insert(svc.log, e)
		end
		svc.limited = data.limited or 0
		svc.capped = data.capped or 0
		for name, tick in data.last or {} do
			svc._last[name] = tick
		end
		local cap = data.cap
		if cap ~= nil then
			svc._capTick = cap.tick
			svc._capCount = cap.count
		end
		if data.rng ~= nil then
			local r = rngmod.new(game.seed)
			r:restore(data.rng)
			svc._rng = r
			svc._rngSeed = game.seed
		end
	end,
})

return {}
