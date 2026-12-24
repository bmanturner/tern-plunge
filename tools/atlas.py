#!/usr/bin/env python3
"""Plunge sprite atlases: PNG checks, atlas geometry and PNG cropping (docs/engine/atlas-format.md).

    python3 tools/atlas.py info PNG...
    python3 tools/atlas.py init PNG --tile WxH [--spacing N] [--margin N] [-o ATLAS.json]
    python3 tools/atlas.py check ATLAS.json [--png PNG]
    python3 tools/atlas.py crop SRC.png --rect X,Y,W,H -o DST.png
    python3 tools/atlas.py tint SRC.png --color '#ffffff' --mode multiply|fill -o DST.png [--atlas A.json --name NAME]

Python 3.9 standard library only. PNG decoding covers non-interlaced images of every colour type at
bit depths 1-16; cropping keeps the colour type, bit depth, palette and transparency of the source.
"""

import argparse
import json
import os
import struct
import sys
import zlib

FORMAT = "plunge-atlas"
VERSION = 1

MAX_IMAGE_BYTES = 262144  # Tern: one canvas image
MAX_TOTAL_BYTES = 1048576  # Tern: all images of one bundle
MAX_IMAGES = 32  # Tern: images per bundle

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
COLOR_NAMES = {0: "gray", 2: "rgb", 3: "palette", 4: "gray+alpha", 6: "rgba"}
DEPTHS = {0: (1, 2, 4, 8, 16), 2: (8, 16), 3: (1, 2, 4, 8), 4: (8, 16), 6: (8, 16)}

GEOMETRY_KEYS = ("image", "imageWidth", "imageHeight", "tileWidth", "tileHeight", "spacing", "margin", "columns", "count")


class AtlasError(Exception):
    """A PNG or atlas the tool cannot read or that breaks a limit."""


# ----------------------------------------------------------------------------------------------
# PNG header


def png_header(path):
    """{width, height, bitDepth, colorType, interlace} from the IHDR chunk."""
    with open(path, "rb") as f:
        head = f.read(33)
    if head[:8] != PNG_SIGNATURE:
        raise AtlasError(f"{path}: not a PNG file")
    if len(head) < 33 or head[12:16] != b"IHDR" or struct.unpack(">I", head[8:12])[0] != 13:
        raise AtlasError(f"{path}: PNG does not start with an IHDR chunk")
    width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", head[16:29])
    return {"width": width, "height": height, "bitDepth": depth, "colorType": color, "interlace": interlace}


def png_size(path):
    h = png_header(path)
    return h["width"], h["height"]


# ----------------------------------------------------------------------------------------------
# PNG decode / encode


class Png:
    def __init__(self, width, height, depth, color, palette=None, transparency=None, rows=None):
        self.width = width
        self.height = height
        self.depth = depth
        self.color = color
        self.palette = palette  # PLTE body or None
        self.transparency = transparency  # tRNS body or None
        self.rows = rows or []  # unfiltered scanlines, bytes each

    def bits_per_pixel(self):
        return CHANNELS[self.color] * self.depth

    def stride(self):
        return (self.width * self.bits_per_pixel() + 7) // 8


def _paeth(a, b, c):
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def _unfilter(raw, height, stride, bpp, where):
    rows = []
    prev = bytearray(stride)
    pos = 0
    for _ in range(height):
        kind = raw[pos]
        line = bytearray(raw[pos + 1:pos + 1 + stride])
        pos += stride + 1
        if kind == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif kind == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif kind == 3:
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif kind == 4:
            for i in range(stride):
                if i >= bpp:
                    line[i] = (line[i] + _paeth(line[i - bpp], prev[i], prev[i - bpp])) & 0xFF
                else:
                    line[i] = (line[i] + prev[i]) & 0xFF
        elif kind != 0:
            raise AtlasError(f"{where}: unknown PNG filter type {kind}")
        rows.append(bytes(line))
        prev = line
    return rows


