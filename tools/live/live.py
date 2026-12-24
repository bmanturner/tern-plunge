#!/usr/bin/env python3
"""Real-window check in the user's live Tern, with every gate from the brief.

Adapted from the spike procedure in longshot/spikes/perf/FINDINGS.md ("Real window, live daemon",
steps 1-10). What changed from the spike: paths (a frozen copy under out/live/<stamp>/), plugin id
(always `plunge-dev`, the only id we may link), the tab label and cwd the state gate expects (the run
directory), the block's palette title (`--block`), the user's app pid (looked up, never hardcoded),
and the measuring step (a module in tools/live/measures/, given by `--measure`).

Usage:
  python3 tools/live/live.py --game bench --block "Plunge Bench" --measure clock [--dry-run]
  python3 tools/live/live.py --check-only     # print the idle/lock gate and exit

Gates (any failure: send only `quit`, unlink, record, and stop):
  * screen unlocked and user idle >= 300 s before starting; idle checked again before every input;
    if idle drops under 60 s or the screen locks, quit at once (the session still counts).
  * the first `state` must show our own LOCAL tab, focused, labelled and in the run directory.
  * no prompt lines (tool offer, sign-in, keychain, dialog) in the window's log.
  * after closing our tab, nothing but `quit` is sent.
  * before/after `tern ls --json` compared by session/tab/pane ids: fail only if one we created remains.
  * the user's app pid is alive at the end.
Writes a report to out/live/<stamp>/report.json and appends a line to out/live/sessions.log.
"""
import argparse
import datetime
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = "/Applications/Tern.app/Contents/MacOS/tern"
PLUGIN_ID = "plunge-dev"
PROMPT_RE = re.compile(r"offering tool|sign-in|signin|keychain|dialog|onboard|install", re.I)
IDLE_START = 300.0
IDLE_ABORT = 60.0


class Stop(Exception):
    pass


def sh(cmd, timeout=30, check=False, env=None):
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
    if check and p.returncode != 0:
        raise Stop("command failed: %s: %s" % (" ".join(cmd), (p.stdout + p.stderr).strip()[:300]))
    return p.returncode, (p.stdout or "") + (p.stderr or "")


def idle_seconds():
    _, out = sh(["ioreg", "-c", "IOHIDSystem"])
    for line in out.splitlines():
        if "HIDIdleTime" in line:
            return int(line.split()[-1]) / 1e9
    return 0.0


def locked():
    _, out = sh(["ioreg", "-n", "Root", "-d1", "-a"])
    return "CGSSessionScreenIsLocked" in out


def display_asleep():
    _, out = sh(["ioreg", "-n", "IODisplayWrangler", "-r", "-d", "1"])
    m = re.search(r'"CurrentPowerState"\s*=\s*(\d+)', out)
    return bool(m) and int(m.group(1)) < 4


def start_gate():
    """The brief's 'when' rule. Returns (ok, reason)."""
    idle = idle_seconds()
    if idle < IDLE_START:
        return False, "user active (idle %.0f s < %d s)" % (idle, IDLE_START)
    if display_asleep():
        # idle checked first; wake, then re-check only the lock (waking may reset idle time)
        sh(["caffeinate", "-u", "-t", "5"], timeout=10)
        time.sleep(1)
    if locked():
        return False, "screen locked"
    return True, "idle %.0f s, unlocked" % idle


def app_pid():
    code, out = sh(["pgrep", "-xf", APP])
    pids = [int(x) for x in out.split() if x.isdigit()]
    return pids[0] if len(pids) == 1 else None


def ls_ids(window=None):
    cmd = ["tern", "ls", "--json"] + (["--window", window] if window is not None else [])
    code, out = sh(cmd)
    if code != 0:
        return None
    try:
        d = json.loads(out)
    except ValueError:
        return None
    ids = set()
    for s in d.get("sessions", []):
        ids.add(("session", s["id"]))
        for t in s.get("tabs", []):
            ids.add(("tab", t["id"]))
            for b in t.get("blocks", []):
                ids.add(("pane", b["id"]))
    return ids


def our_panes(window, rundir, before):
    """Panes in our window that we made: local ids, not there before, and either in our run directory
    (the tab's shell) or a plunge-dev block. Never anything of the user's remote session."""
    code, out = sh(["tern", "ls", "--json", "--window", window])
    if code != 0:
        return set()
    try:
        d = json.loads(out)
    except ValueError:
        return set()
    mine = set()
    for s in d.get("sessions", []):
        for t in s.get("tabs", []):
            for b in t.get("blocks", []):
                pid = b.get("id")
                if not isinstance(pid, int) or pid >= 2 ** 44 or ("pane", pid) in before:
                    continue
                cwd_ok = os.path.realpath(os.path.expanduser(b.get("cwd") or "")) == os.path.realpath(rundir)
                block_ok = PLUGIN_ID in (b.get("program") or "") or PLUGIN_ID in " ".join(b.get("args") or [])
                if cwd_ok or block_ok:
                    mine.add(("pane", pid))
    return mine


