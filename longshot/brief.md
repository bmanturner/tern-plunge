# Plunge: longshot brief

Settled with the user (Brendan, GitHub `bmanturner`) on 2026-12-24 with `longshot-aim`. A fresh session must be able to work from this file, `progress.md`, `checklist.md` and the folders named here.

## Goal

Build **Plunge**, a 2D game engine for Tern plugins, plus two demo games that use every feature. Tern is a GPU-drawn terminal with a Luau plugin system (`tern`, version 1.0.3 at the time of writing; manual built in: `tern docs`, `tern docs PAGE`, `tern docs search WORD…`, developer tooling in `tern help dev`).

Project root: `~/Code/Personal/tern-plunge` (git, branch `main`, private remote `git@github.com:bmanturner/tern-plunge.git`). Run fire from this folder.

Every decision should improve the game author's experience, the player's experience and an AI agent's experience together (the user's standing rule).

### The 25 features

Essential:
1. Game loop: fixed timestep, separate from drawing, pause, catch-up limit.
2. Scene tree: entities with position, rotation, scale, layer and parent.
3. Sprites: atlases, frame animation, flip, tint.
4. Camera and viewport: scroll, zoom, fit to the pane at a whole-number scale.
5. Input: named actions over keys and pointer, with pressed / held / released.
6. Collision: boxes, circles, tiles, a spatial grid.
7. Assets: a manifest, preloading, caching.
8. Scenes: menu, level, game-over as switchable states with enter and exit.

Expected:
9. Tilemaps: layered grids with collision flags, loaded from Tiled maps. Tiled is not installed and the Kenney packs ship `.tmx`/`.tsx` only, so write your own converter from those to the JSON the engine loads.
10. Audio: sound effects and music with volume control.
11. HUD and menus: built from Tern's native UI elements.
12. Tweens and timers.
13. Particles.
14. Save data.
15. Determinism and replay: seeded RNG, recorded inputs, exact replays.
16. Agent playtesting: game state readable as plain data and drivable by commands, without Tern.
17. Debug tools: hitbox overlay, frame and tick counters, pause and single-step.

Nice to have:
18. Post effects: Tern's CSS filters over the whole game (`retro()`, `crt()`, `ripple()`, `dissolve()`, blur, `color-matrix()`).
19. Animation state machines.
20. Physics: gravity, velocity, friction, simple bodies.
21. Pathfinding: A* on the tile grid, spread over ticks.
22. Lighting: a darkness layer with lights cut through it.
23. 2.5D: perspective planes (no meshes).
24. Gamepad.
25. Hot reload that keeps game state.

Out of scope: multiplayer, a level editor, touch controls, real 3D, custom shaders.

### How fire can tell it is done

A feature is done when all four hold:
- unit tests for it pass under the plain `luau` CLI (`/opt/homebrew/bin/luau`, `luau-analyze` for types);
- a headless Tern scenario (`tern plugin test`) exercises it and takes a screenshot that fire has opened and looked at;
- it has a docs page;
- one of the two demos really uses it.

The goal is reached when all 25 are done, one command runs every test green, both demos are playable from start to end, and the final report lists the planned waits below. Verified on this Mac (arm64) only.

## Decisions and their reasons

1. **Name and ids.** Engine `plunge`, repo and folder `tern-plunge`. Chosen by the user; plugin ids derive from it.
2. **Form.** A Luau library for Tern plugins. A game is a Tern plugin that contains the engine. Reason: plugins already get a canvas, timers, key-down/key-up and pointer events, a host half that can run processes, and storage; a pty program gets none of the input.
3. **Where the simulation runs.** In the plugin's client-side UI bundle, as pure Luau that also runs unchanged under the `luau` CLI. Reasons: lowest input latency, nothing serialized per frame, and tests, replays and agent play need no Tern. Accepted cost: each window showing the pane runs its own copy.
   - Keep the simulation core free of any `ui`/`tern` call, behind a small runner interface, so that where it runs stays an adapter choice.
   - If a bundle limit (see "Open problems") cannot be met, fire may add a second adapter that runs the same core in the host half and report it. Changing the default is the user's call: park it, don't block on it.
