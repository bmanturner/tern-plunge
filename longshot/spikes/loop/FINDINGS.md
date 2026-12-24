# Spike: client-side UI bundle game loop in a Tern block (tern 1.0.3, macOS arm64)

Tags: **MEASURED** = I ran it (command + raw result); **DOCS** = Tern manual (`/tmp/tern-docs/<page>.md:<line>`) or
the generated type file `types/tern.d.luau:<line>` (`tern plugin types types`); **UNKNOWN** = not settled, with what I tried.
`[INFERENCE]` marks my reading of measured numbers.

## Rerun

```sh
cd /tmp/tern-engine-spike/loop
tern plugin test pkg --out out        # 8 scenarios x (light + dark) = 16 runs, exit 0, ~10 s
tern plugin test min --out out/min    # smallest example: 1 scenario x 2 runs, exit 0
./variants.sh                         # manifest/runtime limit probes (~3 min: two probes wait out 20 s timeouts)
./attrs.sh                            # which ui.attr names are accepted (~3 s)
for s in 1 5; do tern plugin test pkg measure/tickgrid-$s.txt --out out 2>&1 | python3 measure/parse.py $s; done
```

Last full run: `tern plugin test pkg --out out` → exit 0 three times in a row (MEASURED).

Files:
- `min/` the smallest working example: `plugin.toml` (no service), `ui.luau` (30 lines: focused stage, keydown, `ui.every(16)` redraws a `ui.canvas` sprite), `pane.css`, `tests/open.txt` (opens the block, presses →→, asserts `x=36`, shoots). Shot: `out/min/open/moved.png` (red sprite moved right, under `retro()`+`crt()`).
- `pkg/` the probe package: `plugin.toml`, `host.luau` (service: `tern.kv` save slot, budget-probe flags, busy-loop calibration), `ui.luau` (bundle), `pane.css` (scoped sheet), `global.css` (global sheet with `url(sprite.png)`), `util.luau`, `sub/deep.luau`, `big.luau` (307,290 bytes, from `mkbig.py`), `sprite.png` (32×8, four 8×8 frames, from `mkpng.py`), `tests/01..08-*.txt`.
- `measure/` scenarios run on purpose outside `tests/` (tick grids + `parse.py`, budget bisection, reload-send, focus probe).
- `variants.sh`, `attrs.sh` build packages under `variants/` and print one result line per probe.

## 1. Dev loop

- Manifest (MEASURED, `min/plugin.toml`): `schema`, `id`, `name`, `version`, a `[ui.main]` with `entry = "ui.luau"`, `styles = ["pane.css"]`, and `[[blocks]] id = "game" title = "Min Game"`. No `host` needed for a service-less bundle (DOCS guides_blocks.md:77). `pkg/` adds `host = "host.luau"` (the manifest key is `host`; guides_blocks.md:67 says `service`).
- Opening: scenario lines `palette "New Min Game"` + `key Enter` (palette row is "New *title* block", DOCS reference_manifest.md:359). MEASURED in every test.
- Assertions: `plugins expect "kd=0 ku=0"` **does not see bundle text**: `failed: timed out after 20s` (MEASURED, early 01-open run). What works: write the value into an attribute too (`ui.attr(key, "data-v", text)`) and assert with `expect-node "[data-v='x=36']"` (quote the selector, else `expected expect-node <selector>`). `^=` works too: `expect-node "[data-v^='spin 1e6 ok']"` (MEASURED 05-budget). `boxes SEL` prints each match's box and text (text cut near 60 chars) to stdout: that is how I read values. The layout JSON has no text field (keys: backgroundColor, color, font*, nth, opacity, path, rect, transform, visible; MEASURED `jq '.elements[0]|keys'`).
- Every scenario runs twice, light and dark (`01-open` and `01-open-dark`; MEASURED).
- `wait`/`advance` are virtual time; `expect-node` waits in real time (max 20 s). A **second** block opened in a scenario, and service round trips, need real time: `wait 1000` showed no new mount, `expect-node ".tn-pane.on .stage"` did (MEASURED `measure/second-block.txt`).
- Does the PNG show the CSS? MEASURED `out/01-open/open.png`, `retro.png`: a 320×200 navy `.stage` (relative), a red box `rotate(30deg)`, a green box `scale(1.5)`, a gradient box, four 32×32 sprite frames cropped from the sheet, the canvas, and the yellow `:focus` outline. `retro.png` shows the same through `filter: retro(3px 4 .35) crt(.6 .5 .4)`: dithered 3 px grid, scanlines, curved tube with dark corners, applied to the `el`s and the canvas alike.
- **Inline style is refused**: `ui.attr(key, "style", …)` faults the instance with `unsupported resource attribute: style` (also `src`, `href`); `data-x`, `id`, `title`, `hidden`, `aria-hidden`, `width`, `class` are accepted (MEASURED `./attrs.sh`). The fault is raised when the change is applied, so `pcall(ui.attr, …)` does not catch it (MEASURED: min with a pcall probe faulted). So per-frame positions cannot go through inline `transform`. They work through `ui.canvas` (MEASURED `min/`), or by switching precomputed classes `[INFERENCE]`.

