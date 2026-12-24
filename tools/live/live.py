#!/usr/bin/env python3
"""Real-window check in the user's live Tern, with every gate from the brief. Fails closed.

Adapted from the spike procedure in longshot/spikes/perf/FINDINGS.md ("Real window, live daemon",
steps 1-10). What changed from the spike: paths (a frozen build under out/live/<run>/pkg), plugin id
(always `plunge-dev`, the only id we may link), the tab label and cwd the state gate expects (the run
directory), the block's palette title (`--block`), the user's app pid (looked up, never hardcoded),
and the measuring step (a module in tools/live/measures/, given by `--measure`).

Usage:
  python3 tools/live/live.py --game bench --block "Plunge Bench" --measure clock [--dry-run] [--wait S]
  python3 tools/live/live.py --game dungeon --block "Plunge Dungeon" --measure demo
  python3 tools/live/live.py --game platformer --block "Plunge Platformer" --measure demo
  python3 tools/live/live.py --check-only     # print the idle/lock gate and exit

One process, one gate: `--wait S` re-checks the start gate every 60 s for up to S seconds and, the moment
it opens, notifies the user and runs. tools/live/when_idle.sh is a thin wrapper around that.
A sleeping display is woken after the idle check (`caffeinate -u -t 5`) and the lock checked again. Waking
resets the idle time, so the gate then waits (up to 120 s, nothing sent) for idle to climb back to >= 65 s
before the session starts; if it does not, or the screen locks, the check is postponed without counting.

Ownership and limits:
  * an exclusive lock (out/live/live.lock): one live run at a time; a held lock exits 4.
  * a session quota (out/live/quota.json, at most 20 in the run): reserved just before the link, the
    first live side effect; a postponed check (gate closed, exit 3) consumes nothing; none left exits 5.
  * a fresh run directory and control socket per launch; an existing `plunge-dev` link aborts.
  * only the games in GAME_GAIN run; the frozen package is built with that game's `--max-gain`: 0.2 for
    the bench (the brief's speaker limit), 0 (silent) for the demos, which loop music; a game whose helper
    cannot take the cap is refused.

Gates (any failure is an abort: send only `quit` to the window; once its process has exited, close by id
only our verified panes still listed under its key, then unlink and inspect):
  * screen unlocked and user idle >= 300 s before starting (a failed probe closes the gate; a woken display
    must see idle back at >= 65 s); idle and lock checked again before every input; under 60 s or locked:
    abort, with no exemption for the wake.
  * a control socket path nobody holds; exactly one new window process, the one we launched, distinct from
    the user's app pid. A window that never answers on its socket gets no `quit`: the process we launched
    is terminated instead. Only a socket this run created is removed.
  * the first `state` must show our own LOCAL tab, focused, labelled and in the run directory; its pane,
    tab and (if new) session are recorded as ours.
  * after the palette, the focused pane must be a new local block with this build's exact block identity,
    in our session, in our tab or a new tab of our session; our window then holds exactly two local panes,
    our shell (still where it opened) and that block.
  * before every command but `state`: the focused pane is the one we expect, and the window's log has no new
    prompt line (tool offer, sign-in, keychain, dialog); a missing or unreadable log is a failure.
  * every control command must succeed (`shot` may be refused); the measure validates its block's status.
Teardown: only a fully successful run closes its own panes (block, then the tab's shell), each after the
idle/lock gate, the prompt gate and a fresh check that the pane is still ours; then `quit`. Every stage runs on its own,
interrupts are deferred, and the report is written whatever happens. Afterwards: unlinked (verified),
our window process exited, none of our session/tab/pane ids left, the user's app pid unchanged. Anything
unknown counts as failed: non-zero exit, a notification, and a `[live] progress:` line for progress.md.
Writes out/live/<run>/report.json and appends a line to out/live/sessions.log.
"""
import argparse
import datetime
import fcntl
import importlib.util
import json
import os
import plistlib
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import time
import xml.parsers.expat

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = "/Applications/Tern.app/Contents/MacOS/tern"
PLUGIN_ID = "plunge-dev"
PROMPT_RE = re.compile(r"offering tool|sign-in|signin|keychain|dialog|onboard|install", re.I)
IDLE_START = 300.0
IDLE_ABORT = 60.0
IDLE_AFTER_WAKE = 65.0  # after our own wake, idle must climb back to this before the session starts
WAKE_RECOVER_S = 120
LOCAL_LIMIT = 2 ** 44  # remote panes' ids sit above 2^44
QUOTA_MAX = 20
GAME_GAIN = {"bench": 0.2, "dungeon": 0.0, "platformer": 0.0}  # the helper's gain cap per live game
POLL_S = 60.0
NON_INPUT = frozenset(("state", "tree", "perf", "shot", "expect-node"))  # control commands that send no input

EXIT_OK, EXIT_FAILED, EXIT_POSTPONED, EXIT_BUSY, EXIT_QUOTA = 0, 1, 3, 4, 5

# seams for tools/live/test_live.py
sleep = time.sleep
clock = time.monotonic
SOCK_DIR = "/tmp"


class Stop(Exception):
    pass


