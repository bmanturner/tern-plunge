"""Tests for the Plunge build: require resolution, bundling (run under `luau`), JSON -> Luau, limits."""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import plunge_build  # noqa: E402
from plunge_bundle import bundle, resolve  # noqa: E402
from plunge_luau import BuildError, forbidden_globals, json_to_luau, lex, render, scan_requires  # noqa: E402

LUAU = shutil.which("luau")
PNG = b"\x89PNG\r\n\x1a\n"


def write(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    mode = "wb" if isinstance(text, bytes) else "w"
    with open(path, mode) as f:
        f.write(text)
    return path


def run_luau(script_dir, source):
    path = write(script_dir, "harness.luau", source)
    p = subprocess.run([LUAU, path], cwd=script_dir, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    out = p.stdout.decode("utf-8", "replace")
    if p.returncode != 0:
        raise AssertionError("luau failed:\n" + out)
    return out


def harness(files, tail):
    """A Luau script that runs a bundle the way Tern does: `require(stem)` loads a declared module
    once per instance. Each module file becomes a function; `ui.luau` gets the stub as `require`."""
    parts = ["local CHUNKS = {}", "local loads = {}"]
    for name, text in sorted(files.items()):
        if name == "ui.luau":
            continue
        parts.append("CHUNKS[%s] = function()\n%s\nend" % (json.dumps(name[:-5]), text))
    parts.append(
        "local cache = {}\n"
        "local function stemRequire(name)\n"
        "\tif cache[name] == nil then\n"
        "\t\tlocal f = CHUNKS[name]\n"
        "\t\tif f == nil then error('unknown UI module: ' .. name) end\n"
        "\t\tloads[name] = (loads[name] or 0) + 1\n"
        "\t\tcache[name] = f()\n"
        "\tend\n"
        "\treturn cache[name]\n"
        "end")
    parts.append("local entry = (function(require)\n%s\nend)(stemRequire)" % files["ui.luau"])
    if "plunge:staged" in files["ui.luau"]:
        # a staged loader: mount it with a fake `ui` and run its timer until the entry has mounted
        parts.append(
            "local timers, stages = {}, {}\n"
            "local fakeUI = {\n"
            "\tel = function() end, text = function() end, classes = function() end, remove = function() end,\n"
            "\tattr = function(_k, name, v) if name == 'data-loading' then table.insert(stages, v) end end,\n"
            "\tevery = function(_ms, fn) table.insert(timers, fn) return #timers end,\n"
            "\tcancel = function(id) timers[id] = false end,\n"
            "}\n"
            "local preloaded = 0\n"
            "for _ in loads do preloaded += 1 end\n"
            "entry.mount(fakeUI, {})\n"
            "for _ = 1, 100 do\n"
            "\tfor _, fn in timers do\n"
            "\t\tif fn then fn(fakeUI) end\n"
            "\tend\n"
            "end")
    parts.append(tail)
    return "\n".join(parts) + "\n"


class TempRoot(unittest.TestCase):
    def setUp(self):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix="plunge-build-test-"))

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)


class ResolveTest(TempRoot):
    def test_relative_paths_resolve_against_the_requiring_file(self):
        a = write(self.root, "pkg/a.luau", "")
        b = write(self.root, "pkg/sub/b.luau", "")
        top = write(self.root, "top.luau", "")
        self.assertEqual(resolve("./sub/b", a, self.root), b)
        self.assertEqual(resolve("../a", b, self.root), a)
        self.assertEqual(resolve("../../top", b, self.root), top)

    def test_init_luau_is_a_folder_module_and_resolves_from_its_parent(self):
        init = write(self.root, "pkg/m/init.luau", "")
        sibling = write(self.root, "pkg/c.luau", "")
        child = write(self.root, "pkg/m/c.luau", "")
        user = write(self.root, "pkg/user.luau", "")
        self.assertEqual(resolve("./m", user, self.root), init)
        self.assertEqual(resolve("./c", init, self.root), sibling)
        self.assertEqual(resolve("@self/c", init, self.root), child)

    def test_missing_ambiguous_absolute_and_outside_paths_fail(self):
        a = write(self.root, "pkg/a.luau", "")
        write(self.root, "pkg/x.luau", "")
        write(self.root, "pkg/x/init.luau", "")
        with self.assertRaisesRegex(BuildError, "no module"):
            resolve("./nope", a, self.root)
        with self.assertRaisesRegex(BuildError, "ambiguous"):
            resolve("./x", a, self.root)
        with self.assertRaisesRegex(BuildError, "not a relative path"):
            resolve("plunge", a, self.root)
        with self.assertRaisesRegex(BuildError, "leaves the project"):
            resolve("../../outside", a, self.root)