## 2. Keyboard (MEASURED `pkg/tests/02-keys.txt`)

- Both `keydown` and `keyup` arrive. `ev.value` is the DOM key name: `"ArrowLeft"`…`"ArrowDown"`, `" "` for Space, `"w"`, `"a"`, `"Escape"`, `"k"` for `Meta+k` with `primary=true`. `Shift+a` arrives as `value "a"`, `shift=true` (not `"A"`; this may be how the harness builds the chord: UNKNOWN on a real keyboard).
- Nothing was swallowed without a claim: arrows, Space, WASD, Escape and Meta+k all arrived. Space claimed with `ui.shortcut("stage","space","jump")` arrives **twice**: as `keydown " "` and as `ev.ev="shortcut", value="jump"`.
- Tern's own chords: unclaimed `Meta+t` opens a new Tern tab (`out/02-keys` run before the claim). Claimed `ui.shortcut("stage","cmd+t","claimed-cmd-t")`: `keydown "t" pr=true` + `shortcut value=claimed-cmd-t`, and no tab opens. Unclaimed `Meta+Shift+t`: the bundle still gets `kd "t" sh=true pr=true` and `ku`, **and** Tern opens a shell block, then `blur` arrives.
- Repeat: three `keydown d` without a keyup → three `keydown` events, no keyups in between, nothing marks them as repeats. The event type has no repeat field (DOCS types/tern.d.luau:208-262 `PaneEvent`). You can tell a repeat from a first press only by keeping a held-set (my `again=true`). Real OS auto-repeat headless: UNKNOWN (the harness has no auto-repeat; I emulated it with repeated `keydown`).
- Focus: keys go only to a focused node. Both `ui.attr("stage","tabindex","0")` **and** `ui.focus("stage")` in `mount` are needed: without `ui.focus` → no key delivered; without tabindex → no key delivered (MEASURED `./variants.sh` → `nofocus`, `notabindex`: `expect-node "[data-v='kd=1 ku=1']"` timed out). With both, `focus` fires at mount (`#1 focus`). `key Tab` → `blur`, the next `key x` is lost. `click .stage` refocuses it (the next `key y` is counted). DOCS: `ui.focus` acts only "when focus is already inside this instance or nowhere" (types/tern.d.luau:48).

## 3. Pointer (MEASURED `pkg/tests/03-pointer.txt`, stage at 703,40)

- `pointerdown`/`pointermove`/`pointerup`/`wheel` all arrive from `move`/`down`/`up`/`wheel`. `x,y` are relative to the bound node: `down 753 90` → `pointerdown x=50 y=50 cx=753 cy=90`. Also `pointerId=1`, `pointerType=mouse`, `button=primary` on down/up (nil on move), `coalesced` (4 when two moves fell in one frame), `time` = document time in **virtual** ms (1950, 2000, 2050, 2100…).
- `wheel 0 120` → `wheel dx=0 dy=120 x=120 y=120`. `wheel 30 0 lines` → `dx=30` (raw). DOCS: wheel arrives "once as a burst starts and once as it settles" (types/tern.d.luau:31-32), so it is not a per-notch stream.

## 4. Timers

