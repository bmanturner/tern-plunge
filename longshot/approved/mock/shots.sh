#!/bin/bash
# Runs the two mock scenarios headless and crops the block pane (dark runs, @2x) into shots/.
cd "$(dirname "$0")"
tern plugin test pkg --out out || exit 1
PYTHONPATH=.py python3 - <<'PY'
from PIL import Image
for src, dst in (("topdown/topdown-dark", "topdown"), ("topdown/topdown-crt-dark", "topdown-crt"),
                 ("platformer/platformer-dark", "platformer"), ("platformer/platformer-crt-dark", "platformer-crt")):
    Image.open(f"out/{src}.png").crop((2626, 80, 5238, 1718)).save(f"shots/{dst}.png")
PY
ls shots