class LexTest(unittest.TestCase):
    def specs(self, src):
        return [(r.spec, r.eager) for r in scan_requires(lex(src))]

    def test_requires_in_strings_and_comments_are_ignored(self):
        src = (
            'local a = require("./a") -- require("./b")\n'
            '--[[ require("./c") ]]\n'
            'local s = "require(\\"./d\\")" .. [==[require("./e")]==] .. `{require("./f")}`\n'
            "local t = { require = 1 }\n"
            "local g = x.require\n"
            "local h = require './h'\n"
        )
        self.assertEqual(self.specs(src), [("./a", True), ("./h", True)])

    def test_requires_inside_functions_are_lazy(self):
        src = (
            "local x = if c then 1 else 2\n"
            "if a then local y = if b then 3 else 4 end\n"
            "local function f()\n"
            "\tif a then return require('./in_f') end\n"
            "end\n"
            "local t = { g = function() return require('./in_g') end, v = require('./top2') }\n"
            "for i = 1, 3 do local z = require('./in_loop') end\n"
            "repeat local w = 1 until if w then true else false\n"
            "local last = require('./top3')\n"
        )
        self.assertEqual(self.specs(src), [("./in_f", False), ("./in_g", False), ("./top2", True),
                                           ("./in_loop", True), ("./top3", True)])

    def test_non_literal_require_is_an_error(self):
        for src in ("local m = require(name)", "local r = require", 'local m = require("./a" .. x)'):
            with self.assertRaisesRegex(BuildError, "string literal"):
                scan_requires(lex(src, "m.luau"), "m.luau")

    def test_unfinished_string_is_an_error(self):
        with self.assertRaisesRegex(BuildError, "unfinished"):
            lex('local s = "abc\nlocal t = 1', "m.luau")

    def test_strip_keeps_strings_and_drops_comments(self):
        src = '--!strict\nlocal s = "a -- b"  -- note\n\n\nlocal t = [[x\n  --y]] --[[c]] .. "z"\n'
        out = render(src, lex(src))
        self.assertEqual(out, 'local s = "a -- b"\nlocal t = [[x\n  --y]] .. "z"\n')


class LintTest(unittest.TestCase):
    def uses(self, src):
        return forbidden_globals(lex(src))

    def test_bare_globals_are_reported_with_lines(self):
        src = (
            "local t = setmetatable({}, {})\n"
            "print(t)\n"
            "local a, b = unpack(x)\n"
            "if os then os.exit() end\n"
            "local d = debug\n"
        )
        self.assertEqual(self.uses(src), [(1, "setmetatable"), (2, "print"), (3, "unpack"), (4, "os"),
                                          (4, "os"), (5, "debug")])

    def test_fields_methods_keys_strings_and_comments_are_fine(self):
        src = (
            "local a, b = table.unpack(x)\n"
            "local t = { print = 1, debug = frame.debug, [\"os\"] = 2 }\n"
            "t:print()\n"
            "local s = \"print(x) setmetatable\" .. [[os]]\n"
            "-- print(x)\n"
            "--[[ setmetatable(t, mt) ]]\n"
            "local printer, os_name, _Gx = 1, 2, 3\n"
        )
        self.assertEqual(self.uses(src), [])

    def test_a_local_named_like_a_forbidden_global_is_reported(self):
        self.assertEqual(self.uses("local debug = {}\nreturn debug"), [(1, "debug"), (2, "debug")])


