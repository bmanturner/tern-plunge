#!/usr/bin/env python3
"""Films the trailer's takes headless, inside the sandbox, with Tern's `record` scenario command.

    python3 trailer/film.py [--take NAME]... [--keep]

Builds a sandboxed stage the way `launcher/tests/run.py` does (the launcher, the three demos, plugin folders
for `plugins load`), turns each `trailer/takes/NAME.take` into a scenario (see `preprocess`) and runs it with
`tern plugin test`. The clips, shots and layouts land in `out/trailer/takes/<take>/`; `out/trailer/takes/
marks.json` holds each clip's expected length and its sound marks (milliseconds from the clip's start).

Fails if the user's own `tern plugin list` changed during the run. The user's Tern is never touched.
"""

import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(REPO, "tools"))
sys.path.insert(0, os.path.join(REPO, "launcher", "tests", "fixtures"))
sys.path.insert(0, os.path.join(REPO, "launcher", "tests"))

import fx as takefx  # noqa: E402
import launcher_build  # noqa: E402
import prep  # noqa: E402
import sandbox  # noqa: E402
from run import link_dir, must, run  # noqa: E402

ID_BASE = "plunge"
ROOT = "/tmp/plunge-trailer"
OUT = os.path.join(REPO, "out", "trailer", "takes")
TAKES = ["open", "dungeon", "platformer", "gallery", "make", "edit", "agent", "test"]
FRESH = {"open", "dungeon", "platformer", "gallery", "make"}
DEMOS = ["dungeon", "platformer", "gallery"]

# Windows (CSS px, 16:9): the shell alone (the test take); the edit take's (shell | game | code, where game
# and code share the right half, which is 16:9: the game fits at @2); and the game and launcher takes' (the
# block, alone or beside the shell, fits at @3: 960×540, 1920×1080 device pixels). A few px of margin each.
SHELL_SIZE = (1296, 729)
EDIT_SIZE = (2624, 738)
GAME_SIZE = (1936, 1089)
# Extra script time each input command adds, measured with a probe take (0: none), and what some commands
# take on their own (measured: ten typed characters film 133 ms longer than their waits; `file select` and
# `file save` each take 350 ms).
SETTLE_MS = 0
COMMAND_MS = {"type ": 13, "file select ": 350, "file save": 350}

INPUTS = ("key ", "keydown ", "keyup ", "type ", "click ")
NOT_FILMED = ("run ", "ready", "expect ", "expect-node ", "plugins ", "file wait")


