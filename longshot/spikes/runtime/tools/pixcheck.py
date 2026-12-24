#!/usr/bin/env python3
"""Pixel reads of a fit-block shot (stdlib only).

usage: pixcheck.py SHOT.png [...]   (SHOT.layout.json must sit beside it)

Finds the game box (`div.game`, 320s x 180s CSS px) in the layout JSON, takes the scale from its width
(320 virtual px), the device scale from the viewport, and checks, in device pixels:
  - the canvas origin lands on a whole device pixel;
  - the 32x32 one-virtual-pixel checker at (8,8) is exactly white/black blocks of s*dpr px;
  - the 16x16 PNG tile at (48,8) (1-px red/blue checker) is exactly red/blue blocks;
  - the bottom row (red) and right column (green) of the 320x180 frame are pure.
Pixels under the readout (`div.hud`) are skipped. Prints one line per shot; exit 1 on any blur.
"""
import json
import math
import struct
import sys
import zlib


def read_png(path):
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, w = 8, b"", None
    while pos < len(data):
        n, = struct.unpack(">I", data[pos:pos + 4])
        t = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + n]
        pos += 12 + n
        if t == b"IHDR":
            w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
            assert depth == 8 and interlace == 0 and ctype in (2, 6), (depth, ctype, interlace)
            bpp = 4 if ctype == 6 else 3
        elif t == b"IDAT":
            idat += body
    raw = zlib.decompress(idat)
    stride = w * bpp
    rows, prev, i = [], bytearray(stride), 0
    for _ in range(h):
        f = raw[i]
        line = bytearray(raw[i + 1:i + 1 + stride])
        i += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if f == 1:
                line[x] = (line[x] + a) & 255
            elif f == 2:
                line[x] = (line[x] + b) & 255
            elif f == 3:
                line[x] = (line[x] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        prev = line
    return w, h, bpp, rows


def main(path):
    lay = json.load(open(path[:-4] + ".layout.json"))
    dpr = lay["viewport"]["deviceScaleFactor"]
    cv = hud = None
    for e in lay["elements"]:
        if "div.stage.fit>div.game" in e["path"] and e["path"].split(">")[-1].startswith("div.game"):
            cv = e["rect"]  # the game box: 320s x 180s at the whole-pixel offset, in every scaling mode
        elif e["path"].endswith("div.stage.fit>div.hud.small"):
            hud = e["rect"]
    if cv is None:
        print(f"{path}: no canvas node")
        return False
    w, h, bpp, rows = read_png(path)
    s = cv[2] / 320.0
    unit = s * dpr  # device px per virtual px
    x0, y0 = cv[0] * dpr, cv[1] * dpr
    aligned = x0 == int(x0) and y0 == int(y0) and unit == int(unit)
    x0, y0, u = int(round(x0)), int(round(y0)), int(round(unit))

    def px(x, y):
        r = rows[y]
        return tuple(r[x * bpp:x * bpp + 3])

    def under_hud(x, y):
        if hud is None:
            return False
        # whole device pixels the readout touches, even partly (its box has fractional edges)
        return (math.floor(hud[0] * dpr) <= x < math.ceil((hud[0] + hud[2]) * dpr)
                and math.floor(hud[1] * dpr) <= y < math.ceil((hud[1] + hud[3]) * dpr))

    def region(vx, vy, vw, vh, expect):
        bad, seen, n = 0, set(), 0
        for y in range(y0 + vy * u, y0 + (vy + vh) * u):
            for x in range(x0 + vx * u, x0 + (vx + vw) * u):
                if under_hud(x, y) or not (0 <= x < w and 0 <= y < h):
                    continue
                c = px(x, y)
                seen.add(c)
                n += 1
                if c != expect((x - x0) // u - vx, (y - y0) // u - vy):
                    bad += 1
        return bad, n, len(seen)

    W, K, R, B, G = (255, 255, 255), (0, 0, 0), (255, 0, 0), (0, 0, 255), (0, 255, 0)
    chk = region(8, 8, 32, 32, lambda i, j: W if (i + j) % 2 == 0 else K)
    tile = region(48, 8, 16, 16, lambda i, j: R if (i + j) % 2 == 0 else B)
    bottom = region(0, 179, 319, 1, lambda i, j: R)
    right = region(319, 0, 1, 179, lambda i, j: G)
    ok = aligned and all(r[0] == 0 and r[1] > 0 for r in (chk, tile, bottom, right))
    print(f"{path.split('/')[-1]}: dpr={dpr:g} css_scale={s:g} device_px_per_vpx={unit:g} origin=({cv[0]:g},{cv[1]:g})css "
          f"aligned={aligned} checker bad/n/colors={chk} tile={tile} bottom={bottom} right={right} -> {'CRISP' if ok else 'BLUR'}")
    return ok


if __name__ == "__main__":
    results = [main(p) for p in sys.argv[1:]]
    sys.exit(0 if all(results) else 1)