class BundleTest(TempRoot):
    def make_tree(self):
        write(self.root, "game/log.luau", 'return { "log" }\n')
        write(self.root, "game/main.luau", (
            "--!strict\n"
            "local log = require(\"./log\")\n"
            "table.insert(log, \"main-start\")\n"
            "local a = require(\"./a\") -- comment\n"
            "local b = require(\"./sub/b\")\n"
            "table.insert(log, \"main-end:\" .. a .. \":\" .. b)\n"
            "local function later()\n"
            "\treturn require(\"./lazy\")\n"
            "end\n"
            "local function nothing()\n"
            "\treturn require(\"./nilmod\")\n"
            "end\n"
            "export type Log = { string }\n"
            "return { log = log, later = later, nothing = nothing, n = select(\"#\", ...) }\n"
        ))
        write(self.root, "game/a.luau", (
            "local log = require(\"./log\")\n"
            "table.insert(log, \"a\")\n"
            "local b = require(\"./sub/b\")\n"
            "return \"A\" .. b\n"
        ))
        write(self.root, "game/sub/b.luau", (
            "local log = require(\"../log\")\n"
            "table.insert(log, \"b\")\n"
            "return \"B\"\n"
        ))
        write(self.root, "game/lazy.luau", (
            "table.insert(require(\"./log\"), \"lazy\")\n"
            "return \"L\"\n"
        ))
        write(self.root, "game/nilmod.luau", (
            "table.insert(require(\"./log\"), \"nil\")\n"
            "return nil\n"
        ))
        return os.path.join(self.root, "game/main.luau")

    TAIL = (
        "local r = entry\n"
        "assert(r.later() == 'L' and r.later() == 'L')\n"
        "assert(r.nothing() == nil and r.nothing() == nil)\n"
        "local stems = {}\n"
        "for stem, n in loads do assert(n == 1); table.insert(stems, stem) end\n"
        "table.sort(stems)\n"
        "print(table.concat(r.log, ','))\n"
        "print(table.concat(stems, ','))\n"
    )
    EXPECTED_LOG = "log,main-start,a,b,main-end:AB:B,lazy,nil"

    @unittest.skipIf(LUAU is None, "luau is not on PATH")
    def test_bundle_runs_each_module_once_in_require_order(self):
        entry = self.make_tree()
        b = bundle(entry, self.root)
        self.assertEqual(sorted(b.files), ["plunge_b1.luau", "ui.luau"])
        self.assertEqual(b.startup_keys, {"game/main", "game/log", "game/a", "game/sub/b"})
        self.assertNotIn("comment", b.files["plunge_b1.luau"])
        self.assertTrue(b.files["plunge_b1.luau"].startswith("--!nonstrict\n"))
        out = run_luau(self.root, harness(b.files, self.TAIL)).split("\n")
        self.assertEqual(out[0], self.EXPECTED_LOG)
        self.assertEqual(out[1], "plunge_b1")

    def test_generated_loader_and_wrappers_use_no_forbidden_globals(self):
        b = bundle(self.make_tree(), self.root, chunk_bytes=150)
        for name, text in b.files.items():
            self.assertEqual(forbidden_globals(lex(text, name)), [], name)

    @unittest.skipIf(LUAU is None, "luau is not on PATH")
    def test_split_bundle_loads_lazy_modules_from_later_chunks(self):
        entry = self.make_tree()
        b = bundle(entry, self.root, strip=False, chunk_bytes=150)
        self.assertGreater(len(b.chunks), 2)
        # startup modules come first, so the lazy ones sit in chunks loaded later
        last = b.chunks[-1][1]
        self.assertTrue(set(last) <= {"game/lazy", "game/nilmod"})
        self.assertLess(b.startup_bytes, b.total_bytes)
        out = run_luau(self.root, harness(b.files, self.TAIL)).split("\n")
        self.assertEqual(out[0], self.EXPECTED_LOG)
        self.assertEqual(out[1], ",".join(sorted(c[0] for c in b.chunks)))

    @unittest.skipIf(LUAU is None, "luau is not on PATH")
    def test_staged_loader_compiles_nothing_at_init_then_one_module_per_callback(self):
        write(self.root, "s/a.luau", 'local t = {}\nfor i = 1, 20 do t[i] = "pad pad pad pad pad pad" end\n'
                                     "return { n = #t }\n")
        write(self.root, "s/b.luau", 'local a = require("./a")\nreturn { n = a.n + 1 }\n')
        write(self.root, "s/main.luau", (
            'local b = require("./b")\n'
            "local log = {}\n"
            "return {\n"
            "\tmount = function(_ui, model) table.insert(log, 'mount:' .. tostring(model.v)) end,\n"
            "\tupdate = function(_ui, model) table.insert(log, 'update:' .. tostring(model.v)) end,\n"
            "\tn = b.n,\n"
            "\tlog = log,\n"
            "}\n"))
        b = bundle(os.path.join(self.root, "s/main.luau"), self.root, chunk_bytes=120, staged=True)
        self.assertGreaterEqual(len(b.chunks), 2)
        self.assertEqual(forbidden_globals(lex(b.files["ui.luau"], "ui.luau")), [])
        tail = (
            "entry.update(fakeUI, { v = 2 })\n"  # after loading: reaches the program
            "print(preloaded, table.concat(stages, ','), entry.n, table.concat(entry.log, ','))\n")
        script = harness(b.files, tail).replace("entry.mount(fakeUI, {})", (
            "entry.mount(fakeUI, { v = 0 })\n"
            "entry.update(fakeUI, { v = 1 })\n"))  # before loading: only remembered
        out = run_luau(self.root, script).strip().split("\t")
        n = len(b.chunks)
        self.assertEqual(out[0], "0", "ui.luau compiles no bundle module when Tern loads it")
        self.assertEqual(out[1], ",".join(["0/%d" % n] + ["%d/%d" % (i, n) for i in range(1, n + 1)]))
        self.assertEqual(out[2], "21")
        self.assertEqual(out[3], "mount:1,update:2", "mounted with the latest model")

    def test_load_time_cycle_is_an_error_but_a_lazy_cycle_is_not(self):
        write(self.root, "c/a.luau", 'local b = require("./b")\nreturn 1\n')
        write(self.root, "c/b.luau", 'local a = require("./a")\nreturn 2\n')
        with self.assertRaisesRegex(BuildError, "c/a -> c/b -> c/a"):
            bundle(os.path.join(self.root, "c/a.luau"), self.root)
        write(self.root, "d/a.luau", 'local b = require("./b")\nreturn 1\n')
        write(self.root, "d/b.luau", 'return function() return require("./a") end\n')
        bundle(os.path.join(self.root, "d/a.luau"), self.root)

    def test_missing_module_is_reported_with_its_require_site(self):
        write(self.root, "m/a.luau", '\nlocal b = require("./gone")\n')
        with self.assertRaisesRegex(BuildError, r"m/a.luau:2: require\(\"./gone\"\): no module"):
            bundle(os.path.join(self.root, "m/a.luau"), self.root)

    def test_too_many_chunks_is_an_error(self):
        entry = self.make_tree()
        with self.assertRaisesRegex(BuildError, "more than 2"):
            bundle(entry, self.root, chunk_bytes=10, max_chunks=2)


