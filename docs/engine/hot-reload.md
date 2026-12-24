# Hot reload that keeps state (feature 25, engine side)

When the game's code changes, the new code takes over the running game's state: the player stays in the
same scene, at the same place, with the same score. The engine half is `game:restore(snapshot)`
(`engine/src/restore.luau`): a game made from the new code rebuilds itself from the old game's
`game:snapshot()`. The Tern half (rebuilding and swapping the bundle, carrying the snapshot across)
follows in the adapter.

## Flow

```luau
local snap = old:snapshot()          -- plain data: survives anything that copies plain data
local new = newModule                -- the game module of the new code (plunge.game + scene definitions)
local ok, err = pcall(new.restore, new, snap)
if not ok then
	-- scene renamed, layer gone, a spawn hook refused the saved fields, …: start the new game fresh
	new:restart()
end
```

## What `game:restore(snapshot)` does

1. Checks every scene on the saved stack exists in the new definitions (else errors, changing nothing).
2. Discards the current stack (feature `exit` hooks clean up per-scene services; the scenes' own `exit()`
   does not run).
3. Restores `tick`, `seed`, the RNG state, `paused`, clock stats, `transition`, the entity id counter and
   the input state (held keys and buttons, pointer, gamepad axes; no pressed/released edges).
4. Makes each scene instance fresh (kernel fields, game services, feature `scene` hooks, the new
   definition's functions) and puts its saved fields back (`snapshot.scenes[i].state`, including
   `ticks`) and its `params`. **`enter` does not run.**
5. Re-creates the entities in their saved order with their saved fields, ids, tags, parents and
   children; the entity methods of the new code are copied on.
6. Re-links entity references: wherever a scene field or entity field held an entity (also inside
   tables: `self.enemies[3]`, `bullet.owner`), the snapshot recorded the spot (`snapshot.refs`) and the
   entity goes back there. A reference to an entity that was already removed becomes a removed
   stand-in (`kind = "removed"`, `alive = false`, same id), so `if self.boss.alive` keeps working.
7. Runs feature `spawn` hooks for each entity with its saved fields, so features rebuild their private
   state (sprites, hitboxes, bodies).
8. Runs feature `restore(game, data, state)` hooks with `snapshot.features[name]`.
9. Calls each scene's `restored(state)` (bottom first) if it has one, with its saved fields: the place
   to rebuild what a snapshot cannot hold.

Only between steps: `game:restore` errors inside a step.

## Limits: write scenes so they survive

- **Functions stored in fields are lost**: closures in scene or entity fields, `onDone` callbacks,
  timers' functions. Keep state in plain fields (numbers, strings, booleans, tables of them) and
  behaviour in the scene's and entities' methods; re-create callbacks in `restored(state)`.
- **Private `_` fields are not saved.** Features rebuild theirs in `spawn` or `restore` hooks.
- **Shared tables become copies**: two fields pointing at the same plain table get one copy each
  (entities are the exception: references to them are re-linked). Cycles inside plain tables are cut.
- **Feature state without a `restore` hook starts fresh**: per-scene tweens and timers, camera
  position, … until the feature supports it. Game services keep whatever the new game made.
- Input events queued but not yet applied, and a scene switch requested but not yet applied, are dropped
  (both apply at the next step boundary, so at most one frame's worth).
- Iterating a map (`pairs`) in a restored table may visit keys in another order than before; iterate
  lists when the order matters.
- Through JSON, a sparse table's number keys become strings (`{[5] = x}` → `{"5": x}`); a snapshot kept
  as Luau data has no such issue.

For feature authors: a `spawn` hook must accept the fields it produced itself (a saved `sprite` table,
not only the spawn-time string), and game-level data belongs in `snapshot` + `restore`. See the hook
contract in [core](core.md#extension-registry).

## Example

```luau
function level.enter(self)
	self.hero = self:spawn("hero", { x = 40, y = 100, hp = 3 })
	self.coins = 0
	self.blink = self.timers:every(0.5, function() self.hero.visible = not self.hero.visible end)
end

-- After a hot reload `enter` does not run; the hero, coins and entity references are back, the timer is not.
function level.restored(self, state)
	self.blink = self.timers:every(0.5, function() self.hero.visible = not self.hero.visible end)
end
```

## Testing headless

`engine/tests/restore.test.luau` (run `luau engine/tests/restore.test.luau` from the repo root) plays a
game with two scenes on the stack, parented entities, entity references in scene and entity fields, a
removed entity still referenced, randomness and held input; snapshots it; restores the snapshot into a
new game made from the same definitions; checks the snapshot is identical, `enter` did not run and
`restored` did; then steps both games with the same input and checks they stay identical.

## Tern side

When a package changes (a rebuilt `dist/<game>` that is linked, or Reload plugins), Tern reloads the
plugin: the UI bundle remounts with the new code and the host half restarts, calling each open block's
`init(cx, args, saved)` with what its `save` returned last. The adapter carries the game across:

1. **Bundle → host, while playing.** About once a second of game time (`game.rate` steps), when no relay
   is in flight, the bundle takes `game:snapshot()`, encodes it with the codec and, if it changed and is
   at most 256 KiB, sends it with the next relay (payload field `s`). Only the latest one waits; a
   snapshot is never queued behind another. When `game.tick` goes back (`game:restart()`), a snapshot
   still waiting belongs to the old run: it is dropped and the new run is snapshotted at once.
2. **Host.** Keeps the latest snapshot string in the block's state and calls `cx:save()` at once, so the
   block's `save` result (`{ snap = <string> }`) is current whenever a reload comes.
3. **After the reload.** `init` finds `saved.snap` and offers it: the model carries `snap` and `snapId`
   until the bundle answers (payload `rs = snapId`).
4. **Bundle mount.** Before anything steps or draws, the adapter decodes the offered snapshot and calls
   `game:restore(snap)`; if that errors, `game:restart()` (a fresh start). Scenes' `restored` hooks run
   as described above. Then the adapter gives the game a `blur`: keys and buttons held in the snapshot
   were released (or not) in the old instance, whose events never reach this one, so the first step
   starts with nothing held. (`game:restore` itself keeps the held input, so replays stay exact.)

So the state that comes back is at most about a second old. Opt out per game with
`config.hotReload = false` (the bench does, so its measurements start clean): no snapshots are taken and
an offered one is declined. A bundle remount without a host restart (rare) starts fresh.

Headless check: `games/hello/tests/reload.txt` moves the box, waits for a snapshot, runs the palette's
"Reload plugins" and asserts the box is where it was (the block remounts through the staged loader).
