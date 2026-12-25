"""tools/play.py on a game folder outside the repository: `require("@plunge")` through its .luaurc, its own
modules, data generated into its gen/, and the start line naming the real folder."""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(TOOLS)
PLAY = os.path.join(TOOLS, "play.py")

MAIN = """--!strict
local plunge = require("@plunge")
local tuning = require("./tuning")

local game = plunge.game({ size = { 320, 180 }, tick = 60, seed = 1,
	actions = { left = { "ArrowLeft" }, right = { "ArrowRight" } } })
local main = game:scene("main")

function main:enter()
	self.box = self:spawn("box", { x = 160, y = 90, rect = { w = 16, h = 16, fill = "#e04040" } })
end

function main.step(self: plunge.Scene, dt: number)
	local dir: number = self.input:axis("left", "right")
	self.box.x += dir * tuning.speed * dt
end

return game
"""


def write(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


@unittest.skipIf(shutil.which("luau") is None, "needs the luau CLI")
class PlayAnywhereTest(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="plunge-play-test-"))
        self.game = os.path.join(self.tmp, "moon")
        write(self.game, "game.json", json.dumps({"id": "plunge-moon", "name": "Moon", "version": "0.1.0",
                                                  "starter": "blank"}))
        write(self.game, ".luaurc", json.dumps({"aliases": {
            "plunge": os.path.join(ROOT, "engine", "src", "plunge"),
            "plunge-test": os.path.join(ROOT, "engine", "tests", "testkit")}}))
        write(self.game, "main.luau", MAIN)
        write(self.game, "tuning.luau", 'return { speed = require("./gen/speed").pixelsPerSecond }\n')
        write(self.game, "assets/speed.json", json.dumps({"pixelsPerSecond": 120}))

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def play(self, *args):
        p = subprocess.run([sys.executable, PLAY] + list(args), cwd=self.tmp, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=120)
        self.assertEqual(p.returncode, 0, p.stderr.decode("utf-8", "replace"))
        return [json.loads(line) for line in p.stdout.decode("utf-8").splitlines()]

    def test_press_steps_and_snapshot(self):
        before = set(os.listdir(os.path.join(ROOT, "out", "play"))) \
            if os.path.isdir(os.path.join(ROOT, "out", "play")) else set()
        lines = self.play("moon", "press right; steps 30; snapshot @box.x")
        self.assertEqual(lines[0]["cmd"], "start")
        self.assertEqual(lines[0]["game"], os.path.join(self.game, "main"))
        self.assertEqual(lines[-1]["cmd"], "snapshot")
        self.assertEqual(lines[-1]["value"], 220)  # 120 px/s from gen/speed for 30 steps of 1/60 s
        self.assertTrue(os.path.isfile(os.path.join(self.game, "gen", "speed.luau")))
        self.assertEqual(set(os.listdir(os.path.join(ROOT, "out", "play"))), before)  # loader removed

    def test_record_and_replay_by_module_path(self):
        self.play("moon", "record 1; press right; steps 10; recording run.json")
        lines = self.play(os.path.join(self.game, "main.luau"), "replay run.json; verify")
        self.assertIs(lines[-1]["value"]["ok"], True)


if __name__ == "__main__":
    unittest.main()