class JsonTest(TempRoot):
    VALUE = {
        "name": "map",
        "end": True,
        "off": False,
        "weird key": "a\"b\\c\nd\t\u00e9 \u2603",
        "ctl": "\u0001x\u007f",
        "123": "numeric key",
        "nums": [1, -2, 3.5, 1e20, 0.1, -0.0, 12345678901234],
        "nested": {"deep": [[1, 2], [3]], "empty": {}, "earr": [], "objs": [{"a": 1}, {"b": [True]}]},
        "nullfield": None,
    }

    @staticmethod
    def canon(v):
        if v is True:
            return "true"
        if v is False:
            return "false"
        if isinstance(v, (int, float)):
            return "%.17g" % float(v)
        if isinstance(v, str):
            return "s" + v.encode("utf-8").hex()
        if isinstance(v, list):
            return "[" + ",".join(JsonTest.canon(x) for x in v) + "]" if v else "{}"
        items = sorted(k.encode("utf-8").hex() + ":" + JsonTest.canon(x) for k, x in v.items() if x is not None)
        return "{" + ",".join(items) + "}" if items else "{}"

    @unittest.skipIf(LUAU is None, "luau is not on PATH")
    def test_round_trip_through_luau(self):
        write(self.root, "data.luau", plunge_build.gen_module_text(self.VALUE, "data.json"))
        script = (
            'local data = require("./data")\n'
            "local function hex(s)\n"
            "\treturn (string.gsub(s, '.', function(c) return string.format('%02x', string.byte(c)) end))\n"
            "end\n"
            "local function enc(v)\n"
            "\tlocal t = type(v)\n"
            "\tif t == 'table' then\n"
            "\t\tlocal keys = {}\n"
            "\t\tfor k in v do table.insert(keys, k) end\n"
            "\t\tif #keys == 0 then return '{}' end\n"
            "\t\tif #v == #keys then\n"
            "\t\t\tlocal parts = {}\n"
            "\t\t\tfor i = 1, #v do parts[i] = enc(v[i]) end\n"
            "\t\t\treturn '[' .. table.concat(parts, ',') .. ']'\n"
            "\t\tend\n"
            "\t\tlocal parts = {}\n"
            "\t\tfor _, k in keys do table.insert(parts, hex(k) .. ':' .. enc(v[k])) end\n"
            "\t\ttable.sort(parts)\n"
            "\t\treturn '{' .. table.concat(parts, ',') .. '}'\n"
            "\telseif t == 'string' then return 's' .. hex(v)\n"
            "\telseif t == 'number' then return string.format('%.17g', v)\n"
            "\telseif t == 'boolean' then return tostring(v) end\n"
            "\terror('unexpected ' .. t)\n"
            "end\n"
            "print(enc(data))\n"
        )
        out = run_luau(self.root, script).strip()
        self.assertEqual(out, self.canon(self.VALUE))

    def test_output_is_deterministic_with_sorted_keys(self):
        a = json_to_luau({"b": 1, "a": {"d": [1, 2], "c": "x"}})
        b = json_to_luau({"a": {"c": "x", "d": [1, 2]}, "b": 1})
        self.assertEqual(a, b)
        self.assertLess(a.index("a ="), a.index("b ="))

    def test_null_inside_an_array_is_an_error(self):
        with self.assertRaisesRegex(BuildError, r"\$\.layers\[1\]"):
            json_to_luau({"layers": [1, None]})


