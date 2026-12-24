--!strict
local t = require("./testkit")
require("../src/audio")
local plunge = require("../src/plunge")

local SOUNDS = {
	jump = { path = "sounds/jump.ogg" },
	coin = { path = "sounds/coin.wav" },
	hit = { path = "sounds/hit.ogg" },
	step = { path = "sounds/step.ogg" },
	zap = { path = "sounds/zap.ogg" },
	theme = { path = "music/theme.ogg" },
	boss = { id = "bossfight", path = "music/boss.ogg" },
}

local function newGame(cfg: { [string]: any }?): any
	local c: { [string]: any } = cfg or {}
	c.assets = { sounds = SOUNDS }
	local game = plunge.game(c)
	game:scene("level")
	return game
end

local function lines(game: any): { string }
	local out: { string } = {}
	for _, msg in game:drain() do
		if msg.kind == "audio" then
			table.insert(out, msg.line)
		end
	end
	return out
end

t.test("play loads a sound before its first play; defaults are left out of the line", function()
	local game = newGame()
	t.eq(game.audio:play("jump"), true)
	t.eq(lines(game), { "load jump sounds/jump.ogg", "play jump" })
	game:step()
	t.truthy(game:current().audio == game.audio, "scene.audio is game.audio")
	game.audio:play("jump")
	t.eq(lines(game), { "play jump" }, "loaded once per game")
	game.audio:play("boss", { vol = 0.5, pan = -0.25, pitch = 1.5, voice = "b1" })
	game.audio:stop("b1")
	t.eq(lines(game), {
		"load bossfight music/boss.ogg",
		"play bossfight vol=0.5 pan=-0.25 pitch=1.5 voice=b1",
		"stop b1",
	}, "lines use the sound's id")
	game:step()
	game.audio:play("jump", { vol = 1 / 3, pitch = 1.0001 })
	t.eq(lines(game), { "play jump vol=0.333" }, "three decimals at most; a rounded default is left out")
end)

t.test("volumes clamp to the helper's ranges", function()
	local game = newGame()
	game.audio:play("jump", { vol = 9, pan = 3, pitch = 100 })
	game.audio:play("coin", { vol = -1, pan = -2, pitch = 0 })
	t.eq(lines(game), {
		"load jump sounds/jump.ogg",
		"play jump vol=4 pan=1 pitch=8",
		"load coin sounds/coin.wav",
		"play coin vol=0 pan=-1 pitch=0.05",
	})
	t.eq(game.audio:volume("sfx", 0.5), 0.5)
	t.eq(game.audio:volume("music", 2), 1, "already 1: nothing to send")
	t.eq(game.audio:volume("master", -1), 0)
	t.eq(game.audio:volume("sfx", 0.5), 0.5, "unchanged: nothing to send")
	t.eq(lines(game), { "volume sfx 0.5", "volume master 0" })
	t.eq(game.audio:volume("sfx"), 0.5, "no value reads it")
	game.audio:music("theme", { vol = 7, fade = 600 })
	t.eq(lines(game), { "load theme music/theme.ogg", "music theme vol=4 fade=60" })
end)

t.test("mute silences everything and keeps the master volume", function()
	local game = newGame()
	game.audio:volume("master", 0.8)
	t.eq(game.audio:mute(true), true)
	t.eq(game.audio:mute(), true)
	t.eq(game.audio:play("coin"), false, "no line while muted")
	game.audio:volume("master", 0.5)
	t.eq(lines(game), { "volume master 0.8", "volume master 0", "load coin sounds/coin.wav" })
	t.eq(game.audio.log[1].muted, true, "the play is still logged")
	game:step()
	game.audio:mute(true)
	t.eq(game.audio:mute(false), false)
	game.audio:mute(false)
	t.eq(lines(game), { "volume master 0.5" }, "unmute sends the master set while muted, once")
	t.eq(game.audio:play("coin"), true)
	t.eq(lines(game), { "play coin" })
end)