def sh(cmd, timeout=30, env=None):
    """(exit code, stdout, stderr); 124 on timeout, 127 when the program cannot run."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env,
                           stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return 124, "", "timed out after %ss: %s" % (timeout, " ".join(cmd))
    except OSError as e:
        return 127, "", "could not run %s: %s" % (cmd[0], e)
    return p.returncode, p.stdout or "", p.stderr or ""


def sh_json(cmd, timeout=30):
    """Parsed JSON stdout of a successful command, else None (unknown)."""
    code, out, _ = sh(cmd, timeout=timeout)
    if code != 0:
        return None
    try:
        return json.loads(out)
    except ValueError:
        return None


def launch(cmd, log_path, env):
    """Start the window process; returns its Popen handle."""
    with open(log_path, "w") as wl:
        return subprocess.Popen(cmd, stdout=wl, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=env,
                                start_new_session=True)


def socket_ready(path):
    try:
        return stat.S_ISSOCK(os.stat(path).st_mode)
    except OSError:
        return False


def notify(text):
    sh(["osascript", "-e", 'display notification "%s" with title "Plunge longshot" sound name "Glass"' % text])


# ---- the brief's 'when' rule -----------------------------------------------------------------------------

def idle_seconds():
    """Seconds since the last keyboard/mouse input, or None when the probe fails."""
    code, out, _ = sh(["ioreg", "-c", "IOHIDSystem"])
    if code != 0:
        return None
    for line in out.splitlines():
        if "HIDIdleTime" in line:
            try:
                return int(line.split()[-1]) / 1e9
            except ValueError:
                return None
    return None


def lock_state():
    """'locked', 'unlocked' or 'unknown' (a failed or unreadable probe)."""
    code, out, _ = sh(["ioreg", "-n", "Root", "-d1", "-a"])
    if code != 0:
        return "unknown"
    try:
        d = plistlib.loads(out.encode())
    except (plistlib.InvalidFileException, ValueError, xml.parsers.expat.ExpatError):
        return "unknown"
    if not isinstance(d, dict) or not isinstance(d.get("IOConsoleUsers"), list):
        return "unknown"
    users = d["IOConsoleUsers"]
    if d.get("IOConsoleLocked") is True or any(isinstance(u, dict) and u.get("CGSSessionScreenIsLocked")
                                               for u in users):
        return "locked"
    return "unlocked"


# CoreGraphics' own answer for the main display (IODisplayWrangler publishes no power state on Apple silicon)
DISPLAY_PROBE = (
    "import ctypes\n"
    "cg = ctypes.cdll.LoadLibrary('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')\n"
    "cg.CGMainDisplayID.restype = ctypes.c_uint32\n"
    "cg.CGDisplayIsAsleep.restype = ctypes.c_bool\n"
    "cg.CGDisplayIsAsleep.argtypes = [ctypes.c_uint32]\n"
    "print(1 if cg.CGDisplayIsAsleep(cg.CGMainDisplayID()) else 0)\n"
)


def display_asleep():
    """True/False, or None when the probe fails."""
    code, out, _ = sh([sys.executable, "-c", DISPLAY_PROBE])
    out = out.strip()
    return {"1": True, "0": False}.get(out) if code == 0 else None


def start_gate():
    """(ok, reason): idle >= 300 s and unlocked. A sleeping display is then woken (`caffeinate -u -t 5`), the
    lock checked again, and, since waking resets the idle time, we wait (up to 120 s, nothing sent) for idle to
    climb back to >= 65 s, re-checking the lock; if it does not (someone touched the machine) or the screen
    locks, the gate stays closed. A failed probe closes it too."""
    idle = idle_seconds()
    if idle is None:
        return False, "idle probe failed"
    if idle < IDLE_START:
        return False, "user active (idle %.0f s < %d s)" % (idle, IDLE_START)
    lock = lock_state()
    if lock != "unlocked":
        return False, "screen %s" % lock
    asleep = display_asleep()
    if asleep is None:
        return False, "display probe failed"
    if not asleep:
        return True, "idle %.0f s, unlocked, display awake" % idle
    code, _, err = sh(["caffeinate", "-u", "-t", "5"], timeout=15)
    if code != 0:
        return False, "display wake failed: %s" % err.strip()[:200]
    wake_end = clock()  # right after caffeinate returns: its idle resets are all at or before this
    lock = lock_state()
    if lock != "unlocked":
        return False, "screen %s after wake" % lock
    deadline = wake_end + WAKE_RECOVER_S
    while True:
        # the wake's last idle reset is at or before wake_end, so idle (probed after this) must be >= elapsed;
        # anything lower is real input
        elapsed = clock() - wake_end
        idle = idle_seconds()
        if idle is None:
            return False, "idle probe failed after wake"
        if idle < elapsed:
            return False, "input after the wake (idle %.1f s, %.1f s since the wake)" % (idle, elapsed)
        lock = lock_state()
        if lock != "unlocked":
            return False, "screen %s after wake" % lock
        if idle >= IDLE_AFTER_WAKE:
            return True, "woke the display; idle back to %.0f s, unlocked" % idle
        if clock() >= deadline:
            return False, "idle only %.0f s %d s after the wake: someone is there" % (idle, WAKE_RECOVER_S)
        sleep(5)


# ---- daemon inspection (read-only) -----------------------------------------------------------------------

def app_pids():
    """The user's app pids, or None when pgrep fails for a reason other than no match."""
    code, out, _ = sh(["pgrep", "-xf", APP])
    if code not in (0, 1):
        return None
    return [int(x) for x in out.split() if x.isdigit()]


def window_pids(sock):
    code, out, _ = sh(["pgrep", "-f", "tern --control %s" % sock])
    if code not in (0, 1):
        return None
    return [int(x) for x in out.split() if x.isdigit()]


def ls_json(window=None):
    cmd = ["tern", "ls", "--json"] + (["--window", window] if window is not None else [])
    d = sh_json(cmd)
    return d if isinstance(d, dict) and isinstance(d.get("sessions"), list) else None


def ls_window(key):
    """('ok', listing), ('gone', None) only on Tern's own `no window has key KEY` answer, else ('unknown', None)
    (a timeout, another error, malformed JSON)."""
    code, out, err = sh(["tern", "ls", "--json", "--window", key])
    if code == 0:
        try:
            d = json.loads(out)
        except ValueError:
            d = None
        if isinstance(d, dict) and isinstance(d.get("sessions"), list):
            return "ok", d
        return "unknown", None
    if re.search(r"\bno window has key %s(;|$)" % re.escape(key), out + err, re.M):
        return "gone", None
    return "unknown", None


