# Demo: Plunge Dungeon

A short top-down dungeon run in Kenney's Tiny Dungeon tiles (16 px, 320×180 virtual pixels, whole-number
scale, CRT filter on by default). Grab the key, open the door, cross a dark crypt full of monsters that
hunt you down, and clear the vault to get out. Game folder: `games/dungeon/` (plugin `plunge-dungeon`,
block "Plunge Dungeon").

## How to play

Open the block (`New Plunge Dungeon` in the palette). The title flies low over the crypt's floor plan;
choose **Start**.

1. **Entry Hall** (lit, one screen, the approved mock's room): six coins, a slime, a spider guarding the
   key. The door in the top wall is locked: walk into it with the key.
2. **The Crypt** (dark, 640×384, the camera follows): your torch and the wall torches are the only
   light. Bats, ghosts, a slime and a spider chase you around the graves. Find the key in the far
   corner; a potion heals one heart.
3. **The Vault** (dark): the guardian and two bats. The double door opens once every monster is
   defeated; step through it to escape.

Monsters cost half a heart per touch (the guardian a whole one); after a hit you blink, safe for a
second. Zero hearts ends the run. The win screen shows your time, coins (of 25) and foes; the best time
and most coins are saved. Both end screens offer **Watch replay** (the whole run, played back exactly),
**Play again / Try again** and **Title**.

### Controls

| Action | Keys | Gamepad |
| --- | --- | --- |
| Move | arrows, WASD | d-pad, left stick |
| Attack (sword) | Space, Z, X | A, X |
| Menu select | Enter, Space, Z | A |
| Back | Backspace, Escape | B |
| Pause | Escape, P (also: focus lost, pad unplugged) | Start |
| Debug overlay, hitboxes, pause loop, single step | F1, F2, F3, F4 | |

**Settings** (title or pause menu): CRT filter on/off, Music and Effects volume sliders. They apply at
once and are saved.

## Files

| File | What |
| --- | --- |
| `main.luau` | the block's game: `require("./dg_game").new()` |
| `dg_game.luau` | config (size, actions, save defaults, audio), loading scene, scene modules, CRT preset |
| `scenes/dg_common.luau` | rooms, save defaults, settings menu, menu rebuild after hot reload, time format |
| `scenes/dg_title.luau` | title: mode-7 flyover, billboards, menu |
| `scenes/dg_level.luau` | the rooms: hero, sword, monsters, pickups, doors, lighting, recording |
| `scenes/dg_menus.luau` | pause, settings, win, game over |
| `scenes/dg_watch.luau` | replay viewer |
| `atlases/dgn.json`, `atlases/pix.json` | Tiny Dungeon frames and animations (+ the `flash` tint); Pixel Platformer hearts, coin, key |
| `maps/dg_room1.tmx` … `dg_room3.tmx` | hand-laid Tiled maps: layers Floor, Walls, Props (tiles) and Spawns (objects) |
| `assets/dg_floor.png` | the Crypt rendered to one texture, for the title's floor plane |
| `assets/dungeon_flash.png` | white silhouette copy of the Tiny Dungeon sheet (hit flash), made with `tools/atlas.py tint` |
| `dungeon.css` | logo, hint and replay pill styles |
| `tests/dg_rules.test.luau`, `tests/playthrough.test.luau` | unit tests and the start-to-end playthrough |
| `tests/0*.txt` | Tern scenarios: title, play, settings (CRT off), pause, game over + replay |

The white flash sheet is generated, not drawn:

```sh
python3 tools/atlas.py tint assets-src/kenney/tiny-dungeon/Tilemap/tilemap_packed.png --color '#ffffff' \
	--mode fill -o games/dungeon/assets/dungeon_flash.png
```

(the atlas already names it: `"tints": { "flash": "dungeon_flash" }` in `atlases/dgn.json`).

## Engine features and where the demo uses them

| # | Feature | Where |
| --- | --- | --- |
| 1 | Game loop | fixed 60 Hz steps (`dg_game.luau:18`); the pause menu is a pushed scene: the level stops stepping while the loop runs the menu (`dg_menus.luau`, pause); F3/F4 pause and single-step the loop itself |
| 2 | Scene tree | the sword and the torch are children of the hero (`dg_level.luau:170-171`), each monster's health pips are its children (`dg_level.luau:151`, `refreshPips` at 303) |
| 3 | Sprites | atlas animations (walk, monster idles, spinning coins), flip by direction (`dg_level.luau:286`, `:416`), hit-flash tint (`:314`, `:492`), the door's frame squashed by `sy` |
| 4 | Camera | follow with deadzone and map bounds (`dg_level.luau:646-647`), shake on hits (`:316`, `:493`, `:547`), `toScreen` for the ripple (`:496`) |
| 5 | Input | named actions over keys, pad buttons and stick directions (`dg_game.luau:27`), axes for walking (`dg_level.luau:266`), pressed edges for the sword and menus |
| 6 | Collision | map walls and props (`moveAndCollide`, `:294`), corner assist (`boxHitsTiles`, `:257`), pickups (`overlaps`, `:520`), monster contact (`firstOverlap`, `:513`), sword hits (`queryRect`, `:355`), the solid door entity |
| 7 | Assets | the generated manifest, preloaded two per step by the loading scene with a progress bar (`dg_game.luau:47`) |
| 8 | Scenes | loading → title → level (×3 rooms) → win / gameover → title; pause and settings pushed; watch |
| 9 | Tilemaps | `self:tilemap(map, { layers, collide, spawn })` (`dg_level.luau:645`): three tile layers into the floor layer, solid tiles for collision, the Spawns object layer spawning everything (`SPAWN`, `:159-236`) |
| 10 | Audio | title / level / win / lose music, effects for swing, hit, hurt, death, coin, key, potion, door, locked, stairs and menus; volumes from Settings |
| 11 | HUD and menus | hearts bar and coin/key pill (`dg_level.luau:740-746`), hints, title/pause/settings/result menus with toggles and sliders, result panels |
| 12 | Tweens and timers | pickup bob (`dg_level.luau:125`), sword sweep (`:342`), door opening (`:545`), the fall (`:477`), invulnerability and fall timers (`:505`, `:479`) |
| 13 | Particles | hit sparks, death poofs, hurt drops, coin/key sparkle, key glint emitter, torch embers (`dg_level.luau` `PARTICLES`, `:185`, `:234`); confetti and smoke on the end screens |
| 14 | Save | settings, best time, best coins, runs and wins (`dg_common.luau` `SAVE_DEFAULTS`, `finish` in `dg_level.luau:428`, settings in `dg_menus.luau`) |
| 15 | Replay | each run recorded from room 1's entry (`plunge.record`, `dg_level.luau:619`), played back with `plunge.replay` in a second game (`dg_watch.luau`) |
| 16 | Agent playtesting | `tests/playthrough.test.luau` (autopilot, start to win, replay check) and the commands below |
| 17 | Debug tools | F1–F4 (feature defaults): overlay with hitboxes, counters, pause, single step |
| 18 | Post effects | CRT preset by default with a Settings switch (`dg_game.luau:61`, `dg_common.luau` `applySettings`), damage pulse and ripple (`dg_level.luau:495-497`), dissolve on every `fade` scene switch |
| 21 | Pathfinding | monsters chase with `self.paths:find` under a shared per-tick node budget, re-planned every 30 ticks (`dg_level.luau:364-425`) |
| 22 | Lighting | per-room darkness (`dg_level.luau:626`, rooms in `dg_common.luau`), the hero's torch (`:171`), flickering wall torches (`:231`) |
| 23 | 2.5D | the title's mode-7 floor plane over `dg_floor.png` with billboard torches and monsters (`dg_title.luau`) |
| 24 | Gamepad | pad buttons and stick bindings (`dg_game.luau:27`), unplugging pauses (`dg_level.luau:725`) |
| 25 | Hot reload | scene state in plain fields; `restored(state)` re-points the map the tilemap feature brought back and rebuilds the path budget and timers (`dg_level.luau:672`), menus (`dg_common.luau` `M.menu`), the title's plane; the viewer returns to its result screen |

### Replays inside the game

A replay takes over the game it runs on and starts with a `game:restore`, which cannot run inside a
step. So the viewer builds a second game from the same definitions (`dg_game.new`), runs
`plunge.replay(ghost, data)` on it, steps it once per step of the real game and draws its canvas layers
(camera, lighting and particles already applied) into its own. The replayed game's `play` lines are
passed on, so the replay is heard too. The recording is asked for with `from = "here"` in room 1's
`enter` (it starts at the end of that first step), after the level forgets keys still held from the
title. A game rebuilt by a hot reload records the rest of the run from its `restored`; the viewer's own
game (`dg_game.new({ viewer = true })`) never records. `tests/playthrough.test.luau` checks that the
replay ends in the same room, at the same step and the same hero position as the run.

## Agent commands

`tools/play.py` runs the game without Tern (one JSON object per line; see [agents](agents.md)). The
game starts on the loading screen; the menus need `confirm`.

```sh
# Reach the title, start a run, look at the hero and the HUD
python3 tools/play.py dungeon "until scene=title 300; tap confirm; until scene=level 10; snapshot @hero; frame hud"

# Walk right for half a second and read the coins and position
python3 tools/play.py dungeon "until scene=title 300; tap confirm; steps 2; press right; steps 30; release right; snapshot state.coins; snapshot @hero.x"

# Swing the sword and see the sounds it made
python3 tools/play.py dungeon "until scene=title 300; tap confirm; steps 2; tap attack; steps 5; sounds"

# Pause, then open Settings from the pause menu and switch the CRT filter off
python3 tools/play.py dungeon "until scene=title 300; tap confirm; steps 2; tap pause; steps 2; press down; steps 1; release down; tap confirm; steps 2; tap confirm; steps 2; frame filter; save"

# Monsters: where they are and whether they chase
python3 tools/play.py dungeon "until scene=title 300; tap confirm; steps 120; snapshot entities"

# Record a run and verify it replays exactly
python3 tools/play.py dungeon "seed 3; record 1; until scene=title 300; tap confirm; steps 2; press left; steps 60; release left; steps 30; recording out/play/dungeon.json"
python3 tools/play.py dungeon "replay out/play/dungeon.json; verify"
```

`snapshot state.*` reads the top scene's fields: `room`, `hp` (half hearts), `coins`, `keys`, `time`
(steps), `kills`, `invuln`, `dying`, `hint`. Entities: `@hero`, `@enemy` (the first monster), `@door`,
`@coin`, `@key`. A recording made with `record` covers the whole game from the loading screen; the game's
own in-run recording stays off while the tool records.

## Tests

- `luau games/dungeon/tests/dg_rules.test.luau` (after `python3 tools/build.py --gen dungeon`): room
  contents, walking and walls, pickups, the locked door and the next room, sword hits and pips, contact
  damage and the safe second, potions, game over and its replay item, the vault door, pause, the CRT
  setting saved and loaded, hot reload into a new game.
- `luau games/dungeon/tests/playthrough.test.luau`: the autopilot plays from the title to the win
  screen, the save holds the best time and coins, and Watch replay ends where the run ended.
- `tern plugin test dist/dungeon` (through `python3 tools/test.py --only tern --game dungeon`): the five
  scenarios, with shots `title`, `level`, `settings-crt-off`, `level-crt-off`, `pause`, `gameover`,
  `replay`.

## Art and sound

Kenney (CC0): Tiny Dungeon (map tiles, hero, monsters, sword, potion, doors), Pixel Platformer (hearts,
coin, key), Music Jingles (8-bit: `jingles_NES00` title, `NES13` level, `NES05` win, `NES11` game
over), RPG Audio, Impact Sounds, Digital Audio and Interface Sounds (effects). Licenses ship in
`licenses/` and `sounds/`.
