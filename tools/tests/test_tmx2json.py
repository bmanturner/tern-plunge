"""Tests for tools/tmx2json.py and tools/atlas.py.

    python3 -m unittest discover -s tools/tests -p 'test_tmx2json.py'
"""

import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

TESTS = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(TESTS)
REPO = os.path.dirname(TOOLS)
FIXTURES = os.path.join(TESTS, "fixtures")
KENNEY = os.path.join(REPO, "assets-src", "kenney")
DUNGEON = os.path.join(KENNEY, "tiny-dungeon", "Tiled", "sampleMap.tmx")
PLATFORMER_A = os.path.join(KENNEY, "pixel-platformer", "Tiled", "tilemap-example-a.tmx")
PLATFORMER_B = os.path.join(KENNEY, "pixel-platformer", "Tiled", "tilemap-example-b.tmx")

sys.path.insert(0, TOOLS)

import atlas  # noqa: E402
from tmx2json import TmxError, convert, dumps  # noqa: E402

MAP_KEYS = {"format", "version", "name", "width", "height", "tileWidth", "tileHeight", "properties", "tilesets",
            "layers", "solid"}
TILESET_KEYS = {"name", "image", "imageWidth", "imageHeight", "tileWidth", "tileHeight", "spacing", "margin",
                "columns", "count", "offsetX", "offsetY", "properties", "tiles", "solid"}
LAYER_KEYS = {"type", "id", "name", "visible", "opacity", "parallaxX", "parallaxY", "properties"}
OBJECT_KEYS = {"id", "name", "type", "shape", "x", "y", "width", "height", "rotation", "visible"}


def fixture(name):
    return os.path.join(FIXTURES, name)


def at(data, lay, key, x, y):
    """Value of `key` ("data" or "flips") of a tile layer at cell (x, y)."""
    return lay[key][y * data["width"] + x]


def layers_named(data, name):
    return [lay for lay in data["layers"] if lay["name"] == name]


def layer(data, name):
    found = layers_named(data, name)
    assert len(found) == 1, f"{len(found)} layers named {name!r}"
    return found[0]


class FormatMixin:
    """Checks a converted map against docs/engine/tilemap-format.md."""

    def assertFormat(self, data):
        self.assertTrue(MAP_KEYS <= set(data), MAP_KEYS - set(data))
        self.assertEqual(data["format"], "plunge-tilemap")
        self.assertEqual(data["version"], 1)
        cells = data["width"] * data["height"]
        self.assertEqual(len(data["solid"]), cells)
        self.assertTrue(set(data["solid"]) <= {0, 1})
        for ts in data["tilesets"]:
            self.assertEqual(set(ts), TILESET_KEYS)
            self.assertEqual(ts["solid"], sorted(ts["solid"]))
            for key, entry in ts["tiles"].items():
                self.assertTrue(1 <= int(key) <= ts["count"])
                self.assertTrue(set(entry) <= {"type", "properties", "animation", "shapes"})
        for lay in data["layers"]:
            self.assertTrue(LAYER_KEYS <= set(lay), LAYER_KEYS - set(lay))
            if lay["type"] == "tiles":
                self.assertEqual(len(lay["data"]), cells)
                self.assertTrue(0 <= lay["tileset"] <= len(data["tilesets"]))
                if lay["tileset"]:
                    count = data["tilesets"][lay["tileset"] - 1]["count"]
                    self.assertTrue(all(0 <= v <= count for v in lay["data"]))
                else:
                    self.assertFalse(any(lay["data"]))
                if "flips" in lay:
                    self.assertEqual(len(lay["flips"]), cells)
                    self.assertTrue(any(lay["flips"]))
                    self.assertTrue(set(lay["flips"]) <= set(range(8)))
                self.assertIn("offsetX", lay)
            elif lay["type"] == "objects":
                self.assertNotIn("offsetX", lay)
                for obj in lay["objects"]:
                    self.assertTrue(OBJECT_KEYS <= set(obj), OBJECT_KEYS - set(obj))
            else:
                self.assertEqual(lay["type"], "image")
                self.assertIn("image", lay)
        json.loads(dumps(data))


