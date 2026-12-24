"""Tests for the build's `assets` section: TMX maps, atlases, sounds and data → gen/ modules and the manifest
gen/assets.luau, images in [ui.main], sounds and their licences in the package, limits."""

import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import plunge_build  # noqa: E402
from plunge_bundle import bundle  # noqa: E402
from plunge_luau import BuildError  # noqa: E402
from test_build import harness, run_luau, write  # noqa: E402

REPO = os.path.dirname(os.path.dirname(HERE))
LUAU = shutil.which("luau")
KENNEY = os.path.join(REPO, "assets-src", "kenney")
DUNGEON_MAP = os.path.join(KENNEY, "tiny-dungeon", "Tiled", "sampleMap.tmx")
DUNGEON_TSX = os.path.join(KENNEY, "tiny-dungeon", "Tiled", "sampleSheet.tsx")
DUNGEON_PNG = os.path.join(KENNEY, "tiny-dungeon", "Tilemap", "tilemap.png")
CHARS_PNG = os.path.join(KENNEY, "pixel-platformer", "Tilemap", "tilemap-characters_packed.png")


def fake_png(width, height, size):
    """A PNG signature and IHDR chunk padded to `size` bytes (enough for the header and limit checks)."""
    head = b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    head += b"\0\0\0\0"  # CRC (not checked)
    return head + b"\0" * (size - len(head))


def copy(src, root, rel):
    dst = os.path.join(root, rel)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copyfile(src, dst)
    return dst


def atlas_json(image, w, h, tile, spacing, columns, count):
    return json.dumps({
        "format": "plunge-atlas", "version": 1, "image": image, "imageWidth": w, "imageHeight": h,
        "tileWidth": tile, "tileHeight": tile, "spacing": spacing, "margin": 0, "columns": columns, "count": count,
        "frames": {"idle": 1, "run1": 2}, "animations": {"run": {"frames": ["idle", "run1"], "fps": 8, "loop": True}},
    })


@unittest.skipUnless(all(os.path.isfile(p) for p in (DUNGEON_MAP, DUNGEON_TSX, DUNGEON_PNG, CHARS_PNG)),
                     "Kenney samples are not in assets-src/kenney")
