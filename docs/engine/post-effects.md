# Post effects (feature 18)

Tern CSS filters over the whole game box: the 8-bit screen (`retro()`), the tube (`crt()`), `ripple()`,
`dissolve()`, blur, colour adjustments and `color-matrix()`. Module `engine/src/post.luau` (feature
`post`, order 92: after the camera). The game-wide service is `game.post`; every scene instance has its
own `self.post` with the same methods (the game's stays at `self.game.post`).

The feature only writes `frame.filter`, one CSS filter string (nil when nothing applies), and
`frame.filterTime`, the ripple's clock. The adapter puts them on the game box (`--pl-filter`,
`--pl-ftime`), so the filter covers the canvas layers and the HUD alike, as in the approved mock.

## API

```luau
local post = game.post            -- or self.post in a scene, self.game.post for the game-wide one
post:set(name, params)            -- set one effect at this level (replaces a running pulse of it)
post:set(name, false)             -- off at this level: hides the levels below for this effect
post:clear(name?)                 -- remove one effect (nil: all) from this level
post:get(name) -> params?         -- current params here (a number for scalar effects, mid-pulse too)
post:preset("crt")                -- the approved CRT look; post:preset("crt", false) removes it
post:pulse(name, { from?, to?, seconds, ease? })   -- a timed scalar effect (hit blur, flash)
post:dissolve(seconds, { from?, to?, seed?, ease? }) -- scene transition (default 1 → 0: appears)
post:ripple(x, y, { amplitude?, frequency?, decay?, speed?, seconds? })  -- water, damage
post:enable(on?) -> boolean       -- on, off, or flip (nil); see "Switches"
post:stack() -> string?           -- the composed filter string the game shows now
post:view(scale)                  -- the pane scale (the adapter calls it)
post.presets                      -- preset name → { effect = params }; games may add their own
```

Every method except `get`, `enable` and `stack` returns the post object, so calls chain:
`game.post:preset("crt"):set("saturate", 1.2)`.

## Effects and parameters

All lengths are in **virtual pixels** and all durations in seconds (or `{ ticks = n }` for pulses).

| Effect | `params` | CSS written (scale `s`) |
| --- | --- | --- |
| `ripple` | `{ x, y, amplitude = 3, frequency = 12, decay = 2, speed = 120, seconds = 2 }` | `ripple(x·s px y·s px, amplitude·s px, frequency, decay, speed·s)` |
| `blur` | number (virtual px) | `blur(v·s px)` |
| `brightness`, `contrast`, `saturate`, `opacity` | number ≥ 0 (1 = unchanged) | `brightness(v)` … |
| `grayscale`, `sepia`, `invert` | number ≥ 0 (0 = unchanged) | `grayscale(v)` … |
| `hue-rotate` | degrees (may be negative) | `hue-rotate(v deg)` |
| `color-matrix` | 20 numbers, four rows of five (affine RGBA) | `color-matrix(n n …)` |
| `dissolve` | progress 0 (whole) … 1 (gone), or `{ progress, seed }` | `dissolve(p)` / `dissolve(p, seed)` |
| `retro` | `{ grid = 1, levels = 4, scanlines = .3 }`, or `true` | `retro(grid·s px levels scanlines)` |
| `crt` | `{ curvature = .5, mask = .5, glow = .4 }`, or `true` | `crt(curvature mask glow)` |

The filter list is always composed in this fixed order, whatever order effects were set in:

`ripple`, `blur`, `brightness`, `contrast`, `saturate`, `grayscale`, `sepia`, `hue-rotate`, `invert`,
`opacity`, `color-matrix`, `dissolve`, `retro`, `crt`

Displacement and blur first, then colour, then coverage, then the 8-bit screen and its tube (the manual
pairs them `retro()` first). A scalar effect at its identity (`blur(0)`, `brightness(1)`, …) is left out;
nothing active gives `frame.filter = nil`. Numbers print short: `.3`, `12`, `-45`, at most 4 decimals.

Unknown effects, parameters, presets and eases are errors that list the valid names.

## The CRT preset and the pane scale

`post:preset("crt")` sets `retro { grid = 1, levels = 12, scanlines = .3 }` and
`crt { curvature = .25, mask = .3, glow = .3 }`: at pane scale 4 the string is exactly the approved
`retro(4px 12 .3) crt(.25 .3 .3)`, the retro grid one art pixel at every scale.

`retro()` takes its grid in CSS px and the game box is the virtual size times the whole-number scale
`--s`, so the grid must be `s` px. The manual promises `var()` in any value and `calc()` wherever a
length is accepted, but `retro()`, `ripple()` and `dissolve()` are registered functions whose arguments go
through their own parser, and `ripple()`'s speed is a plain number (px/s) that `calc()` cannot scale.
So the scaling happens in Luau: the adapter calls `game.post:view(s)` whenever the fit changes, and every
length (and the ripple speed) is written as virtual px × `s`. The scale is presentation only: it is not
in snapshots or replay hashes, and headless runs use 1 (`retro(1px 12 .3) …`).