class LimitTest(unittest.TestCase):
    def test_images(self):
        ok = [("a/%d.png" % i, PNG + b"x") for i in range(32)]
        self.assertEqual(plunge_build.check_images(ok)[0], [])
        errors = plunge_build.check_images(ok + [("b/33.png", PNG)])[0]
        self.assertTrue(any("33 images" in e for e in errors))
        self.assertTrue(any("share the stem" in e for e in
                            plunge_build.check_images([("a/x.png", PNG), ("b/x.png", PNG)])[0]))
        errors = plunge_build.check_images([("big.png", PNG + b"\0" * 262137)])[0]
        self.assertTrue(any("larger than 262144" in e for e in errors))
        self.assertEqual(plunge_build.check_images([("edge.png", PNG + b"\0" * 262136)])[0], [])
        errors = plunge_build.check_images([("bad.png", b"GIF89a")])[0]
        self.assertTrue(any("not a PNG" in e for e in errors))
        five = [("%d.png" % i, PNG + b"\0" * 250000) for i in range(5)]
        self.assertTrue(any("in all" in e for e in plunge_build.check_images(five)[0]))

    def test_styles(self):
        self.assertEqual(plunge_build.check_styles([("a.css", "/* url(x) */ .a { color: red }")])[0], [])
        errors = plunge_build.check_styles([("a.css", ".a { background: URL (x.png) }")])[0]
        self.assertTrue(any("url()" in e for e in errors))
        errors = plunge_build.check_styles([("a.css", "a" * 200000), ("b.css", "b" * 70000)])[0]
        self.assertTrue(any("more than 262144" in e for e in errors))

    def test_bundle_limits(self):
        class B:
            pass
        b = B()
        b.files = {"ui.luau": ""}
        b.files.update({"plunge_b%d.luau" % i: "" for i in range(1, 34)})
        b.files["plunge_b7.luau"] = "x" * (100 * 1024)
        b.total_bytes = 1048577
        errors, warnings = plunge_build.check_bundle(b)
        self.assertTrue(any("33 UI modules" in e for e in errors))
        self.assertTrue(any("more than 1048576" in e for e in errors))
        self.assertTrue(any("plunge_b7.luau is 102400 bytes" in w for w in warnings))
        b.files = {"ui.luau": "", "plunge_b1.luau": ""}
        b.total_bytes = b.startup_bytes = 1000
        self.assertEqual(plunge_build.check_bundle(b), ([], []))

    def test_manifest_size(self):
        self.assertEqual(plunge_build.check_manifest("x" * 65536)[0], [])
        self.assertTrue(plunge_build.check_manifest("x" * 65537)[0])


