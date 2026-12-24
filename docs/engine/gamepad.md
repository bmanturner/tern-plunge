# Gamepad (feature 24)

Game controllers on top of the kernel's pad buttons ([input](input.md)): analog sticks for actions, a
radial deadzone, stick-as-button with a threshold, connection tracking, the last device used (for
button prompts), and the host request that starts the helper's controller reader.

The kernel already turns host `pad` messages into `pad` / `padaxis` input events and binds
`pad:<button>` (any pad) and `pad<n>:<button>` (pad n). Pads are numbered as the helper numbers them:
0 for the first controller, 1 for the second. Button names: `a b x y lb rb lt rt back start ls rs up
down left right` (`up down left right` are the d-pad). Axes: `lx ly rx ry` (sticks, -1..1, **y
positive = down**) and `lt rt` (triggers, 0..1).

## Bindings

```luau
local game = plunge.game({
	actions = {
		left  = { "ArrowLeft",  "pad:left",  "pad:lx-" },  -- d-pad and left stick
		right = { "ArrowRight", "pad:right", "pad:lx+" },
		up    = { "ArrowUp",    "pad:ly-" },
		down  = { "ArrowDown",  "pad:ly+" },
		jump  = { " ", "pad:a" },
		aim   = { "pad:rt+" },                              -- a trigger as a button
	},
	gamepad = { deadzone = 0.15, threshold = 0.5, release = 0.4 },  -- the defaults
})
```

Stick bindings are `pad:<axis>-` / `pad:<axis>+` (any pad) or `pad<n>:<axis>±` (pad n) for any axis.

- **As a button**: the binding presses when the axis passes `threshold` in its direction and releases
  when it falls back under `release` (default 0.8 × threshold), so a stick resting near the threshold
  does not chatter. `pressed` / `held` / `released` work as for keys, edges included (a flick out and
  back inside one step gives both `pressed` and `released`). The raw names work too:
  `input:keyHeld("pad:lx+")`.
- **As an axis**: `input:axis("left", "right")` is analog when a stick drives it. Keys and buttons
  (d-pad included) give -1, 0 or 1; each pad's sticks give *positive minus negative* after the
  deadzone; the largest magnitude wins, across pads and against the keys. So holding → while the stick
  leans left at 0.5 gives 1, and a stick alone at half deflection gives about 0.5.
- **Deadzone**: sticks use a radial deadzone (the length of `(lx, ly)`), rescaled so its edge reads 0
  and full deflection reads 1, direction kept; a small x with a large y is not cut off as an axial
  deadzone would. Triggers use the same value along their one axis.

## API (`self.input` in scenes, `game.controls` on the game)

```luau
input:axis(negative, positive) -> number      -- analog with sticks (above)
input:stick("left" | "right", n?) -> x, y     -- after the deadzone, each -1..1; n nil = the most deflected pad
input:lastDevice() -> "keyboard" | "pointer" | "pad"
input.deadzone, input.threshold, input.release  -- settable at run time
input.pads                                    -- same table as game.pads
game.pads[n] -> { name = string, connected = boolean }   -- every pad seen, kept after disconnect
function scene:onPad(n, connected, name) end  -- the top scene hears connects and disconnects
```

- **Connections.** The helper reports `pad <n> connected <name>` and `pad <n> disconnected`; the Tern
  host half passes them on as `{kind="helper", line=…}`. Hosts may instead send
  `{kind="pad", pad=n, connected=true|false, name=…}`. Either becomes an input event,
  `{type="padconnected", pad, name}` or `{type="paddisconnected", pad}`, applied at the next step like
  any input (it is in `input.applied`, so replays reproduce it). Then `game.pads[n]` is updated and the
  top scene's `onPad(n, connected, name)` runs, before its `step`. A disconnect releases every button
  and stick button of that pad (with released edges) and zeroes its axes.
- **Last device**: a keydown sets `"keyboard"`, a pointer press, move or wheel `"pointer"`, a pad
  button press or an axis beyond the deadzone `"pad"`. Releases and stick drift change nothing. It
  starts as `"keyboard"`.