def decode_png(data, where="PNG"):
    if data[:8] != PNG_SIGNATURE:
        raise AtlasError(f"{where}: not a PNG file")
    pos = 8
    ihdr = None
    palette = None
    transparency = None
    idat = []
    while True:
        if pos + 8 > len(data):
            raise AtlasError(f"{where}: truncated PNG (no IEND chunk)")
        length = struct.unpack(">I", data[pos:pos + 4])[0]
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        crc_bytes = data[pos + 8 + length:pos + 12 + length]
        if len(body) != length or len(crc_bytes) != 4:
            raise AtlasError(f"{where}: truncated PNG chunk {kind!r}")
        if zlib.crc32(kind + body) & 0xFFFFFFFF != struct.unpack(">I", crc_bytes)[0]:
            raise AtlasError(f"{where}: CRC mismatch in chunk {kind!r}")
        pos += 12 + length
        if kind == b"IHDR":
            ihdr = struct.unpack(">IIBBBBB", body)
        elif kind == b"PLTE":
            palette = body
        elif kind == b"tRNS":
            transparency = body
        elif kind == b"IDAT":
            idat.append(body)
        elif kind == b"IEND":
            break
    if ihdr is None:
        raise AtlasError(f"{where}: PNG has no IHDR chunk")
    width, height, depth, color, compression, filtering, interlace = ihdr
    if color not in CHANNELS or depth not in DEPTHS[color]:
        raise AtlasError(f"{where}: invalid PNG colour type {color} with bit depth {depth}")
    if compression != 0 or filtering != 0:
        raise AtlasError(f"{where}: unknown PNG compression or filter method")
    if interlace != 0:
        raise AtlasError(f"{where}: interlaced PNGs are not supported; re-save without interlacing")
    if color == 3 and palette is None:
        raise AtlasError(f"{where}: palette PNG without a PLTE chunk")
    png = Png(width, height, depth, color, palette, transparency)
    try:
        raw = zlib.decompress(b"".join(idat))
    except zlib.error as e:
        raise AtlasError(f"{where}: bad PNG image data ({e})")
    stride = png.stride()
    if len(raw) < height * (stride + 1):
        raise AtlasError(f"{where}: PNG image data is too short")
    png.rows = _unfilter(raw, height, stride, max(1, png.bits_per_pixel() // 8), where)
    return png


def read_png(path):
    with open(path, "rb") as f:
        return decode_png(f.read(), path)


def _filter_row(kind, row, prev, bpp):
    n = len(row)
    out = bytearray(n)
    if kind == 1:
        for i in range(n):
            out[i] = (row[i] - (row[i - bpp] if i >= bpp else 0)) & 0xFF
    elif kind == 2:
        for i in range(n):
            out[i] = (row[i] - prev[i]) & 0xFF
    elif kind == 3:
        for i in range(n):
            left = row[i - bpp] if i >= bpp else 0
            out[i] = (row[i] - ((left + prev[i]) >> 1)) & 0xFF
    else:
        for i in range(n):
            if i >= bpp:
                out[i] = (row[i] - _paeth(row[i - bpp], prev[i], prev[i - bpp])) & 0xFF
            else:
                out[i] = (row[i] - prev[i]) & 0xFF
    return out


def _cost(line):
    return sum(v if v < 128 else 256 - v for v in line)


def _chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)


def encode_png(png):
    """PNG bytes. Palette and sub-byte images use no filter; others pick the cheapest filter per row."""
    bpp = max(1, png.bits_per_pixel() // 8)
    adaptive = png.color != 3 and png.depth >= 8
    stream = bytearray()
    prev = bytes(png.stride())
    for row in png.rows:
        kind, line = 0, row
        if adaptive:
            best = _cost(row)
            for k in (1, 2, 3, 4):
                candidate = _filter_row(k, row, prev, bpp)
                cost = _cost(candidate)
                if cost < best:
                    kind, line, best = k, candidate, cost
        stream.append(kind)
        stream += line
        prev = row
    out = bytearray(PNG_SIGNATURE)
    out += _chunk(b"IHDR", struct.pack(">IIBBBBB", png.width, png.height, png.depth, png.color, 0, 0, 0))
    if png.palette is not None and png.color in (2, 3, 6):
        out += _chunk(b"PLTE", png.palette)
    if png.transparency is not None and png.color in (0, 2, 3):
        out += _chunk(b"tRNS", png.transparency)
    out += _chunk(b"IDAT", zlib.compress(bytes(stream), 9))
    out += _chunk(b"IEND", b"")
    return bytes(out)


def _unpack(row, depth, count):
    per = 8 // depth
    mask = (1 << depth) - 1
    return [(row[i // per] >> (8 - depth * (i % per + 1))) & mask for i in range(count)]


def _pack(samples, depth):
    per = 8 // depth
    out = bytearray((len(samples) * depth + 7) // 8)
    for i, s in enumerate(samples):
        out[i // per] |= s << (8 - depth * (i % per + 1))
    return bytes(out)


def crop_png(png, x, y, w, h):
    if w < 1 or h < 1 or x < 0 or y < 0 or x + w > png.width or y + h > png.height:
        raise AtlasError(f"crop {x},{y},{w},{h} is outside the {png.width}x{png.height} image")
    bits = png.bits_per_pixel()
    source = png.rows[y:y + h]
    if bits >= 8:
        b = bits // 8
        rows = [row[x * b:(x + w) * b] for row in source]
    else:
        rows = [_pack(_unpack(row, png.depth, png.width)[x:x + w], png.depth) for row in source]
    return Png(w, h, png.depth, png.color, png.palette, png.transparency, rows)


TINT_MODES = ("multiply", "fill")


def parse_color(text):
    """(r, g, b) from '#rgb' or '#rrggbb' (the '#' is optional)."""
    s = text.strip().lstrip("#")
    if len(s) == 3:
        s = "".join(ch * 2 for ch in s)
    if len(s) != 6:
        raise AtlasError(f"--color {text!r}: expected #rgb or #rrggbb")
    try:
        return int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16)
    except ValueError:
        raise AtlasError(f"--color {text!r}: expected #rgb or #rrggbb")


def _tint_sample(v, c, mode):
    return c if mode == "fill" else (v * c + 127) // 255


def _rgba_rows(png):
    """Rows of 8-bit RGBA samples (a bytearray each) for a non-palette PNG; tRNS colour keys become alpha 0."""
    if png.color == 6 and png.depth == 8:
        return [bytearray(row) for row in png.rows]
    w, color, depth = png.width, png.color, png.depth
    channels = CHANNELS[color]
    maxv = (1 << depth) - 1
    key = None
    trns = png.transparency
    if trns is not None and color == 0 and len(trns) >= 2:
        key = struct.unpack(">H", trns[:2])
    elif trns is not None and color == 2 and len(trns) >= 6:
        key = struct.unpack(">HHH", trns[:6])

    def scale(v):
        return v if maxv == 255 else (v * 255 + maxv // 2) // maxv

    out_rows = []
    for row in png.rows:
        if depth < 8:
            samples = _unpack(row, depth, w * channels)
        elif depth == 8:
            samples = row
        else:
            samples = struct.unpack(">%dH" % (w * channels), row)
        out = bytearray(w * 4)
        for i in range(w):
            px = tuple(samples[i * channels:(i + 1) * channels])
            if color in (0, 4):
                r = g = b = scale(px[0])
                if color == 4:
                    a = scale(px[1])
                else:
                    a = 0 if key is not None and px[:1] == key else 255
            else:
                r, g, b = scale(px[0]), scale(px[1]), scale(px[2])
                if color == 6:
                    a = scale(px[3])
                else:
                    a = 0 if key is not None and px[:3] == key else 255
            out[i * 4:i * 4 + 4] = bytes((r, g, b, a))
        out_rows.append(out)
    return out_rows


def tint_png(png, color, mode):
    """A tinted copy: `multiply` scales each colour by `color`, `fill` replaces it; alpha is kept.
    Palette images keep their palette (only the PLTE colours change); others become 8-bit RGBA."""
    if mode not in TINT_MODES:
        raise AtlasError(f"tint mode {mode!r}: expected one of {', '.join(TINT_MODES)}")
    if png.color == 3:
        pal = bytearray(png.palette)
        for i in range(0, len(pal) - len(pal) % 3, 3):
            for k in range(3):
                pal[i + k] = _tint_sample(pal[i + k], color[k], mode)
        return Png(png.width, png.height, png.depth, 3, bytes(pal), png.transparency, list(png.rows))
    rows = []
    cr, cg, cb = color
    for row in _rgba_rows(png):
        for i in range(0, len(row), 4):
            row[i] = _tint_sample(row[i], cr, mode)
            row[i + 1] = _tint_sample(row[i + 1], cg, mode)
            row[i + 2] = _tint_sample(row[i + 2], cb, mode)
        rows.append(bytes(row))
    return Png(png.width, png.height, 8, 6, None, None, rows)


# ----------------------------------------------------------------------------------------------
# Atlas geometry and validation


def grid(image_w, image_h, tile_w, tile_h, spacing=0, margin=0):
    """(columns, rows) of whole tiles that fit the image."""
    if tile_w < 1 or tile_h < 1 or spacing < 0 or margin < 0:
        raise AtlasError("tile size must be positive; spacing and margin must not be negative")
    columns = (image_w - 2 * margin + spacing) // (tile_w + spacing)
    rows = (image_h - 2 * margin + spacing) // (tile_h + spacing)
    if columns < 1 or rows < 1:
        raise AtlasError(f"a {image_w}x{image_h} image holds no {tile_w}x{tile_h} tiles")
    return columns, rows


def check_image_bytes(path):
    size = os.path.getsize(path)
    if size > MAX_IMAGE_BYTES:
        raise AtlasError(f"{path}: {size} bytes is over Tern's per-image limit of {MAX_IMAGE_BYTES}; crop it")
    return size


def geometry(path, tile_w, tile_h, spacing=0, margin=0, name=None):
    """The geometry part of an atlas for the PNG at `path`."""
    head = png_header(path)
    check_image_bytes(path)
    columns, rows = grid(head["width"], head["height"], tile_w, tile_h, spacing, margin)
    return {
        "format": FORMAT,
        "version": VERSION,
        "image": name or os.path.splitext(os.path.basename(path))[0],
        "imageWidth": head["width"],
        "imageHeight": head["height"],
        "tileWidth": tile_w,
        "tileHeight": tile_h,
        "spacing": spacing,
        "margin": margin,
        "columns": columns,
        "count": columns * rows,
    }


def frame_rect(atlas, frame):
    """(x, y, w, h) in image pixels for a frame value: a 1-based index or a {x, y, w, h} rect."""
    if isinstance(frame, dict):
        return frame["x"], frame["y"], frame["w"], frame["h"]
    i = frame - 1
    step_x = atlas["tileWidth"] + atlas["spacing"]
    step_y = atlas["tileHeight"] + atlas["spacing"]
    x = atlas["margin"] + (i % atlas["columns"]) * step_x
    y = atlas["margin"] + (i // atlas["columns"]) * step_y
    return x, y, atlas["tileWidth"], atlas["tileHeight"]


def _is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def _is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def validate(atlas, png_path=None):
    """Problems with an atlas dict (empty list when it is valid)."""
    problems = []
    if atlas.get("format") != FORMAT:
        problems.append(f"format must be {FORMAT!r}")
    if atlas.get("version") != VERSION:
        problems.append(f"version must be {VERSION}")
    if not isinstance(atlas.get("image"), str) or not atlas.get("image"):
        problems.append("image must be a non-empty string (the PNG file stem)")
    for key in GEOMETRY_KEYS[1:]:
        v = atlas.get(key)
        low = 0 if key in ("spacing", "margin") else 1
        if not _is_int(v) or v < low:
            problems.append(f"{key} must be an integer >= {low}")
    if problems:
        return problems
    try:
        columns, rows = grid(atlas["imageWidth"], atlas["imageHeight"], atlas["tileWidth"], atlas["tileHeight"],
                             atlas["spacing"], atlas["margin"])
    except AtlasError as e:
        return [str(e)]
    if atlas["columns"] != columns:
        problems.append(f"columns is {atlas['columns']}, the image holds {columns}")
    if atlas["count"] > columns * rows:
        problems.append(f"count is {atlas['count']}, the image holds {columns * rows}")

    frames = atlas.get("frames", {})
    if not isinstance(frames, dict):
        problems.append("frames must be an object")
        frames = {}
    for name, frame in sorted(frames.items()):
        if _is_int(frame):
            if not 1 <= frame <= atlas["count"]:
                problems.append(f"frame {name!r}: index {frame} outside 1..{atlas['count']}")
        elif isinstance(frame, dict):
            if sorted(frame) != ["h", "w", "x", "y"] or not all(_is_int(frame[k]) for k in frame):
                problems.append(f"frame {name!r}: a rect needs exactly integer x, y, w, h")
                continue
            x, y, w, h = frame_rect(atlas, frame)
            if w < 1 or h < 1 or x < 0 or y < 0 or x + w > atlas["imageWidth"] or y + h > atlas["imageHeight"]:
                problems.append(f"frame {name!r}: rect {x},{y},{w},{h} is outside the image")
        else:
            problems.append(f"frame {name!r}: must be a 1-based index or a {{x, y, w, h}} rect")

    animations = atlas.get("animations", {})
    if not isinstance(animations, dict):
        problems.append("animations must be an object")
        animations = {}
    for name, anim in sorted(animations.items()):
        where = f"animation {name!r}"
        if not isinstance(anim, dict):
            problems.append(f"{where}: must be an object")
            continue
        unknown = sorted(set(anim) - {"frames", "fps", "loop"})
        if unknown:
            problems.append(f"{where}: unknown keys {unknown}")
        seq = anim.get("frames")
        if not isinstance(seq, list) or not seq:
            problems.append(f"{where}: frames must be a non-empty list")
        else:
            for f in seq:
                if isinstance(f, str):
                    if f not in frames:
                        problems.append(f"{where}: no frame named {f!r}")
                elif _is_int(f):
                    if not 1 <= f <= atlas["count"]:
                        problems.append(f"{where}: index {f} outside 1..{atlas['count']}")
                else:
                    problems.append(f"{where}: frames are frame names or 1-based indices")
        fps = anim.get("fps")
        if not _is_number(fps) or fps <= 0:
            problems.append(f"{where}: fps must be a number > 0")
        if "loop" in anim and not isinstance(anim["loop"], bool):
            problems.append(f"{where}: loop must be true or false")

    if png_path is not None:
        try:
            head = png_header(png_path)
            check_image_bytes(png_path)
        except (AtlasError, OSError) as e:
            problems.append(str(e))
        else:
            if (head["width"], head["height"]) != (atlas["imageWidth"], atlas["imageHeight"]):
                problems.append(f"{png_path} is {head['width']}x{head['height']}, "
                                f"the atlas says {atlas['imageWidth']}x{atlas['imageHeight']}")
    return problems


def dumps(atlas):
    """Deterministic, hand-editable JSON: sorted keys, tab indents, one trailing newline."""
    return json.dumps(atlas, sort_keys=True, indent="\t", ensure_ascii=False) + "\n"


def write_text(path, text):
    folder = os.path.dirname(os.path.abspath(path))
    os.makedirs(folder, exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def init_atlas(png_path, out_path, tile_w, tile_h, spacing=0, margin=0, name=None):
    """Write the geometry of `png_path` to `out_path`, keeping the frames and animations already there."""
    atlas = geometry(png_path, tile_w, tile_h, spacing, margin, name)
    frames, animations = {}, {}
    if out_path and os.path.exists(out_path):
        with open(out_path, encoding="utf-8") as f:
            try:
                old = json.load(f)
            except ValueError as e:
                raise AtlasError(f"{out_path}: not valid JSON ({e})")
        frames = old.get("frames", {})
        animations = old.get("animations", {})
    atlas["frames"] = frames
    atlas["animations"] = animations
    problems = validate(atlas)
    if problems:
        raise AtlasError(f"{out_path or png_path}: " + "; ".join(problems))
    return atlas


def parse_pair(text, sep, what):
    parts = text.lower().split(sep)
    try:
        values = [int(p) for p in parts]
    except ValueError:
        raise AtlasError(f"{what} {text!r}: expected integers")
    return values


# ----------------------------------------------------------------------------------------------
# Commands


def size_report(paths):
    """Lines describing each PNG and the total, plus whether every limit holds."""
    lines = []
    ok = True
    total = 0
    for path in paths:
        head = png_header(path)
        size = os.path.getsize(path)
        total += size
        fits = size <= MAX_IMAGE_BYTES
        ok = ok and fits
        lines.append(f"{path}: {head['width']}x{head['height']} {head['bitDepth']}-bit "
                     f"{COLOR_NAMES.get(head['colorType'], '?')}{' interlaced' if head['interlace'] else ''}, "
                     f"{size} bytes{'' if fits else f' OVER the {MAX_IMAGE_BYTES}-byte limit'}")
    total_ok = total <= MAX_TOTAL_BYTES and len(paths) <= MAX_IMAGES
    ok = ok and total_ok
    lines.append(f"total: {len(paths)} images, {total} bytes (bundle limits {MAX_IMAGES} images, "
                 f"{MAX_TOTAL_BYTES} bytes){'' if total_ok else ' OVER'}")
    return lines, ok


def cmd_info(args):
    lines, ok = size_report(args.png)
    for line in lines:
        print(line)
    return 0 if ok else 1


def cmd_init(args):
    tile = parse_pair(args.tile, "x", "--tile")
    if len(tile) != 2:
        raise AtlasError(f"--tile {args.tile!r}: expected WxH, e.g. 16x16")
    atlas = init_atlas(args.png, args.output, tile[0], tile[1], args.spacing, args.margin, args.name)
    text = dumps(atlas)
    if args.output:
        write_text(args.output, text)
        print(f"atlas: wrote {args.output}: {atlas['columns']} columns, {atlas['count']} frames of "
              f"{atlas['tileWidth']}x{atlas['tileHeight']}", file=sys.stderr)
    else:
        sys.stdout.write(text)
    lines, _ = size_report([args.png])
    for line in lines[:1]:
        print(line, file=sys.stderr)
    return 0


def cmd_check(args):
    with open(args.atlas, encoding="utf-8") as f:
        try:
            atlas = json.load(f)
        except ValueError as e:
            raise AtlasError(f"{args.atlas}: not valid JSON ({e})")
    png = args.png
    if png is None and isinstance(atlas.get("image"), str):
        png = os.path.join(os.path.dirname(args.atlas), atlas["image"] + ".png")
    problems = validate(atlas, png)
    for p in problems:
        print(f"{args.atlas}: {p}")
    if not problems:
        print(f"{args.atlas}: ok ({len(atlas.get('frames', {}))} frames, {len(atlas.get('animations', {}))} animations)")
    return 1 if problems else 0


def cmd_crop(args):
    rect = parse_pair(args.rect, ",", "--rect")
    if len(rect) != 4:
        raise AtlasError(f"--rect {args.rect!r}: expected X,Y,W,H")
    data = encode_png(crop_png(read_png(args.src), *rect))
    if len(data) > MAX_IMAGE_BYTES:
        raise AtlasError(f"the crop is {len(data)} bytes, over Tern's per-image limit of {MAX_IMAGE_BYTES}; "
                         "crop a smaller region")
    folder = os.path.dirname(os.path.abspath(args.output))
    os.makedirs(folder, exist_ok=True)
    with open(args.output, "wb") as f:
        f.write(data)
    print(f"atlas: wrote {args.output}: {rect[2]}x{rect[3]}, {len(data)} bytes")
    return 0


def add_tint(atlas_path, name, token, width, height):
    """Record tints[name] = token in the atlas at `atlas_path` (the tinted image must match its size)."""
    with open(atlas_path, encoding="utf-8") as f:
        try:
            atlas = json.load(f)
        except ValueError as e:
            raise AtlasError(f"{atlas_path}: not valid JSON ({e})")
    if (atlas.get("imageWidth"), atlas.get("imageHeight")) != (width, height):
        raise AtlasError(f"{atlas_path}: the atlas image is {atlas.get('imageWidth')}x{atlas.get('imageHeight')}, "
                         f"the tinted image is {width}x{height}")
    tints = atlas.setdefault("tints", {})
    if not isinstance(tints, dict):
        raise AtlasError(f"{atlas_path}: tints must be an object")
    tints[name] = token
    write_text(atlas_path, dumps(atlas))


def cmd_tint(args):
    if args.atlas and not args.name:
        raise AtlasError("--atlas needs --name (the tint's name, e.g. flash)")
    color = parse_color(args.color)
    src = read_png(args.src)
    data = encode_png(tint_png(src, color, args.mode))
    if len(data) > MAX_IMAGE_BYTES:
        raise AtlasError(f"the tinted image is {len(data)} bytes, over Tern's per-image limit of {MAX_IMAGE_BYTES}; "
                         "crop the sheet first")
    folder = os.path.dirname(os.path.abspath(args.output))
    os.makedirs(folder, exist_ok=True)
    with open(args.output, "wb") as f:
        f.write(data)
    print(f"atlas: wrote {args.output}: {src.width}x{src.height} {args.mode} #{bytes(color).hex()}, {len(data)} bytes")
    if args.atlas:
        token = os.path.splitext(os.path.basename(args.output))[0]
        add_tint(args.atlas, args.name, token, src.width, src.height)
        print(f"atlas: {args.atlas}: tint {args.name!r} draws image {token!r} (add {args.output} to the game's images)")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="atlas.py", description="Plunge sprite atlas tool (docs/engine/atlas-format.md).")
    sub = ap.add_subparsers(dest="command")
    sub.required = True

    p = sub.add_parser("info", help="print PNG sizes and check Tern's image limits")
    p.add_argument("png", nargs="+")
    p.set_defaults(run=cmd_info)

    p = sub.add_parser("init", help="write an atlas's geometry for a PNG, keeping existing frames and animations")
    p.add_argument("png")
    p.add_argument("--tile", required=True, metavar="WxH")
    p.add_argument("--spacing", type=int, default=0)
    p.add_argument("--margin", type=int, default=0)
    p.add_argument("--name", help="image token (default: the PNG file stem)")
    p.add_argument("-o", "--output", help="atlas .json (default: standard output)")
    p.set_defaults(run=cmd_init)

    p = sub.add_parser("check", help="validate an atlas against its PNG")
    p.add_argument("atlas")
    p.add_argument("--png", help="the PNG (default: <image>.png next to the atlas)")
    p.set_defaults(run=cmd_check)

    p = sub.add_parser("crop", help="crop a region of a PNG into a new PNG")
    p.add_argument("src")
    p.add_argument("--rect", required=True, metavar="X,Y,W,H")
    p.add_argument("-o", "--output", required=True)
    p.set_defaults(run=cmd_crop)

    p = sub.add_parser("tint", help="write a tinted copy of a PNG (multiply or fill its colours, keep alpha)")
    p.add_argument("src")
    p.add_argument("--color", required=True, metavar="#RRGGBB")
    p.add_argument("--mode", choices=TINT_MODES, default="multiply")
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--atlas", help="atlas .json whose tints get NAME = the output's file stem")
    p.add_argument("--name", help="the tint's name for --atlas (e.g. flash)")
    p.set_defaults(run=cmd_tint)

    args = ap.parse_args(argv)
    try:
        return args.run(args)
    except (AtlasError, OSError) as e:
        print(f"atlas: error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
