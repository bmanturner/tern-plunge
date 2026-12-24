# Demo: Plunge Platformer (`games/platformer`)

A one-level side-scrolling platformer on Kenney's Pixel Platformer pack (18 px tiles, 24 px characters,
the backgrounds sheet), at 320×180 virtual px scaled to the pane at a whole number, with the CRT filter on.
Run right through about five screens of grassland: pits, a step, spikes, three walkers, a moving platform
over a wide pit, a one-way cloud ledge in front of a wall too tall to jump, two ? blocks, 32 coins and two
checkpoints, to the flag. Block: **New Plunge Platformer** (plugin id `plunge-platformer`).

## How to play

- **Title**: Start, Settings. The best time shows top right.
- **Level**: three hearts (top left), the clock (top), coins (top right). Touching a walker from the side,
  spikes or falling into a pit costs a heart; you respawn at the last checkpoint sign you touched (the
  start until then). Landing on a walker stomps it (hold jump for a higher bounce). Jump into a ? block from
  below for a coin. Reach the flag pole to win; losing the last heart ends the run.
- **Win / Game over**: time, coins of 34, best time (and "New best!"); Play again (Try again), **Watch
  replay** (the run you just played, replayed exactly with a REPLAY pill, then back to this screen), Title.
- **Pause** (Escape / Start): Resume, Settings, Restart, Quit to title. A controller that disconnects mid-run
  pauses too.
- **Settings**: CRT filter on/off, Music and Sound volume (sliders). Saved, with the best time, by the save
  feature.

### Controls

| Action | Keys | Gamepad |
| --- | --- | --- |
| Run | ← → or A D | d-pad, left stick (analog: a half-tilted stick runs at half speed) |
| Jump (tap = short hop, hold = full height) | Space, Z, ↑, W | A |
| Menus | ↑ ↓ (W S) choose, ← → adjust, Enter / Space / Z select, Escape / X back | d-pad or stick, A, B |
| Pause | Escape, P | Start |
| Debug | F1 overlay and counters, F2 hitboxes, F3 pause, F4 single step | |

## Files

| File | What |
| --- | --- |
| `game.json` | block, images (`assets/pf_backdrop.png`, `assets/pf_chars_white.png`), the `assets` section (2 atlases, the map, 18 sounds), `helper: true` |
| `main.luau` | `require("./pf_game").new()` |
| `pf_game.luau` | config (actions, layers, physics, particles, save) and the scene list; `new({ start = "level" })` for tests |
| `scenes/pf_common.luau` | layers and colours, the run flow, settings, the map, the sky strips, menu helpers, particle effects |
| `scenes/pf_hero.luau` | the hero: spawn fields, state machine, run/jump controller |
| `scenes/pf_loading.luau`, `pf_title.luau`, `pf_settings.luau`, `pf_reel.luau`, `pf_play.luau`, `pf_pause.luau`, `pf_result.luau` | the scenes `loading`, `title`, `settings`, `reel`, `level`, `pause`, `win` / `over` |
| `maps/pf_level.tmx` | the level, hand-written TMX: 96×12 cells, layers `Ground` (collision), `Decor`, object layer `Spawns` |
| `atlases/pf_chars.json`, `atlases/pf_tiles.json` | frames and animations over Kenney's packed sheets (hero, walker; coins, flag, pole, hearts, …) |
| `platformer.css` | title, hints, banners, the REPLAY pill |
| `tests/platformer.test.luau` | game rules (headless) |
| `tests/playthrough.test.luau` | a scripted player from the title to the win screen, then its replay |
| `tests/0*.txt` | Tern scenarios: title, gameplay, settings (CRT off), pause, game over and its replay |

Art: `assets-src/kenney/pixel-platformer` (CC0, licence in `licenses/`). `pf_backdrop.png` is
`atlas.py crop` of the backgrounds sheet (the cloud-and-tree band and the haze below it, 96×48);
`pf_chars_white.png` is `atlas.py tint --mode fill '#ffffff'` of the characters sheet (the hit flash).

## Engine features, and where they are used

