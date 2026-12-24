# The Tern adapter

The adapter runs a Plunge game inside a Tern block. It has two halves, both in `engine/tern/`:

| File | Runs in | Does |
| --- | --- | --- |
| `ui_main.luau` | the UI bundle (one VM per pane instance) | stage, pane fit, clock, drawing, HUD, input, outbox relay, model queue |
| `host_main.luau` | the host half (`host.luau`) | heartbeat, helper process, saves (`tern.kv`), model queue |
| `heartbeat.luau` | bundle (pure) | clock math: `beat`, `tick`, `hold`, `schedule` |
| `codec.luau` | both halves (pure; shipped beside `host.luau`) | plain data ↔ string |
| `outbox.luau` | bundle (pure) | outbox cap and focus-relay state |
| `panefit.luau` | bundle (pure) | whole-number scale and offsets |
| `canvassplit.luau` | bundle (pure) | layer items → canvas nodes of ≤ 4,000 items |
| `pane.css` | the UI entry's sheet | stage, sensors, game box, canvas nodes, HUD |

The design follows `longshot/spikes/runtime/FINDINGS.md` (Recommendation). The build wiring (the
`-- plunge:game` and `-- plunge:blocks` lines) is in [building](building.md).

## Clock

The UI bundle has no clock and `ui.every(16)` fires only ~40 times a second in a real window. So the
host half runs a **heartbeat** per open block: a drift-free `tern.timer` chain (`due += 16`; when the
host is late by more than a period it starts again from now instead of bursting) that sets
`model.t = tern.now()`, `model.hb += 1` and calls `cx:render()`. While the game reports `paused` the
period is 250 ms; it is stopped in `unmount`.

The bundle advances the game from `update`: each new `t` gives `heartbeat.beat(t, boot)` ms (the
difference to the previous beat), which goes to `game:advance(ms)`. Differences telescope, so the
simulated time equals host time at any callback rate. `ui.every(16)` is only a watchdog: after two
ticks without a beat it extrapolates at the learned host ms per tick, and the next beat pays that back.
One call never advances more than 250 ms (the rest is dropped). The first beat, `t` going backwards, and
a changed `boot` (a reloaded host VM) advance 0. When the game resumes from a pause the base is
forgotten (`heartbeat.hold`), so the slow paused beats do not replay.

The game itself never sees `t`: `advance` turns ms into fixed steps (at most `maxCatchUp` per call).

## Model (host → bundle)

```luau
model = {
	kind = "hello",       -- the block's kind (game.json blocks[].kind)
	t = 81234.5,          -- tern.now() of the latest heartbeat (ms; virtual time headless)
	hb = 4021,            -- heartbeats so far
	boot = "13d4f-2a9c",  -- this host VM; a new value means the host half reloaded
	q = { { n = 57, m = "<codec string of a message>" }, … },   -- queued messages, oldest first
	qn = 57,              -- the last n pushed
	helper = "ready 0.1.0",   -- "none", "starting", "ready <version>", "exited <status>", "failed"
}
```

Models are merged per drawn frame (only the latest arrives), so anything event-like goes through `q`:
each entry has a sequence number `n`; the bundle delivers every entry with `n` above its cursor to
`game:receive` in order, and counts a loss when the first new `n` skips numbers (the host trims the
queue at 256 entries). The bundle acks its cursor on the next relay; the host drops entries up to the
lowest ack of the clients that acked in the last 5 s (several windows can show the same block).

Messages in `q`:

| Message | From |
| --- | --- |
| `{kind="loaded", slot, data}` | a `load` (data nil when the slot is empty) |
| `{kind="pad", pad, button, down}` / `{kind="pad", pad, axis, value}` | helper `pad <n> button|axis …` lines (the kernel turns them into input) |
| `{kind="helper", line}` | every other helper line (`ready`, `pong`, `loaded`, `error`, `pad … connected`), and `exit <status>` when it ends |
| `{kind="error", what="save"|"load", slot, text}` | a save or load that failed |

## Bundle → host: the outbox relay

`ui.send` works only inside an `event` handler, and a sound or save is produced in a step. After each
`update` or watchdog call, `game:drain()` messages go into the outbox; if it holds anything (or the
control state changed), the adapter moves focus between two hidden focusable spans inside the stage
(`pl-ra`, `pl-rb`). The span's `focus` event sends everything in **one** `ui.send(span, "msg", payload)`.
Every other event (keys, pointer, wheel, focus, blur, scroll) sends what is queued directly.

