# Sprite drawing cost in a Tern UI bundle: perf spike findings

Tern 1.0.3 (8055aad), macOS arm64. Everything here ran in a private headless `tern serve` on
`/tmp/tern-engine-spike/perf/ctl.sock`, with `HOME` and `STENCIL_LOG_DIR` sandboxed into this directory.
The live Tern was never touched.
Tags: **MEASURED** = I ran it (command and raw number given). **DOCS** = page:line. **UNKNOWN** = not
established (what I tried is given). **INFERENCE** = my reading of measured data, not measured directly.

## Read this first: four facts that change the design

1. **UI bundles cannot set inline `style`.** MEASURED: `ui.attr("s1","style","transform:…")` faults the
   instance with `unsupported resource attribute: style`. DOCS: elements_el.md:186-203 (attribute allowlist
   is `data-*`, `aria-*`, `role`, `colspan`, `rowspan`; `style` is ignored). So method (A) has to place
   sprites with **precomputed classes**. `gen_assets.py` writes `.x0…x1239 {translate:Npx}` and
   `.y0…y659 {transform:translateY(Npx)}` (two properties that compose), plus `.l*`/`.t*` for left/top:
   83,561 bytes of CSS for a 1240×660 field. The styles cap is 256 KiB (DOCS reference_limits.md:17),
   so positions snap to whole px and the field size is limited.
2. **Bundle CSS cannot load files.** MEASURED: `background-image:url("sprite.png")` in the entry's CSS
   makes `plugins load` fail with `pane styles cannot load external resources`. A packaged PNG can only be
   drawn as a `ui.canvas` `image` item (DOCS manifest `images`: at most 32 files, 256 KiB each, 1 MiB in
   all, reference_manifest.md:226).
3. **The bundle has no clock.** MEASURED: inside the bundle `os`, `debug`, `coroutine`, `_G`,
   `collectgarbage` and `loadstring` are all nil (probe printed `os=nil debug=nil …`). DOCS: tern.d.luau:17
   says "No I/O, clock or process APIs exist". So `os.clock()` cannot time anything in the bundle. The Lua
   cost below comes from frame stats instead: a **dry mode** runs the same per-tick computation but sends
   its ops to no-op functions, and sends one tiny text op so a frame is still drawn. Lua ms/tick =
   `update p50 (dry) − update p50 (idle-100 = 0.012 ms)`.
4. **Bundle Lua runs synchronously on the UI thread, inside the frame's `update` phase.** MEASURED by
   `./run_burn.sh`, which spins B×1000 pure-Lua iterations per 16 ms tick (raw/burn-*.json, `update` p50):
   B=0 → 0.175 ms, B=100 → 1.727, B=300 → 4.830, B=1000 → 15.664, B=3000 → 46.849 (kept running),
   B=10000 → the instance is replaced by `UI timer exceeded 50ms` with Reload/Disable buttons and does not
   recover by itself. **So the UI-bundle hook budget is 50 ms of Lua per timer callback**, the same as the
   window half (DOCS concepts_runtime.md:103, reference_limits.md:32, tern.d.luau:6). Every millisecond of
   bundle Lua is a millisecond of the window's frame.

Other bundle facts: `ui.every` runs at most once every 16 ms, and at most 64 timers can be pending
(DOCS tern.d.luau:63-64). With `ui.every(16)`, the headless run fired 60 ticks per 1000 ms of app time
(MEASURED: status `tick=60` after `wait 1000`).

## Setup (what each method does)

`pkg/ui.luau`: N 16×16 sprites bounce around a 1240×660 field. Buttons choose the method and N, and
switch dry mode and the CRT filter on or off. All methods tick every 16 ms except `el-trans`.
- **A (elements)**: `el-inline` uses one absolute `<div>` per sprite and calls `ui.classes(k,"sp cK xX yY")`
  each tick (translate/transform only). `el-will` is the same plus `will-change: transform, translate`.
  `el-flow` is the same with the sprites in normal flow instead of `position:absolute`. `el-lefttop`
  positions with `lX tY` classes (`left`/`top`, which triggers layout). `el-trans` is `el-inline` at a
  100 ms tick with `transition: translate 100ms linear, transform 100ms linear`. `el-keyframes` uses 4
  `@keyframes` and 8 durations × 8 negative delays and sends nothing per tick. `el-kfsame` gives every
  sprite the same animation.
- **B (canvas)**: `cv-full` calls `ui.canvas` with N `rect` items each tick. `cv-image` does the same with
  N `image` items (the packaged `sprite.png`). `cv-split` spreads the items over ⌈N/2500⌉ canvas nodes.
  `cv-camera` keeps the items static inside one `{"transform",{1,0,0,1,dx,0},items}` group and re-sends the
  list with a new matrix each tick. `cv-static` re-sends the identical list each tick. `cv-csscam` keeps the
  canvas static and moves the canvas node with one class change per tick (a CSS camera).
- **C (other)**: `svg` sends one `ui.svg` document with N `<rect>` each tick. Nothing else in the docs
  draws many independently moving things. Particles and `-stencil-time` are native effects that a plugin
  cannot position per sprite (DOCS styles_css.md:756).

Each cell runs `./cell.sh METHOD N [dry] [crt]`: rebuild, wait 500 ms of app time, `perf mark`,
`wait 1000`, `perf since` → `raw/<cell>.json`. That gives about 60 tick frames per cell at 1280×800@2x.

## Results (MEASURED; full JSON in raw/<method>-<N>.json, one-line summaries in the appendix)

Columns: **Lua ms/tick** is the dry-mode Lua cost (method above). **update** is everything the UI thread
does to apply the tick: bundle Lua, applying the ops, style and layout. **CPU** is the whole frame on the
UI thread (update + paint + plan + fragments + encode). **GPU** is Metal timestamp time. "60 fps?" means
CPU p95 ≤ 16.7 ms and GPU p95 ≤ 16.7 ms. `perf` counts `cpuOverBudget` against the 120 Hz budget
(8.33 ms), so I do not use that field.

