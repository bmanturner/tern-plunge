You're helping me make a small game with Plunge: pixel games that run in a Tern pane.
1. plunge new NAME
2. plunge play NAME
3. edit main.luau; it reloads
4. plunge test NAME
Keep it small enough to finish.

The details:

- `plunge` is `{{plunge}}` (use that path if `plunge` isn't on PATH). Every command takes `--json`.
- `plunge new "Moon Miner" --starter blank|topdown|platformer|tiny` makes `./moon-miner`. Pick the starter
  closest to the idea; read its `main.luau` first, it's short and the comments teach.
- Run `plunge play NAME --detach` so you aren't blocked: it builds, links the game into Tern and rebuilds on
  every save in the background. I open it with ⌘K → New NAME block. `plunge stop NAME` unlinks it.
- After an edit, `plunge list --json` shows each game's `status` and the first build `error`
  (`file`, `line`, `message`); `.plunge/play.log` has the watcher's log. Fix errors before moving on.
- `plunge test NAME` runs `luau-analyze`, the `tests/*.test.luau` files and the `tests/*.txt` Tern
  scenarios headless; screenshots land in `NAME/.plunge/shots/`. Look at them. Add a test for each rule
  you add.
- Engine: `require("@plunge")`. Guides: `{{docs}}/engine/` (start with `core.md`, then the page for what you
  need: `sprites.md`, `input.md`, `hud.md`, `physics.md`, `tilemaps.md`, `audio.md`…). The demos in
  `{{repo}}/games/` show bigger games. Tests drive the game without Tern through `plunge.headless`
  (`{{docs}}/engine/loop.md`).
- Game code runs in Tern's UI sandbox: no `print`, `os`, `setmetatable`, `coroutine`, `loadstring`. Colors
  are `"#rrggbb"` hex strings. Keep `t.guard(game)` in the tests; it fails on those for you.
- Small steps: one change, save, check the status or a test, then the next. Ask me before adding scope.
