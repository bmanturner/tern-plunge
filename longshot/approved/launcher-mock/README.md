# Plunge launcher mock

A static-state mock of the launcher ("List and preview", `.impeccable/surfaces/games-launcher.md`), built as a
real Tern plugin (`pkg/`, id `plunge-launcher-mock`, block "Plunge") and rendered headless. It links, builds and
opens nothing: Enter, E and Esc show a one-line "would ..." toast in the caption row instead, and Ask your agent
says "Prompt copied" without touching the clipboard.

CRT glass covers the preview picture only (DESIGN.md's preset, `retro(1px·s 12 .3) crt(.25 .3 .3)`, its grid one
of the preview's virtual pixels), in every state that shows a preview; the channel-change blink plays inside that
glass. The list, pills, labels, logo, bezel and brick strip render crisp.

```sh
bash longshot/approved/launcher-mock/shots.sh   # runs scenarios/*.txt, writes shots/
```

Each shot is the launcher pane cropped from the light-theme window shot. Scale-4 panes are stored at half size
(1306×819, one CSS px per pixel; each virtual px is 4×4); `08-scale2.png` stays at full size. The script fails
if any shot reaches 4 MiB. The harness's dark-theme runs are not kept: the launcher draws only fixed colors, so
only Tern's chrome around the pane would differ.

| Shot | State |
| --- | --- |
| `shots/01-first-run.png` | First run, Plunge Dungeon focused, its title screen in the preview |
| `shots/02-focus-new.png` | "+ New game" focused, the four starters as thumbnails |
| `shots/03-new-starter.png` | After N: pick a starter (Platformer focused) |
| `shots/04-new-name.png` | Name entry, `moon-min` half typed, folder `~/Plunge/moon-min`, "Game here, code beside it.", Enter create |
| `shots/05-returning.png` | Returning user, Moon Miner focused, E edit shown |
| `shots/06-build-error.png` | Slime Garden failed to build: Replay Red badge on its row, `main.luau:42` and the message on two lines in the preview |
| `shots/07-agent-copied.png` | Ask your agent after Enter: copied, first lines of the prompt |
| `shots/08-scale2.png` | State 1 in a smaller pane, scale 2 |

## Synthetic data

The returning user's games are synthetic: "Moon Miner" (platformer starter), "Slime Garden" (top-down, with the
made-up error `main.luau:42: unknown field 'speeed'`) and "tiny-test" (tiny), with made-up play times. So are
the agent prompt and tutorial lines, which are first drafts.

## Keys

Up/Down move, Enter acts, N new game, E edit (own games), Esc back or close; on the name step, typing edits the
name and Backspace deletes. A broken game has nothing to play, so Enter on it does what E does: it would open its
code at the failing line (it never retries the build). Mouse: a click focuses a row and a second click acts as
Enter; every action pill and the Esc hint pill is clickable and does exactly what its key does. **F9 is mock-only**: it swaps the
first-run data for the returning user's (the bundle has no service to read real data from).

## Rasters

- `dungeon.png`, `platformer.png`, `chars.png`, `backgrounds.png`: Kenney "Tiny Dungeon" and "Pixel Platformer"
  packed tilemaps, unmodified (CC0, licenses beside them). The starter art, thumbnails, icons and the brick strip
  are drawn from their tiles in `pkg/art.luau`.
- `shot-dungeon.png`, `shot-platformer.png`, `shot-gallery.png`: 170×96 previews resampled from the demos' own
  headless screenshots by `make-previews.py`.

## Where the mock departs from the sketch

- The PLUNGE logo is white, not gold: the contract keeps the one gold for the focused row and key caps.
- "Esc close" (or "Esc back") sits as a hint pill at the bottom right, beside "↑↓ pick a game": four action pills
  do not fit the 178 px under the preview at 8 px.
- The CRT is on the preview only, not the whole launcher (the user's call). Crisp launcher text keeps SF Mono's own
  spacing (group labels and logo +1 px, as DESIGN.md). Text inside the preview sits under the CRT's 1 px grid, so
  there tracking rounds the 0.6 em advance to whole virtual pixels (5 px at 8 px, 4 px at 6 px) and every letter
  is sampled alike. The build error is two lines (where, then what): one line of 36 characters does not fit the
  170 px preview at that advance.
- The error badge is Replay Red (#b3362b) with white text; Heart Red failed contrast behind white.
- The arrow key cap is drawn as pixels, matching the art, rather than the font's thin ↑↓ glyph.