- One relay in flight at a time.
- A `blur` (on a span or the stage) while a relay is in flight is the relay's own hop; any other blur
  is real. A real blur waits for the next callback and becomes `game:input{type="blur"}` unless a focus
  inside the instance comes first (a click on the game moves focus from the span to the stage).
- A relay unanswered for 2 callbacks means focus left the instance: the game gets a blur and relays
  stop until an event shows focus is back.
- The outbox is bounded (128 droppable messages): the oldest `audio` goes first, then the oldest other
  message; `save` and `load` are never dropped.

Payload (encoded with the codec):

```luau
{ b = boot, a = <last queue n delivered>, p = <game.paused>, pads = true?, m = { msg, … }? }
```

The host ignores `a` when `b` is not its own boot.

## Host half

- **Helper.** At block `init`, when `bin/plunge-helper` exists in the package (`game.json` `helper`),
  it is started with `tern.process.spawn` (absolute path, cwd = plugin dir, stdin kept open), once per
  block. Stdout lines become queue entries (above); `audio` messages write their `line` to its stdin;
  the first payload with `pads = true` (the game binds any `pad:`/`padN:` action) sends `pads on`. It is
  killed (stdin closed, then SIGTERM) in `unmount` and in `tern.on("unload")`.
- **Saves.** `{kind="save", slot, data}` stores `codec.encode(data)` (a string) in `tern.kv` under
  `plunge.save.<slot>`; `data = nil` deletes the slot. At most 512 KiB of encoded data per slot:
  `tern.kv` keeps one JSON file and rewrites all of it on every set, so it is meant for small state.
  `{kind="load", slot}` reads it back and queues `{kind="loaded", slot, data}`.
- `{kind="log", text}` goes to `tern.log.info`.
- Every callback that can run after `unmount` (timer, helper stdout and exit) checks a `dead` flag first:
  `cx:render()` after unmount raises.

## Codec

