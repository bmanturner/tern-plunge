#!/usr/bin/env python3
"""Rebuilds the three 170x96 preview images in pkg/ from the demos' own headless screenshots.

Run from the repo root after `out/review/` and `out/tern/gallery/` exist (tools/review and the gallery
scenarios write them). Dungeon and platformer: the review shots' 680x384 CRT picture inside the bezel;
gallery: its 1280x720 game box at scale 2 in the window shot. Each is resampled to 170x96 virtual px.
"""
from pathlib import Path

from PIL import Image

PKG = Path(__file__).resolve().parent / "pkg"
SOURCES = {
    "shot-dungeon.png": ("out/review/dungeon-01-title-title.png", (10, 9, 690, 393)),
    "shot-platformer.png": ("out/review/platformer-01-title-title.png", (10, 9, 690, 393)),
    "shot-gallery.png": ("out/tern/gallery/00-menu/menu.png", (1762, 678, 3042, 1398)),
}

for name, (src, box) in SOURCES.items():
    Image.open(src).convert("RGB").crop(box).resize((170, 96), Image.LANCZOS).save(PKG / name, optimize=True)
    print(PKG / name)
