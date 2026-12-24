# Save data (feature 14)

`engine/src/save.luau` (feature `"save"`, order 12). `game.save` (and `self.save` in every scene) is a
plain table of the game's persistent data. Write to it like any table; it persists by itself:

```luau
local game = plunge.game({
	save = { defaults = { coins = 0, best = 0, opts = { music = 1 } } },
})

function level.step(self: plunge.Scene, dt: number)
	for _, coin in self:overlaps(hero, "coin") do
		coin:remove()
		self.save.coins += 1 -- written to the host within a second
	end
end

function level:hud(hud)
	hud:text("coins", `Coins {self.save.coins}`, { at = "top-left" })
end
```

The feature is active only when `config.save` is set (`save = true` means no defaults). Without it there
is no `game.save` and no save or load messages.

## Config

```luau
save = {
	slot = "main",              -- the main slot's name (game.save)
	defaults = { coins = 0 },   -- starting data; plain data only
	every = 1,                  -- seconds between change checks (so at most one write per `every`); 0 = every step
	version = 1,                -- schema version stored with the data
	migrate = function(data, fromVersion) return data end,  -- upgrades older stored data
	onLoad = function(save, game) end,                      -- after a slot's stored data is merged in
	slots = { settings = { volume = 1 } },                  -- more slots, loaded at start, with their defaults
}
```

Unknown keys are an error.

## API

The slot object is the data table itself; its methods are function fields on it:

```luau
save:ready() -> boolean        -- the stored data has arrived and was merged in; nothing is written before
save:touch() -> save           -- check for changes at the end of this step (or the next step), whatever `every` says
save:flush() -> boolean        -- check now; sends a save and returns true if the data changed (false before ready)
save:reset() -> save           -- the defaults again (fresh tables), written at the end of the step
save:slot(name, defaults?) -> slot  -- another slot object (made on first use, which sends its load)
```

- **Reserved keys.** `ready`, `touch`, `flush`, `slot`, `reset` cannot hold data (assigning one is an
  error at the next check), and top-level keys starting with `_` are the object's private state: they are
  never saved. Nested tables may use any string, number or boolean keys.
- **Plain data.** Values are numbers, strings, booleans and tables of them. A function, a cycle, a
  userdata or a table key is an error naming the path, e.g.
  `save slot "main": hero.stats.onHit is a function; save data is numbers, strings, booleans and tables of them`.
  Defaults are checked when the game is made; the live data at each check.
- **`save:slot(name, defaults?)`** defaults come from the argument, else `config.save.slots[name]`, else
  `config.save.defaults`. The same name always gives the same object (`save:slot("main") == save`). Each
  slot has its own ready state, checks and writes. To make another slot the one scenes see as `self.save`,
  call `game:service("save", game.save:slot("slot2"))`.
- **Reset before the load arrives** (a "new game" chosen early) makes the slot ignore the stored data when
  it arrives; the defaults (plus later changes) are written instead.

## Change detection and its cost

There are no metatables in the Tern UI bundle, so writes cannot be intercepted. Instead, at the end of
every `every` seconds of steps (`every × tick` steps, at least 1), and at the end of a step after
`save:touch()`, each ready slot builds a **fingerprint**: a deterministic string of its data (keys
sorted, numbers with 17 significant digits, strings length-prefixed). If it differs from the fingerprint
of what was last written (or loaded), the feature sends one save with a deep copy of the data and
remembers the new fingerprint. So:

- any number of changes within one window gives exactly one save; changing a value and changing it
  back gives none;
- an unchanged slot sends nothing;
- between checks a step costs one counter decrement; a check walks the whole slot (one sort per table,
  a few small strings per value). For the intended size (tens to hundreds of values) that is a few
  microseconds once a second. Large or fast-changing data: raise `every`, or keep it out of `save`
  and copy it in when it matters.

