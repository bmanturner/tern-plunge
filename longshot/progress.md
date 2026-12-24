# Plunge for tinkerers: progress

Fire's record for the second job (brief of 2026-12-24). The first job's log: `git show 26a7331:longshot/progress.md`.
A fresh session resumes from this file, `brief.md`, `checklist.md` and the contract `docs/design/tinkerers.md`.

## Status

Cycle 1 (foundations) in progress.

- Run started 2026-12-24 17:30. Credential checks: `git ls-remote origin` OK; `cargo 1.100.1` OK; `luau` at
  `/opt/homebrew/bin/luau` (it has no `--version` flag; `which luau` is the check).
- **`tern --version` changed: 1.0.3 at hand-over → `tern 1.0.4 (9f6b5a5)` at start.** Reran
  `python3 tools/test.py`: ALL PASSED (79.7 s), so staged loading, timers and scenarios still hold.
- Live quota reset: `out/live/quota.json` max 8, used 0 (the first job's 5 of 20 kept under `firstJob`).
- User's plugin list at start (for sandbox checks): chirp, omp-stretch, segfight, tern-agent-scheduler,
  tern-puppet-league, tern-rss (all ready); `python3 tools/sandbox.py --snapshot` records it,
  `--check-user` compares.
- `caffeinate -i` runs while working.

## Plan (cycles)

1. **Foundations** (parallel): contract `docs/design/tinkerers.md` (done); `tools/sandbox.py` (done);
   `LICENSE` (done); build for a game anywhere + `@plunge` alias + in-place output; engine: pause on focus
   loss, tiny palette, silent without helper; CLI `bin/plunge` with unit tests; four starters; launcher
   plugin from the mock.
2. **Integration**: `tools/test.py` steps (CLI, starters, launcher); fresh-clone script in the sandbox
   (with and without cargo); launcher headless scenarios for every state and flow; docs (README, tutorial,
   CLI reference, agent prompt, American English pass).
3. **Reviews**: impeccable finish review of the launcher (one fix round); newcomer test rounds (≤4) and
   the agent-prompt test.
4. **Live**: real-window session(s) per the brief (reviewed script first).
5. **Final report.**

## Checklist items applied

- Cycle 1: sandbox for anything that links (wrote `tools/sandbox.py`: env built from nothing, tool-link
  PATH so `--no-cargo` really hides cargo; verified link/unlink there and the user's list unchanged);
  builtin set for UI-bundle code (launcher agent told to read `longshot/spikes/globals/FINDINGS.md`; lint
  covers shipped Luau); shared lifecycle defined first (launcher save/resume across reload, watcher
  outliving reloads, all in the contract); Tern manual only as design source; American English; headless
  scenarios wait out the one-time package reload; docs checked before claiming a missing API
  (`cx.hosts:send` long-poll for host → window, found in `reference/api-window`).

## Choices made alone (for the user's review)

- Engine require in user games: `require("@plunge")` through a `.luaurc` alias that plunge writes (absolute
  path into the repo, regenerated when stale, git-ignored in the game). Verified with the luau CLI and
  luau-analyze. In-repo games keep relative requires.
- Plunge home `~/.config/plunge` (`PLUNGE_HOME`): settings, the games registry, and the builds of the
  launcher and demos (so `git clean` in the repo can't break linked plugins).
- `plunge setup` links the launcher **and the three demos**, so Enter on a demo opens at once with no reload.
- Launcher source at `launcher/` (the surface file said `games/launcher`; `games/` holds engine games).
- Ids: `PLUNGE_ID` base (`plunge` → `plunge`, `plunge-<slug>`, `plunge-<demo>`; live: `plunge-dev…`).
- Game names: slug of 1–20 characters (plugin ids are capped at 32, and `plunge-dev-` takes 11).

## CLI additions beyond the approved seven (for the user's review)

- `plunge prompt` (the agent prompt), `plunge config [KEY [VALUE]]` (games folder), `plunge play --demo NAME`,
  `--json` on every command, `play --once/--detach/--no-open`, `stop --demo/--all`, `test --no-tern`,
  `list --all`.

## Taste for the user to look at (nothing waits on it)

(filled as made: starter content and art, the tiny palette, tutorial wording, the agent prompt)

## Needs the user

(none)