class BuildTest(TempRoot):
    """A whole build in a scratch project with its own adapters and game."""

    def make_project(self):
        write(self.root, "engine/tern/pane.css", ".pl-root { width: 100%; }\n")
        write(self.root, "engine/tern/ui_main.luau", (
            "--!strict\n"
            'local game = require("../../games/other/main") -- plunge:game\n'
            "return { mount = function() end, game = game }\n"
        ))
        write(self.root, "engine/tern/host_main.luau", (
            "--!strict\n"
            'local BLOCKS: { any } = { { id = "x", kind = "x" } } -- plunge:blocks\n'
            "return BLOCKS\n"
        ))
        write(self.root, "engine/src/plunge.luau", "return { version = 1 }\n")
        write(self.root, "games/demo/game.json", json.dumps({
            "id": "demo-game", "name": "Demo \"Game\"", "version": "0.1.0",
            "blocks": [{"id": "play", "title": "Demo Play", "kind": "level"}, {"id": "menu", "title": "Demo Menu"}],
            "images": ["assets/hero.png"], "styles": ["demo.css"], "sounds": ["assets/jump.ogg"],
        }))
        write(self.root, "games/demo/main.luau", (
            'local plunge = require("../../engine/src/plunge")\n'
            'local level = require("./gen/level")\n'
            "return { v = plunge.version, w = level.width, name = level.name }\n"
        ))
        write(self.root, "games/demo/assets/level.json", json.dumps({"width": 40, "name": "one"}))
        write(self.root, "games/demo/assets/hero.png", PNG + b"data")
        write(self.root, "games/demo/assets/jump.ogg", b"OggS")
        write(self.root, "games/demo/demo.css", ".hero { color: red; }\n")
        write(self.root, "games/demo/tests/open.txt", "size 1200 700\n")
        write(self.root, "games/demo/tests/demo.test.luau", "-- unit test, not shipped\n")

    def test_build_writes_a_plugin_folder(self):
        self.make_project()
        out = os.path.join(self.root, "dist", "demo")
        report = plunge_build.build("demo", out, root=self.root)
        self.assertEqual(report.warnings, [])
        names = sorted(os.path.relpath(os.path.join(d, f), out).replace(os.sep, "/")
                       for d, _, fs in os.walk(out) for f in fs)
        self.assertEqual(names, ["assets/hero.png", "assets/jump.ogg", "host.luau", "pane.css", "plugin.toml",
                                 "plunge_b1.luau", "tests/open.txt", "ui.luau"])
        with open(os.path.join(out, "plugin.toml")) as f:
            manifest = f.read()
        for line in ('id = "demo-game"', 'name = "Demo \\"Game\\""', 'host = "host.luau"', "[ui.main]",
                     'entry = "ui.luau"', 'styles = ["pane.css"]', 'modules = ["plunge_b1.luau"]',
                     'images = ["assets/hero.png"]', 'id = "play"', 'title = "Demo Menu"'):
            self.assertIn(line, manifest)
        self.assertLess(manifest.index("host ="), manifest.index("[ui.main]"))
        with open(os.path.join(out, "host.luau")) as f:
            host = f.read()
        self.assertIn('{ { id = "play", kind = "level" }, { id = "menu", kind = "menu" } } -- plunge:blocks', host)
        with open(os.path.join(out, "pane.css")) as f:
            css = f.read()
        self.assertLess(css.index(".pl-root"), css.index(".hero"))
        self.assertTrue(os.path.isfile(os.path.join(self.root, "games/demo/gen/level.luau")))
        # a second build replaces its own output
        plunge_build.build("demo", out, root=self.root)

        if LUAU is not None:
            files = {}
            for f in os.listdir(out):
                if f.endswith(".luau") and f != "host.luau":
                    with open(os.path.join(out, f)) as fh:
                        files[f] = fh.read()
            got = run_luau(self.root, harness(files, "print(entry.game.v, entry.game.w, entry.game.name)"))
            self.assertEqual(got.strip(), "1\t40\tone")

    def test_build_refuses_foreign_output_and_reports_limit_errors(self):
        self.make_project()
        foreign = os.path.join(self.root, "elsewhere")
        write(foreign, "keep.txt", "mine")
        with self.assertRaisesRegex(BuildError, "not written by tools/build.py"):
            plunge_build.build("demo", foreign, root=self.root)
        write(self.root, "games/demo/demo.css", ".hero { background: url(hero.png); }\n")
        write(self.root, "games/demo/assets/hero.png", b"not a png")
        with self.assertRaises(BuildError) as cm:
            plunge_build.build("demo", os.path.join(self.root, "dist", "demo"), root=self.root)
        self.assertIn("url()", str(cm.exception))
        self.assertIn("not a PNG", str(cm.exception))

    def test_gen_removes_stale_modules(self):
        self.make_project()
        game = plunge_build.Game("demo", self.root)
        write(self.root, "games/demo/gen/old.luau", "return 1\n")
        written = plunge_build.gen(game)
        self.assertEqual([os.path.basename(p) for p in written], ["level.luau"])
        self.assertFalse(os.path.exists(os.path.join(self.root, "games/demo/gen/old.luau")))

    def test_helper_args_fill_the_marked_line_and_folders_in_files_are_copied(self):
        self.make_project()
        write(self.root, "engine/tern/host_main.luau", (
            "--!strict\n"
            'local BLOCKS: { any } = { { id = "x", kind = "x" } } -- plunge:blocks\n'
            "local HELPER_ARGS: { string } = {} -- plunge:helper\n"
            "return BLOCKS\n"
        ))
        with open(os.path.join(self.root, "games/demo/game.json")) as f:
            cfg = json.load(f)
        cfg.update({"helper": True, "helperArgs": ["--fake-pads", 'fixtures/a "b".txt'], "files": ["fixtures"]})
        write(self.root, "games/demo/game.json", json.dumps(cfg))
        write(self.root, "games/demo/fixtures/pads.txt", "@0 pad 0 connected X\n")
        write(self.root, "games/demo/fixtures/more/deep.txt", "x\n")
        out = os.path.join(self.root, "out", "demo")
        plunge_build.build("demo", out, root=self.root)
        with open(os.path.join(out, "host.luau")) as f:
            host = f.read()
        self.assertIn('local HELPER_ARGS: { string } = { "--fake-pads", "fixtures/a \\"b\\".txt" } -- plunge:helper',
                      host)
        self.assertTrue(os.path.isfile(os.path.join(out, "fixtures/pads.txt")))
        self.assertTrue(os.path.isfile(os.path.join(out, "fixtures/more/deep.txt")))
        # without helperArgs the line becomes an empty list; helperArgs without the helper is refused
        cfg.pop("helperArgs")
        write(self.root, "games/demo/game.json", json.dumps(cfg))
        plunge_build.build("demo", out, root=self.root)
        with open(os.path.join(out, "host.luau")) as f:
            self.assertIn("local HELPER_ARGS: { string } = {} -- plunge:helper", f.read())
        cfg.update({"helper": False, "helperArgs": ["--x"]})
        write(self.root, "games/demo/game.json", json.dumps(cfg))
        with self.assertRaisesRegex(BuildError, "helperArgs needs helper"):
            plunge_build.Game("demo", self.root)

    def test_max_gain_caps_the_helper_args_and_refuses_a_helper_without_host(self):
        self.make_project()
        write(self.root, "engine/tern/host_main.luau", (
            "--!strict\n"
            'local BLOCKS: { any } = { { id = "x", kind = "x" } } -- plunge:blocks\n'
            "local HELPER_ARGS: { string } = {} -- plunge:helper\n"
            "return BLOCKS\n"
        ))
        with open(os.path.join(self.root, "games/demo/game.json")) as f:
            cfg = json.load(f)
        out = os.path.join(self.root, "out", "demo")

        def host_line(helper_args):
            cfg.update({"helper": True, "host": True})
            cfg.pop("helperArgs", None)
            if helper_args is not None:
                cfg["helperArgs"] = helper_args
            write(self.root, "games/demo/game.json", json.dumps(cfg))
            plunge_build.build("demo", out, root=self.root, max_gain=0.2)
            with open(os.path.join(out, "host.luau")) as f:
                return [l for l in f.read().split("\n") if "plunge:helper" in l][0]

        self.assertIn('{ "--max-gain", "0.2" }', host_line(None))
        self.assertIn('{ "--max-gain", "0.2", "--fake-pads", "x" }', host_line(["--max-gain", "1", "--fake-pads", "x"]))
        self.assertIn('{ "--max-gain", "0" }', host_line(["--max-gain", "0"]))  # a lower cap stays
        with self.assertRaisesRegex(BuildError, "not a number"):
            host_line(["--max-gain", "loud"])
        cfg.update({"host": False, "blocks": [{"id": "play", "title": "Demo Play"}]})
        cfg.pop("helperArgs", None)
        write(self.root, "games/demo/game.json", json.dumps(cfg))
        with self.assertRaisesRegex(BuildError, "without the host half"):
            plunge_build.build("demo", out, root=self.root, max_gain=0.2)

    def test_bad_game_json_is_explained(self):
        self.make_project()
        write(self.root, "games/demo/game.json", json.dumps({"id": "Demo", "name": "x", "version": "1"}))
        with self.assertRaisesRegex(BuildError, "id 'Demo'"):
            plunge_build.Game("demo", self.root)
        write(self.root, "games/demo/game.json", json.dumps({"id": "demo", "name": "x", "version": "1", "colour": 1}))
        with self.assertRaisesRegex(BuildError, "unknown key"):
            plunge_build.Game("demo", self.root)


if __name__ == "__main__":
    unittest.main()
