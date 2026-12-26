#!/usr/bin/env python3
"""Runs the launcher's headless scenarios inside the sandbox and crops their shots.

    python3 launcher/tests/run.py [--keep] [--shots DIR] [--only main|broken|failcopy|decline|updated] [SCENARIO.txt ...]

Everything that touches Tern or Plunge runs with `tools/sandbox.py`'s environment (no inherited `TERN_*`,
HOME and Tern's config in a temporary root): the launcher under test runs the real `bin/plunge`, which links.
Steps:

1. Builds the launcher into `<root>/stage/pkg` with test settings (games folder `~/Plunge` of the sandbox
   home, `recordCopy`), links it in the sandbox (so detached watchers see their launcher linked), builds and
   links the dungeon demo, and makes the returning user's games once (`fixtures/prep.py`).
2. Writes `<root>/stage/fx.json` and plugin folders for `plugins load` (`plug-demo`: the launcher and the
   dungeon demo; `plug-own`: plus Moon Miner; `plug-new`: plus the game the New flow makes; `plug-friend`:
   plus the friend's shared game).
3. Runs `tern plugin test` with the stage as working folder over `launcher/tests/*.txt` (each scenario puts
   the sandbox in its state with `fx/prep.py`), and each variant folder against its own build:
   `broken/*.txt` (the `plunge` path is missing), `failcopy/*.txt` (the window reports the copy failed),
   `decline/*.txt` (the window declines its first request as another window would), `updated/*.txt` (the
   launcher's `plunge` is `fixtures/updated_plunge.py`, whose `update` says Plunge and a friend's game were just
   updated).
4. Crops the launcher pane out of every light-theme shot into `out/launcher/shots/` (half size when wider
   than 2000 px, as the mock's shots.sh), with macOS `sips`.

Fails if the user's own `tern plugin list` changed during the run.
"""

import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(REPO, "tools"))
sys.path.insert(0, os.path.join(HERE, "fixtures"))

import launcher_build  # noqa: E402
import prep  # noqa: E402
import sandbox  # noqa: E402

ID_BASE = "plunge"
NEW_GAME = "rock-hop"  # the game 14-flow-new makes