4. **Drawing.** `ui.canvas` for the world (sprites, tiles, particles), ordinary elements for HUD and menus, CSS filters on the game root for post effects, lighting as a layer over the canvas. Reason: measured, canvas holds several times more sprites than elements. Budget: design for at most 4,000 canvas sprites and a few hundred elements; keep the demos under 2,000.
5. **Audio and gamepads.** One small Rust helper binary shipped inside the plugin and started by the host half with `tern.process.spawn` (stdin kept open, stdout streamed). It mixes effects and music and reads gamepads. Reason: Tern has no API for either, and the bridge measured under 0.5 ms headless. The helper must exit when its stdin closes, and the host half must kill it in `unmount` and `unload` (children survive block close and plugin reload). Sound plays on the machine that runs the pane. Build and test for this Mac (arm64). For Linux, Windows and Intel write the code paths and a build script only, marked unverified: add no rustup targets and install no cross linkers. The helper opens game controllers only, never keyboards, mice or the microphone.
6. **API style.** Plain scenes and entities with fields, typed Luau (`--!strict`), named actions, fixed steps, a headless runner. Approved from `longshot/approved/api-sketch.luau`. Not an entity-component-system.
7. **Demos.** Two small games: a top-down dungeon room (tilemap, pathfinding enemies, lighting, particles, HUD, save) and a one-level platformer (key-up for variable jump, physics, animation states, camera). Between them they must use all 25 features. Also ship a bench block with on-screen controls and an on-screen tick counter, so frame rate can be read in a real window.
8. **Art and sound.** CC0 packs from Kenney, already downloaded to `assets-src/kenney/` (see `SOURCES.md` there for versions and the fetch method). Reason: consistent quality and no licence duties.
9. **Design sources.** Use Tern's own manual and its SDK examples only. Do **not** read or imitate the other plugin projects on this machine (`~/Code/Personal/tern-*`, `puppet-league-*`, anything under `~/Library/Application Support/Tern/plugins` or `plugin-data`). The user asked for a design that does not lean on them.

## Ground facts (measured in the spikes; details and reproduction in `longshot/spikes/*/FINDINGS.md`)

UI bundle:
- Events: `keydown`, `keyup` (value is the DOM key name, `" "` for Space), pointer and wheel with node-relative coordinates. The node needs `tabindex="0"` and `ui.focus` in `mount`. A repeated `keydown` carries no repeat flag; keep a held-key set.
- No clock (`os` is nil), no storage, no files, no network. `ui.send` to the host half works only inside an event handler; from a timer or `update` it raises.
- Every hook has 50 ms; an overrun kills that bundle instance until Reload. Module loading counts: about 450 KiB at startup works, 600 KiB faults.
- At most 32 modules, 1 MiB of source in total; `require` goes by file stem only. So the engine must be bundled into few modules by a build step.
- Inline `style` is refused (the instance faults). Custom properties can be set (`ui.attr(k, "--x", "12px")`) and used from CSS.
- The bundle's own CSS cannot use `url()`. Canvas images are PNGs declared in `[ui.<name>] images`: at most 32 files, 262,144 bytes each, 1 MiB in total. No source rectangle: draw a frame as a clip plus an offset image. Put `image-rendering: pixelated` on the canvas node.
- `ui.canvas` takes the whole item list each time; at most 4,096 items per call, so split layers across canvas nodes. About 8,192 nodes per bundle.
- Scaling a canvas with CSS `transform` blurs it; scale with a canvas `transform` item. Moving a camera with one class or custom-property change on the canvas node is nearly free.
- The bundle gets no resize event. Fitting the pane is an open problem below.
- `ui.every` accepts 16 ms at the least. Headless it fires at 60 Hz. **In a real window on this 120 Hz display it fires about 40 times a second.**

Host half: real under `tern plugin test`; has `os.clock`, `tern.kv` storage, `tern.process.spawn`. Updates from the host half reach the bundle merged per drawn frame (the latest value always arrives), so anything event-like needs a queue in the model.

Rendering cost in a real window (this Mac): canvas with 2,000 PNG sprites CPU 6.3 / 9.8 ms p50/p95, 4,000 sprites 8.2 / 14.3 ms; the CRT filter adds about 2 ms of GPU. `@keyframes` sprites are the worst option; never use them for sprites.

Testing: `tern plugin test DIR [SCENARIO…] --out DIR` runs each scenario twice (light and dark), headless, on the real Metal path, without touching the user's Tern. Keep `--out` outside the package. `plugins expect` does not see bundle text: mirror values into a `data-…` attribute and assert with `expect-node`. `perf` works only through a control socket (`tern serve`), not in scenarios. `longshot/spikes/loop/min` is the smallest working plugin with a test.

## Open problems fire must solve early (technical, fire's to decide)

