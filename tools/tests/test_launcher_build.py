"""Tests for tools/launcher_build.py: the package it writes, the generated settings, the output-safety rule."""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import launcher_build  # noqa: E402

LUAU = shutil.which("luau")
ENV = {"HOME": "/Users/x", "PLUNGE_HOME": "/tmp/ph", "PLUNGE_ID": "plunge-dev"}


class LauncherBuildTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="launcher-build-")
        self.out = os.path.join(self.tmp, "pkg")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def read(self, name):
        with open(os.path.join(self.out, name), "r", encoding="utf-8") as f:
            return f.read()

    def test_ids_follow_the_base_and_the_manifest_names_the_package(self):
        launcher_build.build(self.out, settings={"recordCopy": True}, env=ENV)
        manifest = self.read("plugin.toml")
        self.assertTrue(manifest.startswith(launcher_build.MARK + "\n"))
        self.assertIn('id = "plunge-dev"', manifest)
        self.assertNotIn("{{", manifest)
        settings = self.read("settings.luau")
        self.assertIn('kind = "plunge-dev-dungeon.dungeon"', settings)
        self.assertIn("recordCopy = true", settings)
        self.assertIn('plungeHome = "/tmp/ph"', settings)
        self.assertNotIn("gamesDir", settings)  # not pinned: the CLI decides
        for name in ("host.luau", "window.luau", "ui.luau", "art.luau", "pane.css", "dungeon.png",
                     "shot-gallery.png", "tiny-dungeon-License.txt"):
            self.assertTrue(os.path.isfile(os.path.join(self.out, name)), name)

    def test_an_explicit_id_wins_over_the_base(self):
        launcher_build.build(self.out, id="plunge-x", env=ENV)
        self.assertIn('id = "plunge-x"', self.read("plugin.toml"))
        self.assertIn('idBase = "plunge-dev"', self.read("settings.luau"))

    def test_a_rebuild_without_change_writes_nothing(self):
        self.assertTrue(launcher_build.build(self.out, env=ENV).changed)
        host = os.path.join(self.out, "host.luau")
        before = os.stat(host).st_mtime_ns
        self.assertFalse(launcher_build.build(self.out, env=ENV).changed)
        res = launcher_build.build(self.out, settings={"recordCopy": True}, env=ENV)
        self.assertTrue(res.changed)
        self.assertEqual(os.stat(host).st_mtime_ns, before)

    def test_files_no_longer_produced_are_removed(self):
        launcher_build.build(self.out, env=ENV)
        with open(os.path.join(self.out, "stale.luau"), "w") as f:
            f.write("--")
        self.assertTrue(launcher_build.build(self.out, env=ENV).changed)
        self.assertFalse(os.path.exists(os.path.join(self.out, "stale.luau")))

    def test_a_folder_it_did_not_write_is_refused(self):
        os.makedirs(self.out)
        with open(os.path.join(self.out, "notes.txt"), "w") as f:
            f.write("mine")
        with self.assertRaises(launcher_build.BuildError):
            launcher_build.build(self.out, env=ENV)
        self.assertTrue(os.path.isfile(os.path.join(self.out, "notes.txt")))

    def test_bad_ids_are_refused(self):
        with self.assertRaises(launcher_build.BuildError):
            launcher_build.build(self.out, id="Plunge Dev", env=ENV)

    def test_prompt_preview_is_the_first_paragraph_wrapped_for_the_preview(self):
        lines = launcher_build.prompt_lines(launcher_build.FALLBACK_PROMPT + "\nThe details:\n- more\n")
        self.assertEqual(lines[:3], ["You're helping me make a small", "game with Plunge: pixel games",
                                     "that run in a Tern pane."])
        self.assertEqual(lines[-1], "Keep it small enough to finish.")
        self.assertEqual(len(lines), 8)
        self.assertTrue(all(len(l) <= launcher_build.PROMPT_COLS for l in lines))

    @unittest.skipUnless(LUAU, "luau not on PATH")
    def test_settings_hold_any_text_exactly(self):
        tricky = 'Say "hi"\\n\tthen\nnew line ✓ \\ end'
        launcher_build.build(self.out, settings={"prompt": tricky, "promptLines": []}, env=ENV)
        check = os.path.join(self.out, "check.luau")
        with open(check, "w", encoding="utf-8") as f:
            f.write('print(require("./settings").prompt)\n')
        out = subprocess.run([LUAU, check], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        self.assertEqual(out.stdout.decode("utf-8"), tricky + "\n")

    def test_the_command_line_reports_json(self):
        out = subprocess.run([sys.executable, os.path.join(launcher_build.ROOT, "tools", "launcher_build.py"),
                              "--out", self.out, "--settings", '{"recordCopy": true}', "--json"],
                             stdout=subprocess.PIPE, timeout=120, env=dict(os.environ, **ENV))
        self.assertEqual(out.returncode, 0)
        self.assertIn(b'"ok": true', out.stdout)


if __name__ == "__main__":
    unittest.main()
