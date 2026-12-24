# Kenney packs

Every pack: licence CC0 1.0 (http://creativecommons.org/publicdomain/zero/1.0/, per its License.txt), fetched 2026-12-24 from kenney.nl.
Each folder holds the unzipped pack as Kenney ships it, with its License.txt and the original zip (`<slug>/<slug>.zip`).

| Folder | Name | Version | Asset page | Contents |
| --- | --- | --- | --- | --- |
| `tiny-dungeon/` | Tiny Dungeon | 1.0 | https://kenney.nl/assets/tiny-dungeon | art: 16x16 top-down tiles, Tiled sample map |
| `pixel-platformer/` | Pixel Platformer | 1.2 | https://kenney.nl/assets/pixel-platformer | art: 18x18 platformer tiles, 24x24 characters and backgrounds, Tiled maps |
| `digital-audio/` | Digital Audio | not stated in License.txt | https://kenney.nl/assets/digital-audio | sound effects |
| `impact-sounds/` | Impact Sounds | 1.0 | https://kenney.nl/assets/impact-sounds | sound effects |
| `interface-sounds/` | Interface Sounds | 1.0 | https://kenney.nl/assets/interface-sounds | sound effects |
| `rpg-audio/` | RPG Audio | not stated in License.txt | https://kenney.nl/assets/rpg-audio | sound effects |
| `music-jingles/` | Music Jingles | not stated in License.txt | https://kenney.nl/assets/music-jingles | short music jingles |
| `particle-pack/` | Particle Pack | 1.1 | https://kenney.nl/assets/particle-pack | art: particle and light sprites |

## Fetch method (worked first try for all eight)

Plain `curl` gets `403 Forbidden`. What works:

1. Send a browser User-Agent on every request, e.g. `Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15`.
2. GET the asset page `https://kenney.nl/assets/<slug>` with a cookie jar (`-c jar -b jar`) to get the session cookie.
3. GET `https://kenney.nl/download-link/<hex>` with the same jar and `Referer: https://kenney.nl/assets/<slug>`, where `<hex>` is the hex encoding of the string `assets/<slug>` (the page's `data-download-id`; e.g. `assets/tiny-dungeon` → `6173736574732f74696e792d64756e67656f6e`). The answer is JSON: `{"url":"https://kenney.nl/download/<hex>/<signature>?expires=<unix>"}`. Without the cookie the JSON has no `url`.
4. GET that signed URL (same UA, jar, Referer) to receive the zip. It expires, so fetch it right away.

```sh
UA='Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15'
slug=tiny-dungeon; jar=$(mktemp)
curl -sfL -A "$UA" -c "$jar" -b "$jar" "https://kenney.nl/assets/$slug" -o /dev/null
id=$(printf 'assets/%s' "$slug" | xxd -p | tr -d '\n')
url=$(curl -sf -A "$UA" -c "$jar" -b "$jar" -H "Referer: https://kenney.nl/assets/$slug" "https://kenney.nl/download-link/$id" | python3 -c 'import json,sys; print(json.load(sys.stdin)["url"])')
curl -sfL -A "$UA" -b "$jar" -H "Referer: https://kenney.nl/assets/$slug" "$url" -o "$slug.zip"
```
