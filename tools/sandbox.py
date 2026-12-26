#!/usr/bin/env python3
"""Run a command where Tern and Plunge see nothing of the user's real setup.

    python3 tools/sandbox.py [--root DIR] [--no-cargo] [--keep] [--check] -- COMMAND [ARGS...]
    python3 tools/sandbox.py --check-user      # is the user's `tern plugin list` unchanged since --snapshot?
    python3 tools/sandbox.py --snapshot        # record the user's `tern plugin list` (out/sandbox/user-plugins.json)

The environment is built from nothing (`env -i` style): no inherited `TERN_*` variable can route a `tern`
command to the live Tern. `HOME`, `TERN_CONFIG_DIR`, `TERN_DAEMON_SOCKET`, `PLUNGE_HOME` and
`PLUNGE_GAMES_DIR` point into the sandbox root, and `PLUNGE_AUTO_UPDATE=off` keeps the launcher's daily
`plunge update --auto` offline (a test that wants it sets it on). `PATH` is a folder of links to the tools
Plunge uses (`tern`, `luau`, `luau-analyze`, `git`, and `cargo`/`rustc` unless `--no-cargo`) plus the system
folders, so hiding cargo really hides it. The real `RUSTUP_HOME` and `CARGO_HOME` pass through so cargo works.

Without `--root` a new temporary root is made and removed afterwards (`--keep` keeps it and prints it).
`--check` compares the user's `tern plugin list` before and after and fails if it changed.

Python callers: `env(root, cargo=True)` returns the environment dict; `user_plugins()` the user's plugin ids.
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SYSTEM_PATH = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
TOOLS = ["tern", "luau", "luau-analyze", "git"]
CARGO_TOOLS = ["cargo", "rustc"]
SNAPSHOT = os.path.join(ROOT, "out", "sandbox", "user-plugins.json")
# Where the real tools live when the caller's PATH lacks them (a scrubbed parent environment).
FALLBACK_DIRS = ["/Applications/Tern.app/Contents/MacOS", "/opt/homebrew/bin", "/usr/local/bin",
                 os.path.expanduser("~/.cargo/bin")]


def find_tool(name):
    """The tool's real path. Links made by a sandbox are followed one step at a time, never to the end:
    rustup's proxies (`cargo`, `rustc`) pick the tool by the name they were started as."""
    path = shutil.which(name)
    while path and os.path.islink(path) and os.path.basename(os.path.dirname(path)) in ("bin", "bin-cargo") \
            and os.path.isfile(os.path.join(os.path.dirname(os.path.dirname(path)), "plunge", ".sandbox")):
        path = os.readlink(path)
    if path:
        return path
    for d in FALLBACK_DIRS:
        cand = os.path.join(d, name)
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


def prepare(root, cargo=True):
    """Creates the sandbox folders and the tool-link folder; returns the root (absolute)."""
    root = os.path.abspath(root)
    for sub in ("home", "config", "plunge", "games", "tmp"):
        os.makedirs(os.path.join(root, sub), exist_ok=True)
    open(os.path.join(root, "plunge", ".sandbox"), "a").close()
    bindir = os.path.join(root, "bin-cargo" if cargo else "bin")
    os.makedirs(bindir, exist_ok=True)
    for name in TOOLS + (CARGO_TOOLS if cargo else []):
        link = os.path.join(bindir, name)
        if os.path.lexists(link):
            continue
        real = find_tool(name)
        if real:
            os.symlink(real, link)
    return root


def env(root, cargo=True, extra=None):
    """The sandbox environment for `root` (prepared on the way)."""
    root = prepare(root, cargo)
    bindir = os.path.join(root, "bin-cargo" if cargo else "bin")
    e = {
        "HOME": os.path.join(root, "home"),
        "PATH": os.pathsep.join([bindir] + SYSTEM_PATH),
        "TMPDIR": os.path.join(root, "tmp"),
        "USER": os.environ.get("USER", "plunge"),
        "LOGNAME": os.environ.get("LOGNAME", os.environ.get("USER", "plunge")),
        "SHELL": "/bin/zsh",
        "LANG": "en_US.UTF-8",
        "TERN_CONFIG_DIR": os.path.join(root, "config"),
        "TERN_DAEMON_SOCKET": os.path.join(root, "d.sock"),
        "PLUNGE_HOME": os.path.join(root, "plunge"),
        "PLUNGE_GAMES_DIR": os.path.join(root, "games"),
        "PLUNGE_AUTO_UPDATE": "off",
    }
    for key in ("RUSTUP_HOME", "CARGO_HOME"):
        default = os.path.expanduser("~/.rustup" if key == "RUSTUP_HOME" else "~/.cargo")
        e[key] = os.environ.get(key, default)
    if extra:
        e.update(extra)
    return e


def user_plugins():
    """The user's real plugin ids and statuses, read with the caller's own environment."""
    tern = find_tool("tern")
    if not tern:
        return None
    out = subprocess.run([tern, "plugin", "list", "--json"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if out.returncode != 0:
        return None
    data = json.loads(out.stdout.decode("utf-8"))
    return sorted((p.get("id"), p.get("status")) for p in data.get("plugins", []))


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/sandbox.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--root", help="sandbox root (default: a new temporary folder)")
    ap.add_argument("--no-cargo", action="store_true", help="leave cargo and rustc off PATH")
    ap.add_argument("--keep", action="store_true", help="keep a temporary root and print its path")
    ap.add_argument("--check", action="store_true", help="fail if the user's plugin list changed")
    ap.add_argument("--snapshot", action="store_true", help="record the user's plugin list")
    ap.add_argument("--check-user", action="store_true", help="compare the user's plugin list to the snapshot")
    ap.add_argument("command", nargs=argparse.REMAINDER)
    args = ap.parse_args(argv)

    if args.snapshot or args.check_user:
        now = user_plugins()
        if args.snapshot:
            os.makedirs(os.path.dirname(SNAPSHOT), exist_ok=True)
            with open(SNAPSHOT, "w") as f:
                json.dump(now, f)
            print("sandbox: recorded %d user plugin(s)" % len(now or []))
            return 0
        with open(SNAPSHOT) as f:
            before = [tuple(x) for x in json.load(f)]
        if before != now:
            print("sandbox: the user's plugin list CHANGED: before %r, now %r" % (before, now))
            return 1
        print("sandbox: user's plugin list unchanged (%d plugins)" % len(now or []))
        return 0

    cmd = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not cmd:
        ap.error("give a command after --")
    temp = args.root is None
    root = tempfile.mkdtemp(prefix="plunge-sandbox-") if temp else args.root
    before = user_plugins() if args.check else None
    try:
        rc = subprocess.call(cmd, env=env(root, cargo=not args.no_cargo))
    finally:
        if temp and not args.keep:
            shutil.rmtree(root, ignore_errors=True)
        elif temp:
            print("sandbox: kept %s" % root, file=sys.stderr)
    if args.check:
        after = user_plugins()
        if before != after:
            print("sandbox: the user's plugin list CHANGED: before %r, after %r" % (before, after), file=sys.stderr)
            return rc or 1
    return rc


if __name__ == "__main__":
    sys.exit(main())
