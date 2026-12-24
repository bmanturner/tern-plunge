# Runtime spike: clock, bundle → host relay, pane fit (Tern 1.0.3, macOS arm64, headless only)

Tags: **MEASURED** = I ran it; the command and the raw number follow (raw readouts in `results/`).
**DOCS** = manual page:line (pages dumped with `tern docs PAGE`; `tern.d.luau` from `tern plugin types`).
**UNKNOWN** = not settled; what I tried follows. **[INFERENCE]** = my reading beyond the numbers.
No real window was opened. "Headless" below means `tern shot` (virtual time: the clock moves only on
`wait`, in 8.33 ms frames) unless it says **serve-rt**: a private `tern serve` on its own socket with a
sandboxed `HOME`, left idle for real seconds, which keeps its clock in step with real time while a host
timer is pending (MEASURED §1e). Serve-rt is the closest to a window I could get; it still has no window,
no daemon socket and no display.

## Rerun

```sh
cd longshot/spikes/runtime
./all.sh                     # everything below, ~1 min; short readouts → results/*.txt
./run.sh scen/relay2.txt --size 1200x700@1      # one scenario (light theme only, runs once)
./serve_rt.sh "Spike Relay Two" s1 3            # real-time pacing on a private tern serve
python3 tools/pixcheck.py ../../../out/spikes/runtime/runs/fit2x/fit-*.png   # pixel reads of a fit run
cd clock && luau clocksim.luau                  # the clock model (no Tern)
```
Run output goes to `out/spikes/runtime/` (`runs/<label>/` holds stdout, shots, layout JSON, host logs).