1. **Clock and cadence.** The simulation must advance by real time, not by counting callbacks, or games run at 2/3 speed in a real window. Leads: a heartbeat from the host half (`cx:render()` with a timestamp; `update` runs once per drawn frame), the helper process as a clock, pointer events' `time`. Condition: a unit test shows equal simulated time at 40, 60 and 120 callbacks a second, and a live check (below) reports the real callback and draw rate.
2. **Bundle to host half outside an event.** Sounds and saves triggered from a simulation step need a path that does not wait for the next key press. Condition: a sound triggered in a step reaches the helper within two frames, measured headless. If no clean path exists, use the best one, document its delay, and draft a request (see "Requests for Stencil").
3. **Fitting the pane** at a whole-number scale without a resize event, crisp at 1x and 2x.
4. **Packaging:** the build step that turns the engine plus a game into a plugin within the module, size and load-time limits.

## What fire may do alone

- Anything inside `~/Code/Personal/tern-plunge`: create, edit, delete, commit.
- Commit after every cycle and `git push origin main`. Use omp's `commit` namespace. The repository stays private.
- Network: Tern and library docs, crates.io for the helper's dependencies, more CC0 Kenney packs (method in `assets-src/kenney/SOURCES.md`; keep each `License.txt`). Nothing else.
- Run headless Tern freely: `tern plugin test`, `tern shot`, `tern serve` on its own control socket.
- Play sound through the speakers quietly at any hour (helper gain at most 0.2, a few seconds at a time). Automated tests render to a file and check the samples; they stay silent, since `tern plugin test` runs every scenario twice.
- Hold off idle sleep with `caffeinate -i` while working (the Mac is a laptop on power; the display may still sleep).
- Write project tooling in Luau, Rust or Python's standard library, inside the project.
- Decide everything technical that this brief leaves open and that can be changed later.

### Limits

- Spend nothing. Create no accounts. Never sign in to anything; never answer a Tern onboarding, tool-install, keychain or permission prompt.
- If a macOS system dialog appears because of something you started (for example the helper asking for input access): kill that process, leave the dialog alone, notify the user and park that piece.
- Install nothing outside the project folder: no brew, no global pip or npm, no rustup components or targets. `tern plugin install` is off limits too; read Tern's SDK examples with `tern docs examples/…`.
- Never force-push or rewrite pushed history. If something must leave history, park it.
- Publish nothing, make nothing public, message nobody, file no issues or requests anywhere.
- Delete nothing outside the project folder. Never write under `~/Library/Application Support/Tern` except through the linking procedure below.
- Do not start a real Tern window with its own config folder or daemon (`TERN_CONFIG_DIR`, sandboxed `HOME`): it signs in to the user's account and installs tools into system folders. Headless `tern serve` with a sandboxed `HOME` is fine.
- Never touch the user's remote host or its sessions ("Foglet Home", `neo-foglet-home`), never run `session new`, never switch sessions, never send keys or text while a pane that is not yours has focus, never `tern restart`.
- Nothing runs on the home server.

### Real-window checks in the user's live Tern (allowed, with care)

The user chose to allow linking a dev plugin into their running Tern, knowing it can touch their sessions. It reloads all their plugins once per link and once per unlink and opens a window on their screen.

