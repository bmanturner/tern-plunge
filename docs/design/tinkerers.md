# Plunge for tinkerers: the contract (CLI, user games, starters, launcher)

The seams every part of the "tinkerers" work builds against: the `plunge` CLI, a user's game folder, the
starters, the tiny preset and the launcher plugin. `docs/design/architecture.md` stays the contract for the
engine, the build and the adapters; this file adds what lives around them. When you change a seam, update
this file in the same change.

## Names, folders and environment

| Thing | Value |
| --- | --- |
| CLI | `bin/plunge` (Python 3.9 stdlib, executable, no extension); code in `tools/plunge_cli/` |
| Engine location | the CLI finds the repo from its own path (`bin/..`), never from the current folder |
| Plunge home | `$PLUNGE_HOME`, default `$XDG_CONFIG_HOME/plunge`, else `~/.config/plunge` |
| In Plunge home | `config.json` (settings), `games.json` (registry), `builds/<plugin id>/` (launcher and demo builds), `update.json` (the last update check), `update.lock` (held while an update runs) |
| Games folder | `$PLUNGE_GAMES_DIR`, else `config.json` `gamesDir`, else `~/Plunge`. Only the launcher makes games there; `plunge new` uses the current folder unless `--dir` |
| Plugin id base | `$PLUNGE_ID`, default `plunge`. Launcher id = base (`plunge`); a user game = `<base>-<slug>`; a demo = `<base>-<demo>` |
| Demos | `dungeon`, `platformer`, `gallery` (from `games/`); `hello` and `bench` are not shown |
| Sandbox | `tools/sandbox.py` (every test that links, unlinks, reloads or creates games runs there); it sets `PLUNGE_AUTO_UPDATE=off`, so nothing updates unless a test turns it on |
| Auto-update | `$PLUNGE_AUTO_UPDATE` (`on`/`off`), else `config.json` `autoUpdate`, else on |

`config.json`:

```json
{ "gamesDir": "/Users/x/Plunge", "autoUpdate": true, "tools": { "tern": "/Applications/Tern.app/Contents/MacOS/tern",
  "luau": "/opt/homebrew/bin/luau", "luau-analyze": "/opt/homebrew/bin/luau-analyze", "cargo": null } }
```

`plunge setup` records where it found each tool, because Tern's daemon (which runs the launcher's CLI calls)
may have a smaller `PATH` than the user's shell. Every command looks a tool up on `PATH` first, then in
`config.json`, then in the usual places (`/Applications/Tern.app/Contents/MacOS`, `/opt/homebrew/bin`,
`/usr/local/bin`, `~/.cargo/bin`).

`games.json`: `{ "games": [ { "dir": "/abs/path", "lastPlayed": 1766612345 } ] }`, every game `plunge new` or
`plunge play` touched, wherever it lives. `plunge list` shows the games folder's games plus the registry's
(deduplicated by real path; entries whose folder is gone are dropped).

With `PLUNGE_ID=plunge-dev`, ids become `plunge-dev`, `plunge-dev-<slug>`, `plunge-dev-dungeon`: the live
checks' ids. The build takes the id from the CLI (`--id`), so a game's own `game.json` keeps `plunge-<slug>`.

## A user's game folder

```
moon-miner/
  game.json         as games/<name>/game.json (docs/engine/building.md), plus "starter": "platformer"
  main.luau         returns the Game; requires the engine as require("@plunge")
  *.luau            more modules, required relatively ("./enemies")
  assets/           PNGs (and their Kenney License.txt), sounds, JSON
  tests/            *.test.luau (run by `luau`) and *.txt (Tern scenarios)
  .gitignore        .plunge/  gen/  .luaurc
  .luaurc           written by plunge: aliases "plunge" and "plunge-test" (absolute paths into the repo)
  gen/              generated data modules (the build's data step), as for games/<name>/gen/
  .plunge/          plunge's own: build/ (the linked package), test-build/, shots/, state.json, watch.pid, play.log
```

- **Engine requires.** `require("@plunge")` is `engine/src/plunge.luau`; `require("@plunge-test")` is
  `engine/tests/testkit.luau`. Both resolve through `.luaurc` aliases under the `luau` CLI and
  `luau-analyze` (and so in editors with luau-lsp), and through the bundler in a build. Every `plunge`
  command that touches a game rewrites `.luaurc` when it is missing or points elsewhere. The repo's own
  games keep their relative `require("../../engine/src/plunge")`.