Files:
- `pkg/` one package, six block types sharing `host.luau` + `ui.luau` (mode comes from the model's `cfg`):
  `clock` (heartbeat, simulation in `update`, no relay), `relay1` (focus relay, one node + refocus stage),
  `relay2` (focus relay, two nodes ping-pong), `relaysc` (scroll relay), `everyrelay` (simulation in
  `ui.every`, focus relay), `fit` (pane measurement and test pattern). `bin/helper.pl` is the helper
  stand-in: logs each stdin line with a wall timestamp, answers `play <id>` with `ack <id>`,
  `burst <n>` with n lines, exits on stdin EOF. The host spawns it per block and kills it in `unmount`
  and `tern.on("unload")`. `tile.png` (16×16, 1-px red/blue checker) from `tools/mkpng.py`.
- `scen/*.txt` scenarios (`run.sh` prepends `plugins load <pkg>`), `serve_rt.sh`, `perf.sh`, `all.sh`,
  `vals.sh` (bundle readout from `boxes`), `tools/pixcheck.py` (stdlib PNG decoder + crispness checks).
- `clock/clock.luau` reference clock (`--!strict`, passes `luau-analyze`), `clock/clocksim.luau` its model.

How the numbers are taken: the host stamps each heartbeat with `tern.now()` (virtual headless) and
`os.clock()` (wall). The bundle tags every outgoing message with the heartbeat `seq` whose `update` ran the
step; the host computes `tern.now() − t(seq)` (`_v`, virtual ms) and `os.clock() − w(seq)` (`_w`, wall ms)
when the message arrives in its `event`, and the number of heartbeats in between (`beats`).

## 1. Clock and cadence

**1a. What the manual offers (searched every surface).** DOCS: the bundle has no clock
(`tern.d.luau:16-17` "All callbacks are discrete, not animation/scroll callbacks … No I/O, clock or process
APIs exist"). The only time a bundle sees is `PaneEvent.time`, pointer events only (`tern.d.luau:254`).
The bindable events are a fixed list without any animation, transition or frame event
(`tern.d.luau:36-38`); `styles_css.md:651` mentions `animationend` only to say scroll-driven animations
fire none. No `requestAnimationFrame`, `ResizeObserver`, `devicePixelRatio`, `visibilitychange`,
`transitionend` anywhere in the 104 pages (grep). `ui.every` ≥ 16 ms (`tern.d.luau:63-66`). The host
half has `tern.now()` (monotonic ms, the run's virtual time headless, `reference_api-shared.md:255-265`)
and one-shot `tern.timer` (virtual time headless, `:278-317`), but no per-frame hook: `BlockDef` hooks are
`init/model/event/resize/key/save/unmount` (`reference_api-host.md:46-63`). The surface protocol's
"Time and animation" (`protocol_documents.md:209-219`) clocks only Tern's own motion kinds ("ages, not
times"). The TSP `resize` and `visible` events (`protocol_input.md:422,425`) reach terminal programs, not
plugin blocks. The SDK's own clocks use the same pattern I measure: a host `tern.timer` + `cx:render()`
(`examples_longrun.md:94-113`).

**1b. Heartbeat cadence, headless** (MEASURED `results/clock{8,16,33}.txt`: block `clock`, host heartbeat
period P, simulation in `update`, 2000 ms of virtual time after the counters reset):

| P | host beats | bundle `update`s | beats lost (coalesced) | `ui.every(16)` calls | every calls that saw no new `t` | simulated ms (update deltas) |
|---|---|---|---|---|---|---|
| 8 | 250 | 242 | 9 | 120 | 0 | 2000.0 |
| 16 | 125 | 126 | 0 | 120 | 0 | 2000.0 |
| 33 | 60 | 61 | 0 | 120 | 59 | 1983.3 (= host span 1983.3) |

Headless frames are 8.33 ms (beat gaps are multiples: P=16 → p50 16.667, min 8.333). Every beat that is
not merged inside one frame reaches `update` as its own call. The simulated total equals the host's span
exactly, because the deltas telescope. Over 4 s (`scen/clock16.txt`) the `update` method gave 4003.3 ms for
a 4020 ms host span (the first beat advances 0), and counting `ui.every` calls gave 4016.7.

**1c. Real-time pacing (serve-rt, MEASURED `results/serve-*.txt`, 3 s real, P=16):**
- `ui.every(16)` fired **118–126 times in 3.06–3.08 s = 38–41/s**, the same ~40/s the perf spike saw in the
  real 120 Hz window. So the 2/3-speed effect is not a window artifact: a 16 ms timer lands on the next
  8.33 ms frame after it is due and the next due time counts from there [INFERENCE: 25 ms period].
- Host beats 191–192 in 3.06 s (62/s; drift-free schedule; gap p50 13–14 ms, p95 25–27 ms, max 28 ms
  virtual: host timers are frame-quantized here too). **Every beat reached `update`** (`gaps=0`; `upd`
  ≥ beats because queue changes also render).
- Simulation from `update` deltas: 3088.5 ms against a host span of 3080.2 ms; counting `ui.every` calls
  would have given 118 × 16.67 = 1967 ms (0.64×).

**1d. Staleness of the timestamp** (time from the host stamping `t` to the host receiving a message the
bundle sent after reading it): headless `seen_stale_v` 0 ms virtual (same frame; `results/relay2.txt`),
0.12 ms wall p50, 0.18 p95. Serve-rt, simulation in `update`: **0.91 ms p50, 1.40 p95, 2.33 max**
(`results/serve-relay2.txt`, n=162). Simulation in `ui.every` reading the latest `t`: 12.9 / 24.0 /
26.9 ms (`results/serve-everyrelay.txt`): a tick waits for the next timer slot.

**1e. Cost.** Host Lua per beat (timer callback + `cx:render()` queueing): 0.001 ms headless, serve-rt
0.016 ms p50 / 0.026 p95 / 0.045 max; `model()` 0.001 / 0.006 / 0.017 ms (`os.clock`). Bundle: `perf since`
over 2 s on serve (`results/perf.txt`): drawn-frame CPU p50 0.10–0.15 ms with the heartbeat on vs 0.17 idle,
GPU 0.38 ms. `perf` counts drawn frames only (8–20 per 2 s here, because the readout redraws every 15
updates), so the per-`update` cost of a beat is below what it can resolve [INFERENCE: tens of µs].

**1f. Busy host.** Headless a handler that spins 1500 ms of wall time does not move virtual time:
`beat_gap_w` max 1500.6 ms, `beat_gap_v` max 16.667, no late skip, no budget fault (host budget is 2 s)
(`results/busy.txt`). Serve-rt, a 300 ms spin: one late skip, beat gap 288 ms virtual / 347 ms wall, the
simulation caught up within its 250 ms clamp (4094.6 simulated vs 4086.3 host span;
`results/serve-relay2.txt`). This is timing-dependent; a daemon behaves like serve-rt [INFERENCE].

**1g. The ~0.3 s idle cut** (bridge spike: a child's pipe does not wake an idle headless run). Under `tern
shot` nothing runs between scenario lines; `wait 3000` fired 250 beats in order (`clock16`). Under serve, a
pending host timer keeps the session's clock running in real time: 126 beats arrived during a 2 s shell
`sleep` with no ctl input (`span_v` 2017 ms, `span_w` 2024 ms). So the heartbeat itself is not cut.
Harness artifact found on the way (MEASURED): **`tern serve` reloads a freshly `plugins load`ed package once,
about 0.3 s later** (new host VM, `init` again, a second helper `START` in its log, bundle remounted; with
no edits and no other serve running). Open blocks ≥ 1 s after `plugins load` on serve. Also: a stray
earlier serve watching the same package reloads on every edit and shares the sandboxed `HOME`; kill it
(`serve_rt.sh` now kills its own on exit).

**1h. The clock model** (MEASURED `luau clocksim.luau`, `results/clocksim.txt`; no Tern: heartbeat P with
timer jitter, beats delivered once per drawn frame latest-wins, `ui.every` at R/s, 10 000 ms real):

| case | count `ui.every` | `update` deltas | hybrid (`clock.luau`) | hybrid p95 / max step | longest freeze |
|---|---|---|---|---|---|
| headless: tick 60, frame 120, beat 16 | 10000 | 9971.5 | 9971.5 | 16.8 / 16.8 | 33.5 |
| window: tick 40, frame 120, beat 16 | **6666.7** | 9975.0 | 9975.0 | 18.0 / 18.0 | 33.5 |
| tick 120, frame 120, beat 8 | **19983.3** | 9976.8 | 9976.8 | 9.0 / 17.5 | 25.0 |
| slow draws: tick 40, frame 40 | 6666.7 | 9975.0 | 9975.0 | 35.0 / 35.8 | 50.0 |
| remote link, 0–40 ms latency | 6666.7 | 9941.8 | 9941.8 | 35.2 / 51.5 | 58.5 |
| host stall 300 ms | 6666.7 | 9970.2 | 9970.2 | 18.0 / 66.2 | 58.2 |
| host stall 1500 ms | 6666.7 | 9963.8 | 8947.5 (250 ms clamp, by design) | 18.0 / 250 | 1233.5 |

The `update`-delta total is equal at every callback rate (the missing ~25 ms is the first beat and the
undelivered tail). The `ui.every` watchdog keeps the game moving through a stall and pays the extrapolation
back on the next beat, so totals stay equal; it only drops time past the catch-up clamp.

**1i. What depends on timing (needs the live window):** the `update` rate a real window delivers for a
16 ms and an 8 ms heartbeat (credits allow one per drawn frame, `protocol_operations.md:5-14`), whether the
window draws a frame per update, the beat-to-`update` latency and its jitter, `ui.every` in the window
(perf spike: ~40/s), host timer precision in the real daemon, the frame cost of drawing from `update`, and
everything in §2 measured in wall ms. Headless results that do **not** depend on timing: the telescoping
total, no lost beats when beats are slower than frames, the queue/loss logic, relay correctness, key
delivery during relays, fit selection, crispness.

## 2. Bundle → host outside an event

**2a. Baseline.** MEASURED again: `ui.send` from `update` raises `UI send requires an event handler`
(bridge spike 1b). DOCS: "Route a user event … Rendering must not feed its own model updates"
(`tern.d.luau:68-69`). `ui.after(0)` from `update` never fired headless (bridge). `ui.cap.call` → `reply`
needs a capability the user approves in Settings, so it is not a default path (not tried).

**2b. Strategies** (MEASURED, `results/<scenario>.txt`; simulation at 60 steps/s, a "sound" every 6 steps,
then 30 `key x` 16 ms apart, a 500 ms held `x`, then a sound on every step; delay = step's heartbeat →
host `event`):

| strategy | delay virtual (p50/p95/max) | delay wall headless | beats late | keys x down/up | stage focus churn | focus elsewhere | 60 relays/s |
|---|---|---|---|---|---|---|---|
| `relay2`: `update` → `ui.focus` on the other of two hidden nodes; send in their `focus` event | 0 / 0 / 0 ms | 0.12 / 0.17 / 0.28 ms | 0 | 31/31 (target ra/rb, bubbled to the stage binding) | 1 blur total | relays stop (see 2c) | 119/119, 0 late |
| `relay1`: one hidden node, send, `ui.focus("stage")` back | 0 / 0 / 0 | 0.11 / 0.16 / 0.23 | 0 | 31/31 (target stage) | 1 focus + 1 blur per relay (84/83) | relays stop | 119/119 |
| `everyrelay`: simulation in `ui.every`, relay as `relay1` | 8.3 / 16.7 / 16.7 | 0.15 / 0.40 / 2.2 | ≤ 1 | 31/31 | per relay | relays stop | — |
| `relaysc`: `ui.scroll(sc, 0, 1e6)` on a hidden scroller; send in its `scroll` event | 0 / 8.3 / 8.3 at 10/s | 0.09 / 0.16 / 0.21 | 0 | 31/31 | none | **keeps working** | **fails**: at 20/s 1 of the next 20 requests fired, then stuck (13 fired of 67 requested) |
| fallback: queue until the next input event (`clock` block, `report` click) | 975 / 1867 / 1967; serve-rt 1705 p50, 3197 p95 | — | 61 p50, up to 204 | — | none | — | — |

Serve-rt (real pacing, `results/serve-relay2.txt`): `relay2` with a sound on every step, 190 sounds in 3 s
→ 168 relays (lines batch when two are pending), all delivered: **0.90 ms p50, 1.40 p95, 2.33 max** from
beat to host `event`, 0 beats late. Host → helper `write` → `ack` back: 0.63 / 1.04 / 1.13 ms round trip
(headless 0.09 / 0.11). `everyrelay` in serve-rt: 13.3 / 14.4 / 27.4 ms, ≤ 1 beat. **Condition met
headless with a wide margin: a sound triggered in a step reaches the helper stand-in in the same frame
(`relay1`/`relay2`), or within one frame (`everyrelay`).**

**2c. Focus details** (MEASURED `scen/focusloss*.txt`, event trace in the readout):
- Event order for one `relay2` hop: `ra.blur`, `stage.focusout>ra`, `rb.focus`, `stage.focusin>rb`.
  The stage itself blurs once (the first hop off the stage). With `relay1` every relay adds
  `stage.focus`/`stage.blur` events, which an adapter that maps `blur` to "release every key" must ignore.
- `ui.focus` acts only while focus is inside the instance or nowhere (`tern.d.luau:48`). After a click on
  the other pane, requested relays did nothing (req 17, fired 6); queued sounds were delivered when the
  stage was clicked again (delay p95 508 ms = the time away). `key Tab` did not move focus out of the
  instance (earlier variant of the scenario: no blur, relays went on).
- Keys never got lost during relays: 31 down / 31 up in all three focus variants, including the up of a
  key held across five relays. Headless input arrives between frames [INFERENCE: a key in the same frame
  as a relay is the live check's job].
- Not measured (needs a window): focus ring or scroll on the hidden node (I set `outline: none`),
  VoiceOver announcing each hop, IME state.

**2d. Scroll events** (MEASURED `results/fitprobe.txt`, calls from a `ui.every` callback): a programmatic
`ui.scroll` reports `scroll` **only when its target reaches the end of the range** ((1e6,1e6) → 2 events,
(0,1e6) → 1; (0,1)↔(0,2), (0,0)↔(0,500), (0,0) → none), also when the position does not change. Rapid
repeats coalesce into one burst that never settles (DOCS: scroll arrives "once as a burst starts and once
as it settles", `tern.d.luau:30-31`), which is why `relaysc` stalls at ≥ 20/s.

**2e. Event-like model data** (MEASURED `results/burst.txt`): the helper printed 50, then 200 lines at once,
each `cx:render()`ed. The model carries the last 64 queue entries with sequence numbers: all 50 arrived; of
200, 178 arrived and the bundle detected the 72 dropped by the cap (`qlost=72`). `model()` ran once per
`cx:render()` (322 calls for 52 beats + 250 lines), though the bundle saw only 62 `update`s.

**2f. Lifecycle notes** (MEASURED): `cx:render()` from a process `exit` callback after the block closed
raises `plugin pane instance was unmounted` (first `clock16` run, host log); guard callbacks with a `dead`
flag set in `unmount`. Every helper stand-in exited on stdin EOF; none were left running after ~40 runs
(`pgrep helper.pl` empty).

## 3. Fitting the pane

**3a. What exists.** DOCS: the host `resize(state, cols, rows, cx)` runs when the pane's size **in cells**
changes; `cx.cols/rows` are cells; nothing gives the cell's pixel size to a block (`reference_api-host.md:81,
356`). MEASURED: across four headless viewport sizes the host `resize` ran once (at open; `rs=1`) and
`cx.cols` stayed 73 while the pane went 596 → 796 → 1146 → 446 CSS px wide. CSS: `@container` with
`width/height` conditions (`styles_css.md:1027-1040`), `@media` only `max-width/height`, `prefers-*`
(`styles_css-summary.md:56`): no `resolution`, so the bundle cannot learn the device scale.
`zoom` exists (`styles_css.md:392`); `image-rendering: pixelated` (`:447`).

**3b. Measuring from the bundle** (MEASURED `scen/fit.txt`): a hidden scroller filling the stage
(`position:absolute; inset:0; overflow:scroll; opacity:0; pointer-events:none`) holding a
100000×100000 px child; `ui.scroll("sc", 0, 1e6)` in `mount` reports `scroll` with
`clientWidth/clientHeight` = 596×659 = the stage box in the layout JSON (the stage is `width/height:100%`
and fills `.plugin-mount`). Left at the end of its range it is also a **grow sensor**: when the pane grows,
the clamp reports `scroll` by itself (3 of 3 grows). A second scroller with a 200%×200% child, scrolled to
its end, is a **shrink sensor** (1 of 1 shrinks). Re-arm the sensors only after a size change: re-arming on
every event makes the pair ping each other ~22 times a second forever (MEASURED in an earlier variant).

| viewport (`size`) | pane measured | scale picked `floor(min(W/320,H/180))` | game box origin |
|---|---|---|---|
| 1200×700 | 596×659 | 1 | (741, 279) |
| 1600×1000 | 796×959 | 2 | (881, 339) |
| 2300×1300 | 1146×1259 | 3 | (1246, 399) |
| 900×560 | 446×519 | 1 | (516, 209) |

**3c. Crispness** (MEASURED `results/fit1x.txt`, `results/fit2x.txt`, `tools/pixcheck.py`; same run at
`--size …@1` and `…@2`; pixels under the readout skipped): the 32×32 one-virtual-pixel checker is exactly
two colours in exact `s × dpr` blocks, the PNG tile is exactly red/blue, the 1-px frame edges are pure.
**CRISP in all 8 shots: s = 1, 2, 3 at dpr 1 and 2** (e.g. dpr 2, s 3: 36864 checker px, 0 wrong).
Integer offsets `ox = floor((W − 320s)/2)` put the origin on whole device pixels. I looked at the shots.

**3d. Alternatives** (MEASURED `scen/fitmodes.txt`, s=2): drawing at 1× and scaling the canvas node with
CSS `zoom` does **not** scale the drawn content (it stays 320×180 at the top left: BLUR verdict, shot
looked at). Scaling the node with CSS `transform: scale(2)` + `image-rendering: pixelated` was **crisp**
headless at dpr 1 and 2. That contradicts the ground fact "CSS transform blurs"; [INFERENCE] the earlier
blur came from other conditions (fractional scale or offset, or the real window's compositor). The canvas
`transform` item is crisp everywhere I looked and is what I recommend; the live check should shoot both.

## 4. Other notes

- `update` vs `ui.every`: headless both run per frame (60/s for `every(16)`; `update` per beat); in
  serve-rt `ui.every(16)` drops to ~40/s while 62 beats/s all reach `update`. So run the simulation and
  the drawing from `update`, keep `ui.every` as a watchdog.
- Budget: the bundle `update` hook has 50 ms (loop spike). Real-window CPU is 3–6× headless (perf spike).
  Keep `steps × step cost + frame building + ui.canvas` under ~25 ms: cap catch-up at 4–5 fixed steps per
  `update` and clamp elapsed at 250 ms. The host's work per beat is ~0.02 ms (2 s budget).
- Deterministic tests: headless heartbeats land on 16.667 ms frames, so scenarios are reproducible; the
  simulation never sees `t`, only fixed steps.

## Recommendation (the adapter design)

**Clock.** Host half: one heartbeat per open block, a drift-free `tern.timer` chain
(`next += P; if next < now then next = now + P end; tern.timer(next − now, beat)`), **P = 16 ms**, each beat
sets `model.t = tern.now()`, `model.hb += 1` and calls `cx:render()`. Stop it in `unmount`; slow it (e.g.
250 ms) while the bundle reports `pause` and restore on `resume`. Bundle: drive the game from `update`:

```luau
-- update(ui, model): one call per drawn frame with the latest model
if model.t ~= lastT then
	lastT = model.t
	local ms = clock.beat(c, model.t)      -- t − previous t, minus any watchdog extrapolation, clamp 250
	if ms > 0 then game:advance(ms) end
	draw(ui, game:frame()); flushOutbox(ui)
end
consumeQueue(model)                       -- event-like data (below)
-- ui.every(16): watchdog only
local ms = clock.tick(c)                  -- 0 unless 2+ ticks passed with no beat; then learned ms/tick
if ms > 0 then game:advance(ms); draw(ui, game:frame()); flushOutbox(ui) end
```
`clock.luau` here is the reference (first beat → 0; `t` going backwards = host reloaded → reset). Simulated
time equals host time at any callback rate (§1b, §1c, §1h).

**Bundle → host path: focus ping-pong.** Two focusable 1×1 spans inside the stage (`tabindex=-1`,
`opacity:0`, `outline:none`), `focus` and `blur` bound on both; `keydown/keyup` bound on the stage (events
bubble from the spans). `mount` focuses span A (not the stage). When a frame leaves messages in the outbox,
call `ui.focus(<the other span>)`; its `focus` event does one `ui.send(span, "msg", lines)` carrying every
queued line (helper-protocol lines for audio, a save payload, `ack <qn>`). One relay in flight at a time;
a span's `blur` while a relay is in flight is ours, any other `blur` is real (→ `game:input{type="blur"}`).
A relay unanswered for 2 callbacks means focus left the instance: treat it as blur, keep the outbox
(bounded; drop the oldest audio first, never saves) and flush it on the next event. Every input event
(key, pointer, click, focus) flushes the outbox directly. While a HUD text field has focus, do not relay
(it would steal the caret); flush on its events. Measured delay: same frame headless (0 beats; 0.12 ms
wall), **0.9 ms p50 / 1.4 p95 / 2.3 max** serve-rt, up to 60 relays/s with no loss; helper write → ack
0.6 ms. Not chosen: the scroll relay (works without focus but stalls at ≥ 20/s), relaying from
`ui.every` (+1 frame), waiting for input (seconds). A platform fix is requested
(`docs/requests/ui-send-outside-events.md`).

**Pane fit.** Stage `position:relative; width:100%; height:100%; overflow:hidden`. Measuring scroller
(huge child) + shrink sensor (200% child), both scrolled to their end in `mount`. On a `scroll` event from
either with a new `clientWidth/clientHeight`: `s = max(1, floor(min(W/VW, H/VH)))`,
`ox = floor((W − VW·s)/2)`, `oy = floor((H − VH·s)/2)`; set `--s`, `--ox`, `--oy` on the game box with
`ui.attr` (it is `left: var(--ox); top: var(--oy); width: calc(VW·1px·var(--s))…`); redraw every canvas
layer inside one `{"transform",{s,0,0,s,0,0},items}`; re-arm both sensors. Guard: re-measure once a
second from the watchdog timer (`ui.scroll("sc", 0, 1e6)`, far below the burst limit). Pointer in virtual
px: `(ev.x − ox)/s` for events bound on the stage. HUD lengths in `calc(N·1px·var(--s))`. Do not rely on
the host `resize` hook. The device scale stays unknown; whole CSS-px scales are crisp at dpr 1 and 2.

**Host-half model shape.**
```luau
model = {
	t = 81234.5,      -- tern.now() of the latest heartbeat (ms; virtual time headless)
	hb = 4021,        -- heartbeat sequence
	boot = "…",       -- host VM id; changes on reload → bundle resets its clock and queue cursor
	q = { { n = 57, k = "pad", v = "0 button a 1" }, … },   -- event-like data, oldest first
	qn = 57,          -- last n pushed; the bundle counts a loss when q's first n > its last seen + 1
	-- latest-wins state beside it: loaded save data, helper status, settings
}
```
Push helper/gamepad lines into `q` and `cx:render()` at once (coalesced per frame). Trim `q` up to the
highest `ack <n>` the bundle relays (track per `ev.client` if several windows show the pane; trim to the
lowest), and cap it at 256 entries (64 lost 72 of a 200-line burst; detected).

**Live-window check (orchestrator; one session).** Bench block with heartbeat buttons (P 16 / 8), a sound
on every step, busy-host buttons and the counters below, each mirrored into a `.bench-status` text line of
`key=value` pairs (`tern ctl tree .bench-status` reads text; `expect-node` reads `data-*`). Measure, with
`tern ctl perf mark` / `perf since` around each 5 s window of real time:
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

**Requests drafted:** `docs/requests/ui-frame-clock.md`, `docs/requests/ui-send-outside-events.md`,
`docs/requests/ui-resize-event.md`.