- **No clock in the bundle**: `os=nil tick=nil DateTime=nil task=nil _G=nil getfenv=nil`, `tern=table`, `pcall=function` (MEASURED, 01-open readout; DOCS types/tern.d.luau:17 "No I/O, clock or process APIs exist"). So `os.clock()` timing is impossible. I measured tick counts against virtual time instead.
- Accepted delays (MEASURED, pcall probes): `every(1)`, `every(15)`, `every(15.9)` → `invalid UI timer delay` (an uncaught one faults the instance at mount: first run of 01-open). `every(16)`, `after(0)`, `after(1)` ok. DOCS: `every` "at least 16 ms apart", at most 64 pending (types/tern.d.luau:63-64).
- Counts over `wait` (MEASURED 04-timers, identical in both runs): after `wait 1000` → t16=60, t17=40, t50=19. After another `wait 10000` → +600 / +400 / +188. After `advance 1000` → +60 / +40 / +20. Mean interval under `wait`: every(16) = 16.67 ms, every(17) = 25.0 ms, every(50) ≈ 53.2 ms.
- Per-tick intervals (MEASURED, `measure/tickgrid-1.txt`: 3500 × `advance 1` + `boxes`, parsed by `measure/parse.py`):
  every(16) n=217 mean=16.046 min=16 max=26 · every(17) n=204 mean=17.015 min=17 max=20 · every(50) n=68 mean=50.235 min=50 max=66 (each max is the first interval only).
  With `advance 5` steps: every(16) and every(17) both n=174, mean=min=max=20 · every(50) mean 50.294.
  `[INFERENCE]` A timer runs at the first clock step at or after it is due, and the next due time counts from when it actually ran (it drifts; it does not keep a fixed rate). The 16.67/25/53 means under `wait` fit clock steps of about 8.33 ms (120 Hz). At 60 Hz, `every(17)` would land every 33 ms. Use `every(16)` and step by elapsed frames.
- Headless time is virtual and deterministic: identical counts in light/dark and across reruns. About 11.5 s of virtual time ran in about 0.5 s of wall time (whole 16-run suite ≈ 10 s). `wait MS` moves the clock with frames. `advance MS` moves it while the timeline stays stopped, so timers then stop until `thaw`: with `advance` → `key m` → `wait 100`, the timer-side effect never appeared until I added `thaw` (MEASURED). `motion-at`, `freeze-anims` also exist; `speed` exists only for `record` (DOCS `tern help dev` lines 62-75, 145-152).
- Other per-frame callbacks: none. DOCS types/tern.d.luau:16 "All callbacks are discrete, not animation/scroll callbacks". Native CSS animation, transitions and `ui.motion` run without Lua (DOCS guides_blocks.md:144).
- `ui.send` from a timer raises `UI send requires an event handler` (MEASURED 04-timers). A bundle can reach its service only from inside `event()`.

## 5. Budget

- DOCS: no page states a separate number for UI bundles. Window call budget is 50 ms of Lua time (reference_limits.md:32). A hook over budget "faults that instance, not the window" (guides_blocks.md:212). Headless, "Handler budgets still count real time" (guides_debugging.md:300).
- MEASURED, 50 ms for every bundle hook (busy loop `for i=1,n do acc+=i%7 end`; host-calibrated in the same build: 1e6 = 17.4 ms, 1e7 = 170 ms):
  - event: 2e6 ok, 3e6 ok, 4e6 → `UI event exceeded 50ms` (`measure/budget-5..8.txt`, 05-budget)
  - timer (`ui.after` + 1e7) → `UI timer exceeded 50ms` (`measure/budget-9.txt`)
  - update (1e7) → `UI update exceeded 50ms` (06-update-budget)
  - mount (1e7) → `UI mount exceeded 50ms` (07-mount-budget)
  - module load at startup (600 KiB required) → `runtime error: UI initialization exceeded 50ms` (§7)
- On overrun the instance is faulted: the pane shows the message plus **Reload** and **Disable** buttons. Other panes and the window keep working; the first block stayed live beside a faulted second block (MEASURED 07-mount-budget, shots). Reload (`click ".plugin-ui button.btn.sm"`) remounts from scratch: module state reset, mount reruns, focus returns, timers restart, local key handling works (05-budget, asserted). **However**: after Reload, a `ui.send` → service → model round trip failed in exactly one of the two runs in 4 of 4 invocations (`measure/reload-send.txt`), while the same round trip on a fresh instance (08-save) passed every time. Faults are not a dependable recovery path.