# ----------------------------------------------------------------------------------------------
# Kenney samples


class KenneySamples(FormatMixin, unittest.TestCase):
    def test_tiny_dungeon(self):
        data = convert(DUNGEON)
        self.assertFormat(data)
        self.assertEqual((data["width"], data["height"], data["tileWidth"], data["tileHeight"]), (32, 20, 16, 16))
        self.assertEqual(data["name"], "sampleMap")
        self.assertEqual([lay["name"] for lay in data["layers"]], ["Dungeon", "Objects", "Carts"])
        self.assertEqual(len(data["tilesets"]), 1)
        ts = data["tilesets"][0]
        self.assertEqual(ts["image"], "tilemap")
        self.assertEqual((ts["imageWidth"], ts["imageHeight"]), (203, 186))
        self.assertEqual((ts["tileWidth"], ts["tileHeight"], ts["spacing"], ts["margin"]), (16, 16, 1, 0))
        self.assertEqual((ts["columns"], ts["count"]), (12, 132))
        dungeon = layer(data, "Dungeon")
        self.assertEqual(dungeon["tileset"], 1)
        self.assertEqual(at(data, dungeon, "data", 0, 0), 14)
        self.assertEqual(at(data, dungeon, "flips", 0, 0), 0)
        self.assertEqual(at(data, dungeon, "data", 1, 0), 51)  # gid 1610612787: vertical + diagonal
        self.assertEqual(at(data, dungeon, "flips", 1, 0), 6)
        self.assertEqual(at(data, dungeon, "data", 5, 0), 13)  # gid 3221225485: horizontal + vertical
        self.assertEqual(at(data, dungeon, "flips", 5, 0), 3)
        self.assertEqual(at(data, layer(data, "Objects"), "data", 13, 1), 64)
        self.assertEqual(at(data, layer(data, "Objects"), "data", 0, 0), 0)
        self.assertEqual(at(data, layer(data, "Carts"), "data", 7, 16), 56)
        self.assertNotIn("flips", layer(data, "Carts"))
        self.assertEqual(sum(data["solid"]), 0)  # Kenney's tileset has no properties

    def test_tiny_dungeon_solid_option(self):
        data = convert(DUNGEON, solid=["1-4"], collide_layers=["Dungeon"])
        self.assertEqual(data["tilesets"][0]["solid"], [1, 2, 3, 4])
        width = data["width"]
        self.assertEqual(data["solid"][0 * width + 0], 0)  # tile 14
        self.assertEqual(data["solid"][0 * width + 3], 1)  # tile 1
        self.assertEqual(data["solid"][0 * width + 9], 1)  # tile 2
        dungeon = layer(data, "Dungeon")
        expected = sum(1 for v in dungeon["data"] if 1 <= v <= 4)
        self.assertEqual(sum(data["solid"]), expected)

    def test_image_rename(self):
        data = convert(DUNGEON, images={"tilemap": "dungeon"})
        self.assertEqual(data["tilesets"][0]["image"], "dungeon")
        with self.assertRaises(TmxError):
            convert(DUNGEON, images={"nope": "x"})

    def test_platformer_a(self):
        data = convert(PLATFORMER_A)
        self.assertFormat(data)
        self.assertEqual((data["width"], data["height"], data["tileWidth"], data["tileHeight"]), (26, 15, 18, 18))
        self.assertEqual([lay["name"] for lay in data["layers"]],
                         ["Tiles", "Tiles (layer A)", "Tiles (layer B)", "Characters"])
        chars, tiles = data["tilesets"]
        self.assertEqual((chars["name"], chars["image"]), ("tileset-characters", "tilemap-characters_packed"))
        self.assertEqual((chars["imageWidth"], chars["imageHeight"], chars["tileWidth"], chars["tileHeight"]),
                         (216, 72, 24, 24))
        self.assertEqual((chars["columns"], chars["count"], chars["spacing"]), (9, 27, 0))
        self.assertEqual((chars["offsetX"], chars["offsetY"]), (-3, 0))
        self.assertEqual((tiles["name"], tiles["image"]), ("tileset-tiles", "tilemap_packed"))
        self.assertEqual((tiles["imageWidth"], tiles["imageHeight"], tiles["tileWidth"]), (360, 162, 18))
        self.assertEqual((tiles["columns"], tiles["count"]), (20, 180))
        ground = layer(data, "Tiles")
        self.assertEqual(ground["tileset"], 2)
        self.assertEqual(at(data, ground, "data", 0, 0), 132 - 27)
        self.assertEqual(at(data, ground, "data", 1, 0), 150 - 27)
        characters = layer(data, "Characters")
        self.assertEqual(characters["tileset"], 1)
        self.assertEqual(at(data, characters, "data", 21, 2), 22)
        self.assertEqual(at(data, characters, "data", 5, 7), 1)  # gid 2147483649: horizontal flip
        self.assertEqual(at(data, characters, "flips", 5, 7), 1)

    def test_platformer_b(self):
        data = convert(PLATFORMER_B)
        self.assertFormat(data)
        self.assertEqual((data["width"], data["height"]), (26, 15))
        self.assertEqual([lay["name"] for lay in data["layers"]], ["Tiles", "Tiles (layer)", "Water", "Characters"])
        ground = layer(data, "Tiles")
        self.assertEqual(at(data, ground, "data", 4, 0), 143 - 27)
        self.assertEqual(at(data, ground, "data", 0, 1), 143 - 27)  # gid 2684354703: horizontal + diagonal
        self.assertEqual(at(data, ground, "flips", 0, 1), 5)
        self.assertEqual(at(data, layer(data, "Characters"), "data", 21, 1), 26)

    def test_stable_output(self):
        for path in (DUNGEON, PLATFORMER_A, PLATFORMER_B):
            self.assertEqual(dumps(convert(path)), dumps(convert(path)))

    def test_cli_writes_the_same_json(self):
        tmp = tempfile.mkdtemp()
        try:
            texts = []
            for run in range(2):
                out = os.path.join(tmp, f"map{run}.json")
                proc = subprocess.run([sys.executable, os.path.join(TOOLS, "tmx2json.py"), DUNGEON, "-o", out,
                                       "--solid", "1-4"], capture_output=True, text=True)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                with open(out, encoding="utf-8") as f:
                    texts.append(f.read())
            self.assertEqual(texts[0], texts[1])
            self.assertEqual(texts[0], dumps(convert(DUNGEON, solid=["1-4"])))
            proc = subprocess.run([sys.executable, os.path.join(TOOLS, "tmx2json.py"), DUNGEON, "--solid", "999"],
                                  capture_output=True, text=True)
            self.assertEqual(proc.returncode, 1)
            self.assertIn("tmx2json: error:", proc.stderr)
        finally:
            shutil.rmtree(tmp)


