#!/usr/bin/env python3
"""Puts the launcher scenarios' sandbox into a named state. Run from the scenario folder (it reads fx.json):

    python3 fx/prep.py fresh       # no games at all (first run)
    python3 fx/prep.py returning   # Moon Miner (built, linked), Slime Garden (failed at main.luau:42), tiny-test
    python3 fx/prep.py many        # the returning games and four more: seven own games
    python3 fx/prep.py friends     # the returning games, and Comet Dash, a friend's shared game, installed
    python3 fx/prep.py updated     # the same, Comet Dash installed from GitHub (as Tern records it)
    python3 fx/prep.py fix-slime   # Slime Garden's main.luau fixed (its watcher rebuilds it)
    python3 fx/prep.py fix-slime-later &   # the same, once a watcher for it has started and built it

`launcher/tests/run.py` writes fx.json and the templates; scenarios call this at their start (in the headless
window's shell), so each of the harness's two runs (light, dark) starts from the same state. Every `tern` and
`plunge` call runs with the sandbox environment, never the caller's.
"""

import json
import os
import shutil
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))

# The returning user's games: (name, starter, played seconds ago).
RETURNING = [("Moon Miner", "platformer", 2 * 3600), ("Slime Garden", "topdown", 86400 + 3600),
             ("tiny-test", "tiny", 3 * 86400)]
# Four more for the "many games" state, played 4 to 7 days ago.
MORE = [("Cave Run", 4 * 86400), ("Pixel Pets", 5 * 86400), ("Star Hop", 6 * 86400), ("Box Push", 7 * 86400)]
BROKEN_LINE = 42
# A friend's game: made and shared (`plunge share`) once outside the games folder, installed by `friends`.
FRIEND = ("Comet Dash", "comet-dash")


def load_fx(path="fx.json"):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def sandbox_env(fx):
    sys.path.insert(0, os.path.join(fx["repo"], "tools"))
    import sandbox
    return sandbox.env(fx["root"], extra={"PLUNGE_GAMES_DIR": fx["gamesDir"], "PLUNGE_HOME": fx["plungeHome"],
                                          "PLUNGE_ID": fx["idBase"]})


def plunge(fx, *args, check=True):
    cmd = [fx["python"], os.path.join(fx["repo"], "bin", "plunge")] + list(args) + ["--json"]
    p = subprocess.run(cmd, env=sandbox_env(fx), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=600)
    try:
        obj = json.loads(p.stdout.decode("utf-8"))
    except ValueError:
        obj = {"ok": False, "error": {"code": "no-json", "message": p.stderr.decode("utf-8", "replace")}}
    if check and not obj.get("ok"):
        raise SystemExit("plunge %s failed: %s\n%s" % (" ".join(args), obj, p.stderr.decode("utf-8", "replace")))
    return obj


def tern(fx, *args):
    p = subprocess.run(["tern"] + list(args), env=sandbox_env(fx), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       timeout=120)
    return p.returncode, p.stdout.decode("utf-8", "replace")


def linked_ids(fx):
    code, out = tern(fx, "plugin", "list", "--json")
    if code != 0:
        return []
    return [p.get("id") for p in json.loads(out).get("plugins", [])]


def stop_watchers(fx, root=None):
    """SIGTERM every watcher a game folder records, and wait for them to go. With `root` (the final teardown
    only): first raise the CLI's stop barrier (`<plunge home>/stop-all`: no new links, watchers exit), and
    also stop every plunge process whose arguments name the sandbox root (a `play --detach` the launcher
    started may still be spawning a watcher)."""
    pids = []
    if root:
        try:
            open(os.path.join(fx["plungeHome"], "stop-all"), "a").close()
        except OSError:
            pass
        time.sleep(0.5)
    if root:
        found = subprocess.run(["pgrep", "-f", "bin/plunge .*" + os.path.realpath(root)], stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL)
        pids += [int(p) for p in found.stdout.decode().split()]
    if os.path.isdir(fx["gamesDir"]):
        for name in os.listdir(fx["gamesDir"]):
            pidfile = os.path.join(fx["gamesDir"], name, ".plunge", "watch.pid")
            try:
                with open(pidfile) as f:
                    pids.append(int(f.read().strip()))
            except (OSError, ValueError):
                continue
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.time() + 5
    for pid in pids:
        while time.time() < deadline:
            try:
                os.kill(pid, 0)
            except OSError:
                break
            time.sleep(0.05)


def keep_ids(fx):
    return {fx["idBase"]} | {"%s-%s" % (fx["idBase"], d) for d in ("dungeon", "platformer", "gallery")}


def fresh(fx):
    stop_watchers(fx)
    for pid in linked_ids(fx):
        if pid and pid.startswith(fx["idBase"] + "-") and pid not in keep_ids(fx):
            tern(fx, "plugin", "unlink", pid)
    if FRIEND[1] in linked_ids(fx):
        tern(fx, "plugin", "remove", FRIEND[1])
    shutil.rmtree(fx["gamesDir"], ignore_errors=True)
    os.makedirs(fx["gamesDir"])
    with open(os.path.join(fx["plungeHome"], "games.json"), "w") as f:
        json.dump({"games": []}, f)


def break_main(path):
    """Slime Garden's made-up mistake: a misspelled field at main.luau:42 (comment lines pad it there)."""
    with open(path, "r", encoding="utf-8") as f:
        lines = f.read().split("\n")
    at = next((i for i, l in enumerate(lines) if l.startswith("local ")), 0) + 1
    bad = ["local tuning = { speed = 60 }", "local _ = tuning.speeed"]
    pad = ["-- (launcher fixture)"] * max(0, BROKEN_LINE - 1 - at - 1)
    lines[at:at] = pad + bad
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    return at + len(pad) + 2