- **Blur** releases stick buttons like every other source. Analog values stay, because the helper
  reports controllers whether or not the game has focus and only sends changes; the next report past
  the threshold presses again.
- **Pads on.** The helper touches no controller until it gets `pads on`. When any action in
  `config.actions` binds a `pad…:` name, the game sends `{kind="audio", line="pads on"}` once, at
  creation (the first `drain`); an `input:bind` that adds the first pad binding later sends it then.
  `audio` lines go to the helper's stdin verbatim, and the helper's protocol carries `pads on` on that
  same stdin.
- **Connects start from rest.** After a connect (and after every `pads on`) the helper reports each
  button and axis from 0 again, so a `padconnected` first releases what that pad held and zeroes its
  axes; the presses that follow it count. `onPad` runs only on a change (a repeated connect with the
  same name is silent).
- **A new helper process.** The host forwards helper output as `{kind="helper", line}`. On
  `exit <status>`, every connected pad is disconnected. A `ready` after an earlier `ready` or `exit` is
  a new helper (a restart or hot reload): connected pads are disconnected, and if pads are bound
  `pads on` is sent again, after which the helper announces the controllers that are plugged in.
- Snapshots: `snapshot.features.gamepad = { lastDevice, pads = { { pad, name, connected }, … },
  sticks = { "pad0:lx+", … } }` (the stick buttons held). `game:restore(snapshot)` rebuilds pads, stick
  buttons and the last device from it, and the per-pad stick values from the restored input axes, so
  a restored game steps exactly like the original. `game:restart()` keeps the pads (they are still
  plugged in) and clears sticks, stick buttons and the last device, like the kernel clears input.

A standalone input state (`plunge.input.new`) has none of this until
`require("../engine/src/gamepad").attach(input, { deadzone = …, threshold = …, release = … })`.

## Example

```luau
function level.step(self: plunge.Scene, dt: number)
	local input = self.input
	self.hero.x += input:axis("left", "right") * 90 * dt  -- analog on a stick, full speed on keys
	local ax, ay = input:stick("right")
	self.aim = math.atan2(ay, ax)
	self.prompt = if input:lastDevice() == "pad" then "Press A" else "Press Space"
end

function level.onPad(self: plunge.Scene, n: number, connected: boolean, name: string)
	if not connected then
		self.game:push("paused")
	end
end
```

## Testing headless

```luau
local run = plunge.headless(game)
run:receive({ kind = "helper", line = "pad 0 connected Test Pad" })
run:receive({ kind = "pad", pad = 0, axis = "lx", value = -0.8 }):steps(1)
assert(run:scene().input:axis("left", "right") < -0.7)
run:press("pad:a"):steps(1)            -- pad buttons through the runner
run:receive({ kind = "helper", line = "pad 0 disconnected" }):steps(1)
```

`engine/tests/gamepad.test.luau` covers analog axes, the radial deadzone, the threshold and release
point, keys and stick combined, edges inside one step, connections, the last device, blur, the
`pads on` request, a new helper process, restore and restart.

## Tern side

The host half spawns the helper and writes each `audio` message's `line` to its stdin verbatim, so the
engine's `pads on` reaches it unchanged. Helper `pad <n> button|axis …` lines come back as
`{kind="pad", …}` messages (the kernel makes input of them); `pad <n> connected|disconnected` lines come
back as `{kind="helper", line}` (this feature handles them). Without a helper nothing reports pads and
everything above reads as idle.

To try controllers without hardware, run the helper with `--fake-pads <file>`: each `pads on` replays a
timed list of pad lines. `games/hello/fixtures/pads.txt` is an example (connect, press and release A, push
the left stick left and let go, disconnect):

```
@0    pad 0 connected Plunge Fake Pad
@100  pad 0 button a 1
@250  pad 0 button a 0
@450  pad 0 axis lx -0.7
@950  pad 0 axis lx 0
@1200 pad 0 disconnected
```