class AssetsBuildTest(unittest.TestCase):
    def setUp(self):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix="plunge-assets-test-"))

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def make_project(self, assets=None, images=None):
        r = self.root
        write(r, "engine/tern/pane.css", ".pl-root { width: 100%; }\n")
        write(r, "engine/tern/ui_main.luau", (
            "--!strict\n"
            'local game = require("../../games/demo/main") -- plunge:game\n'
            "return { mount = function() end, game = game }\n"
        ))
        write(r, "engine/tern/host_main.luau", (
            "--!strict\n"
            'local BLOCKS: { any } = { { id = "x", kind = "x" } } -- plunge:blocks\n'
            "return BLOCKS\n"
        ))
        # a pack in assets-src/ (paths resolve against the project root when not in the game)
        copy(DUNGEON_MAP, r, "assets-src/dungeon/Tiled/sampleMap.tmx")
        copy(DUNGEON_TSX, r, "assets-src/dungeon/Tiled/sampleSheet.tsx")
        copy(DUNGEON_PNG, r, "assets-src/dungeon/Tilemap/tilemap.png")
        write(r, "assets-src/clicks/License.txt", "CC0\n")
        write(r, "assets-src/clicks/Audio/click_001.ogg", b"OggS click")
        # the game: an atlas with its sheet beside it, one over the dungeon sheet, data, a plain data file
        copy(CHARS_PNG, r, "games/demo/assets/chars.png")
        write(r, "games/demo/assets/hero.atlas.json", atlas_json("chars", 216, 72, 24, 0, 9, 27))
        write(r, "games/demo/atlases/tiles.json", atlas_json("dungeon", 203, 186, 16, 1, 12, 132))
        write(r, "games/demo/assets/waves.json", json.dumps({"count": 3}))
        write(r, "games/demo/assets/level.json", json.dumps({"width": 40}))
        write(r, "games/demo/assets/coin.wav", b"RIFF coin")
        write(r, "games/demo/main.luau", (
            'local manifest = require("./gen/assets")\n'
            "return { manifest = manifest }\n"
        ))
        if assets is None:
            assets = {
                "atlases": {
                    "hero": "assets/hero.atlas.json",
                    "tiles": {"atlas": "atlases/tiles.json", "png": "assets-src/dungeon/Tilemap/tilemap.png"},
                },
                "maps": {"level1": {"tmx": "assets-src/dungeon/Tiled/sampleMap.tmx", "solid": ["1-12"],
                                    "collide": ["Dungeon"], "image": {"tilemap": "dungeon"}}},
                "sounds": {"jump": {"file": "assets-src/clicks/Audio/click_001.ogg", "volume": 0.5},
                           "coin": "assets/coin.wav"},
                "data": {"waves": "assets/waves.json"},
            }
        cfg = {"id": "demo", "name": "Demo", "version": "0.1.0", "assets": assets}
        if images is not None:
            cfg["images"] = images
        write(r, "games/demo/game.json", json.dumps(cfg))

    def gen_files(self):
        return sorted(os.listdir(os.path.join(self.root, "games/demo/gen")))

    def test_gen_writes_modules_and_a_manifest_that_runs(self):
        self.make_project()
        game = plunge_build.Game("demo", self.root)
        written = plunge_build.gen(game)
        self.assertEqual([os.path.basename(p) for p in written],
                         ["assets.luau", "hero.luau", "level.luau", "level1.luau", "tiles.luau", "waves.luau"])
        # the atlas JSON under assets/ becomes gen/hero.luau only (not also gen/hero.atlas.luau)
        self.assertEqual(self.gen_files(), ["assets.luau", "hero.luau", "level.luau", "level1.json", "level1.luau",
                                            "tiles.luau", "waves.luau"])
        gen_dir = os.path.join(self.root, "games/demo/gen")
        with open(os.path.join(gen_dir, "level1.json")) as f:
            level = json.load(f)
        self.assertEqual(level["name"], "sampleMap")
        self.assertEqual(level["tilesets"][0]["image"], "dungeon")
        self.assertEqual(level["tilesets"][0]["solid"], list(range(1, 13)))
        with open(os.path.join(gen_dir, "assets.luau")) as f:
            manifest = f.read()
        self.assertIn('hero = function() return require("./hero") end,', manifest)
        self.assertIn('level1 = function() return require("./level1") end,', manifest)
        self.assertIn('jump = { id = "jump", path = "sounds/jump.ogg", volume = 0.5 },', manifest)
        self.assertFalse(os.path.exists(os.path.join(self.root, "dist")), "gen copies nothing")

        # stale files go, including a converted map that is no longer listed
        write(self.root, "games/demo/gen/old.json", "{}")
        write(self.root, "games/demo/gen/old.luau", "return 1\n")
        plunge_build.gen(game)
        self.assertNotIn("old.json", self.gen_files())
        self.assertNotIn("old.luau", self.gen_files())

        if LUAU is None:
            return
        probe = write(self.root, "games/demo/probe.luau", (
            'local m = require("./gen/assets")\n'
            "local hero, tiles, map = m.atlases.hero(), m.atlases.tiles(), m.maps.level1()\n"
            "local n = 0\n"
            "for _ in m.images do n += 1 end\n"
            "print(table.concat({ hero.image, hero.animations.run.frames[2], tiles.image, map.name,\n"
            "\tmap.tilesets[1].image, tostring(map.width), m.sounds.jump.id, m.sounds.jump.path,\n"
            "\ttostring(m.sounds.jump.volume), m.sounds.coin.path, tostring(m.data.waves().count),\n"
            "\tm.images.dungeon.path, tostring(m.images.dungeon.width), m.images.chars.path, tostring(n),\n"
            "\ttypeof(m.atlases.hero), typeof(m.sounds.coin) }, ' '))\n"
        ))
        p = subprocess.run([LUAU, probe], cwd=self.root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        out = p.stdout.decode("utf-8", "replace")
        self.assertEqual(p.returncode, 0, out)
        self.assertEqual(out.strip(), "chars run1 dungeon sampleMap dungeon 32 jump sounds/jump.ogg 0.5 "
                                      "sounds/coin.wav 3 images/dungeon.png 203 images/chars.png 2 function table")

    def test_build_ships_images_once_and_sounds_with_their_licence(self):
        self.make_project()
        out = os.path.join(self.root, "dist", "demo")
        report = plunge_build.build("demo", out, root=self.root)
        self.assertEqual(report.warnings, [])
        self.assertIn("  assets:    2 atlases, 1 maps, 2 sounds, 1 data", report.lines)
        names = sorted(os.path.relpath(os.path.join(d, f), out).replace(os.sep, "/")
                       for d, _, fs in os.walk(out) for f in fs)
        for f in ("images/chars.png", "images/dungeon.png", "sounds/jump.ogg", "sounds/coin.wav",
                  "sounds/LICENSE-clicks.txt"):
            self.assertIn(f, names)
        self.assertEqual(len([n for n in names if n.startswith("images/")]), 2)
        with open(os.path.join(out, "sounds/LICENSE-clicks.txt")) as f:
            self.assertEqual(f.read(), "CC0\n")
        with open(os.path.join(out, "sounds/jump.ogg"), "rb") as f:
            self.assertEqual(f.read(), b"OggS click")
        with open(os.path.join(out, "plugin.toml")) as f:
            manifest = f.read()
        self.assertIn('images = ["images/chars.png", "images/dungeon.png"]', manifest)

        # the loaders stay lazy: the manifest runs at startup, the modules it names do not
        game = plunge_build.Game("demo", self.root)
        ui_path, ui_source = plunge_build.ui_adapter_source(game, self.root)
        b = bundle(ui_path, self.root, overrides={ui_path: ui_source})
        self.assertIn("games/demo/gen/assets", b.startup_keys)
        for lazy in ("hero", "tiles", "level1", "waves"):
            self.assertIn("games/demo/gen/" + lazy, b.modules)
            self.assertNotIn("games/demo/gen/" + lazy, b.startup_keys)

        if LUAU is None:
            return
        files = {}
        for f in os.listdir(out):
            if f.endswith(".luau") and f != "host.luau":
                with open(os.path.join(out, f)) as fh:
                    files[f] = fh.read()
        got = run_luau(os.path.join(self.root, "probe"), harness(files, (
            "local m = entry.game.manifest\n"
            "print(m.maps.level1().tilesets[1].image, m.atlases.hero().image, m.sounds.jump.path)\n")))
        self.assertEqual(got.strip(), "dungeon\tchars\tsounds/jump.ogg")

    def test_a_declared_image_with_the_same_token_is_not_added_twice(self):
        self.make_project(images=["assets/chars.png"])
        out = os.path.join(self.root, "dist", "demo")
        plunge_build.build("demo", out, root=self.root)
        with open(os.path.join(out, "plugin.toml")) as f:
            self.assertIn('images = ["assets/chars.png", "images/dungeon.png"]', f.read())
        with open(os.path.join(self.root, "games/demo/gen/assets.luau")) as f:
            self.assertIn('chars = { height = 72, path = "assets/chars.png", width = 216 },', f.read())

    def test_image_limits_count_asset_sheets(self):
        many = []
        for i in range(31):
            many.append("assets/extra%02d.png" % i)
            write(self.root, "games/demo/" + many[-1], fake_png(8, 8, 100))
        self.make_project(images=many)
        with self.assertRaisesRegex(BuildError, "33 images, more than 32"):
            plunge_build.build("demo", os.path.join(self.root, "dist", "demo"), root=self.root)

        big = []
        for i in range(5):
            big.append("assets/big%d.png" % i)
            write(self.root, "games/demo/" + big[-1], fake_png(8, 8, 220000))
        self.make_project(images=big)
        with self.assertRaisesRegex(BuildError, r"images are \d+ bytes in all, more than 1048576"):
            plunge_build.build("demo", os.path.join(self.root, "dist", "demo"), root=self.root)

    def test_one_token_for_two_different_images_is_an_error(self):
        self.make_project()
        cfg_path = os.path.join(self.root, "games/demo/game.json")
        with open(cfg_path) as f:
            cfg = json.load(f)
        cfg["assets"]["maps"]["level1"]["image"] = {"tilemap": "chars"}
        write(self.root, "games/demo/game.json", json.dumps(cfg))
        with self.assertRaisesRegex(BuildError, "the image token 'chars' already names"):
            plunge_build.gen(plunge_build.Game("demo", self.root))

    def test_bad_assets_sections_are_explained(self):
        self.make_project()

        def game_with(assets):
            write(self.root, "games/demo/game.json",
                  json.dumps({"id": "demo", "name": "Demo", "version": "1", "assets": assets}))
            return plunge_build.Game("demo", self.root)

        with self.assertRaisesRegex(BuildError, r"assets: unknown key\(s\) fonts"):
            game_with({"fonts": {}})
        with self.assertRaisesRegex(BuildError, r"assets.sounds.boom: nope.ogg is missing \(looked in games/demo/"):
            game_with({"sounds": {"boom": "nope.ogg"}})
        with self.assertRaisesRegex(BuildError, "not an .ogg or .wav"):
            game_with({"sounds": {"boom": "assets/waves.json"}})
        with self.assertRaisesRegex(BuildError, "leaves the project"):
            game_with({"data": {"x": "../../../outside.json"}})
        with self.assertRaisesRegex(BuildError, "a name is a letter"):
            game_with({"data": {"bad name": "assets/waves.json"}})
        game = game_with({"atlases": {"waves": "assets/hero.atlas.json"}, "data": {"waves": "assets/waves.json"}})
        with self.assertRaisesRegex(BuildError, "gen/waves.luau is already made"):
            plunge_build.gen(game)
        game = game_with({"data": {"assets": "assets/waves.json"}})
        with self.assertRaisesRegex(BuildError, "is the asset manifest"):
            plunge_build.gen(game)
        write(self.root, "games/demo/atlases/broken.json", atlas_json("dungeon", 203, 186, 16, 1, 13, 132))
        game = game_with({"atlases": {"broken": {"atlas": "atlases/broken.json",
                                                 "png": "assets-src/dungeon/Tilemap/tilemap.png"}}})
        with self.assertRaisesRegex(BuildError, "assets.atlases.broken: columns is 13, the image holds 12"):
            plunge_build.gen(game)


if __name__ == "__main__":
    unittest.main()
