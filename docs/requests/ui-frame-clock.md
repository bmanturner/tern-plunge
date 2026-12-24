# Request: a clock and a per-frame callback for UI bundles

Draft for Stencil (not sent; sending is the user's call). Tern 1.0.3, macOS arm64.

## What is missing

A pane's UI bundle (`[ui.<name>]`) cannot tell how much real time has passed.

- No clock: `os` is nil in the bundle, and the type file says "No I/O, clock or process APIs exist"
  (`tern.d.luau:16-17`). The only time a bundle sees is `PaneEvent.time`, on pointer events only.
- No per-frame callback: "All callbacks are discrete, not animation/scroll callbacks" (`tern.d.luau:16`).
  The bindable events have no animation, transition or frame event (`tern.d.luau:36-38`).
- `ui.every(ms)` is the only repeating callback, and it does not keep its rate: each next due time counts
  from when the callback actually ran, rounded up to the next frame.

A game, an animated chart or a stopwatch in a bundle must count callbacks, and the count is wrong by a
factor that depends on the display.

## Evidence (measured)

- `ui.every(16)` fires 60 times a second in `tern shot` (virtual time), but **38–41 times a second** in a
  `tern serve` session left idle in real time (118–126 calls in 3.06–3.08 s), and **about 40 times a
  second in a real Tern window on a 120 Hz display** (202 calls in 5.07 s, 194 in 5.07 s). A loop that
  counts `ui.every(16)` calls as 16.67 ms runs at **0.64–0.67× speed** in a window, and 2× fast if a display
  ever delivers 120 calls a second.
- Workaround in use: the host half runs a `tern.timer` heartbeat every 16 ms that puts `tern.now()` into
  the model and calls `cx:render()`; the bundle's `update` advances by the difference between timestamps.
  It works (every one of 192 beats reached `update` in 3 s of real time; simulated time 3088.5 ms against
  3080.2 ms of host time), but it costs a host timer and a model diff per frame per open pane, it depends
  on the host half being idle (a 300 ms busy handler froze the clock for 288 ms), the timestamp is up to
  2.3 ms old in a real-time `tern serve` session (more over a remote link), and it keeps running while
  the pane is hidden because blocks hear no visibility change.

Reproduce: `longshot/spikes/runtime/` in the Plunge repository (`./serve_rt.sh "Spike Clock" s6 3`,
`scen/clock16.txt`), and the perf spike's real-window section.

## Proposed API

1. `ui.now(): number`: monotonic milliseconds with a fractional part, the same clock as
   `PaneEvent.time` (virtual time in headless runs, as host `tern.now()` already does). Enough on its own:
   a bundle can then time any callback it gets.
2. `ui.frame(fn: (ui: PaneUI, now: number, dt: number) -> (), owner: string?): number`: called once per
   frame the window draws for this pane while the pane is visible (like `requestAnimationFrame`), under the
   normal 50 ms hook budget, cancelled with `ui.cancel`. `dt` is the time since the previous call. It stops
   while the pane is hidden, which also solves the wasted heartbeat.
3. Smaller alternative: make `ui.every(ms)` keep a fixed schedule (next due = previous due + ms, skipping
   missed slots), so `ui.every(16)` runs at the display's rate up to 60 Hz instead of ~40 Hz.

Any one of 1 or 2 removes the host heartbeat from every game. 2 is the best fit for drawing.