t.test("music crossfades, skips the track already playing, and stops", function()
	local game = newGame()
	t.eq(game.audio:music("theme"), true)
	t.eq(game.audio:music("theme"), false, "already playing")
	t.eq(game.audio.track, "theme")
	t.eq(game.audio:music("boss", { fade = 1.5 }), true)
	t.eq(game.audio:music("boss", { vol = 0.8, loop = false, restart = true }), true)
	t.eq(game.audio:stopMusic({ fade = 2 }), true)
	t.eq(game.audio.track, nil)
	t.eq(game.audio:stopMusic(), false, "nothing playing")
	game.audio:music("theme")
	game.audio:stopMusic()
	t.eq(lines(game), {
		"load theme music/theme.ogg",
		"music theme",
		"load bossfight music/boss.ogg",
		"music bossfight fade=1.5",
		"music bossfight vol=0.8 loop=0",
		"music-stop fade=2",
		"music theme",
		"music-stop",
	})
end)

t.test("the same sound plays once per tick; gap and the per-tick cap are configurable", function()
	local game = newGame()
	game.audio:play("coin")
	lines(game)
	local sent = 0
	for _ = 1, 50 do
		if game.audio:play("coin") then
			sent += 1
		end
	end
	t.eq(sent, 0, "already played this tick")
	game:step()
	for _ = 1, 50 do
		game.audio:play("coin")
	end
	t.eq(lines(game), { "play coin" })
	t.eq(game.audio.limited, 99)
	t.eq(game.audio:play("coin", { gap = 0 }), true, "gap = 0 lifts the limit for one call")

	local slow = newGame({ audio = { gap = 3 } })
	for _ = 1, 7 do
		slow.audio:play("step")
		slow:step()
	end
	local ticks = {}
	for _, e in slow.audio.log do
		table.insert(ticks, e.tick)
	end
	t.eq(ticks, { 0, 3, 6 })

	local capped = newGame({ audio = { perStep = 3 } })
	for _, name in { "jump", "coin", "hit", "step", "zap" } do
		capped.audio:play(name)
	end
	t.eq(lines(capped), {
		"load jump sounds/jump.ogg",
		"play jump",
		"load coin sounds/coin.wav",
		"play coin",
		"load hit sounds/hit.ogg",
		"play hit",
		"load step sounds/step.ogg",
		"load zap sounds/zap.ogg",
	}, "dropped sounds still load")
	t.eq(capped.audio.capped, 2)
	capped:step()
	capped.audio:play("zap")
	t.eq(lines(capped), { "play zap" }, "the cap is per tick")
	t.eq(capped.audio.perStep, 3)
end)

local function pitches(seed: number): { string }
	local game = newGame()
	local run = plunge.headless(game, { seed = seed })
	local out: { string } = {}
	for _ = 1, 6 do
		game.audio:play("coin", { pitchVar = 0.1 })
		run:steps(1)
	end
	for _, line in lines(game) do
		if string.sub(line, 1, 5) == "play " then
			table.insert(out, line)
		end
	end
	return out
end