def clients():
    _, out = sh(["tern", "inspect"])
    keys = []
    on = False
    for line in out.splitlines():
        if line.strip() == "clients":
            on = True
            continue
        if on:
            m = re.match(r"\s*(\d+)\s+window\s+\"([^\"]*)\"", line)
            if m:
                keys.append((int(m.group(1)), m.group(2)))
    return keys


class Session:
    def __init__(self, args):
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        self.args = args
        self.dir = os.path.join(ROOT, "out", "live", stamp)
        self.label = "plunge-live-" + stamp
        self.rundir = os.path.join(self.dir, self.label)  # our tab's cwd; its basename is the tab label
        self.sock = "/tmp/tern-plunge-live-%s.sock" % stamp
        self.report = {"stamp": stamp, "game": args.game, "block": args.block, "measure": args.measure,
                       "steps": [], "result": None}
        self.window = None
        self.created = set()
        self.linked = False
        self.started = False
        self.closed_ours = False

    def log(self, step, **kw):
        kw["step"] = step
        kw["t"] = round(time.time(), 3)
        self.report["steps"].append(kw)
        print("[live] %s %s" % (step, json.dumps({k: v for k, v in kw.items() if k not in ("step", "t")})))

    def ctl(self, *args, input_cmd=True, timeout=30):
        if self.closed_ours and args[0] != "quit":
            raise Stop("refusing to send %r after our tab closed" % (args,))
        if input_cmd:
            idle = idle_seconds()
            if idle < IDLE_ABORT or locked():
                raise Stop("user back (idle %.0f s) or screen locked" % idle)
        code, out = sh(["tern", "ctl", "--control", self.sock] + list(args), timeout=timeout)
        return code, out

    def state_gate(self, want_label, want_cwd=None):
        code, out = self.ctl("state", input_cmd=False)
        try:
            d = json.loads(out)
        except ValueError:
            raise Stop("state not JSON: %s" % out[:200])
        f = d.get("focused") or {}
        active = [t.get("title") for t in d.get("tabs", []) if t.get("active")]
        local = isinstance(f.get("id"), int) and f["id"] < 2 ** 44  # remote panes' ids sit above 2^44
        ok = local and active == [want_label] and f.get("label") == want_label
        if want_cwd is not None:
            ok = ok and os.path.realpath(f.get("cwd") or "") == os.path.realpath(want_cwd)
        self.log("state-gate", ok=ok, label=f.get("label"), active=active, local=local)
        if not ok:
            raise Stop("state gate: focused tab is not ours")
        return f

    def prompt_gate(self):
        logf = os.path.join(self.dir, "logs", "tern.log")
        text = open(logf, errors="replace").read() if os.path.exists(logf) else ""
        hits = [l for l in text.splitlines() if PROMPT_RE.search(l)]
        self.log("prompt-gate", ok=not hits, hits=len(hits))
        if hits:
            raise Stop("prompt line in window log")

    def freeze(self):
        src = os.path.join(ROOT, "dist", self.args.game)
        if not os.path.isfile(os.path.join(src, "plugin.toml")):
            raise Stop("no build at %s; run python3 tools/build.py %s" % (src, self.args.game))
        dst = os.path.join(self.dir, "pkg")
        shutil.copytree(src, dst, ignore=shutil.ignore_patterns("tests"))
        man = os.path.join(dst, "plugin.toml")
        text = open(man).read()
        text, n = re.subn(r'(?m)^id\s*=\s*"[^"]*"', 'id = "%s"' % PLUGIN_ID, text, count=1)
        if n != 1:
            raise Stop("could not set plugin id in frozen manifest")
        open(man, "w").write(text)
        return dst

    def run(self):
        os.makedirs(os.path.join(self.dir, "logs"), exist_ok=True)
        os.makedirs(self.rundir, exist_ok=True)
        pid = app_pid()
        self.log("app-pid", pid=pid)
        if pid is None:
            raise Stop("user's Tern app not found exactly once")
        self.report["app_pid"] = pid
        before = ls_ids()
        if before is None:
            raise Stop("tern ls failed")
        before_clients = clients()
        pkg = self.freeze()
        code, out = sh(["tern", "plugin", "link", pkg])
        self.log("link", code=code, out=out.strip()[:200])
        if code != 0 or PLUGIN_ID not in out:
            raise Stop("link failed")
        self.linked = True
        env = dict(os.environ, STENCIL_PERF="1", STENCIL_LOG_DIR=os.path.join(self.dir, "logs"))
        with open(os.path.join(self.dir, "window.log"), "w") as wl:
            subprocess.Popen(["tern", "--control", self.sock, self.rundir], stdout=wl, stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL, env=env, start_new_session=True)
        self.started = True
        for _ in range(150):
            if os.path.exists(self.sock):
                break
            time.sleep(0.1)
        else:
            raise Stop("control socket did not appear")
        time.sleep(1.5)
        code, out = sh(["pgrep", "-f", "tern --control %s" % self.sock])
        wpids = [int(x) for x in out.split() if x.isdigit()]
        self.log("window-started", pids=wpids)
        if not wpids or pid in wpids:
            raise Stop("window process not separate from the user's app")
        self.state_gate(self.label, self.rundir)
        self.prompt_gate()
        new = [k for k in clients() if k not in before_clients]
        self.log("clients", new=[k[1] for k in new])
        if len(new) != 1:
            raise Stop("could not identify our window client")
        self.window = new[0][1]
        self.created = our_panes(self.window, self.rundir, before)
        self.ctl("palette", '"New %s"' % self.args.block)
        self.ctl("key", "Enter")
        time.sleep(2)
        self.created |= our_panes(self.window, self.rundir, before)
        self.log("opened", created=sorted("%s:%s" % c for c in self.created))
        if len(self.created) != 2:
            raise Stop("expected exactly our two panes (tab shell + block), found %d" % len(self.created))
        self.state_gate(self.args.block)
        self.prompt_gate()
        if self.args.size:
            w, h = self.args.size.split("x")
            self.ctl("resize", w, h)
        if not self.args.dry_run and self.args.measure:
            mod = load_measure(self.args.measure)
            result = mod.measure(self)
            self.report["measure_result"] = result
            self.log("measured")
        self.prompt_gate()

    def cleanup(self, reason):
        self.log("cleanup", reason=reason)
        try:
            if self.started and self.window is not None and not self.closed_ours:
                # close our panes (block first, then the tab's shell); after that only `quit`.
                panes = sorted((c[1] for c in self.created if c[0] == "pane"), reverse=True)
                for p in panes:
                    sh(["tern", "close", "--window", self.window, str(p)])
                self.closed_ours = True
            if self.started:
                sh(["tern", "ctl", "--control", self.sock, "quit"], timeout=15)
                for _ in range(50):
                    code, _ = sh(["pgrep", "-f", "tern --control %s" % self.sock])
                    if code != 0:
                        break
                    time.sleep(0.2)
        finally:
            if self.linked:
                code, out = sh(["tern", "plugin", "unlink", PLUGIN_ID])
                self.log("unlink", code=code, out=out.strip()[:200])
            code, out = sh(["tern", "plugin", "list"])
            still = PLUGIN_ID in out
            if os.path.exists(self.sock):
                os.remove(self.sock)
            after = ls_ids() or set()
            leftover = sorted("%s:%s" % c for c in self.created if c in after)
            pid_ok = app_pid() == self.report.get("app_pid")
            self.report["leftover"] = leftover
            self.report["still_linked"] = still
            self.report["app_alive"] = pid_ok
            self.log("after", leftover=leftover, still_linked=still, app_alive=pid_ok)
            if leftover or still or not pid_ok:
                notify("Plunge longshot: live check left something behind; see progress.md")
                self.report["needs_user"] = True


