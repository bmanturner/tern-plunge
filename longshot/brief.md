# Plunge for tinkerers: longshot brief

Settled with the user (Brendan Turner, GitHub `bmanturner`) on 2026-12-24 with `longshot-aim`, after the first job (the engine, 25 features, two demos) was finished and verified. That job's brief is at `git show 26a7331:longshot/brief.md`; its lessons are in `checklist.md`. A fresh session must be able to work from this file, `progress.md`, `checklist.md` and the files named here.

## Goal

Make Plunge easy for first-time users: developers who use Tern and want to play with or make a small game in idle minutes, often with their AI agent (`PRODUCT.md`). Success, in the user's words: a newcomer has their own little game running and changed within about ten minutes, and keeps tinkering. Free and open source (MIT). Community sharing of games is for later, not this run.

Every decision should improve the game author's, the player's and an AI agent's experience together (the user's standing rule). Anything the launcher does, the CLI does too.

### What to build (all approved by the user)

1. **Launcher block** "Plunge" in Tern's command palette: play the demos and gallery, make a new game from a starter, edit your games, learn (the tutorial), copy a starter prompt for your agent. Look and layout: the approved launcher mock (below).
2. **`plunge` CLI**, commands exactly as approved:
   ```
   plunge new NAME [--starter blank|topdown|platformer|tiny]   make a game in ./NAME
   plunge play [DIR]     build, link into Tern, rebuild on save (hot reload)
   plunge stop [DIR]     unlink it
   plunge test [DIR]     Luau tests + headless Tern scenarios
   plunge list           your games and their state
   plunge setup          link the launcher; check Tern, luau, cargo
   plunge doctor         say what's missing and how to fix it
   ```
   Flags and output details are fire's, including machine-readable output for agents (for example `--json`). The seven names stay as approved. So that the CLI can do everything the launcher does, fire may add commands for the launcher's other actions (for example `plunge prompt` for the agent prompt, `plunge config` for the games folder, `plunge play --demo dungeon`), and lists each addition in `progress.md` for the user's review (the user's choice).
3. **Starters:** blank, top-down, platformer, tiny. Each runs as made, has a test, and is small enough to read in one sitting.
4. **"Tiny" preset:** 160×90 virtual pixels (half of 320×180, so it fills panes the same way), one fixed 16-color palette, the limits are defaults the author can change, never enforced.
5. **First-game tutorial** (`docs/`) that ends with the reader's own changed game running, plus the **agent prompt** the launcher copies.
6. **Silent without the helper:** a game runs, silently, when the Rust helper is missing; `plunge` builds the helper only when `cargo` is on PATH. No binaries go into git.
7. **Pause on focus loss** by default in every game (a setting turns it off).
8. **Docs for tinkerers:** `README.md` rewritten for the audience in `PRODUCT.md` (voice: playful but brief); the 25 reference pages stay; a CLI reference page.
9. **`LICENSE`:** MIT, copyright 2026 Brendan Turner. Spell it "License" (American spelling) everywhere.

### How fire can tell it is done