Checks run in the feature's `poststep` hook, so only while a scene steps; `save:flush()` works any time
(a pause menu's "Save" button, before quitting).

## Messages

Sent (`game:drain()`):

| Message | When |
| --- | --- |
| `{kind="load", slot}` | at game start for the main slot and `config.save.slots`; when `save:slot(name)` makes a slot |
| `{kind="save", slot, data}` | a check found changes; `data` is a copy with `_version = config.save.version` added |

Received (`game:receive`):

| Message | Effect |
| --- | --- |
| `{kind="loaded", slot, data}` | the slot's stored data (`nil`: nothing stored); ignored for unknown or already ready slots |

On `loaded`, the slot's data becomes, in order:

1. a fresh copy of the defaults;
2. the stored data, after `migrate(data, fromVersion)` if its `_version` is below `config.save.version`
   (missing `_version` counts as 0; `migrate` may change `data` in place and return nil). Records
   (tables without an array part) merge key by key, so new default keys appear inside them too; numbers,
   strings and arrays are replaced. Stored keys the defaults do not know are kept;
3. every top-level key the game changed before the load arrived (compared with its default): writes
   made while loading keep the game's value instead of being lost. For counters, wait for
   `save:ready()` (or `onLoad`) before adding to them.

Then `save:ready()` is true, `config.save.onLoad(save, game)` runs, and the top scene's
`loaded(save)` function runs if it has one. Scenes entered later check `self.save:ready()` in `enter`.
Nested tables are new tables after a load: re-read them from `save` rather than keeping references.
If the merged data differs from what was stored (new defaults, a migration, writes made while loading),
the next check writes it once.

## Snapshot

`game:snapshot().features.save`:

```luau
{
	wait = 7,                       -- steps until the next check
	order = { "main", "settings" }, -- slots in the order they were made
	slots = {
		main = {
			ready = true,
			writes = 3,                -- saves sent for the slot
			data = { coins = 5, opts = { music = 1 } },
			written = "{s5:coinsn5;…}", -- fingerprint of what was last written or loaded (nil: write at the next check)
			touched = false,           -- a touch()/reset() waiting for the end of the step
			fresh = false,             -- reset() before the load: the stored data will be ignored
			defaults = { coins = 0, opts = { music = 1 } },
		},
		settings = { … },
	},
}
```

## Restart and restore

- **`game:restart()`** keeps every slot as it is (data, ready state, what was written): saves outlive
  runs, like the stored data on the host. Only the check window starts over, so a replay checks on the
  same steps every time.
- **`game:restore(snapshot)`** puts every slot back exactly from `snapshot.features.save`: data, ready
  state, written fingerprint, a pending touch or early reset, and the check window. Slots made at run time
  (`save:slot`) are made again with their saved defaults; one that was still waiting for its stored data
  sends its load again. The game then writes the same saves on the same steps as the original. Nested
  keys starting with `_` do not survive a snapshot (snapshots drop them), so avoid them in save data that
  must restore exactly.

## Headless testing

`plunge.headless` has no host, so nobody answers `load`. Either answer by hand:

```luau
run:receive({ kind = "loaded", slot = "main", data = { coins = 5, _version = 1 } })
```

or attach an in-memory host (`plunge.saveHost`, the same function as `save.memoryHost` from
`engine/src/save.luau`):

```luau
local host = save.memoryHost(run)          -- or memoryHost(game); answers loads already sent too
run:steps(1)                               -- loads are answered at the start of the next step
run:scene().save.coins = 5
run:steps(60)
host.store.main                            --> { coins = 5, _version = 1 }
host.writes                                --> 1

-- "Restart" the game with its saved data:
local again = save.memoryHost(plunge.headless(newGame), host.store)
```

The memory host stores a copy of each save in `host.store[slot]` and answers each load with a copy of the
stored data (or nil). Save and load messages still go to `game:drain()`, so tests can assert on them.

## Tern side

The host half (`engine/tern/host_main.luau`, see [tern-adapter](tern-adapter.md)) handles both kinds:
`{kind="save", slot, data}` stores `codec.encode(data)` in `tern.kv` under `plunge.save.<slot>` (at most
512 KiB of encoded data per slot; `tern.kv` rewrites one file per set, so keep `every` at a second or
more); `{kind="load", slot}` reads it back and replies `{kind="loaded", slot, data}`. A failed load
replies `{kind="error", what="load", slot, text}` and then `loaded` with `data = nil`, so the game starts
from its defaults; a failed save replies `{kind="error", what="save", slot, text}` (the top scene's
`receive(msg)` sees both). The outbox relay never drops `save` or `load` messages.