t.test("pitch variance is deterministic, per seed, and leaves the gameplay RNG alone", function()
	local a = pitches(7)
	t.eq(#a, 6)
	t.eq(pitches(7), a, "same seed, same pitches")
	t.truthy(table.concat(pitches(8), "|") ~= table.concat(a, "|"), "another seed, other pitches")
	local game = newGame()
	local before = game.rng:state()
	for _ = 1, 4 do
		game.audio:play("jump", { pitchVar = 0.05 })
		game:step()
	end
	t.eq(game.rng:state(), before, "the gameplay RNG did not move")
	for _, e in game.audio.log do
		t.truthy(e.pitch >= 0.95 and e.pitch <= 1.05, `pitch {e.pitch} within 1 ± 0.05`)
	end
end)

t.test("the log keeps the last plays and goes into the snapshot", function()
	local game = newGame({ audio = { logSize = 3 } })
	local run = plunge.headless(game)
	for _, name in { "jump", "coin", "hit", "coin" } do
		game.audio:play(name)
		run:steps(1)
	end
	game.audio:play("zap", { vol = 0.5, voice = "z" })
	game.audio:music("theme")
	t.eq(game.audio.log, {
		{ tick = 3, kind = "sfx", name = "coin", vol = 1, pan = 0, pitch = 1 },
		{ tick = 4, kind = "sfx", name = "zap", vol = 0.5, pan = 0, pitch = 1, voice = "z" },
		{ tick = 4, kind = "music", name = "theme", vol = 1, loop = true, fade = 0 },
	})
	t.eq(game.audio:played("coin"), 1)
	t.eq(game.audio:played("jump"), 0)
	local snap = run:snapshot().features.audio
	t.eq(snap, {
		volumes = { master = 1, sfx = 1, music = 1 },
		muted = false,
		track = "theme",
		music = { vol = 1, loop = true },
		recent = game.audio.log,
		limited = 0,
		capped = 0,
		last = { jump = 0, coin = 3, hit = 2, zap = 4 },
		cap = { tick = 4, count = 1 },
	})
	t.truthy(snap.recent ~= game.audio.log, "the snapshot is a copy")
end)

t.test("settings round-trip through apply and config.audio", function()
	local game = newGame()
	t.eq(game.audio:settings(), { master = 1, sfx = 1, music = 1, muted = false })
	game.audio:apply({ master = 0.5, sfx = 0.25, muted = true, version = 2 })
	t.eq(lines(game), { "volume master 0", "volume sfx 0.25" }, "muted first: master is not sent")
	local saved = game.audio:settings()
	t.eq(saved, { master = 0.5, sfx = 0.25, music = 1, muted = true })

	local other = newGame({ audio = saved })
	t.eq(lines(other), { "volume master 0", "volume sfx 0.25" })
	other.audio:apply({ muted = false, music = 0.75 })
	t.eq(lines(other), { "volume music 0.75", "volume master 0.5" })
	t.errors(function()
		other.audio:apply({ music = "loud" })
	end, "music must be a number")
end)

t.test("bad names, options and config are explained", function()
	local game = newGame()
	t.errors(function()
		game.audio:play("nope")
	end, 'no sound named "nope"')
	t.errors(function()
		game.audio:play("jump", { volume = 1 })
	end, 'unknown option "volume" (known: gap, pan, pitch, pitchVar, voice, vol)')
	t.errors(function()
		game.audio:play("jump", { voice = "two words" })
	end, "voice must be a word")
	t.errors(function()
		game.audio:play("jump", { vol = "x" })
	end, "vol must be a number")
	t.errors(function()
		game.audio:volume("voice", 1)
	end, 'unknown bus "voice"')
	t.errors(function()
		game.audio:music("theme", { loop = 1 })
	end, "loop must be true or false")
	t.errors(function()
		newGame({ audio = { gaps = 2 } })
	end, 'unknown key "gaps"')
	t.errors(function()
		newGame({ audio = { perStep = 1.5 } })
	end, "perStep must be a whole number")
end)

-- A short run that uses every piece of audio state: volumes, mute, music, the log, gaps and pitch.
local function playedRun(game: any): any
	local run = plunge.headless(game, { seed = 5 })
	game.audio:volume("sfx", 0.6)
	game.audio:music("theme", { vol = 0.7, loop = false })
	for i = 1, 8 do
		game.audio:play("coin", { pitchVar = 0.1 })
		if i % 2 == 0 then
			game.audio:play("step", { pitchVar = 0.2 })
		end
		run:steps(1)
	end
	game.audio:mute(true)
	return run
end

local function continueRun(game: any, run: any): { string }
	game.audio:play("coin", { pitchVar = 0.1 }) -- muted: logged, not sent
	game.audio:mute(false)
	for _ = 1, 6 do
		game.audio:play("coin", { pitchVar = 0.1 })
		game.audio:play("step", { pitchVar = 0.2 })
		run:steps(1)
	end
	game.audio:play("hit", { pitchVar = 0.3 })
	game.audio:play("coin", { pitchVar = 0.1, gap = 0 })
	-- a new game's assets load each sound once more (once per game); compare what is played
	local out: { string } = {}
	for _, line in lines(game) do
		if string.sub(line, 1, 5) ~= "load " then
			table.insert(out, line)
		end
	end
	return out
end

t.test("restore rebuilds the audio state exactly; both games then play the same", function()
	local a = newGame({ audio = { gap = 3 } })
	local runA = playedRun(a)
	lines(a)
	local snap = a:snapshot()
	local b = newGame({ audio = { gap = 3 } })
	b:restore(snap)
	t.eq(lines(b), { "volume master 0", "volume sfx 0.6" }, "the new game's helper state catches up")
	t.eq(b:snapshot().features.audio, snap.features.audio)
	t.truthy(snap.features.audio.rng ~= nil, "the pitch stream is in the snapshot")
	local runB = plunge.headless(b)
	local la = continueRun(a, runA)
	local lb = continueRun(b, runB)
	t.eq(lb, la, "same lines after the restore (gaps, pitches)")
	t.eq(b:snapshot().features.audio, a:snapshot().features.audio)
	t.eq(b.audio.track, "theme")
	t.eq(b.audio:music("theme"), false, "the restored track is playing")
end)

t.test("restart clears the log, the limits and the pitch stream; settings and music stay", function()
	local a = newGame()
	playedRun(a)
	a:restart()
	local s = a:snapshot().features.audio
	t.eq(s.recent, {})
	t.eq(s.last, {})
	t.eq(s.limited, 0)
	t.eq(s.rng, nil)
	t.eq(s.volumes, { master = 1, sfx = 0.6, music = 1 })
	t.eq(s.muted, true)
	t.eq(s.track, "theme")
	-- the pitch stream starts over: a restarted run plays the pitches of a fresh game with that seed
	local function firstPitches(game: any): { number }
		local out: { number } = {}
		game.audio:mute(false)
		for _ = 1, 4 do
			game.audio:play("coin", { pitchVar = 0.1 })
			game:step()
		end
		for _, e in game.audio.log do
			table.insert(out, e.pitch)
		end
		return out
	end
	local fresh = newGame()
	plunge.headless(fresh, { seed = 5 })
	t.eq(firstPitches(a), firstPitches(fresh))
	a:restart(9)
	local nine = newGame({ seed = 9 })
	t.eq(firstPitches(a), firstPitches(nine), "re-forked from the new seed")
end)

t.test("a restarted helper gets the volumes, the music and every sound again", function()
	local game = newGame()
	game:receive({ kind = "helper", line = "ready 0.1.0" })
	game.audio:play("jump")
	game.audio:volume("music", 0.5)
	game.audio:music("theme", { vol = 0.7, fade = 2 })
	lines(game)
	game:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(lines(game), {
		"volume music 0.5",
		"load theme music/theme.ogg",
		"music theme vol=0.7",
	}, "a second ready means a new helper")
	game:step()
	game.audio:play("jump")
	game:step()
	game.audio:play("jump")
	t.eq(lines(game), { "load jump sounds/jump.ogg", "play jump", "play jump" })
	game:receive({ kind = "helper", line = "exit 1" })
	game:receive({ kind = "helper", line = "pong 3" })
	t.eq(lines(game), {})
	game:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(lines(game), { "volume music 0.5", "load theme music/theme.ogg", "music theme vol=0.7" })
end)

t.test("after a hot reload the restored game resyncs the new helper on its first ready", function()
	local a = newGame()
	a:receive({ kind = "helper", line = "ready 0.1.0" })
	a.audio:volume("music", 0.5)
	a.audio:music("theme", { vol = 0.7 })
	a.audio:play("jump")
	local snap = a:snapshot()
	local b = newGame()
	b:restore(snap)
	lines(b)
	b:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(lines(b), {
		"volume music 0.5",
		"load theme music/theme.ogg",
		"music theme vol=0.7",
	}, "first ready after restore")
	b:step()
	b.audio:play("jump")
	t.eq(lines(b), { "load jump sounds/jump.ogg", "play jump" }, "effects load again")
	b:receive({ kind = "helper", line = "pong 1" })
	t.eq(lines(b), {})
	-- A replay restore in the same process (helper already ready, no new ready) does not restart music.
	b:restore(snap)
	t.eq(lines(b), {}, "no music line at a replay restore")
	t.eq(b.audio:music("theme"), false, "same track still deduplicated")
	t.eq(lines(b), {})
end)

t.test("a restored track that no longer exists is dropped", function()
	local a = newGame()
	a.audio:music("theme")
	local snap = a:snapshot()
	snap.features.audio.track = "gone"
	local b = newGame()
	b:restore(snap)
	t.eq(b.audio.track, nil)
	lines(b)
	b:receive({ kind = "helper", line = "ready 0.1.0" })
	t.eq(lines(b), {}, "no music line for a missing track")
end)

t.done()