def make_returning(fx):
    """Makes the returning user's games once (run.py), then keeps a copy to restore from; and shares the
    friend's game from a folder of its own."""
    fresh(fx)
    for name, starter, _ago in RETURNING:
        made = plunge(fx, "new", name, "--starter", starter, "--dir", fx["gamesDir"], check=False)
        if not made.get("ok") and made["error"]["code"] == "no-starter":
            # The starter isn't in this checkout yet: make a blank game that says it is one.
            made = plunge(fx, "new", name, "--starter", "blank", "--dir", fx["gamesDir"])
            gj = os.path.join(made["game"]["dir"], "game.json")
            with open(gj) as f:
                data = json.load(f)
            data["starter"] = starter
            with open(gj, "w") as f:
                json.dump(data, f, indent=2)
        elif not made.get("ok"):
            raise SystemExit("plunge new %s failed: %s" % (name, made))
    games = os.path.join(fx["gamesDir"])
    slime = os.path.join(games, "slime-garden", "main.luau")
    shutil.copy2(slime, os.path.join(fx["templates"], "slime-fixed.luau"))
    line = break_main(slime)
    plunge(fx, "play", os.path.join(games, "moon-miner"), "--once", "--no-open")
    res = plunge(fx, "play", os.path.join(games, "slime-garden"), "--once", "--no-open", check=False)
    with open(os.path.join(games, "slime-garden", ".plunge", "state.json")) as f:
        state = json.load(f)
    if state.get("status") != "error" or (state.get("error") or {}).get("line") != line:
        raise SystemExit("slime-garden should fail at main.luau:%d, got %s (%s)" % (line, state, res))
    tpl = os.path.join(fx["templates"], "returning")
    shutil.rmtree(tpl, ignore_errors=True)
    shutil.copytree(games, tpl, symlinks=True)
    for name, _ago in MORE:
        plunge(fx, "new", name, "--starter", "blank", "--dir", games)
    tpl = os.path.join(fx["templates"], "many")
    shutil.rmtree(tpl, ignore_errors=True)
    shutil.copytree(games, tpl, symlinks=True)
    friend = os.path.join(fx["templates"], "friend")
    made = plunge(fx, "new", FRIEND[0], "--starter", "platformer", "--dir", friend)
    plunge(fx, "share", made["game"]["dir"], "--no-test", "--id", FRIEND[1])


def friend_package(fx):
    return os.path.join(fx["templates"], "friend", FRIEND[1], "play")


def friends(fx):
    returning(fx)
    code, out = tern(fx, "plugin", "install", friend_package(fx), "--force")
    if code != 0:
        raise SystemExit("installing %s failed: %s" % (FRIEND[0], out))


def updated(fx):
    """`friends`, with Comet Dash recorded as installed from GitHub (Tern's `.tern-origin.json`): what
    `plunge update` installs again when the repository moves."""
    friends(fx)
    _code, plugins = tern(fx, "plugin", "dir")
    with open(os.path.join(plugins.strip(), FRIEND[1], ".tern-origin.json"), "w") as f:
        json.dump({"url": "https://github.com/ana/games", "path": "comet-dash/play", "commit": "0" * 40}, f)


def returning(fx, template="returning", more=()):
    fresh(fx)
    shutil.rmtree(fx["gamesDir"])
    shutil.copytree(os.path.join(fx["templates"], template), fx["gamesDir"], symlinks=True)
    for d in os.listdir(fx["gamesDir"]):  # no watcher survives the copy
        try:
            os.remove(os.path.join(fx["gamesDir"], d, ".plunge", "watch.pid"))
        except OSError:
            pass
    now = int(time.time())
    played = [(n, ago) for n, _s, ago in RETURNING] + list(more)
    reg = {"games": [{"dir": os.path.join(fx["gamesDir"], "-".join(n.lower().split())), "lastPlayed": now - ago}
                     for n, ago in played]}
    with open(os.path.join(fx["plungeHome"], "games.json"), "w") as f:
        json.dump(reg, f)
    build = os.path.join(fx["gamesDir"], "moon-miner", ".plunge", "build")
    if "%s-moon-miner" % fx["idBase"] not in linked_ids(fx):
        tern(fx, "plugin", "link", build)


def fix_slime(fx):
    shutil.copy2(os.path.join(fx["templates"], "slime-fixed.luau"),
                 os.path.join(fx["gamesDir"], "slime-garden", "main.luau"))


def fix_slime_later(fx):
    """Waits (up to a minute) for the watcher the launcher starts for Slime Garden to finish a build, then fixes
    the file, as a user saving the fix in the editor beside the launcher would."""
    game = os.path.join(fx["gamesDir"], "slime-garden", ".plunge")
    deadline = time.time() + 60
    while time.time() < deadline:
        try:
            with open(os.path.join(game, "state.json")) as f:
                built = json.load(f).get("status") == "error" and os.path.isfile(os.path.join(game, "watch.pid"))
        except (OSError, ValueError):
            built = False
        if built:
            time.sleep(1.0)
            fix_slime(fx)
            return
        time.sleep(0.1)


def main(argv):
    fx = load_fx()
    {"fresh": fresh, "returning": returning, "many": lambda f: returning(f, "many", MORE), "fix-slime": fix_slime,
     "fix-slime-later": fix_slime_later, "friends": friends, "updated": updated}[argv[1]](fx)
    print("fixture: %s" % argv[1])


if __name__ == "__main__":
    main(sys.argv)