## 6. Images

- Scoped sheet (`[ui.main] styles`) with `url()`: the package is refused at load: `pane.css: pane styles cannot load external resources` (MEASURED; DOCS styles_css.md:186 "Scoped sheets reject all url() values").
- Global sheet (top-level `styles = ["global.css"]`) works: `background-image: url(sprite.png); background-size: 128px 32px; image-rendering: pixelated; background-position: -32px 0` crops one 8×8 frame at 4×. The shot shows four distinct frames, each with its white corner dot (MEASURED `out/01-open/open.png`). Edges are hard: device pixels go `(255,220,0)` → `(255,255,255)` in one step (MEASURED pixel read). The global sheet is not scoped, so prefix selectors with `.plugin-mount[data-plugin="loopspike"]`. DOCS: global `url()` names any plugin file, up to 4096 px a side (guides_chrome.md:468-476). It does not depend on `images` (DOCS; not separately measured).
- `ui.canvas` sub-rectangle: there is no source-rect field. A `{"clip",x,y,w,h,{ {"image",x-offset,…,"sprite"} }}` crops one frame, and `{"transform",{4,0,0,4,e,f},{clip…}}` crops and scales one (MEASURED, visible in the shot). Canvas images are **smoothed** by default (a 4× edge blends over ~8 device px: `(255,222,16)…(255,248,207)`). `image-rendering: pixelated` on the canvas node makes them hard-edged (MEASURED pixel read after adding it).
- Limits (MEASURED `./variants.sh`): 32 images ok. 33 → `ui.main: more than 32 images`. A 270,808-byte PNG → `huge.png: larger than 262144 bytes`. 5 noise PNGs, 1,252,076 bytes in all → `ui.main: images exceed 1048576 bytes`. Text in a `.png` → `bad.png: UI images are PNG`. PNG bytes named `.jpg` are accepted (content is checked, not the name). An 8192×8 PNG is accepted by the manifest; drawing it was not tested (UNKNOWN). DOCS reference_manifest.md:226.

## 7. Modules (MEASURED `./variants.sh` and the 01-open readout)

- 32 modules ok. 33 → `ui.main: more than 32 modules`. Entry+modules over 1 MiB → `ui.main: its entry, modules and messages are over the 1048576-byte UI source limit (comments count)`. 929,473 bytes is accepted by the manifest.
- `require` takes the **file stem only**. `sub/deep.luau` (nested folder) loads as `require("deep")`. `require("sub/deep")`, `"deep.luau"`, `"sub.deep"`, `"plugin"`, `"nonexistent"` → `unknown UI module: …`, which `pcall` can catch. The same stem in two folders is refused: `other/deep.luau: two UI modules named deep`.
- One large module works: `big.luau` (307,290 bytes, 3,552 functions) is required at startup in every test.
- But loading counts against the 50 ms budget, so the limit that matters is load time, not the 1 MiB cap. Required at startup: ~450 KiB ok (`src450req`); ~600 KiB and ~900 KiB → `UI initialization exceeded 50ms` (`src600req`, `src900req`). Staged loading works: 300 KiB at startup plus another 300 KiB required inside `ui.after(100)` passes (`src600lazy`). These times are machine-dependent real time.

## 8. State

- The bundle has no storage of its own: no `os`, no I/O (MEASURED globals; DOCS types/tern.d.luau:17). Its module state is lost on Reload (§5). It must `ui.send` to the service, and only from `event()` (§4).
- Smallest round trip (MEASURED `pkg/tests/08-save.txt`): the bundle's `event` sends `ui.send("stage","save","slot-"..n)` on `s` and `ui.send("stage","load","")` on `l`. The service's `event` calls `tern.kv.set("slot", ev.value)`, and on load sets `state.saved = tern.kv.get("slot"); state.rev += 1`. Its `model` returns `{saved=…, rev=…}`, and the bundle's `update(ui, model)` re-renders. Asserted: `model saved=slot-1 rev=2`, then a **second** block's `init` reads `slot-1` from kv (`.tn-pane.on [data-v='model saved=slot-1 rev=0']`). DOCS alternative: per-pane `save(state)` stored with the pane (guides_blocks.md:44-57). The run's `TERN_PLUGIN_DATA` is private (reference_cli.md:329).
