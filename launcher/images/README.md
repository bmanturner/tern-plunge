# Launcher rasters: where each one comes from

Every PNG here ships in the launcher package (`tools/launcher_build.py` copies this folder's `.png` and `.txt`
files to the package root; `launcher/plugin.toml` declares the PNGs). Starter thumbnails, starter scenes,
caption icons, the brick strip and the pixel key caps are not files: `launcher/art.luau` and `launcher/ui.luau`
draw them from tiles of the four tilemaps below.

| File | Size | Source | License |
| --- | --- | --- | --- |
| `dungeon.png` | 192×176 | Kenney "Tiny Dungeon" 1.0, `assets-src/kenney/tiny-dungeon/Tilemap/tilemap_packed.png`, byte-identical | CC0 (`tiny-dungeon-License.txt`) |
| `platformer.png` | 360×162 | Kenney "Pixel Platformer" 1.2, `assets-src/kenney/pixel-platformer/Tilemap/tilemap_packed.png`, byte-identical | CC0 (`pixel-platformer-License.txt`) |
| `chars.png` | 216×72 | Kenney "Pixel Platformer" 1.2, `Tilemap/tilemap-characters_packed.png`, byte-identical | CC0 (`pixel-platformer-License.txt`) |
| `backgrounds.png` | 192×72 | Kenney "Pixel Platformer" 1.2, `Tilemap/tilemap-backgrounds_packed.png`, byte-identical | CC0 (`pixel-platformer-License.txt`) |
| `shot-dungeon.png` | 170×96 | The dungeon demo's own headless title screenshot, cropped to its picture and resampled by `longshot/approved/launcher-mock/make-previews.py` | Project's own (MIT); the art in it is Tiny Dungeon (CC0) |
| `shot-platformer.png` | 170×96 | The platformer demo's own headless title screenshot, same script | Project's own (MIT); the art in it is Pixel Platformer (CC0) |
| `shot-gallery.png` | 170×96 | The feature gallery's own headless menu screenshot, same script | Project's own (MIT); the art in it is Kenney CC0 |

The three previews are rebuilt by running `make-previews.py` from the repo root after the demos' review shots
and gallery scenarios have written `out/review/` and `out/tern/gallery/`, then copying the results here. The
script uses Pillow, a one-off authoring step outside the shipped Python 3.9 stdlib tooling.
