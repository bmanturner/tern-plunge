#!/usr/bin/env python3
"""Regenerates pkg/sprite.png and the generated position classes at the end of pkg/game.css.

UI bundles cannot set an inline `style` (MEASURED: "unsupported resource attribute: style"),
so every sprite position is a pair of classes: .x<px>{translate:<px>px} + .y<px>{transform:translateY(<px>px)}
(compositor-only), or .l<px>/.t<px> for left/top (layout). Durations/delays for @keyframes are .d<i>/.e<i>.
"""
import struct
import zlib

PKG = "/tmp/tern-engine-spike/perf/pkg/"
W, H = 1240, 660


def png(path, w, h, px):
    raw = b"".join(b"\x00" + bytes(sum((px(x, y) for x in range(w)), ())) for y in range(h))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def sprite(x, y):
    d = (x - 7.5) ** 2 + (y - 7.5) ** 2
    if d < 30:
        return (255, 200, 40, 255)
    if d < 56:
        return (200, 60, 20, 255)
    return (0, 0, 0, 0)


png(PKG + "sprite.png", 16, 16, sprite)

css = open(PKG + "game.css").read().split("/* generated */")[0].rstrip() + "\n"
gen = ["/* generated */",
       "".join(f".x{i}{{translate:{i}px}}" for i in range(W)),
       "".join(f".y{i}{{transform:translateY({i}px)}}" for i in range(H)),
       "".join(f".l{i}{{left:{i}px}}" for i in range(W)),
       "".join(f".t{i}{{top:{i}px}}" for i in range(H)),
       "".join(f".d{i}{{animation-duration:{1 + i * 0.4:.1f}s}}.e{i}{{animation-delay:-{i * 0.5:.1f}s}}" for i in range(8))]
open(PKG + "game.css", "w").write(css + "\n".join(gen) + "\n")
print("game.css bytes:", len(css) + sum(len(g) + 1 for g in gen))
