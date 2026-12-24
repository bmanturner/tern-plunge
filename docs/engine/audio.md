# Audio (feature 10)

`engine/src/audio.luau` (feature `"audio"`, order 15). Sound effects and music with volume control. The
core never makes a sound itself: every call becomes one line of the helper protocol
(`docs/design/architecture.md`, [helper](helper.md)), sent as `{ kind = "audio", line = "…" }` through
`game:send`. The Tern host half writes the line to the `plunge-helper` process, which mixes and plays.
Headless, the lines and `audio.log` show exactly what would have been heard.

## The service

`game.audio` (also `self.audio` in every scene):

```luau
audio:play(name, opts?) -> boolean       -- an effect; opts: vol, pan, pitch, pitchVar, voice, gap
audio:stop(voice)                        -- stops the effects started with that voice handle
audio:music(name, opts?) -> boolean      -- opts: vol, loop, fade, restart
audio:stopMusic(opts?) -> boolean        -- opts: fade
audio:volume(bus, value?) -> number      -- bus: "master" | "sfx" | "music"; no value reads it
audio:mute(on?) -> boolean               -- no argument reads it
audio:settings() -> { master, sfx, music, muted }
audio:apply(settings)
audio:played(name) -> number             -- entries in the log with that name

audio.log            -- the last plays, oldest first (see below)
audio.track          -- the music playing, by name (nil when none)
audio.volumes        -- { master, sfx, music }
audio.muted
audio.gap, audio.perStep, audio.logSize   -- limits (settable)
audio.limited, audio.capped               -- plays dropped by the limits so far
```

Sounds are looked up with `game.assets:get("sound", name)` ([assets](assets.md)): an unknown name errors
with the names it knows, and the first use of a sound sends its `load <id> <path>` line, so a sound's
`load` always comes before its first `play`. Lines name the sound by its `id` (the name unless the
manifest sets one).

### Effects

| Option | Default | Line |
| --- | --- | --- |
| `vol` | 1 | `vol=`, clamped to 0..4 (the sfx and master volumes scale it in the helper) |
| `pan` | 0 | `pan=`, clamped to -1 (left)..1 (right) |
| `pitch` | 1 | `pitch=`, clamped to 0.05..8 (2 = an octave up, and twice as fast) |
| `pitchVar` | 0 | pitch is multiplied by a random factor in `1 ± pitchVar` |
| `voice` | none | `voice=<name>`: a handle for `audio:stop(name)`; one word |
| `gap` | `audio.gap` | ticks before this sound may play again (0: no limit) |

Numbers are written with at most three decimals and no trailing zeros, and an option at its default is
left out: `play jump`, `play coin vol=0.6 pitch=1.021`, `play hit pan=-0.5 voice=h`.

`play` returns whether a line was sent. It returns false when:

- **the same sound played less than `gap` ticks ago** (default 1: once per tick, so 50 coins picked up
  in one step make one sound). Counted in `audio.limited`.
- **`perStep` effects already started this tick** (default 16). Counted in `audio.capped`.
- **audio is muted**: no line, but the play is logged with `muted = true`.

A dropped sound is still looked up (and loaded on first use). Calls outside a step (from `enter` before
the first step, or `receive`) count as the current `game.tick`.

Pitch variance draws from its own stream, `plunge.rng.new(game.seed):fork("audio")`: the same seed and
inputs give the same pitches, a different seed gives different ones, and the gameplay RNG (`game.rng`)
never moves for a sound, so adding variance to a sound does not change the game.

### Music

`audio:music(name, { vol = 1, loop = true, fade = 0 })` sends `music <id> [vol=] [loop=0] [fade=]`. The
helper crossfades from the current track over `fade` seconds (0..60). Asking for the track already
playing does nothing and returns false (so a scene can start its music in `enter` without restarting it);
`restart = true` sends it anyway. Music belongs to the game, not to a scene: it keeps playing across
scene switches until another `music` or `audio:stopMusic({ fade = 1 })` (`music-stop fade=1`; false
and no line when nothing plays).

### Volume and mute

`audio:volume("music", 0.5)` clamps to 0..1, stores it and sends `volume music 0.5` when the value
changed. `audio:mute(true)` sends `volume master 0` and keeps the stored master volume;
`audio:mute(false)` sends it back. While muted, a master volume change is stored without a line, and
effects send none (music keeps its place and is heard again on unmute).

### Settings

`audio:settings()` returns `{ master, sfx, music, muted }` as plain data, ready to save;
`audio:apply(t)` sets any of those keys (others are ignored, wrong types error) and sends only what
changes, muting first and unmuting last so the master volume is sent at most once. The save feature
stores and restores them; a game can also pass them as config:

