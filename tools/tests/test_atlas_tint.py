"""Tests for `tools/atlas.py tint` (tinted copies of atlas sheets, docs/engine/sprites.md).

    python3 -m unittest tools/tests/test_atlas_tint.py
"""

import contextlib
import io
import json
import os
import shutil
import struct
import sys
import tempfile
import unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(TESTS)
sys.path.insert(0, TOOLS)

import atlas  # noqa: E402


def rgba(*pixels):
    return bytes(v for px in pixels for v in px)


class TintPngTest(unittest.TestCase):
    def roundtrip(self, png):
        return atlas.decode_png(atlas.encode_png(png))

    def test_multiply_rgba_keeps_alpha(self):
        src = atlas.Png(2, 1, 8, 6, rows=[rgba((200, 100, 50, 255), (255, 255, 255, 0))])
        out = self.roundtrip(atlas.tint_png(src, (255, 128, 0), "multiply"))
        self.assertEqual((out.color, out.depth), (6, 8))
        self.assertEqual(out.rows, [rgba((200, 50, 0, 255), (255, 128, 0, 0))])

    def test_fill_makes_a_silhouette(self):
        src = atlas.Png(2, 1, 8, 6, rows=[rgba((10, 20, 30, 200), (1, 2, 3, 0))])
        out = atlas.tint_png(src, (255, 255, 255), "fill")
        self.assertEqual(out.rows, [rgba((255, 255, 255, 200), (255, 255, 255, 0))])

    def test_palette_keeps_palette_and_transparency(self):
        palette = bytes((0, 0, 0, 200, 100, 50))
        src = atlas.Png(8, 1, 1, 3, palette=palette, transparency=b"\x00", rows=[bytes((0b01010101,))])
        out = self.roundtrip(atlas.tint_png(src, (255, 0, 255), "fill"))
        self.assertEqual((out.color, out.depth), (3, 1))
        self.assertEqual(out.palette, bytes((255, 0, 255, 255, 0, 255)))
        self.assertEqual(out.transparency, b"\x00")
        self.assertEqual(out.rows, [bytes((0b01010101,))])
        half = atlas.tint_png(src, (128, 128, 128), "multiply")
        self.assertEqual(half.palette, bytes((0, 0, 0, 100, 50, 25)))

    def test_gray_alpha_and_low_depth_gray_become_rgba(self):
        ga = atlas.Png(1, 1, 8, 4, rows=[bytes((100, 77))])
        self.assertEqual(atlas.tint_png(ga, (255, 0, 0), "multiply").rows, [rgba((100, 0, 0, 77))])
        g2 = atlas.Png(4, 1, 2, 0, rows=[bytes((0b00011011,))])  # samples 0, 1, 2, 3
        out = atlas.tint_png(g2, (255, 255, 255), "multiply")
        self.assertEqual(out.rows, [rgba((0, 0, 0, 255), (85, 85, 85, 255), (170, 170, 170, 255),
                                         (255, 255, 255, 255))])

    def test_rgb_colour_key_becomes_transparent(self):
        key = struct.pack(">HHH", 255, 0, 255)
        src = atlas.Png(2, 1, 8, 2, transparency=key, rows=[bytes((255, 0, 255, 10, 20, 30))])
        out = atlas.tint_png(src, (255, 255, 255), "fill")
        self.assertEqual(out.rows, [rgba((255, 255, 255, 0), (255, 255, 255, 255))])

    def test_sixteen_bit_scales_to_eight(self):
        row = struct.pack(">4H", 65535, 32896, 0, 65535)
        out = atlas.tint_png(atlas.Png(1, 1, 16, 6, rows=[row]), (255, 255, 255), "multiply")
        self.assertEqual(out.rows, [rgba((255, 128, 0, 255))])

    def test_parse_color(self):
        self.assertEqual(atlas.parse_color("#fff"), (255, 255, 255))
        self.assertEqual(atlas.parse_color("FF8000"), (255, 128, 0))
        for bad in ("#ff", "#gggggg", "red"):
            with self.assertRaises(atlas.AtlasError):
                atlas.parse_color(bad)


class TintCommandTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.src = os.path.join(self.dir, "hero.png")
        with open(self.src, "wb") as f:
            f.write(atlas.encode_png(atlas.Png(2, 1, 8, 6, rows=[rgba((10, 20, 30, 255), (0, 0, 0, 0))])))
        self.atlas = os.path.join(self.dir, "hero.json")
        doc = atlas.init_atlas(self.src, None, 1, 1)
        with open(self.atlas, "w", encoding="utf-8") as f:
            f.write(atlas.dumps(doc))

    def tearDown(self):
        shutil.rmtree(self.dir)

    def run_tool(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = atlas.main(list(argv))
        return code, out.getvalue() + err.getvalue()

    def test_writes_the_tinted_png_and_records_the_tint(self):
        dst = os.path.join(self.dir, "out", "hero_white.png")
        code, text = self.run_tool("tint", self.src, "--color", "#ffffff", "--mode", "fill", "-o", dst,
                                   "--atlas", self.atlas, "--name", "flash")
        self.assertEqual(code, 0, text)
        with open(dst, "rb") as f:
            png = atlas.decode_png(f.read())
        self.assertEqual(png.rows, [rgba((255, 255, 255, 255), (255, 255, 255, 0))])
        with open(self.atlas, encoding="utf-8") as f:
            doc = json.load(f)
        self.assertEqual(doc["tints"], {"flash": "hero_white"})
        self.assertEqual(atlas.validate(doc), [])

    def test_default_mode_is_multiply_and_atlas_is_optional(self):
        dst = os.path.join(self.dir, "hero_red.png")
        code, text = self.run_tool("tint", self.src, "--color", "#f00", "-o", dst)
        self.assertEqual(code, 0, text)
        with open(dst, "rb") as f:
            self.assertEqual(atlas.decode_png(f.read()).rows, [rgba((10, 0, 0, 255), (0, 0, 0, 0))])
        with open(self.atlas, encoding="utf-8") as f:
            self.assertNotIn("tints", json.load(f))

    def test_errors(self):
        dst = os.path.join(self.dir, "x.png")
        code, text = self.run_tool("tint", self.src, "--color", "#fff", "-o", dst, "--atlas", self.atlas)
        self.assertEqual(code, 1)
        self.assertIn("--name", text)
        code, text = self.run_tool("tint", self.src, "--color", "nope", "-o", dst)
        self.assertEqual(code, 1)
        self.assertIn("#rrggbb", text)
        other = os.path.join(self.dir, "other.json")
        doc = atlas.init_atlas(self.src, None, 1, 1)
        doc["imageWidth"] = 4
        with open(other, "w", encoding="utf-8") as f:
            f.write(atlas.dumps(doc))
        code, text = self.run_tool("tint", self.src, "--color", "#fff", "-o", dst, "--atlas", other, "--name", "a")
        self.assertEqual(code, 1)
        self.assertIn("4x1", text)


if __name__ == "__main__":
    unittest.main()