| # | Feature | Where |
| --- | --- | --- |
| 1 | Game loop | fixed 60 Hz steps (`pf_game.luau:40`); the clock counts steps (`pf_play.luau` `scene.step`, `self.time`); pause freezes the level under the pause scene |
| 2 | Scene tree | the moving platform's tiles and sprout are children of the lift (`pf_play.luau:49-51`); the pole pieces and the flag are children of the goal, the flag raised in parent space (`pf_play.luau:57-67`, `:249`) |
| 3 | Sprites | atlases `pf_chars`/`pf_tiles`; coin spin, walker walk, flag wave animations; `flipX` by direction, `flipY` on defeat/death, the white `flash` tint on a hit (`pf_play.luau:206`); animation speed follows run speed (`pf_hero.luau:92`) |
| 4 | Camera | follow with lerp 0.15, a 32×48 deadzone and an offset, clamped to the map (`pf_play.luau:369-370`); shake on hits and stomps (`:211`, `:229`); the title pans along the level (`pf_title.luau` `scene.step`) |
| 5 | Input | named actions over keys and pad (`pf_game.luau:24-33`); key-up variable jump `released("jump")` (`pf_hero.luau:77`), coyote time `body:coyote` (`:67`) and a 6-step jump buffer (`:63-76`) |
| 6 | Collision | `overlaps` for coins, walkers, checkpoints, `firstOverlap` for spikes and the goal (`pf_play.luau:281-314`); tile checks for walkers' ledges (`:328`) |
| 7 | Assets | the `assets` section in `game.json`; the loading scene preloads everything two per step (`pf_loading.luau:15`) |
| 8 | Scenes | loading, title, settings (push), reel, level, pause (push), win, over; dissolve on every switch (`fade`) |
| 9 | Tilemaps | `maps/pf_level.tmx` → `self:tilemap` with layer mapping and `collide` (`pf_common.luau:58-64`); objects spawn the world (`pf_play.luau:70-132`); ? blocks edited with `setTile` (`:151-163`); the map and its edits come back by themselves after a hot reload |
| 10 | Audio | sfx for jump, land, coin, bump, stomp, hurt, fall, checkpoint, respawn, flag and menus; title and level music, win and game-over jingles (`pf_title.luau`, `pf_play.luau:371`, `pf_result.luau`); volumes from settings (`pf_common.luau:44-48`) |
| 11 | HUD and menus | hearts bar, clock, coin group (`pf_play.luau:455-468`); menus with toggle and sliders (`pf_settings.luau`), result panel (`pf_result.luau`) |
| 12 | Tweens and timers | coin pop (`pf_play.luau:145`), flag raise (`:249`), checkpoint bounce (`:237`), the lift's looping yoyo (`:52`); the respawn timer (`:215`, made again after a reload at `:381`) |
| 13 | Particles | dust on jump and land (`pf_play.luau:405-410`), coin sparkle (`:146`), poof on stomp and respawn, confetti at the flag (`:251`); definitions `pf_common.luau` `PARTICLES` |
| 14 | Save | best time, best coins, runs, wins and the settings (`pf_game.luau` `save`, `pf_play.luau:258-278`, `pf_settings.luau`) |
| 15 | Replay | every run is recorded from its start (`pf_reel.luau`); Watch replay restarts and replays it (`pf_reel.luau`, `pf_result.luau`) |
| 16 | Agent playtesting | `tests/playthrough.test.luau`; the commands below |
| 17 | Debug tools | F1–F4 (feature default): hitbox overlay, counters, pause, single step |
| 18 | Post effects | CRT preset on by default with the settings switch (`pf_common.luau:45`); dissolve on scene switches and respawns (`pf_play.luau:187`); a brightness pulse on a hit (`:212`) |
| 19 | Animation states | hero idle / run / jump / fall / land / hurt (`pf_hero.luau:22-29`), a config machine for every "hero" entity (`pf_game.luau:50`), chosen each step by `hero.animate` (`pf_hero.luau:84`) |
| 20 | Physics | gravity and max fall (`pf_game.luau`), hero body with friction and air friction, walkers' bodies, the one-way ledge (`pf_play.luau:104`), the static one-way lift that carries the hero (`:44`) |
| 23 | 2.5D | the sky band as `planes:strips` with far rows slower than near ones (`pf_common.luau:69-79`, scrolled by `scrollSky`) |
| 24 | Gamepad | pad buttons and stick bindings, analog run speed (`pf_hero.luau:57-62`), button prompts by last device (`pf_title.luau` hud), pause on disconnect (`pf_play.luau:449`) |
| 25 | Hot reload | scenes keep state in plain fields (`self.map`, `self.sky`, `self.menu` are re-pointed at the restored map, strips and menu; the hero's machine comes from config); the level's `restored(state)` makes the one callback a snapshot cannot hold again, a pending respawn timer (`pf_play.luau:378-385`) |

Features 21 (pathfinding) and 22 (lighting) are in the dungeon demo.

### How Watch replay works

The title's Start (and Play again, Restart) goes through the one-step `reel` scene, which calls
`plunge.record(game, { every = 0 })`: the game restarts at the end of that step, the loading scene sees
`flow.next = "level"` and goes straight to the level, and every key from then on is recorded. Entering the
win or game-over screen stops the recording and keeps its data. Watch replay goes through `reel` again with
`plunge.replay(game, data)`: the same restart, the same steps, the recorded keys fed back (live keys are
ignored), and when the recording ends the game is live again, on the result screen it started from. If
something outside already records the game (`tools/play.py record`, a test), the reel plays on without a
recording of its own.

## Agent commands

`python3 tools/play.py platformer "<commands>"` runs the game headless (scene names: `loading`, `title`,
`settings`, `reel`, `level`, `pause`, `win`, `over`; actions: `left right up down jump confirm back pause`).

```sh
# Start a run and look at the hero after running right for two seconds.
python3 tools/play.py platformer "until scene=title 300; tap confirm; until scene=level 60; press right; steps 120; snapshot @hero"

# Jump: a held jump versus a tap (watch @hero.y), and the HUD.
python3 tools/play.py platformer "until scene=title 300; tap confirm; until scene=level 60; press jump; steps 20; snapshot @hero.y; frame hud"

# Lives, coins and time of the run so far.
python3 tools/play.py platformer "until scene=title 300; tap confirm; until scene=level 60; press right; steps 300; snapshot state.lives; snapshot state.coins; snapshot state.time"

# Run into the first pit until the game is over; then the result.
python3 tools/play.py platformer "until scene=title 300; tap confirm; until scene=level 60; press right; until scene=over 2000; snapshot state.result"

# Settings: switch the CRT filter off and read the saved settings.
python3 tools/play.py platformer "until scene=title 300; tap down; tap confirm; steps 2; tap confirm; steps 2; save"

# Sounds played so far.
python3 tools/play.py platformer "until scene=title 300; tap confirm; until scene=level 60; tap jump; steps 30; sounds"

# Record a run to a file and verify it replays exactly.
python3 tools/play.py platformer "seed 1; record 60; until scene=title 300; tap confirm; until scene=level 60; press right; steps 200; recording out/play/pf.json"
python3 tools/play.py platformer "replay out/play/pf.json; verify; snapshot @hero.x"
```

Useful paths: `@hero` (`x`, `y`, `vx`, `vy`, `stateName`, `body.grounded`, `dead`, `invuln`), `state.lives`,
`state.coins`, `state.time` (steps), `state.checkpoint`, `@lift.x`, `features.camera`, `features.save`.

## Tests

- `luau games/platformer/tests/platformer.test.luau`: jump height and the key-up cut, coyote time, the
  jump buffer, coins and the coin pop, ? blocks, stomping and getting hurt (respawn at the checkpoint),
  spikes, pits and game over, the moving platform carrying the hero, the one-way ledge, pause, the CRT
  setting and hot reload (position, state machine, a pending respawn).
- `luau games/platformer/tests/playthrough.test.luau`: a scripted player (it reads the state each step and
  presses keys: jump at pits, steps, walls, walkers and spikes; wait for the lift, ride it, step off) plays
  from the title to the win screen; the best time is saved; Watch replay ends on the same result.
- `tern plugin test dist/platformer` (via `python3 tools/test.py --only tern --game platformer`): the
  scenarios in `tests/*.txt`.