- **Slug and id.** `plunge new NAME`: the slug is NAME lowercased, spaces and `_` to `-`, everything but
  `a-z0-9-` dropped, runs of `-` collapsed, trimmed; 1–20 characters and starting with a letter, else
  `bad-name`. The folder is the slug; `game.json` `name` is NAME as given; `id` is `plunge-<slug>`. Demo
  names (`dungeon`, `platformer`, `gallery`), `dev` and anything starting with `dev-` are refused
  (`reserved`). The one block is `{ "id": "game", "title": NAME }`, so its kind is `<id>.game`.
- **`.plunge/state.json`** (written by every build):

```json
{ "status": "ok", "builtAt": 1766612345.2, "id": "plunge-moon-miner",
  "error": { "file": "main.luau", "line": 42, "message": "unknown field 'speeed'" } }
```

`status` is `building`, `ok` or `error` (`error` is null unless `error`). A build error is either the build
tool's own (`BuildError`: file and line when it has them) or a `luau-analyze` error in the game's own files
(the first one; analysis runs before bundling when `luau-analyze` is found, and is skipped silently when it
is not). `file` is relative to the game folder.

## The build for a game anywhere

`python3 tools/build.py DIR --out OUT [--id ID] [--quiet] [--json]`: DIR is a folder under `games/` (by name, as now)
or any folder holding `game.json`. `--id` replaces the manifest id (the block kinds follow). Bundler keys for
a game outside the repo start with `game/` (`game/main`, `game/enemies`); engine keys stay
`engine/src/...`. Requires may not leave the game folder, except `@plunge` and `@plunge-test`. Writing the
output: the build renders into a temporary folder, then updates OUT in place, writing only files whose
bytes changed and deleting files no longer produced, `plugin.toml` last; it reports whether anything changed.
So a rebuild with no change does not make Tern reload. `--json` prints one object:
`{"ok": true, "changed": bool, "warnings": [...], "out": "/abs"}` or
`{"ok": false, "error": {"file": "main.luau" | null, "line": 42 | null, "message": "..."}}` (exit 1). Python callers use
`plunge_build.build_game(dir, out, id=None, quiet=True) -> Result` (fields: `changed: bool`, `warnings`,
`report`); it raises `BuildError` with `.file` and `.line` when known.

Helper: a game with `"helper": true` copies `helper/target/release/plunge-helper` when it exists. When it
does not, the build says nothing (no warning) and the game runs silently: the host adapter does not spawn a
missing helper, and audio calls cost nothing. `plunge` builds the helper (`cargo build --release` in
`helper/`) only when `cargo` is found, and only when the binary is missing or older than `helper/src`.

## The CLI

Every command takes `--json`: exactly one JSON object on stdout (nothing else on stdout; progress goes to
stderr), `{"ok": true, ...}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`. Exit 0 ok, 1
failed, 2 usage. Human output is short, playful but brief, and says the next step.

