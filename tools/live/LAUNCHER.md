# The launcher live session (for the reviewer)

```
python3 tools/live/live.py --game launcher --block Plunge --measure launcher [--wait S]
tools/live/when_idle.sh launcher Plunge launcher            # the same, waiting for the start gate
python3 tools/live/live.py --game launcher --block Plunge --dry-run   # open the launcher, close it, nothing else
```

Proves brief criterion 4 in the user's real Tern: Enter on a demo (the pane becomes the game, closing it brings
the launcher back) and New game (the game opens with `main.luau` beside it, an edit is saved, the game reloads
keeping its state). Everything the bench/demo sessions do stays, in the same order; this lists what launcher
mode adds or changes. Function names are in `tools/live/live.py` unless marked `measure:`
(`tools/live/measures/launcher.py`). Launcher-side guards (local-host-only polling, requests acted on only by
the window that owns the target pane, `data-listed-fresh`) live in `launcher/`.

## Before the gate (no live side effect)

1. Lock, quota check (`Quota`: quota.json's `max`, never above `QUOTA_MAX` = 8; the `firstJob` record is kept).
2. `Session.freeze_repo`: `git ls-files -co --exclude-standard` copied into `out/live/<run>/repo`. Any symlink
   stops the run here (the repo has none; the copy never reaches outside itself). The copy must hold `bin/plunge`, the builders, the
   blank starter, the dungeon demo and `tools/live/measures/<measure>.py` (the measure is loaded from this copy,
   never from the working tree). Ignored files (`helper/target/`, `out/`, `.luaurc`, `gen/`) are not copied, so
   no package built from the copy ships the audio helper.
3. `Session.prepare_launcher`, all from the frozen copy:
   - `tools/launcher_build.py --id plunge-dev --settings @launcher-settings.json` with `idBase plunge-dev`,
     `plungeHome out/live/<run>/plunge-home`, `gamesDir out/live/<run>/games`, `recordCopy true`, the frozen
     `bin/plunge` and this Python (`Session.launcher_settings`); `Session.check_launcher_settings` reads the
     built `settings.luau` back and refuses any difference, or a home/games folder outside the run directory.
   - `tools/build.py dungeon --id plunge-dev-dungeon --max-gain 0` into `<plunge-home>/builds/plunge-dev-dungeon`
     (where the CLI keeps demo builds, so the launcher sees it linked and Enter never rebuilds it);
     `check_gain_cap(…, 0)`.
   - the game's name `live<4 hex>` (its own slug; id `plunge-dev-live<4 hex>`, block `….game`, file
     `<games>/live<4 hex>/main.luau`).

## Start gate, then the session (`Session.run`)

Unchanged: idle >= 300 s and unlocked (display wake rule), app pid, `tern ls` before, `tern inspect` before.

4. Link check: `dev_links()` (catalog + plugins folder) must hold no `plunge-dev*` id at all; else abort
   before the quota is touched.
5. `Session.check_plugin_data`: records the `plunge-dev*` folders in
   `~/Library/Application Support/Tern/plugin-data`; refuses a `gamesDir` pinned in `plunge-dev/kv.json`.
6. Quota reserved; link `plunge-dev-dungeon`, then `plunge-dev` (each id added to `link_tried` before its link).
   Right after the demo's link, `Session.observe` must read its link (`<id>.path` or symlink in the plugins
   folder) pointing at this run's exact demo build, else the session stops before the launcher is linked.
7. `Session.check_cli_view`: both links (`plunge-dev` → `<run>/pkg`, `plunge-dev-dungeon` → its build) must be
   observed pointing at this run's packages; a missing, unreadable or different target stops the session before
   the window opens. Then the frozen `plunge list --all --json` with the session's environment must report the
   run's games folder, no games, and the demo linked under `plunge-dev-dungeon.dungeon`.
8. Window launch, socket, single new process, our client, first-state gate, palette `"New Plunge"` + Enter,
   block gate (`plunge-dev.launcher`), "exactly our shell and block": unchanged. The shell is recorded in
   `Session.own` (`record_own`) the moment the shell gate passes, the launcher the moment its identity is
   verified, both before the "exactly two panes" check, so an abort there still closes them (and only them).
   Local block ids hidden in our window's listing at that moment are recorded as `base_hidden` (never touched).