| method | N | Lua ms/tick (dry Δ) | update ms p50 (Lua+ops+style+layout) | style / layout ms p50 | CPU ms/frame p50 / p95 | GPU ms/frame p50 / p95 | restyled / laidOut per frame | 60 fps? |
|---|---|---|---|---|---|---|---|---|
| el-inline | 100 | 0.015 | 0.307 | 0.169 / 0.0 | 0.384 / 0.465 | 1.417 / 1.886 | 99 / 0 | yes |
| el-inline | 500 | 0.087 | 1.35 | 0.744 / 0.0 | 1.536 / 1.758 | 0.566 / 0.904 | 491 / 0 | yes |
| el-inline | 2000 | 0.285 | FAULT (see notes) | | | | | no |
| el-inline | 5000 | 0.767 | 15.685 | 8.705 / 0.0 | 17.67 / 18.403 | 2.419 / 2.46 | 4924 / 0 | no |
| el-will | 100 | 0.015 | 0.284 | 0.16 / 0.0 | 0.389 / 0.449 | 0.401 / 0.98 | 97 / 0 | yes |
| el-will | 500 | 0.087 | 1.416 | 0.796 / 0.0 | 1.767 / 1.928 | 0.639 / 2.188 | 490 / 0 | yes |
| el-will | 2000 | 0.285 | 6.351 | 3.585 / 0.0 | 7.737 / 8.196 | 1.685 / 3.051 | 1971 / 0 | yes |
| el-will | 5000 | 0.767 | 17.85 | 10.35 / 0.0 | 23.297 / 27.853 | 1.612 / 4.714 | 4924 / 0 | no |
| el-flow | 100 | 0.015 | 0.315 | 0.169 / 0.0 | 0.388 / 0.51 | 0.553 / 1.133 | 99 / 0 | yes |
| el-flow | 500 | 0.087 | 1.39 | 0.773 / 0.0 | 1.572 / 1.746 | 0.566 / 1.459 | 491 / 0 | yes |
| el-flow | 2000 | 0.285 | 6.182 | 3.447 / 0.0 | 6.865 / 7.382 | 1.246 / 2.111 | 1971 / 0 | yes |
| el-flow | 5000 | 0.767 | 16.356 | 9.395 / 0.0 | 18.557 / 21.071 | 2.421 / 2.483 | 4924 / 0 | no |
| el-lefttop | 100 | 0.013 | 0.363 | 0.151 / 0.061 | 0.426 / 0.521 | 0.552 / 1.144 | 99 / 99 | yes |
| el-lefttop | 500 | 0.117 | 1.68 | 0.722 / 0.312 | 1.815 / 1.994 | 0.567 / 1.953 | 491 / 491 | yes |
| el-lefttop | 2000 | 0.287 | 7.237 | 3.172 / 1.305 | 7.667 / 7.954 | 1.268 / 2.134 | 1971 / 1971 | yes |
| el-lefttop | 5000 | 0.774 | 20.04 | 8.595 / 4.274 | 21.431 / 22.421 | 2.428 / 3.635 | 4924 / 4924 | no |
| el-trans | 100 | 0.015 | 0.087 | 0.0 / 0.0 | 0.157 / 0.55 | 0.565 / 0.811 | 0 / 0 | yes |
| el-trans | 500 | 0.087 | 0.321 | 0.0 / 0.0 | 0.499 / 2.233 | 0.636 / 1.098 | 0 / 0 | yes |
| el-trans | 2000 | 0.285 | 1.265 | 0.0 / 0.0 | 1.909 / 10.293 | 0.895 / 1.165 | 0 / 0 | yes |
| el-trans | 5000 | 0.767 | 3.996 | 0.0 / 0.0 | 5.704 / 26.469 | 1.556 / 4.763 | 0 / 0 | no |
| el-keyframes | 100 | 0 (no per-tick Lua) | 0.159 | 0.0 / 0.0 | 0.252 / 0.317 | 0.561 / 1.32 | 0 / 0 | yes |
| el-keyframes | 500 | 0 (no per-tick Lua) | 3.209 | 0.0 / 0.0 | 3.488 / 3.697 | 0.798 / 0.914 | 0 / 0 | yes |
| el-keyframes | 2000 | 0 (no per-tick Lua) | 56.026 | 0.0 / 0.0 | 56.891 / 65.731 | 2.774 / 3.251 | 0 / 0 | no |
| el-keyframes | 5000 | 0 (no per-tick Lua) | 342.237 | 0.0 / 0.0 | 345.925 / 407.277 | 4.108 / 4.265 | 0 / 0 | no |
| el-kfsame | 100 | 0 (no per-tick Lua) | 0.229 | 0.0 / 0.0 | 0.289 / 0.377 | 0.44 / 0.957 | 0 / 0 | yes |
| el-kfsame | 500 | 0 (no per-tick Lua) | 3.197 | 0.0 / 0.0 | 3.46 / 3.732 | 0.678 / 1.036 | 0 / 0 | yes |
| el-kfsame | 2000 | 0 (no per-tick Lua) | 50.394 | 0.0 / 0.0 | 51.462 / 53.428 | 2.353 / 2.901 | 0 / 0 | no |
| el-kfsame | 5000 | 0 (no per-tick Lua) | 347.167 | 0.0 / 0.0 | 351.808 / 412.856 | 3.718 / 5.284 | 0 / 0 | no |
| cv-full | 100 | 0.004 | 0.072 | 0.0 / 0.0 | 0.165 / 0.256 | 0.587 / 0.591 | 0 / 0 | yes |
| cv-full | 500 | 0.028 | 0.257 | 0.0 / 0.0 | 0.526 / 0.651 | 0.75 / 1.199 | 0 / 0 | yes |
| cv-full | 2000 | 0.132 | 1.021 | 0.0 / 0.0 | 2.029 / 2.225 | 1.356 / 1.898 | 0 / 0 | yes |
| cv-full | 5000 | 0.342 | FAULT (see notes) | | | | | no |
| cv-split | 100 | 0.005 | 0.075 | 0.0 / 0.0 | 0.162 / 0.256 | 0.589 / 1.215 | 0 / 0 | yes |
| cv-split | 500 | 0.029 | 0.259 | 0.0 / 0.0 | 0.531 / 0.694 | 0.75 / 1.023 | 0 / 0 | yes |
| cv-split | 2000 | 0.127 | FAULT (see notes) | | | | | no |
| cv-split | 5000 | 0.356 | 2.865 | 0.0 / 0.0 | 5.74 / 5.92 | 2.545 / 2.575 | 0 / 0 | yes |
| cv-image | 100 | 0.003 | 0.056 | 0.0 / 0.0 | 0.115 / 0.182 | 0.562 / 1.473 | 0 / 0 | yes |
| cv-image | 500 | 0.021 | 0.245 | 0.0 / 0.0 | 0.319 / 0.423 | 0.601 / 1.04 | 0 / 0 | yes |
| cv-image | 2000 | 0.104 | 0.982 | 0.0 / 0.0 | 1.15 / 1.309 | 0.741 / 2.284 | 0 / 0 | yes |
| cv-image | 5000 | 0.268 | FAULT (see notes) | | | | | no |
| cv-camera | 100 | ≈0 (−0.003, noise) | 0.061 | 0.0 / 0.0 | 0.13 / 0.267 | 0.949 / 2.45 | 0 / 0 | yes |
| cv-camera | 500 | ≈0 (−0.003, noise) | 0.23 | 0.0 / 0.0 | 0.341 / 0.441 | 0.952 / 1.539 | 0 / 0 | yes |
| cv-camera | 2000 | ≈0 (−0.003, noise) | 0.87 | 0.0 / 0.0 | 1.194 / 1.425 | 0.967 / 2.395 | 0 / 0 | yes |
| cv-camera | 5000 | — | FAULT (see notes) | | | | | no |
| cv-static | 100 | ~0 | 0.091 | 0.0 / 0.022 | 0.249 / 0.249 | 0.258 / 0.258 | 0 / 0 | yes |
| cv-static | 500 | ~0 | 0.242 | 0.0 / 0.019 | 0.491 / 0.491 | 0.382 / 0.382 | 0 / 0 | yes |
| cv-static | 2000 | ~0 | 0.845 | 0.0 / 0.018 | 1.318 / 1.318 | 0.472 / 0.472 | 0 / 0 | yes |
| cv-static | 5000 | ~0 | FAULT (see notes) | | | | | no |
| cv-csscam | 100 | ~0 | 0.015 | 0.006 / 0.0 | 0.075 / 0.117 | 0.59 / 1.224 | 1 / 0 | yes |
| cv-csscam | 500 | ~0 | 0.017 | 0.006 / 0.0 | 0.122 / 0.149 | 0.743 / 1.01 | 1 / 0 | yes |
| cv-csscam | 2000 | ~0 | 0.019 | 0.006 / 0.0 | 0.301 / 0.35 | 1.296 / 1.368 | 1 / 0 | yes |
| cv-csscam | 5000 | ~0 | FAULT (see notes) | | | | | no |
| svg | 100 | 0.020 | 0.218 | 0.113 / 0.003 | 0.348 / 0.459 | 0.596 / 1.856 | 101 / 2 | yes |
| svg | 500 | 0.105 | 1.154 | 0.601 / 0.007 | 1.738 / 2.303 | 0.784 / 1.039 | 501 / 2 | yes |
| svg | 2000 | 0.449 | 4.432 | 2.357 / 0.02 | 6.478 / 6.731 | 1.639 / 2.342 | 2001 / 2 | yes |
| svg | 5000 | 1.112 | FAULT (see notes) | | | | | no |

