# Bridge spike: native helper process for audio and gamepad (Tern 1.0.3, macOS arm64)

Tags: MEASURED = I ran it; the command and raw number follow. DOCS = manual page:line (`/tmp/tern-docs`).
UNKNOWN = not established; what I tried follows. [INFERENCE] marks reasoning that goes beyond the source.

## Smallest working example (rerun it)

Files (all under `/tmp/tern-engine-spike/bridge/`):
- `pkg/plugin.toml`: `service = "host.luau"`, `[ui.main] entry = "ui.luau"`, one `[[blocks]] id="bridge" title="Bridge"`.
- `pkg/host.luau`: block `bridge`. `init` starts the long-lived `perl bin/echo.pl OUT/` with `tern.process.spawn` (stdin stays open; the `stdout` line callback sets `state.echo` and calls `cx:render()`). `event` handles `ping` (`child:write(seq.."\n")`), `tick` (spawns `bin/tick.pl HZ SECS`), `play` (spawns `afplay -v 0.05 …Tink.aiff` once) and `sleeper` (a lifecycle probe). `model` returns plain data plus the host's own leg timings (`os.clock`). `tern.on("unload")` kills the children.
- `pkg/ui.luau`: bundle with buttons; `update` sees each echo; the loop goes on via `ui.focus` → `focus` event → `ui.send` (see 1b).
- `pkg/bin/echo.pl`: echoes numeric lines and logs every stdin line with a wall-clock timestamp (`Time::HiRes`) to `out/echo-<pid>.log`.
- `pkg/bin/tick.pl HZ SECS`: emits `T <n> <wall>` at HZ on its own (the gamepad stand-in).
- `scen/*.txt`: scenarios. `rtt_stats.sh`: RTT statistics from an echo log.

Commands (cwd `/tmp/tern-engine-spike/bridge`):
```sh
tern shot scen/rtt_focus.txt --theme light --out out/shots && ./rtt_stats.sh out/echo-*.log   # 200 round trips
tern shot scen/burst.txt     --theme light --out out/shots   # 180 renders in a burst → bundle update count
tern shot scen/soak_tick.txt --theme light --out out/shots   # 60 Hz while the loop is awake (fails at expect after ~0.3 s, by design; data is in out/echo-*.log)
tern shot scen/play.txt      --theme light --out out/shots   # ONE afplay (audible, very quiet)
tern shot scen/lifecycle.txt --theme light --out out/shots; cat out/after_close.txt
tern shot scen/send_in_update.txt --theme light --out out/shots   # shows the ui.send-in-update error
tern plugin test pkg --out out/shots                          # pkg/tests/a_probe.txt
```
I used `tern shot SCEN --theme light` with `plugins load /tmp/tern-engine-spike/bridge/pkg` as the first line, not `tern plugin test`, because
`tern plugin test` runs every scenario twice (light and dark: MEASURED, `tern plugin test pkg pkg/tests/a_probe.txt` printed both `a_probe` and
`a_probe-dark`). Run twice, the play scenario would play the sound twice. Results are read from the PNG shots: the layout JSON holds boxes, not text (MEASURED: no `text` fields in `probe.layout.json`).

## 1. Round-trip latency and the 60 Hz one-way leg

**1a. The bundle has no clock.** MEASURED: in `ui.luau`, `type(os)` is `nil`, so `os.clock` does not exist (status line `bundle: os=nil os.clock=nil`).
DOCS: `tern plugin types` → `tern.d.luau:17` says "No I/O, clock or process APIs exist" for the UI VM. The only time in the bundle is `ev.time` on
pointer events (document time, virtual in headless: a click showed `time=1950`). So the bundle cannot time itself. I timed instead with
(1) the echo child's wall clock (perl `Time::HiRes`) and (2) the host's `os.clock`. The host's clock runs in wall time: MEASURED, its span of
21.6 ms over 133 trips against 22.1 ms in the child's log.

**1b. `ui.send` works only inside an event handler.** MEASURED (`scen/send_in_update.txt`): calling `ui.send` from `update` raises
`runtime error: UI send requires an event handler`. DOCS: `tern.d.luau` `send`: "Route a user event to the pane's service. Rendering must not
feed its own model updates". `ui.after(0, fn)` scheduled from `update` never ran in headless, and raised no error (headless timers follow virtual time).
Workaround that works: `update` calls `ui.focus` on one of two buttons in turn; the native `focus` event then runs `event`, which may call `ui.send`.
A real game would send from real input events (keydown, pointer) anyway.

