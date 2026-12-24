#!/usr/bin/env python3
"""Writes pkg/tile.png: 16x16 RGBA, a 1-px checker of pure red and pure blue (for crispness reads)."""
import os
import struct
import zlib


def png(path, w, h, px):
    raw = b"".join(b"\x00" + b"".join(bytes(px(x, y)) for x in range(w)) for y in range(h))

    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)


here = os.path.dirname(os.path.abspath(__file__))
png(os.path.join(here, "..", "pkg", "tile.png"), 16, 16,
    lambda x, y: (255, 0, 0, 255) if (x + y) % 2 == 0 else (0, 0, 255, 255))
