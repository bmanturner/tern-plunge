# Request: let a UI bundle send to its service outside an input event

Draft for Stencil (not sent; sending is the user's call). Tern 1.0.3, macOS arm64.

## What is missing

`ui.send(key, event, value)` works only while an `event` hook runs. From `update` or a `ui.every` /
`ui.after` callback it raises `runtime error: UI send requires an event handler`. The type file says
"Route a user event to the pane's service. Rendering must not feed its own model updates"
(`tern.d.luau:68-69`).

A game simulates in timers or `update`. Most of what it must tell its service happens there, not in an
input handler: a sound or music change (the service drives an audio helper process), a save when a level
ends, a request for data. Without a path, those wait for the player's next key press.

## Evidence (measured)

- Waiting for the next input event delayed sounds by 975 ms p50 / 1867 ms p95 (`tern shot`) and
  1705 ms p50 / 3197 ms p95 (`tern serve` in real time) in a scene where the player stopped pressing keys.
- Workaround that works: from `update`, call `ui.focus` on one of two hidden focusable nodes; the native
  `focus` event runs `event`, which may `ui.send`. Measured: the message reaches the service in the same
  frame headless, 0.9 ms p50 / 1.4 ms p95 / 2.3 ms max in real time, at up to 60 relays a second, with no
  key lost during relays. Its costs:
  - it moves keyboard focus every time (2–4 extra `focus`/`blur`/`focusin`/`focusout` events per message,
    which an app must tell apart from a real blur);
  - it does nothing while focus is outside the instance (`ui.focus` acts only when focus is inside the
    instance or nowhere), so a paused game cannot save or fade its music after the user clicks elsewhere;
  - it would steal the caret from a text field and [unmeasured] may make a screen reader announce each hop.
- Second workaround: `ui.scroll` to the end of a hidden scroller reports a `scroll` event even without
  movement, and works without focus, but repeated calls merge into one never-settling burst: at 20 calls a
  second only 1 of 20 got through, then none.

Reproduce: `longshot/spikes/runtime/` in the Plunge repository (`scen/relay2.txt`, `scen/rate-*.txt`,
`scen/focusloss*.txt`, `./serve_rt.sh "Spike Relay Two" s1 3`).

## Proposed API

1. Allow `ui.send` from `ui.every` / `ui.after` callbacks (they are not rendering), with a per-instance
   rate limit (say one send per frame), or
2. `ui.post(event: string, value: string)`: queue a message from any hook, including `update`; Tern
   delivers the queue to the service's `event` after the hook returns, at most once per frame, merged in
   order. A loop guard (a service render caused by a posted message does not let `update` post again in
   the same frame) keeps "rendering must not feed its own model updates" true.

Either removes the focus juggling. 2 also covers apps that render in `update`.
