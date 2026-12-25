# Your first game in 10 minutes

You'll make a little platformer, change how it plays while it runs, add a coin, and check it all with a
test. You need Plunge set up first: `bin/plunge setup` and the `PATH` line it prints (see the
[README](../README.md#try-it)).

## 1. Make a game

Two ways in; both end with the game running and its `main.luau` open.

**From the launcher.** Open Tern's command palette (⌘K) and pick **New Plunge block**. Press **N**, pick
**Platformer**, type a name (say *Moon Miner*) and press **Enter**. The game opens in place with
`main.luau` beside it. It lives in your games folder, `~/Plunge/moon-miner` unless you moved it
(`plunge setup` prints the folder; `plunge config games-dir` moves it).

**From a shell.** `plunge new` makes the game in the current folder, so `cd` to wherever you keep code
first. (The games folder is only where the launcher puts games; `plunge list` finds yours in both places.)

```
$ plunge new "Moon Miner" --starter platformer
Made Moon Miner in ./moon-miner (platformer starter).
Next: plunge play moon-miner   then edit ./moon-miner/main.luau
```

Then build it, link it into Tern and keep watching for saves. Leave this running:

```
$ plunge play moon-miner
Building Moon Miner…
Built Moon Miner in 0.2s, linked as plunge-moon-miner.
Open it in Tern: ⌘K → New Moon Miner block
Watching ./moon-miner for saves. Ctrl-C stops watching; the game stays linked.
```

Do what it says: ⌘K → **New Moon Miner block**. Then open `moon-miner/main.luau` in your editor.
Want your shell back? `plunge play moon-miner --detach` watches in the background (its log is
`moon-miner/.plunge/play.log`).

Other starters: `blank` (one sprite, the smallest game), `topdown` (walk a room, open a chest) and `tiny`
(160×90 pixels, 16 colors). With no `--starter` you get `blank`.

## 2. Play it

Run with ← → (or A/D), jump with Space (a tap is a short hop). Grab the coins, jump on the blue walker,
reach the flag. R starts over.

The game pauses when its pane loses focus, so clicking into your editor shows a small "paused" pill. Click
the game to carry on.

## 3. Change a number

Near the top of `main.luau`:

```lua
local RUN = 100 -- pixels per second
```

Make it `160` and save. The game rebuilds (in the shell you'll see `rebuilt (0.3s)`) and reloads where you
were: same spot, same coins, faster feet. That's the whole loop: change, save, play on.
A save that doesn't change the game (a test file, a comment) logs `rebuilt, package unchanged` and
doesn't reload it.

If a save breaks the build, the game keeps running its last good version and `plunge play` says where:

```
18:09:11  main.luau:15: Expected identifier when parsing expression, got 'local'  (fix it and save)
```

The launcher marks the game's row and shows the error in its preview (Enter then opens the code at that
line); `plunge list` shows it too.

## 4. Add a coin

The level is drawn as text in `level.luau`, in the same folder. Each `c` is a coin, `@` is where you
start. Put a coin between the start and the sign: change the row with the `@`

```lua
	"..@..s.......ccc.e........t.............t....|..",
```

to

```lua
	"..@.cs.......ccc.e........t.............t....|..",
```

Save, then press R: new things appear when the level starts over.

## 5. Test it

The starter came with tests that play the game without a window. Run them:

```
$ plunge test moon-miner
✓ analyze  4 file(s)
✗ unit tests/platformer.test.luau  exit 1
    FAIL coins add up: ./tests/platformer.test.luau:54: expected 11, got 12
    6 passed, 1 failed
    ...
✓ build  built
  running 1 scenario(s) headless…
✓ tern  1 scenario(s), 1 shot(s) (+ dark-theme copies)
plunge: 1 of 4 step(s) failed: unit tests/platformer.test.luau
```

A failure, and a good one: the test counts the coins and you just added one. Open
`tests/platformer.test.luau`, change the `11` on line 54 to `12`, and run it again:

```
$ plunge test moon-miner
✓ analyze  4 file(s)
✓ unit tests/platformer.test.luau  7 passed, 0 failed
✓ build  built
  running 1 scenario(s) headless…
✓ tern  1 scenario(s), 1 shot(s) (+ dark-theme copies)
Shots: ./moon-miner/.plunge/shots/play/play.png
All green. Next: plunge play moon-miner
```

The shot is a screenshot from the headless run (a dark-theme `play-dark.png` sits beside it): a quick look
without playing. Green means the game opens and runs; the rules your game should keep live in
`tests/platformer.test.luau`.

That's your game, changed, tested and running. Ten minutes.

## Next

- Try `JUMP` (330) in `main.luau`. `plunge test` will notice: a test checks the jump is about three tiles
  high. Change the test to match what you like.
- Read the rest of `main.luau` and `level.luau`. They're short, and the comments teach.
- Make another game from a different starter: `plunge new "Slime Garden" --starter topdown`. A good
  first number to change in each, and the test that will notice:

  | Starter | In `main.luau` | Pinned by |
  | --- | --- | --- |
  | `blank` | `SPEED = 90` (walk speed), `SKY` (the background color) | `tests/blank.test.luau` (the alien walks 90 px in a second) |
  | `topdown` | `SPEED = 70`, `SLIME_SPEED = 28`, `CHEST_POINTS = 5` | `tests/topdown.test.luau` (walk distance, score) |
  | `tiny` | `RUN = 60`, `JUMP = 190`; colors come from `plunge.palettes.tiny` ([the 16 colors](engine/tiny.md)) | `tests/tiny.test.luau` (run distance, jump height, firefly count) |

  A red test after a change you meant is fine: update the number in the test to what you like.
- Let your agent help: `plunge prompt` prints a prompt for it (in the launcher: **Ask your agent** copies
  it).
- The engine guides: [core](engine/core.md) first, then [sprites](engine/sprites.md),
  [physics](engine/physics.md), [HUD](engine/hud.md), [tilemaps](engine/tilemaps.md) and the rest of
  [docs/engine/](engine/). Every command: [the `plunge` command](cli.md).
- Done for now? `plunge stop moon-miner` unlinks the game; `plunge play moon-miner` brings it back.

Sound and gamepads need Rust's `cargo` when you run `plunge setup` (`plunge doctor` tells you). Without it
everything still works, just silently.