## The measure (`measure:measure`)

Every control command goes through `Session.ctl` (focus, prompt, idle/lock before input). Waits for new panes
use `Session.await_panes` (reads only: `state` and `tern ls --window`).

- (a) `.lc-root[data-loaded='1']`, `[data-listed-fresh='1']` (a list fetched by this run's CLI, never a cached
  one), `[data-v='home:dungeon']`.
- (b) `measure:step_demo`: Enter. Within 30 s a new local pane of our session in the launcher's tab with block
  kind `plunge-dev-dungeon.dungeon` is recorded as ours (`Session.adopt`, log `pane-ours`); the window must
  focus it and its active tab must show it and not the launcher (`state.panes`). The demo package must be
  unchanged and silent. `pane_gate([shell, demo], optional=[launcher])`; where the launcher sits is reported
  (`tab`/`hidden`/`unlisted`). The demo's stage loads; `Session.close_own(demo)` closes it by id; within 10 s the
  launcher must be focused and shown again; `pane_gate([shell, launcher])`.
- (c) `measure:step_new`: `n` → `starter:blank` → Enter → `name:` → `type "live…"` → `name:live…` → Enter.
  Within 120 s: the game block `plunge-dev-live….game` and a file block, both new, in our session and the
  launcher's tab, both shown, the launcher not; each recorded as it appears. The file block is ours only when
  its own listing entry (that pane id's own fields) names the exact canonical path of `main.luau`
  (`file_matches`); a title or basename never counts, so an unproven file pane is an unexpected pane. The
  game's build must be silent, and `observe_game` must read the game id linked to its own build in our games
  folder (else the session stops before any input to the game). `pane_gate([shell, game, file], optional=[launcher])`.
- (d) `measure:step_edit`: `Session.focus_pane(game)` unless focused; the stage loads; the HUD shows
  `Hi from live…!`; `main.luau` must still be the blank starter (HUD line, spawn at 160,84) and `state.json` a
  finished build. ArrowRight held 3 × 0.4 s. Idle gate, then the HUD line is rewritten on disk to print
  `LIVE-<name> x=… y=…` (type-checks with luau-analyze). Within 60 s `state.json` shows status ok with a later
  `builtAt`; within 30 s the HUD shows the readout; `pane_gate` again (same game pane id, tab and kind). Pass: y
  on the spawn row, x >= 190 (spawn + 30): the moved alien survived the reload; one more hold must move it.
- (e) `measure:step_placement`: `close_own(game)`; within 10 s the launcher must be focused and shown with the
  file block still shown beside it, the game gone; `pane_gate([shell, launcher, file])`; then the launcher's
  stage must report `[data-placement='beside']` (its window half moved the file block to the game's right, as
  the headless scenarios read after the game closes). Pane geometry is not compared: `state.panes` gives sizes,
  not positions.

Any unknown local pane, listed in a tab or hidden in the listing, still unmatched after `GRACE_S` (3 s) stops the
session (`await_panes` never returns while one is pending); `pane_gate` stops on any local pane not verified as
ours.

Focus and close by id (`Session._own_command`, used by `focus_pane` and `close_own`): idle/lock, the focused pane
must be ours, a fresh ownership check, the prompt gate, then idle/lock **again** right before `tern focus` /
`tern close`.

## Teardown (`Session.cleanup`)

Each obligation runs in its own `_stage`: an exception in one never skips the next.

1. `Session.raise_barrier` — first of all: `<plunge-home>/stop-all`. The frozen CLI then refuses `new` and
   `play` (code `stopped`), never links (`Tern.ensure_linked`), and running watchers exit at their next poll
   (`tools/plunge_cli`, docs/cli.md "Files and environment").
2. Success: `close_ours` closes `own_close_order()`: our open panes newest first (after the measure: the file,
   then the launcher), our shell last, each after idle/lock, a fresh listing check (with up to 3 s for a pane an `over`
   block hid to come back), the prompt gate and idle/lock again right before the close; then `quit`.
   Abort: only `quit` (or terminate our own child), then `close_after_exit` closes the same list by id under our
   window key, listing again before each pane; anything not verifiably ours is left and reported.
3. No `plunge stop` (it unlinks by its own rules, e.g. every demo id linked to `<home>/builds/<id>`): the barrier
   ends watchers, and `Session.stop_processes` handles the rest. Candidates come from the watchers' pid files
   and `pgrep -f <frozen bin/plunge>`; `Session.classify` accepts only the exact command line
   `<this Python> <frozen bin/plunge> <play|_watch|new|list> …` (`ps -o args=`, split on spaces; this Python is
   `sys.executable`, its real path, or what `ps` shows for this very process), with `play`/`_watch` on a folder
   inside our games folder (or `play --demo <demo>`). Each is checked again right before its signal (SIGTERM,
   then SIGKILL). Any other command line naming our frozen CLI is reported as ambiguous and never signalled.
   `Session.process_args` tells "gone" (`ps` exit 1, nothing printed) from "inspection failed" (anything else):
   a candidate `ps` could not inspect is `unresolved`, reported, never signalled and never taken for absent.
4. `Session.unlink_owned_all`: one stage per owned id (`owned_links`: the game id → `<games>/<slug>/.plunge/build`,
   `plunge-dev-dungeon` → its frozen build, `plunge-dev` → `<run>/pkg`; the launcher last). `unlink_owned` reads
   the id's link (`link_target`: `<id>.path` or symlink) and unlinks only when it points at that exact path;
   a link elsewhere, an installed folder, or a catalog entry without a link is left and reported.
5. Wait `RECHECK_S` (8 s), `stop_processes` again, `unlink_owned_all` again: an owned id relinked meanwhile is
   unlinked and reported as "relinked after the cleanup".
6. `Session.link_after`: no owned id may be listed (catalog + plugins folder). Any other `plunge-dev*` id is
   reported in `dev_ids_not_ours` and never touched.
7. Leftovers, client gone, app pid: unchanged. `Session.ids_changed` compares every session/tab/pane id of the
   default listing before and after: ids gone that were there, and new ids not ours, are reported (never
   repaired).
8. `Session.remove_plugin_data`: only when every owned id is unlinked and our window is gone; removes the data
   folders, absent before the first link, of ids in `observed`: ids actually seen linked to this run's own
   package (`Session.observe` after each of our links, `observe_game` once the new game is open, and
   `unlink_owned` when the target matched). The predetermined game id alone proves nothing; any other new
   `plunge-dev*` folder is left and reported (`not_ours`).

`report.json` gains `launcher` (paths, ids, name), `own_panes` (every pane recorded as ours, with role, kind,
identity, session, tab, closed) and the measure's `demo`/`new`/`edit`/`placement` sections; `facts` gains `barrier`,
`processes`, `processes_after` (each with `signalled`, `left`, `ambiguous`, `unresolved`), `unlinked`, `unlinked_again`,
`dev_ids_not_ours`, `ids_changed` and `plugin_data_removed`.

The CLI's `Tern.linked(id, folder)` now counts a link only when its target can be read and is that folder
(an unreadable target used to count as a match).

## Not verified offline

- The daemon's JSON for a block opened `over` another (where the parked launcher appears): the gates accept it
  listed in a tab, hidden anywhere in the listing, or not listed; the check that matters is `state.panes`.
- Whether `state.panes` in a real window lists the active tab's panes by the same ids as `tern ls` (it does in
  `tern serve`).
- Whether the daemon's listing of a file block carries its path in the block's own fields. If it does not, the
  New flow stops with "unexpected pane" (fail closed) and the file pane is left open for the user.
- Whether a plugin reload mid-session (the watcher linking the new game) writes a line the prompt gate matches
  (`install`, `dialog`, …); if it does, the session aborts safely.
- `ids_changed` fails the run on any id change anywhere in the default listing during the session (a plugin
  that opens panes by itself would trip it).
