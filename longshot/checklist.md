# Longshot checklist

Checks to make before starting a piece of work, each with the mistake it came from. Shared by aim and fire.

## Touching the user's Tern

- Before opening any real Tern window or linking a plugin, assume the window attaches to the user's sessions, remote hosts included, and write the stop gates first. (Aim, try 1: the window came up on the user's remote session and the agent ran `session new` there.)
- Never isolate a real Tern window with its own config folder or `HOME`. (Aim, try 2: the "sandboxed" Tern showed onboarding, installed an `omp` link into `/opt/homebrew/bin` and signed in to the user's account.)
- Before anything that puts a window or dialog on the user's screen, tell them it is coming and to click nothing in it. (Aim: the user was told only that a window would open, and an "Install" prompt in it got answered.)
- Before trusting a headless number for a real window, check whether it depends on timing. (Aim: `ui.every(16)` fires 60 times a second headless and about 40 in a real 120 Hz window.)
- Before running anything that links, unlinks or reloads plugins outside a live session, strip every inherited `TERN_*` variable and point `HOME`, `TERN_CONFIG_DIR` and `TERN_DAEMON_SOCKET` at a temp folder; then check the user's `tern plugin list` is unchanged. (Aim's first draft sandboxed only `HOME` and `TERN_CONFIG_DIR`; the pane's `TERN_WINDOW_SOCKET` and friends can reach the live daemon.)

## Claims and recommendations

- Before saying the platform lacks something, search its manual for that exact event or API on every plugin surface (`tern docs search …`), not one page. (Aim told the user there were no key-up events; UI bundles have `keyup`.)
- Before reading a tool's docs any other way, check whether it ships them (`tern docs`, `tern help dev`). (Aim first scraped the binary with `strings`.)
- Before asking the user to choose an architecture, wait for every spike that feeds the choice and weigh all its findings against each option. (Aim recommended running the simulation in the UI bundle before the real-window timer rate was known, and without weighing that `ui.send` fails outside event handlers.)
- Do not take design from the user's other projects unless they ask for it. (The user corrected this.)

## Code for Tern

- Before writing code that runs in a Tern VM, check its builtin set, not only its APIs (UI bundle: `longshot/spikes/globals/FINDINGS.md`; `tools/test.py` lint now rejects the missing ones in shipped Luau). Aim: have spikes probe the VM's builtins. (Cycle 1: the kernel used `setmetatable`, which the UI bundle lacks; found only when the first build faulted in Tern.)
- Before designing anything in a plugin's window half, write into the contract that it runs in every Tern window on the machine, remote-session windows included: address the local host explicitly and run a request only in the window that shows its target pane. (Fire cycle 4: the launcher's polls could reach a remote host and its requests could run in the user's other windows; headless has one window, so only the live audit caught it.)
- Before trusting a contradiction of a ground fact from a headless run, put it on the live-check list instead of acting on it. (Cycle 1: the runtime spike found CSS `transform: scale` crisp headless, against the brief.)

- Before fanning out features that share a lifecycle (restore, restart, serialization), define the cross-cutting hooks in the contract first. (Cycle 3: seven feature owners had to add restore hooks after StateTools landed.)
- Before relying on a canvas or CSS capability for a feature design, probe it headless in one tiny package. (Cycle 3: lighting was designed on `path` items, which draw nothing.)
- Before measuring load limits, measure with the full engine registered, not the smoke game. (Cycle 3: init budget faulted at 383 KB once every feature was in.)

- Before writing headless scenarios for a game with hot reload, wait out Tern's one-time package reload in real time (`run "sleep 2; clear" done`). (Cycle 4: demo scenarios flaked under full-suite load.)

- Before writing cleanup for anything on the user's machine, act only on what was positively observed as ours (exact link target, exact process argv, pane id with its own path); never by name pattern, substring, title, or a tool's own broader rules such as `plunge stop --all`. (Fire cycle 4: the live audit needed three rounds to strip such shortcuts out.)
- Before the first run of any script that acts on the user's live Tern, have an independent reviewer audit it against the brief's gates, and only then launch it. (Cycle 5: the review of `tools/live/live.py` found it could close panes on an abort path and lacked a session quota; the launcher was stopped before it fired.)

- Before a live measurement reads anything, wait for the block to finish loading (`data-loaded`), with no input sent. (Live session 1 aborted reading the status 0.1 s after opening, before staged loading finished.)
- After quitting a `tern --control` window, its sessions stay parked in the daemon under that window's key: close your own verified panes by id while the key still resolves. (Live session 1 left our shell and block parked.)

## Hand-over and repository

- Aim: for any action on the user's machine that repeats during the run, settle when it may happen (user idle, display state) and how often, not only whether. (The fresh reader caught this late.)
- Aim: settle what may be installed and from where, and what "support other platforms" means in builds versus code. (The fresh reader caught this late.)
- Before a procedure written in one place is reused in another, list everything in it that is specific to the first (paths, pids, labels, titles). (The live procedure hardcoded the user's app pid and the spike's tab label.)
- Before copying tool output into the repository, remove files that hold the user's hostnames or session titles and anything over 4 MiB. (The spike copy held a state dump with the user's tailnet host.)
- Aim: for any taste decision, run the impeccable flow (PRODUCT.md, DESIGN.md, concept-seed structures, a mock in Tern's real renderer, finish review) rather than offering canned style options. impeccable's decision page cannot open a browser under omp: show rendered PNGs through the ask tool. (Aim offered three style lanes; the user redirected to `/impeccable`.)
- Write files, docs and UI text in American English ("License", "color"). (The user corrected "Licence".)
- Give a subagent exact material (a prompt to test, a transcript) as a file path, never pasted at the end of its task. (Fire cycle 3 spawned the agent-prompt tester with the prompt cut off.)
- After every commit through omp's `commit` namespace, run `git status --short` and `take()` the binaries it left "unrecorded" (PNGs written by subagents' scripts). (Fire cycle 1 pushed the starters without their art.)
- Aim: before handing over, check each API the brief names against the plugin half it will be called from (host or window). (The first draft put `cx:new_block` and `cx:open(…, "beside")` on the host half; they are window-half calls.)
- Aim: make every done-criterion checkable by fire alone: headless where the harness allows (it loads only the package under test), otherwise a live check with a give-up rule; give any "repeat until clean" criterion a definition and a round cap. (The fresh reader found a headless criterion the harness cannot meet, a live check with no fallback, and an unbounded newcomer loop.)