def listing_ids(d):
    """Every (kind, id) in a `tern ls --json` reply: sessions, tabs, panes; ids found in parts whose shape we do
    not know (detached, parked) are added as ('any', id) so a leftover there still counts."""
    ids = set()

    def walk_any(x):
        if isinstance(x, dict):
            for k, v in x.items():
                if k == "id" and isinstance(v, int):
                    ids.add(("any", v))
                else:
                    walk_any(v)
        elif isinstance(x, list):
            for v in x:
                walk_any(v)

    def walk_session(s):
        ids.add(("session", s.get("id")))
        for t in s.get("tabs") or []:
            ids.add(("tab", t.get("id")))
            for b in t.get("blocks") or []:
                ids.add(("pane", b.get("id")))
            walk_any(t.get("parked"))
        walk_any(s.get("parked"))

    for s in d.get("sessions") or []:
        walk_session(s)
    for s in d.get("detached") or []:
        if isinstance(s, dict) and "tabs" in s:
            walk_session(s)
        else:
            walk_any(s)
    return ids


def rundir_ids(d, rundir):
    """(kind, id) of every session, tab and pane with a pane whose cwd is `rundir`, detached ones included."""
    found = set()
    for s in (d.get("sessions") or []) + [x for x in d.get("detached") or [] if isinstance(x, dict)]:
        for t in s.get("tabs") or []:
            panes = [b.get("id") for b in t.get("blocks") or [] if same_path(b.get("cwd"), rundir)]
            if panes:
                found |= {("session", s.get("id")), ("tab", t.get("id"))} | {("pane", p) for p in panes}
    return found


def pane_index(d):
    """pane id -> (session id, tab id, block dict) for a `tern ls --json` reply."""
    out = {}
    for s in d.get("sessions") or []:
        for t in s.get("tabs") or []:
            for b in t.get("blocks") or []:
                out[b.get("id")] = (s.get("id"), t.get("id"), b)
    return out


def window_clients():
    """Set of (conn, window key) for window clients, or None when `tern inspect` fails."""
    d = sh_json(["tern", "inspect", "--json"])
    if not isinstance(d, dict) or not isinstance(d.get("clients"), list):
        return None
    return {(c.get("conn"), c.get("window")) for c in d["clients"]
            if isinstance(c, dict) and c.get("kind") == "window"}


def plugin_dir():
    d = sh_json(["tern", "plugin", "dir", "--json"])
    return d.get("dir") if isinstance(d, dict) and isinstance(d.get("dir"), str) else None


def link_state():
    """'absent', 'present' or 'unknown' for PLUGIN_ID: the plugins folder's entries and the daemon's catalog."""
    pdir = plugin_dir()
    cat = sh_json(["tern", "plugin", "list", "--json"])
    if pdir is None or not isinstance(cat, dict) or not isinstance(cat.get("plugins"), list):
        return "unknown"
    if any(isinstance(p, dict) and p.get("id") == PLUGIN_ID for p in cat["plugins"]):
        return "present"
    if os.path.lexists(os.path.join(pdir, PLUGIN_ID + ".path")) or os.path.lexists(os.path.join(pdir, PLUGIN_ID)):
        return "present"
    return "absent"


def is_local(pid):
    return isinstance(pid, int) and not isinstance(pid, bool) and 0 <= pid < LOCAL_LIMIT


def same_path(a, b):
    return os.path.realpath(os.path.expanduser(a or "")) == os.path.realpath(b)


# ---- one run's lock and quota ----------------------------------------------------------------------------

def acquire_lock(live_dir):
    """An exclusive, non-blocking lock on live_dir/live.lock; the open file (kept for the process's life) or
    None when another run holds it."""
    os.makedirs(live_dir, exist_ok=True)
    f = open(os.path.join(live_dir, "live.lock"), "a+")
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        f.close()
        return None
    f.seek(0)
    f.truncate()
    f.write("%d\n" % os.getpid())
    f.flush()
    return f


class Quota:
    """At most QUOTA_MAX live sessions in the run, counted in quota.json. Without the file, the count starts
    from sessions.log's lines (each a session that reached the link). A corrupt file is a failure."""

    def __init__(self, live_dir, limit=QUOTA_MAX):
        self.path = os.path.join(live_dir, "quota.json")
        self.log_path = os.path.join(live_dir, "sessions.log")
        self.limit = limit

    def load(self):
        if os.path.exists(self.path):
            try:
                with open(self.path) as f:
                    d = json.load(f)
            except (OSError, ValueError) as e:
                raise Stop("quota file unreadable: %s" % e)
            if not isinstance(d, dict) or not isinstance(d.get("used"), int) or not isinstance(d.get("sessions"), list):
                raise Stop("quota file malformed: %s" % self.path)
            return d
        used = 0
        if os.path.exists(self.log_path):
            with open(self.log_path) as f:
                used = sum(1 for line in f if line.strip())
        return {"max": self.limit, "used": used, "sessions": []}

    def remaining(self):
        return self.limit - self.load()["used"]

    def reserve(self, run_id):
        d = self.load()
        if d["used"] >= self.limit:
            raise Stop("live session quota used up (%d of %d)" % (d["used"], self.limit))
        d["used"] += 1
        d["max"] = self.limit
        d["sessions"].append(run_id)
        tmp = self.path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(d, f, indent=1)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, self.path)
        return d["used"]


# ---- one session ------------------------------------------------------------------------------------------

