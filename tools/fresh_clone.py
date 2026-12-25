#!/usr/bin/env python3
"""A fresh copy of the repo works for a newcomer, with and without cargo (brief criterion 2), end to end.

    python3 tools/fresh_clone.py [--worktree] [--cargo | --no-cargo] [--keep]

1. Copies the repo into a temporary folder, once per run: `git clone --no-hardlinks` at the HEAD commit
   (uncommitted work is not in it), or with `--worktree` the working tree's files (`git ls-files -co
   --exclude-standard`: tracked and untracked, not ignored), so it can run before a commit.
2. In a sandbox per run (tools/sandbox.py), with the copy's own `bin/plunge` started as a newcomer starts
   it (its `python3` shebang on the sandbox PATH): `doctor`; `setup`; `new` with each starter; `test` on
   each (green); `play` one `--detach` (status ok in `plunge list`, linked in the sandbox's `tern plugin
   list`); an edit to its main.luau while it plays (rebuilt: state.json `builtAt` advances, a play.log line);
   `stop` (unlinked, watcher gone).
   - `--no-cargo` run: cargo is hidden, so no helper is built; the games still build and test green.
   - `--cargo` run: setup builds the copy's helper (the copy has no helper/target: the first cargo build can
     take minutes; cargo's crate cache in CARGO_HOME is shared).
   Without either flag both runs happen, no-cargo first.
3. Prints a step table, writes out/fresh-clone/report.json and exits 1 if a step failed or the user's own
   `tern plugin list` changed. `--keep` keeps the temporary folder and prints it.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import sandbox  # noqa: E402

ROOT = sandbox.ROOT
REPORT = os.path.join(ROOT, "out", "fresh-clone", "report.json")
HELPER_BIN = os.path.join("helper", "target", "release", "plunge-helper")
PLAY_TIMEOUT = 180  # seconds for the detached watcher's first build
EDIT_TIMEOUT = 60   # seconds for the rebuild after the edit


def git(*args):
    return subprocess.run(["git", "-C", ROOT] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          check=True).stdout.decode("utf-8")


def copy_repo(dest, worktree):
    """Makes the copy at `dest`; returns a one-line description."""
    if worktree:
        names = sorted(set(n for n in git("ls-files", "-co", "--exclude-standard", "-z").split("\0") if n))
        copied = 0
        for rel in names:
            src = os.path.join(ROOT, rel)
            dst = os.path.join(dest, rel)
            if not os.path.lexists(src):  # tracked, deleted in the working tree
                continue
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.islink(src):
                os.symlink(os.readlink(src), dst)
            else:
                shutil.copy2(src, dst)
            copied += 1
        return "working tree, %d file(s)" % copied
    sha = git("rev-parse", "HEAD").strip()
    subprocess.run(["git", "clone", "--quiet", "--no-hardlinks", ROOT, dest], check=True,
                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    subprocess.run(["git", "-C", dest, "checkout", "--quiet", "--detach", sha], check=True,
                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    dirty = len([l for l in git("status", "--porcelain").splitlines() if l.strip()])
    return "git clone at %s%s" % (sha[:9], " (%d uncommitted change(s) not in it)" % dirty if dirty else "")


def starter_names(repo):
    sdir = os.path.join(repo, "starters")
    return sorted(d for d in os.listdir(sdir) if os.path.isfile(os.path.join(sdir, d, "game.json")))


def read_json(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


class Run(object):
    """One sandboxed run: its copy, its sandbox environment and its steps."""

    def __init__(self, label, work, cargo):
        self.label = label
        self.cargo = cargo
        self.repo = os.path.join(work, "repo")
        self.root = os.path.join(work, "sb")
        self.steps = []
        self.env = None

    def step(self, name, ok, t0, detail, output=""):
        rec = {"run": self.label, "step": name, "ok": bool(ok), "seconds": round(time.time() - t0, 2),
               "detail": detail}
        if output and not ok:
            rec["output"] = output
        self.steps.append(rec)
        print("%-4s %-8s %-18s %7.2fs  %s" % ("PASS" if ok else "FAIL", self.label, name, rec["seconds"], detail),
              flush=True)
        if output and not ok:
            print("\n".join("    " + l for l in output.rstrip("\n").splitlines()[-60:]), flush=True)
        return bool(ok)

    def plunge(self, *args, timeout=600):
        """(exit code, JSON object or {}, stderr) of `bin/plunge ARGS --json`, run as a newcomer would."""
        cmd = [os.path.join(self.repo, "bin", "plunge")] + list(args) + ["--json"]
        try:
            p = subprocess.run(cmd, cwd=self.repo, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               timeout=timeout)
        except subprocess.TimeoutExpired:
            return 124, {}, "timed out after %ds" % timeout
        try:
            obj = json.loads(p.stdout.decode("utf-8", "replace"))
        except ValueError:
            obj = {}
        return p.returncode, obj if isinstance(obj, dict) else {}, p.stderr.decode("utf-8", "replace")

    def tern_ids(self):
        """Plugin ids linked in the sandbox's Tern."""
        p = subprocess.run(["tern", "plugin", "list", "--json"], env=self.env, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE)
        if p.returncode != 0:
            return set()
        return set(x.get("id") for x in json.loads(p.stdout.decode("utf-8")).get("plugins", []))

    def listed(self, gdir):
        _, obj, _ = self.plunge("list", timeout=60)
        return next((g for g in obj.get("games", []) if g.get("dir") == gdir), None)

    def go(self, worktree):
        t0 = time.time()
        try:
            detail = copy_repo(self.repo, worktree)
        except (OSError, subprocess.CalledProcessError) as e:
            return self.step("copy", False, t0, "copy failed", str(e))
        self.step("copy", True, t0, detail)
        self.env = sandbox.env(self.root, cargo=self.cargo)
        try:
            return self.flow()
        finally:
            self.plunge("stop", "--all", timeout=60)

    def flow(self):
        # doctor: required checks pass; cargo found exactly when it is on PATH
        t0 = time.time()
        code, obj, err = self.plunge("doctor", timeout=120)
        checks = {c.get("name"): c for c in obj.get("checks", [])}
        cargo_ok = (checks.get("cargo") or {}).get("ok")
        misses = ["%s (%s)" % (n, c.get("detail")) for n, c in checks.items() if not c.get("ok")]
        ok = code == 0 and obj.get("ok") and bool(cargo_ok) == self.cargo
        self.step("doctor", ok, t0, "%d check(s); not ok: %s" % (len(checks), ", ".join(misses) or "none"),
                  json.dumps(obj, indent=1) + "\n" + err)

        # setup: links the launcher and the demos; the helper is built only with cargo
        t0 = time.time()
        code, obj, err = self.plunge("setup", timeout=2400)
        if not self.step("setup", code == 0 and obj.get("ok"), t0, "linked " + ", ".join(obj.get("linked", [])),
                         json.dumps(obj, indent=1) + "\n" + err):
            return False
        t0 = time.time()
        built = os.path.isfile(os.path.join(self.repo, HELPER_BIN))
        self.step("helper", built == self.cargo, t0,
                  ("built: " if built else "not built: ") + HELPER_BIN + ("" if self.cargo else " (games run silently)"))

        # new + test with each starter
        games_dir = os.path.join(self.root, "games")
        made = []
        for name in starter_names(self.repo):
            t0 = time.time()
            code, obj, err = self.plunge("new", "fc-" + name, "--starter", name, "--dir", games_dir, timeout=120)
            game = obj.get("game") or {}
            if not self.step("new " + name, code == 0 and obj.get("ok"), t0, game.get("dir", "-"),
                             json.dumps(obj) + "\n" + err):
                continue
            t0 = time.time()
            code, obj, err = self.plunge("test", game["dir"], timeout=900)
            steps = obj.get("steps", [])
            bad = ["%s: %s" % (s.get("name"), s.get("detail")) for s in steps if not s.get("ok")]
            if self.step("test " + name, code == 0 and obj.get("ok"), t0,
                         "%d step(s) green, %d shot(s)" % (len(steps) - len(bad), len(obj.get("shots", []))),
                         "\n".join(bad + [json.dumps(obj.get("error")), err])):
                made.append(game)
        if not made:
            return False

        # play one detached: built, status ok, linked in the sandbox's Tern
        game = made[0]
        gdir, gid = game["dir"], game["id"]
        t0 = time.time()
        code, obj, err = self.plunge("play", gdir, "--detach", "--no-open", timeout=120)
        pid = (obj.get("watcher") or {}).get("pid")
        if not (code == 0 and obj.get("ok") and pid):
            return self.step("play", False, t0, "plunge play --detach failed", json.dumps(obj) + "\n" + err)
        entry = None
        while time.time() - t0 < PLAY_TIMEOUT:
            entry = self.listed(gdir)
            if entry and entry.get("status") in ("ok", "error"):
                break
            time.sleep(0.5)
        linked = gid in self.tern_ids()
        log = os.path.join(gdir, ".plunge", "play.log")
        if not self.step("play " + os.path.basename(gdir), entry and entry.get("status") == "ok" and linked, t0,
                         "watcher %s, status %s, %s" % (pid, (entry or {}).get("status"),
                                                       "linked" if linked else "NOT linked"),
                         json.dumps(entry) + "\n" + (open(log).read() if os.path.isfile(log) else "")):
            return False

        # an edit while it plays: rebuilt
        t0 = time.time()
        state_path = os.path.join(gdir, ".plunge", "state.json")
        before = (read_json(state_path) or {}).get("builtAt")
        log_size = os.path.getsize(log) if os.path.isfile(log) else 0
        time.sleep(1.1)  # past the build's own second, so builtAt can only advance by a rebuild
        main_luau = os.path.join(gdir, "main.luau")
        with open(main_luau, "r", encoding="utf-8") as f:
            src = f.read()
        # Change what the game shows (the first HUD text), so the package changes and Tern would reload;
        # a starter without one gets a comment (a rebuild, package unchanged).
        edited, n = re.subn(r'(hud:text\("[^"]*",\s*"[^"]*)"', r'\1 (edited)"', src, count=1)
        how = "HUD text" if n else "comment"
        with open(main_luau, "w", encoding="utf-8") as f:
            f.write(edited if n else src + "\n-- edited by tools/fresh_clone.py while plunge play runs\n")
        state = None
        while time.time() - t0 < EDIT_TIMEOUT:
            state = read_json(state_path) or {}
            if state.get("builtAt") != before and state.get("status") in ("ok", "error"):
                break
            time.sleep(0.25)
        with open(log, "r", encoding="utf-8") as f:
            f.seek(log_size)
            new_lines = [l for l in f.read().splitlines() if l.strip()]
        rebuilt = bool(state) and state.get("builtAt") != before and state.get("status") == "ok"
        self.step("edit main.luau", rebuilt and new_lines, t0,
                  "%s; builtAt %s -> %s; play.log: %s" % (how, before, (state or {}).get("builtAt"),
                                                          new_lines[-1].strip() if new_lines else "nothing new"),
                  json.dumps(state) + "\n" + "\n".join(new_lines))

        # stop: unlinked, watcher gone
        t0 = time.time()
        code, obj, err = self.plunge("stop", gdir, timeout=60)
        while pid_alive(pid) and time.time() - t0 < 15:
            time.sleep(0.25)
        linked = gid in self.tern_ids()
        alive = pid_alive(pid)
        return self.step("stop", code == 0 and gid in obj.get("stopped", []) and not linked and not alive, t0,
                         "stopped %s; %s, watcher %s" % (", ".join(obj.get("stopped", [])) or "nothing",
                                                         "still linked" if linked else "unlinked",
                                                         "still running" if alive else "gone"),
                         json.dumps(obj) + "\n" + err)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/fresh_clone.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--worktree", action="store_true", help="copy the working tree instead of cloning HEAD")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--cargo", action="store_true", help="only the run with cargo")
    mode.add_argument("--no-cargo", action="store_true", help="only the run with cargo hidden")
    ap.add_argument("--keep", action="store_true", help="keep the temporary folder and print it")
    args = ap.parse_args(argv)

    cargos = [True] if args.cargo else [False] if args.no_cargo else [False, True]
    before = sandbox.user_plugins()
    base = os.path.realpath(tempfile.mkdtemp(prefix="plunge-fresh-", dir="/tmp"))  # short: Tern's socket path
    t0 = time.time()
    runs = []
    try:
        for cargo in cargos:
            label = "cargo" if cargo else "no-cargo"
            run = Run(label, os.path.join(base, label), cargo)
            runs.append(run)
            run.go(args.worktree)
    finally:
        if args.keep:
            print("fresh_clone: kept %s" % base)
        else:
            shutil.rmtree(base, ignore_errors=True)
    after = sandbox.user_plugins()
    unchanged = before == after

    steps = [s for r in runs for s in r.steps]
    ok = unchanged and bool(steps) and all(s["ok"] for s in steps)
    print()
    print("%-8s %-18s %-4s %8s  %s" % ("run", "step", "", "time", "detail"))
    for s in steps:
        print("%-8s %-18s %-4s %7.2fs  %s" % (s["run"], s["step"], "PASS" if s["ok"] else "FAIL", s["seconds"],
                                             s["detail"]))
    print("user's tern plugin list: %s" % ("unchanged (%d plugins)" % len(after or []) if unchanged else
                                           "CHANGED: before %r, after %r" % (before, after)))
    print("%s in %.1fs" % ("ALL PASSED" if ok else "FAILED", time.time() - t0))
    os.makedirs(os.path.dirname(REPORT), exist_ok=True)
    with open(REPORT, "w") as f:
        json.dump({"ok": ok, "source": "worktree" if args.worktree else "HEAD", "seconds": round(time.time() - t0, 1),
                   "userPluginsUnchanged": unchanged, "steps": steps}, f, indent=2)
    print("report: %s" % os.path.relpath(REPORT, ROOT))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
