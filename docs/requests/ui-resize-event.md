# Request: a size (resize) event and the device scale for UI bundle nodes

Draft for Stencil (not sent; sending is the user's call). Tern 1.0.3, macOS arm64.

## What is missing

A UI bundle cannot ask how big its pane (or any node) is, and hears nothing when it changes size.

- No resize event for bundle nodes: the bindable events (`tern.d.luau:36-38`) have none; `ui.split`'s
  `resize` reports only a dragged divider.
- The host half's `BlockDef.resize(state, cols, rows, cx)` gives the size in cells, and nothing gives a
  block the cell's pixel size (`reference_api-host.md:81,356`). The surface protocol's `resize` event has
  `cell = {w, h}` (`protocol_input.md:422`), but it reaches terminal programs, not plugin blocks.
- CSS `@media` has no `resolution` feature (`styles_css-summary.md:56`), so a bundle cannot learn the
  device scale either.

A pixel-art game must pick a whole-number scale that fits the pane and draw its canvas with a `transform`
item at that scale (drawing at 1× and scaling with CSS `zoom` does not scale canvas content). It needs the
pane's size in CSS pixels, on every change.

## Evidence (measured)

- Across four headless viewport sizes (pane 596, 796, 1146 and 446 CSS px wide) the host `resize` handler
  ran once (when the block opened) and `cx.cols` stayed 73.
- Workaround that works headless: hidden scrollers filling the stage. A programmatic `ui.scroll` to the end
  of a scroller reports `scroll` with `clientWidth`/`clientHeight`; left at the end, a scroller with a huge
  child reports `scroll` when the pane grows (the position is clamped), and one with a 200% child when it
  shrinks. That picked the right scale at every size (1, 2, 3, 1) and pixel reads of the shots were exact
  at device scale 1 and 2. But it relies on clamp behaviour the manual does not promise, costs three nodes
  and a timer guard, and still cannot see the device scale.

Reproduce: `longshot/spikes/runtime/` in the Plunge repository (`scen/fit.txt`, `scen/fitprobe.txt`,
`tools/pixcheck.py`).

## Proposed API

1. `ui.bind(key, "resize")`: delivers `{ev = "resize", key, width, height, scale}` once after the node is
   first laid out and whenever its content box changes (like `ResizeObserver`), `width`/`height` in CSS px,
   `scale` the device pixels per CSS px of the window drawing it. Allowed to call `ui.send`, like any event.
2. Or a pure read, `ui.measure(key): {x, y, width, height, scale}?`, answered from the last layout, plus
   the event in 1 to know when to read again.
3. For blocks without a bundle: pass the cell size to the host `resize` handler (`cx.cell = {w, h}`) as the
   protocol event already does.