class Session:
    def __init__(self, args, live_dir, quota, root=ROOT):
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        self.run_id = "%s-%d-%s" % (stamp, os.getpid(), secrets.token_hex(3))
        self.args = args
        self.root = root
        self.live_dir = live_dir
        self.quota = quota
        self.dir = os.path.join(live_dir, self.run_id)
        os.makedirs(self.dir)  # fails if it exists: every launch gets its own
        self.label = "plunge-live-" + self.run_id
        self.rundir = os.path.join(self.dir, self.label)  # our tab's cwd; its basename is the tab label
        self.logf = os.path.join(self.dir, "logs", "tern.log")
        self.sock = os.path.join(SOCK_DIR, "tern-plunge-live-%s.sock" % self.run_id)
        self.report = {"run": self.run_id, "game": args.game, "block": args.block, "measure": args.measure,
                       "steps": [], "result": None}
        self.pkg = None
        self.block_ident = None
        self.app_pid = None
        self.before = None
        self.proc = None
        self.launched = False  # a launch was attempted
        self.sock_ours = False  # the socket path was free just before our launch: anything there is ours
        self.socket_seen = False  # our window answered on its socket: cleanup may send `quit`
        self.window = None
        self.client = None
        self.session_id = None
        self.tab_id = None
        self.block_tab = None
        self.shell = None
        self.block = None
        self.expect = None
        self.created = set()
        self.reserved = False
        self.link_pending = False
        self.closed_ours = False
        self.log_offset = 0
        self.stage_errors = []
        self._deferring = False
        self._pending_signal = None

    # -- reporting

    def log(self, step, **kw):
        kw["step"] = step
        kw["t"] = round(time.time(), 3)
        self.report["steps"].append(kw)
        try:
            print("[live] %s %s" % (step, json.dumps({k: v for k, v in kw.items() if k not in ("step", "t")},
                                                     default=str)))
        except (OSError, ValueError):
            pass  # a closed stdout must not stop the run or its cleanup

    def abort(self, reason):
        """For measures: stop the session (send only quit, unlink, inspect)."""
        raise Stop(reason)

    # -- gates

    def input_gate(self):
        idle = idle_seconds()
        if idle is None:
            raise Stop("idle probe failed")
        lock = lock_state()
        if lock != "unlocked":
            raise Stop("screen %s" % lock)
        if idle < IDLE_ABORT:
            raise Stop("user back (idle %.0f s)" % idle)

    def state(self):
        if self.closed_ours:
            raise Stop("refusing `state` after our panes closed")
        code, out, err = sh(["tern", "ctl", "--control", self.sock, "state"])
        try:
            d = json.loads(out) if code == 0 else None
        except ValueError:
            d = None
        if not isinstance(d, dict) or d.get("ok") is False:
            raise Stop("state failed: %s" % (out + err).strip()[:200])
        return d

    def focus_gate(self):
        """The focused pane must be the one we expect, local."""
        f = self.state().get("focused") or {}
        if self.expect is None or not is_local(f.get("id")) or f.get("id") != self.expect:
            raise Stop("focused pane %r is not ours (%r)" % (f.get("id"), self.expect))

    def prompt_gate(self):
        """New lines in the window's log since the last check; a missing or unreadable log fails."""
        try:
            with open(self.logf, "rb") as f:
                f.seek(self.log_offset)
                chunk = f.read()
        except OSError as e:
            raise Stop("window log unreadable: %s" % e)
        hits = [l for l in chunk.decode("utf-8", "replace").splitlines() if PROMPT_RE.search(l)]
        cut = chunk.rfind(b"\n")
        if cut >= 0:
            self.log_offset += cut + 1  # a partial last line is read again next time
        if hits:
            self.log("prompt-gate", ok=False, hits=[h[:200] for h in hits[:5]])
            raise Stop("prompt line in window log")

    def ctl(self, *args, allow_fail=False, timeout=30):
        """A control command to our window, gated: never after our panes closed, never `quit` (cleanup sends
        that), the focused pane re-checked and the log re-read before each, idle/lock before each input.
        A failure stops the session unless allow_fail (for `shot`, which a window may refuse)."""
        cmd = args[0]
        if cmd == "quit":
            raise Stop("quit is sent by cleanup only")
        if self.closed_ours:
            raise Stop("refusing to send %r after our panes closed" % (args,))
        if cmd != "state":
            if cmd not in NON_INPUT:
                self.input_gate()
            self.focus_gate()
            self.prompt_gate()
        code, out, err = sh(["tern", "ctl", "--control", self.sock] + list(args), timeout=timeout)
        ok = code == 0
        if ok:
            try:
                d = json.loads(out)
                ok = not (isinstance(d, dict) and d.get("ok") is False)
            except ValueError:
                pass
        if not ok and not allow_fail:
            raise Stop("ctl %s failed (%s): %s" % (" ".join(args), code, (out + err).strip()[:200]))
        return (0 if ok else (code or 1)), out

    # -- before the gate: the frozen package

    def prepare(self):
        """Build the frozen copy (gain capped) and resolve the block's identity. No live side effect."""
        os.makedirs(os.path.join(self.dir, "logs"))
        os.makedirs(self.rundir)
        pkg = os.path.join(self.dir, "pkg")
        code, out, err = sh([sys.executable, os.path.join(self.root, "tools", "build.py"), self.args.game,
                             "--out", pkg, "--max-gain", "%g" % GAME_GAIN[self.args.game], "--quiet"], timeout=600)
        self.log("build", code=code, out=(out + err).strip()[-400:])
        if code != 0 or not os.path.isfile(os.path.join(pkg, "plugin.toml")):
            raise Stop("frozen build failed")
        shutil.rmtree(os.path.join(pkg, "tests"), ignore_errors=True)
        man = os.path.join(pkg, "plugin.toml")
        with open(man) as f:
            text = f.read()
        text, n = re.subn(r'(?m)^id\s*=\s*"[^"]*"', 'id = "%s"' % PLUGIN_ID, text, count=1)
        if n != 1:
            raise Stop("could not set plugin id in frozen manifest")
        with open(man, "w") as f:
            f.write(text)
        self.check_gain_cap(pkg)
        block_id = None
        for m in re.finditer(r'(?ms)^\[\[blocks\]\]\s*$(.*?)(?=^\[|\Z)', text):
            bid = re.search(r'(?m)^id\s*=\s*"([^"]*)"', m.group(1))
            title = re.search(r'(?m)^title\s*=\s*"([^"]*)"', m.group(1))
            if bid and title and title.group(1) == self.args.block:
                block_id = bid.group(1)
        if block_id is None:
            raise Stop("no block titled %r in the frozen manifest" % self.args.block)
        self.pkg = pkg
        self.block_ident = "%s.%s" % (PLUGIN_ID, block_id)
        self.log("frozen", pkg=pkg, block=self.block_ident)

    def check_gain_cap(self, pkg):
        """A package that ships the helper must pass it `--max-gain` <= the game's cap, last one winning."""
        cap = GAME_GAIN[self.args.game]
        if not os.path.exists(os.path.join(pkg, "bin", "plunge-helper")):
            return
        host = os.path.join(pkg, "host.luau")
        try:
            with open(host) as f:
                line = next((l for l in f if "plunge:helper" in l), None)
        except OSError:
            line = None
        args = re.findall(r'"((?:[^"\\]|\\.)*)"', line or "")
        gains = [args[i + 1] for i, a in enumerate(args[:-1]) if a == "--max-gain"]
        try:
            ok = bool(gains) and float(gains[-1]) <= cap
        except ValueError:
            ok = False
        if not ok:
            raise Stop("frozen package's helper is not capped at gain %g" % cap)

    # -- the session

    def run(self):
        pids = app_pids()
        self.log("app-pid", pids=pids)
        if pids is None or len(pids) != 1:
            raise Stop("user's Tern app not found exactly once")
        self.app_pid = self.report["app_pid"] = pids[0]
        self.before = ls_json()
        if self.before is None:
            raise Stop("tern ls failed")
        before_ids = listing_ids(self.before)
        before_clients = window_clients()
        if before_clients is None:
            raise Stop("tern inspect failed")
        link = link_state()
        self.log("link-before", state=link)
        if link != "absent":
            raise Stop("%s is already linked or installed (or the check failed: %s)" % (PLUGIN_ID, link))
        if os.path.lexists(self.sock):
            raise Stop("control socket %s already exists" % self.sock)

        self.report["quota_used"] = self.quota.reserve(self.run_id)
        self.reserved = True
        self.link_pending = True  # from here on cleanup always unlinks
        code, out, err = sh(["tern", "plugin", "link", self.pkg], timeout=90)
        self.log("link", code=code, out=(out + err).strip()[:200])
        if code != 0 or not re.search(r"\blinked %s\b" % re.escape(PLUGIN_ID), out):
            raise Stop("link failed")

        env = dict(os.environ, STENCIL_PERF="1", STENCIL_LOG_DIR=os.path.join(self.dir, "logs"))
        if os.path.lexists(self.sock):
            raise Stop("control socket %s appeared before our launch" % self.sock)
        self.sock_ours = True
        self.launched = True  # set before the launch: an exception inside it still gets the exit check
        self._deferring = True  # a signal must not land between the process's creation and self.proc
        try:
            self.proc = launch(["tern", "--control", self.sock, self.rundir], os.path.join(self.dir, "window.log"),
                               env)
        finally:
            self._deferring = False
        if self._pending_signal is not None:
            signum, self._pending_signal = self._pending_signal, None
            raise KeyboardInterrupt("signal %d" % signum)
        for _ in range(150):
            if self.proc.poll() is not None:
                raise Stop("window process exited (%s) before its socket appeared" % self.proc.returncode)
            if socket_ready(self.sock):
                self.socket_seen = True
                break
            sleep(0.1)
        else:
            raise Stop("control socket did not appear")
        sleep(1.5)
        wpids = window_pids(self.sock)
        self.log("window-started", pids=wpids, popen=self.proc.pid, app=self.app_pid)
        if wpids != [self.proc.pid] or self.proc.pid == self.app_pid or self.proc.poll() is not None:
            raise Stop("not exactly one new window process, separate from the user's app")

        # our window's key first (read-only): even an abort at the first state can then find what it left
        new = []
        for _ in range(50):
            after_clients = window_clients()
            if after_clients is None:
                raise Stop("tern inspect failed")
            new = sorted(after_clients - before_clients, key=str)
            if new:
                break
            sleep(0.1)
        self.log("clients", new=new)
        if len(new) != 1:
            raise Stop("could not identify our window client")
        if not isinstance(new[0][1], str):
            raise Stop("window key %r is not a string" % (new[0][1],))
        self.client = new[0]
        self.window = new[0][1]

        # our tab: the first state, then the daemon's view of its pane
        d = self.state()
        f = d.get("focused") or {}
        active = [t.get("title") for t in d.get("tabs") or [] if t.get("active")]
        ok = (is_local(f.get("id")) and active == [self.label] and f.get("label") == self.label
              and same_path(f.get("cwd"), self.rundir))
        self.log("state-gate", ok=ok, focused=f.get("id"), label=f.get("label"), active=active)
        if not ok:
            raise Stop("state gate: focused tab is not ours")
        self.shell = self.expect = f["id"]
        self.created.add(("pane", self.shell))
        lw = ls_json(self.window)
        if lw is None:
            raise Stop("tern ls --window %s failed" % self.window)
        entry = pane_index(lw).get(self.shell)
        if entry is None:
            raise Stop("our shell pane %s is not in window %s" % (self.shell, self.window))
        sid, tid, b = entry
        if ("pane", self.shell) in before_ids or ("tab", tid) in before_ids or not same_path(b.get("cwd"), self.rundir):
            raise Stop("shell pane %s is not a new pane of a new tab in the run directory" % self.shell)
        self.session_id, self.tab_id = sid, tid
        self.created |= {("pane", self.shell), ("tab", tid)}
        if ("session", sid) not in before_ids:
            self.created.add(("session", sid))
        self.log("ours", session=sid, tab=tid, pane=self.shell, new_session=("session", sid) in self.created)
        for _ in range(50):  # the log appears as the window starts; give it 5 s
            if os.path.exists(self.logf):
                break
            sleep(0.1)
        self.prompt_gate()

        # our block
        self.ctl("palette", '"New %s"' % self.args.block)
        self.ctl("key", "Enter")
        sleep(2)
        d = self.state()
        f = d.get("focused") or {}
        active = [t.get("title") for t in d.get("tabs") or [] if t.get("active")]
        bid = f.get("id")
        ok = is_local(bid) and bid != self.shell and f.get("label") == self.args.block and active == [self.args.block]
        self.log("block-state", ok=ok, focused=bid, label=f.get("label"), active=active)
        if not ok:
            raise Stop("state gate: focused pane is not our new block")
        lw = ls_json(self.window)
        if lw is None:
            raise Stop("tern ls --window %s failed" % self.window)
        entry = pane_index(lw).get(bid)
        if entry is None:
            raise Stop("focused block %s is not in window %s" % (bid, self.window))
        sid, tid, b = entry
        new_tab = tid != self.tab_id and ("tab", tid) not in before_ids
        ok = (("pane", bid) not in before_ids and sid == self.session_id and (tid == self.tab_id or new_tab)
              and b.get("focused") is True and self.block_matches(b))
        self.log("block", ok=ok, pane=bid, session=sid, tab=tid, program=b.get("program"), title=b.get("title"),
                 command=b.get("command"), args=b.get("args"))
        if not ok:
            raise Stop("focused block %s is not this run's %s in our session" % (bid, self.block_ident))
        self.block = self.expect = bid
        self.block_tab = tid
        self.created.add(("pane", bid))
        if new_tab:
            self.created.add(("tab", tid))
        index = pane_index(lw)
        local = sorted(p for p in index if is_local(p))
        shell = index.get(self.shell)
        self.log("panes", local=local)
        if local != sorted((self.shell, bid)):
            raise Stop("window %s holds local panes %s, not exactly our shell and block" % (self.window, local))
        if shell is None or shell[:2] != (self.session_id, self.tab_id) or not same_path(shell[2].get("cwd"), self.rundir):
            raise Stop("our shell pane %s is no longer where we opened it" % self.shell)
        self.prompt_gate()
        if self.args.size:
            w, h = self.args.size.split("x")
            self.ctl("resize", w, h)
        if not self.args.dry_run and self.args.measure:
            mod = load_measure(self.args.measure, self.root)
            self.report["measure_result"] = mod.measure(self)
            self.log("measured")
        self.focus_gate()
        self.prompt_gate()

    def block_matches(self, b):
        """The block is this package's block: its program, command or title is exactly `plunge-dev.<block id>`,
        or its only argument is."""
        ident = self.block_ident
        return ident in (b.get("program"), b.get("command"), b.get("title")) or b.get("args") == [ident]

    # -- teardown

    def close_ours(self):
        """Success only: close the block, then the tab's shell, each after the idle/lock gate, the prompt gate
        and a fresh check that the pane is still ours. From the first close on, nothing but `quit` goes to the
        window."""
        self.closed_ours = True
        for pane, tab, check in ((self.block, self.block_tab, self.block_matches),
                                 (self.shell, self.tab_id, lambda b: same_path(b.get("cwd"), self.rundir))):
            self.input_gate()
            lw = ls_json(self.window)
            if lw is None:
                raise Stop("tern ls --window %s failed before close" % self.window)
            entry = pane_index(lw).get(pane)
            if entry is None or entry[0] != self.session_id or entry[1] != tab or not check(entry[2]):
                raise Stop("pane %s is no longer verifiably ours; not closing it" % pane)
            self.prompt_gate()
            code, out, err = sh(["tern", "close", "--window", self.window, str(pane)])
            self.log("close", pane=pane, code=code, out=(out + err).strip()[:200])
            if code != 0:
                raise Stop("close of pane %s failed" % pane)
        return True

    def close_after_exit(self):
        """After our window process has exited: close, by exact id, our verified panes still listed under our
        window's key (block first, then the shell). These are daemon-side closes of our own panes; nothing
        goes to a window. A key that no longer resolves or a pane not verifiably ours is left alone (the
        leftover check then reports it). Returns the closed ids."""
        status, lw = ls_window(self.window)
        if lw is None:
            # gone: nothing listed under it to close; unknown: never close blind (the leftover check fails)
            self.log("close-after-exit", skipped="window key %r: %s" % (self.window, status))
            return []
        index = pane_index(lw)
        closed = []
        for pane, tab, check in ((self.block, self.block_tab, self.block_matches),
                                 (self.shell, self.tab_id, lambda b: same_path(b.get("cwd"), self.rundir))):
            if pane is None or pane not in index:
                continue
            sid, tid, b = index[pane]
            if self.session_id is None or sid != self.session_id or tid != tab or not check(b):
                self.log("close-after-exit", pane=pane, skipped="not verifiably ours")
                continue
            code, out, err = sh(["tern", "close", "--window", self.window, str(pane)])
            self.log("close-after-exit", pane=pane, code=code, out=(out + err).strip()[:200])
            if code == 0:
                closed.append(pane)
        return closed

    def send_quit(self):
        code, out, err = sh(["tern", "ctl", "--control", self.sock, "quit"], timeout=15)
        self.log("quit", code=code, out=(out + err).strip()[:200])
        return code == 0

    def terminate(self):
        """Our window never answered on its socket: stop the process we launched (its pid is ours)."""
        self.log("terminate", pid=self.proc.pid)
        for stop in (self.proc.terminate, self.proc.kill):
            if self.proc.poll() is not None:
                return True
            stop()
            for _ in range(25):
                if self.proc.poll() is not None:
                    return True
                sleep(0.2)
        return self.proc.poll() is not None

    def wait_exit(self):
        """Did our window process exit? Our own Popen handle (when the launch returned one) and pgrep must say so."""
        exited = self.proc is None
        for _ in range(75 if self.proc is not None else 0):
            if self.proc.poll() is not None:
                exited = True
                break
            sleep(0.2)
        left = window_pids(self.sock)
        self.log("window-exit", exited=exited, code=getattr(self.proc, "returncode", None), pgrep=left)
        return exited and left == []

    def unlink(self):
        code, out, err = sh(["tern", "plugin", "unlink", PLUGIN_ID], timeout=90)
        self.log("unlink", code=code, out=(out + err).strip()[:200])
        return code == 0

    def leftovers(self):
        """Our ids still listed (default window, its detached sessions, and our window if it still answers), or
        None when the default listing fails. Ours: the recorded ids, plus any session, tab or pane holding a
        pane in this run's own directory (attributable even when the run stopped before recording them)."""
        d = ls_json()
        if d is None:
            return None
        listings = [d]
        if self.window is not None:
            status, dw = ls_window(self.window)
            if status == "unknown":
                self.log("leftovers", window=self.window, listing="unknown")
                return None
            if dw is not None:
                listings.append(dw)
        ids = set()
        found = set()
        for x in listings:
            ids |= listing_ids(x)
            found |= rundir_ids(x, self.rundir)
        found |= {c for c in self.created if c in ids or ("any", c[1]) in ids}
        return sorted("%s:%s" % c for c in found)

    def _stage(self, name, fn):
        try:
            return fn()
        except BaseException as e:  # each stage stands alone; an interrupt here is deferred and recorded
            self.stage_errors.append("%s: %r" % (name, e))
            try:
                self.log("stage-error", stage=name, error=repr(e))
            except BaseException:
                pass
            return None

    def _on_signal(self, signum, frame):
        if self._deferring:
            self._pending_signal = signum
            return
        raise KeyboardInterrupt("signal %d" % signum)

    def cleanup(self, success):
        """Returns the post-session facts; never raises."""
        facts = {"aborted": not success}
        if success and self.socket_seen:
            if self._stage("close-ours", self.close_ours) is not True:
                facts["aborted"] = True
                facts["close_failed"] = True
        exited = None
        if self.socket_seen:
            facts["quit_ok"] = self._stage("quit", self.send_quit)
            exited = self._stage("window-exit", self.wait_exit) if facts["quit_ok"] else False
        elif self.launched:
            exited = False if self.proc is not None else self._stage("window-exit", self.wait_exit)
        if self.launched and not exited and self.proc is not None and self.proc.pid != self.app_pid:
            # no quit, a failed one, or a window that would not go: stop the child we launched (its pid is ours)
            facts["terminated"] = self._stage("terminate", self.terminate)
            exited = self._stage("window-exit", self.wait_exit)
        facts["window_exited"] = bool(exited) if self.launched else None
        if facts["window_exited"] and self.window is not None:
            facts["closed_after_exit"] = self._stage("close-after-exit", self.close_after_exit)
        facts["unlink_ok"] = self._stage("unlink", self.unlink) if self.link_pending else None
        if self.sock_ours:
            if facts["window_exited"] is not False:
                self._stage("socket", lambda: os.path.lexists(self.sock) and os.remove(self.sock))
            elif os.path.lexists(self.sock):
                facts["socket_kept"] = self.sock  # its window may still be listening on it
        facts["link_after"] = self._stage("link-after", link_state) or "unknown"
        facts["leftover"] = self._stage("leftovers", self.leftovers)
        if self.client is not None:
            clients = self._stage("client-after", window_clients)
            facts["client_gone"] = None if clients is None else self.client not in clients
        pids = self._stage("app-after", app_pids)
        facts["app_alive"] = None if pids is None else (self.app_pid is not None and pids == [self.app_pid])
        return facts

    def execute(self):
        """Run, then clean up and record, whatever happens. Returns the exit status."""
        old = {}
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            old[sig] = signal.signal(sig, self._on_signal)
        reason = "interrupted"  # an interrupt between the handlers below still reaches the cleanup
        status = EXIT_FAILED
        try:
            try:
                self.run()
                reason = None
            except Stop as e:
                reason = "stopped: %s" % e
            except KeyboardInterrupt as e:
                reason = "interrupted: %s" % (str(e) or "SIGINT")
            except Exception as e:
                reason = "error: %r" % (e,)
        finally:
            self._deferring = True
            try:
                facts = self.cleanup(reason is None)
                if self._pending_signal is not None:
                    self.stage_errors.append("signal %d during cleanup" % self._pending_signal)
                status = self.finish(reason, facts)
            finally:
                for sig, h in old.items():
                    signal.signal(sig, h)
        return status

    def finish(self, reason, facts):
        """Decide the result, persist it (each step on its own) and report. Returns the exit status."""
        problems = []
        if reason is not None:
            problems.append(reason)
        if facts.get("close_failed"):
            problems.append("closing our panes failed")
        needs_user = []
        if self.socket_seen and not facts.get("quit_ok"):
            problems.append("quit failed")
        if self.launched:
            if not facts.get("window_exited"):
                needs_user.append("window process %s still running or unverified" % getattr(self.proc, "pid", "?"))
        if self.launched and self.window is None:
            needs_user.append("our window's key was never identified, so what it left could not be checked")
        if facts.get("socket_kept"):
            needs_user.append("control socket %s kept: its window did not exit" % facts["socket_kept"])
        if self.link_pending:
            if not facts.get("unlink_ok") and facts.get("link_after") != "absent":
                needs_user.append("unlink of %s failed" % PLUGIN_ID)
        if facts.get("link_after") != "absent":
            needs_user.append("%s link state after the session: %s" % (PLUGIN_ID, facts.get("link_after")))
        if facts.get("leftover") is None:
            needs_user.append("leftover check failed (tern ls)")
        elif facts["leftover"]:
            needs_user.append("our ids still listed: %s" % ", ".join(facts["leftover"]))
        if self.client is not None and facts.get("client_gone") is not True:
            needs_user.append("our window client %s still connected or unverified" % (self.client,))
        if self.app_pid is not None and facts.get("app_alive") is not True:
            needs_user.append("user's app pid %s not the same at the end (%s)" % (self.app_pid, facts.get("app_alive")))
        if self.stage_errors:
            problems.append("cleanup errors: %s" % "; ".join(self.stage_errors))
        ok = not problems and not needs_user
        self.report["result"] = "ok" if ok else "failed: " + "; ".join(problems + needs_user)
        self.report["facts"] = facts
        self.report["needs_user"] = needs_user
        line = None
        if needs_user:
            line = "- Needs the user: live session %s (%s %s) left: %s; report %s" % (
                self.run_id, self.args.game, self.args.measure, "; ".join(needs_user),
                os.path.relpath(os.path.join(self.dir, "report.json"), self.root))
            self.report["progress_line"] = line
        try:
            with open(os.path.join(self.dir, "report.json"), "w") as f:
                json.dump(self.report, f, indent=1, sort_keys=True, default=str)
        except (OSError, ValueError) as e:
            print("[live] could not write report: %r" % (e,), file=sys.stderr)
        if self.reserved:
            try:
                with open(os.path.join(self.live_dir, "sessions.log"), "a") as f:
                    f.write("%s %s %s %s\n" % (self.run_id, self.args.game, self.args.measure,
                                               self.report["result"].replace("\n", " ")))
            except OSError as e:
                print("[live] could not append sessions.log: %r" % (e,), file=sys.stderr)
        if needs_user:
            notify("Plunge longshot: a live check left something behind; see progress.md")
        try:
            print("[live] result: %s; report %s" % (self.report["result"], os.path.join(self.dir, "report.json")))
            if line:
                print("[live] progress: %s" % line)
        except OSError:
            pass
        return EXIT_OK if ok else EXIT_FAILED