def run(cmd, env, cwd=None, timeout=900):
    p = subprocess.run(cmd, env=env, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    return p.returncode, p.stdout.decode("utf-8", "replace")


def must(cmd, env, cwd=None):
    code, out = run(cmd, env, cwd)
    if code != 0:
        raise SystemExit("failed: %s\n%s" % (" ".join(cmd), out))
    return out


def link_dir(dirpath, links):
    os.makedirs(dirpath, exist_ok=True)
    for name, target in links.items():
        os.symlink(target, os.path.join(dirpath, name))


def missing_shots(out_dir, scenarios):
    """(scenario, shot) for each `shot NAME` line whose light or dark PNG the run didn't write: the scenario
    stopped before it (a failed expect or a timeout; Tern's log above says which line)."""
    missing = []
    for scen in scenarios:
        name = os.path.basename(scen)[:-4]
        with open(scen, encoding="utf-8") as f:
            shots = [l.split()[1] for l in f if l.startswith("shot ")]
        for shot in shots:
            for s in (shot, shot + "-dark"):
                if not os.path.isfile(os.path.join(out_dir, name, s + ".png")):
                    missing.append((scen, s))
    return missing


def crop(out_dir, shots_dir, scenarios):
    """Every light-theme shot of each scenario, cropped to the launcher pane (`.lc-root`)."""
    os.makedirs(shots_dir, exist_ok=True)
    made = []
    for scen in scenarios:
        name = os.path.basename(scen)[:-4]
        for layout_path in sorted(glob.glob(os.path.join(out_dir, name, "*.layout.json"))):
            shot = os.path.basename(layout_path)[:-len(".layout.json")]
            if shot.endswith("-dark"):
                continue
            with open(layout_path) as f:
                layout = json.load(f)
            k = layout["viewport"]["deviceScaleFactor"]
            rects = [e["rect"] for e in layout["elements"] if e["path"].endswith("div.lc-root") and e.get("visible")]
            src = os.path.join(out_dir, name, shot + ".png")
            dst = os.path.join(shots_dir, "%s%s.png" % (name, "" if shot == name[3:] else "-" + shot))
            if not rects or 13 <= int(name[:2]) <= 18:
                # Flows (13-18) and shots where a game took the launcher's pane: the whole window, half size.
                k2 = layout["viewport"]
                subprocess.run(["sips", "-z", str(int(k2["height"] * k / 2)), str(int(k2["width"] * k / 2)), src,
                                "--out", dst], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
                made.append(dst)
                continue
            x, y, w, h = [round(v * k) for v in rects[0]]
            subprocess.run(["sips", "--cropToHeightWidth", str(h), str(w), "--cropOffset", str(y), str(x), src,
                            "--out", dst], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
            if w > 2000:
                subprocess.run(["sips", "-z", str(h // 2), str(w // 2), dst], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, check=True)
            made.append(dst)
    return made


def main(argv=None):
    ap = argparse.ArgumentParser(prog="launcher/tests/run.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--keep", action="store_true", help="keep the sandbox root and print it")
    ap.add_argument("--shots", default=os.path.join(REPO, "out", "launcher", "shots"))
    ap.add_argument("--only", choices=["main", "broken", "failcopy", "decline", "updated"])
    ap.add_argument("scenarios", nargs="*")
    args = ap.parse_args(argv)

    before = sandbox.user_plugins()
    root = os.path.realpath(tempfile.mkdtemp(prefix="plt-", dir="/tmp"))
    stage = os.path.join(root, "stage")
    os.makedirs(stage)
    home = os.path.join(root, "home")
    fx = {"repo": REPO, "root": root, "python": sys.executable, "idBase": ID_BASE,
          "gamesDir": os.path.join(home, "Plunge"), "plungeHome": os.path.join(root, "plunge"),
          "templates": os.path.join(root, "templates")}
    os.makedirs(fx["templates"])
    env = prep.sandbox_env(fx)
    os.makedirs(fx["gamesDir"], exist_ok=True)
    with open(os.path.join(stage, "fx.json"), "w") as f:
        json.dump(fx, f, indent=2)
    os.symlink(os.path.join(HERE, "fixtures"), os.path.join(stage, "fx"))
    rc = 1
    try:
        settings = {"python": sys.executable, "home": home, "plungeHome": fx["plungeHome"],
                    "gamesDir": fx["gamesDir"], "idBase": ID_BASE, "recordCopy": True,
                    "debugLog": os.path.join(root, "debug") if args.keep else None}
        pkg = os.path.join(stage, "pkg")
        launcher_build.build(pkg, ID_BASE, settings)
        variants = {"broken": {"plunge": os.path.join(root, "no", "plunge")}, "failcopy": {"failCopy": True},
                    "decline": {"declineFirst": True},
                    "updated": {"plunge": os.path.join(HERE, "fixtures", "updated_plunge.py")}}
        for name, extra in variants.items():
            launcher_build.build(os.path.join(stage, "pkg-" + name), ID_BASE, dict(settings, **extra))
        must(["tern", "plugin", "link", pkg], env)
        print("run: dungeon demo…", flush=True)
        demo = prep.plunge(fx, "play", "--demo", "dungeon", "--once", "--no-open")
        demo_build = os.path.join(fx["plungeHome"], "builds", "%s-dungeon" % ID_BASE)
        if not os.path.isfile(os.path.join(demo_build, "plugin.toml")):
            raise SystemExit("the dungeon demo build is missing: %s" % demo)
        print("run: returning user's games…", flush=True)
        prep.make_returning(fx)
        prep.fresh(fx)
        games = fx["gamesDir"]
        link_dir(os.path.join(stage, "plug-demo"), {"launcher": pkg, "dungeon": demo_build})
        link_dir(os.path.join(stage, "plug-own"), {"launcher": pkg, "dungeon": demo_build,
                                                   "moon-miner": os.path.join(games, "moon-miner", ".plunge", "build")})
        link_dir(os.path.join(stage, "plug-new"), {"launcher": pkg, "dungeon": demo_build,
                                                   NEW_GAME: os.path.join(games, NEW_GAME, ".plunge", "build")})
        link_dir(os.path.join(stage, "plug-friend"), {"launcher": pkg, "dungeon": demo_build,
                                                      prep.FRIEND[1]: prep.friend_package(fx)})

        out_dir = os.path.join(root, "out")
        groups = []
        def variant(path):
            parent = os.path.basename(os.path.dirname(os.path.abspath(path)))
            return parent if parent in variants else "main"
        chosen = [os.path.abspath(s) for s in args.scenarios] or (
            sorted(glob.glob(os.path.join(HERE, "*.txt")))
            + sorted(f for v in variants for f in glob.glob(os.path.join(HERE, v, "*.txt"))))
        for name in ["main"] + list(variants):
            scens = [s for s in chosen if variant(s) == name]
            if scens and args.only in (None, name):
                groups.append((pkg if name == "main" else os.path.join(stage, "pkg-" + name), scens))
        failed = False
        for package, scens in groups:
            print("run: tern plugin test %s (%d scenarios)…" % (os.path.basename(package), len(scens)), flush=True)
            code, out = run(["tern", "plugin", "test", package] + scens + ["--out", out_dir], env, cwd=stage,
                            timeout=3600)
            print(out)
            failed = failed or code != 0
            for dst in crop(out_dir, args.shots, scens):
                print("shot:", dst)
            for scen, shot in missing_shots(out_dir, scens):
                print("run: MISSING shot %s in %s" % (shot, os.path.basename(scen)))
                failed = True
        rc = 1 if failed else 0
    finally:
        prep.stop_watchers(fx, root)
        after = sandbox.user_plugins()
        if before != after:
            print("run: the user's plugin list CHANGED: before %r, after %r" % (before, after))
            rc = 1
        else:
            print("run: user's plugin list unchanged (%d plugins)" % len(after or []))
        if args.keep:
            print("run: kept %s" % root)
        else:
            shutil.rmtree(root, ignore_errors=True)
    return rc


if __name__ == "__main__":
    sys.exit(main())
