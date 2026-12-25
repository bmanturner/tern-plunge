#!/usr/bin/env python3
"""Draws the trailer's caption pills and end card into `out/trailer/cards/` (1920×1080 PNGs, PIL).

    python3 trailer/cards.py

`cap-NN.png`: one per caption in `edl.CAPTIONS`, transparent but for a dark pill in the lower third, its gold
words in coin gold. `end.png`: the end card. Colors and type follow DESIGN.md (bold monospace on the void).
"""

import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import edl  # noqa: E402

OUT = os.path.join(REPO, "out", "trailer", "cards")
W, H = 1920, 1080
FONT = "/System/Library/Fonts/Menlo.ttc"
VOID = (11, 11, 16)
INK_PANEL = (10, 8, 16, 209)
WHITE = (255, 255, 255)
GOLD = (244, 211, 94)
SELECTED_INK = (27, 20, 36)
LAVENDER = (216, 212, 232)
LILAC = (184, 176, 200)
URL = "github.com/bmanturner/tern-plunge"


def font(size, bold=True):
    return ImageFont.truetype(FONT, size, index=1 if bold else 0)


def text_width(f, text, spacing=0):
    return f.getlength(text) + spacing * max(0, len(text) - 1)


def draw_text(draw, x, y, text, f, fill, spacing=0):
    """Text with its top at y (the font's ascent box, so lines of one size align)."""
    if not spacing:
        draw.text((x, y), text, font=f, fill=fill)
        return
    for ch in text:
        draw.text((x, y), ch, font=f, fill=fill)
        x += f.getlength(ch) + spacing


def pill(draw, cx, cy, w, h, fill, radius=18):
    draw.rounded_rectangle([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2], radius=radius, fill=fill)


def caption(text, gold):
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    f = font(52)
    ascent, descent = f.getmetrics()
    tw = text_width(f, text)
    pw, ph = tw + 2 * 44, ascent + descent + 2 * 18
    cy = 1010 - ph / 2
    pill(draw, W / 2, cy, pw, ph, INK_PANEL)
    x, y = (W - tw) / 2, cy - (ascent + descent) / 2
    i = text.find(gold) if gold else -1
    parts = [(text, WHITE)] if i < 0 else [(text[:i], WHITE), (gold, GOLD), (text[i + len(gold):], WHITE)]
    for part, color in parts:
        draw_text(draw, x, y, part, f, color)
        x += f.getlength(part)
    return img


def end_card():
    img = Image.new("RGBA", (W, H), VOID + (255,))
    draw = ImageDraw.Draw(img)
    big = font(200)
    tw = text_width(big, "PLUNGE", 12)
    draw_text(draw, (W - tw) / 2, 150, "PLUNGE", big, WHITE, spacing=12)

    def centered(text, f, fill, cy):
        a, d = f.getmetrics()
        draw_text(draw, (W - f.getlength(text)) / 2, cy - (a + d) / 2, text, f, fill)

    centered("Your own little game in ten minutes.", font(54), LAVENDER, 440)
    f = font(46)
    a, d = f.getmetrics()
    pill(draw, W / 2, 560, f.getlength(URL) + 2 * 40, a + d + 2 * 16, GOLD)
    centered(URL, f, SELECTED_INK, 560)
    centered("Free and open source · runs in Tern", font(34, bold=False), LILAC, 680)

    shots = []
    for name in ("dungeon", "platformer", "gallery"):
        shot = Image.open(os.path.join(REPO, "launcher", "images", "shot-%s.png" % name)).convert("RGBA")
        shots.append(shot.resize((round(shot.width * 240 / shot.height), 240), Image.NEAREST))
    x = (W - sum(s.width for s in shots) - 40 * (len(shots) - 1)) / 2
    for s in shots:
        img.alpha_composite(s, (round(x), 780))
        x += s.width + 40
    return img


def main():
    os.makedirs(OUT, exist_ok=True)
    for n, (text, gold, _start, _end) in enumerate(edl.CAPTIONS):
        caption(text, gold).save(os.path.join(OUT, "cap-%02d.png" % n))
    end_card().convert("RGB").save(os.path.join(OUT, "end.png"))
    print("cards: %d captions and the end card in %s" % (len(edl.CAPTIONS), os.path.relpath(OUT, REPO)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