def sizes():
    w, h = EDIT_SIZE
    return {"SIZE1": "%d %d 2" % SHELL_SIZE, "SIZEE": "%d %d 2" % EDIT_SIZE, "SIZEG": "%d %d 2" % GAME_SIZE,
            "SHELL": "%d %d" % (w // 4, h // 2), "GAME": "%d %d" % (w * 5 // 8, h // 2),
            "CODE": "%d %d" % (w * 7 // 8, h // 2)}


def preprocess(name, text, subst):
    """A .take's text → (scenario text, {clip: {"expected_ms", "marks"}}).

    Plain lines pass through with `{KEY}` replaced from `subst`. `@type "TEXT" MS` types one character, then
    waits MS, per character. `@mark NAME` emits nothing and records the script time since `record start`.
    Inside a recording only inputs and waits are allowed (filmed commands that wait on the world would make
    the clip's length unknown), unless the take's first line is `# realtime`."""
    realtime = text.startswith("# realtime")
    out, clips = [], {}
    clip, t, inputs = None, 0, 0

    def emit(line):
        nonlocal t, inputs
        if clip is not None and not realtime:
            if line.startswith("wait "):
                t += int(line.split()[1])
            elif line.startswith(NOT_FILMED):
                raise SystemExit("film: %s: `%s` inside recording %s" % (name, line, clip))
            else:
                inputs += line.startswith(INPUTS)
                t += sum(ms for cmd, ms in COMMAND_MS.items() if line.startswith(cmd))
        out.append(line)

    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        for k, v in subst.items():
            line = line.replace("{%s}" % k, str(v))
        if line.startswith("@type "):
            m = re.match(r'@type "(.*)" (\d+)$', line)
            if not m:
                raise SystemExit("film: %s:%d: bad @type" % (name, n))
            for ch in m.group(1):
                emit('type "%s"' % ch)
                emit("wait %s" % m.group(2))
        elif line.startswith("@mark "):
            if clip is None:
                raise SystemExit("film: %s:%d: @mark outside a recording" % (name, n))
            clips[clip]["marks"].append([line.split()[1], t + SETTLE_MS * inputs])
        elif line.startswith("record start "):
            clip, t, inputs = line.split()[2], 0, 0
            clips[clip] = {"expected_ms": None, "marks": []}
            out.append(line)
        elif line == "record stop":
            if not realtime:
                clips[clip]["expected_ms"] = t + SETTLE_MS * inputs
            clip = None
            out.append(line)
        else:
            emit(line)
    if clip is not None:
        raise SystemExit("film: %s: recording %s never stopped" % (name, clip))
    return "\n".join(out) + "\n", clips


def duration_ms(path):
    p = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                       stdout=subprocess.PIPE, check=True)
    return round(float(p.stdout.decode().strip()) * 1000)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="trailer/film.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--take", action="append", choices=TAKES, help="film only these takes")
    ap.add_argument("--keep", action="store_true", help="keep the sandbox root")
    args = ap.parse_args(argv)
    takes = [t for t in TAKES if t in (args.take or TAKES)]

    before = sandbox.user_plugins()
    shutil.rmtree(ROOT, ignore_errors=True)
    os.makedirs(ROOT)
    root = os.path.realpath(ROOT)
    stage = os.path.join(root, "stage")
    os.makedirs(stage)
    home = os.path.join(root, "home")
    fx = {"repo": REPO, "root": root, "python": sys.executable, "idBase": ID_BASE,
          "gamesDir": os.path.join(home, "Plunge"), "plungeHome": os.path.join(root, "plunge"),
          "templates": os.path.join(root, "templates")}
    os.makedirs(fx["templates"])
    env = prep.sandbox_env(fx)
    os.makedirs(fx["gamesDir"], exist_ok=True)
    # The pane's shell runs `plunge`; `record` needs ffmpeg; a short prompt keeps the shell tidy on camera.
    bindir = env["PATH"].split(os.pathsep)[0]
    os.symlink(os.path.join(REPO, "bin", "plunge"), os.path.join(bindir, "plunge"))
    for tool in ("ffmpeg", "ffprobe"):
        os.symlink(shutil.which(tool), os.path.join(bindir, tool))
    with open(os.path.join(home, ".zshrc"), "w") as f:
        f.write("PROMPT='%F{magenta}%~%f $ '\n")
    with open(os.path.join(stage, "fx.json"), "w") as f:
        json.dump(fx, f, indent=2)
    os.symlink(os.path.join(REPO, "launcher", "tests", "fixtures"), os.path.join(stage, "fx"))
    out_dir = os.path.join(root, "out")
    marks = {}
    rc = 1
    try:
        settings = {"python": sys.executable, "home": home, "plungeHome": fx["plungeHome"],
                    "gamesDir": fx["gamesDir"], "idBase": ID_BASE, "recordCopy": True, "debugLog": None}
        pkg = os.path.join(stage, "pkg")
        launcher_build.build(pkg, ID_BASE, settings)
        must(["tern", "plugin", "link", pkg], env)
        links = {"launcher": pkg}
        for demo in DEMOS:
            print("film: %s demo…" % demo, flush=True)
            res = prep.plunge(fx, "play", "--demo", demo, "--once", "--no-open")
            build = os.path.join(fx["plungeHome"], "builds", "%s-%s" % (ID_BASE, demo))
            if not os.path.isfile(os.path.join(build, "plugin.toml")):
                raise SystemExit("film: the %s demo build is missing: %s" % (demo, res))
            links[demo] = build
        link_dir(os.path.join(stage, "plug-demo"), links)
        link_dir(os.path.join(stage, "plug-edit"), {"launcher": pkg, "moon-miner": os.path.join(
            fx["gamesDir"], "moon-miner", ".plunge", "build")})

        # The pane's shell gets the harness's own HOME and the login PATH: SHENV gives it the sandbox's
        # `plunge` (and its folders) for the takes that type plunge commands.
        shenv = "export PATH=%s:$PATH PLUNGE_HOME=%s PLUNGE_GAMES_DIR=%s PLUNGE_ID=%s" % (
            bindir, fx["plungeHome"], fx["gamesDir"], ID_BASE)
        subst = dict(sizes(), STAGE=stage, GAMES=fx["gamesDir"], REPO=REPO, SHENV=shenv)
        for take in takes:
            # Each take's first `run` puts the sandbox in its state again (fx/prep.py fresh or trailer/fx.py
            # moon-miner) for the harness's second (dark) run; this does it for the plugin folders and offsets.
            if take in FRESH:
                prep.fresh(fx)
            else:
                game = takefx.moon_miner(fx)
                subst["JUMP_A"], subst["JUMP_B"] = takefx.jump_offsets(os.path.join(game, "main.luau"))
            with open(os.path.join(HERE, "takes", take + ".take"), encoding="utf-8") as f:
                text, clips = preprocess(take, f.read(), subst)
            scen = os.path.join(stage, take + ".txt")
            with open(scen, "w") as f:
                f.write(text)
            print("film: %s…" % take, flush=True)
            shutil.rmtree(os.path.join(out_dir, take), ignore_errors=True)
            code, out = run(["tern", "plugin", "test", pkg, scen, "--out", out_dir], env, cwd=stage, timeout=1800)
            if code != 0:
                print(out)
                raise SystemExit("film: take %s failed" % take)
            dst = os.path.join(OUT, take)
            shutil.rmtree(dst, ignore_errors=True)
            os.makedirs(dst)
            for pat in ("*.mp4", "*.png", "*.layout.json"):
                for src in glob.glob(os.path.join(out_dir, take, pat)):
                    shutil.copy2(src, dst)
            for clip, info in clips.items():
                path = os.path.join(dst, clip + ".mp4")
                if not os.path.isfile(path):
                    raise SystemExit("film: take %s made no %s.mp4 (%s)" % (take, clip, os.listdir(dst)))
                got = duration_ms(path)
                print("film: %s/%s %d ms (expected %s)" % (take, clip, got, info["expected_ms"]), flush=True)
                marks["%s/%s" % (take, clip)] = dict(info, duration_ms=got)
        rc = 0
    finally:
        prep.stop_watchers(fx, root)
        if marks:
            os.makedirs(OUT, exist_ok=True)
            path = os.path.join(OUT, "marks.json")
            old = {}
            if os.path.isfile(path):
                with open(path) as f:
                    old = json.load(f)
            old.update(marks)
            with open(path, "w") as f:
                json.dump(old, f, indent=2, sort_keys=True)
        after = sandbox.user_plugins()
        if before != after:
            print("run: the user's plugin list CHANGED: before %r, after %r" % (before, after))
            rc = 1
        else:
            print("run: user's plugin list unchanged (%d plugins)" % len(after or []))
        if args.keep:
            print("film: kept %s" % root)
        else:
            shutil.rmtree(root, ignore_errors=True)
    return rc


if __name__ == "__main__":
    sys.exit(main())