1. **CLI:** every command works and has unit tests; `plunge --help` lists them.
2. **Fresh clone:** clone the repo into a temp folder and run, inside the **sandbox** (defined under Limits): `plunge doctor`, `plunge setup`, `plunge new` with each starter, `plunge test` on each (green), `plunge play` (the game builds and shows as linked in the sandbox's `tern plugin list --json`), an edit while `play` runs (rebuilt), `plunge stop`. Once with `cargo` hidden from PATH (games silent, nothing fails) and once with it.
3. **Launcher, headless:** `tern plugin test` scenarios reach every state in the approved mock (and the states fire adds). A headless run loads only the package under test plus what a scenario loads with `plugins load DIR`, and has no daemon, so for the flows that open another plugin the headless proof is: the launcher sends the right request (block kind, `how`, path; mirror it into a `data-…` attribute) and, through the CLI in the sandbox, the game is created, built and linked; where `plugins load` can load the built game into the same run, also prove the game opens. Flows: Enter on a demo; N → starter → name; E on an own game; a build error shown as in the mock, and cleared when a fixed build lands; the agent-prompt copy request (never a real copy, see Limits); Esc. Fire opens every shot.
4. **Launcher, real window:** at least one live session (rules below) runs Enter on a demo (the pane becomes the game, closing it brings the launcher back) and New game → the game opens with `main.luau` beside it → an edit is saved → the game reloads keeping its state, in the user's Tern. If no live window has come by the time everything else is done, keep checking for one for 24 more hours, then report criterion 4 as a planned wait.
5. **Newcomer test:** a fresh subagent given only the repo (README first, no other context) and the sandbox goes from clone to its own changed, running game; "running" means `plunge play` linked it in the sandbox and a headless screenshot scenario of the changed game passes. A stumble is a failed command, a step the docs don't give, or a guess the subagent had to make, that the repo can fix (Tern's own behavior gets a documented workaround). Fix every stumble and run a new subagent; stop after a run with no stumble or after 4 rounds, and report what remains. Separately, a fresh subagent given only the agent prompt (from `plunge prompt` or its source file) and a new game folder builds a small game that passes `plunge test`.
6. **Launcher finish review:** disposition `ship` (process below). If the one unattended fix round still ends in another verdict, the open findings go under "Needs the user" with a recommendation, and the run carries on.
7. **One command:** `python3 tools/test.py` ALL PASSED, with steps added for the CLI, starters and launcher.
8. The final report lists the planned waits below. Verified on this Mac (arm64) only.

## Decisions and their reasons

From the first job (still binding; details in `git show 26a7331:longshot/brief.md` and `docs/design/architecture.md`):

1. **Names.** Engine `plunge`, repo `tern-plunge`.
2. **Form.** A game is a Tern plugin that contains the engine; the simulation is pure Luau in the UI bundle and also runs under the plain `luau` CLI. Typed Luau, plain scenes and entities (`longshot/approved/api-sketch.luau`).
3. **Drawing, audio, art.** Canvas for the world, elements for HUD and menus, CSS filters for post effects; a Rust helper for sound and gamepads (controllers only, never keyboards, mice or microphone); CC0 Kenney packs in `assets-src/kenney/` (method in `SOURCES.md`).
4. **Design sources.** Tern's own manual and SDK examples only. Do not read or imitate the other plugin projects on this machine (`~/Code/Personal/tern-*` other than this one, `puppet-league-*`, anything under `~/Library/Application Support/Tern/plugins` or `plugin-data`).

New, settled with the user in this session:

