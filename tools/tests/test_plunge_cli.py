"""Tests for the `plunge` CLI (bin/plunge, tools/plunge_cli). Everything that links, unlinks or makes games
runs bin/plunge in a sandbox environment (tools/sandbox.py): no TERN_* variable reaches the real Tern.

    python3 -m unittest tools/tests/test_plunge_cli.py
"""

import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(HERE)
REPO = os.path.dirname(TOOLS)
sys.path.insert(0, TOOLS)

import sandbox  # noqa: E402
from plunge_cli import builder  # noqa: E402
from plunge_cli.core import CliError  # noqa: E402
from plunge_cli.games import check_name, slugify, source_dirs  # noqa: E402

BIN = os.path.join(REPO, "bin", "plunge")
FIXTURE = os.path.join(HERE, "fixtures", "plunge_cli", "box")
GAME_KEYS = {"name", "slug", "dir", "main", "id", "kind", "starter", "status", "error", "linked", "watching",
             "lastPlayed"}
DEMO_KEYS = {"name", "demo", "id", "kind", "linked"}
CHECK_KEYS = {"name", "ok", "required", "detail", "fix"}
HAVE_TERN = sandbox.find_tool("tern") is not None
HAVE_LUAU = sandbox.find_tool("luau") is not None and sandbox.find_tool("luau-analyze") is not None


def wait_for(pred, timeout=15.0, step=0.1):
    end = time.time() + timeout
    while time.time() < end:
        value = pred()
        if value:
            return value
        time.sleep(step)
    return pred()


class Names(unittest.TestCase):
    def test_slug_rules(self):
        self.assertEqual(slugify("Moon Miner"), "moon-miner")
        self.assertEqual(slugify("  Space_Cats!! 2 "), "space-cats-2")
        self.assertEqual(slugify("a -- b"), "a-b")
        self.assertEqual(slugify("Café Été"), "caf-t")
        self.assertEqual(check_name("Moon Miner"), "moon-miner")
        self.assertEqual(check_name("x" * 20), "x" * 20)

    def test_bad_names(self):
        for name in ("", "!!!", "2048", "-", "x" * 21, "9 lives"):
            with self.assertRaises(CliError) as cm:
                check_name(name)
            self.assertEqual(cm.exception.code, "bad-name", name)

    def test_reserved_names(self):
        for name in ("dungeon", "Platformer", "gallery", "dev", "dev-tools", "Dev Tools"):
            with self.assertRaises(CliError) as cm:
                check_name(name)
            self.assertEqual(cm.exception.code, "reserved", name)
        self.assertEqual(check_name("developer"), "developer")

    def test_analyze_output(self):
        out = ("./tests/a.test.luau(3,7): LocalUnused: Variable 'x' is never used\n"
               "../../engine/src/x.luau(1,1): TypeError: not ours\n"
               "./main.luau(42,5): TypeError: Key 'speeed' not found in table 'Speeds'\n"
               "./main.luau(50,1): SyntaxError: later\n")
        self.assertEqual(builder.parse_analyze(out, "/g/moon"),
                         {"file": "main.luau", "line": 42, "message": "Key 'speeed' not found in table 'Speeds'"})
        self.assertIsNone(builder.parse_analyze("./a.luau(1,1): LocalUnused: x\n", "/g/moon"))

    def test_latest_release_compares_numbers(self):
        from plunge_cli.update import latest_release
        self.assertEqual(latest_release(["v0.9.0", "v0.10.0", "v1.0.0-rc1", "x", "v2", "0.11.0"]), "v0.10.0")
        self.assertIsNone(latest_release(["nightly"]))

    def test_source_dirs_skip_the_shared_package_only(self):
        folder = tempfile.mkdtemp(prefix="plunge-dirs-")
        self.addCleanup(shutil.rmtree, folder, True)
        os.makedirs(os.path.join(folder, "play"))
        dirs = ["play", "scenes", ".x", "gen"]
        self.assertEqual(source_dirs(folder, dirs, True), ["play", "scenes"])  # the user's own play/
        open(os.path.join(folder, "play", "plugin.toml"), "w").close()
        self.assertEqual(source_dirs(folder, dirs, True), ["scenes"])
        self.assertEqual(source_dirs(folder, dirs, False), ["play", "scenes"])  # a nested play/ is source


class Links(unittest.TestCase):
    def test_a_link_counts_for_a_folder_only_when_its_target_is_that_folder(self):
        from plunge_cli.games import Tern
        pdir = tempfile.mkdtemp(prefix="plunge-links-")
        self.addCleanup(shutil.rmtree, pdir, True)
        tern = Tern.__new__(Tern)
        tern._plugins, tern._dir = {i: {"id": i} for i in ("plunge-a", "plunge-b", "plunge-c")}, pdir
        with open(os.path.join(pdir, "plunge-a.path"), "w") as f:
            f.write("/games/a/.plunge/build\n")
        with open(os.path.join(pdir, "plunge-b.path"), "w") as f:
            f.write("/elsewhere\n")
        self.assertTrue(tern.linked("plunge-a", "/games/a/.plunge/build"))
        self.assertFalse(tern.linked("plunge-b", "/games/b/.plunge/build"))
        self.assertFalse(tern.linked("plunge-c", "/games/c/.plunge/build"))  # no readable target: not a match
        self.assertTrue(tern.linked("plunge-c"))  # but it is linked
        self.assertFalse(tern.linked("plunge-d", "/games/d/.plunge/build"))