`codec.encode(value) -> string`, `codec.decode(string) -> value`. Plain data only: nil (top level),
booleans, numbers (negative, fractional, ±inf, NaN, -0), strings with any bytes, and tables keyed by
booleans, numbers or strings, nested. Deterministic: the array part first, then the other keys sorted.
The output is valid UTF-8 with no control bytes: `"`, `\`, control bytes and (in strings that are not
valid UTF-8) bytes ≥ 0x80 are written `\hh`. Cycles and functions raise `codec: …`; so does malformed
input. A message the codec refuses drops its batch (the stage shows `data-send-error`).

Both halves require the same module: the bundle includes it, and the build copies it beside `host.luau`
(see [building](building.md), "Adapters").

## Pane fit

The stage fills the pane. Two hidden scrollers measure it: one with a 100000 px child (`pl-sc`) and one
with a 200% child (`pl-ss`), both scrolled to their end. A programmatic scroll to the end reports
`scroll` with `clientWidth`/`clientHeight`; left at the end, the first reports when the pane grows and
the second when it shrinks. On a new size the adapter picks `s = max(1, floor(min(W/VW, H/VH)))`,
`ox = floor((W − VW·s)/2)`, `oy = floor((H − VH·s)/2)` (not below 0), sets `--s`, `--ox`, `--oy` on the game
box with `ui.attr` (inline `style` faults), redraws every layer and re-arms the sensors (only after a
change, or the two ping each other forever). The watchdog re-measures about once a second. The stage
mirrors `data-fit="WxH@s"`. The host `resize` hook is not used (it reports cells, not px).

## Drawing a Frame

- Each frame layer gets canvas nodes `cv:<layer>:<i>` (created on demand, reused), stacked by `--z`
  in frame order. Each node draws `{ {"transform", {s,0,0,s,0,0}, items} }`: the whole-number scale is
  one transform item, so the drawn pixels stay crisp.
- A layer whose items count (children of `clip`/`transform` included) is at most 3,999 is passed as is,
  without copying. A bigger one is split into nodes of at most 4,000 items in paint order; a container
  that does not fit is split too, each node getting a copy of it (same matrix or clip) around its share.
  A camera layer arrives as one `{"transform", {z,0,0,z,ex,ey}, inner}`: it becomes one such transform
  per node.
- `layer.class` (optional string) is added to the layer's nodes (`cv <class>`), updated only when it
  changes. Later features (perspective planes, lighting) style layers this way.
- Layers are redrawn when the game stepped since the last draw, when the layer's item table changed
  identity, or after a scale change; a callback in which the game did not step draws nothing. A layer
  that no longer appears is cleared.
- `frame.clear` → `--pl-clear` (the game box background); `frame.filter` → `--pl-filter`
  (`filter: var(--pl-filter, none)` on the game box, so any Tern CSS filter value works).
- HUD nodes go into position containers (`top-left` … `bottom-right`, plus `left`, `center`,
  `right`), keyed `hud/<key>` and diffed: created, updated (class, `x`/`y` offsets in virtual px through
  `--hx`/`--hy`, text) and removed. Text nodes get class `pl-pill`, other kinds `pl-node pl-<kind>`, plus
  the node's `class`. Each node mirrors its text into `data-text`.
- The stage mirrors `data-tick` (game tick), `data-scene`, `data-fit`, `data-kind`, and once a second
  `data-relay="<requested>/<fired>/<unanswered> dropped=<n> qlost=<n>"`.

## Input

Bound on the stage (events bubble from the relay spans): `keydown`/`keyup` (`key = ev.value`),
`pointerdown`/`pointermove`/`pointerup` (`x, y` in virtual px: `floor((ev.x − ox)/s)`, `button`),
`wheel` (`dx, dy`), `focus`/`blur`. Blur handling is described under the relay.

## Limits

- Every bundle hook has 50 ms; real-window CPU is 3–6× headless. The split path reuses pooled lists;
  only the container copies are allocated per frame.
- At most 64 pending `ui.after`/`ui.every` timers (the adapter uses one).
- `ui.send` payload size is not documented by Tern; very large saves travel in one payload.
- `ui.focus` acts only while focus is inside the instance or nowhere: with focus elsewhere, messages
  wait in the outbox until the next event.
- While a HUD text field has focus the relay would steal the caret; HUD nodes are display-only today.
- Multiple windows showing one block each run their own simulation; each sends its own sounds.

## Testing

Unit tests (`luau engine/tests/<name>.test.luau`): `tern_codec`, `tern_heartbeat` (equal simulated time
at 40/60/120 callbacks a second, stalls, resets, the host schedule), `tern_outbox`, `tern_panefit`,
`tern_canvassplit`, and `tern_ui` (the bundle adapter driven with a fake `ui` and hand-made models).
The host half has no unit test (it needs the `tern` global); the scenarios cover it.

Scenarios in `games/hello/tests/` (`tern plugin test`): `open` (open and move), `fit` (`data-fit` scale at
three viewport sizes, shots), `clock` (holding → for 1000 ms of host time moves the box 60 ± 1 steps),
`save` (S saves, L loads, the HUD shows `loaded=160`).

## Live-window check (to do, one session)

Headless runs cannot measure timing. A bench block with heartbeat buttons (P 16 / 8), a sound on every
step, busy-host buttons and the counters below, each mirrored into a `.bench-status` text line of
`key=value` pairs, measured with `tern ctl perf mark` / `perf since` around each 5 s window of real time:

1. Idle, P=16, then P=8: `every`/s, `update`/s, beats/s, `gaps` (beats merged), drawn frames/s and display
   refreshes/s (perf), CPU/GPU p50/p95, `sim` ms ÷ `host` ms (must be 1.00 ± 0.01) and `count` ms ÷ `host`.
2. Timestamp deltas seen in `update`: p50/p95/max of consecutive `t` differences, and the host-side
   staleness of the `t` the bundle reports back (real ms, p50/p95/max).
3. A sound on every step for 5 s: relays requested/fired, host-side delay beat → `event` in real ms and in
   beats (pass: p95 < 2 frames = 33 ms), helper write → ack.
4. 30 `tern ctl key x` during relays and one 500 ms hold: `kdx=30+1`, `kux=30+1`; a screenshot during
   relays (no focus ring, no scroll jump).
5. The same with 2000 canvas sprites drawn from `update`: rates, CPU p95, `sim/host`.
6. `busy300`: late skips, longest freeze, `sim/host` after it.
7. Window `resize` to three sizes: `fit` (W×H, s) follows each, and a shot looks crisp.

Counters/attributes: `data-every`, `data-upd`, `data-beats`, `data-gaps`, `data-dt` (p50/p95/max of `t`
deltas), `data-sim`, `data-host`, `data-count`, `data-steps`, `data-relay-req`, `data-relay-fired`,
`data-relay-ms` and `data-stale-ms` (host-computed, fed back in the model), `data-kdx`, `data-kux`,
`data-fit`, `data-fitn`, plus a visible tick counter.

Also to look at live: a focus ring or scroll jump on the hidden spans, VoiceOver announcing each hop,
IME state across relays, the CSS-transform vs canvas-transform crispness at the real device scale.
