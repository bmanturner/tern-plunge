#!/usr/bin/env python3
"""Convert a Tiled map (.tmx, with .tsx or embedded tilesets) into Plunge tilemap JSON.

    python3 tools/tmx2json.py IN.tmx [-o OUT.json] [--solid [TILESET:]IDS]...
                              [--collide-layer NAME]... [--image OLD=NEW]...

The output format is specified in docs/engine/tilemap-format.md. Python 3.9 standard library only.
"""

import argparse
import base64
import binascii
import bisect
import gzip
import json
import os
import re
import struct
import sys
import xml.etree.ElementTree as ET
import zlib

FORMAT = "plunge-tilemap"
VERSION = 1

FLIP_H = 0x80000000
FLIP_V = 0x40000000
FLIP_D = 0x20000000
GID_MASK = 0x0FFFFFFF  # also drops 0x10000000 (hexagonal 120° rotation, meaningless on orthogonal maps)

# Flip bits as written to the output: 1 = horizontal, 2 = vertical, 4 = diagonal (anti-diagonal swap).
OUT_H = 1
OUT_V = 2
OUT_D = 4

# Tile property names that mark a tile solid (true) or explicitly not solid (false).
SOLID_PROPERTIES = ("solid", "collides", "collide", "collision")
# Layer property names that opt a tile layer in or out of the collision grid.
LAYER_COLLISION_PROPERTIES = ("collision", "collides", "solid")


class TmxError(Exception):
    """A map the converter cannot read or does not support."""


# ----------------------------------------------------------------------------------------------
# Small helpers


def clean(value):
    """A number with float noise removed: integral values become int, others round to 6 places."""
    f = round(float(value), 6)
    if f == 0:
        return 0
    return int(f) if f.is_integer() else f


def num_attr(el, name, default=0):
    raw = el.get(name)
    if raw is None or raw == "":
        return default
    try:
        return clean(float(raw))
    except ValueError:
        raise TmxError(f"<{el.tag}> attribute {name}={raw!r} is not a number")


def int_attr(el, name, where, default=None):
    raw = el.get(name)
    if raw is None or raw == "":
        if default is None:
            raise TmxError(f"{where}: <{el.tag}> is missing attribute {name}")
        return default
    try:
        return int(raw)
    except ValueError:
        raise TmxError(f"{where}: <{el.tag}> attribute {name}={raw!r} is not an integer")


def color_attr(el, name):
    raw = el.get(name)
    return raw.strip().lower() if raw else None


def parse_xml(path):
    try:
        return ET.parse(path).getroot()
    except ET.ParseError as e:
        raise TmxError(f"{path}: XML error: {e}")
    except OSError as e:
        raise TmxError(f"cannot read {path}: {e.strerror or e}")