5. **Audience and voice:** `PRODUCT.md` (confirmed by the user). Voice: playful but brief, never cute at the cost of clarity.
6. **Launcher behaviour:** the first screen shows everything at once, equally weighted (play, yours, learn). Picking a game turns the launcher pane into the game; for New and Edit the code opens in a pane beside it. It must not feel like a settings dialog or a file picker, and nothing slow (intro, animation) may stand before the first action. Layout: "List and preview", picked by the user from three sketches. **CRT only on the preview picture; the menu renders crisp** (the user's change on reviewing the mock). Every action pill is clickable and does what its key does; Enter on a game that failed to build opens its code, it never retries the build.
7. **Default folder** for games made from the launcher: `~/Plunge/<name>` (changeable in the launcher's settings). The CLI uses the current folder.
8. **CLI names** as listed above (approved as written).
9. **Tiny preset** as above (160×90, 16 colors, soft limits).
10. **License:** MIT, holder Brendan Turner, written now; publishing stays with the user.

Technical, decided here because they follow from measured limits (fire may refine anything that stays reversible):

11. **Each game is its own Tern plugin.** A UI bundle cannot load code (`loadstring` is nil) or images at runtime, and is capped at 32 modules and 1 MiB, so one plugin cannot host the user's games. Consequences: making a game links a new plugin (Tern reloads plugins on link; `tern plugin reload ID` reloads one); own games show their starter's art in the launcher, not a screenshot.
12. **The launcher is a plugin** (id `plunge`, palette title "Plunge") with a host half and a window half. The host half runs the `plunge` CLI with `tern.process.run`/`spawn` and can copy to the clipboard (`cx:copy`). Opening panes is the **window half's** job (checked in `tern docs reference/api-window`): `cx:new_block(kind, args, "over")` puts the game in the launcher pane's slot until the game closes (that is how "the launcher becomes the game", and closing the game brings the launcher back); `cx:open(path, "beside")` opens `main.luau` in a file block (an editor) beside it. The host half reaches the window half by message. `tern plugin link` reloads every plugin, the launcher included, so a flow that links must survive its own reload (save its state with the block and resume).
13. **The CLI** is Python 3.9 standard library (as the existing tools; macOS ships `python3`), at `bin/plunge` in the repo. It finds the engine relative to its own path. `plunge setup` links the launcher and prints the line that puts `plunge` on PATH; it never edits shell startup files.
14. **A user's game** is a folder anywhere with `game.json`, `main.luau` and assets. Build output goes in a git-ignored folder inside it, which is what gets linked. Plugin ids for user games are `plunge-<slug>`.
15. **Who rebuilds.** New and E start a `plunge play` watcher for that game, spawned by the launcher's host half. Tern reloads every plugin on any change in a linked package and on every link (`tern docs concepts/lifecycle`), so the watcher's first rebuild reloads the launcher too: spawned children run on across reloads, but their output callbacks end with the old VM. So the watcher survives plugin reloads; the reloaded launcher finds it again from saved state and reads build results from a file or `tern.kv`, not from stdout callbacks. It exits on `plunge stop`, when the launcher is unlinked, or when its game's folder disappears; a live session stops its watchers before it ends. A build that succeeds after an error clears the error in the launcher; Enter never retries a build by itself.

## Ground facts (measured; see the first brief and `docs/engine/tern-adapter.md` for detail)

- UI bundle: `keydown`/`keyup`/pointer events; no clock, storage, files or network; `ui.send` only inside event handlers; 50 ms per hook (about 450 KiB of modules loads at startup, 600 KiB faults, hence staged loading); ≤32 modules, 1 MiB source; no inline `style` (custom properties via `ui.attr` work); no `url()` in CSS (no web fonts); canvas images are manifest-declared PNGs (≤32 files, 256 KiB each, 1 MiB total); ≤4,096 items per `ui.canvas` call; no resize event; no `setmetatable`, `loadstring`, `getfenv` (the lint in `tools/test.py` rejects missing builtins).
- `ui.every` fires about 41 times a second in a real window; the engine steps by real time from a host heartbeat (solved, 60 steps a second measured live).
- Canvas paths draw nothing; lighting is made of rectangles.
- Host half: `os.clock`, `tern.kv`, `tern.process.run`/`spawn`; updates reach the bundle merged per drawn frame.
- Tern CLI: `tern plugin link DIR`, `tern plugin reload [ID]`, `tern plugin list --json`, `tern plugin install ./dir | github.com/…` (install copies; useful once public).
- Headless: `tern plugin test DIR [SCENARIO…] --out DIR` (twice, light and dark; `--out` outside the package); `plugins expect` cannot see bundle text, so mirror values into `data-…` attributes. Scenarios for games with hot reload wait out Tern's one-time package reload (`run "sleep 2; clear" done`).
- `tern docs`, `tern docs PAGE`, `tern docs search WORD…`, `tern help dev` hold the manual.

## The launcher's design process (impeccable)

- Inputs: `PRODUCT.md`, `DESIGN.md` (the incumbent system, documented this session), `.impeccable/surfaces/games-launcher.md` (scope, confirmed answers and the binding direction contract), and the approved mock `longshot/approved/launcher-mock/` (`shots/*.png` and the plugin that drew them).
- Build the real launcher from the approved mock, with the engine's HUD and menu code where it fits. Read `/Users/needz/.agents/skills/impeccable/reference/craft-floor.md` before UI edits.
- Finish review: capture every state into `.impeccable/review/`, then spawn a fresh `reviewer` subagent with `/Users/needz/.agents/skills/impeccable/reference/degraded/finish-reviewer.md` as its instructions and the packet that file names (request, confirmed answers, captures, direction contract, approved mock shots, craft floor; "no detector ran: Tern UI, not web"). Act on its disposition word; one fix round (unattended), then report the verdict as given.
- If the launcher adds durable system pieces (new components or tokens), update `DESIGN.md` and `.impeccable/design.json` following `/Users/needz/.agents/skills/impeccable/reference/degraded/documenter.md` in extension mode: add, don't rewrite.
- Starter thumbnails, starter art and the tiny palette are fire's to author from Kenney art in the same style; author the palette yourself (no outside palettes, so no license checks are needed). List them for review; nothing waits on them.

## What fire may do alone

- Anything inside `~/Code/Personal/tern-plunge`: create, edit, delete, commit. Commit after every cycle and `git push origin main` (omp's `commit` namespace). The repository stays private.
- Network: Tern and library docs, crates.io for the helper, more CC0 Kenney packs. Nothing else.
- Headless Tern freely: `tern plugin test`, `tern shot`, `tern serve` on its own control socket. Headless `serve` and the CLI run in the sandbox (see Limits).
- Quiet sound through the speakers at any hour (helper gain at most 0.2, a few seconds at a time); automated tests stay silent.
- `caffeinate -i` while working.
- Spawn subagents, including the newcomer testers and the finish reviewer.
- Decide everything technical this brief leaves open that can be changed later.

### Limits

- Spend nothing; create no accounts; never sign in to anything; never answer a Tern onboarding, tool-install, keychain or permission prompt. If a macOS dialog appears because of something you started, kill that process, leave the dialog alone, notify the user and park that piece.
- Install nothing outside the project folder: no brew, no global pip or npm, no rustup components or targets, no `tern plugin install`. `plunge doctor` tells users how to install what is missing; fire does not install it.
- **Never write to `~/Plunge`, the user's shell startup files, or the user's real Tern config** (`tern plugin dir`), except through the live-check procedure below.
- **The sandbox.** Every test, scenario, newcomer subagent or tool run that runs `plunge setup`, `play`, `stop`, or anything that links, unlinks, reloads or creates games runs in a sandbox: every inherited `TERN_*` variable removed (this pane exports `TERN_WINDOW_SOCKET`, `TERN_PANE_SOCKET`, `TERN_WINDOW_KEY` and others, which can route `tern` commands to the live Tern), and `HOME`, `TERN_CONFIG_DIR` and `TERN_DAEMON_SOCKET` pointed at a temp folder, plus a temp games folder (the pattern is `longshot/spikes/perf/senv.sh`). Pass the real `RUSTUP_HOME` and `CARGO_HOME` so `cargo` works; its crate cache writing there is allowed. Before trusting a sandboxed run, check that the user's `tern plugin list` did not change. The launcher and CLI take the games folder, settings and Tern config from settings or environment so this works.
- **Never trigger a real clipboard copy** in any test or live session: whether a headless window's clipboard is isolated from the Mac's is not documented. Test the agent prompt's text with unit tests and the launcher's copy request through a test setting that records the request (for example into a `data-…` attribute) instead of copying.
- Never force-push or rewrite pushed history. Publish nothing, make nothing public, message nobody, file nothing anywhere.
- Delete nothing outside the project folder, except temp folders you created and the live sessions' own `plunge-dev*` plugin data (below).
- Never start a real Tern window with its own config folder or `HOME` (it signs in and installs tools into system folders).
- Never touch the user's remote host or its sessions, never run `session new`, never switch sessions, never send keys or text while a pane that is not yours has focus, never `tern restart`.
- Nothing runs on the home server.

### Real-window checks in the user's live Tern (allowed, with care)

The user allowed this again for the launcher, knowing that linking reloads all their plugins and opens a window on their screen.

- Use and extend `tools/live/` (reviewed five times in the first job). Keep every gate and its order: frozen build copies only (never the working tree), the app pid recorded with `pgrep -xf /Applications/Tern.app/Contents/MacOS/tern` and checked alive at the end, the before/after `tern ls` comparison of sessions, tabs and pane ids, `quit` and unlink on anything unexpected, closing only panes proven to be your own.
- **Before the first live run of any changed live script, an independent `reviewer` subagent audits it against these rules;** launch only after it reports no blockers.
- Plugin ids you may link: `plunge-dev` (the launcher under test), `plunge-dev-<slug>` (games made in the session) and `plunge-dev-<demo>` (demo builds, so Enter on a demo can be tested; the user allowed this). Unlink every id the session linked, at the end and on every abort path. Games made in a live session go into a folder under the project's `out/live/`, never `~/Plunge`: point the launcher's games folder, settings and game list there for the session, so test games never appear in the user's own launcher.
- The pane gate changes from "exactly the shell and the block" to "exactly the panes verified as ours" (the launcher, the game it opened, the file block beside it, the shell): record each pane id as it appears, and close only those, by id, before the session ends. The independent review of the changed script checks this.
- After each session, fire may delete the `plunge-dev*` plugin data folders under `~/Library/Application Support/Tern` that the session itself created (the user allowed this); nothing else there.
- When: only while the screen is unlocked and the user has been idle at least 5 minutes (`ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF/1000000000; exit}'`; locked if `ioreg -n Root -d1 -a | grep -c CGSSessionScreenIsLocked` prints 1). The display-wake rule in `tools/live/live.py` stands (wake with `caffeinate -u -t 5`, then any idle reading below the time since the wake counts as the user being back). Check idle before every command that sends input; under 60 s or locked: send only `quit`, unlink, count the session.
- **At most 8 new live sessions** in this run: reset `out/live/quota.json` to `max 8`, `used 0` at the start (it holds the first job's 5 of 20). Always finish unlinked. The final report gives the user the exact commands to try the launcher themselves (`plunge setup`).

## Late doors (all stay with the user)

- Making the repository public, publishing or sharing the plugin or the launcher, community sharing.
- Sending the drafted requests in `docs/requests/` to Stencil.

## Access

| What | Where it lives | Check |
| --- | --- | --- |
| Push to the private repo | the user's SSH key, used by git | `git -C ~/Code/Personal/tern-plunge ls-remote origin` exits 0 (checked 2026-12-24) |
| Rust toolchain | `~/.cargo/bin` (cargo 1.100.1) | `cargo --version` |
| Luau CLI | `/opt/homebrew/bin/luau`, `luau-analyze` (the user's Homebrew install) | `luau --version` or `which luau` |

No other credentials are needed, and none are created during the run.

## Approved work and how far it extends

- `PRODUCT.md`: product truth (confirmed by the user).
- `DESIGN.md`, `.impeccable/design.json`: the incumbent visual system, documented from the approved game mock and shipped code. Its "Creative North Star" name ("The Cabinet in the Pane") was inferred, not confirmed; nothing depends on it.
- `.impeccable/surfaces/games-launcher.md`: the launcher's direction contract.
- `longshot/approved/launcher-mock/`: the launcher's look, approved by the user on 2026-12-24 after impeccable's finish review said `ship` (states 1–8 in `shots/`; keys, synthetic data and deviations from the sketch in its `README.md`; `bash longshot/approved/launcher-mock/shots.sh` regenerates the shots). It is a mock: its plugin id `plunge-launcher-mock` is never linked, and its F9 key and toasts are mock-only. Extend it to any state the mock lacks in the same system (for example settings, an empty-name error, a game folder that already exists, Tern or luau missing).
- `longshot/approved/api-sketch.luau`, `longshot/approved/mock/` (game look, CRT on by default): unchanged from the first job.
- Taste the user has not seen (starter content and art, the tiny palette, tutorial wording, the agent prompt): make the version closest to what was approved and list it in `progress.md` for review. Nothing waits for that.

## The run

- This Mac, omp in a Tern pane, default approval mode (no prompts). If the session ends, the user restarts it with `/longshot-fire` in the project folder; resume from `progress.md`.
- To reach the user: `osascript -e 'display notification "<one line>" with title "Plunge longshot" sound name "Glass"'`, and write the item under "Needs the user" in `progress.md`. Then carry on.
- Record `tern --version` at the start of every cycle (1.0.3 at hand-over); if it changes, rerun the tests and recheck the ground facts you rely on.
- `progress.md` starts empty for this job; the first job's log is in git history (`git show 26a7331:longshot/progress.md`).

## Planned waits (nothing blocks on them; list them in the final report)

- How the launcher, starters and tiny palette feel in daily use; the user's taste review of the listed items.
- A physical gamepad; how the audio sounds.
- Linux, Windows and Intel builds of the helper; other platforms in general.
- Sending the requests to Stencil; going public; community sharing.