# ----------------------------------------------------------------------------------------------
# Hand-written fixtures


GROUND_DATA = [1, 2, 3, 0, 4, 5, 6, 1, 0, 0, 7, 8]
GROUND_FLIPS = [0, 0, 0, 0, 1, 2, 4, 3, 0, 0, 0, 0]


class Fixtures(FormatMixin, unittest.TestCase):
    def test_csv_tilesets_and_flips(self):
        data = convert(fixture("csv.tmx"))
        self.assertFormat(data)
        self.assertEqual(data["properties"], {"title": "Fixture", "level": 3})
        self.assertEqual(data["background"], "#ff102030")
        self.assertNotIn("origin", data)

        external, embedded = data["tilesets"]
        self.assertEqual((external["name"], external["image"]), ("fixture", "fixture_tiles"))
        self.assertEqual((external["offsetX"], external["offsetY"]), (1, -2))
        self.assertEqual(external["properties"], {"kind": "fixture"})
        self.assertEqual(external["solid"], [1, 2, 5])  # property, collision object, collides; not 3 (solid=false)
        self.assertEqual(external["tiles"]["2"]["shapes"],
                         [{"id": 1, "name": "", "type": "", "shape": "rect", "x": 0, "y": 4, "width": 8, "height": 4,
                           "rotation": 0, "visible": True}])
        self.assertEqual(external["tiles"]["3"]["properties"], {"solid": False})
        self.assertEqual(external["tiles"]["3"]["shapes"][0]["points"], [0, 0, 8, 0, 0, 8])
        self.assertEqual(external["tiles"]["4"],
                         {"type": "water", "animation": [{"ms": 100, "tile": 4}, {"ms": 150, "tile": 5}]})

        self.assertEqual((embedded["name"], embedded["image"]), ("embedded", "embedded_sheet"))
        self.assertEqual((embedded["spacing"], embedded["margin"]), (1, 2))
        self.assertEqual((embedded["columns"], embedded["count"]), (4, 8))  # derived from the image size
        self.assertEqual(embedded["solid"], [2])

        ground = layer(data, "ground")
        self.assertEqual(ground["tileset"], 1)
        self.assertEqual(ground["data"], GROUND_DATA)
        self.assertEqual(ground["flips"], GROUND_FLIPS)

        decor = layers_named(data, "decor")  # mixes two tilesets: split in tileset order
        self.assertEqual([d["tileset"] for d in decor], [1, 2])
        self.assertEqual([d["id"] for d in decor], [2, 2])
        self.assertEqual(decor[0]["data"], [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0])
        self.assertEqual(decor[1]["data"], [1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0])

        hidden = layer(data, "hidden")
        self.assertEqual(hidden["tileset"], 0)
        self.assertEqual(hidden["data"], [0] * 12)
        self.assertEqual((hidden["visible"], hidden["opacity"]), (False, 0.5))
        self.assertEqual((hidden["offsetX"], hidden["offsetY"], hidden["parallaxX"]), (4, -4, 0.5))
        self.assertEqual([lay["name"] for lay in data["layers"]], ["ground", "decor", "decor", "hidden"])

        self.assertEqual(data["solid"], [1, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 0])

    def test_collision_layer_choice(self):
        data = convert(fixture("csv.tmx"), collide_layers=["ground"])
        self.assertEqual(data["solid"], [1, 1, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0])
        with self.assertRaises(TmxError):
            convert(fixture("csv.tmx"), collide_layers=["nope"])

    def test_solid_option(self):
        data = convert(fixture("csv.tmx"), solid=["3", "embedded:1", "2:3-4"])
        self.assertEqual(data["tilesets"][0]["solid"], [1, 2, 3, 5])
        self.assertEqual(data["tilesets"][1]["solid"], [1, 2, 3, 4])
        for bad in (["9"], ["nope:1"], ["3:1"], ["x"], ["4-2"]):
            with self.assertRaises(TmxError, msg=bad):
                convert(fixture("csv.tmx"), solid=bad)

    def test_every_encoding(self):
        data = convert(fixture("encodings.tmx"))
        self.assertFormat(data)
        names = [lay["name"] for lay in data["layers"]]
        self.assertEqual(names, ["csv", "base64", "zlib", "gzip", "xml"])
        for lay in data["layers"]:
            self.assertEqual(lay["data"], GROUND_DATA, lay["name"])
            self.assertEqual(lay["flips"], GROUND_FLIPS, lay["name"])

    def test_groups_objects_and_properties(self):
        data = convert(fixture("objects.tmx"))
        self.assertFormat(data)
        self.assertEqual([lay["name"] for lay in data["layers"]], ["floor", "things", "sky"])

        floor = layer(data, "floor")
        self.assertEqual(floor["group"], "world")
        self.assertEqual((floor["offsetX"], floor["offsetY"]), (11, 22))
        self.assertEqual((floor["opacity"], floor["visible"]), (0.25, True))
        self.assertEqual((floor["parallaxX"], floor["parallaxY"]), (0.5, 1))
        self.assertEqual(floor["tint"], "#ff0000")
        self.assertEqual(floor["properties"], {"note": "floor tiles"})
        self.assertEqual(sum(data["solid"]), 12)  # the ring of solid tile 1

        things = layer(data, "things")
        self.assertEqual(things["type"], "objects")
        self.assertEqual(things["group"], "world/inner")
        self.assertEqual((things["visible"], things["opacity"]), (False, 0.5))
        self.assertEqual((things["parallaxX"], things["parallaxY"]), (0.5, 2))
        objs = {o["id"]: o for o in things["objects"]}
        self.assertEqual([o["id"] for o in things["objects"]], list(range(1, 9)))

        door = objs[1]
        self.assertEqual((door["name"], door["type"], door["shape"]), ("door", "door", "rect"))
        self.assertEqual((door["x"], door["y"], door["width"], door["height"]), (23, 41, 16, 8))  # + offsets 15, 25
        self.assertEqual(door["properties"], {
            "to": "level2", "count": 3, "speed": 1.5, "locked": True, "glow": "#ff00ff00",
            "music": "../music.ogg", "target": 2, "loot": {"gold": 5}, "sign": "first line\nsecond line",
        })
        self.assertEqual((objs[2]["type"], objs[2]["shape"], objs[2]["x"], objs[2]["y"]), ("hero", "point", 19, 29))
        self.assertNotIn("properties", objs[2])
        self.assertEqual((objs[3]["shape"], objs[3]["width"], objs[3]["height"]), ("ellipse", 10, 6))
        self.assertEqual((objs[4]["shape"], objs[4]["points"]), ("polygon", [0, 0, 8, 0, 8, 8]))
        self.assertEqual((objs[5]["shape"], objs[5]["x"], objs[5]["y"]), ("polyline", 16.5, 27.25))
        self.assertEqual(objs[5]["points"], [0, 0, 3.5, 1])
        tile = objs[6]
        self.assertEqual((tile["shape"], tile["tileset"], tile["tile"], tile["flips"]), ("tile", 1, 5, 1))
        self.assertEqual((tile["x"], tile["y"]), (31, 49))
        self.assertEqual((objs[7]["shape"], objs[7]["text"]), ("text", "Hello"))
        self.assertEqual((objs[8]["rotation"], objs[8]["visible"]), (45, False))

        sky = layer(data, "sky")
        self.assertEqual(sky["type"], "image")
        self.assertNotIn("group", sky)
        self.assertEqual((sky["image"], sky["imageWidth"], sky["imageHeight"]), ("sky", 64, 32))
        self.assertEqual((sky["offsetX"], sky["offsetY"], sky["repeatX"], sky["repeatY"]), (3, 4, True, False))

    def test_infinite_chunks(self):
        data = convert(fixture("infinite.tmx"))
        self.assertFormat(data)
        self.assertEqual((data["width"], data["height"]), (6, 4))
        self.assertEqual(data["origin"], {"x": -2, "y": -2})
        expected = [0] * 24
        expected[0] = 1
        expected[1 * 6 + 1] = 2
        expected[2 * 6 + 5] = 3
        expected[3 * 6 + 4] = 4
        self.assertEqual(layer(data, "ground")["data"], expected)
        self.assertEqual(sum(data["solid"]), 2)  # tiles 1 and 2
        mark = layer(data, "marks")["objects"][0]
        self.assertEqual((mark["x"], mark["y"]), (16, 16))

    def test_fixtures_are_stable(self):
        for name in ("csv.tmx", "encodings.tmx", "objects.tmx", "infinite.tmx"):
            self.assertEqual(dumps(convert(fixture(name))), dumps(convert(fixture(name))))