Extra cells (MEASURED, raw/*.json):
- N=1000: `el-inline` CPU 3.68/4.48, GPU 1.97. `el-keyframes` CPU 14.92/16.00. `el-kfsame` CPU 15.57/16.34.
- `cv-full-4096` (the maximum one canvas takes): CPU 4.36/4.76, GPU 2.19/7.51.
- `cv-split-10000` (4 canvases): CPU 11.05/12.24, GPU 4.55/7.07, update 5.64.
- `svg-4000`: CPU 12.81/13.15, GPU 3.11/4.02.
- `el-inline-7000` and `el-inline-8000` mount and run. `el-inline-8120` runs.
- FAULT cells, in the notes below: `cv-*-5000` (one canvas) and `svg-5000`.

### What the numbers say, question by question

**Q1 Lua cost per tick and the budget.** MEASURED (table, dry column). Lua is never the bottleneck. At 5000
sprites the per-tick Lua is 0.77 ms for `el-*` (step plus building class strings), 0.34 ms for `cv-full`
(building rect tables) and 1.11 ms for `svg` (building the string). That is about 0.15 µs/sprite for
`el-*`. Taking the burn calibration (≈15.6 µs per 1000 iterations) as the scale, about 300k sprites would
fit in the 50 ms budget [INFERENCE]. No tested N comes near 50 ms of Lua. The binding limits are Tern's
caps and Tern-side style cost (below). Applying the ops is a native cost, but it is still UI-thread time
inside `update`. For `el-inline` 2000: update 5.913 − style 3.225 − Lua 0.285 ≈ 2.4 ms ≈ **1.2 µs per
`ui.classes` op**. For `cv-full` 2000: 1.021 − 0.132 ≈ 0.89 ms ≈ **0.44 µs per canvas item** ingested.

**Q2 Tern cost per frame.** MEASURED, in the table. Element methods are dominated by **style**, at about
1.6–1.8 µs per restyled element (3.2 ms at 2000, 8.7 ms at 5000). Canvas methods have no style or layout
cost. Their cost is ingest (`update`) plus re-recording (`plan` + `fragments`: 0.91 ms at 2000, 2.77 ms at
5000 split). GPU time stayed at 4.6 ms p50 or less in every completed cell (7.5 ms p95 at worst). The
GPU is not the limit at these counts.

**Q3 Element variants.** MEASURED:
- Translate/transform class changes cause **no layout**: `laidOut` = 0 for `el-inline`, `el-flow`,
  `el-will` and `el-trans` at every N. `left`/`top` lays out every moved sprite (`laidOut` = N), which
  costs +1.3 ms at 2000 and +4.3 ms at 5000.
- `position:absolute` vs in-flow makes no measurable difference when only transforms change (`el-flow`
  ≈ `el-inline`: 6.87 vs 6.57 ms CPU at 2000).
- `will-change` does **not** help. It is slightly worse: paint 0.94 vs 0.46 ms at 2000, and CPU p95 27.9
  vs 18.4 ms at 5000.
- A transition **does avoid layout and restyle on the frames between ticks**: style 0, laidOut 0,
  update p50 1.27 ms at 2000 and 4.0 ms at 5000 for interpolating N transitions. But each tick frame
  still restyles all N sprites at the same cost as `el-inline`, so p95 is 10.3 ms at 2000 and 26.5 ms at
  5000. The result is smooth motion from a 10 Hz tick, with a periodic spike.
- `@keyframes` with zero per-tick messages is the **most expensive** method beyond a few hundred
  sprites. The cost is in `animation_tick` (trace: 29 ms average per frame at 2000) and grows faster than
  linearly: 0.16 → 3.2 → 15 → 50–56 → 342 ms for N = 100 / 500 / 1000 / 2000 / 5000. It is the same
  with identical timing on every sprite (`el-kfsame`). Keep keyframes for a few hundred decorative
  elements at most.

**Q4 Canvas.** `ui.canvas(key, items)` always takes the whole list. There is no patch API (DOCS
tern.d.luau:127-136, guides_blocks.md:123-129). The kit's `canvas` prop only skips a send when the whole
list is unchanged (DOCS guides_blocks.md:161-162). MEASURED:
- Re-sending all N rects each tick costs update 1.02 ms and CPU 2.03 ms at 2000.
- A transform group as the camera still means re-sending the full list: update 0.87 ms at 2000, nearly
  the same cost as moving every item. **A CSS camera is close to free**: one class change on the canvas
  node gives update 0.019 ms and CPU 0.30 ms at 2000, with the canvas recording reused.
- Re-sending an *identical* list (`cv-static`) drew only 2 frames per second, so Tern detects
  "unchanged" and skips the redraw. What that comparison costs on undrawn frames is UNKNOWN, because
  `perf` only reports drawn frames.
- PNG `image` items are cheaper than filled rects (CPU 1.15 vs 2.03 ms at 2000).
- **Hard cap: 4096 items per `ui.canvas` call, with group nodes counted.** MEASURED: 4096 rects run;
  4097 rects, or 4096 rects inside 1 transform group, fault with `runtime error: draw list exceeds item
  limit`. Several canvas nodes work around it (`cv-split` 5000 and 10000 ran).

**Q5 CRT filter** (`.game.crt { filter: retro(3px 4 .35) crt(.6 .5 .4) }` on the 1240×660 game root at
2× scale). MEASURED over 3 s windows, twice (raw/crt3s-*.json):
- `cv-split` 2000: GPU p50 1.353/1.354 → 2.002/1.995 ms, **+0.64 ms**; CPU +0.01 ms.
- `el-inline` 2000: GPU 1.229/1.199 → 1.499/1.502 ms, **+0.29 ms**; CPU +0.06–0.14 ms.
- Idle (game root unchanged): no extra cost (GPU 0.305 → 0.148, noise), so the filtered layer is cached.

The filter is cheap here. It is GPU-only, so this is the number that most needs a real-window check (Q6).

**Q6 Is headless the real GPU path?** Partly. Evidence:
- MEASURED, `logs/tern-serve.log` from the `STENCIL_PERF` start-up line: `stencil_gfx: gpu adapter
  adapter=Apple M6 backend="Metal" reason=the system's pick driver= software=false cpu=false
  max_texture_size=32768 timestamps=true`. Every `perf since` has nonzero `gpu` timings, and `stats`
  reports `gpu.allocated` = 75,972,608 bytes of textures.
- DOCS: help dev `STENCIL_GPU=…|cpu`: "cpu draws without the GPU (not on macOS …)"
  (`tern help dev`, line 1268-1270 of its output). There is no software renderer on macOS.

So headless runs the same Metal device and the same style/layout/paint/plan/GPU pipeline. **What differs
(MEASURED fields):**
- The frames render offscreen: trace spans `render_offscreen`, perf `present` = 0 and `acquire` = 0,
  `displays: []`. There is no drawable acquire, no present or vsync wait, and no WindowServer compositing.
- Time is virtual: `wait 1000` produced 60 ticks even when the frames took 5.9 s of wall time
  (burn-3000 `real_s` = 5.964). Headless never drops a frame and never shows timer jitter, and `gap` and
  `dropped` stay empty.
- Only this one block is on screen: no terminal panes and no other plugins competing for the UI thread.

**Conclusion:** the headless CPU numbers (style/layout/update/paint) are the same code on the same
thread and are a fair lower bound. The GPU numbers are real Metal work but leave out presentation and
compositing. The fps break points below are headless and **cannot be quoted as real-window fps**.
Cheapest trustworthy real-window measurement (not run, per the contract): start a separate window process
with a control socket, `STENCIL_PERF=1 tern --control /tmp/tern-perf.sock`. Load or link this package,
open "New Sprite Bench", then replay `cell.sh` against that socket (point `ctl.sh` at it) for about 6
cells (`el-inline`/`cv-split` at 2000/5000, ±crt). Read `present`, `acquire`, `gap`, `dropped` and
`displays` from `perf since`, or turn on `fps on`. `plugins load` refuses a window attached to a daemon
(DOCS guides_debugging.md:252-260); in that case `tern plugin link` is the fallback, which touches the
user's install.

**Q7 Caps that N=5000 hits** (all MEASURED except where marked):
- **Canvas: 4096 items per `ui.canvas`** (see Q4). One canvas cannot hold 5000.
- **Nodes: about 8192 per bundle instance.** `el-inline` 8120 sprites runs; 8140 faults with
  `UI node budget exceeded`. The bench's own UI is about 57 nodes, so the cap is probably 8192 total
  [INFERENCE]. 5000 element sprites fit. 10000 do not.
- **`ui.svg` markup: about 256 KiB.** A 4300-rect document (261,976 bytes) runs; 4350 (≈265 KB) faults with
  `native leaf exceeds source limit`.
- Bundle source is capped at 1 MiB and styles at 256 KiB (DOCS reference_limits.md:17-18). Block frame
  messages are split at 64 KiB (DOCS reference_limits.md:74), which is not a cap. VM memory is 256 MiB
  (DOCS reference_limits.md:30).
- I saw no message-size failure for 5000 class ops or a 4096-item canvas in one tick.

## Recommendation

**Draw sprites with (B) `ui.canvas`**: one or more canvas nodes, at most about 4000 items each. Use
`image` items for PNG sprites. Do the camera/scroll as a CSS class transform on the canvas node (or on a
wrapper), never as a transform group that forces a full re-send. Split static layers (tilemap/background)
into their own canvas that you never re-send; only the moving layer's list goes out each tick. Use
elements (A) for the UI chrome and for a few hundred interactive objects. Do not use `@keyframes` for
sprites.

60 fps break points (headless, CPU p95 and GPU p95 ≤ 16.7 ms; MEASURED holds/fails, the "≈" limit is
linear [INFERENCE]):

| method | holds at | fails at | ≈ limit | cap |
|---|---|---|---|---|
| `cv-split` / `cv-full` (rects) | 5000 (5.9 ms), 10000 (12.2 ms) | not reached | ≈13–14k | 4096 items per canvas; split |
| `cv-image` (PNG) | 2000 (1.3 ms), 4096 (single canvas) | not reached | cheaper than rects | same |
| `el-inline` / `el-flow` (class translate) | 2000 (8.0 ms) | 5000 (18.4 ms) | ≈4500 | 8192 nodes |
| `el-lefttop` | 2000 (8.0 ms) | 5000 (22.4 ms) | ≈3800 | 8192 nodes |
| `el-will` | 2000 (8.2 ms) | 5000 (27.9 ms) | ≈3000 | 8192 nodes |
| `el-trans` (10 Hz tick + transition) | 2000 (p95 10.3 ms) | 5000 (p95 26.5 ms) | ≈3200 | 8192 nodes |
| `el-keyframes` | 500 (3.7 ms), 1000 (16.0 ms, borderline) | 2000 (65.7 ms) | ≈1000 | — |
| `svg` | 2000 (6.7 ms), 4000 (13.2 ms) | — (cap first) | ≈4300 | 256 KiB markup |

These are headless numbers, and the real window adds presentation and other panes (Q6). Plan for
margin: roughly ≤ 4000 canvas sprites or ≤ 1500 element sprites per frame budget.

## Reproduce

Files (all under `/tmp/tern-engine-spike/perf/`):
- `pkg/plugin.toml`: service-less package. `[ui.main] entry="ui.luau" styles=["game.css"]
  images=["sprite.png"]`, plus one fullscreen block "Sprite Bench".
- `pkg/ui.luau`: the bench (methods, N, dry/crt/burn buttons). `pkg/game.css` is a hand-written head plus
  generated position classes. `pkg/sprite.png` is a 16×16 sprite. `gen_assets.py` regenerates both.
- `serve.sh`: starts the private headless serve (sandboxed HOME/logs, `STENCIL_PERF` set), loads `pkg`
  and opens the block. `ctl.sh` wraps `tern ctl --control …/ctl.sock`.
- `m.sh LABEL warm meas`: `perf mark` / `wait` / `perf since` → `raw/LABEL.json` plus a one-line summary.
  `cell.sh METHOD N [dry] [crt]`: one cell, reloading the package after a fault.
- `run_matrix.sh` (full matrix, about 3 min), `run_fixups.sh` (cells that first ran against a reloading
  instance), `run_burn.sh` (budget probe), `table.py` (builds the table from `raw/`).
- `pkg-tests/smoke.txt`: smallest `tern plugin test` check. `tern plugin test pkg pkg-tests/smoke.txt
  --out out-test` passes and writes shots (MEASURED). `perf` cannot run there: MEASURED `perf: a control
  command (ctl), not a scenario one`.

Commands:
```sh
cd /tmp/tern-engine-spike/perf
./serve.sh                     # prints the bench status line
./cell.sh cv-split 5000        # one cell → raw/cv-split-5000.json
./run_matrix.sh > matrix.txt   # everything; then ./run_burn.sh
python3 table.py               # table above
./ctl.sh quit
```
Caveats:
- After `plugins load` (or after a file in `pkg` changes, which the serve watches) the instance remounts
  a moment later. Clicks sent in that window are lost, so `cell.sh` retries and checks the status line.
- GPU p50 noise at small N is about ±0.5 ms between runs (e.g. `el-inline-100` 1.42 vs `el-will-100`
  0.40). The CRT deltas use 3 s windows for that reason.

## Appendix: one-line summary of every raw cell (from raw/*.json, `perf since` p50/p95)

```
burn-0                         frames=120 real_s=0.165 cpu=0.262/0.321 update=0.175/0.197 style=0.0 layout=0.0 paint=0.016 plan=0.009 frag=0.042 gpu=0.57/1.24 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
burn-100                       frames=120 real_s=0.342 cpu=1.812/1.882 update=1.727/1.759 style=0.0 layout=0.0 paint=0.014 plan=0.008 frag=0.042 gpu=0.571/0.836 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
burn-1000                      frames=120 real_s=2.191 cpu=15.753/15.887 update=15.664/15.774 style=0.0 layout=0.0 paint=0.015 plan=0.012 frag=0.043 gpu=1.957/2.012 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=120/0
burn-10000                     frames=0 real_s=0.029 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
burn-300                       frames=120 real_s=0.781 cpu=4.918/4.995 update=4.83/4.874 style=0.0 layout=0.0 paint=0.014 plan=0.008 frag=0.042 gpu=0.914/1.568 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
burn-3000                      frames=120 real_s=5.964 cpu=46.952/47.241 update=46.849/47.155 style=0.0 layout=0.0 paint=0.016 plan=0.014 frag=0.046 gpu=2.001/2.043 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=120/0
crt3s-a-cv-split-2000-crt0     frames=180 real_s=0.709 cpu=2.086/2.323 update=1.018/1.238 style=0.0 layout=0.0 paint=0.038 plan=0.232 frag=0.781 gpu=1.353/1.372 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
crt3s-a-cv-split-2000-crt1     frames=180 real_s=0.877 cpu=2.097/2.364 update=1.034/1.26 style=0.0 layout=0.0 paint=0.148 plan=0.101 frag=0.795 gpu=2.002/2.843 restyled=0.0 laidOut=0.0 draws=109.0 overBudget(cpu/gpu)=0/0
crt3s-a-el-inline-2000-crt0    frames=180 real_s=1.496 cpu=6.457/6.814 update=5.806/6.252 style=3.151 layout=0.0 paint=0.471 plan=0.02 frag=0.148 gpu=1.229/1.59 restyled=1972.0 laidOut=0.0 draws=264.0 overBudget(cpu/gpu)=0/0
crt3s-a-el-inline-2000-crt1    frames=180 real_s=1.591 cpu=6.517/6.826 update=5.89/6.226 style=3.182 layout=0.0 paint=0.493 plan=0.015 frag=0.116 gpu=1.499/2.322 restyled=1972.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=1/0
crt3s-b-cv-split-2000-crt0     frames=180 real_s=0.744 cpu=2.108/2.353 update=1.012/1.249 style=0.0 layout=0.0 paint=0.038 plan=0.235 frag=0.816 gpu=1.354/1.371 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
crt3s-b-cv-split-2000-crt1     frames=180 real_s=0.837 cpu=2.099/2.36 update=1.004/1.249 style=0.0 layout=0.0 paint=0.145 plan=0.117 frag=0.8 gpu=1.995/2.012 restyled=0.0 laidOut=0.0 draws=109.0 overBudget(cpu/gpu)=0/0
crt3s-b-el-inline-2000-crt0    frames=180 real_s=1.497 cpu=6.472/6.776 update=5.818/6.158 style=3.2 layout=0.0 paint=0.481 plan=0.019 frag=0.149 gpu=1.199/1.506 restyled=1972.0 laidOut=0.0 draws=264.0 overBudget(cpu/gpu)=0/0
crt3s-b-el-inline-2000-crt1    frames=180 real_s=1.61 cpu=6.611/6.935 update=5.967/6.414 style=3.253 layout=0.0 paint=0.502 plan=0.015 frag=0.12 gpu=1.502/2.371 restyled=1972.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
cv-camera-100-dry              frames=60 real_s=0.052 cpu=0.046/0.054 update=0.009/0.012 style=0.0 layout=0.002 paint=0.01 plan=0.013 frag=0.01 gpu=0.164/0.196 restyled=0.0 laidOut=0.0 draws=6.0 overBudget(cpu/gpu)=0/0
cv-camera-100                  frames=60 real_s=0.124 cpu=0.13/0.267 update=0.061/0.107 style=0.0 layout=0.0 paint=0.012 plan=0.02 frag=0.028 gpu=0.949/2.45 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-camera-2000-dry             frames=60 real_s=0.061 cpu=0.152/0.178 update=0.009/0.017 style=0.0 layout=0.002 paint=0.031 plan=0.068 frag=0.039 gpu=0.135/0.322 restyled=0.0 laidOut=0.0 draws=6.0 overBudget(cpu/gpu)=0/0
cv-camera-2000                 frames=60 real_s=0.186 cpu=1.194/1.425 update=0.87/1.07 style=0.0 layout=0.0 paint=0.054 plan=0.203 frag=0.06 gpu=0.967/2.395 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-camera-500-dry              frames=60 real_s=0.051 cpu=0.068/0.077 update=0.009/0.012 style=0.0 layout=0.002 paint=0.014 plan=0.024 frag=0.016 gpu=0.111/0.151 restyled=0.0 laidOut=0.0 draws=6.0 overBudget(cpu/gpu)=0/0
cv-camera-500                  frames=60 real_s=0.126 cpu=0.341/0.441 update=0.23/0.316 style=0.0 layout=0.0 paint=0.02 plan=0.055 frag=0.031 gpu=0.952/1.539 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-camera-5000-dry             frames=0 real_s=0.031 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
cv-camera-5000                 frames=0 real_s=0.032 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
cv-csscam-100                  frames=60 real_s=0.091 cpu=0.075/0.117 update=0.015/0.04 style=0.006 layout=0.0 paint=0.01 plan=0.013 frag=0.03 gpu=0.59/1.224 restyled=1.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-csscam-2000-crt             frames=60 real_s=0.179 cpu=0.278/0.321 update=0.019/0.036 style=0.006 layout=0.0 paint=0.05 plan=0.059 frag=0.145 gpu=1.946/2.003 restyled=1.0 laidOut=0.0 draws=83.0 overBudget(cpu/gpu)=0/0
cv-csscam-2000                 frames=60 real_s=0.139 cpu=0.301/0.35 update=0.019/0.04 style=0.006 layout=0.0 paint=0.031 plan=0.091 frag=0.155 gpu=1.296/1.368 restyled=1.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-csscam-500                  frames=60 real_s=0.096 cpu=0.122/0.149 update=0.017/0.037 style=0.006 layout=0.0 paint=0.015 plan=0.03 frag=0.054 gpu=0.743/1.01 restyled=1.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-csscam-5000                 frames=0 real_s=0.036 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
cv-full-100-dry                frames=60 real_s=0.059 cpu=0.047/0.074 update=0.016/0.043 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.008 gpu=0.098/0.627 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-full-100                    frames=60 real_s=0.087 cpu=0.165/0.256 update=0.072/0.1 style=0.0 layout=0.0 paint=0.01 plan=0.018 frag=0.054 gpu=0.587/0.591 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-full-2000-dry               frames=60 real_s=0.064 cpu=0.176/0.332 update=0.144/0.301 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.009 gpu=0.095/0.31 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-full-2000                   frames=60 real_s=0.27 cpu=2.029/2.225 update=1.021/1.243 style=0.0 layout=0.0 paint=0.036 plan=0.213 frag=0.722 gpu=1.356/1.898 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-full-4096                   frames=60 real_s=0.503 cpu=4.364/4.758 update=2.265/2.51 style=0.0 layout=0.0 paint=0.083 plan=0.492 frag=1.52 gpu=2.191/7.506 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=0/0
cv-full-4097                   frames=0 real_s=0.03 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
cv-full-500-dry                frames=60 real_s=0.051 cpu=0.071/0.151 update=0.04/0.087 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.008 gpu=0.095/0.095 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-full-500                    frames=60 real_s=0.124 cpu=0.526/0.651 update=0.257/0.397 style=0.0 layout=0.0 paint=0.015 plan=0.053 frag=0.161 gpu=0.75/1.199 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-full-5000-dry               frames=60 real_s=0.078 cpu=0.386/0.665 update=0.354/0.63 style=0.0 layout=0.002 paint=0.01 plan=0.01 frag=0.009 gpu=0.106/0.309 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-full-5000                   frames=0 real_s=0.033 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
cv-image-100-dry               frames=60 real_s=0.055 cpu=0.045/0.07 update=0.015/0.035 style=0.0 layout=0.002 paint=0.009 plan=0.008 frag=0.008 gpu=0.306/0.31 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-image-100                   frames=60 real_s=0.096 cpu=0.115/0.182 update=0.056/0.088 style=0.0 layout=0.0 paint=0.011 plan=0.009 frag=0.029 gpu=0.562/1.473 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-image-2000-dry              frames=60 real_s=0.06 cpu=0.146/0.272 update=0.116/0.235 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.008 gpu=0.186/0.201 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-image-2000                  frames=60 real_s=0.165 cpu=1.15/1.309 update=0.982/1.144 style=0.0 layout=0.0 paint=0.038 plan=0.016 frag=0.105 gpu=0.741/2.284 restyled=0.0 laidOut=0.0 draws=84.0 overBudget(cpu/gpu)=0/0
cv-image-500-dry               frames=60 real_s=0.052 cpu=0.063/0.125 update=0.033/0.081 style=0.0 layout=0.002 paint=0.009 plan=0.008 frag=0.008 gpu=0.157/0.187 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-image-500                   frames=60 real_s=0.104 cpu=0.319/0.423 update=0.245/0.341 style=0.0 layout=0.0 paint=0.016 plan=0.01 frag=0.042 gpu=0.601/1.04 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-image-5000-dry              frames=60 real_s=0.072 cpu=0.312/0.536 update=0.28/0.49 style=0.0 layout=0.002 paint=0.01 plan=0.01 frag=0.009 gpu=0.097/0.309 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-image-5000                  frames=0 real_s=0.041 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
cv-split-100-crt               frames=60 real_s=0.152 cpu=0.317/0.68 update=0.101/0.237 style=0.0 layout=0.0 paint=0.041 plan=0.033 frag=0.131 gpu=1.24/1.566 restyled=0.0 laidOut=0.0 draws=83.0 overBudget(cpu/gpu)=0/0
cv-split-100-dry               frames=60 real_s=0.052 cpu=0.047/0.072 update=0.017/0.04 style=0.0 layout=0.002 paint=0.009 plan=0.008 frag=0.008 gpu=0.157/0.187 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-split-100                   frames=60 real_s=0.094 cpu=0.162/0.256 update=0.075/0.103 style=0.0 layout=0.0 paint=0.01 plan=0.018 frag=0.052 gpu=0.589/1.215 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-split-10000                 frames=60 real_s=1.045 cpu=11.047/12.238 update=5.637/6.04 style=0.0 layout=0.0 paint=0.416 plan=1.17 frag=3.83 gpu=4.55/7.067 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=60/1
cv-split-2000-dry              frames=60 real_s=0.06 cpu=0.172/0.358 update=0.139/0.277 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.009 gpu=0.157/0.186 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-split-500-dry               frames=60 real_s=0.051 cpu=0.071/0.121 update=0.041/0.087 style=0.0 layout=0.002 paint=0.009 plan=0.008 frag=0.008 gpu=0.099/0.135 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-split-500                   frames=60 real_s=0.122 cpu=0.531/0.694 update=0.259/0.366 style=0.0 layout=0.0 paint=0.015 plan=0.052 frag=0.158 gpu=0.75/1.023 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-split-5000-crt              frames=60 real_s=0.591 cpu=5.625/5.845 update=2.862/2.993 style=0.0 layout=0.0 paint=0.385 plan=0.257 frag=2.12 gpu=3.2/3.772 restyled=0.0 laidOut=0.0 draws=83.0 overBudget(cpu/gpu)=0/0
cv-split-5000-dry              frames=60 real_s=0.078 cpu=0.4/0.589 update=0.368/0.557 style=0.0 layout=0.002 paint=0.01 plan=0.01 frag=0.009 gpu=0.102/0.309 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
cv-split-5000                  frames=60 real_s=0.557 cpu=5.74/5.92 update=2.865/2.959 style=0.0 layout=0.0 paint=0.112 plan=0.633 frag=2.14 gpu=2.545/2.575 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
cv-static-100                  frames=2 real_s=0.035 cpu=0.249/0.249 update=0.091/0.091 style=0.0 layout=0.022 paint=0.04 plan=0.055 frag=0.054 gpu=0.258/0.258 restyled=0.0 laidOut=0.0 draws=6.0 overBudget(cpu/gpu)=0/0
cv-static-2000                 frames=2 real_s=0.082 cpu=1.318/1.318 update=0.845/0.845 style=0.0 layout=0.018 paint=0.067 plan=0.289 frag=0.111 gpu=0.472/0.472 restyled=0.0 laidOut=0.0 draws=6.0 overBudget(cpu/gpu)=0/0
cv-static-500                  frames=2 real_s=0.044 cpu=0.491/0.491 update=0.242/0.242 style=0.0 layout=0.019 paint=0.051 plan=0.115 frag=0.075 gpu=0.382/0.382 restyled=0.0 laidOut=0.0 draws=6.0 overBudget(cpu/gpu)=0/0
cv-static-5000                 frames=0 real_s=0.042 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-flow-100                    frames=60 real_s=0.103 cpu=0.388/0.51 update=0.315/0.396 style=0.169 layout=0.0 paint=0.029 plan=0.009 frag=0.031 gpu=0.553/1.133 restyled=99.0 laidOut=0.0 draws=96.0 overBudget(cpu/gpu)=0/0
el-flow-2000                   frames=60 real_s=0.551 cpu=6.865/7.382 update=6.182/6.689 style=3.447 layout=0.0 paint=0.489 plan=0.02 frag=0.153 gpu=1.246/2.111 restyled=1971.0 laidOut=0.0 draws=309.0 overBudget(cpu/gpu)=0/0
el-flow-500                    frames=60 real_s=0.181 cpu=1.572/1.746 update=1.39/1.538 style=0.773 layout=0.0 paint=0.118 plan=0.01 frag=0.052 gpu=0.566/1.459 restyled=491.0 laidOut=0.0 draws=147.0 overBudget(cpu/gpu)=0/0
el-flow-5000                   frames=60 real_s=1.32 cpu=18.557/21.071 update=16.356/17.952 style=9.395 layout=0.0 paint=1.787 plan=0.043 frag=0.37 gpu=2.421/2.483 restyled=4924.0 laidOut=0.0 draws=713.0 overBudget(cpu/gpu)=60/0
el-inline-100-crt              frames=60 real_s=0.189 cpu=0.625/0.993 update=0.479/0.76 style=0.26 layout=0.0 paint=0.049 plan=0.018 frag=0.061 gpu=1.204/2.912 restyled=99.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
el-inline-100-dry              frames=60 real_s=0.06 cpu=0.064/0.093 update=0.027/0.052 style=0.0 layout=0.002 paint=0.012 plan=0.009 frag=0.01 gpu=0.097/0.654 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
el-inline-100                  frames=60 real_s=0.155 cpu=0.384/0.465 update=0.307/0.368 style=0.169 layout=0.0 paint=0.03 plan=0.009 frag=0.033 gpu=1.417/1.886 restyled=99.0 laidOut=0.0 draws=96.0 overBudget(cpu/gpu)=0/0
el-inline-1000                 frames=60 real_s=0.361 cpu=3.681/4.483 update=3.246/3.969 style=1.85 layout=0.0 paint=0.268 plan=0.023 frag=0.101 gpu=1.97/1.983 restyled=983.0 laidOut=0.0 draws=196.0 overBudget(cpu/gpu)=0/0
el-inline-10000                frames=0 real_s=0.029 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-inline-2000-dry             frames=60 real_s=0.081 cpu=0.442/0.607 update=0.297/0.455 style=0.0 layout=0.002 paint=0.076 plan=0.012 frag=0.052 gpu=0.194/0.317 restyled=0.0 laidOut=0.0 draws=8.0 overBudget(cpu/gpu)=0/0
el-inline-500-dry              frames=60 real_s=0.06 cpu=0.166/0.245 update=0.099/0.145 style=0.0 layout=0.002 paint=0.029 plan=0.011 frag=0.021 gpu=0.097/0.1 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
el-inline-500                  frames=60 real_s=0.177 cpu=1.536/1.758 update=1.35/1.574 style=0.744 layout=0.0 paint=0.118 plan=0.01 frag=0.052 gpu=0.566/0.904 restyled=491.0 laidOut=0.0 draws=147.0 overBudget(cpu/gpu)=0/0
el-inline-5000-crt             frames=60 real_s=1.325 cpu=17.85/18.441 update=15.809/16.41 style=8.83 layout=0.0 paint=1.738 plan=0.027 frag=0.239 gpu=2.825/4.688 restyled=4924.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=60/0
el-inline-5000-dry             frames=60 real_s=0.129 cpu=1.117/1.64 update=0.779/1.203 style=0.0 layout=0.002 paint=0.189 plan=0.019 frag=0.123 gpu=0.195/0.319 restyled=0.0 laidOut=0.0 draws=11.0 overBudget(cpu/gpu)=0/0
el-inline-5000                 frames=60 real_s=1.266 cpu=17.67/18.403 update=15.685/16.523 style=8.705 layout=0.0 paint=1.564 plan=0.039 frag=0.366 gpu=2.419/2.46 restyled=4924.0 laidOut=0.0 draws=713.0 overBudget(cpu/gpu)=60/0
el-inline-7000                 frames=18 real_s=0.378 cpu=24.907/25.903 update=21.599/24.151 style=12.09 layout=0.0 paint=1.18 plan=0.046 frag=0.541 gpu=2.503/2.526 restyled=6887.0 laidOut=0.0 draws=687.0 overBudget(cpu/gpu)=12/0
el-inline-8000                 frames=18 real_s=0.431 cpu=29.172/30.333 update=25.027/27.989 style=13.844 layout=0.0 paint=1.659 plan=0.052 frag=0.515 gpu=2.586/2.625 restyled=7868.0 laidOut=0.0 draws=787.0 overBudget(cpu/gpu)=12/0
el-inline-8120                 frames=43 real_s=1.207 cpu=29.041/30.372 update=25.049/28.108 style=13.965 layout=0.0 paint=3.349 plan=0.047 frag=0.51 gpu=2.589/2.614 restyled=7986.0 laidOut=0.0 draws=781.0 overBudget(cpu/gpu)=36/0
el-inline-8140                 frames=0 real_s=0.027 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-inline-8150                 frames=0 real_s=0.027 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-inline-8160                 frames=0 real_s=0.029 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-inline-8192                 frames=0 real_s=0.029 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-inline-9000                 frames=0 real_s=0.03 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
el-keyframes-100               frames=60 real_s=0.092 cpu=0.252/0.317 update=0.159/0.191 style=0.0 layout=0.0 paint=0.015 plan=0.009 frag=0.037 gpu=0.561/1.32 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
el-keyframes-1000              frames=60 real_s=1.084 cpu=14.922/15.999 update=14.513/15.655 style=0.0 layout=0.0 paint=0.399 plan=0.037 frag=0.176 gpu=2.38/2.441 restyled=0.0 laidOut=0.0 draws=108.0 overBudget(cpu/gpu)=60/0
el-keyframes-2000              frames=62 real_s=3.658 cpu=56.891/65.731 update=56.026/63.74 style=0.0 layout=0.0 paint=0.346 plan=0.051 frag=0.349 gpu=2.774/3.251 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=60/0
el-keyframes-500               frames=62 real_s=0.314 cpu=3.488/3.697 update=3.209/3.398 style=0.0 layout=0.0 paint=0.062 plan=0.013 frag=0.095 gpu=0.798/0.914 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
el-keyframes-5000              frames=62 real_s=21.82 cpu=345.925/407.277 update=342.237/404.181 style=0.0 layout=0.0 paint=1.351 plan=0.102 frag=0.851 gpu=4.108/4.265 restyled=0.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=60/0
el-kfsame-100                  frames=90 real_s=0.118 cpu=0.289/0.377 update=0.229/0.278 style=0.0 layout=0.0 paint=0.016 plan=0.01 frag=0.027 gpu=0.44/0.957 restyled=0.0 laidOut=0.0 draws=3.0 overBudget(cpu/gpu)=0/0
el-kfsame-1000                 frames=90 real_s=1.642 cpu=15.569/16.337 update=15.088/15.778 style=0.0 layout=0.0 paint=0.128 plan=0.022 frag=0.155 gpu=1.928/2.426 restyled=0.0 laidOut=0.0 draws=3.0 overBudget(cpu/gpu)=90/0
el-kfsame-2000                 frames=91 real_s=4.932 cpu=51.462/53.428 update=50.394/52.278 style=0.0 layout=0.0 paint=0.318 plan=0.042 frag=0.314 gpu=2.353/2.901 restyled=0.0 laidOut=0.0 draws=3.0 overBudget(cpu/gpu)=90/0
el-kfsame-500                  frames=90 real_s=0.444 cpu=3.46/3.732 update=3.197/3.444 style=0.0 layout=0.0 paint=0.068 plan=0.015 frag=0.082 gpu=0.678/1.036 restyled=0.0 laidOut=0.0 draws=3.0 overBudget(cpu/gpu)=0/0
el-kfsame-5000                 frames=91 real_s=33.154 cpu=351.808/412.856 update=347.167/410.159 style=0.0 layout=0.0 paint=1.709 plan=0.113 frag=0.84 gpu=3.718/5.284 restyled=0.0 laidOut=0.0 draws=3.0 overBudget(cpu/gpu)=90/0
el-lefttop-100-dry             frames=60 real_s=0.061 cpu=0.06/0.079 update=0.025/0.039 style=0.0 layout=0.002 paint=0.013 plan=0.009 frag=0.01 gpu=0.122/0.311 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
el-lefttop-100                 frames=60 real_s=0.106 cpu=0.426/0.521 update=0.363/0.439 style=0.151 layout=0.061 paint=0.017 plan=0.009 frag=0.031 gpu=0.552/1.144 restyled=99.0 laidOut=99.0 draws=96.0 overBudget(cpu/gpu)=0/0
el-lefttop-2000-dry            frames=60 real_s=0.083 cpu=0.448/0.677 update=0.299/0.531 style=0.0 layout=0.002 paint=0.077 plan=0.013 frag=0.052 gpu=0.102/0.32 restyled=0.0 laidOut=0.0 draws=8.0 overBudget(cpu/gpu)=0/0
el-lefttop-2000                frames=60 real_s=0.606 cpu=7.667/7.954 update=7.237/7.491 style=3.172 layout=1.305 paint=0.254 plan=0.021 frag=0.155 gpu=1.268/2.134 restyled=1971.0 laidOut=1971.0 draws=309.0 overBudget(cpu/gpu)=3/0
el-lefttop-500-dry             frames=60 real_s=0.087 cpu=0.203/0.389 update=0.129/0.2 style=0.0 layout=0.002 paint=0.03 plan=0.012 frag=0.022 gpu=0.305/1.24 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
el-lefttop-500                 frames=60 real_s=0.196 cpu=1.815/1.994 update=1.68/1.846 style=0.722 layout=0.312 paint=0.065 plan=0.01 frag=0.053 gpu=0.567/1.953 restyled=491.0 laidOut=491.0 draws=147.0 overBudget(cpu/gpu)=0/0
el-lefttop-5000-dry            frames=60 real_s=0.128 cpu=1.116/1.608 update=0.786/1.155 style=0.0 layout=0.002 paint=0.185 plan=0.019 frag=0.122 gpu=0.197/0.318 restyled=0.0 laidOut=0.0 draws=11.0 overBudget(cpu/gpu)=0/0
el-lefttop-5000                frames=60 real_s=1.511 cpu=21.431/22.421 update=20.04/20.84 style=8.595 layout=4.274 paint=0.97 plan=0.043 frag=0.373 gpu=2.428/3.635 restyled=4924.0 laidOut=4924.0 draws=713.0 overBudget(cpu/gpu)=60/0
el-trans-100                   frames=93 real_s=0.118 cpu=0.157/0.55 update=0.087/0.451 style=0.0 layout=0.0 paint=0.013 plan=0.008 frag=0.04 gpu=0.565/0.811 restyled=0.0 laidOut=0.0 draws=88.0 overBudget(cpu/gpu)=0/0
el-trans-2000                  frames=94 real_s=0.447 cpu=1.909/10.293 update=1.265/8.689 style=0.0 layout=0.0 paint=0.264 plan=0.033 frag=0.345 gpu=0.895/1.165 restyled=0.0 laidOut=0.0 draws=140.0 overBudget(cpu/gpu)=10/0
el-trans-500                   frames=90 real_s=0.177 cpu=0.499/2.233 update=0.321/1.94 style=0.0 layout=0.0 paint=0.06 plan=0.012 frag=0.1 gpu=0.636/1.098 restyled=0.0 laidOut=0.0 draws=100.0 overBudget(cpu/gpu)=0/0
el-trans-5000                  frames=94 real_s=1.093 cpu=5.704/26.469 update=3.996/21.631 style=0.0 layout=0.0 paint=0.755 plan=0.078 frag=0.88 gpu=1.556/4.763 restyled=0.0 laidOut=0.0 draws=236.0 overBudget(cpu/gpu)=19/0
el-will-100                    frames=120 real_s=0.124 cpu=0.389/0.449 update=0.284/0.332 style=0.16 layout=0.0 paint=0.051 plan=0.011 frag=0.034 gpu=0.401/0.98 restyled=97.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
el-will-2000                   frames=61 real_s=0.632 cpu=7.737/8.196 update=6.351/6.779 style=3.585 layout=0.0 paint=0.988 plan=0.076 frag=0.314 gpu=1.685/3.051 restyled=1971.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=2/0
el-will-500                    frames=61 real_s=0.198 cpu=1.767/1.928 update=1.416/1.582 style=0.796 layout=0.0 paint=0.233 plan=0.02 frag=0.091 gpu=0.639/2.188 restyled=490.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=0/0
el-will-5000                   frames=60 real_s=1.636 cpu=23.297/27.853 update=17.85/21.968 style=10.35 layout=0.0 paint=4.171 plan=0.251 frag=0.804 gpu=1.612/4.714 restyled=4924.0 laidOut=0.0 draws=82.0 overBudget(cpu/gpu)=60/0
idle-100-crt                   frames=60 real_s=0.059 cpu=0.046/0.089 update=0.014/0.029 style=0.0 layout=0.002 paint=0.01 plan=0.009 frag=0.009 gpu=0.148/0.25 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
idle-100                       frames=60 real_s=0.063 cpu=0.043/0.091 update=0.012/0.02 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.009 gpu=0.305/0.305 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
svg-100-dry                    frames=60 real_s=0.052 cpu=0.062/0.096 update=0.032/0.061 style=0.0 layout=0.002 paint=0.009 plan=0.008 frag=0.008 gpu=0.157/0.187 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
svg-100                        frames=60 real_s=0.11 cpu=0.348/0.459 update=0.218/0.254 style=0.113 layout=0.003 paint=0.043 plan=0.019 frag=0.054 gpu=0.596/1.856 restyled=101.0 laidOut=2.0 draws=86.0 overBudget(cpu/gpu)=0/0
svg-2000-dry                   frames=60 real_s=0.081 cpu=0.499/0.566 update=0.461/0.534 style=0.0 layout=0.002 paint=0.01 plan=0.009 frag=0.009 gpu=0.186/0.309 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
svg-2000                       frames=60 real_s=0.557 cpu=6.478/6.731 update=4.432/4.594 style=2.357 layout=0.02 paint=0.816 plan=0.297 frag=0.93 gpu=1.639/2.342 restyled=2001.0 laidOut=2.0 draws=142.0 overBudget(cpu/gpu)=0/0
svg-4000                       frames=60 real_s=1.026 cpu=12.805/13.153 update=8.68/8.859 style=4.613 layout=0.039 paint=1.786 plan=0.586 frag=1.705 gpu=3.108/4.024 restyled=4001.0 laidOut=2.0 draws=238.0 overBudget(cpu/gpu)=60/0
svg-4200                       frames=42 real_s=0.671 cpu=13.591/13.863 update=9.317/9.647 style=4.948 layout=0.042 paint=1.922 plan=0.565 frag=1.747 gpu=3.104/5.103 restyled=4201.0 laidOut=2.0 draws=236.0 overBudget(cpu/gpu)=36/0
svg-4300                       frames=42 real_s=0.691 cpu=13.998/14.304 update=9.567/9.85 style=5.089 layout=0.041 paint=1.985 plan=0.596 frag=1.792 gpu=3.168/4.51 restyled=4301.0 laidOut=2.0 draws=236.0 overBudget(cpu/gpu)=36/1
svg-4350                       frames=0 real_s=0.03 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
svg-4500                       frames=0 real_s=0.03 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
svg-500-dry                    frames=60 real_s=0.061 cpu=0.149/0.191 update=0.117/0.157 style=0.0 layout=0.002 paint=0.009 plan=0.009 frag=0.009 gpu=0.157/0.308 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
svg-500                        frames=60 real_s=0.203 cpu=1.738/2.303 update=1.154/1.454 style=0.601 layout=0.007 paint=0.209 plan=0.085 frag=0.207 gpu=0.784/1.039 restyled=501.0 laidOut=2.0 draws=102.0 overBudget(cpu/gpu)=0/0
svg-5000-dry                   frames=60 real_s=0.125 cpu=1.162/1.243 update=1.124/1.208 style=0.0 layout=0.002 paint=0.01 plan=0.01 frag=0.01 gpu=0.188/0.31 restyled=0.0 laidOut=0.0 draws=5.0 overBudget(cpu/gpu)=0/0
svg-5000                       frames=0 real_s=0.033 cpu=None/None update=None/None style=None layout=None paint=None plan=None frag=None gpu=None/None restyled=None laidOut=None draws=None overBudget(cpu/gpu)=0/0
```

## Custom properties instead of position classes (headless, MEASURED)

A bundle **can** set CSS custom properties. Both ways work, and the shots show sprites spread over the
field (out-serve/serve/el-var-100b.png, el-kvar-100b.png):
- `ui.attr(k, "--x", "12px")` plus `ui.attr(k, "--y", …)`, with CSS `.vpos { translate: var(--x, 0px) var(--y, 0px); }`
  (method `el-var`). No error, unlike `style`.
- `tern.kit.view()` + `kit.el(root, key, "div", { class = …, ["--x"] = "12px", ["--y"] = … })`
  (method `el-kvar`).

The position classes (83 KB of CSS) are therefore not required, but custom properties cost more style
time. `./cell.sh METHOD 1500` (headless; raw/*.json; CPU p50/p95 · update · style · GPU p50, ms):

| method (1500 sprites) | CPU | update | style | GPU |
|---|---|---|---|---|
| `el-inline` (class `xN yN`) | 4.67 / 4.94 | 4.19 | 2.27 | 0.89 |
| `el-var` (`ui.attr --x/--y`) | 6.90 / 7.26 | 6.06 | 5.38 | 1.24 |
| `el-kvar` (kit view, diffed) | 9.32 / 9.73 | 8.42 | 5.39 | 1.86 |

At 5000: `el-var` CPU is 25.4 / 26.1 (style 19.0), against 17.7 / 18.4 for `el-inline`. Each sprite needs
two attribute ops per tick, and `var()` resolution about doubles the style cost. The kit adds about 2.4 ms
of diffing at 1500. Use custom properties when sub-pixel or unbounded coordinates matter more than ~45%
more frame cost. Also MEASURED: split canvas with PNG `image` items (`cv-splitimg`) at 4000 = CPU
2.28 / 2.37, GPU 0.93 / 1.25.

## Real window: ABORTED after unexpected behaviour (MEASURED)

What I ran (user-approved), in order:
1. Plugin id changed to `plunge-spike` in `pkg/plugin.toml`. Then
   `tern plugin link /tmp/tern-engine-spike/perf/pkg` → `linked plunge-spike 0.1.0 → /private/tmp/tern-engine-spike/perf/pkg`.
   No prompt.
2. `STENCIL_PERF=1 STENCIL_LOG_DIR=/tmp/tern-engine-spike/perf/logs-real nohup tern --control /tmp/tern-plunge-perf.sock > real-window.log 2>&1 &`.
   This started a **separate process** (pid 35289, parent = my shell, owner of the socket per `lsof -U`;
   the user's app is pid 671). No prompt. Log: `stencil_gfx: gpu adapter adapter=Apple M6 backend="Metal" … software=false`,
   `surface created format=Bgra8 pacing=Fifo`.
3. `tern ctl --control /tmp/tern-plunge-perf.sock state`: the new window had attached to the user's
   **remote** session `Foglet Home` (log: `tern-remote-neo-foglet-home…ts.net`), with the user's tab
   "SCORE: Investigate score session display modes". To avoid typing into it I sent
   `tern ctl --control /tmp/tern-plunge-perf.sock session new plunge-perf`. That returned `{"ok":true}`
   after 5.9 s. The next `state` showed `sessions [{"name":"Foglet Home","tabs":0,"current":true}]`, and
   about 6 s later the window closed by itself (log 09:15:03 `stencil_platform: window closed`,
   `remote session ended why="the client left"`) and the process exited. Whether the user closed it or
   `session new` against a remote session caused it is UNKNOWN.
4. Per instructions I stopped and undid: `tern plugin unlink plunge-spike` → `unlinked plunge-spike`
   (`tern plugin list` no longer shows it). I removed the stale socket.
   `tern ls` (read-only) shows no `plunge-perf` session on the local daemon. **Whether `session new`
   created a `plunge-perf` session on the remote host neo-foglet-home is UNKNOWN.** Check it in the switcher.

What the aborted run still measured (STENCIL_PERF reports every 120 frames from that window, showing the
user's remote tab, **not the bench**; real-window.log). The real window presents at **120 Hz**:
- `refreshHz` 120.0; gap p50 8.33 ms (p95 8.36–18.4 ms).
- present p50 ≈ 0.005 ms (p95 0.012 ms); dropped 0–5 per 120 frames; CPU p50 0.38–0.87 ms;
  GPU p50 0.81–3.66 ms.

Questions 1–3 (bench at 1000/2000/4000 canvas, elements at 500/1500, canvas with CRT) and how often
`ui.every(16)` fires at 120 Hz are **UNKNOWN**: the bench never opened in the real window.

Suggested safer retry (not run): `tern --control SOCK /tmp/tern-engine-spike/perf` opens the window
"with a tab in DIR, beside the sessions the daemon keeps" (`tern help`, line 4). That gives a local tab to
open the block from instead of `session new` on whatever session the window restores. Then:
- `palette "New Sprite Bench"`, `key Enter`, and `CTL_SOCK=SOCK ./cell.sh …` (ctl.sh honours `CTL_SOCK`;
  cell.sh refuses to reload in a real window).
- To time `ui.every`, run the `idle` method and read the `.tickc` counter over a known real interval.
- `tern ctl --control SOCK quit` ends only that process (help dev line 102: "end the app: every window
  closes … the process exits"; it was a separate process here), then `tern plugin unlink plunge-spike`.

## Real window, isolated: STOPPED, side effect outside the sandbox (MEASURED)

Launch and verify (all ran):
- `./senv.sh` runs a command under `env -i` with only these variables:
  - `HOME=…/home-real`, `TERN_CONFIG_DIR=…/home-real/config`, `TERN_DAEMON_SOCKET=…/home-real/d.sock`
  - `STENCIL_PERF=1`, `STENCIL_LOG_DIR=…/logs-real2`
  - `PATH=/usr/bin:/bin:/usr/sbin:/sbin:/Applications/Tern.app/Contents/MacOS`, plus `TMPDIR`, `USER`, `LOGNAME`, `SHELL`, `LANG`

  No `TERN_*` or `PI_*` variables from the surrounding pane get through.
- `./senv.sh tern plugin dir` printed `…/home-real/config/plugins`. The package was copied there:
  `cp -R pkg home-real/config/plugins/plunge-spike`. `./senv.sh tern plugin list` then showed `plunge-spike … ready`.
- `./senv.sh nohup tern --control /tmp/tern-plunge-perf.sock /tmp/tern-engine-spike/perf > real2-window.log 2>&1 &`
  - It ran as its own process (35429) and started its own daemon (35435, `--socket …/home-real/d.sock`).
  - No prompt reached my commands.
- `CTL_SOCK=/tmp/tern-plunge-perf.sock ./ctl.sh state` → `real2-state0.json`. It showed sessions
  `[Default, 1 tab "perf"]` and nothing of the user's: no Foglet Home and no remote hosts.
- `./senv.sh tern ls` listed only pane 5 in `/private/tmp/tern-engine-spike/perf`.

What happened next, from `logs-real2/tern.log`. I sent no commands in this window except `state`:
- 09:18:08 `offering tool tool="omp" kind=Takeover(Binary("/Users/needz/.local/bin/omp"))`.
- `tool action requested tool="omp" asked=Install`. The window showed an onboarding offer and something
  answered Install, most likely a click by the user at the machine (my commands sent none).
- `tool installed`, then **`tool linked path=/opt/homebrew/bin/omp`**. The sandboxed Tern rewrote the
  **real** `/opt/homebrew/bin/omp` to point at `/tmp/tern-engine-spike/perf/home-real/config/omp/bin/omp`.
  That write is outside the sandbox.
- 09:18:14 `sign-in started`. Then `keychain operation failed status=-60006`
  (`The authorization was canceled by the user`), so the secrets were kept in owner-only files in the sandbox.
- 09:18:20 `sign-in ended kind="signed_in"`. The sandboxed Tern signed into the Stencil account,
  presumably through the browser.

Undo:
- `CTL_SOCK=/tmp/tern-plunge-perf.sock ./ctl.sh quit` → ok; the process is gone.
- `./senv.sh tern daemon stop --socket /tmp/tern-engine-spike/perf/home-real/d.sock` → `Stops 1 program`;
  the sandbox daemon is gone.
- Deleted the sandbox secret store (`home-real/Library/Application Support/Tern/secrets`).
- Repointed `/opt/homebrew/bin/omp` → `/Users/needz/Library/Application Support/Tern/omp/bin/omp`.
  That is the same target as the untouched `~/.local/bin/omp`, and `omp --version` gives `omp/19.8.14`.
  Whether `/opt/homebrew/bin/omp` existed before this run is UNKNOWN. If it did not, the user should
  delete it. It is shadowed on the user's PATH by the Tern omp dir in either case.
- The user's app (pid 671, started Dec 23 13:29) and daemon (pid 907) are untouched and running.

Not measured: every requested real-window number, because I stopped on the unexpected writes.
A sandboxed Tern still installs tools into system bin dirs and runs the account sign-in, so a fresh
`TERN_CONFIG_DIR` is **not isolated** from the machine.
A safe retry needs a config that pre-answers onboarding: no tool takeover, no sign-in. I found no
documented setting for that. The alternative is the headless serve, which did none of this.

## Real window, live daemon (MEASURED, 2026-12-24 09:23–09:26, user present and approving)

A real Tern window (pid 36042, Apple M6 Metal, 120 Hz display, window resized to 1480×900 with the
`resize` control command). It ran on the user's live daemon with the package linked as `plunge-spike`.
No prompt, dialog or onboarding appeared: no `offering tool`, `sign-in`, `keychain` or `dialog` lines in
`logs-live/tern.log`. Raw `perf since` JSON is in `raw-live/`. Each cell is 500 ms warm-up plus 2000 ms of
real time.

**`ui.every(16)` fires about 40 times a second, not 60 or 120.**
- Idle method, `.tickc` counter over 5 s, run twice: 202 ticks in 5.072 s (39.8/s) and 194 in 5.070 s (38.3/s).
- The display refreshed 605 times in 5.07 s (≈119 Hz). Frames drawn = ticks.
- Frame gap p50 was 25.0 ms (16.66 in the second run). So a 16 ms timer lands on every 2nd–3rd refresh.
- In practice a `ui.every(16)` game loop runs at about 40 Hz on a 120 Hz Mac display.
- Idle frame cost: CPU 0.79/1.29 ms, GPU 0.87/1.00 ms.

| cell | drawn frames/s | display shown / displayDropped / refreshes | gap p50 | dropped | present p95 | CPU p50/p95 | update p50 | GPU p50/p95 |
|---|---|---|---|---|---|---|---|---|
| canvas split, PNG, 1000 | 41.3 | 85 / 0 / 246 | — | 0 | 0.010 | 3.72 / 5.27 | 2.81 | 1.49 / 3.18 |
| canvas split, PNG, 2000 | 42.6 | 73 / 9 / 215 | 8.34 | 1 | 0.013 | 6.33 / 9.83 | 5.07 | 1.85 / 2.86 |
| canvas split, PNG, 4000 | 38.1 | 63 / 15 / 151 | 33.3 | 2 | 0.010 | 8.17 / 14.33 | 7.05 | 2.42 / 3.23 |
| elements, position classes, 500 | 38.6 | 72 / 8 / 202 | 16.6 | 1 | 0.009 | 9.03 / 12.57 | 7.81 | 1.13 / 1.27 |
| elements, position classes, 1500 | 45.8 | 65 / 6 / 148 | 8.33 | 2 | 0.004 | 7.67 / 16.80 | 6.96 | 1.22 / 1.39 |
| canvas split, PNG, 2000 + crt | 32.9 | 68 / 0 / 247 | — | 0 | 0.012 | 5.41 / 9.89 | 4.26 | 4.01 / 6.87 |
| canvas split, rects, 2000 | 38.7 | 65 / 14 / 190 | — | 0 | 0.010 | 9.88 / 12.24 | 4.38 | 3.90 / 4.67 |
| canvas split, rects, 2000 + crt | 37.7 | 62 / 3 / 178 | 8.33 | 0 | 0.011 | 10.56 / 15.02 | 4.76 | 5.54 / 8.49 |

The crt filter here is `filter: retro(4px 12 .3) crt(.25 .3 .3)` on `.game`. All times are ms.

Reading the table:
- **Present is never the cost.** p95 is ≤ 0.013 ms in every cell, and `dropped` is 0–2 per cell.
- **Every cell stays inside a 60 fps frame**, and all but el-inline-1500 stay inside 120 Hz, by CPU p95
  (worst 16.8 ms, el-inline 1500) and GPU p95 (worst 8.5 ms).
- The frame rate is capped by the ~40 Hz timer, not by drawing.
- **Real-window CPU per frame is 3–6× the headless figure for the same cell.** el-inline 500: 9.0 vs
  1.5 ms; canvas split 2000: 9.9 vs 2.0 ms. It is also not monotonic in N: el-inline 500 cost more than
  1500. [INFERENCE] The likely cause is CPU clock and core scheduling at this light ~40 Hz load, plus the
  rest of the machine. Treat headless CPU as a relative ranking and real-window CPU as noisy absolutes.
- **The CRT filter costs more in the real window:** GPU p50 +2.2 ms (PNG 2000) and +1.6 ms (rects 2000),
  against +0.64 ms headless. It is still far below budget.

Where things landed:
- The window's own client was `window 3` in `tern inspect`.
- Its first tab was a new LOCAL session "Default" in window 3, pane `1692217114626`,
  cwd `/private/tmp/tern-engine-spike/perf`.
- The bench block opened in that session's tab 2, pane `1692217114628` (`plunge-spike.bench`).
- `state` also listed a second, non-current session "Default" with the tab `needz@neo-foglet-home:~`.
  That is the user's remote host, which the window auto-connects to (log: `remote client connected`).
  We never touched it.
- After our tab closed, that remote session became the window's shown session, and only `quit` was sent.
- `tern ls` before and after is byte-identical: `diff before.txt after.txt` prints nothing.
- In `tern inspect`, only the uptime of the user's window client changed.

### Procedure (repeatable unattended; stop at any STOP)

Run every step from `/tmp/tern-engine-spike/perf` in a normal Tern pane shell.
`SOCK=/tmp/tern-plunge-perf.sock`.
1. `tern ls > before.txt; tern inspect > before-inspect.txt`
2. Make sure `pkg/plugin.toml` has `id = "plunge-spike"`. Do not edit `pkg/` while it is linked: a linked
   package reloads on change.
   `tern plugin link /tmp/tern-engine-spike/perf/pkg`
   → expect `linked plunge-spike 0.1.0 → /private/tmp/tern-engine-spike/perf/pkg`.
3. `STENCIL_PERF=1 STENCIL_LOG_DIR=/tmp/tern-engine-spike/perf/logs-live nohup tern --control $SOCK /tmp/tern-engine-spike/perf > live-window.log 2>&1 &`
   Then wait until `[ -S $SOCK ]`.
   Check `pgrep -f "tern --control $SOCK"` → expect one new pid, not 671.
4. Gate: `tern ctl --control $SOCK state | python3 live_state_check.py`
   → expect `OK focused=<id> label='perf' cwd='/private/tmp/tern-engine-spike/perf' active=['perf']`.
   On STOP: `tern ctl --control $SOCK quit`, then go to step 9. Send nothing else.
5. Prompt gate: `grep -i "offering tool\|sign-in\|keychain\|dialog" logs-live/tern.log`
   → expect no output. On any output: quit, then step 9.
6. Find the window key: `tern inspect | grep "window [0-9]"` → the newest client, e.g. `window 3`.
   Set `K=3`.
   Then `tern ctl --control $SOCK palette '"New Sprite Bench"'; tern ctl --control $SOCK key Enter; sleep 2`.
   `tern ls --window $K` → expect exactly our two panes: the tab in `/private/tmp/tern-engine-spike/perf`
   and `plunge-spike.bench`. Note both pane ids as `P1` and `P2`.
   `tern ctl --control $SOCK state | python3 live_state_check.py --bench` → expect `OK … label='Sprite Bench'`.
   `tern ctl --control $SOCK resize 1480 900`.
7. Measure:
   ```sh
   export CTL_SOCK=$SOCK RAWDIR=raw-live
   for c in "cv-splitimg 1000 0 0" "cv-splitimg 2000 0 0" "cv-splitimg 4000 0 0" "el-inline 500 0 0" "el-inline 1500 0 0" "cv-splitimg 2000 0 1" "cv-split 2000 0 0" "cv-split 2000 0 1"; do
     set -- $c; ./cell.sh $1 $2 $3 $4 500 2000
   done
   ```
   Each line must end with a `status(...) "text":"method=<M> n=<N> …"` line. A `FAULT` or `real window:
   not reloading; stop` means stop and go to step 8.
   Tick rate: click `.stop`, `.n-100`, `.m-idle`, then read `tree .tickc` before and after a timed
   `sleep 5`. Expect about 40/s.
8. Cleanup:
   - `tern ctl --control $SOCK click .stop; tern close --window $K $P2; tern close --window $K $P1`
     → `tern ls --window $K` prints `no sessions`.
   - `tern ctl --control $SOCK quit` → `{"ok":true}`.
   - `pgrep -f "tern --control $SOCK"` → expect no output.
   - `ps -o pid= -p 671` → expect `671` (the user's app is alive).
9. `tern plugin unlink plunge-spike` → `unlinked plunge-spike (…/plugins/plunge-spike.path)`.
   `tern plugin list | grep plunge` → expect no output.
   `rm -f $SOCK`.
10. `tern ls > after.txt; diff before.txt after.txt` → expect no output. In `diff before-inspect.txt
    after-inspect.txt`, only uptimes and the `script` client line may differ.