## Timed effects

Timed effects advance once per fixed step, never by wall time: deterministic, replayable, frozen while
the game is paused. Effects on `game.post` advance every step; a scene's advance only while it is the
top scene (like `scene.tweens`). An effect started in a scene's `step` shows its `from` value in that
step's frame.

- **`pulse(name, opts)`** moves a scalar effect from `from` (default: its current value at this level,
  else its identity) to `to` (default: its identity) over `seconds`, with any tweens ease name
  (`linear` by default). Ending at the identity removes the effect; ending elsewhere holds `to`.
  Hit blur: `self.game.post:pulse("blur", { from = 2, seconds = 0.3, ease = "outQuad" })`.
- **`dissolve(seconds, opts)`** is a pulse of `dissolve`, by default from 1 (gone) to 0 (whole): the
  picture materializes. `{ from = 0, to = 1 }` dissolves it away and holds it gone until cleared.
- **Scene transitions**: `game:go(name, { fade = seconds })` (or `game:push`) dissolves the new scene in on
  `game.post` (the kernel records `fade` in `game.transition`; this feature acts on it).
- **`ripple(x, y, opts)`** starts a ripple from (x, y), screen virtual px of the game box (use
  `camera:toScreen` for a world point). Tern drives `ripple()` by the
  element's `-stencil-time` (no ripple at 0), and an element has one clock, so one ripple runs at a time;
  a new one restarts it. The clock is the ripple's age, written to `frame.filterTime` as a CSS time
  (`".25s"`) and mirrored by the adapter into `-stencil-time`. It is removed after `seconds` (default 2;
  `math.huge` keeps it, e.g. water). `frequency` and `decay` are passed as Tern takes them.

Native CSS animation was considered: `filter` lists interpolate in a `transition`, and `-stencil-time`
can run from `@keyframes`. Neither is used, because they run on wall time (a paused game would keep
animating, replays and headless frames would not match), and a `transition` on `filter` would smear
every per-step value. While a timed effect runs the string changes once per step, which costs one
attribute write per frame; otherwise it does not change at all.

## Switches and per-scene overrides

Each effect is looked up from the top scene down to the game: the topmost level that has an entry for it
wins, and an entry of `false` (`self.post:set("crt", false)`) means off. A scene's effects vanish when
the scene exits.

- `game.post:enable(false)` is the game-wide switch (a settings menu "effects off"): no filter at all
  until it is switched back on. Effects keep running underneath.
- `self.post:enable(false)` on a scene hides every effect of the levels below it (the game's and lower
  scenes'); the scene's own effects still apply. A crisp menu: `self.post:enable(false)` in `enter`.
- For a "CRT on/off" setting that keeps other effects: `game.post:preset("crt", settings.crt)`.

## Frame and adapter

The `frame` hook sets `frame.filter` and `frame.filterTime`. The string is rebuilt only when something
that feeds it changed (an effect, a step of a timed effect, the scale, a switch, the scene stack);
otherwise the frame carries the same string as before and the adapter's change check skips it.

The adapter needs (see `docs/engine/tern-adapter.md`):

```css
.pl-game {
	filter: var(--pl-filter, none);
	-stencil-time: var(--pl-ftime, 0s);
}
```

with `frame.filterTime` mirrored to `--pl-ftime` like `frame.filter` to `--pl-filter`, and
`game.post:view(s)` called when the scale changes. Do not put a `transition` on `filter`.

## Snapshot

`snapshot.features.post`, in virtual units only:

```luau
{
	enabled = true,
	effects = { retro = { value = { grid = 1, levels = 12, scanlines = .3 } },
	            blur = { from = 2, to = 0, ticks = 18, elapsed = 5, ease = "outQuad" } },
	scenes = { { scene = "level", enabled = true, effects = { … } } },  -- one per stack entry
}
```

An entry is `{ value = params }` (set; `value = false` is off), a pulse `{ from, to, ticks, elapsed,
ease, seed? }`, or a ripple `{ value = { x, y, amplitude, frequency, decay, speed }, ticks?, elapsed }`.
`game:restore` puts the game's and each scene's effects back (scenes by stack position).
`game:restart` ends the game-wide timed effects (pulses, dissolves, ripples) and keeps set effects and
the switch.

## Example

```luau
game.post:preset("crt")                     -- on by default in the demos

function level.step(self: plunge.Scene, dt: number)
	if self.hero.hurt then
		self.game.post:pulse("blur", { from = 1.5, seconds = 0.25 })
		local sx, sy = self.camera:toScreen(self.hero.x, self.hero.y) -- ripples are in screen px
		self.post:ripple(sx, sy, { amplitude = 2, seconds = 0.6 })
	end
end

function settings.step(self: plunge.Scene)
	if self.input:pressed("toggle") then
		self.crt = not self.crt
		self.game.post:preset("crt", self.crt)
	end
end
```
