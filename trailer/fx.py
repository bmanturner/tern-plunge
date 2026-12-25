#!/usr/bin/env python3
"""Helpers the trailer's takes run in the filmed window's shell (each take runs twice, light and dark, so a
take that changes the sandbox puts it back in its state first).

    python3 trailer/fx.py wait-built DIR   # wait (at most 40 s) until DIR's watcher has built its latest save
    python3 trailer/fx.py moon-miner       # from the stage folder (reads fx.json): Moon Miner made, JUMP = 330,
                                           # built, no watcher, listed as played two hours ago
"""

import json
import os
import re
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(REPO, "launcher", "tests", "fixtures"))

import prep  # noqa: E402

JUMP_LINE = re.compile(r"^local JUMP = (\d+)", re.M)


def jump_offsets(main_luau):
    """Byte offsets of the take-off speed's digits on the `local JUMP = 330` line."""
    with open(main_luau, "rb") as f:
        m = re.search(rb"^local JUMP = (330)\b", f.read(), re.M)
    if not m:
        raise SystemExit("fx: %s has no `local JUMP = 330` line" % main_luau)
    return m.start(1), m.end(1)


def moon_miner(fx):
    prep.stop_watchers(fx)
    game = os.path.join(fx["gamesDir"], "moon-miner")
    if not os.path.isdir(game):
        prep.plunge(fx, "new", "Moon Miner", "--starter", "platformer", "--dir", fx["gamesDir"])
    main_luau = os.path.join(game, "main.luau")
    with open(main_luau, encoding="utf-8") as f:
        text = f.read()
    if not JUMP_LINE.search(text):
        raise SystemExit("fx: %s has no `local JUMP = …` line" % main_luau)
    text = JUMP_LINE.sub("local JUMP = 330", text, count=1)
    with open(main_luau, "w", encoding="utf-8") as f:
        f.write(text)
    prep.plunge(fx, "play", game, "--once", "--no-open")
    with open(os.path.join(fx["plungeHome"], "games.json"), "w") as f:
        json.dump({"games": [{"dir": game, "lastPlayed": int(time.time()) - 7200}]}, f)
    return game


def newest_mtime(path):
    newest = 0.0
    for base, _dirs, files in os.walk(path):
        for name in files:
            newest = max(newest, os.path.getmtime(os.path.join(base, name)))
    return newest


def wait_built(game, timeout=40.0):
    state_path = os.path.join(game, ".plunge", "state.json")
    build = os.path.join(game, ".plunge", "build")
    saved = os.path.getmtime(os.path.join(game, "main.luau"))
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with open(state_path, encoding="utf-8") as f:
                status = json.load(f).get("status")
        except (OSError, ValueError):
            status = None
        if status == "ok" and newest_mtime(build) >= saved:
            return 0
        time.sleep(0.2)
    print("fx: %s was not rebuilt within %d s (status %s)" % (game, timeout, status), file=sys.stderr)
    return 1


def main(argv):
    if len(argv) == 3 and argv[1] == "wait-built":
        return wait_built(os.path.expanduser(argv[2]))
    if len(argv) == 2 and argv[1] == "moon-miner":
        moon_miner(prep.load_fx())
        print("fixture: moon-miner")
        return 0
    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