class Sandboxed(unittest.TestCase):
    """Each test gets its own sandbox root; bin/plunge runs with the sandbox environment."""

    cargo = True

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="plunge-cli-test-")
        self.env = sandbox.env(self.root, cargo=self.cargo)
        self.work = os.path.join(self.root, "work")
        os.makedirs(self.work)

    def tearDown(self):
        # nothing may outlive the test: stop every watcher this sandbox started
        for folder, _dirs, files in os.walk(self.root):
            if "watch.pid" in files and os.path.basename(folder) == ".plunge":
                try:
                    with open(os.path.join(folder, "watch.pid")) as f:
                        os.kill(int(f.read().strip()), signal.SIGKILL)
                except (OSError, ValueError):
                    pass
        shutil.rmtree(self.root, ignore_errors=True)

    def plunge(self, *args, cwd=None, env=None, code=0):
        p = subprocess.run([sys.executable, BIN] + list(args), cwd=cwd or self.work, env=env or self.env,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=600)
        out, err = p.stdout.decode("utf-8"), p.stderr.decode("utf-8")
        if code is not None:
            self.assertEqual(p.returncode, code, "plunge %s\nstdout:\n%s\nstderr:\n%s" % (" ".join(args), out, err))
        return p.returncode, out, err

    def plunge_json(self, *args, code=0, **kw):
        _rc, out, err = self.plunge(*(list(args) + ["--json"]), code=code, **kw)
        lines = out.strip().splitlines()
        self.assertEqual(len(lines), 1, "exactly one JSON line on stdout, got:\n%s\nstderr:\n%s" % (out, err))
        return json.loads(lines[0])

    def fixture(self, name="box", parent=None, title=None, slug=None):
        dest = os.path.join(parent or self.work, name)
        shutil.copytree(FIXTURE, dest)
        if title or slug:
            path = os.path.join(dest, "game.json")
            with open(path) as f:
                m = json.load(f)
            if title:
                m["name"] = title
                m["blocks"][0]["title"] = title
            if slug:
                m["id"] = "plunge-" + slug
            with open(path, "w") as f:
                json.dump(m, f)
        return dest

    def tern_ids(self):
        out = subprocess.run([sandbox.find_tool("tern"), "plugin", "list", "--json"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
        return {p["id"] for p in json.loads(out.decode("utf-8"))["plugins"]}

    def logging_tern(self):
        """An environment whose `tern` logs each call to a file, then runs the real one."""
        wrap = os.path.join(self.root, "wrap")
        os.makedirs(wrap, exist_ok=True)
        log = os.path.join(self.root, "tern-calls.log")
        with open(os.path.join(wrap, "tern"), "w") as f:
            f.write('#!/bin/sh\necho "$*" >> %s\nexec %s "$@"\n' % (log, sandbox.find_tool("tern")))
        os.chmod(os.path.join(wrap, "tern"), 0o755)
        env = dict(self.env)
        env["PATH"] = wrap + os.pathsep + env["PATH"]
        return env, log


class Help(Sandboxed):
    def test_help_lists_every_command(self):
        _rc, out, _err = self.plunge("--help")
        for cmd in ("new", "play", "stop", "test", "share", "list", "setup", "update", "doctor", "prompt", "config"):
            self.assertRegex(out, r"\n\s+%s\s" % cmd)
        self.assertNotIn("_watch", out)

    def test_usage_errors_exit_2_with_json(self):
        body = self.plunge_json("new", code=2)
        self.assertEqual(body["ok"], False)
        self.assertEqual(body["error"]["code"], "usage")
        body = self.plunge_json("frobnicate", code=2)
        self.assertEqual(body["error"]["code"], "usage")


class New(Sandboxed):
    def test_new_makes_a_filled_in_game(self):
        body = self.plunge_json("new", 'Bob\'s "Moon" Miner', "--starter", "blank")
        game = body["game"]
        self.assertEqual(set(game), GAME_KEYS)
        dest = os.path.join(os.path.realpath(self.work), "bobs-moon-miner")
        self.assertEqual(os.path.realpath(game["dir"]), dest)
        self.assertEqual(game["slug"], "bobs-moon-miner")
        self.assertEqual(game["id"], "plunge-bobs-moon-miner")
        self.assertEqual(game["kind"], "plunge-bobs-moon-miner.game")
        self.assertEqual((game["status"], game["linked"], game["watching"], game["lastPlayed"]),
                         ("new", False, False, None))
        with open(os.path.join(dest, "game.json")) as f:
            manifest = json.load(f)
        self.assertEqual(manifest["name"], 'Bob\'s "Moon" Miner')
        self.assertEqual(manifest["id"], "plunge-bobs-moon-miner")
        self.assertEqual(manifest["starter"], "blank")
        for folder, _dirs, files in os.walk(dest):
            for name in files:
                with open(os.path.join(folder, name), "rb") as f:
                    self.assertNotIn(b"{{name}}", f.read(), name)
        with open(os.path.join(dest, ".luaurc")) as f:
            aliases = json.load(f)["aliases"]
        self.assertEqual(aliases["plunge"], os.path.join(REPO, "engine", "src", "plunge"))
        self.assertEqual(aliases["plunge-test"], os.path.join(REPO, "engine", "tests", "testkit"))
        with open(os.path.join(dest, ".gitignore")) as f:
            self.assertTrue({".plunge/", "gen/", ".luaurc"} <= set(f.read().split()))
        with open(os.path.join(self.env["PLUNGE_HOME"], "games.json")) as f:
            self.assertEqual([os.path.realpath(g["dir"]) for g in json.load(f)["games"]], [dest])

    def test_new_with_dir_and_errors(self):
        parent = os.path.join(self.root, "somewhere", "deeper")
        body = self.plunge_json("new", "Moon Miner", "--dir", parent)
        self.assertTrue(os.path.isfile(os.path.join(parent, "moon-miner", "game.json")))
        self.assertEqual(body["game"]["starter"], "blank")
        for args, code in ((["Moon Miner", "--dir", parent], "exists"), (["!!"], "bad-name"),
                           (["Dungeon"], "reserved"), (["dev-x"], "reserved"),
                           (["Fine Name", "--starter", "rpg"], "no-starter")):
            body = self.plunge_json("new", *args, code=1)
            self.assertEqual(body, {"ok": False, "error": {"code": code, "message": body["error"]["message"]}})
        self.assertFalse(os.path.exists(os.path.join(self.work, "fine-name")))


class Config(Sandboxed):
    def test_games_dir(self):
        env = dict(self.env)
        del env["PLUNGE_GAMES_DIR"]
        self.assertEqual(self.plunge_json("config", env=env)["config"]["games-dir"],
                         os.path.join(env["HOME"], "Plunge"))
        target = os.path.join(self.root, "my games")
        body = self.plunge_json("config", "games-dir", target, env=env)
        self.assertEqual(body["config"]["games-dir"], target)
        with open(os.path.join(env["PLUNGE_HOME"], "config.json")) as f:
            self.assertEqual(json.load(f)["gamesDir"], target)
        self.assertEqual(self.plunge_json("config", "games-dir", env=env)["config"]["games-dir"], target)
        # the environment variable wins over the setting
        self.assertEqual(self.plunge_json("config", "games-dir")["config"]["games-dir"], self.env["PLUNGE_GAMES_DIR"])
        self.assertEqual(self.plunge_json("config", "colour", code=1)["error"]["code"], "unknown-key")

    def test_auto_update(self):
        env = dict(self.env)
        del env["PLUNGE_AUTO_UPDATE"]
        self.assertEqual(self.plunge_json("config", "auto-update", env=env)["config"]["auto-update"], "on")
        self.assertEqual(self.plunge_json("config", "auto-update", "off", env=env)["config"]["auto-update"], "off")
        with open(os.path.join(env["PLUNGE_HOME"], "config.json")) as f:
            self.assertIs(json.load(f)["autoUpdate"], False)
        self.assertEqual(self.plunge_json("config", "auto-update", "maybe", env=env, code=1)["error"]["code"],
                         "bad-value")
        self.plunge_json("config", "auto-update", "on", env=env)
        # the environment variable wins over the setting (the sandbox sets it off)
        self.assertEqual(self.plunge_json("config", "auto-update")["config"]["auto-update"], "off")
        _rc, out, _err = self.plunge("config", "auto-update", "on")
        self.assertIn("(PLUNGE_AUTO_UPDATE is set, so off wins while it is.)", out)


class Prompt(Sandboxed):
    def test_prompt_fills_in_paths(self):
        text = self.plunge_json("prompt")["prompt"]
        self.assertIn(BIN, text)
        self.assertNotIn("{{", text)
        self.assertIn("plunge new", text)
        _rc, out, _err = self.plunge("prompt")
        self.assertEqual(out.rstrip("\n"), text.rstrip("\n"))


class Doctor(Sandboxed):
    cargo = False

    def test_doctor_with_cargo_hidden(self):
        rc, out, _err = self.plunge("doctor", "--json", code=None)
        body = json.loads(out)
        checks = body["checks"]
        by_name = {c["name"]: c for c in checks}
        for c in checks:
            self.assertEqual(set(c), CHECK_KEYS)
            self.assertEqual(c["fix"] is None, c["ok"], c)
        self.assertFalse(by_name["cargo"]["ok"])
        self.assertFalse(by_name["cargo"]["required"])
        self.assertIn("rustup", by_name["cargo"]["fix"])
        self.assertFalse(by_name["launcher"]["ok"])
        self.assertFalse(by_name["plunge on PATH"]["ok"])
        self.assertIn(os.path.join(REPO, "bin"), by_name["plunge on PATH"]["fix"])
        required_failed = [c for c in checks if c["required"] and not c["ok"]]
        self.assertEqual(rc, 1 if required_failed else 0)
        self.assertEqual(body["ok"], not required_failed)

    def test_doctor_fails_on_a_required_check(self):
        env = dict(self.env)
        env["PLUNGE_GAMES_DIR"] = "/dev/null/games"
        body = self.plunge_json("doctor", env=env, code=1)
        self.assertEqual(body["error"]["code"], "checks-failed")
        self.assertIn("games folder", body["error"]["message"])


@unittest.skipUnless(HAVE_TERN and HAVE_LUAU, "needs tern, luau and luau-analyze")
class Play(Sandboxed):
    def test_play_once_links_and_a_no_change_rebuild_does_not_relink(self):
        env, log = self.logging_tern()
        game_dir = self.fixture()
        body = self.plunge_json("play", game_dir, "--once", env=env)
        self.assertEqual(set(body), {"ok", "game", "watcher"})
        self.assertIsNone(body["watcher"])
        game = body["game"]
        self.assertEqual(set(game), GAME_KEYS)
        self.assertEqual((game["status"], game["linked"], game["id"]), ("ok", True, "plunge-box"))
        self.assertIsInstance(game["lastPlayed"], int)
        self.assertIn("plunge-box", self.tern_ids())
        self.assertTrue(os.path.isfile(os.path.join(game_dir, ".plunge", "build", "plugin.toml")))
        with open(os.path.join(game_dir, ".plunge", "state.json")) as f:
            state = json.load(f)
        self.assertEqual((state["status"], state["id"], state["error"]), ("ok", "plunge-box", None))
        self.plunge_json("play", game_dir, "--once", env=env)
        with open(log) as f:
            links = [l for l in f.read().splitlines() if l.startswith("plugin link")]
        self.assertEqual(len(links), 1, links)

    def test_plunge_id_changes_the_plugin_id(self):
        env = dict(self.env, PLUNGE_ID="plunge-dev")
        game = self.plunge_json("play", self.fixture(), "--once", env=env)["game"]
        self.assertEqual((game["id"], game["kind"]), ("plunge-dev-box", "plunge-dev-box.game"))
        self.assertIn("plunge-dev-box", self.tern_ids())

    def test_build_errors_land_in_state_json(self):
        game_dir = self.fixture()
        main = os.path.join(game_dir, "main.luau")
        with open(main) as f:
            src = f.read()
        lines = src.splitlines()
        lines[4] = "local SPEED = = 120"
        with open(main, "w") as f:
            f.write("\n".join(lines) + "\n")
        body = self.plunge_json("play", game_dir, "--once", code=1)
        self.assertEqual(body["error"]["code"], "build-failed")
        with open(os.path.join(game_dir, ".plunge", "state.json")) as f:
            state = json.load(f)
        self.assertEqual(state["status"], "error")
        self.assertEqual((state["error"]["file"], state["error"]["line"]), ("main.luau", 5))
        self.assertNotIn("plunge-box", self.tern_ids())
        listed = self.plunge_json("list")["games"][0]
        self.assertEqual((listed["status"], listed["error"]["line"]), ("error", 5))
        # fixed: the error clears
        with open(main, "w") as f:
            f.write(src)
        self.assertEqual(self.plunge_json("play", game_dir, "--once")["game"]["error"], None)

    def test_play_finds_a_game_by_name(self):
        self.fixture(name="moon-miner", title="Moon Miner", slug="moon-miner")
        game = self.plunge_json("play", "Moon Miner", "--once")["game"]
        self.assertEqual(game["id"], "plunge-moon-miner")
        self.assertEqual(self.plunge_json("play", "nope", "--once", code=1)["error"]["code"], "not-a-game")

    def test_detached_watcher_rebuilds_on_edit_and_exits_when_folder_goes(self):
        game_dir = self.fixture()
        body = self.plunge_json("play", game_dir, "--detach", "--no-open")
        pid = body["watcher"]["pid"]
        self.assertTrue(body["watcher"]["started"])
        self.assertTrue(body["game"]["watching"])
        state_path = os.path.join(game_dir, ".plunge", "state.json")

        def state():
            try:
                with open(state_path) as f:
                    return json.load(f)
            except (OSError, ValueError):
                return None
        self.assertTrue(wait_for(lambda: (state() or {}).get("status") == "ok"), state())
        self.assertTrue(wait_for(lambda: "plunge-box" in self.tern_ids()))
        again = self.plunge_json("play", game_dir, "--detach", "--no-open")
        self.assertEqual(again["watcher"], {"pid": pid, "started": False})
        first = state()["builtAt"]
        bundle = os.path.join(game_dir, ".plunge", "build")
        before = _luau_files(bundle)
        time.sleep(0.2)
        main = os.path.join(game_dir, "main.luau")
        with open(main) as f:
            src = f.read()
        with open(main, "w") as f:
            f.write(src.replace("local SPEED = 120", "local SPEED = 240"))
        self.assertTrue(wait_for(lambda: (state() or {}).get("builtAt", 0) > first and state()["status"] == "ok"))
        after = _luau_files(bundle)
        self.assertNotEqual(before, after)
        self.assertTrue(any(b"240" in v for v in after.values()))
        shutil.rmtree(game_dir)
        self.assertTrue(wait_for(lambda: not _alive(pid), timeout=5), "watcher outlived its folder")

    def test_human_detach_reports_the_first_build(self):
        game_dir = self.fixture()
        _rc, out, _err = self.plunge("play", "box", "--detach")
        self.assertRegex(out, r"Built Box in \d+\.\ds, linked as plunge-box\.\nWatching Box in the background")
        self.assertIn("plunge-box", self.tern_ids())
        _rc, out, _err = self.plunge("play", "box", "--detach")
        self.assertIn("Box is built and linked as plunge-box.\nAlready watching Box", out)
        self.plunge_json("stop", game_dir)
        main = os.path.join(game_dir, "main.luau")
        with open(main) as f:
            lines = f.read().splitlines()
        lines[4] = "local SPEED = = 120"
        with open(main, "w") as f:
            f.write("\n".join(lines) + "\n")
        _rc, out, _err = self.plunge("play", "box", "--detach")
        self.assertRegex(out, r"Box didn't build: main\.luau:5: .+\(fix it and save\)\nWatching Box")

    def test_stop_barrier_refuses_new_and_play_and_ends_watchers_before_any_link(self):
        game_dir = self.fixture()
        pid = self.plunge_json("play", game_dir, "--detach")["watcher"]["pid"]
        self.assertTrue(wait_for(lambda: "plunge-box" in self.tern_ids()))
        barrier = os.path.join(self.env["PLUNGE_HOME"], "stop-all")
        open(barrier, "w").close()
        self.assertTrue(wait_for(lambda: not _alive(pid), timeout=5), "watcher outlived the barrier")
        subprocess.run([sandbox.find_tool("tern"), "plugin", "unlink", "plunge-box"], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for args in (("play", game_dir, "--detach"), ("play", game_dir, "--once"), ("new", "Rock Hop")):
            body = self.plunge_json(*args, code=1)
            self.assertEqual(body["error"]["code"], "stopped", args)
        self.assertNotIn("plunge-box", self.tern_ids())
        self.assertFalse(os.path.exists(os.path.join(game_dir, ".plunge", "watch.pid")))
        self.assertFalse(os.path.exists(os.path.join(self.env["PLUNGE_GAMES_DIR"], "rock-hop")))
        self.assertEqual(self.plunge_json("stop", "--all")["ok"], True)  # stop still works
        os.remove(barrier)
        self.plunge_json("play", game_dir, "--once")
        self.assertIn("plunge-box", self.tern_ids())

    def test_detached_watcher_exits_when_unlinked(self):
        game_dir = self.fixture()
        pid = self.plunge_json("play", game_dir, "--detach")["watcher"]["pid"]
        self.assertTrue(wait_for(lambda: "plunge-box" in self.tern_ids()))
        time.sleep(0.5)
        subprocess.run([sandbox.find_tool("tern"), "plugin", "unlink", "plunge-box"], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.assertTrue(wait_for(lambda: not _alive(pid), timeout=12), "watcher outlived the unlink")

    def test_stop_stops_the_watcher_and_unlinks(self):
        game_dir = self.fixture()
        pid = self.plunge_json("play", game_dir, "--detach")["watcher"]["pid"]
        self.assertTrue(wait_for(lambda: "plunge-box" in self.tern_ids()))
        body = self.plunge_json("stop", game_dir)
        self.assertEqual(body, {"ok": True, "stopped": ["plunge-box"]})
        self.assertFalse(_alive(pid))
        self.assertNotIn("plunge-box", self.tern_ids())
        self.assertEqual(self.plunge_json("stop", game_dir), {"ok": True, "stopped": []})

    def test_foreground_play_rebuilds_and_ctrl_c_keeps_the_link(self):
        game_dir = self.fixture()
        p = subprocess.Popen([sys.executable, BIN, "play", game_dir], cwd=self.work, env=self.env,
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        try:
            self.assertTrue(wait_for(lambda: "plunge-box" in self.tern_ids()))
            self.assertTrue(wait_for(lambda: os.path.isfile(os.path.join(game_dir, ".plunge", "watch.pid"))))
            # a detached play reuses the foreground watcher
            self.assertEqual(self.plunge_json("play", game_dir, "--detach")["watcher"], {"pid": p.pid, "started": False})
            first = _state(game_dir)["builtAt"]
            time.sleep(0.2)
            with open(os.path.join(game_dir, "extra.luau"), "w") as f:
                f.write("return 1\n")
            self.assertTrue(wait_for(lambda: _state(game_dir)["builtAt"] > first))
            p.send_signal(signal.SIGINT)
            out = p.communicate(timeout=10)[0].decode("utf-8")
        finally:
            if p.poll() is None:
                p.kill()
        self.assertEqual(p.returncode, 0, out)
        self.assertIn("Stopped watching", out)
        self.assertIn("plunge-box", self.tern_ids())
        self.assertFalse(os.path.exists(os.path.join(game_dir, ".plunge", "watch.pid")))

    def test_demo_play_and_stop(self):
        body = self.plunge_json("play", "--demo", "gallery")
        self.assertEqual(set(body), {"ok", "demo", "watcher"})
        self.assertEqual(set(body["demo"]), DEMO_KEYS)
        self.assertEqual((body["demo"]["id"], body["demo"]["linked"]), ("plunge-gallery", True))
        self.assertTrue(os.path.isfile(os.path.join(self.env["PLUNGE_HOME"], "builds", "plunge-gallery", "plugin.toml")))
        self.assertEqual(self.plunge_json("play", "--demo", "hello", code=1)["error"]["code"], "no-demo")
        self.assertEqual(self.plunge_json("stop", "--demo", "gallery")["stopped"], ["plunge-gallery"])
        self.assertNotIn("plunge-gallery", self.tern_ids())

    def test_stop_a_game_whose_folder_is_gone(self):
        game_dir = self.fixture(name="moon-miner", slug="moon-miner")
        self.plunge_json("play", game_dir, "--once")
        shutil.rmtree(game_dir)
        self.assertEqual(self.plunge_json("stop", "moon-miner")["stopped"], ["plunge-moon-miner"])
        self.assertNotIn("plunge-moon-miner", self.tern_ids())
        self.assertFalse(os.path.exists(os.path.join(self.env["TERN_CONFIG_DIR"], "plugins", "plunge-moon-miner.path")))

    def test_list_hint_fits_the_state(self):
        game_dir = self.fixture()

        def hint():
            return self.plunge("list")[1].strip().splitlines()[-1]
        self.plunge_json("new", "Zed")  # never played: listed after box once box is played
        self.plunge_json("play", game_dir, "--once")
        self.assertEqual(hint(), "Next: edit ./box/main.luau, then plunge play box to rebuild on save")
        self.plunge_json("play", game_dir, "--detach")
        self.assertTrue(wait_for(lambda: _state(game_dir)["status"] == "ok"))
        self.assertEqual(hint(), "Next: edit ./box/main.luau; it reloads on save")
        self.plunge_json("stop", game_dir)
        self.assertEqual(hint(), "Next: plunge play box")
        main = os.path.join(game_dir, "main.luau")
        with open(main) as f:
            lines = f.read().splitlines()
        lines[4] = "local SPEED = = 120"
        with open(main, "w") as f:
            f.write("\n".join(lines) + "\n")
        self.plunge_json("play", game_dir, "--once", code=1)
        self.assertRegex(hint(), r"^Next: fix \./box/main\.luau:5 \(.+\), then plunge play box$")

    def test_stop_all(self):
        a = self.fixture(name="a", slug="aa")
        b = self.fixture(name="b", slug="bb")
        self.plunge_json("play", a, "--once")
        self.plunge_json("play", b, "--once")
        self.assertTrue({"plunge-aa", "plunge-bb"} <= self.tern_ids())
        self.assertEqual(sorted(self.plunge_json("stop", "--all")["stopped"]), ["plunge-aa", "plunge-bb"])
        self.assertFalse({"plunge-aa", "plunge-bb"} & self.tern_ids())


def _state(game_dir):
    with open(os.path.join(game_dir, ".plunge", "state.json")) as f:
        return json.load(f)


def _luau_files(folder):
    found = {}
    for name in os.listdir(folder):
        if name.endswith(".luau"):
            with open(os.path.join(folder, name), "rb") as f:
                found[name] = f.read()
    return found


def _alive(pid):
    try:
        if os.waitpid(pid, os.WNOHANG)[0] == pid:
            return False
    except ChildProcessError:
        pass
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    out = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], stdout=subprocess.PIPE).stdout.decode().strip()
    return bool(out) and not out.startswith("Z")


class List(Sandboxed):
    def test_order_dedupe_and_demos(self):
        games_dir = self.env["PLUNGE_GAMES_DIR"]
        old = self.fixture(name="old", parent=games_dir, title="Old One", slug="old")
        recent = self.fixture(name="recent", parent=self.work, title="Recent", slug="recent")
        self.fixture(name="zeta", parent=games_dir, title="zeta", slug="zeta")
        self.fixture(name="alpha", parent=games_dir, title="Alpha", slug="alpha")
        gone = os.path.join(self.root, "gone")
        registry = {"games": [{"dir": old, "lastPlayed": 100}, {"dir": recent, "lastPlayed": 200},
                              {"dir": gone, "lastPlayed": 300},
                              {"dir": os.path.join(games_dir, "alpha"), "lastPlayed": None}]}
        os.makedirs(self.env["PLUNGE_HOME"], exist_ok=True)
        with open(os.path.join(self.env["PLUNGE_HOME"], "games.json"), "w") as f:
            json.dump(registry, f)
        body = self.plunge_json("list")
        self.assertEqual(set(body), {"ok", "gamesDir", "games", "friends"})
        self.assertEqual(body["friends"], [])
        self.assertEqual(body["gamesDir"], games_dir)
        self.assertEqual([g["name"] for g in body["games"]], ["Recent", "Old One", "Alpha", "zeta"])
        self.assertEqual([g["lastPlayed"] for g in body["games"]], [200, 100, None, None])
        with open(os.path.join(self.env["PLUNGE_HOME"], "games.json")) as f:
            self.assertNotIn(gone, [g["dir"] for g in json.load(f)["games"]])
        demos = self.plunge_json("list", "--all")["demos"]
        self.assertEqual([d["demo"] for d in demos], ["dungeon", "platformer", "gallery"])
        for d in demos:
            self.assertEqual(set(d), DEMO_KEYS)
            self.assertEqual(d["id"], "plunge-" + d["demo"])
            self.assertFalse(d["linked"])


@unittest.skipUnless(HAVE_TERN and HAVE_LUAU, "needs tern, luau and luau-analyze")
class Test(Sandboxed):
    def test_all_steps_and_shots(self):
        game_dir = self.fixture()
        _rc, out, _err = self.plunge("test", "box")
        self.assertIn("Shots: ./box/.plunge/shots/open/open.png\n", out)
        self.assertNotIn("-dark", out)
        body = self.plunge_json("test", game_dir)
        self.assertEqual([s["name"] for s in body["steps"]], ["analyze", "unit tests/box.test.luau", "build", "tern"])
        self.assertTrue(all(s["ok"] for s in body["steps"]))
        self.assertTrue(body["shots"])
        dark = [s.endswith("-dark.png") for s in body["shots"]]
        self.assertEqual(dark, sorted(dark), "light-theme shots come first")
        self.assertIn(False, dark)
        for shot in body["shots"]:
            self.assertTrue(shot.startswith(os.path.join(game_dir, ".plunge", "shots")), shot)
            self.assertTrue(os.path.isfile(shot))
        self.assertTrue(os.path.isfile(os.path.join(game_dir, ".plunge", "test-build", "plugin.toml")))
        self.assertNotIn("plunge-box", self.tern_ids())

    def test_failures_and_no_tern(self):
        game_dir = self.fixture()
        with open(os.path.join(game_dir, "tests", "box.test.luau")) as f:
            src = f.read()
        with open(os.path.join(game_dir, "tests", "box.test.luau"), "w") as f:
            f.write(src.replace("t.eq(run:scene().box.x, 160)", "t.eq(run:scene().box.x, 161)"))
        body = self.plunge_json("test", game_dir, "--no-tern", code=1)
        self.assertEqual(body["error"]["code"], "tests-failed")
        steps = {s["name"]: s for s in body["steps"]}
        self.assertFalse(steps["unit tests/box.test.luau"]["ok"])
        self.assertTrue(steps["build"]["ok"])
        self.assertEqual(steps["tern"]["detail"], "skipped (--no-tern)")
        self.assertEqual(body["shots"], [])


@unittest.skipUnless(HAVE_TERN and HAVE_LUAU, "needs tern, luau and luau-analyze")
class Share(Sandboxed):
    def tern_install(self, folder):
        p = subprocess.run([sandbox.find_tool("tern"), "plugin", "install", folder], env=self.env,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        self.assertEqual(p.returncode, 0, p.stdout.decode("utf-8"))

    def git(self, *args):
        p = subprocess.run([sandbox.find_tool("git"), "-c", "user.name=t", "-c", "user.email=t@t.invalid"]
                           + list(args), cwd=self.work, env=self.env, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=60)
        self.assertEqual(p.returncode, 0, p.stdout.decode("utf-8"))

    def test_share_builds_a_package_tern_installs(self):
        game_dir = self.fixture()
        play = os.path.join(game_dir, "play")
        body = self.plunge_json("share", game_dir)
        self.assertEqual([s["name"] for s in body["steps"]], ["analyze", "unit tests/box.test.luau", "build", "tern"])
        self.assertTrue(all(s["ok"] for s in body["steps"]))
        share = body["share"]
        self.assertEqual((share["id"], share["dir"], share["git"]), ("plunge-box", play, "none"))
        self.assertEqual((share["install"], share["zip"], share["sound"]), (None, None, None))
        self.assertEqual(share["files"], sum(len(f) for _r, _d, f in os.walk(play)))
        self.assertTrue(os.path.isfile(os.path.join(play, "plugin.toml")))
        self.assertTrue(os.path.isfile(os.path.join(play, "tests", "open.txt")))
        self.tern_install(play)
        self.assertIn("plunge-box", self.tern_ids())

        again = self.plunge_json("share", game_dir)
        self.assertFalse(again["share"]["changed"])
        self.assertEqual(again["steps"][0]["detail"], body["steps"][0]["detail"], "play/ is not analyzed")
        _rc, out, _err = self.plunge("share", "box", "--no-test")
        self.assertIn("Shared Box as plunge-box in ./box/play (", out)
        self.assertIn("plunge share box --zip", out)

    def test_installed_shares_are_friends(self):
        friend = self.fixture(name="comet", parent=os.path.join(self.root, "ana"), title="Comet Dash", slug="comet")
        self.plunge_json("share", friend, "--no-test")
        self.tern_install(os.path.join(friend, "play"))
        # Not friends: a hand-made plugin installed the same way, and the user's own game (linked, and shared).
        other = os.path.join(self.root, "other")
        shutil.copytree(os.path.join(friend, "play"), other)
        with open(os.path.join(other, "plugin.toml")) as f:
            toml = f.read().split("\n", 1)[1].replace('id = "plunge-comet"', 'id = "notes"')
        with open(os.path.join(other, "plugin.toml"), "w") as f:
            f.write("# hand-made\n" + toml)
        self.tern_install(other)
        box = self.fixture()
        self.plunge("play", box, "--once", "--no-open")
        self.plunge_json("share", box, "--no-test", "--id", "box-by-me")
        self.tern_install(os.path.join(box, "play"))
        self.assertTrue({"plunge-comet", "notes", "plunge-box", "box-by-me"} <= set(self.tern_ids()))
        body = self.plunge_json("list")
        self.assertEqual(body["friends"], [{"id": "plunge-comet", "name": "Comet Dash", "version": "0.1.0",
                                            "kind": "plunge-comet.game", "from": None}])
        # Installed from GitHub, Tern records where: the friend shows it, short.
        plugins = subprocess.run([sandbox.find_tool("tern"), "plugin", "dir"], env=self.env,
                                 stdout=subprocess.PIPE).stdout.decode("utf-8").strip()
        with open(os.path.join(plugins, "plunge-comet", ".tern-origin.json"), "w") as f:
            json.dump({"url": "https://github.com/ana/games.git", "path": "comet/play", "commit": "0" * 40}, f)
        self.assertEqual(self.plunge_json("list")["friends"][0]["from"], "github.com/ana/games")
        _rc, out, _err = self.plunge("list")
        self.assertIn("From friends:\n  Comet Dash", out)
        self.assertIn("from github.com/ana/games", out)
        self.assertIn("⌘K → New Comet Dash block", out)

    def test_share_id_sticks_and_is_checked(self):
        game_dir = self.fixture()
        body = self.plunge_json("share", game_dir, "--no-test", "--id", "box-by-ana")
        self.assertEqual(body["share"]["id"], "box-by-ana")
        with open(os.path.join(game_dir, "play", "plugin.toml")) as f:
            self.assertIn('id = "box-by-ana"\n', f.read())
        self.assertEqual(self.plunge_json("share", game_dir, "--no-test")["share"]["id"], "box-by-ana")
        for bad in ("Bad_Id", "plunge-dungeon", "x" * 33):
            body = self.plunge_json("share", game_dir, "--no-test", "--id", bad, code=1)
            self.assertEqual(body["error"]["code"], "bad-id", bad)

    def test_share_zip(self):
        import zipfile
        game_dir = self.fixture()
        body = self.plunge_json("share", game_dir, "--no-test", "--zip")
        path = os.path.join(self.work, "box.zip")
        self.assertEqual(body["share"]["zip"], path)
        with zipfile.ZipFile(path) as zf:
            names = zf.namelist()
            self.assertTrue(all(n.startswith("box/") for n in names), names)
            self.assertIn("box/plugin.toml", names)
            dest = os.path.join(self.root, "unzipped")
            zf.extractall(dest)
        self.tern_install(os.path.join(dest, "box"))
        self.assertIn("plunge-box", self.tern_ids())
        _rc, out, _err = self.plunge("share", "box", "--no-test", "--zip")
        self.assertIn("unzip box.zip && tern plugin install ./box\n", out)

    def test_share_git_states(self):
        game_dir = self.fixture()

        def state():
            return self.plunge_json("share", game_dir, "--no-test")["share"]

        self.git("init", "-q")
        self.git("remote", "add", "origin", "git@github.com:ana/games.git")
        with open(os.path.join(game_dir, ".gitignore"), "w") as f:
            f.write(".plunge/\nplay/\n")
        self.assertEqual(state()["git"], "ignored")
        with open(os.path.join(game_dir, ".gitignore"), "w") as f:
            f.write(".plunge/\n")
        s = state()
        self.assertEqual(s["git"], "dirty")
        self.assertEqual(s["install"], "tern plugin install github.com/ana/games/box/play")
        _rc, out, _err = self.plunge("share", "box", "--no-test")
        self.assertIn("git -C box add play && git -C box commit -m 'Share Box'", out)
        self.assertIn("  tern plugin install github.com/ana/games/box/play\n", out)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "box")
        self.assertEqual(state()["git"], "unpushed")
        up = os.path.join(self.root, "up.git")
        self.git("init", "-q", "--bare", up)
        self.git("remote", "add", "up", up)
        self.git("push", "-q", "-u", "up", "HEAD")
        self.assertEqual(state()["git"], "pushed")
        self.git("remote", "set-url", "origin", "https://gitlab.com/ana/games.git")
        s = state()
        self.assertEqual((s["git"], s["install"]), ("no-github", None))

    def test_share_refuses_failing_tests_and_a_taken_folder(self):
        game_dir = self.fixture()
        test_file = os.path.join(game_dir, "tests", "box.test.luau")
        with open(test_file) as f:
            src = f.read()
        with open(test_file, "w") as f:
            f.write(src.replace("t.eq(run:scene().box.x, 160)", "t.eq(run:scene().box.x, 161)"))
        body = self.plunge_json("share", game_dir, code=1)
        self.assertEqual(body["error"]["code"], "tests-failed")
        self.assertIn("--no-test", body["error"]["message"])
        self.assertFalse(os.path.exists(os.path.join(game_dir, "play")))
        with open(test_file, "w") as f:
            f.write(src)
        os.makedirs(os.path.join(game_dir, "play"))
        notes = os.path.join(game_dir, "play", "notes.txt")
        with open(notes, "w") as f:
            f.write("mine\n")
        body = self.plunge_json("share", game_dir, code=1)
        self.assertEqual(body["error"]["code"], "share-dir-taken")
        self.assertTrue(os.path.isfile(notes))


def git_in(cwd, env, *args):
    p = subprocess.run([sandbox.find_tool("git"), "-c", "user.name=t", "-c", "user.email=t@t.invalid"] + list(args),
                       cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
    if p.returncode != 0:
        raise AssertionError("git %s: %s" % (" ".join(args), p.stdout.decode("utf-8", "replace")))
    return p.stdout.decode("utf-8").strip()


class FromClone(Sandboxed):
    """Runs a clone of this checkout (its working tree's changes committed, so it runs this code) whose upstream
    (`origin`) is a bare repository in the sandbox: no network, and this checkout is never fetched or changed."""

    cargo = False

    @classmethod
    def setUpClass(cls):
        cls.seed_root = tempfile.mkdtemp(prefix="plunge-update-seed-")
        env = sandbox.env(cls.seed_root, cargo=False)
        cls.seed = os.path.join(cls.seed_root, "seed")
        git_in(cls.seed_root, env, "clone", "-q", "--local", REPO, cls.seed)
        changed = git_in(REPO, env, "ls-files", "-z", "--modified", "--others", "--exclude-standard")
        for rel in sorted(set(p for p in changed.split("\0") if p and not p.startswith("."))):
            src, dst = os.path.join(REPO, rel), os.path.join(cls.seed, rel)
            if os.path.lexists(src):
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copy2(src, dst, follow_symlinks=False)
            elif os.path.lexists(dst):
                os.remove(dst)
        git_in(cls.seed, env, "add", "-A")
        git_in(cls.seed, env, "commit", "-q", "--allow-empty", "-m", "working tree")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.seed_root, ignore_errors=True)

    def setUp(self):
        super().setUp()
        self.up = os.path.join(self.root, "up.git")
        self.checkout = os.path.join(self.root, "checkout")
        self.git(self.root, "clone", "-q", "--bare", self.seed, self.up)
        self.git(self.root, "clone", "-q", self.up, self.checkout)
        self.others = 0

    def git(self, cwd, *args):
        return git_in(cwd, self.env, *args)

    def other(self):
        """A clone of the upstream of its own, as another developer's."""
        self.others += 1
        other = os.path.join(self.root, "other-%d" % self.others)
        self.git(self.root, "clone", "-q", self.up, other)
        return other

    def push_upstream(self, name):
        """A commit upstream (a new file NAME), not released."""
        other = self.other()
        with open(os.path.join(other, name), "w") as f:
            f.write("news\n")
        self.git(other, "add", name)
        self.git(other, "commit", "-q", "-m", name)
        self.git(other, "push", "-q")
        return self.git(other, "rev-parse", "HEAD")

    def head(self):
        return self.git(self.checkout, "rev-parse", "HEAD")

    def read(self, *path):
        with open(os.path.join(self.checkout, *path), encoding="utf-8") as f:
            return f.read()


@unittest.skipUnless(HAVE_TERN and HAVE_LUAU and sandbox.find_tool("git"), "needs tern, luau and git")
class Update(FromClone):
    def setUp(self):
        super().setUp()
        self.env["PLUNGE_AUTO_UPDATE"] = "on"

    def update(self, *args, env=None):
        p = subprocess.run([sys.executable, os.path.join(self.checkout, "bin", "plunge"), "update"] + list(args),
                           cwd=self.work, env=env or self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=900)
        out, err = p.stdout.decode("utf-8"), p.stderr.decode("utf-8")
        self.assertEqual(p.returncode, 0, "plunge update %s\nstdout:\n%s\nstderr:\n%s" % (" ".join(args), out, err))
        return json.loads(out) if "--json" in args else out

    def release_upstream(self, version, at=None):
        """Upstream's release: VERSION, a commit and the tag vVERSION, pushed (`at`: tag that commit only)."""
        other = self.other()
        if at is None:
            with open(os.path.join(other, "VERSION"), "w") as f:
                f.write(version + "\n")
            self.git(other, "commit", "-q", "-am", "Release v" + version)
            at = self.git(other, "rev-parse", "HEAD")
            self.git(other, "push", "-q")
        self.git(other, "tag", "-a", "v" + version, at, "-m", "Plunge " + version)
        self.git(other, "push", "-q", "origin", "v" + version)
        return at

    def test_plunge_follows_release_tags_and_rebuilds(self):
        start = self.head()
        branch = self.git(self.checkout, "symbolic-ref", "--short", "HEAD")
        self.assertEqual(self.update("--json")["plunge"], {
            "state": "current", "from": "0.1.0", "to": None, "fromCommit": start[:7], "toCommit": None,
            "message": "no release yet"})
        self.release_upstream("0.1.0", at=start)
        self.assertEqual(self.update("--json")["plunge"]["state"], "current")
        tag = self.release_upstream("0.2.0")
        self.push_upstream("NEWS.txt")  # past the release on main: not pulled
        body = self.update("--json")
        self.assertEqual(body["plunge"], {"state": "updated", "from": "0.1.0", "to": "0.2.0", "fromCommit": start[:7],
                                          "toCommit": tag[:7], "message": None})
        self.assertEqual((self.head(), self.git(self.checkout, "symbolic-ref", "--short", "HEAD")), (tag, branch))
        self.assertEqual(self.read("VERSION"), "0.2.0\n")
        # rebuilt by the updated checkout's own `plunge setup`: the launcher is built (as 0.2.0) and linked
        with open(os.path.join(self.env["PLUNGE_HOME"], "builds", "plunge", "plugin.toml")) as f:
            self.assertIn('\nversion = "0.2.0"\n', f.read())
        self.assertIn("plunge", self.tern_ids())
        self.assertTrue(self.update().endswith("\nEverything is up to date.\n"))
        p = subprocess.run([sys.executable, os.path.join(self.checkout, "bin", "plunge"), "--version"], env=self.env,
                           stdout=subprocess.PIPE)
        self.assertEqual(p.stdout.decode("utf-8"), "plunge 0.2.0\n")

        # tracked changes: nothing is pulled
        self.release_upstream("0.3.0")
        with open(os.path.join(self.checkout, "README.md"), "a") as f:
            f.write("\nmine\n")
        body = self.update("--json")
        self.assertEqual((body["plunge"]["state"], self.head()), ("changed", tag))
        self.assertIn("Plunge's checkout has changes", self.update())
        # a development checkout past the latest release is left alone
        self.git(self.checkout, "checkout", "-q", "--", "README.md")
        self.git(self.checkout, "fetch", "-q")
        self.git(self.checkout, "merge", "-q", "--ff-only", "origin/" + branch)
        self.git(self.checkout, "commit", "-q", "--allow-empty", "-m", "mine")
        mine = self.head()
        self.assertEqual(self.update("--json")["plunge"]["state"], "current")
        self.assertEqual(self.head(), mine)
        # commits of its own beside the release: never merged or rebased
        self.git(self.checkout, "reset", "-q", "--hard", tag)
        self.git(self.checkout, "commit", "-q", "--allow-empty", "-m", "mine")
        mine = self.head()
        self.assertEqual(self.update("--json")["plunge"]["state"], "ahead")
        self.assertEqual(self.head(), mine)

    def logging_stub_tern(self):
        """An environment whose `tern` logs each call and answers `plugin install github.com/…` itself (no
        network); everything else runs the real one."""
        wrap = os.path.join(self.root, "wrap")
        os.makedirs(wrap, exist_ok=True)
        log = os.path.join(self.root, "tern-calls.log")
        with open(os.path.join(wrap, "tern"), "w") as f:
            f.write('#!/bin/sh\necho "$*" >> %s\ncase "$1 $2 $3" in "plugin install github.com/"*) exit 0;; esac\n'
                    'exec %s "$@"\n' % (log, sandbox.find_tool("tern")))
        os.chmod(os.path.join(wrap, "tern"), 0o755)
        env = dict(self.env)
        env["PATH"] = wrap + os.pathsep + env["PATH"]
        return env, log

    def test_friends_installed_from_github_are_installed_again_when_their_repository_moved(self):
        friend = self.fixture(name="comet", parent=os.path.join(self.root, "ana"), title="Comet Dash", slug="comet")
        self.plunge_json("share", friend, "--no-test")
        subprocess.run([sandbox.find_tool("tern"), "plugin", "install", os.path.join(friend, "play")], env=self.env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=120)
        # The friend's repository, where github.com/ana/games leads (the sandbox HOME's git config).
        games = os.path.join(self.root, "games-src")
        os.makedirs(games)
        self.git(games, "init", "-q")
        self.git(games, "commit", "-q", "--allow-empty", "-m", "comet")
        tip = self.git(games, "rev-parse", "HEAD")
        with open(os.path.join(self.env["HOME"], ".gitconfig"), "w") as f:
            f.write('[url "%s"]\n\tinsteadOf = https://github.com/ana/games\n' % games)
        plugins = subprocess.run([sandbox.find_tool("tern"), "plugin", "dir"], env=self.env,
                                 stdout=subprocess.PIPE).stdout.decode("utf-8").strip()
        origin = os.path.join(plugins, "plunge-comet", ".tern-origin.json")

        def installed_from(commit):
            with open(origin, "w") as f:
                json.dump({"url": "https://github.com/ana/games", "path": "comet/play", "commit": commit}, f)

        installed_from("0" * 40)
        env, log = self.logging_stub_tern()
        body = self.update("--json", env=env)
        self.assertEqual(body["friends"], [{"id": "plunge-comet", "name": "Comet Dash", "origin": "github.com/ana/games",
                                            "state": "updated", "from": "0000000", "to": tip[:7], "message": None}])
        self.assertEqual(body["plunge"]["state"], "current")
        with open(log) as f:
            installs = [l for l in f.read().splitlines() if l.startswith("plugin install")]
        self.assertEqual(installs, ["plugin install github.com/ana/games/comet/play --force"])
        self.assertIn("Comet Dash updated from github.com/ana/games (0000000 → %s).\n" % tip[:7], self.update(env=env))

        installed_from(tip)
        os.remove(log)
        body = self.update("--json", env=env)
        self.assertEqual(body["friends"][0]["state"], "current")
        with open(log) as f:
            self.assertEqual([l for l in f.read().splitlines() if l.startswith("plugin install")], [])
        # unreachable: reported, tried again within the hour
        with open(os.path.join(self.env["HOME"], ".gitconfig"), "w") as f:
            f.write('[url "%s"]\n\tinsteadOf = https://github.com/ana/games\n' % os.path.join(self.root, "gone"))
        body = self.update("--json", env=env)
        self.assertEqual((body["friends"][0]["state"], body["friends"][0]["to"]), ("offline", None))
        with open(os.path.join(self.env["PLUNGE_HOME"], "update.json")) as f:
            self.assertIs(json.load(f)["complete"], False)

    def test_auto_checks_at_most_once_a_day_one_at_a_time(self):
        record = os.path.join(self.env["PLUNGE_HOME"], "update.json")
        body = self.update("--auto", "--json")
        self.assertEqual((body["skipped"], body["plunge"]["state"]), (None, "current"))
        with open(record) as f:
            self.assertIs(json.load(f)["complete"], True)
        self.assertEqual(self.update("--auto", "--json"), {"ok": True, "skipped": "recent", "plunge": None,
                                                            "friends": []})
        self.assertIsNone(self.update("--json")["skipped"])  # asked for: checks now
        for complete, hours, skipped in ((True, 19, "recent"), (True, 21, None), (False, 0.5, "recent"),
                                         (False, 2, None)):
            with open(record, "w") as f:
                json.dump({"checkedAt": int(time.time() - hours * 3600), "complete": complete}, f)
            self.assertEqual(self.update("--auto", "--json")["skipped"], skipped, (complete, hours))

        os.remove(record)
        off = dict(self.env, PLUNGE_AUTO_UPDATE="off")
        self.assertEqual(self.update("--auto", "--json", env=off)["skipped"], "off")
        self.assertIn("Auto-update is off while PLUNGE_AUTO_UPDATE=off.", self.update("--auto", env=off))
        unset = dict(self.env)
        del unset["PLUNGE_AUTO_UPDATE"]
        self.plunge_json("config", "auto-update", "off", env=unset)
        self.assertEqual(self.update("--auto", "--json", env=unset)["skipped"], "off")
        self.assertIsNone(self.update("--json", env=unset)["skipped"])  # asked for: checks even when off
        self.plunge_json("config", "auto-update", "on", env=unset)
        os.remove(record)

        import fcntl
        with open(os.path.join(self.env["PLUNGE_HOME"], "update.lock"), "a") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            self.assertEqual(self.update("--auto", "--json", env=unset)["skipped"], "busy")
            self.assertEqual(self.update("--json")["skipped"], "busy")
        self.assertIsNone(self.update("--auto", "--json", env=unset)["skipped"])


@unittest.skipUnless(sandbox.find_tool("git"), "needs git")
class Release(FromClone):
    """tools/release.py in the clone: refusals first, then a local release, then one pushed with `gh` stubbed."""

    def setUp(self):
        super().setUp()
        self.gh_log = os.path.join(self.root, "gh-calls.json")
        wrap = os.path.join(self.root, "wrap")
        os.makedirs(wrap)
        with open(os.path.join(wrap, "gh"), "w") as f:
            f.write("#!%s\nimport json, sys\nwith open(%r, 'a') as f:\n"
                    "    f.write(json.dumps(sys.argv[1:]) + '\\n')\n" % (sys.executable, self.gh_log))
        os.chmod(os.path.join(wrap, "gh"), 0o755)
        self.env["PATH"] = wrap + os.pathsep + self.env["PATH"]
        for who in ("AUTHOR", "COMMITTER"):
            self.env["GIT_%s_NAME" % who], self.env["GIT_%s_EMAIL" % who] = "t", "t@t.invalid"

    def release(self, *args, code=0):
        p = subprocess.run([sys.executable, os.path.join(self.checkout, "tools", "release.py")] + list(args),
                           cwd=self.work, env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=120)
        out, err = p.stdout.decode("utf-8"), p.stderr.decode("utf-8")
        self.assertEqual(p.returncode, code, "release %s\nstdout:\n%s\nstderr:\n%s" % (" ".join(args), out, err))
        return out + err

    def note(self, text):
        """Writes TEXT into the changelog's Unreleased section and commits it."""
        path = os.path.join(self.checkout, "CHANGELOG.md")
        with open(path, encoding="utf-8") as f:
            log = f.read()
        with open(path, "w", encoding="utf-8") as f:
            f.write(log.replace("## [Unreleased]\n", "## [Unreleased]\n\n" + text + "\n", 1))
        self.git(self.checkout, "commit", "-q", "-am", "note")

    def upstream_tags(self):
        return self.git(self.root, "ls-remote", "--tags", self.up)

    def test_release_refuses_then_tags_then_pushes(self):
        self.assertEqual(self.git(self.checkout, "symbolic-ref", "--short", "HEAD"), "main")
        self.assertIn("Unreleased section is empty", self.release("0.2.0", code=1))
        self.assertIn("isn't above the current version, 0.1.0", self.release("0.1.0", code=1))
        self.assertIn("isn't a version", self.release("1.2", code=1))
        notes = "### Added\n\n- Rockets."
        self.note(notes)
        with open(os.path.join(self.checkout, "README.md"), "a") as f:
            f.write("\nmine\n")
        self.assertIn("Tracked files have changes", self.release("0.2.0", code=1))
        self.git(self.checkout, "checkout", "-q", "--", "README.md")
        self.git(self.checkout, "checkout", "-q", "-b", "side")
        self.assertIn("Releases are cut from main; this checkout is on side.", self.release("0.2.0", code=1))
        self.git(self.checkout, "checkout", "-q", "main")
        self.push_upstream("NEWS.txt")
        self.assertIn("behind origin/main: pull first", self.release("0.2.0", code=1))
        self.git(self.checkout, "pull", "-q", "--no-rebase", "--no-edit")
        self.assertEqual(self.read("VERSION"), "0.1.0\n")  # nothing written by a refusal

        out = self.release("0.2.0")
        self.assertIn("Released v0.2.0 (0.1.0 → 0.2.0)", out)
        self.assertIn("\n  git push --atomic origin main v0.2.0\n", out)
        self.assertIn("gh release create v0.2.0 --title 'Plunge 0.2.0'", out)
        today = time.strftime("%Y-%m-%d")
        self.assertEqual(self.read("VERSION"), "0.2.0\n")
        self.assertIn("## [Unreleased]\n\n## [0.2.0] - %s\n\n%s\n\n## [0.1.0] - " % (today, notes),
                      self.read("CHANGELOG.md"))
        self.assertEqual(self.git(self.checkout, "log", "-1", "--format=%s"), "Release v0.2.0")
        self.assertEqual(self.git(self.checkout, "cat-file", "-t", "v0.2.0"), "tag")
        self.assertEqual(self.git(self.checkout, "tag", "-l", "--format=%(contents)", "v0.2.0"),
                         "Plunge 0.2.0 - %s\n\n%s" % (today, notes))
        self.assertNotIn("v0.2.0", self.upstream_tags())
        self.assertFalse(os.path.exists(self.gh_log))
        self.assertIn("isn't above the current version, 0.2.0", self.release("0.2.0", code=1))

        self.note("### Fixed\n\n- Gravity.")
        out = self.release("0.3.0", "--push")
        self.assertIn("Pushed main and v0.3.0 to origin.", out)
        self.assertIn("refs/tags/v0.3.0", self.upstream_tags())
        self.assertEqual(self.git(self.root, "--git-dir", self.up, "rev-parse", "main"), self.head())
        with open(self.gh_log) as f:
            self.assertEqual([json.loads(l) for l in f], [["release", "create", "v0.3.0", "--title", "Plunge 0.3.0",
                                                          "--notes", "### Fixed\n\n- Gravity."]])


@unittest.skipUnless(HAVE_TERN, "needs tern")
class Setup(Sandboxed):
    cargo = False

    def test_setup_records_tools_and_links_the_demos(self):
        rc, out, err = self.plunge("setup", "--json", code=None)
        body = json.loads(out)
        payload = body
        self.assertEqual(rc, 0 if body["ok"] else 1, err)
        demo_ids = {"plunge-dungeon", "plunge-platformer", "plunge-gallery"}
        self.assertTrue(demo_ids <= set(payload["linked"]), payload)
        self.assertTrue(demo_ids <= self.tern_ids())
        self.assertEqual(payload["pathLine"], 'export PATH="%s:$PATH"' % os.path.join(REPO, "bin"))
        with open(os.path.join(self.env["PLUNGE_HOME"], "config.json")) as f:
            config = json.load(f)
        self.assertEqual(set(config["tools"]), {"tern", "luau", "luau-analyze", "cargo"})
        self.assertIsNone(config["tools"]["cargo"])
        self.assertTrue(config["tools"]["tern"])
        # nothing changed: setup again links nothing new and leaves the links alone
        env, log = self.logging_tern()
        self.plunge("setup", "--json", env=env, code=None)
        with open(log) as f:
            self.assertEqual([l for l in f.read().splitlines() if l.startswith("plugin link")], [])
        # never touches shell startup files
        for name in (".zshrc", ".zprofile", ".bashrc", ".bash_profile", ".profile", ".config/fish"):
            self.assertFalse(os.path.exists(os.path.join(self.env["HOME"], name)), name)


if __name__ == "__main__":
    unittest.main()