def truthy(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    return str(value).strip().lower() in ("true", "1", "yes")


def flag_from(props, names):
    """The first of `names` present in `props`, as a bool; None when none is present."""
    for name in names:
        if name in props:
            return truthy(props[name])
    return None


def image_stem(source, images, used):
    stem = os.path.splitext(os.path.basename(source))[0]
    if stem in images:
        used.add(stem)
        return images[stem]
    return stem


def image_size(img, path, where):
    w = img.get("width")
    h = img.get("height")
    if w and h:
        return int_attr(img, "width", where), int_attr(img, "height", where)
    from atlas import AtlasError, png_size  # tools/atlas.py; only needed when the TMX omits the size

    try:
        return png_size(path)
    except (AtlasError, OSError) as e:
        raise TmxError(f"{where}: image size not given and {path} cannot be read: {e}")


# ----------------------------------------------------------------------------------------------
# Properties


def parse_properties(el, where):
    props = {}
    holder = el.find("properties")
    if holder is None:
        return props
    for p in holder.findall("property"):
        name = p.get("name")
        if name is None:
            raise TmxError(f"{where}: <property> without a name")
        props[name] = property_value(p, f"{where} property {name!r}")
    return props


def property_value(p, where):
    kind = p.get("type", "string")
    if kind == "class":
        return parse_properties(p, where)
    raw = p.get("value")
    if raw is None:
        raw = p.text or ""  # multi-line strings are stored as element text
    try:
        if kind == "int" or kind == "object":
            return int(raw) if raw.strip() else 0
        if kind == "float":
            return clean(float(raw)) if raw.strip() else 0
    except ValueError:
        raise TmxError(f"{where}: {raw!r} is not a valid {kind}")
    if kind == "bool":
        return raw.strip().lower() == "true"
    if kind == "color":
        return raw.strip().lower()
    return raw  # string, file, enum


# ----------------------------------------------------------------------------------------------
# Tilesets


class Tileset:
    def __init__(self):
        self.firstgid = 0
        self.name = ""
        self.tile_w = 0
        self.tile_h = 0
        self.count = 0
        self.explicit = {}  # local id -> bool from a solid property
        self.shaped = set()  # local ids with collision objects
        self.forced = set()  # local ids from --solid
        self.solid = set()
        self.out = {}


def grid_count(size, tile, spacing, margin):
    return max(0, (size - 2 * margin + spacing) // (tile + spacing))


def load_tileset(ts_el, map_dir, images, used_images, warnings):
    firstgid = int_attr(ts_el, "firstgid", "map <tileset>")
    source = ts_el.get("source")
    if source:
        if not source.lower().endswith(".tsx"):
            raise TmxError(f"tileset {source}: only XML tilesets (.tsx) are supported")
        path = os.path.normpath(os.path.join(map_dir, source))
        root = parse_xml(path)
        if root.tag != "tileset":
            raise TmxError(f"{path}: not a TSX tileset (root <{root.tag}>)")
        base_dir = os.path.dirname(path)
        where = f"tileset {source}"
    else:
        root = ts_el
        base_dir = map_dir
        where = f"tileset {ts_el.get('name', '')!r}"

    ts = Tileset()
    ts.firstgid = firstgid
    ts.name = root.get("name", "")
    ts.tile_w = int_attr(root, "tilewidth", where)
    ts.tile_h = int_attr(root, "tileheight", where)
    spacing = int_attr(root, "spacing", where, 0)
    margin = int_attr(root, "margin", where, 0)

    img = root.find("image")
    if img is None:
        raise TmxError(f"{where}: image-collection tilesets (one image per tile) are not supported; use one sheet")
    src = img.get("source")
    if not src:
        raise TmxError(f"{where}: <image> has no source (embedded image data is not supported)")
    if img.get("trans"):
        warnings.append(f"{where}: transparent colour key #{img.get('trans')} is ignored; use a PNG with alpha")
    image_w, image_h = image_size(img, os.path.normpath(os.path.join(base_dir, src)), where)

    columns = int_attr(root, "columns", where, 0)
    if columns <= 0:
        columns = grid_count(image_w, ts.tile_w, spacing, margin)
    count = int_attr(root, "tilecount", where, 0)
    if count <= 0:
        count = columns * grid_count(image_h, ts.tile_h, spacing, margin)
    if columns <= 0 or count <= 0:
        raise TmxError(f"{where}: image {image_w}x{image_h} holds no {ts.tile_w}x{ts.tile_h} tiles")
    ts.count = count

    offset_x, offset_y = 0, 0
    to = root.find("tileoffset")
    if to is not None:
        offset_x = num_attr(to, "x")
        offset_y = num_attr(to, "y")

    tiles = {}
    for t in root.findall("tile"):
        tid = int_attr(t, "id", where)
        twhere = f"{where} tile {tid}"
        if not 0 <= tid < count:
            raise TmxError(f"{twhere}: id outside 0..{count - 1}")
        local = tid + 1
        entry = {}
        kind = t.get("class") or t.get("type")
        if kind:
            entry["type"] = kind
        props = parse_properties(t, twhere)
        if props:
            entry["properties"] = props
        flag = flag_from(props, SOLID_PROPERTIES)
        if flag is not None:
            ts.explicit[local] = flag
        anim = t.find("animation")
        if anim is not None:
            frames = []
            for fr in anim.findall("frame"):
                ftid = int_attr(fr, "tileid", twhere)
                if not 0 <= ftid < count:
                    raise TmxError(f"{twhere}: animation frame tile {ftid} outside 0..{count - 1}")
                frames.append({"ms": int_attr(fr, "duration", twhere), "tile": ftid + 1})
            if frames:
                entry["animation"] = frames
        group = t.find("objectgroup")
        if group is not None:
            shapes = [parse_object(o, 0, 0, None, twhere) for o in group.findall("object")]
            if shapes:
                entry["shapes"] = shapes
                ts.shaped.add(local)
        if entry:
            tiles[str(local)] = entry

    ts.out = {
        "name": ts.name,
        "image": image_stem(src, images, used_images),
        "imageWidth": image_w,
        "imageHeight": image_h,
        "tileWidth": ts.tile_w,
        "tileHeight": ts.tile_h,
        "spacing": spacing,
        "margin": margin,
        "columns": columns,
        "count": count,
        "offsetX": offset_x,
        "offsetY": offset_y,
        "properties": parse_properties(root, where),
        "tiles": tiles,
    }
    return ts


def parse_ids(text, where):
    ids = set()
    for part in text.split(","):
        part = part.strip()
        if not part:
            continue
        m = re.fullmatch(r"(\d+)(?:\s*-\s*(\d+))?", part)
        if not m:
            raise TmxError(f"{where}: {part!r} is not an id or a range like 3-9")
        lo = int(m.group(1))
        hi = int(m.group(2)) if m.group(2) else lo
        if hi < lo:
            raise TmxError(f"{where}: range {part!r} runs backwards")
        ids.update(range(lo, hi + 1))
    if not ids:
        raise TmxError(f"{where}: no tile ids given")
    return ids


def apply_solid_specs(tilesets, specs):
    """--solid [TILESET:]IDS: TILESET is a tileset name or 1-based index (default 1); IDS are 1-based local ids."""
    for spec in specs:
        where = f"--solid {spec!r}"
        ref, sep, ids_text = spec.rpartition(":")
        if not sep:
            ref = ""
        if not tilesets:
            raise TmxError(f"{where}: the map has no tilesets")
        if ref == "":
            ts = tilesets[0]
        elif ref.isdigit():
            index = int(ref)
            if not 1 <= index <= len(tilesets):
                raise TmxError(f"{where}: tileset index {index} outside 1..{len(tilesets)}")
            ts = tilesets[index - 1]
        else:
            named = [t for t in tilesets if t.name == ref]
            if len(named) != 1:
                names = ", ".join(repr(t.name) for t in tilesets)
                raise TmxError(f"{where}: {'no' if not named else 'more than one'} tileset named {ref!r} (have {names})")
            ts = named[0]
        ids = parse_ids(ids_text, where)
        bad = sorted(i for i in ids if not 1 <= i <= ts.count)
        if bad:
            raise TmxError(f"{where}: ids {bad[:5]} outside 1..{ts.count} of tileset {ts.name!r}")
        ts.forced.update(ids)


def finish_solid(ts):
    denied = {i for i, f in ts.explicit.items() if not f}
    allowed = {i for i, f in ts.explicit.items() if f}
    ts.solid = ts.forced | allowed | (ts.shaped - denied)
    ts.out["solid"] = sorted(ts.solid)


class Resolver:
    def __init__(self, tilesets):
        self.tilesets = tilesets
        self.firsts = [t.firstgid for t in tilesets]
        self.cache = {}

    def __call__(self, gid):
        """(1-based tileset index, 1-based local id) for a gid without flip bits, or None."""
        hit = self.cache.get(gid)
        if hit is None:
            i = bisect.bisect_right(self.firsts, gid) - 1
            if i < 0:
                return None
            local = gid - self.firsts[i] + 1
            if local > self.tilesets[i].count:
                return None
            hit = (i + 1, local)
            self.cache[gid] = hit
        return hit


def flips_of(gid):
    return (OUT_H if gid & FLIP_H else 0) | (OUT_V if gid & FLIP_V else 0) | (OUT_D if gid & FLIP_D else 0)


# ----------------------------------------------------------------------------------------------
# Objects


def parse_points(text, where):
    out = []
    for pair in (text or "").split():
        xy = pair.split(",")
        if len(xy) != 2:
            raise TmxError(f"{where}: bad point {pair!r}")
        try:
            out.append(clean(float(xy[0])))
            out.append(clean(float(xy[1])))
        except ValueError:
            raise TmxError(f"{where}: bad point {pair!r}")
    return out


def parse_object(o, dx, dy, resolve, where):
    oid = int_attr(o, "id", where, 0)
    owhere = f"{where} object {oid}"
    if o.get("template"):
        raise TmxError(f"{owhere}: object templates (.tx) are not supported; detach the template in Tiled")
    obj = {
        "id": oid,
        "name": o.get("name", ""),
        "type": o.get("class") or o.get("type") or "",
        "shape": "rect",
        "x": clean(num_attr(o, "x") + dx),
        "y": clean(num_attr(o, "y") + dy),
        "width": num_attr(o, "width"),
        "height": num_attr(o, "height"),
        "rotation": num_attr(o, "rotation"),
        "visible": o.get("visible", "1") != "0",
    }
    polygon = o.find("polygon")
    polyline = o.find("polyline")
    text = o.find("text")
    if o.find("ellipse") is not None:
        obj["shape"] = "ellipse"
    elif o.find("point") is not None:
        obj["shape"] = "point"
    elif polygon is not None:
        obj["shape"] = "polygon"
        obj["points"] = parse_points(polygon.get("points"), owhere)
    elif polyline is not None:
        obj["shape"] = "polyline"
        obj["points"] = parse_points(polyline.get("points"), owhere)
    elif text is not None:
        obj["shape"] = "text"
        obj["text"] = text.text or ""
    gid_raw = o.get("gid")
    if gid_raw:
        if resolve is None:
            raise TmxError(f"{owhere}: tile objects are not allowed here")
        try:
            gid = int(gid_raw)
        except ValueError:
            raise TmxError(f"{owhere}: gid {gid_raw!r} is not an integer")
        hit = resolve(gid & GID_MASK)
        if hit is None:
            raise TmxError(f"{owhere}: gid {gid & GID_MASK} belongs to no tileset")
        obj["shape"] = "tile"
        obj["tileset"], obj["tile"] = hit
        obj["flips"] = flips_of(gid)
        ts = resolve.tilesets[hit[0] - 1]
        if o.get("width") is None:
            obj["width"] = ts.tile_w
        if o.get("height") is None:
            obj["height"] = ts.tile_h
    props = parse_properties(o, owhere)
    if props:
        obj["properties"] = props
    return obj


# ----------------------------------------------------------------------------------------------
# Tile layer data


def decode_gids(node, encoding, compression, expected, where):
    if encoding is None or encoding == "":
        if compression:
            raise TmxError(f"{where}: compression {compression!r} without base64 encoding")
        gids = []
        for t in node.findall("tile"):
            try:
                gids.append(int(t.get("gid", "0") or 0))
            except ValueError:
                raise TmxError(f"{where}: <tile gid={t.get('gid')!r}> is not an integer")
    elif encoding == "csv":
        if compression:
            raise TmxError(f"{where}: compression {compression!r} with CSV encoding")
        try:
            gids = [int(tok) for tok in re.split(r"[\s,]+", (node.text or "").strip()) if tok]
        except ValueError as e:
            raise TmxError(f"{where}: bad CSV tile data ({e})")
    elif encoding == "base64":
        try:
            raw = base64.b64decode("".join((node.text or "").split()), validate=True)
        except (binascii.Error, ValueError) as e:
            raise TmxError(f"{where}: bad base64 tile data ({e})")
        if compression == "zlib":
            try:
                raw = zlib.decompress(raw)
            except zlib.error as e:
                raise TmxError(f"{where}: bad zlib tile data ({e})")
        elif compression == "gzip":
            try:
                raw = gzip.decompress(raw)
            except (OSError, EOFError) as e:
                raise TmxError(f"{where}: bad gzip tile data ({e})")
        elif compression:
            raise TmxError(f"{where}: {compression} compression is not supported (use CSV, base64, zlib or gzip)")
        if len(raw) % 4:
            raise TmxError(f"{where}: tile data is {len(raw)} bytes, not a multiple of 4")
        gids = list(struct.unpack(f"<{len(raw) // 4}I", raw))
    else:
        raise TmxError(f"{where}: encoding {encoding!r} is not supported")
    if len(gids) != expected:
        raise TmxError(f"{where}: expected {expected} tiles, found {len(gids)}")
    return gids


def layer_blocks(el, where, infinite):
    """Tile data as blocks (x, y, w, h, gids) in the map's tile coordinates."""
    data = el.find("data")
    if data is None:
        return []
    encoding = data.get("encoding")
    compression = data.get("compression")
    chunks = data.findall("chunk")
    if chunks:
        blocks = []
        for c in chunks:
            cx = int_attr(c, "x", where)
            cy = int_attr(c, "y", where)
            cw = int_attr(c, "width", where)
            ch = int_attr(c, "height", where)
            cwhere = f"{where} chunk ({cx},{cy})"
            blocks.append((cx, cy, cw, ch, decode_gids(c, encoding, compression, cw * ch, cwhere)))
        return blocks
    if infinite:
        return []  # an infinite map's empty layer has no chunks
    w = int_attr(el, "width", where)
    h = int_attr(el, "height", where)
    x = int_attr(el, "x", where, 0)
    y = int_attr(el, "y", where, 0)
    return [(x, y, w, h, decode_gids(data, encoding, compression, w * h, where))]


# ----------------------------------------------------------------------------------------------
# Layers


class Ctx:
    def __init__(self, ox=0.0, oy=0.0, opacity=1.0, visible=True, px=1.0, py=1.0, tint=None, group=""):
        self.ox = ox
        self.oy = oy
        self.opacity = opacity
        self.visible = visible
        self.px = px
        self.py = py
        self.tint = tint
        self.group = group

    def child(self, el):
        return Ctx(
            self.ox + float(num_attr(el, "offsetx")),
            self.oy + float(num_attr(el, "offsety")),
            self.opacity * float(num_attr(el, "opacity", 1)),
            self.visible and el.get("visible", "1") != "0",
            self.px * float(num_attr(el, "parallaxx", 1)),
            self.py * float(num_attr(el, "parallaxy", 1)),
            color_attr(el, "tintcolor") or self.tint,
            self.group,
        )


LAYER_TAGS = ("layer", "objectgroup", "imagelayer", "group")


def walk_layers(parent, ctx, out):
    for el in parent:
        if el.tag not in LAYER_TAGS:
            continue
        c = ctx.child(el)
        if el.tag == "group":
            name = el.get("name", "")
            c.group = f"{ctx.group}/{name}" if ctx.group else name
            walk_layers(el, c, out)
        else:
            out.append((el, c))


def layer_base(kind, el, ctx, where):
    d = {
        "type": kind,
        "id": int_attr(el, "id", where, 0),
        "name": el.get("name", ""),
        "visible": ctx.visible,
        "opacity": clean(ctx.opacity),
        "parallaxX": clean(ctx.px),
        "parallaxY": clean(ctx.py),
        "properties": parse_properties(el, where),
    }
    if ctx.group:
        d["group"] = ctx.group
    if ctx.tint:
        d["tint"] = ctx.tint
    return d


def layer_where(el):
    return f"layer {el.get('name', '')!r}"


# ----------------------------------------------------------------------------------------------
# Conversion


def convert(path, solid=(), collide_layers=None, images=None, warnings=None):
    """Convert the TMX file at `path` to the Plunge tilemap dict (see docs/engine/tilemap-format.md).

    solid: --solid specs ("[TILESET:]IDS"). collide_layers: names of the tile layers that make up the
    collision grid (None: decide from layer properties). images: {source stem: image token} renames.
    warnings: a list that receives warning strings.
    """
    images = dict(images or {})
    if warnings is None:
        warnings = []
    root = parse_xml(path)
    if root.tag != "map":
        raise TmxError(f"{path}: not a TMX map (root <{root.tag}>)")
    orientation = root.get("orientation", "orthogonal")
    if orientation != "orthogonal":
        raise TmxError(f"{path}: {orientation} maps are not supported; Plunge tilemaps are orthogonal")
    where = os.path.basename(path)
    tile_w = int_attr(root, "tilewidth", where)
    tile_h = int_attr(root, "tileheight", where)
    infinite = root.get("infinite", "0") == "1"
    map_dir = os.path.dirname(os.path.abspath(path))

    used_images = set()
    tilesets = [load_tileset(el, map_dir, images, used_images, warnings) for el in root.findall("tileset")]
    tilesets.sort(key=lambda t: t.firstgid)
    for a, b in zip(tilesets, tilesets[1:]):
        if a.firstgid + a.count > b.firstgid:
            raise TmxError(f"{where}: tilesets {a.name!r} and {b.name!r} overlap in gid range")
    apply_solid_specs(tilesets, solid)
    for ts in tilesets:
        finish_solid(ts)
    resolve = Resolver(tilesets)

    flat = []
    walk_layers(root, Ctx(), flat)
    blocks = {}
    for el, _ in flat:
        if el.tag == "layer":
            blocks[id(el)] = layer_blocks(el, layer_where(el), infinite)

    if infinite:
        all_blocks = [b for bs in blocks.values() for b in bs]
        if all_blocks:
            x0 = min(b[0] for b in all_blocks)
            y0 = min(b[1] for b in all_blocks)
            width = max(b[0] + b[2] for b in all_blocks) - x0
            height = max(b[1] + b[3] for b in all_blocks) - y0
        else:
            x0, y0, width, height = 0, 0, 0, 0
    else:
        x0, y0 = 0, 0
        width = int_attr(root, "width", where)
        height = int_attr(root, "height", where)
    cells = width * height
    shift_x = -x0 * tile_w  # pixel shift applied to absolute positions (objects, image layers)
    shift_y = -y0 * tile_h

    tile_layers = [(el, ctx) for el, ctx in flat if el.tag == "layer"]
    collide = choose_collision_layers(tile_layers, collide_layers)

    solid_grid = [0] * cells
    layers = []
    for el, ctx in flat:
        lwhere = layer_where(el)
        if el.tag == "layer":
            layers.extend(tile_layer(el, ctx, blocks[id(el)], x0, y0, width, height, resolve, lwhere,
                solid_grid if id(el) in collide else None))
        elif el.tag == "objectgroup":
            d = layer_base("objects", el, ctx, lwhere)
            dx = ctx.ox + shift_x
            dy = ctx.oy + shift_y
            d["objects"] = [parse_object(o, dx, dy, resolve, lwhere) for o in el.findall("object")]
            layers.append(d)
        else:
            layers.append(image_layer(el, ctx, map_dir, images, used_images, shift_x, shift_y, lwhere))

    unused = sorted(set(images) - used_images)
    if unused:
        raise TmxError(f"--image: no image named {', '.join(unused)} in this map")

    out = {
        "format": FORMAT,
        "version": VERSION,
        "name": os.path.splitext(os.path.basename(path))[0],
        "width": width,
        "height": height,
        "tileWidth": tile_w,
        "tileHeight": tile_h,
        "properties": parse_properties(root, where),
        "tilesets": [ts.out for ts in tilesets],
        "layers": layers,
        "solid": solid_grid,
    }
    background = color_attr(root, "backgroundcolor")
    if background:
        out["background"] = background
    if infinite:
        out["origin"] = {"x": x0, "y": y0}
    return out


def choose_collision_layers(tile_layers, names):
    if names is not None:
        wanted = set(names)
        chosen = set()
        found = set()
        for el, ctx in tile_layers:
            name = el.get("name", "")
            full = f"{ctx.group}/{name}" if ctx.group else name
            for key in (name, full):
                if key in wanted:
                    chosen.add(id(el))
                    found.add(key)
        missing = sorted(wanted - found)
        if missing:
            raise TmxError(f"--collide-layer: no tile layer named {', '.join(repr(m) for m in missing)}")
        return chosen
    flags = {}
    for el, _ in tile_layers:
        flags[id(el)] = flag_from(parse_properties(el, layer_where(el)), LAYER_COLLISION_PROPERTIES)
    if any(f is True for f in flags.values()):
        return {k for k, f in flags.items() if f is True}
    return {k for k, f in flags.items() if f is not False}


def tile_layer(el, ctx, blocks, x0, y0, width, height, resolve, where, solid_grid):
    cells = width * height
    parts = {}  # tileset index -> (data, flips)
    tilesets = resolve.tilesets
    for bx, by, bw, bh, gids in blocks:
        for j in range(bh):
            y = by + j - y0
            if not 0 <= y < height:
                continue
            row = j * bw
            for i in range(bw):
                g = gids[row + i]
                gid = g & GID_MASK
                if gid == 0:
                    continue
                x = bx + i - x0
                if not 0 <= x < width:
                    continue
                hit = resolve(gid)
                if hit is None:
                    raise TmxError(f"{where} cell ({x + x0},{y + y0}): gid {gid} belongs to no tileset")
                index, local = hit
                part = parts.get(index)
                if part is None:
                    part = ([0] * cells, [0] * cells)
                    parts[index] = part
                cell = y * width + x
                part[0][cell] = local
                part[1][cell] = flips_of(g)
                if solid_grid is not None and local in tilesets[index - 1].solid:
                    solid_grid[cell] = 1
    out = []
    for index in sorted(parts) or [0]:
        d = layer_base("tiles", el, ctx, where)
        d["offsetX"] = clean(ctx.ox)
        d["offsetY"] = clean(ctx.oy)
        d["tileset"] = index
        if index == 0:
            d["data"] = [0] * cells
        else:
            data, flips = parts[index]
            d["data"] = data
            if any(flips):
                d["flips"] = flips
        out.append(d)
    return out


def image_layer(el, ctx, map_dir, images, used_images, shift_x, shift_y, where):
    d = layer_base("image", el, ctx, where)
    d["offsetX"] = clean(ctx.ox + shift_x)
    d["offsetY"] = clean(ctx.oy + shift_y)
    d["repeatX"] = el.get("repeatx", "0") == "1"
    d["repeatY"] = el.get("repeaty", "0") == "1"
    img = el.find("image")
    src = img.get("source") if img is not None else None
    if not src:
        d["image"] = ""
        d["imageWidth"] = 0
        d["imageHeight"] = 0
        return d
    w, h = image_size(img, os.path.normpath(os.path.join(map_dir, src)), where)
    d["image"] = image_stem(src, images, used_images)
    d["imageWidth"] = w
    d["imageHeight"] = h
    return d


def dumps(data):
    """Deterministic compact JSON: sorted keys, no spaces, one trailing newline."""
    return json.dumps(data, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False) + "\n"


def parse_image_renames(pairs):
    out = {}
    for pair in pairs:
        old, sep, new = pair.partition("=")
        old, new = old.strip(), new.strip()
        if not sep or not old or not new:
            raise TmxError(f"--image {pair!r}: expected OLD=NEW (image file stems)")
        out[old] = new
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog="tmx2json.py",
        description="Convert a Tiled .tmx map (orthogonal) to Plunge tilemap JSON (docs/engine/tilemap-format.md).",
    )
    ap.add_argument("input", help="the .tmx file")
    ap.add_argument("-o", "--output", help="output .json file (default: standard output)")
    ap.add_argument("--solid", action="append", default=[], metavar="[TILESET:]IDS",
        help="mark tiles solid, e.g. 1-12,40 or tiles:5 (1-based local ids; tileset name or 1-based index, "
        "default the first tileset); repeatable")
    ap.add_argument("--collide-layer", action="append", dest="collide_layers", metavar="NAME",
        help="tile layer that makes up the collision grid (default: decided by layer properties); repeatable")
    ap.add_argument("--image", action="append", default=[], metavar="OLD=NEW",
        help="rename an image token (file stem), e.g. tilemap_packed=dungeon; repeatable")
    args = ap.parse_args(argv)
    warnings = []
    try:
        data = convert(args.input, solid=args.solid, collide_layers=args.collide_layers,
            images=parse_image_renames(args.image), warnings=warnings)
    except TmxError as e:
        print(f"tmx2json: error: {e}", file=sys.stderr)
        return 1
    for w in warnings:
        print(f"tmx2json: warning: {w}", file=sys.stderr)
    text = dumps(data)
    if args.output:
        folder = os.path.dirname(os.path.abspath(args.output))
        os.makedirs(folder, exist_ok=True)
        with open(args.output, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        print(
            f"tmx2json: wrote {args.output}: {data['width']}x{data['height']} tiles of "
            f"{data['tileWidth']}x{data['tileHeight']}, {len(data['layers'])} layers, "
            f"{len(data['tilesets'])} tilesets, {sum(data['solid'])} solid cells",
            file=sys.stderr,
        )
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