def load_measure(name):
    path = os.path.join(ROOT, "tools", "live", "measures", name + ".py")
    spec = importlib.util.spec_from_file_location("measure_" + name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def notify(text):
    sh(["osascript", "-e", 'display notification "%s" with title "Plunge longshot" sound name "Glass"' % text])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--game", default="bench")
    ap.add_argument("--block", default="Plunge Bench")
    ap.add_argument("--measure", default=None)
    ap.add_argument("--size", default="1480x900")
    ap.add_argument("--dry-run", action="store_true", help="open and close without measuring")
    ap.add_argument("--check-only", action="store_true")
    args = ap.parse_args()
    ok, why = start_gate()
    if args.check_only or not ok:
        print("[live] gate: %s (%s)" % ("open" if ok else "closed", why))
        return 0 if ok else 3
    s = Session(args)
    reason = "done"
    try:
        s.run()
        s.report["result"] = "ok"
    except Stop as e:
        reason = str(e)
        s.report["result"] = "stopped: " + reason
    except Exception as e:  # anything unexpected: same exit path
        reason = "error: %r" % (e,)
        s.report["result"] = reason
    finally:
        s.cleanup(reason)
        with open(os.path.join(s.dir, "report.json"), "w") as f:
            json.dump(s.report, f, indent=1, sort_keys=True)
        with open(os.path.join(ROOT, "out", "live", "sessions.log"), "a") as f:
            f.write("%s %s %s %s\n" % (s.report["stamp"], args.game, args.measure, s.report["result"]))
    print("[live] result: %s; report %s" % (s.report["result"], os.path.join(s.dir, "report.json")))
    return 0 if s.report["result"] == "ok" else 1


if __name__ == "__main__":
    sys.exit(main())
