# The `plunge` command

`plunge` makes, runs and tests small games that live in a Tern pane. It is `bin/plunge` in this repo
(Python 3.9 or newer, nothing to install). `bin/plunge setup` prints the line that puts it on your `PATH`.
New here? [Your first game in 10 minutes](first-game.md) walks through these three:

```sh
plunge new "Moon Miner"        # make ./moon-miner from a starter
plunge play moon-miner         # build, link into Tern, rebuild on every save
plunge test moon-miner         # Luau tests + headless Tern scenarios
```

| Command | Does |
| --- | --- |
| [`new NAME`](#new) | make a game in `./NAME` from a starter |
| [`play [DIR]`](#play) | build, link into Tern, rebuild on save (hot reload) |
| [`stop [DIR]`](#stop) | stop watching and unlink it |
| [`test [DIR]`](#test) | Luau tests + headless Tern scenarios |
| [`share [DIR]`](#share) | package a game so anyone with Tern can play it |
| [`list`](#list) | your games and their state |
| [`setup`](#setup) | link the launcher and the demos; check Tern, luau, cargo |
| [`update`](#update) | update Plunge and your friends' games |
| [`doctor`](#doctor) | say what's missing and how to fix it |
| [`prompt`](#prompt) | print a prompt for your AI agent |
| [`config [KEY [VALUE]]`](#config) | read or set settings |

`DIR` defaults to the current folder. It can also be a game's name or folder name (`plunge play "Moon
Miner"` finds `./moon-miner`, or a game in `plunge list`).

## For scripts and agents: `--json`

Every command takes `--json`: exactly one JSON object on stdout, progress on stderr.

```json
{"ok": true, ...}
{"ok": false, "error": {"code": "exists", "message": "./moon-miner already exists. ..."}}
```

Exit status: 0 ok, 1 failed, 2 usage (unknown command or flag, a missing argument; code `usage`).

`plunge --version` prints `plunge 0.1.0` (`--json`: `{"ok": true, "version": "0.1.0"}`), from the
repository's `VERSION`; `plunge doctor` shows it too.

A **game** object (from `new`, `play`, `list`):

```json
{ "name": "Moon Miner", "slug": "moon-miner", "dir": "/abs/moon-miner", "main": "/abs/moon-miner/main.luau",
  "id": "plunge-moon-miner", "kind": "plunge-moon-miner.game", "starter": "platformer",
  "status": "ok", "error": null, "linked": true, "watching": true, "lastPlayed": 1766612345 }
```

- `status`: `new` (never built), `building`, `ok` or `error`. With `error`, `error` is
  `{"file": "main.luau", "line": 42, "message": "..."}` (`file` and `line` may be null).
- `linked`: Tern has this game's build linked. `watching`: a `plunge play` watcher runs for it.
- `lastPlayed`: Unix seconds of the last `plunge play`, or null.

A **demo** object: `{"name": "Plunge Dungeon", "demo": "dungeon", "id": "plunge-dungeon", "kind":
"plunge-dungeon.dungeon", "linked": true}`.

A **friend** object (from `list`): a Plunge game someone shared, installed (not linked) in Tern, and not one
of yours or Plunge's own: `{"id": "comet-dash", "name": "Comet Dash", "version": "0.1.0", "kind":
"comet-dash.game", "from": "github.com/ana/games"}`. `from` is the repository Tern installed it from, or null
when it was installed from a folder.

## new

```
plunge new NAME [--starter blank|topdown|platformer|tiny] [--dir PARENT]
```

Copies a starter (default `blank`) to `PARENT/<slug>` (default: the current folder), fills in the name and
id, writes `.luaurc` and `.gitignore` and remembers the game for `plunge list`.

The slug is NAME lowercased, spaces and `_` turned into `-`, everything but `a-z`, `0-9` and `-` dropped:
`"Moon Miner"` → `moon-miner`. It must be 1–20 characters and start with a letter. The plugin id is
`plunge-<slug>`; `game.json` keeps the name as you typed it.

| Error code | When |
| --- | --- |
| `exists` | the folder is already there |
| `bad-name` | the slug comes out empty, too long or not starting with a letter |
| `reserved` | `dungeon`, `platformer`, `gallery`, `dev` or `dev-…` (Plunge's own ids) |
| `no-starter` | no such starter |

`--json`: `{"ok": true, "game": {...}}`.

## play

```
plunge play [DIR] [--once] [--detach] [--no-open]
plunge play --demo dungeon|platformer|gallery
```

Builds the game into `DIR/.plunge/build`, links that folder into Tern (only when it isn't linked yet; a
rebuild that changes nothing touches nothing, so Tern doesn't reload), then watches the folder about four
times a second and rebuilds on every save until Ctrl-C. The game stays linked after Ctrl-C.

Open the game in Tern from the command palette: **⌘K → New *Moon Miner* block**. (Tern's command line
can open shells and files but not a plugin block, so `play` prints this line instead; `--no-open` leaves
it out.)

- `--once`: build and link, then exit. A failed build exits 1 with code `build-failed`.
- `--detach`: run the watcher in the background and return at once. It is its own session, its output
  goes to `.plunge/play.log` and its pid to `.plunge/watch.pid`. When a watcher already runs for the game,
  `play --detach` reuses it. The first build happens in the background; `play --detach` waits up to 15
  seconds for it and says how it went, as a foreground `play` does. With `--json` it returns at once
  instead: read the result with `plunge list` (`status` goes from `building` to `ok` or `error`).
- A detached watcher exits by itself when the game folder disappears, when the game is unlinked, or when
  the launcher is unlinked (checked every 5 seconds).
- A foreground `plunge play` takes over from a background watcher of the same game.
- `--demo NAME`: build `games/NAME` into `~/.config/plunge/builds/plunge-NAME` and link it (no watching).

Before each build, `play` runs `luau-analyze` over the game's own Luau (when it is installed) and stops at
the first error; then the build itself checks the game. Either way the error lands in
`.plunge/state.json` and in `plunge list`.

`--json`: `{"ok": true, "game": {...}, "watcher": {"pid": 4242, "started": true}}`. `started` is false when
an existing watcher was reused; `watcher` is null with `--once`. With `--demo`: `{"ok": true, "demo":
{...}, "watcher": null}`.

## stop

```
plunge stop [DIR] [--demo NAME] [--all]
```

Stops the game's watcher and unlinks it from Tern. `--all` does that for every game in `plunge list` and
every demo (not the launcher). A game whose folder you deleted can still be stopped by name or id.

`--json`: `{"ok": true, "stopped": ["plunge-moon-miner"]}` (ids that had a watcher or a link).

## test

```
plunge test [DIR] [--no-tern]
```

1. `luau-analyze` over the game's Luau, tests included;
2. each `tests/*.test.luau` with `luau`, run from the game folder;
3. a build into `.plunge/test-build`;
4. the `tests/*.txt` scenarios headless with `tern plugin test` (no window, nothing linked); screenshots
   go to `.plunge/shots/<scenario>/<shot>.png` (and `<shot>-dark.png` for the dark theme), and `test`
   prints the light-theme ones. `--no-tern` skips this step.

Every step runs even when an earlier one failed (but the scenarios need the build).

`--json`: `{"ok": true, "steps": [{"name": "analyze", "ok": true, "detail": "3 file(s)"}, ...], "shots":
["/abs/.plunge/shots/open/open.png", ..., "/abs/.plunge/shots/open/open-dark.png", ...]}` (every PNG,
light-theme ones first). When a step fails: exit 1, code `tests-failed`, with `steps` and `shots` beside
`error`.

## share

```
plunge share [DIR] [--zip] [--id ID] [--no-test]
```

Runs the `test` steps, then builds the game's package into `DIR/play/`: a complete Tern plugin, so whoever
you send it to needs Tern and nothing else. `share` prints what to send:

- **The game folder is on GitHub** (its git `origin` is a `github.com` URL): commit and push `play/`
  (`share` prints the git line, and never runs a git command that changes anything), then they run
  `tern plugin install github.com/you/repo/moon-miner/play` and open it with ⌘K → **New *Moon Miner*
  block**. After a change, share and push again; they rerun the install with `--force`. Tern installs from
  the default branch, which is why `play/` lives in the repo; don't add it to `.gitignore`.
- **`--zip`**: also writes `moon-miner.zip` beside the game folder. They run `unzip moon-miner.zip && tern
  plugin install ./moon-miner`.

The sound helper goes in when the game uses it (`"helper": true` in `game.json`) and `plunge setup` built
it. It is built for your machine (`share` says which, like `macOS arm64`); elsewhere the game runs silently.

The package's plugin id is `plunge-<slug>`, the same as your own game's, so they can't install it beside a
game of theirs with that slug. `--id moon-miner-ana` shares under another id (a lowercase letter, then
lowercase letters, digits or dashes; at most 32). The id sticks: the next `share` keeps the one in
`play/plugin.toml`. `--no-test` skips the tests. `luau-analyze` and the `play` watcher skip `play/` once it
holds a package.

| Error code | When |
| --- | --- |
| `tests-failed` | a test step failed (nothing was written; `steps` and `shots` beside `error`) |
| `build-failed` | the game didn't build |
| `bad-id` | `--id` isn't a usable id, or is Plunge's own |
| `share-dir-taken` | `play/` holds files `share` didn't write |

`--json`: `{"ok": true, "game": {...}, "steps": [...], "share": {"dir": "/abs/moon-miner/play", "id":
"plunge-moon-miner", "version": "0.1.0", "changed": true, "files": 31, "bytes": 412345, "sound": "macOS
arm64", "git": "dirty", "install": "tern plugin install github.com/you/repo/moon-miner/play", "zip": null}}`.
`sound` is null when no helper went in. `git` is `none` (not in a repository), `no-github`, `ignored`,
`dirty` (`play/` has uncommitted changes), `unpushed` or `pushed`; `install` is null until there's a
GitHub `origin`. `steps` is `[]` with `--no-test`.

## list

```
plunge list [--all]
```

Your games: the games folder's (`plunge config games-dir`) plus every game `new` or `play` touched,
wherever it lives. Most recently played first, then the never-played ones by name. Games whose folder is
gone drop off. `--all` adds the demos. Under "From friends:", the games other people shared
([`share`](#share)) that you installed with `tern plugin install`, each with where it came from and how to
open it. The last line says what to do next with the most recent game: play it, edit it, or fix the file
and line its build stopped at.

`--json`: `{"ok": true, "gamesDir": "/Users/you/Plunge", "games": [...], "friends": [...], "demos": [...]}`
(`demos` only with `--all`).

## setup

```
plunge setup
```

1. Finds `tern`, `luau`, `luau-analyze` and `cargo` and records where in `config.json` (Tern's
   background process may have a shorter `PATH` than your shell).
2. With `cargo`: builds the sound and gamepad helper when it is missing or older than its source. Without
   it, games run silently.
3. Builds the launcher and the three demos into `~/.config/plunge/builds/` and links them.
4. Prints the line that puts `plunge` on your `PATH`. It never edits your shell files.

Run it again any time; it relinks nothing that is already linked.

`--json`: `{"ok": true, "linked": ["plunge", "plunge-dungeon", ...], "pathLine": "export PATH=\"...\"",
"checks": [...]}` (`checks` as in `doctor`). Exit 1 (code `setup-failed`) when a build or link failed or a
required check fails.

## update

```
plunge update            # check now and update everything that can be
plunge update --auto     # what the launcher runs each time it opens
```

1. **Your friends' games** ([`list`](#list)'s "From friends"): each one Tern installed from git (its
   `.tern-origin.json`) whose repository's default branch moved since is installed again
   (`tern plugin install github.com/OWNER/REPO/PATH --force`, or the repository's URL when the package is
   its root). Copies installed from a folder, and packages in a sub-folder of a repository not on GitHub
   (Tern installs those only whole), are left alone, as is anything linked. Any push to that repository
   moves its tip, so a push that changes only the game's source (not `play/`) costs one reinstall of the
   same package.
2. **Plunge itself** follows releases, not `main`: when `bin/plunge` lives in a git checkout on a branch
   with an upstream and no changes to tracked files, `git fetch --tags` finds the latest release (the
   highest `vX.Y.Z` tag). When the checkout is behind it, `git merge --ff-only` moves the branch to that
   release (commits on `main` past it are not pulled), then [`setup`](#setup) (the updated checkout's own)
   rebuilds the helper when its source changed and cargo is there, and the launcher and the demos, keeping
   them linked. A checkout already past the release (you're working on Plunge) is left alone, and one with
   commits of its own beside it is never merged or rebased. [CHANGELOG.md](../CHANGELOG.md) says what each
   release changed.

Git never asks for anything (no prompts, ssh in batch mode) and each call gives up after 30 s; an
unreachable remote is reported and tried again next time. One line per thing that changed, else
`Everything is up to date.`

`--auto` does nothing (`skipped`) when auto-update is off (`"off"`, see [`config`](#config)) or the last
check was less than 20 hours ago (`"recent"`; 1 hour when that check could not reach something or a step
failed). Only one update runs at a time: another one skips with `"busy"`, `--auto` or not.

`--json`:

```json
{"ok": true, "skipped": null,
 "plunge": {"state": "updated", "from": "0.1.0", "to": "0.2.0", "fromCommit": "1a2b3c4", "toCommit": "5d6e7f8",
            "message": null},
 "friends": [{"id": "comet-dash", "name": "Comet Dash", "origin": "github.com/ana/games", "state": "updated",
              "from": "0000000", "to": "9a8b7c6", "message": null}]}
```

- `skipped`: null, `off`, `recent` or `busy` (then `plunge` is null and `friends` empty).
- `plunge.state`: `updated`, `current` (at the latest release or past it; `message` is `"no release yet"`
  when there is none), `ahead` (commits of its own beside the release), `changed` (tracked changes),
  `not-git`, `no-upstream` (detached, or the branch tracks nothing), `offline` (the fetch failed) or
  `failed` (the merge failed). `from` is this checkout's version, `to` the latest release's (null before
  the fetch); `fromCommit` and `toCommit` are their short commit ids. With `updated`, `message` says why
  the rebuild didn't finish, if it didn't (run `plunge setup`).
- A friend's `state`: `updated`, `current`, `offline` (`ls-remote` failed), `failed` (the reinstall
  failed) or `no-origin` (left alone, as above). `from` is the commit installed before, `to` the
  repository's tip.

## doctor

```
plunge doctor
```

Shows Plunge's version, then checks Python (3.9 or newer), `tern` and its version, `luau` and
`luau-analyze`, `cargo` (optional: sound and gamepads), the helper, the launcher, `plunge` on `PATH` and
whether the games folder is writable. Each failed check says what to do. Exit 1 (code `checks-failed`)
when a required one fails.

`--json`: `{"ok": true, "checks": [{"name": "cargo", "ok": false, "required": false, "detail": "not found
...", "fix": "Optional, for sound and gamepads: ..."}, ...]}` (`fix` is null when the check passed).

## prompt

```
plunge prompt
```

Prints a prompt to paste into your AI agent: how to make, play and test a game with Plunge, with this
machine's paths filled in. Its source is `docs/agent-prompt.md`.

`--json`: `{"ok": true, "prompt": "You're helping me make a small game with Plunge: ..."}`.

## config

```
plunge config                       # every setting
plunge config games-dir             # one
plunge config games-dir ~/Games     # set it
plunge config auto-update off       # the launcher stops checking for updates
```

| Key | Default | What |
| --- | --- | --- |
| `games-dir` | `~/Plunge` | where the launcher makes new games (`plunge new` uses the current folder); `$PLUNGE_GAMES_DIR` wins while it is set |
| `auto-update` | `on` | `on` or `off`: the launcher's daily [`update`](#update) check; `$PLUNGE_AUTO_UPDATE` (`on` or `off`) wins while it is set |

`--json`: `{"ok": true, "config": {"games-dir": "/Users/you/Plunge", "auto-update": "on"}}`. Unknown key:
code `unknown-key`; a value it can't use: `bad-value`.

## Files and environment

| What | Where |
| --- | --- |
| Settings, registry, launcher and demo builds | `$PLUNGE_HOME`, default `~/.config/plunge` (`config.json`, `games.json`, `builds/`) |
| Plunge's version | `VERSION` in the repository (`tools/release.py` writes it; the launcher's manifest carries it) |
| Updates | `$PLUNGE_HOME/update.json` (the last check: `checkedAt`, `complete`, its `plunge` and `friends`), `$PLUNGE_HOME/update.lock` (held while one runs) |
| Auto-update | `$PLUNGE_AUTO_UPDATE`: `off` or `on`, over `config.json` `autoUpdate` |
| Games folder | `$PLUNGE_GAMES_DIR`, else `config.json` `gamesDir`, else `~/Plunge` |
| Plugin ids | `$PLUNGE_ID` (default `plunge`): the launcher is `plunge`, a game `plunge-<slug>`, a demo `plunge-<demo>` |
| Stop barrier | `$PLUNGE_HOME/stop-all`: while this file exists, `new` and `play` refuse (code `stopped`), nothing is linked, and background watchers exit; `stop` and `list` still work. Delete it to start again. |
| In each game | `.luaurc` (makes `require("@plunge")` and `require("@plunge-test")` work in `luau` and editors), `.plunge/` (`build/`, `test-build/`, `shots/`, `state.json`, `watch.pid`, `play.log`), `gen/`, `play/` (from `plunge share`; commit it) |

Tools are looked up on `PATH`, then where `plunge setup` recorded them, then in
`/Applications/Tern.app/Contents/MacOS`, `/opt/homebrew/bin`, `/usr/local/bin` and `~/.cargo/bin`.