def load_measure(name, root=ROOT):
    if not re.match(r"^[a-z_][a-z0-9_]*$", name):
        raise Stop("bad measure name %r" % name)
    path = os.path.join(root, "tools", "live", "measures", name + ".py")
    spec = importlib.util.spec_from_file_location("measure_" + name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main(argv=None, live_dir=None, root=ROOT):
    ap = argparse.ArgumentParser(prog="tools/live/live.py")
    ap.add_argument("--game", default="bench", choices=sorted(GAME_GAIN))
    ap.add_argument("--block", default="Plunge Bench")
    ap.add_argument("--measure", default=None)
    ap.add_argument("--size", default="1480x900")
    ap.add_argument("--dry-run", action="store_true", help="open and close without measuring")
    ap.add_argument("--check-only", action="store_true", help="print the start gate and exit (0 open, 3 closed)")
    ap.add_argument("--wait", type=float, default=0.0, metavar="S",
                    help="wait up to S seconds for the start gate, checking every 60 s (postponed: exit 3)")
    args = ap.parse_args(argv)
    if args.size and not re.match(r"^\d+x\d+$", args.size):
        ap.error("--size is WxH")
    if args.check_only:
        ok, why = start_gate()
        print("[live] gate: %s (%s)" % ("open" if ok else "closed", why))
        return EXIT_OK if ok else EXIT_POSTPONED

    live_dir = live_dir or os.path.join(root, "out", "live")
    lock = acquire_lock(live_dir)
    if lock is None:
        print("[live] another live run holds %s; not starting" % os.path.join(live_dir, "live.lock"))
        return EXIT_BUSY
    try:
        quota = Quota(live_dir)
        try:
            left = quota.remaining()
        except Stop as e:
            print("[live] %s" % e)
            return EXIT_FAILED
        if left <= 0:
            print("[live] live session quota used up (%d)" % quota.limit)
            return EXIT_QUOTA
        s = Session(args, live_dir, quota, root)
        try:
            s.prepare()
        except Stop as e:
            s.report["result"] = "not started: %s" % e
            with open(os.path.join(s.dir, "report.json"), "w") as f:
                json.dump(s.report, f, indent=1, sort_keys=True)
            print("[live] not started: %s" % e)
            return EXIT_FAILED
        deadline = clock() + max(args.wait, 0.0)
        while True:
            ok, why = start_gate()
            if ok:
                break
            if clock() + POLL_S > deadline:
                s.report["result"] = "postponed: %s" % why
                with open(os.path.join(s.dir, "report.json"), "w") as f:
                    json.dump(s.report, f, indent=1, sort_keys=True)
                print("[live] gate closed (%s); postponed, nothing counted" % why)
                return EXIT_POSTPONED
            sleep(POLL_S)
        s.log("gate", why=why)
        notify("Opening a Plunge test window for about 2 minutes. Please click nothing in it.")
        return s.execute()
    finally:
        lock.close()


if __name__ == "__main__":
    sys.exit(main())