| Command | Does | `--json` payload |
| --- | --- | --- |
| `plunge new NAME [--starter blank\|topdown\|platformer\|tiny] [--dir PARENT]` | copies `starters/<starter>/` (default `blank`) to `PARENT/<slug>` (default `.`), fills in name and id, writes `.luaurc` and `.gitignore`, registers it. Errors: `exists`, `bad-name`, `reserved`, `no-starter` | `game` |
| `plunge play [DIR] [--demo NAME] [--once] [--detach] [--no-open]` | writes `.luaurc`, builds into `.plunge/build`, links it if not linked yet, stamps `lastPlayed`, then watches the game folder (polling, about 4 times a second) and rebuilds on change until Ctrl-C (the game stays linked). `--once`: build and link, no watching. `--detach`: start the watcher as its own session (stdin from `/dev/null`, output to `.plunge/play.log`, pid in `.plunge/watch.pid`) and return at once; when one already runs for that game, reuse it. Inside a Tern pane (`TERN_PANE_SOCKET` set) and unless `--no-open`, opens the game beside the pane if the `tern` CLI can open a plugin block, else prints how to open it from the palette. `--demo NAME` builds `games/NAME` into `<home>/builds/<id>` and links it (no watching). Tern's CLI cannot open a plugin block (`tern open` takes files, `new`/`split` launch commands), so `play` prints the palette row ("⌘K → New *title* block"). With `--detach` the first build runs in the watcher (the game shows `building` until it lands) | `game`, `watcher: {pid, started}` (`started` false when an existing watcher was reused; `watcher` null with `--once`); `--demo`: `demo`, `watcher: null` |
| `plunge stop [DIR] [--demo NAME] [--all]` | stops the watcher, unlinks | `stopped: [ids]` |
| `plunge test [DIR] [--no-tern]` | `luau-analyze` on the game's Luau, each `tests/*.test.luau` with `luau` (cwd: the game folder), then builds into `.plunge/test-build` (leaving `state.json`, which tracks `.plunge/build`, alone) and runs `tern plugin test` over `tests/*.txt` with shots in `.plunge/shots`. Failing steps: code `tests-failed` with `steps` and `shots` beside `error` | `steps: [{name, ok, detail}]`, `shots: [paths]` |
| `plunge list [--all]` | your games, most recently played first, then never played by name; friends' games (installed copies in `tern plugin dir` whose `plugin.toml` carries the build's mark, minus Plunge's ids and your games' ids, shared ones included); `--all` adds the demos | `gamesDir`, `games: [game]`, `friends: [friend]`, `demos: [demo]` with `--all` |
| `plunge setup` | finds tools (records them in `config.json`), builds the helper when cargo is there, builds and links the launcher and the three demos (from `<home>/builds/`), prints the line that puts `plunge` on `PATH` (never edits shell files) | `linked: [ids]`, `pathLine`, `checks` |
| `plunge --version` | `plunge 0.1.0`, from the repo's `VERSION` (the one version source: `tools/release.py` writes it, `tools/launcher_build.py` puts it in the launcher's manifest, `plunge doctor` shows it) | `version` |
| `plunge update [--auto]` | friends' games installed from git (`.tern-origin.json`) whose repository's default branch moved (`git ls-remote URL HEAD` ≠ the recorded commit): `tern plugin install github.com/OWNER/REPO/PATH --force` (the URL itself when the package is the repository's root; a sub-folder of a non-GitHub repository, or a copy installed from a folder: left alone, `no-origin`); then Plunge's own checkout (`REPO`), only on a branch with an upstream and no tracked changes: `git fetch --tags`, latest release = the highest `vX.Y.Z` tag; HEAD an ancestor of it → `merge --ff-only <its commit>` (staying on the branch; commits past the release are not pulled); the release an ancestor of HEAD → `current` (a development checkout); neither → `ahead`; no release tag → `current`, "no release yet". Then the updated checkout's `plunge setup` (helper when stale with cargo, launcher and demos rebuilt and kept linked). Git never prompts (`GIT_TERMINAL_PROMPT=0`, ssh `BatchMode`), 30 s per call; a failing remote is that part's `offline`. Records `update.json` (`checkedAt`, `complete`: no part `offline` or `failed`). `--auto` (the launcher's): skipped `off` (auto-update off), `recent` (checked < 20 h ago, < 1 h when not `complete`); any run skips `busy` while another holds `update.lock` (`flock`) | `skipped`, `plunge: {state, from, to, fromCommit, toCommit, message}` (`from`/`to`: versions; `updated`, `current`, `ahead`, `changed`, `not-git`, `no-upstream`, `offline`, `failed`), `friends: [{id, name, origin, state, from, to, message}]` (`updated`, `current`, `offline`, `failed`, `no-origin`) |
| `plunge doctor` | each check with what to do: Plunge's version (`plunge`, optional), Python ≥ 3.9, `tern` and its version, `luau` and `luau-analyze`, `cargo` (optional: sound and gamepads), helper built, launcher linked, `plunge` on `PATH`, games folder writable | `checks: [{name, ok, required, detail, fix}]` |
| `plunge prompt` | prints the agent prompt (`docs/agent-prompt.md` with this machine's paths filled in) | `prompt` |
| `plunge config [KEY [VALUE]]` | reads or sets settings: `games-dir`, `auto-update` (`on`/`off`) | `config` |

A `game` object (shared by `new`, `play`, `list`):

```json
{ "name": "Moon Miner", "slug": "moon-miner", "dir": "/abs/moon-miner", "main": "/abs/moon-miner/main.luau",
  "id": "plunge-moon-miner", "kind": "plunge-moon-miner.game", "starter": "platformer",
  "status": "ok", "error": null, "linked": true, "watching": true, "lastPlayed": 1766612345 }
```

`status` adds `new` (never built) to the state file's values. A demo object: `{ "name", "demo", "id", "kind",
"linked" }`. `linked` comes from `tern plugin list --json` (one call per command). Detached watchers also
exit when the game folder disappears, when the game is no longer linked, or when the launcher (`$PLUNGE_ID`)
is no longer linked (checked every 5 s), so nothing outlives an unlink. A friend object: `{ "id", "name",
"version", "kind", "from" }` (`from`: the git source in the copy's `.tern-origin.json`, short, else null).

## Starters (`starters/<name>/`)

`blank`, `topdown`, `platformer`, `tiny`. Each is a complete user game folder (with `game.json` holding
`"name": "{{name}}"` and `"id": "plunge-{{slug}}"` placeholders that `plunge new` fills in), runs as made,
passes `plunge test` (a `tests/*.test.luau` and one `tests/*.txt` scenario with a shot), survives hot reload
(`docs/engine/hot-reload.md`), and is small enough to read in one sitting (main.luau well under 200 lines;
comments that teach). Art is copied Kenney CC0 (with its License.txt) into the starter's `assets/`. Look:
the launcher mock's thumbnails (`longshot/approved/launcher-mock/shots/02-focus-new.png`).

## Tiny preset

`plunge.palettes.tiny`: 16 `"#rrggbb"` strings, index 1..16, authored for this project, readable on the
dark letterbox, with names in `plunge.palettes.tinyNames`. The tiny starter uses `size = { 160, 90 }` and
draws only with those colors; nothing enforces either (they are defaults the author changes). Pane fitting
scales 160×90 by whole numbers like 320×180 (twice the scale, same filled area).

## Pause on focus loss

Every game pauses when its pane loses focus and resumes when it gets it back, showing a small "paused"
pill. `plunge.game({ pauseOnBlur = false })` turns it off. Headless runs are unaffected unless they send the
focus events.

## The launcher (`launcher/`)

A Tern plugin (not an engine game) with three parts: `host.luau` (block `launcher`, title "Plunge"),
`window.luau` and the UI bundle (from the approved mock, `longshot/approved/launcher-mock/pkg/`).
`tools/launcher_build.py --out OUT [--id ID] [--settings JSON]` writes the package with a generated
`settings.luau` (absolute paths of `python3` and `bin/plunge`, `PLUNGE_HOME`, the games folder only when
pinned by `PLUNGE_GAMES_DIR` or `--settings`, the plugin id base, the demos, the agent prompt text (as
`plunge prompt` prints it) and its preview lines, and test switches: `recordCopy`, `failCopy`, `declineFirst`, `debugLog`).
`plunge setup` builds it into `<home>/builds/<id>`; tests build it under `out/` (`launcher/tests/run.py`
runs the scenarios in the sandbox).

- **Host half**: owns the block. Gets data by running the CLI (`tern.process.run`, `opts.env` carrying
  `PLUNGE_HOME` and `PLUNGE_ID` from settings, and `PLUNGE_GAMES_DIR` when settings pin it or the user picked
  a folder in the launcher): `plunge list --all --json` on open (the last list is cached in `tern.kv`, so a
  returning user's games show at once) and every 2 s while any game is `building`, a game in `error` has a
  watcher (so a fix clears the error), or an action is in progress; `plunge new … --dir <gamesDir> --json`;
  `plunge play DIR --detach --no-open --json`; `plunge play --demo NAME --once --no-open` for a demo that is
  not linked; `plunge config games-dir DIR --json` from the folder step. Never reads stdout of a process that
  outlives a reload: `play --detach` returns at once and results come back through `plunge list`.
- **Updates**: a launcher block that opens (no saved state) runs `plunge update --auto --json` in the
  background (timeout 1 h). Updating Plunge rebuilds and relinks the launcher, and reinstalling a friend's
  game may reload plugins, so the block's saved state carries `updating`; the result reaches either the
  callback or, after a reload, the new VM's `process_exit` (its stdout, recognised by its `plunge` and
  `friends` keys; kept plugin-wide, since it may come before the block's init). What changed is saved with
  the block (`updates`: Plunge's new version, friend ids) for as long as it lives: a gold note naming the
  new version (`Plunge 0.2.0`) by the logo when Plunge updated; a friend's row gets an `updated` badge and
  the caption "Updated from ana/games.", and the list is fetched again. A skipped or failed check shows
  nothing.
- **Reloads**: linking reloads every plugin, the launcher included. The block's `save` returns the whole
  launcher state (screen, focus, name being typed, the action in progress, window requests not yet
  reported done); `init(cx, args, saved)` resumes it and sends those requests again.
- **Window half**: opens panes (`cx:new_block`, `cx:open`) and copies. It long-polls its host half with
  `cx.hosts:send("local", { op = "next", done = <last result> }, { timeout_ms = 5000 })`, always the local
  host by name, never the window's current host (which can be a remote machine) (the host answers
  `{ op = "idle" }` after 4 s; a watchdog polls again after 6.5 s, because a poll that reached a host half a
  reload then retired is never answered, measured headless) and runs each answer:
  `{ op = "open", kind, pane }` → `cx:new_block(kind, nil, "over", { target = pane })` (retried for up to 10 s
  while it returns nil: a freshly linked game may not be Ready yet); `{ op = "code", path, line? }` →
  `cx:open(path, "beside")`; `{ op = "copy", text }` → `cx:copy(text)`, or, with the test switch
  `recordCopy`, only reported back. Then it polls again, carrying `{ id, ok, err?, recorded? }`; on reload it
  starts polling again. A request stays the window's until reported: a new poll from the same window without
  its report means the window never got it, and it goes out again. A `code` request with a line opens
  `file://<path>#L<line>`. After an open, the `code` request carries `beside` (the game's pane). Because
  `cx:open(…, "beside")` places by the focused pane, the window first focuses the target pane
  (`cx.layout:focus`) and checks `cx.session:focused()` is it, else reports failure without opening. `beside`
  alone put the file under the whole row (measured headless), so the window then looks for the file block it
  made: a pane of this window, new since just before the open, `kind = "file"`, whose `path` equals the
  requested one (macOS `/private` prefix aside). Every placement attempt (the deferred retry, on a fresh
  context, included) re-runs the ownership check for the game pane and requires the file block and the game
  to be shown (not `parked`, the file not `floating`) in the same `tab`; only then does that pane move to the
  game's right, keeping the shown focus (`cx.layout:move(file, game, "right", { focus = false })`). Otherwise
  the window moves nothing and reports `placed = "failed: …"` (mirrored as `data-placement`; `beside` when
  moved).
- **Keys after a game closes.** When the game over the launcher closes, Tern gives the launcher's pane focus
  back, but the bundle's own focused element is gone (measured headless: keys went nowhere until a click).
  The window half hears `focus` for a pane whose `block` is `<id>.launcher` (and passes the ownership check),
  sends `{ op = "focused", pane }` to the local host half, which bumps `focusN` in that block's model; the
  bundle calls `ui.focus` on its stage when `focusN` changes (mirrored as `data-refocused`).
- **Only the window that shows the launcher acts.** Every Tern window runs the window half and polls. Each
  request carries `target`: the launcher's pane for open and copy, the game's pane for code beside it. A window
  acts only when its current host is the local one (`cx.hosts:current().kind == "local"`) and `target` is both
  in the local host's `panes` (`cx.hosts:list()`) and among this window's panes (`cx.session:panes()`);
  The check runs again right before every action, each `new_block` retry of an open included;
  otherwise it acts on nothing, answers `{ id, ok = false, notMine = true, err }` with its next poll, and waits
  2 s before that poll. The host half then keeps the request and hands it only to other windows' polls for
  10 s (by poll `ev.window`); after that it may offer it again, in case the layout changed. Test switch
  `declineFirst` makes the window decline its first request through this same path.
- **Headless proof**: the bundle mirrors every request it causes into `data-request` ("open
  plunge-x.game over", "code /abs/main.luau:42", "copy 812 chars"), the window's report into
  `data-request-ok` (`ok`, `recorded`, `failed: …`) and status into `data-v`, `data-status`,
  `data-games`, `data-friends`, `data-updated` (`plunge@<version>` and the updated friends' ids), `data-err`,
  `data-problem`, `data-name-error`, `data-games-dir`, `data-restored`,
  `data-declined` (requests windows declined). `data-listed` is set by any list, the one cached in
  `tern.kv` included; `data-listed-fresh="1"` (and `data-list-gen`, a count) only once this host half's own
  `plunge list` succeeded, so a check can wait for fresh data. A game opened over the launcher parks the
  launcher's pane, which pauses its view: an open is proved by the game's own node and
  `section.pk-parked .lc-root`, not by `data-request`, which may not reach the DOM before the pause.
- **List**, top to bottom (and in Up/Down order): YOURS, the own games (most recently played first), then
  "+ New game"; PLAY, friends' games (from `plunge list`'s `friends`, captioned with where they came from,
  else their version; "Updated from …" with an `updated` badge after this launcher's update check installed
  one again), then the demos; LEARN, the tutorial and the agent prompt. Before the user has a game
  of their own, PLAY comes first (the first run opens on a demo). The focus starts on the first row. PLAY and
  the own games each show at most 3 rows, a window that follows the focus, with the count of rows above and
  below in the group's header (each a click away), so every group stays on screen.
- **Flows**: Enter on a demo or a friend's game → open over the launcher (a friend's game is installed: no
  build). Enter on an own game → `play --detach`, then open
  over. E → the same plus code beside. N → starter → name → Enter: `new`, `play --detach`, open over, code
  beside. Enter on a game whose last build failed → code beside at the failing line (never a rebuild). A
  build that succeeds later clears the error; when no watcher runs for that game, Enter starts one (so the
  saved fix gets built) without waiting on it. On the name step, Down (or a click on the folder line) edits
  the games folder. Esc → back one step, or close the launcher.