```luau
plunge.game({ audio = { master = 0.8, music = 0.5, gap = 2, perStep = 8, logSize = 32 } })
```

Config keys: `gap`, `perStep`, `logSize` (whole numbers >= 0), `master`, `sfx`, `music`, `muted`.

## Log and snapshot

`audio.log` keeps the last `logSize` (default 16) plays, oldest first, including muted ones:

```luau
{ tick = 12, kind = "sfx", name = "coin", vol = 1, pan = 0, pitch = 1.021, voice = "c"?, muted = true? }
{ tick = 0, kind = "music", name = "theme", vol = 1, loop = true, fade = 0 }
```

Values are the clamped, rounded ones the line carries. `snapshot.features.audio`:

```luau
{
	volumes = { master, sfx, music }, muted,
	track = "theme"?, music = { vol, loop }?,  -- the track playing and its options
	recent = { …log… }, limited, capped,
	last = { [name] = tick },                  -- when each sound last played (for `gap`)
	cap = { tick, count }?,                    -- effects started in the current tick
	rng = { a, b, c, d }?,                     -- the pitch-variance stream, once used
}
```

## Restart and restore

`game:restart(seed?)` clears the log, the rate-limit history and counters, and the pitch-variance stream
(re-forked from the new seed on next use, so a restarted run plays the same pitches as a fresh game with
that seed). Volumes, mute and the music playing are the player's and stay.

`game:restore(snapshot)` (hot reload, replays) brings back the volumes and mute (through `apply`, so the
helper gets a `volume` line for each value that differs from the new game's), the track and its
options, the log, the counters, the rate-limit history and the pitch stream: a restored game then sends
the same play lines as the original. No `music` line is sent at the restore itself: in a replay within
one process the helper is still playing the track. The next helper `ready` after a restore resyncs it
(see below), so after a hot reload the new helper starts the restored track.

## Messages

| Direction | Message |
| --- | --- |
| to the host | `{ kind = "audio", line = "load …" \| "play …" \| "stop …" \| "music …" \| "music-stop …" \| "volume …" }` |
| from the host | `{ kind = "helper", line }`: every helper output line the host does not turn into input |

A helper `ready` after an earlier `ready` or `exit`, or the first `ready` after a `game:restore`, means a
new helper process (the old one ended, or the game was hot reloaded), which
has nothing loaded: the audio feature sends it the volumes that are not 1 (master 0 when muted) and the
current track (`load` + `music`, no fade), and each effect sends its `load` line again before its next
`play`.

## Example

```luau
local game = plunge.game({
	assets = { sounds = { "jump", "coin", "theme" } },   -- names from the generated manifest
})

function level.enter(self)
	self.audio:music("theme", { fade = 1 })
end

function level.step(self, dt)
	if self.input:pressed("jump") and self.hero.body.grounded then
		self.audio:play("jump", { pitchVar = 0.05 })
	end
	for _, coin in self:overlaps(self.hero, "coin") do
		coin:remove()
		self.audio:play("coin")   -- many coins in one step: one sound
	end
	if self.input:pressed("mute") then
		self.audio:mute(not self.audio.muted)
	end
end
```

## Testing headless

`engine/tests/audio.test.luau` (run `luau engine/tests/audio.test.luau` from the repo root) requires
`engine/src/audio.luau` and asserts the exact lines from `game:drain()`: `load` before the first `play`,
defaults left out and three-decimal numbers, clamping, mute, music crossfade, restart and stop, the
per-sound gap and per-tick cap, deterministic pitch variance per seed (and an untouched `game.rng`),
the log and snapshot, settings through `apply` and config, error messages, the resync after a helper
restart, `game:restore` round-trips (identical snapshot, identical lines afterwards) and `game:restart`. Game tests can check sounds without the helper:

```luau
local run = plunge.headless(game, { seed = 7 })
run:press("jump"):steps(1)
t.eq(game.audio:played("jump"), 1)
t.eq(run:snapshot().features.audio.recent[1].name, "jump")
```

## What the Tern side does

The UI bundle relays `game:drain()` messages to the host half; for `kind = "audio"` the host writes the
line to the helper's stdin (dropped while no helper runs; the bundle's outbox drops the oldest `play`
lines first when it overflows and never drops setup or state lines). Helper output comes back as `{ kind = "helper", line }` through
`game:receive`. Without the helper binary (`helper` off in `game.json`, or an unsupported platform)
games run silently and `audio.log` still records every sound.
