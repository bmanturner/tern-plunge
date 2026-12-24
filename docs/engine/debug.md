# Debug tools (feature 17)

A hitbox overlay, frame and tick counters, pause and single-step. Module `engine/src/debugtools.luau`
(feature name `debug`, order 95). The service is `game.debugtools`, also `self.debugtools` in every scene.

## Keys

| Key | Action |
| --- | --- |
| F1 | show / hide the overlay |
| F2 | hitbox outlines on / off (from a hidden overlay: shows it with the outlines on) |
| F3 | pause / resume |
| F4 | single-step: pauses if running, then runs exactly one fixed step |

The keys act the moment they arrive in `game:input`, not at the next step, so they work while the game is
paused (a paused game runs no steps). They are swallowed: no game action and no input source ever sees
them, even if the game binds the same key. A repeated keydown (key held) acts once; `blur` forgets held
keys. The feature wraps `game.input` (a plain function field) from its `game` hook to do this.

## Config

```luau
plunge.game({
	debug = {
		enabled = false,     -- overlay shown at start
		hitboxes = true,     -- outlines shown while the overlay is
		color = "#0f0",      -- outline colour (default: collide's "#0f0")
		at = "bottom-left",  -- where the counters sit (any HUD `at` position)
		keys = { toggle = "F1", hitboxes = "F2", pause = "F3", step = "F4" },
	},
})
```

`keys` entries left out keep their default; an entry set to `false` has no key; `keys = false` turns every
debug key off (the keys then reach the game like any other). Keys use DOM key names; single letters
match either case. Binding one key to two debug actions is an error.

## API

```luau
local dbg = game.debugtools          -- or self.debugtools in a scene
dbg:toggle(on?) -> boolean           -- overlay on (true), off (false) or flipped (nil)
dbg:hitboxes(on?) -> boolean         -- outlines inside the overlay, same convention
dbg:pause()                          -- game:pause()
dbg:resume()                         -- game:resume()
dbg:step(n?) -> tick                 -- pauses if running, then runs exactly n (default 1) game:step()s
dbg:counters() -> table              -- refreshed now; one reused table
dbg.enabled, dbg.showHitboxes        -- the current settings
dbg.frames                           -- frames drawn so far
dbg.framesPer60                      -- frames drawn per 60 ticks (last full window), nil until measured
dbg.stepped                          -- steps run by dbg:step
```

`counters()` holds `tick`, `steps` (run by the last `advance`; 0 once an advance runs while paused),
`frames`, `framesPer60`, `entities` (alive and visible, on every scene of the stack), `droppedMs`
(`game.clock.droppedMs`), `paused` and `stepped`.

**Frames per 60 ticks** stands in for an FPS readout (the kernel has no clock, only ticks): a window
starts at a drawn frame and closes at the first frame 60 or more ticks later; the value is the frames
drawn in it scaled to 60 ticks, rounded. 60 means one frame per tick, 30 one frame every two ticks.
Frames drawn while paused restart the window instead of counting.

## Frame

Every frame (overlay on or off) the `frame` hook adds to `frame.debug`: `frames`, `framesPer60`,
`overlay` (enabled), `hitboxes`, `stepped`, next to the kernel's `tick`, `steps`, `alpha`, `paused`,
`droppedMs`, `entities`, `scene`.

With the overlay on:

- **Hitboxes** (when `hitboxes` is on): one layer named `"debug-overlay"` is appended after every other
  layer, so the outlines draw on top of the world. It holds `collide.debugItems(scene, …)` for each scene
  on the stack (bottom first): stroke-only `rect`s in world coordinates, circles as fully rounded rects.
  Each scene's outlines go through that scene's camera: when its transform is not the identity they are
  wrapped in one `{ "transform", { zoom, 0, 0, zoom, ex, ey }, items }` item (reused every frame), the
  same matrix the camera gives the scene's world layers (parallax factor 1). The layer is absent while
  the overlay or the outlines are off.
- **Counters**: one HUD text node, key `"pl-debug"`, class `"pl-debug"`, at `config.debug.at`
  (default `bottom-left`), a few short lines:

  ```
  tick 61 +1             tick, +steps run by the last advance
  frames 61 (60/60t)     frames drawn (frames per 60 ticks, "-" until measured)
  ents 1 drop 0ms        entities drawn, dropped ms
  PAUSED                 only while paused
  ```

  The node table is reused; it is appended to `frame.hud` after every scene's and feature's HUD nodes.

## Example

```luau
local game = plunge.game({
	size = { 320, 180 },
	debug = { enabled = true },
})

function level:step(dt: number)
	if self.input:pressed("cheat") then
		self.debugtools:hitboxes(true)
	end
end
```

## Testing headless

```luau
local run = plunge.headless(game, { seed = 7 })
run:steps(1):press("F3")                          -- paused at once, no step needed
assert(game:advance(100) == 0)
run:press("F4")                                   -- exactly one more tick
local frame = run:frame()
print(frame.debug.stepped, frame.debug.frames)
print(run:snapshot().features.debug)              -- { enabled, hitboxes, stepped }
```

`run:press("F1")` goes through `game:input`, so it toggles the overlay before any step runs. The snapshot
leaves out the frame counters (they depend on how often a host draws, not on the simulation).

`engine/tests/debugtools.test.luau` covers the keys (toggle, swallowing, repeats, custom keys, `keys =
false`), pause stopping ticks, single-steps while paused and while running, hitbox items only while
enabled and through the camera, the counters and frames per 60 ticks after N advances, and bad config.

## Tern side

Nothing Tern-specific: the adapter draws `"debug-overlay"` like any other layer (an extra canvas on top)
and the counters like any other HUD text pill (line breaks kept). F1–F4 arrive as ordinary
`keydown`/`keyup` events. The `/* debug */` section of `engine/tern/pane.css` styles `.pl-debug`: small
monospace text (`5px × --s`) on a dark translucent background.
