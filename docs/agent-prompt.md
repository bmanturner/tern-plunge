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
  scenarios headless; shots land in `NAME/.plunge/shots/<scenario>/<shot>.png` (and `<shot>-dark.png`).
  Look at them. Add a test for each rule you add.
- Unit tests: `local t = require("@plunge-test")` (`{{repo}}/engine/tests/testkit.luau`): `t.test(name, fn)`,
  `t.eq(a, b)`, `t.near(a, b, eps)`, `t.truthy(v)`, `t.errors(fn, text)`, `t.guard(game)`, then `t.done()`.
  They drive the game without Tern through `plunge.headless` (`{{docs}}/engine/loop.md`).
- Scenarios (`tests/*.txt`): commands in `tern docs scripts/harness` (`key ArrowUp`, `keydown`/`keyup`,
  `wait 500`, `expect-node`, `shot NAME`); copy the starter's. Wait on something that survives your edits
  (`[data-tick]`), not on exact text or positions.
- Engine: `require("@plunge")`. Guides in `{{docs}}/engine/`: `core.md` (games, scenes, entities; plain
  colored boxes need no art: an entity with `rect = { w, h, fill }`),
  `sprites.md` (pictures and animation), `input.md` (keys and actions), `collision.md` (did things touch:
  `self:firstOverlap(a, "tag")`, `self:overlaps` lists), `physics.md` (gravity and platforms),
  `tilemaps.md` (levels from tiles), `hud.md` (text over game), `audio.md` (sounds and music). The demos
  in `{{repo}}/games/` show bigger games.
- Game code runs in Tern's UI sandbox: no `print`, `os`, `setmetatable`, `coroutine`, `loadstring`. Colors
  are `"#rrggbb"` hex strings. Keep `t.guard(game)` in the tests; it fails on those for you.
- Small steps: one change, save, check the status or a test, then the next. Ask me before adding scope.