# ----------------------------------------------------------------------------------------------
# Unsupported input


EMBEDDED = ('<tileset firstgid="1" name="t" tilewidth="8" tileheight="8" tilecount="4" columns="2">'
            '<image source="t.png" width="16" height="16"/></tileset>')


class Errors(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def convert_text(self, body, orientation="orthogonal", tileset=EMBEDDED):
        path = os.path.join(self.tmp, "m.tmx")
        with open(path, "w", encoding="utf-8") as f:
            f.write(f'<?xml version="1.0" encoding="UTF-8"?><map orientation="{orientation}" width="2" height="1" '
                    f'tilewidth="8" tileheight="8" infinite="0">{tileset}{body}</map>')
        return convert(path)

    def assertFails(self, fragment, body, **kw):
        with self.assertRaises(TmxError) as ctx:
            self.convert_text(body, **kw)
        self.assertIn(fragment, str(ctx.exception))

    def test_orientations(self):
        for orientation in ("isometric", "staggered", "hexagonal"):
            self.assertFails(orientation, "", orientation=orientation)

    def test_bad_layers(self):
        layer_xml = '<layer id="1" name="l" width="2" height="1"><data encoding="{}"{}>{}</data></layer>'
        self.assertFails("zstd", layer_xml.format("base64", ' compression="zstd"', "AAAA"))
        self.assertFails("no tileset", layer_xml.format("csv", "", "1,5"))
        self.assertFails("expected 2 tiles", layer_xml.format("csv", "", "1,2,3"))
        self.assertFails("base64", layer_xml.format("base64", "", "not base64!"))

    def test_bad_objects_and_tilesets(self):
        self.assertFails("template", '<objectgroup id="1" name="o"><object id="1" template="a.tx"/></objectgroup>')
        self.assertFails("image-collection", "",
                         tileset='<tileset firstgid="1" name="c" tilewidth="8" tileheight="8" tilecount="1" '
                                 'columns="0"><tile id="0"><image source="a.png" width="8" height="8"/></tile>'
                                 '</tileset>')

    def test_minimal_map(self):
        data = self.convert_text('<layer id="1" name="l" width="2" height="1"><data encoding="csv">4,0</data></layer>')
        self.assertEqual(data["layers"][0]["data"], [4, 0])
        self.assertNotIn("flips", data["layers"][0])


# ----------------------------------------------------------------------------------------------
# tools/atlas.py


def raw_png(png, kind):
    """PNG bytes with every row filtered with `kind` (exercises each unfilter path)."""
    bpp = max(1, png.bits_per_pixel() // 8)
    stream = bytearray()
    prev = bytes(png.stride())
    for row in png.rows:
        stream.append(kind)
        stream += row if kind == 0 else atlas._filter_row(kind, row, prev, bpp)
        prev = row
    return (atlas.PNG_SIGNATURE
            + atlas._chunk(b"IHDR", struct.pack(">IIBBBBB", png.width, png.height, png.depth, png.color, 0, 0, 0))
            + atlas._chunk(b"IDAT", zlib.compress(bytes(stream)))
            + atlas._chunk(b"IEND", b""))


def rgba_image(w, h):
    rows = [bytes(((x * 37 + y * 11 + c * 53) * (c + 1)) & 0xFF for x in range(w) for c in range(4)) for y in range(h)]
    return atlas.Png(w, h, 8, 6, rows=rows)


class Atlas(unittest.TestCase):
    TINY = os.path.join(KENNEY, "tiny-dungeon", "Tilemap", "tilemap.png")
    TINY_PACKED = os.path.join(KENNEY, "tiny-dungeon", "Tilemap", "tilemap_packed.png")
    BACKGROUNDS = os.path.join(KENNEY, "pixel-platformer", "Tilemap", "tilemap-backgrounds_packed.png")

    def test_header_and_geometry(self):
        self.assertEqual(atlas.png_size(self.TINY_PACKED), (192, 176))
        geo = atlas.geometry(self.TINY, 16, 16, spacing=1)
        self.assertEqual((geo["image"], geo["imageWidth"], geo["imageHeight"]), ("tilemap", 203, 186))
        self.assertEqual((geo["columns"], geo["count"]), (12, 132))
        self.assertEqual(atlas.frame_rect(geo, 1), (0, 0, 16, 16))
        self.assertEqual(atlas.frame_rect(geo, 14), (17, 17, 16, 16))
        self.assertEqual(atlas.frame_rect(geo, {"x": 3, "y": 4, "w": 5, "h": 6}), (3, 4, 5, 6))

    def test_every_filter_decodes(self):
        png = rgba_image(7, 5)
        for kind in range(5):
            self.assertEqual(atlas.decode_png(raw_png(png, kind)).rows, png.rows, kind)

    def test_encode_round_trip_and_crop(self):
        png = rgba_image(9, 6)
        back = atlas.decode_png(atlas.encode_png(png))
        self.assertEqual((back.width, back.height, back.depth, back.color), (9, 6, 8, 6))
        self.assertEqual(back.rows, png.rows)
        part = atlas.crop_png(back, 2, 1, 4, 3)
        self.assertEqual(part.rows, [row[8:24] for row in png.rows[1:4]])
        with self.assertRaises(atlas.AtlasError):
            atlas.crop_png(back, 6, 0, 4, 1)

    def test_sub_byte_crop(self):
        samples = [[(x + y) % 4 for x in range(11)] for y in range(3)]
        png = atlas.Png(11, 3, 2, 0, rows=[atlas._pack(s, 2) for s in samples])
        part = atlas.decode_png(atlas.encode_png(atlas.crop_png(png, 3, 1, 5, 2)))
        self.assertEqual([atlas._unpack(r, 2, 5) for r in part.rows], [s[3:8] for s in samples[1:3]])

    def test_crop_kenney_sheets(self):
        sheet = atlas.read_png(self.TINY_PACKED)  # 8-bit palette
        frame = atlas.decode_png(atlas.encode_png(atlas.crop_png(sheet, 16, 32, 16, 16)))
        self.assertEqual((frame.width, frame.height, frame.color), (16, 16, 3))
        self.assertEqual(frame.palette, sheet.palette)
        self.assertEqual(frame.rows, [row[16:32] for row in sheet.rows[32:48]])
        bg = atlas.read_png(self.BACKGROUNDS)  # 4-bit palette
        self.assertEqual((bg.depth, bg.color), (4, 3))
        part = atlas.decode_png(atlas.encode_png(atlas.crop_png(bg, 25, 0, 24, 24)))
        self.assertEqual([atlas._unpack(r, 4, 24) for r in part.rows],
                         [atlas._unpack(r, 4, bg.width)[25:49] for r in bg.rows[:24]])

    def test_init_keeps_frames_and_validates(self):
        tmp = tempfile.mkdtemp()
        try:
            out = os.path.join(tmp, "hero.json")
            with open(out, "w", encoding="utf-8") as f:
                json.dump({"frames": {"idle": 85, "big": {"x": 0, "y": 0, "w": 32, "h": 16}},
                           "animations": {"walk": {"frames": ["idle", 86], "fps": 8, "loop": True}}}, f)
            data = atlas.init_atlas(self.TINY_PACKED, out, 16, 16)
            self.assertEqual(data["frames"]["idle"], 85)
            self.assertEqual(data["animations"]["walk"]["frames"], ["idle", 86])
            self.assertEqual((data["columns"], data["count"], data["spacing"]), (12, 132, 0))
            self.assertEqual(atlas.validate(data, self.TINY_PACKED), [])
            self.assertEqual(atlas.dumps(data), atlas.dumps(json.loads(atlas.dumps(data))))
            bad = dict(data, frames={"x": 500}, animations={"a": {"frames": ["missing"], "fps": 0}})
            problems = atlas.validate(bad)
            self.assertEqual(len(problems), 3, problems)
            self.assertTrue(atlas.validate(data, self.TINY))  # wrong image size
        finally:
            shutil.rmtree(tmp)


if __name__ == "__main__":
    unittest.main()