- The model is the 10-step procedure in `longshot/spikes/perf/FINDINGS.md`, section "Real window, live daemon", with `live_state_check.py` beside it. It ran clean once with the user present. Before the first live session, write your own version of it as a script in the project. Keep every gate and the order of steps; adapt only what is specific to the spike: the paths (the spike's `/tmp/tern-engine-spike` is gone after a reboot), the plugin id (`plunge-dev`, the only id you may link), the tab label and directory the state check expects, the block's palette title, and the measuring step (your own bench block and counters).
- Link a frozen build copy of the plugin, never the working tree: a linked package reloads on every file change.
- Do not hardcode the user's app pid. Record it at the start of each session with `pgrep -xf /Applications/Tern.app/Contents/MacOS/tern` and check at the end that the same pid is alive.
- The before/after gate compares sessions, tabs and pane ids from `tern ls`, not titles or sizes (other agents work in the user's sessions and titles change). It fails only if a session, tab or pane you created is still there. On failure: notify the user and list it under "Needs the user".
- Continue past the first `state` only when the shown, focused tab is your own local tab. On any prompt line in the window's log, or anything unexpected, send only `quit`, then unlink, and park the check.
- After closing your own tab the user's remote session becomes the shown one: send nothing but `quit` after that.
- When: only while the screen is unlocked and the user has not touched keyboard or mouse for 5 minutes. Idle seconds: `ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF/1000000000; exit}'`. Locked if `ioreg -n Root -d1 -a | grep -c CGSSessionScreenIsLocked` prints 1. If the display is asleep, check idle time first, then wake it with `caffeinate -u -t 5` (do not recheck idle time after that, since waking may reset it) and check the lock again; never try to unlock. Otherwise postpone; a postponed check does not count. If no chance comes, the real-window numbers become a planned wait.
- During a session, check idle time before every command that sends input to the window. If it has dropped under 60 seconds (the user is back) or the screen has locked, send only `quit`, unlink, and count the session.
- At most 20 live sessions in the whole run. Spend them on open problem 1 first, then one at the end of each tier, then the final numbers. Batch what you need into each one.
- Always finish unlinked. The final report gives the user the exact `tern plugin link …` command to play the demos themselves.

## Late doors (all stay with the user)

- Making the repository public, choosing a licence, publishing or sharing the plugin.
- Sending anything to Stencil. **Requests for Stencil:** write each as a file under `docs/requests/` (what is missing, the measured evidence, the proposed API): audio, gamepads, and whatever the open problems show (a clock or per-frame callback in UI bundles, `ui.send` outside event handlers, a resize event).

## Access

| What | Where it lives | Check |
| --- | --- | --- |
| Push to the private repo | the user's SSH key, used by git | `git -C ~/Code/Personal/tern-plunge ls-remote origin` exits 0 |
| GitHub CLI as `bmanturner` (not needed for the work; only if the remote must be inspected) | macOS keyring; the token refreshes itself, the refresh token lasts until 2027-06 | `gh auth status`, and only when needed, not at the start |
| Rust toolchain | `~/.cargo/bin` (cargo 1.100.1; targets `aarch64-apple-darwin`, `x86_64-apple-darwin`) | `cargo --version` |

No other credentials are needed, and none are created during the run.

## Approved work and how far it extends

- `longshot/approved/api-sketch.luau`: the API's feel. Names may be refined; every other feature's API follows the same style.
- `longshot/approved/mock/` (`shots/*.png`, the plugin that drew them): the demos' look. Approved: Kenney "Tiny Dungeon" and "Pixel Platformer", 320×180 virtual pixels at a whole-number scale, HUD as small dark pills in the corners. The two `-crt` shots are stored at half size. `shots.sh` there needs Pillow for its cropping step, which is not installed; `tern plugin test pkg` works without it.
- **CRT filter on by default** in both demos, at the strength shown in `platformer-crt.png` (`filter: retro(4px 12 .3) crt(.25 .3 .3)`, the grid equal to one art pixel), with a switch in each demo's settings menu.
- Fire may add CC0 Kenney art and sounds in the same style. For anything else of taste that the user has not seen (menus, music choice, lighting mood, the 2.5D showcase), make the version closest to what was approved and list it in `progress.md` for review. Nothing waits for that.

## The run

- This Mac, omp in a Tern pane, default approval mode (no prompts). If the session ends, the user restarts it with `/longshot-fire` in the project folder; resume from `progress.md`.
- To reach the user about a parked item: `osascript -e 'display notification "<one line>" with title "Plunge longshot" sound name "Glass"'` (the user confirmed seeing it), and write the item under "Needs the user" in `progress.md`. Then carry on.
- `progress.md` does not exist yet; create it in `longshot/`. `checklist.md` is there with aim's lessons.
- Record `tern --version` at the start of every cycle. Tern may update itself during the run; if the version changes, rerun the tests and recheck the ground facts you rely on before going on.
- The spike scripts under `longshot/spikes/` still point at `/tmp/tern-engine-spike` and `/tmp/tern-docs`, which do not survive a reboot. Treat them as reference; use `tern docs` for the manual.
- The first commit (`a8e10b6`) is pushed. `.gitignore` excludes the pack zips and a Unity sample; commit everything else you write.
- `longshot/spikes/perf/FINDINGS.md` names the user's remote host and a tab title in its incident record. That is accepted in this private repository; leave it, and keep such details out of new files.

## Planned waits (nothing blocks on them; list them in the final report)

- A physical gamepad: test with a fake event source; the hardware check is the user's.
- How the audio sounds, and how the demos feel to play.
- Linux, Windows and Intel builds of the helper; other platforms in general.
- Sending the requests to Stencil; going public.