**1c. Full loop, 200 round trips** (bundle `ui.send` → service `event` → `child:write` → echo child → stdout line callback → `cx:render()` → bundle `update` → next send).
MEASURED with `tern shot scen/rtt_focus.txt --theme light --out out/shots; ./rtt_stats.sh out/echo-*.log`, as the time between consecutive pings reaching the child:

| run | n | mean ms | p50 | p95 | max |
|---|---|---|---|---|---|
| run1 | 199 | 0.136 | 0.142 | 0.188 | 0.236 |
| run2 | 199 | 0.145 | 0.149 | 0.204 | 0.336 |
| run3 | 199 | 0.143 | 0.143 | 0.204 | 0.313 |
| all 3 | 597 | **0.142** | 0.145 | **0.199** | **0.336** |

Host-side split for run3 (host `os.clock`, shown in the shot): `leg_child` (write → child's stdout callback) n=200 mean 0.030, p95 0.075, max 0.103 ms;
`leg_ui` (render → bundle update → focus → `ui.send` → host `event`) n=199 mean 0.113, p95 0.156, max 0.290 ms.

**Caveat:** headless runs the host worker and the bundle VM in one process with no window and no daemon socket. They also step frames
virtually ("time stands still while a command waits", DOCS `scripts_index.md:56-61`). These numbers are the cost of the plumbing (Lua, pipes,
diff), a lower bound, and not the latency of a real window attached to the daemon. UNKNOWN: real-window latency. Measuring it needs the live
app or a daemon, which the contract forbids. `tern serve` is the same headless engine (tried; see 1e).

**1d. Do 60 Hz updates all reach the bundle, or are they coalesced?**
- Coalescing exists. MEASURED (`scen/burst.txt`): the child printed 180 lines at once, and the host ran 180 stdout callbacks with 180 `cx:render()`
  (`host ticks=180`, callback gaps mean 0.017 ms). The bundle got **19** `update`s (`tick updates=19 lastTick=180 skipped=161`). Later models
  replace earlier ones and the latest value always arrives. DOCS mechanism: `protocol_operations.md:5-14`: at most 2 unacknowledged frames
  ("credits"), the window acks once per drawn frame, pending ops collapse, and "A fast window sees every frame; a slow one … sees fewer, larger frames".
- At a real 60 Hz pace, while the headless loop is awake: MEASURED (`scen/soak_tick.txt`, `out/logs_soak/`). Ticks 1–17 each reached the bundle
  as their own update (no gaps, an `S n` report for every `T n`). Child → host callback: 0.023–0.211 ms. Host → bundle `update` (plus the report
  leg back to the child): 0.133–0.480 ms.
- Host receive cadence over the full 3 s: MEASURED (`scen/pty_tick.txt`, `out/logs_pty_tick/`). All 180 ticks reached the host callback in real time.
  Interval between arrivals: mean 16.667, p50 16.641, p95 19.58, max 23.5 ms. Child → host latency: mean 0.199, p95 0.243, max 5.57 ms.
  In that run focus had moved to the other pane, so the bundle's per-tick reports did not run. Bundle-side counts for a full 3 s at 60 Hz: UNKNOWN.
- **Headless artifact (MEASURED):** about 0.3 s after the last scenario input, a headless Tern stops running plugin callbacks. The child's pipe
  does not wake it. This happened in `soak_tick`, with `expect-node`, `plugins expect` and `tern serve` + `tern ctl` + `sleep 4` (14 ticks).
  The cut came at 0.29–0.30 s every time, even with a busy ping loop. `record` (with a dummy ffmpeg) did not pace it in real time either.
  [INFERENCE] This is the harness's virtual clock, not a throttle a daemon applies.
- [INFERENCE] With the credit scheme, a 60 Hz producer and a 60 Hz display give about one update per drawn frame, merged when a frame is late.
  Gamepad edges (press then release inside one frame) are lost if the model holds only the current state. The model must carry a queue or sequence
  of input events, or the game logic must run in the host half and consume input there.

**1e. Things that did not work, for the record:** `ui.send` in `update` (error above); `ui.after(0)` (never fired headless); `record start … fps 60`
(needs ffmpeg; with a dummy one, 4 s of app time took 1.0 s real time); `tern serve --control ./ctl.sock` plus `tern ctl click` plus a real `sleep 4`
(only 14 ticks were processed).

## 2. Is the service real during `tern plugin test`? Does `tern.process.spawn` work headless?

- MEASURED yes to both. `tern plugin test pkg pkg/tests/a_probe.txt --out out/shots` → the shot shows `host: … echo_pid=22944` and `out/echo.log`
  was created: `init` ran in the host half and spawned perl. `tern.runtime.os` = `macos`. Same under `tern shot` with `plugins load`.
- MEASURED: `tern.plugin.dir` = `/tmp/tern-engine-spike/bridge/pkg` (the package in place, not a copy), and `tern.process.run({"bin/tick.pl",…})`
  (relative, run directly through its shebang and exec bit) exited 0 with output `T…`.
- MEASURED: the bundle's model reaches `update`, and bundle → service events work (`ui.send` from `event`).
- DOCS: plugin test "runs scenarios … without a window, a daemon or your installed plugins"; `TERN_PLUGIN_DATA` is the run's own (`reference_cli.md:313-323`).
  Host halves read virtual time headless (`guides_debugging.md:296-305`). MEASURED: `tern.now()` span 0 across the 200-trip run, 1008 after `wait 1000`.

## 3. One-shot audio trigger

MEASURED once (`tern shot scen/play.txt --theme light --out out/shots`; I could not hear it, because the run is headless and the user is at the machine):
- Host: `tern.process.spawn({"afplay","-v","0.05","/System/Library/Sounds/Tink.aiff"})` returned pid 26387 in **0.453 ms** (host `os.clock`).
- Child wall clock: `PLAYEV` (host had the event) 1798123467.378543 → `PLAYED 26387` (spawn returned) 1798123467.378981 = **0.438 ms**.
- Bundle click → host event: no clock in the bundle. From 1c, bundle → host is about half of `leg_ui` (≈0.06 ms) headless.
  So event → process started ≈ **0.5 ms headless**. Real window: UNKNOWN; it adds the window → daemon socket hop [INFERENCE: local IPC, sub-ms to a few ms].
- Not measured: afplay's own start-up to audible output (exec + CoreAudio set-up), because I was allowed only one play. A long-lived helper avoids it:
  a trigger is then one `child:write` (≈0.03 ms to the child, `leg_child`) plus the helper's audio buffer latency.
- `play_exit=nil` in the shot: the shot came before Tink finished. The spawn did not block the worker.

## 4. Lifecycle, limits, approval, where it runs

- **Plugin reload:** DOCS `concepts_lifecycle.md:120-121`, `guides_io.md:262-275`. Children run on. Their callbacks go with the old VM, and their
  stdin is closed after what was queued. An end after that reaches the new VM as a `process_exit` event (last 64 KiB of each stream). "A child that
  ends at the end of its input stops by itself then; any other keeps running beside the copy your reloaded plugin starts." Kill children in
  `tern.on("unload")` (`guides_io.md:164-166, 221-230`). Running blocks are restarted by `init(cx,args,saved)` (`concepts_lifecycle.md:114`).
- **Block close:** DOCS `guides_blocks.md:46`: `unmount(state, cx)` runs "When the block closes, exits, or moves to a reloaded package". Nothing says
  children die with the block (`guides_blocks.md:462-466`: "A block has no 'closed' handler, so background work must notice the block is gone on its own").
  MEASURED (`scen/lifecycle.txt`, with no `unmount` defined): after `close` of the block, both the echo child (stdin open) and a `perl -e 'sleep 20'`
  child were still running (`out/after_close.txt`: `28754 perl bin/echo.pl …`, `28759 perl -e sleep 20 bridgespike-sleeper`). So kill in `unmount`.
- **Headless Tern exit:** MEASURED. After the `tern shot` process ended, the echo child (which exits on stdin EOF) was gone, and the sleeper
  (which ignores EOF) was still running as an orphan (`pgrep` after exit showed 28759). My `unload` handler kills every child, so [INFERENCE]
  `unload` did not run at process exit. MEASURED after ~25 headless runs: 0 `echo.pl` left over, because every one exited on EOF.
- **Window close:** DOCS `concepts_architecture.md:38-40`: "when a window quits, its panes keep running" (the host half lives in the daemon).
  So host-half children are untouched. Exception: a window that runs its panes without a daemon hosts the host half in its own process
  (`concepts_architecture.md:55, 78-81`). What happens to children then: UNKNOWN [INFERENCE: like the headless exit above, so EOF-exiting helpers die and others orphan].
- **Daemon restart** (quit, crash or reboot): DOCS `concepts_lifecycle.md:139-152` covers panes and blocks only (blocks restart from `save`, other
  programs are "not run again"). Children are not mentioned: UNKNOWN. **Upgrade in place (Unix):** children run on and the new daemon takes them
  over. `unload` does not run (`concepts_lifecycle.md:154-166`; `guides_io.md:153-156, 266-268`).
  **Design rule from this:** the helper must exit on stdin EOF. That covers reload, plugin off, upgrade and daemon death. The plugin then starts a fresh one.
- **How many children:** DOCS `reference_limits.md:117-119`: "Timers, processes, requests in flight … have no count or size caps of their own;
  the VM's memory limit and the call budget bound them". Other limits: 16 MiB of unread output per child (backpressure), 64 `process_exit` ends
  kept per plugin (`reference_limits.md:100-110`).
- **Approval or capability:** none. DOCS `concepts_security.md:12-15, 23`: "no list of permissions … and no prompt before a plugin does
  something". Host `tern.process.spawn` "start[s] any program with any arguments" (`concepts_security.md:51`). Capabilities (`ui.cap`) gate only
  the bundle's native data (`guides_blocks.md:191-197`). The bundle itself "cannot run programs" (`guides_blocks.md:190`).
- **Where it runs, so where the sound plays:** DOCS `concepts_architecture.md:47-53, 83-88`. Host half: in the session daemon of the machine that
  runs the panes. For a remote host, on the remote machine (its plugins folder, its user). The iOS client does not run host entries. The web tab
  runs no Lua. So a host-half helper plays sound and reads gamepads **on the pane's host machine**: the remote server, or the Mac when an iPhone
  or web tab is viewing. It never plays on the viewer's phone or laptop.
  Alternative: a **window half** may also `tern.process.spawn`, on the machine showing the window, but not on iOS (`guides_io.md:126-131, 164-170`;
  `concepts_security.md:51`). That puts sound with the viewer on desktop. It runs on the UI thread with a 50 ms budget, and pane bundles talk to
  the service, not the window half; window mounts do talk to the window half (`guides_blocks.md:216-224`).

## 5. Packaging a native binary

- DOCS `guides_distribution.md:31-39`: install copies everything in the source except `.git`. The loader reads only manifest, entries, required
  modules and styles, "and whatever handlers read with `tern.fs`; the rest only takes space". So a `bin/` folder ships as-is.
  Run-time writes go in `tern.plugin.data`, never the package (`guides_distribution.md:43-45`).
- Path at run time: `tern.plugin.dir` (`reference_api-shared.md:403`; MEASURED value above). `opts.cwd` defaults to the plugin directory
  (`guides_io.md:121`, `reference_api-shared.md:482`). MEASURED: argv `{"bin/tick.pl", …}` and `{"perl","bin/echo.pl",…}` start from the package dir.
- Per-platform choice: `tern.runtime` has only `os` (`macos|linux|windows|ios`) and `jit`. There is no arch field (`tern.d.luau:318-323`;
  `concepts_support-matrix.md:22`). Pick `bin/<os>-<arch>/helper` by `tern.runtime.os` plus `uname -m` through `tern.process.run`, or ship a
  macOS universal binary [INFERENCE].
- Whether the exec bit survives `tern plugin install` (copy and git clone): UNKNOWN. Installing is forbidden here. Git keeps the mode
  [INFERENCE]; to be safe, run it through `chmod` once or start it via an interpreter.
- Size limits: none for the package as a whole. Listed caps: `plugin.toml` 64 KiB, total `styles` 256 KiB, `[ui.<name>]` source 1 MiB,
  `images` 32×256 KiB / 1 MiB, 64 plugins per host (`reference_limits.md:8-24`; `reference_manifest.md:225`). The docs warn that large trees cost
  file watches and polling on Linux and iOS (`guides_distribution.md:36-41`; poll caps of 10,000 entries and 8 levels, `reference_limits.md:121-128`).
  A remote host needs the package (and its binary) installed on that machine (`guides_distribution.md:246-250`).

## 6. Routes that need no helper

- **System notification sound:** window half only. `cx:notify({title, sound=…})` posts only while Tern is *not* the active app, and returns false
  (toast instead) when Tern is active (`reference_api-window.md:1204, 1243, 1278-1282`). Host halves have no `notify`. It is useless for game effects
  (system sound, only in the background).
- **`media` node:** a view-tree node (`tern.ui.node("media",{path=…})`) that shows audio in Tern's player with scrub, play, speed, loop and volume
  (`elements_data.md:1621-1631, 1671`). Nothing documents autoplay or play from code: "Events: none in this version" (`:1682`), no play prop (grep for "autoplay" finds nothing).
  Audio needs ABKit installed (`guide_files.md:157-158`). Not a route for triggered effects.
- **`web` node (WebAudio / Gamepad API in a page):** `tern.ui.node("web",{url=…})` is a **view-tree node**, so a `view` block can hold it
  (`elements_data.md:1713-1772`; idle `:1726`, events `:1767`). Caveats: "Thirty seconds after it loaded, or after it last had the keyboard, an unfocused page goes idle: Tern
  keeps a still of it … and shuts the page's browser engine down". "A focused page never goes idle". The page takes keys only after a click,
  and Esc hands the keyboard back. Storage is private and never written to disk. "Events: none in this version. What the user does in the page
  stays in the page." The URL must be absolute http(s) or file. A **UI bundle cannot put a URL in a web leaf.** `ui.embed(key, "web", token)`
  with the `web.embed` capability shows an *existing* view that the user picks, or that the plugin's window half grants with
  `cx.cap:embed(kind, recipientPane, token, sourcePane)`. It works only in panes, not window mounts. Private HTTP(S) web leaves work on macOS and
  Linux only (`guides_blocks.md:245-247, 274-281`). [INFERENCE] Whether WebAudio autoplay and the Gamepad API work in that engine is undocumented:
  UNKNOWN. A whole game in a web page would bypass Tern's UI model entirely.
- **Live audio (TSP `live-audio`):** for a terminal program that speaks the Surface Protocol to a viewer Tern on *another* machine. It is a
  WebRTC call (Opus mic and speaker) that the viewer's Tern hosts (`protocol_live-audio.md:1-80`). "A Tern on the machine your program runs on
  is never listed". A voice-call channel, not an effects mixer; not a fit [INFERENCE].
- **Gamepad:** nothing in the docs (grep for gamepad, joystick and controller in all pages: no API). Bundle input is keyboard, pointer and
  touch only (`guides_blocks.md:91-107`).

## Verdict

- **(a) Sound effects under ~30 ms trigger latency: viable.** Headless, the whole bundle → service → child → back loop costs 0.14 ms mean,
  0.20 ms p95, 0.34 ms max (597 trips). Service → child write is 0.03 ms, and an `afplay` spawn returns in 0.45 ms. That leaves about 29 ms for
  the real window → daemon hop and the helper's audio buffer. Spawning needs no approval. Use a long-lived helper that preloads samples and
  exits on stdin EOF, not `afplay` per sound (afplay start-up is unmeasured). Two limits are not latency: the sound plays on the **pane's host
  machine** (remote host or the Mac behind an iPhone), and real-window latency is UNKNOWN (not measurable under the headless-only contract).
- **(b) Gamepad input at 60 Hz: viable with one design constraint.** All 180 lines at 60 Hz reached the host callbacks in real time (interval
  mean 16.67 ms, p95 19.6 ms; child → host 0.2 ms mean). Each tick reached the bundle as its own update while the loop was awake. But model
  delivery to the bundle is credit-based and coalesces (a burst of 180 renders became 19 bundle updates, the latest kept). Input must therefore
  be sent as a queued sequence of events in the model, or consumed by game logic in the host half, never as "current state only". The gamepad
  read is on the host machine too, so a controller plugged into a remote viewer's machine is not seen.
