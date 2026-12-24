#!/bin/bash
# Runs the eight launcher-mock scenarios headless and crops the launcher pane out of each light-theme window
# shot into shots/ (the launcher draws no theme-dependent colors, so the harness's dark runs are skipped).
# Scale-4 panes are stored at half size (one CSS px per pixel), so every shot stays under 4 MiB.
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
tern plugin test pkg scenarios --out "$out" >"$out/log.txt" 2>&1 || { tail -40 "$out/log.txt"; exit 1; }
mkdir -p shots
OUT="$out" python3 - <<'PY'
import glob, json, os
from PIL import Image
out = os.environ["OUT"]
for scen in sorted(glob.glob("scenarios/*.txt")):
    name = os.path.basename(scen)[:-4]
    shot = name[3:]
    layout = json.load(open(f"{out}/{name}/{shot}.layout.json"))
    k = layout["viewport"]["deviceScaleFactor"]
    x, y, w, h = next(e["rect"] for e in layout["elements"] if e["path"].endswith("div.lc-root"))
    img = Image.open(f"{out}/{name}/{shot}.png").crop(tuple(round(v * k) for v in (x, y, x + w, y + h)))
    if img.width > 2000:
        img = img.resize((img.width // 2, img.height // 2), Image.BOX)
    dst = f"shots/{name}.png"
    img.save(dst, optimize=True)
    size = os.path.getsize(dst)
    print(dst, img.size, f"{size / 2**20:.2f} MiB")
    assert size < 4 * 2**20, f"{dst} is over 4 MiB"
PY
