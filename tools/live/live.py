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
  python3 tools/live/live.py --game launcher --block Plunge --measure launcher   # tools/live/LAUNCHER.md
  python3 tools/live/live.py --check-only     # print the idle/lock gate and exit

One process, one gate: `--wait S` re-checks the start gate every 60 s for up to S seconds and, the moment
it opens, notifies the user and runs. tools/live/when_idle.sh is a thin wrapper around that.
A sleeping display is woken after the idle check (`caffeinate -u -t 5`) and the lock checked again. Waking
resets the idle time, so the gate then waits (up to 120 s, nothing sent) for idle to climb back to >= 65 s
before the session starts; if it does not, or the screen locks, the check is postponed without counting.

Ownership and limits:
  * an exclusive lock (out/live/live.lock): one live run at a time; a held lock exits 4.
  * a session quota (out/live/quota.json: its `max`, never above 8 in the run): reserved just before the
    link, the first live side effect; a postponed check (gate closed, exit 3) consumes nothing; none left
    exits 5.
  * a fresh run directory and control socket per launch; an existing `plunge-dev` link aborts (in launcher
    mode: any `plunge-dev*` id).
  * only the games in GAME_GAIN run; the frozen package is built with that game's `--max-gain`: 0.2 for
    the bench (the brief's speaker limit), 0 (silent) for the demos, which loop music; a game whose helper
    cannot take the cap is refused.
  * launcher mode (`--game launcher`): the repo's tracked and unignored files are copied into the run
    directory first and everything is built from that copy; ids `plunge-dev` (the launcher),
    `plunge-dev-dungeon` (built here at `--max-gain 0`) and `plunge-dev-<slug>` (the game the session makes);
    PLUNGE_HOME and the games folder inside the run directory. The pane gate becomes "exactly the panes
    verified as ours" (each recorded the moment it is verified, closed only by id); cleanup first raises the
    frozen CLI's stop-all barrier, signals only processes whose exact command line is this run's frozen CLI
    (never `plunge stop`), unlinks only the ids it owns whose links point at this run's packages, checks again
    after a delay, and removes only the new plugin data folders of ids it saw linked to its own packages;
    every other `plunge-dev*` id, folder or process is left and reported. The measure is loaded from the
    frozen copy, which takes no symlinks. Steps and gates: tools/live/LAUNCHER.md.

Gates (any failure is an abort: send only `quit` to the window; once its process has exited, close by id
only our verified panes still listed under its key, then unlink and inspect):
  * screen unlocked and user idle >= 300 s before starting (a failed probe closes the gate; a woken display
    must see idle back at >= 65 s); idle and lock checked again before every input; under 60 s or locked:
    abort, with no exemption for the wake.
  * a control socket path nobody holds; exactly one new window process, the one we launched, distinct from
    the user's app pid. A window that never answers on its socket gets no `quit`: the process we launched
    is terminated instead. Only a socket this run created is removed.
  * the first `state` must show our own LOCAL tab, focused, labeled and in the run directory; its pane,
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
import urllib.parse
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
QUOTA_MAX = 8  # this run's cap; quota.json's own `max` may only lower it
GAME_GAIN = {"bench": 0.2, "dungeon": 0.0, "platformer": 0.0}  # the helper's gain cap per live game
LAUNCHER = "launcher"  # --game launcher: the launcher plugin, built from a frozen copy of the repo
DEMO = "dungeon"  # the demo the launcher session opens with Enter
DEMO_ID = PLUGIN_ID + "-" + DEMO
STARTER = "blank"  # the starter the launcher session makes its game from
DEV_ID_RE = re.compile(r"^plunge-dev(?:-[a-z0-9][a-z0-9-]*)?$")  # every id a launcher session may link
BLOCK_KEYS = ("program", "title", "cwd", "command", "args", "kind", "path", "label")  # what marks a block dict
GRACE_S = 3.0  # a new pane may take this long to show the identity it is checked against
RECHECK_S = 8.0  # after unlinking: longer than a watcher's poll and link check, then everything is checked again
CLI_SUBCOMMANDS = ("play", "_watch", "new", "list")  # what the launcher runs of the frozen CLI
POLL_S = 60.0
NON_INPUT = frozenset(("state", "tree", "perf", "shot", "expect-node"))  # control commands that send no input

EXIT_OK, EXIT_FAILED, EXIT_POSTPONED, EXIT_BUSY, EXIT_QUOTA = 0, 1, 3, 4, 5

# seams for tools/live/test_live.py
sleep = time.sleep
clock = time.monotonic
SOCK_DIR = "/tmp"
TERN_PLUGIN_DATA = os.path.expanduser("~/Library/Application Support/Tern/plugin-data")
kill = os.kill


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
                if isinstance(b, dict):  # a block opened over another may carry it inside
                    walk_any({k: v for k, v in b.items() if k != "id"})
            walk_any({k: v for k, v in t.items() if k not in ("id", "blocks")})  # parked, or shapes we don't know
        walk_any({k: v for k, v in s.items() if k not in ("id", "tabs")})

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


def dev_links():
    """Every `plunge-dev*` id linked or installed (the daemon's catalog and the plugins folder's entries), or
    None when either read fails."""
    pdir = plugin_dir()
    cat = sh_json(["tern", "plugin", "list", "--json"])
    if pdir is None or not isinstance(cat, dict) or not isinstance(cat.get("plugins"), list):
        return None
    ids = {p.get("id") for p in cat["plugins"] if isinstance(p, dict) and isinstance(p.get("id"), str)}
    try:
        names = os.listdir(pdir)
    except FileNotFoundError:
        names = []
    except OSError:
        return None
    ids |= {n[:-len(".path")] if n.endswith(".path") else n for n in names}
    return {i for i in ids if DEV_ID_RE.match(i)}


def link_target(pdir, pid):
    """(target, kind) of `pid` in the plugins folder, as `tern plugin link` records it: ('…', 'path') for a
    `<id>.path` file, ('…', 'symlink'), (None, 'folder') for an installed package, (None, None) for nothing."""
    path_file = os.path.join(pdir, pid + ".path")
    entry = os.path.join(pdir, pid)
    if os.path.lexists(path_file):
        with open(path_file) as f:
            return f.read().strip() or None, "path"
    if os.path.islink(entry):
        return os.path.realpath(entry), "symlink"
    if os.path.exists(entry):
        return None, "folder"
    return None, None


def plugin_data_dirs():
    """Names of the `plunge-dev*` folders (real folders, not links) in Tern's plugin data, or None when the
    folder cannot be read."""
    try:
        names = os.listdir(TERN_PLUGIN_DATA)
    except FileNotFoundError:
        return set()
    except OSError:
        return None
    out = set()
    for n in names:
        p = os.path.join(TERN_PLUGIN_DATA, n)
        if DEV_ID_RE.match(n) and not os.path.islink(p) and os.path.isdir(p):
            out.add(n)
    return out


def block_like_ids(d):
    """Ids of every block-like dict anywhere in a listing (an int `id` beside block keys, not a session or tab):
    the visible blocks and whatever is parked or nested in shapes we do not know."""
    ids = set()

    def walk(x):
        if isinstance(x, dict):
            i = x.get("id")
            if (isinstance(i, int) and not isinstance(i, bool) and "tabs" not in x and "blocks" not in x
                    and any(k in x for k in BLOCK_KEYS)):
                ids.add(i)
            for v in x.values():
                walk(v)
        elif isinstance(x, list):
            for v in x:
                walk(v)
    walk(d)
    return ids


def state_panes(d):
    """Pane ids the window's `state` shows in its active tab, or None when it does not say."""
    panes = d.get("panes") if isinstance(d, dict) else None
    if not isinstance(panes, list):
        return None
    return [p.get("id") for p in panes if isinstance(p, dict)]


def _own_strings(b):
    """The block's own string fields and the strings of its own lists (args), never those of nested blocks."""
    for v in b.values():
        if isinstance(v, str):
            yield v
        elif isinstance(v, list):
            for x in v:
                if isinstance(x, str):
                    yield x


def file_names_path(s, path):
    """Does the string name `path`: the path itself, `path:LINE`, or a file:// URL of it (any #fragment)?"""
    if s.startswith("file://"):
        s = urllib.parse.unquote(s[len("file://"):]).split("#", 1)[0]
    s = re.sub(r":\d+(?::\d+)?$", "", s)
    return os.path.isabs(s) and same_path(s, path)


def file_matches(b, path):
    """A listing's block is the file block on `path`: one of its own string fields names exactly that path."""
    return isinstance(b, dict) and any(file_names_path(s, path) for s in _own_strings(b))


def gain_capped(pkg, cap):
    """A package without the helper is silent; one that ships it must pass `--max-gain` <= cap, last one
    winning."""
    if not os.path.exists(os.path.join(pkg, "bin", "plunge-helper")):
        return True
    host = os.path.join(pkg, "host.luau")
    try:
        with open(host) as f:
            line = next((l for l in f if "plunge:helper" in l), None)
    except OSError:
        line = None
    args = re.findall(r'"((?:[^"\\]|\\.)*)"', line or "")
    gains = [args[i + 1] for i, a in enumerate(args[:-1]) if a == "--max-gain"]
    try:
        return bool(gains) and float(gains[-1]) <= cap
    except ValueError:
        return False


def manifest_block(text, title=None):
    """(block id, title) of the manifest's block titled `title` (the first block when None), or None."""
    for m in re.finditer(r'(?ms)^\[\[blocks\]\]\s*$(.*?)(?=^\[|\Z)', text):
        bid = re.search(r'(?m)^id\s*=\s*"([^"]*)"', m.group(1))
        t = re.search(r'(?m)^title\s*=\s*"([^"]*)"', m.group(1))
        if bid and t and (title is None or t.group(1) == title):
            return bid.group(1), t.group(1)
    return None


def describe_block(b):
    """The identifying fields of a listed block, for the report."""
    return {k: b.get(k) for k in BLOCK_KEYS if isinstance(b, dict) and k in b}


def luau_str(s):
    """A plain string as tools/launcher_build.py writes it into settings.luau."""
    return '"%s"' % s.replace("\\", "\\\\").replace('"', '\\"')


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
    """At most QUOTA_MAX live sessions in the run (fewer when quota.json's `max` says so), counted in
    quota.json; its other keys (the first job's record) are kept. Without the file, the count starts from
    sessions.log's lines (each a session that reached the link). A corrupt file is a failure."""

    def __init__(self, live_dir, limit=QUOTA_MAX):
        self.path = os.path.join(live_dir, "quota.json")
        self.log_path = os.path.join(live_dir, "sessions.log")
        self.limit = min(limit, QUOTA_MAX)

    def cap(self, d):
        """The file's max, never above the run's cap."""
        m = d.get("max")
        if isinstance(m, int) and not isinstance(m, bool) and m >= 0:
            return min(m, self.limit)
        return self.limit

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
        d = self.load()
        return self.cap(d) - d["used"]

    def reserve(self, run_id):
        d = self.load()
        cap = self.cap(d)
        if d["used"] >= cap:
            raise Stop("live session quota used up (%d of %d)" % (d["used"], cap))
        d["used"] += 1
        d["max"] = cap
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
        # launcher mode
        self.launcher = args.game == LAUNCHER
        self.before_ids = set()
        self.frozen = None  # the frozen copy of the repo everything is built and run from
        self.plunge_home = None
        self.games_dir = None
        self.plunge_env = None  # PLUNGE_HOME, PLUNGE_ID, PLUNGE_GAMES_DIR of the session
        self.demo_pkg = None
        self.demo_ident = None
        self.game_name = None
        self.game_id = None
        self.game_ident = None
        self.main_path = None
        self.link_tried = set()  # ids we ran `tern plugin link` for
        self.observed = set()  # owned ids seen linked to this run's own package (only their data may go)
        self._interpreters = None
        self.own = []  # every pane verified as ours, in the order it appeared
        self.base_hidden = set()  # local block-like ids hidden in our window's listing before the launcher ran
        self.data_before = None  # plunge-dev* plugin data folders before the first link
        self.dev_not_ours = []  # plunge-dev* ids seen after the session that it does not own (left alone)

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
        if self.launcher:
            return self.prepare_launcher()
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

    def freeze_repo(self):
        """Copy the repo's tracked and unignored files (`git ls-files -co --exclude-standard`) into the run
        directory: everything the session builds and runs comes from this copy, never the working tree."""
        code, out, err = sh(["git", "-C", self.root, "ls-files", "-co", "--exclude-standard", "-z"], timeout=60)
        if code != 0:
            raise Stop("git ls-files failed: %s" % err.strip()[:200])
        dest = os.path.join(self.dir, "repo")
        n = 0
        for rel in out.split("\0"):
            if not rel:
                continue
            if os.path.isabs(rel) or ".." in rel.split("/"):
                raise Stop("git listed a path outside the repo: %r" % rel)
            src = os.path.join(self.root, rel)
            if not os.path.lexists(src):
                continue  # tracked but deleted in the working tree
            dst = os.path.join(dest, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.islink(src):  # the repo has none; a frozen copy must not reach anywhere else
                raise Stop("%s is a symlink; the frozen copy takes no links" % rel)
            elif os.path.isfile(src):
                shutil.copy2(src, dst)
            else:
                continue
            n += 1
        needs = [os.path.join("bin", "plunge"), os.path.join("tools", "launcher_build.py"),
                 os.path.join("tools", "build.py"), os.path.join("starters", STARTER, "game.json"),
                 os.path.join("games", DEMO, "game.json")]
        if self.args.measure:  # the session loads its measure from here, never from the working tree
            if not re.match(r"^[a-z_][a-z0-9_]*$", self.args.measure):
                raise Stop("bad measure name %r" % self.args.measure)
            needs.append(os.path.join("tools", "live", "measures", self.args.measure + ".py"))
        for need in needs:
            if not os.path.isfile(os.path.join(dest, need)):
                raise Stop("frozen copy lacks %s" % need)
        self.log("frozen-repo", dir=dest, files=n)
        return dest

    def launcher_settings(self):
        """The settings the frozen launcher is built with: the frozen CLI, the session's home and games folder,
        the dev id base, copies recorded instead of made."""
        return {"idBase": PLUGIN_ID, "plungeHome": self.plunge_home, "gamesDir": self.games_dir,
                "recordCopy": True, "python": sys.executable, "plunge": os.path.join(self.frozen, "bin", "plunge")}

    def check_launcher_settings(self, pkg, settings):
        """The built settings.luau carries exactly the session's values; PLUNGE_HOME and the games folder sit in
        the run directory."""
        try:
            with open(os.path.join(pkg, "settings.luau")) as f:
                text = f.read()
        except OSError as e:
            raise Stop("frozen launcher has no settings.luau: %s" % e)
        for key, value in sorted(settings.items()):
            want = "true" if value is True else luau_str(value)
            if not re.search(r"(?m)^\t%s = %s,$" % (re.escape(key), re.escape(want)), text):
                raise Stop("frozen launcher's settings.luau lacks %s = %s" % (key, want))
        for key in ("plungeHome", "gamesDir"):
            if not os.path.realpath(settings[key]).startswith(os.path.realpath(self.dir) + os.sep):
                raise Stop("%s %s is not inside the run directory" % (key, settings[key]))

    def prepare_launcher(self):
        """Launcher mode: freeze the repo, build the launcher and the silent dungeon demo from that copy, pick
        the game's name. No live side effect."""
        self.frozen = self.freeze_repo()
        self.plunge_home = os.path.join(self.dir, "plunge-home")
        self.games_dir = os.path.join(self.dir, "games")
        os.makedirs(self.plunge_home)
        os.makedirs(self.games_dir)
        self.plunge_env = dict(os.environ, PLUNGE_HOME=self.plunge_home, PLUNGE_ID=PLUGIN_ID,
                               PLUNGE_GAMES_DIR=self.games_dir)
        settings = self.launcher_settings()
        spath = os.path.join(self.dir, "launcher-settings.json")
        with open(spath, "w") as f:
            json.dump(settings, f, indent=1)
        pkg = os.path.join(self.dir, "pkg")
        code, out, err = sh([sys.executable, os.path.join(self.frozen, "tools", "launcher_build.py"), "--out", pkg,
                             "--id", PLUGIN_ID, "--settings", "@" + spath, "--json"], timeout=300, env=self.plunge_env)
        self.log("build", code=code, out=(out + err).strip()[-400:])
        man = os.path.join(pkg, "plugin.toml")
        if code != 0 or not os.path.isfile(man):
            raise Stop("frozen launcher build failed")
        with open(man) as f:
            text = f.read()
        if not re.search(r'(?m)^id\s*=\s*"%s"$' % re.escape(PLUGIN_ID), text):
            raise Stop("frozen launcher's manifest id is not %s" % PLUGIN_ID)
        self.check_launcher_settings(pkg, settings)
        block = manifest_block(text, self.args.block)
        if block is None:
            raise Stop("no block titled %r in the frozen manifest" % self.args.block)
        self.pkg = pkg
        self.block_ident = "%s.%s" % (PLUGIN_ID, block[0])

        # the demo, where the CLI keeps it (so `plunge list` and the launcher see it linked), silent
        demo_pkg = os.path.join(self.plunge_home, "builds", DEMO_ID)
        code, out, err = sh([sys.executable, os.path.join(self.frozen, "tools", "build.py"), DEMO, "--out", demo_pkg,
                             "--id", DEMO_ID, "--max-gain", "0", "--quiet"], timeout=600, env=self.plunge_env)
        self.log("build-demo", code=code, out=(out + err).strip()[-400:])
        dman = os.path.join(demo_pkg, "plugin.toml")
        if code != 0 or not os.path.isfile(dman):
            raise Stop("frozen demo build failed")
        with open(dman) as f:
            dtext = f.read()
        if not re.search(r'(?m)^id\s*=\s*"%s"$' % re.escape(DEMO_ID), dtext):
            raise Stop("frozen demo's manifest id is not %s" % DEMO_ID)
        self.check_gain_cap(demo_pkg, 0.0)
        dblock = manifest_block(dtext)
        if dblock is None:
            raise Stop("frozen demo has no block")
        self.demo_pkg = demo_pkg
        self.demo_ident = "%s.%s" % (DEMO_ID, dblock[0])

        # the game the session makes: `live` + 4 hex digits is its own slug (<= 20 chars; the id fits 32)
        with open(os.path.join(self.frozen, "starters", STARTER, "game.json")) as f:
            starter = json.load(f)
        game_block = ((starter.get("blocks") or [{}])[0] or {}).get("id") or "game"
        self.game_name = "live" + secrets.token_hex(2)
        self.game_id = "%s-%s" % (PLUGIN_ID, self.game_name)
        self.game_ident = "%s.%s" % (self.game_id, game_block)
        self.main_path = os.path.join(self.games_dir, self.game_name, "main.luau")
        if not DEV_ID_RE.match(self.game_id) or len(self.game_id) > 32:
            raise Stop("game id %r is not a dev id" % self.game_id)
        self.report["launcher"] = {"frozen": self.frozen, "plunge_home": self.plunge_home, "games": self.games_dir,
                                   "launcher": self.block_ident, "demo": self.demo_ident, "game": self.game_ident,
                                   "name": self.game_name}
        self.log("frozen", pkg=pkg, block=self.block_ident, demo=self.demo_ident, game=self.game_ident)

    def check_gain_cap(self, pkg, cap=None):
        """A package that ships the helper must pass it `--max-gain` <= the game's cap, last one winning."""
        cap = GAME_GAIN[self.args.game] if cap is None else cap
        if not gain_capped(pkg, cap):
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
        before_ids = self.before_ids = listing_ids(self.before)
        before_clients = window_clients()
        if before_clients is None:
            raise Stop("tern inspect failed")
        if self.launcher:
            links = dev_links()
            self.log("link-before", state=sorted(links) if links is not None else "unknown")
            if links is None or links:
                raise Stop("plunge-dev ids already linked or installed (or the check failed: %s)" % (
                    "unknown" if links is None else ", ".join(sorted(links))))
            self.check_plugin_data()
        else:
            link = link_state()
            self.log("link-before", state=link)
            if link != "absent":
                raise Stop("%s is already linked or installed (or the check failed: %s)" % (PLUGIN_ID, link))
        if os.path.lexists(self.sock):
            raise Stop("control socket %s already exists" % self.sock)

        self.report["quota_used"] = self.quota.reserve(self.run_id)
        self.reserved = True
        self.link_pending = True  # from here on cleanup always unlinks
        if self.launcher:
            self.link_tried.add(DEMO_ID)
            code, out, err = sh(["tern", "plugin", "link", self.demo_pkg], timeout=90)
            self.log("link", id=DEMO_ID, code=code, out=(out + err).strip()[:200])
            seen = self.observe(DEMO_ID, self.demo_pkg)
            if code != 0 or not re.search(r"\blinked %s\b" % re.escape(DEMO_ID), out):
                raise Stop("link of %s failed" % DEMO_ID)
            if not seen:
                raise Stop("%s is not linked to this run's %s" % (DEMO_ID, self.demo_pkg))
        self.link_tried.add(PLUGIN_ID)
        code, out, err = sh(["tern", "plugin", "link", self.pkg], timeout=90)
        self.log("link", code=code, out=(out + err).strip()[:200])
        if code != 0 or not re.search(r"\blinked %s\b" % re.escape(PLUGIN_ID), out):
            raise Stop("link failed")
        if self.launcher:
            self.check_cli_view()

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
        if self.launcher:  # recorded the moment it is verified: a later gate's abort still closes it
            self.record_own(self.shell, "shell", sid, tid, "shell", self.rundir)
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
        if self.launcher:
            self.record_own(bid, "launcher", sid, tid, "block", self.block_ident)
        index = pane_index(lw)
        local = sorted(p for p in index if is_local(p))
        shell = index.get(self.shell)
        self.log("panes", local=local)
        if local != sorted((self.shell, bid)):
            raise Stop("window %s holds local panes %s, not exactly our shell and block" % (self.window, local))
        if shell is None or shell[:2] != (self.session_id, self.tab_id) or not same_path(shell[2].get("cwd"), self.rundir):
            raise Stop("our shell pane %s is no longer where we opened it" % self.shell)
        if self.launcher:
            self.base_hidden = {p for p in block_like_ids(lw) if is_local(p)} - set(index)
            self.log("hidden-before", ids=sorted(self.base_hidden))
        self.prompt_gate()
        if self.args.size:
            w, h = self.args.size.split("x")
            self.ctl("resize", w, h)
        if not self.args.dry_run and self.args.measure:
            # launcher mode: the measure comes from the frozen copy, as reviewed when the run was prepared
            mod = load_measure(self.args.measure, self.frozen if self.launcher else self.root)
            self.report["measure_result"] = mod.measure(self)
            self.log("measured")
        self.focus_gate()
        self.prompt_gate()

    def block_matches(self, b, ident=None):
        """The block is this package's block (or the block kind `ident`): its program, command or title is
        exactly `plunge-dev.<block id>`, or its only argument is."""
        ident = ident or self.block_ident
        return ident in (b.get("program"), b.get("command"), b.get("title")) or b.get("args") == [ident]

    # -- launcher mode: the frozen CLI's view, plugin data

    def check_plugin_data(self):
        """Record the plunge-dev* plugin data folders (only folders created after this may be removed) and refuse
        a games folder pinned in the launcher's stored data (it would beat the session's own)."""
        self.data_before = plugin_data_dirs()
        self.log("plugin-data-before", dirs=sorted(self.data_before) if self.data_before is not None else None)
        if self.data_before is None:
            raise Stop("plugin data folder %s unreadable" % TERN_PLUGIN_DATA)
        kv = os.path.join(TERN_PLUGIN_DATA, PLUGIN_ID, "kv.json")
        if os.path.exists(kv):
            try:
                with open(kv) as f:
                    d = json.load(f)
            except (OSError, ValueError) as e:
                raise Stop("%s unreadable: %s" % (kv, e))
            if not isinstance(d, dict) or "gamesDir" in d:
                raise Stop("%s pins a games folder (or is not an object)" % kv)

    def check_cli_view(self):
        """After the links: both are links to this run's exact packages (read from the plugins folder), and the
        frozen CLI, with the session's environment, sees an empty games folder in the run directory and the
        silent demo linked under its kind (so Enter opens it and never rebuilds it)."""
        for pid, pkg in ((PLUGIN_ID, self.pkg), (DEMO_ID, self.demo_pkg)):
            if not self.observe(pid, pkg):
                raise Stop("%s is not linked to this run's %s" % (pid, pkg))
        code, out, err = sh([sys.executable, os.path.join(self.frozen, "bin", "plunge"), "list", "--all", "--json"],
                            timeout=60, env=self.plunge_env)
        d = None
        if code == 0:
            try:
                d = json.loads(out.strip().splitlines()[-1])
            except (ValueError, IndexError):
                d = None
        d = d if isinstance(d, dict) else {}
        demo = next((x for x in d.get("demos") or [] if isinstance(x, dict) and x.get("demo") == DEMO), None)
        ok = (d.get("ok") is True and isinstance(d.get("gamesDir"), str) and same_path(d["gamesDir"], self.games_dir)
              and d.get("games") == [] and demo is not None and demo.get("linked") is True
              and demo.get("kind") == self.demo_ident)
        self.log("cli-view", ok=ok, code=code, games_dir=d.get("gamesDir"), games=d.get("games"), demo=demo,
                 err=err.strip()[:200])
        if not ok:
            raise Stop("the frozen CLI does not see the session's empty games folder and the linked silent demo")

    # -- launcher mode: panes verified as ours

    def now(self):
        return clock()

    def pause(self, seconds):
        sleep(seconds)

    def listing(self):
        lw = ls_json(self.window)
        if lw is None:
            raise Stop("tern ls --window %s failed" % self.window)
        return lw

    def where(self, pane, lw):
        """'tab' (listed in a tab), 'hidden' (elsewhere in the listing: parked, nested) or 'unlisted'."""
        if pane in pane_index(lw):
            return "tab"
        return "hidden" if pane in block_like_ids(lw) else "unlisted"

    def silent(self, pkg):
        """The package plays nothing: no helper, or one capped at gain 0."""
        return gain_capped(pkg, 0.0)

    def own_rec(self, pane):
        return next((r for r in self.own if r["pane"] == pane), None)

    def own_open(self):
        return {r["pane"] for r in self.own if not r["closed"]}

    def rec_matches(self, rec, b):
        if rec["kind"] == "shell":
            return same_path(b.get("cwd"), rec["ident"])
        if rec["kind"] == "file":
            return file_matches(b, rec["ident"])
        return self.block_matches(b, rec["ident"])

    def check_own(self, rec, lw=None):
        """The recorded pane is listed in a tab, where we recorded it, with its identity."""
        entry = pane_index(lw or self.listing()).get(rec["pane"])
        if entry is None or entry[0] != rec["session"] or entry[1] != rec["tab"] or not self.rec_matches(rec, entry[2]):
            raise Stop("pane %s (%s) is no longer verifiably ours" % (rec["pane"], rec["role"]))

    def pane_gate(self, required, optional=()):
        """Our window holds exactly panes verified as ours: every local pane listed in a tab is in `required` or
        `optional` (all ours and open), every required one is listed, each where we recorded it and with its
        identity; no unknown local block hides elsewhere in the listing (parked, nested). Returns the listing."""
        req, opt = set(required), set(optional)
        if not (req | opt) <= self.own_open():
            raise Stop("pane gate asked for panes %s that are not our open panes" % sorted((req | opt) - self.own_open()))
        lw = self.listing()
        index = pane_index(lw)
        local = {p for p in index if is_local(p)}
        hidden = {p for p in block_like_ids(lw) if is_local(p)} - set(index)
        unknown = hidden - {r["pane"] for r in self.own} - self.base_hidden
        self.log("pane-gate", local=sorted(local), required=sorted(req), optional=sorted(opt), hidden=sorted(hidden))
        if not req <= local or not local <= req | opt:
            raise Stop("window %s holds local panes %s, not exactly our verified panes %s" % (
                self.window, sorted(local), sorted(req) + (["(%s)" % p for p in sorted(opt)] if opt else [])))
        if unknown:
            raise Stop("unknown local panes %s hidden in window %s" % (sorted(unknown), self.window))
        for p in local:
            self.check_own(self.own_rec(p), lw)
        return lw

    def adopt(self, pane, role, kind, ident, entry):
        """Record a new pane of our session as ours, with its identity."""
        sid, tid, b = entry
        if not is_local(pane) or ("pane", pane) in self.before_ids or ("any", pane) in self.before_ids:
            raise Stop("pane %s is not a new local pane" % pane)
        if sid != self.session_id:
            raise Stop("pane %s is not in our session" % pane)
        return self.record_own(pane, role, sid, tid, kind, ident, block=describe_block(b))

    def record_own(self, pane, role, session, tab, kind, ident, **extra):
        """Add an independently verified pane to `own` (what teardown closes) and to the created ids."""
        rec = {"pane": pane, "role": role, "session": session, "tab": tab, "kind": kind, "ident": ident,
               "closed": False}
        self.own.append(rec)
        self.created.add(("pane", pane))
        self.log("pane-ours", pane=pane, role=role, kind=kind, ident=ident, session=session, tab=tab, **extra)
        return rec

    def match_spec(self, entry, specs, found):
        """The role of a new pane in the launcher's slot whose own listing entry carries a wanted identity (a
        block kind, or the exact canonical path of a file), else None. A title or basename is never proof."""
        sid, tid, b = entry
        if sid != self.session_id or tid != self.block_tab:
            return None
        for role, (kind, ident) in sorted(specs.items()):
            if role in found:
                continue
            if (kind == "block" and self.block_matches(b, ident)) or (kind == "file" and file_matches(b, ident)):
                return role
        return None

    def await_panes(self, specs, seconds, ready, what):
        """Reads only (`state`, the daemon's listing), up to `seconds`: each new local pane must appear in the
        launcher's slot with an identity in `specs` ({role: (kind, ident)}) and is then recorded as ours; any
        other new local pane, listed or hidden, still unknown GRACE_S after it appeared, stops the session.
        Returns ({role: pane}, state) once ready(state, found) holds and no unknown pane is pending."""
        found = {}
        first_seen = {}
        deadline = clock() + seconds
        while True:
            d = self.state()
            lw = self.listing()
            index = pane_index(lw)
            known = {r["pane"] for r in self.own}
            pending = False
            for p in sorted(x for x in index if is_local(x) and x not in known):
                role = self.match_spec(index[p], specs, found)
                if role is not None:
                    self.adopt(p, role, specs[role][0], specs[role][1], index[p])
                    found[role] = p
                    continue
                pending = True
                if clock() - first_seen.setdefault(p, clock()) >= GRACE_S:
                    raise Stop("unexpected pane %s appeared in window %s: %s" % (p, self.window,
                                                                               describe_block(index[p][2])))
            known = {r["pane"] for r in self.own}
            for p in sorted({x for x in block_like_ids(lw) if is_local(x)} - set(index) - known - self.base_hidden):
                pending = True
                if clock() - first_seen.setdefault(p, clock()) >= GRACE_S:
                    raise Stop("unknown local pane %s hidden in window %s" % (p, self.window))
            if ready(d, found) and not pending:
                return found, d
            if clock() >= deadline:
                # What the window last showed, so a failed real-window session says why without another try.
                raise Stop("%s not seen within %g s (recorded so far: %s; last shown %s, focused %s, pending %s)"
                           % (what, seconds, found, state_panes(d), (d.get("focused") or {}).get("id"),
                              sorted(p for p in first_seen if p not in {r["pane"] for r in self.own})))
            sleep(0.5)

    def wait_focus(self, pane, seconds, shown=(), hidden=()):
        """Reads only: up to `seconds` for the window to focus our pane `pane` with the panes `shown` (and none of
        `hidden`) in its active tab; then commands may go to it. Returns the state."""
        if pane not in self.own_open():
            raise Stop("pane %s is not one of our open panes" % pane)
        deadline = clock() + seconds
        while True:
            d = self.state()
            f = (d.get("focused") or {}).get("id")
            sp = state_panes(d)
            ok = f == pane and (not (shown or hidden) or (
                sp is not None and all(p in sp for p in shown) and not any(p in sp for p in hidden)))
            if ok:
                self.expect = pane
                return d
            if clock() >= deadline:
                raise Stop("pane %s not focused with %s shown and %s hidden within %g s (focused %r, shown %r)" % (
                    pane, list(shown), list(hidden), seconds, f, sp))
            sleep(0.25)

    def _own_command(self, verb, pane):
        rec = self.own_rec(pane)
        if rec is None or rec["closed"]:
            raise Stop("refusing to %s pane %s: not one of our open panes" % (verb, pane))
        if self.closed_ours:
            raise Stop("refusing to %s pane %s after our panes closed" % (verb, pane))
        self.input_gate()
        f = (self.state().get("focused") or {}).get("id")
        if f not in self.own_open():
            raise Stop("focused pane %r is not one of ours" % (f,))
        self.check_own(rec)
        self.prompt_gate()
        self.input_gate()  # again after the blocking probes: the user may have come back meanwhile
        code, out, err = sh(["tern", verb, "--window", self.window, str(pane)])
        self.log(verb, pane=pane, role=rec["role"], code=code, out=(out + err).strip()[:200])
        if code != 0:
            raise Stop("%s of pane %s failed" % (verb, pane))
        return rec

    def focus_pane(self, pane):
        """Focus one of our open panes by id (`tern focus`), gated like input; the window must then show it focused."""
        self._own_command("focus", pane)
        return self.wait_focus(pane, 5.0)

    def close_own(self, pane):
        """Close one of our panes by id mid-session, gated like input (idle/lock, a fresh check that it is ours,
        the prompt gate). Nothing goes to the window until the caller has verified what has focus next."""
        self.expect = None
        self._own_command("close", pane)["closed"] = True

    # -- teardown

    def own_close_order(self):
        """(pane, tab, check) of every pane to close, newest first, our shell last."""
        shell = (self.shell, self.tab_id, lambda b: same_path(b.get("cwd"), self.rundir))
        if not self.launcher:
            return [(self.block, self.block_tab, self.block_matches), shell]
        recs = [r for r in reversed(self.own) if not r["closed"] and r["role"] != "shell"]
        return [(r["pane"], r["tab"], (lambda rec: lambda b: self.rec_matches(rec, b))(r)) for r in recs] + [shell]

    def close_ours(self):
        """Success only: close our panes newest first (bench and demos: the block), then the tab's shell, each
        after the idle/lock gate, the prompt gate and a fresh check that the pane is still ours. From the first
        close on, nothing but `quit` goes to the window."""
        self.closed_ours = True
        for pane, tab, check in self.own_close_order():
            self.input_gate()
            for attempt in range(6):  # a pane a closed `over` block hid comes back a moment after it
                lw = ls_json(self.window)
                if lw is None:
                    raise Stop("tern ls --window %s failed before close" % self.window)
                entry = pane_index(lw).get(pane)
                if entry is not None or not self.launcher or attempt == 5:
                    break
                sleep(0.5)
            if entry is None or entry[0] != self.session_id or entry[1] != tab or not check(entry[2]):
                raise Stop("pane %s is no longer verifiably ours; not closing it" % pane)
            self.prompt_gate()
            self.input_gate()  # again after the listing (and any retry wait), right before the close
            code, out, err = sh(["tern", "close", "--window", self.window, str(pane)])
            self.log("close", pane=pane, code=code, out=(out + err).strip()[:200])
            if code != 0:
                raise Stop("close of pane %s failed" % pane)
            if self.own_rec(pane) is not None:
                self.own_rec(pane)["closed"] = True
        return True

    def close_after_exit(self):
        """After our window process has exited: close, by exact id, our verified panes still listed under our
        window's key (newest first, then the shell), listing again before each (closing a block opened over
        another brings that one back). These are daemon-side closes of our own panes; nothing goes to a
        window. A key that no longer resolves or a pane not verifiably ours is left alone (the leftover check
        then reports it). Returns the closed ids."""
        closed = []
        for pane, tab, check in self.own_close_order():
            if pane is None:
                continue
            status, lw = ls_window(self.window)
            if lw is None:
                # gone: nothing listed under it to close; unknown: never close blind (the leftover check fails)
                self.log("close-after-exit", skipped="window key %r: %s" % (self.window, status))
                return closed
            index = pane_index(lw)
            if pane not in index:
                continue
            sid, tid, b = index[pane]
            if self.session_id is None or sid != self.session_id or tid != tab or not check(b):
                self.log("close-after-exit", pane=pane, skipped="not verifiably ours")
                continue
            code, out, err = sh(["tern", "close", "--window", self.window, str(pane)])
            self.log("close-after-exit", pane=pane, code=code, out=(out + err).strip()[:200])
            if code == 0:
                closed.append(pane)
                if self.own_rec(pane) is not None:
                    self.own_rec(pane)["closed"] = True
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
        """Bench and demos: `plunge-dev`. (Launcher mode unlinks id by id: `unlink_owned_all`.)"""
        code, out, err = sh(["tern", "plugin", "unlink", PLUGIN_ID], timeout=90)
        self.log("unlink", code=code, out=(out + err).strip()[:200])
        return code == 0

    # -- launcher mode: what the session owns, and stopping it

    def owned_links(self):
        """[(id, the link target it must have)]: exactly the ids this session may own, the launcher last."""
        out = []
        if self.game_id:
            out.append((self.game_id, os.path.join(self.games_dir, self.game_name, ".plunge", "build")))
        if DEMO_ID in self.link_tried:
            out.append((DEMO_ID, self.demo_pkg))
        if PLUGIN_ID in self.link_tried:
            out.append((PLUGIN_ID, self.pkg))
        return out

    def observe(self, pid, expected):
        """Record `pid` as observed when its link points at `expected` (this run's own package). Reads only;
        False when the target is missing, unreadable or elsewhere (callers stop the session on False)."""
        pdir = plugin_dir()
        try:
            target, _ = link_target(pdir, pid) if pdir is not None else (None, None)
        except OSError:
            target = None
        ok = target is not None and same_path(target, expected)
        self.log("link-observed", id=pid, target=target, expected=expected, ok=ok)
        if ok:
            self.observed.add(pid)
        return ok

    def observe_game(self):
        """For the measure, once the new game is open: its id linked to its own build in our games folder."""
        return self.observe(self.game_id, os.path.join(self.games_dir, self.game_name, ".plunge", "build"))

    def unlink_owned(self, pid, expected):
        """Unlink `pid` only when its link points at this run's own package; else leave it. Returns 'unlinked',
        'absent' or why it was left."""
        pdir = plugin_dir()
        if pdir is None:
            raise Stop("plugins folder unknown: %s not checked" % pid)
        target, kind = link_target(pdir, pid)
        if kind == "folder":
            why = "installed (not a link): left"
        elif target is None:
            cat = sh_json(["tern", "plugin", "list", "--json"])
            listed = isinstance(cat, dict) and any(isinstance(p, dict) and p.get("id") == pid
                                                   for p in cat.get("plugins") or [])
            why = "listed without a link: left" if listed else "absent"
        elif not same_path(target, expected):
            why = "linked to %s, not this run's %s: left" % (target, expected)
        else:
            self.observed.add(pid)  # its link pointed at this run's own package
            code, out, err = sh(["tern", "plugin", "unlink", pid], timeout=90)
            self.log("unlink", id=pid, code=code, out=(out + err).strip()[:200])
            if code != 0:
                raise Stop("unlink of %s failed (%s)" % (pid, code))
            return "unlinked"
        self.log("unlink", id=pid, skipped=why)
        return why

    def unlink_owned_all(self, tag="unlink"):
        """Each owned id in its own stage: one failure never skips the others (the launcher last)."""
        return {pid: self._stage("%s %s" % (tag, pid), (lambda p, e: lambda: self.unlink_owned(p, e))(pid, exp))
                for pid, exp in self.owned_links()}

    def link_after(self):
        """'absent', 'unknown' or what is still there: PLUGIN_ID (launcher mode: the ids this session owns; any
        other plunge-dev* id is recorded in `dev_not_ours`, never touched)."""
        if not self.launcher:
            return link_state()
        links = dev_links()
        if links is None:
            return "unknown"
        owned = {pid for pid, _ in self.owned_links()}
        self.dev_not_ours = sorted(links - owned)
        present = sorted(links & owned)
        return "absent" if not present else "present: " + ", ".join(present)

    def raise_barrier(self):
        """The frozen CLI's stop-all barrier in the session's PLUNGE_HOME: from now on its `new` and `play`
        refuse, nothing links, and its watchers exit (docs/cli.md, "Files and environment")."""
        path = os.path.join(self.plunge_home, "stop-all")
        with open(path, "w") as f:
            f.write("%s\n" % self.run_id)
        self.log("barrier", path=path)
        return path

    def frozen_bins(self):
        return {os.path.join(self.frozen, "bin", "plunge"), os.path.join(os.path.realpath(self.frozen), "bin", "plunge")}

    def interpreters(self):
        """The argv[0] a process started with this Python shows: sys.executable, its real path, and what `ps`
        shows for this very process (macOS's framework Python re-executes itself under another path)."""
        if self._interpreters is None:
            found = {sys.executable, os.path.realpath(sys.executable)}
            status, args = self.process_args(os.getpid())
            if status == "ok":
                found.add(args.split(" ")[0])
            self._interpreters = found
        return self._interpreters

    def process_args(self, pid):
        """('ok', args), ('gone', None) when `ps` finds no such process (exit 1, nothing printed), or
        ('failed', None) for anything else: a failed inspection is never taken for absence."""
        code, out, err = sh(["ps", "-p", str(pid), "-o", "args="])
        if code == 0 and out.strip():
            return "ok", out.strip()
        if code == 1 and not out.strip() and not err.strip():
            return "gone", None
        return "failed", None

    def judge(self, pid):
        """(kind, args): kind 'ours', 'ambiguous', 'unresolved' (inspection failed), or None (gone, or not about
        our frozen CLI)."""
        status, args = self.process_args(pid)
        if status == "failed":
            return "unresolved", None
        return self.classify(args), args

    def classify(self, args):
        """'ours' for exactly `<this Python> <frozen bin/plunge> <play|_watch|new|list> …` (play and _watch on a
        folder in our games folder, or `play --demo <demo>`); 'ambiguous' for any other command line naming our
        frozen CLI; None for the rest (or no command line)."""
        if args is None:
            return None
        bins = self.frozen_bins()
        if not any(b in args for b in bins):
            return None
        t = args.split(" ")
        if len(t) < 3 or t[0] not in self.interpreters() or t[1] not in bins or t[2] not in CLI_SUBCOMMANDS:
            return "ambiguous"
        if t[2] in ("play", "_watch"):
            games = os.path.realpath(self.games_dir) + os.sep
            on_ours = len(t) > 3 and os.path.realpath(t[3]).startswith(games)
            demo = t[2] == "play" and len(t) > 4 and t[3] == "--demo" and re.match(r"^[a-z]+$", t[4])
            if not (on_ours or demo):
                return "ambiguous"
        return "ours"

    def session_pids(self):
        """([(pid, args)] ours, [(pid, args)] ambiguous, [pid] unresolved): candidates from the watchers' pid files
        and `pgrep -f` on this run's frozen `bin/plunge`, each judged on its exact command line (`judge`)."""
        bins = self.frozen_bins()
        pids = set()
        try:
            names = os.listdir(self.games_dir)
        except OSError:
            names = []
        for n in names:
            try:
                with open(os.path.join(self.games_dir, n, ".plunge", "watch.pid")) as f:
                    pids.add(int(f.read().strip()))
            except (OSError, ValueError):
                pass
        for b in sorted(bins):
            code, out, _ = sh(["pgrep", "-f", b])
            if code not in (0, 1):
                raise Stop("pgrep failed")
            pids |= {int(x) for x in out.split() if x.isdigit()}
        ours, ambiguous, unresolved = [], [], []
        for pid in sorted(pids):
            if pid == os.getpid():
                continue
            kind, args = self.judge(pid)
            if kind == "ours":
                ours.append((pid, args))
            elif kind == "ambiguous":
                ambiguous.append((pid, args))
            elif kind == "unresolved":
                unresolved.append(pid)
        return ours, ambiguous, unresolved

    def stop_processes(self):
        """SIGTERM, then SIGKILL, every process of the frozen CLI still running after the barrier, each command
        line checked again right before its signal. Ambiguous command lines and candidates `ps` could not
        inspect are reported, never signalled. Returns {signalled, left, ambiguous, unresolved}."""
        signalled, ambiguous, unresolved = set(), {}, set()
        for sig in (signal.SIGTERM, signal.SIGKILL):
            ours, amb, unres = self.session_pids()
            ambiguous.update(amb)
            unresolved |= set(unres)
            if not ours:
                break
            for pid, _ in ours:
                kind, args = self.judge(pid)  # the same process, still ours, at the moment of the signal
                if kind != "ours":
                    if kind == "ambiguous":
                        ambiguous[pid] = args
                    elif kind == "unresolved":
                        unresolved.add(pid)
                    continue
                self.log("process-signal", pid=pid, sig=int(sig), args=args[:300])
                signalled.add(pid)
                try:
                    kill(pid, sig)
                except ProcessLookupError:
                    pass
            for _ in range(25):
                if not self.session_pids()[0]:
                    break
                sleep(0.2)
        ours, amb, unres = self.session_pids()
        ambiguous.update(amb)
        unresolved |= set(unres)
        left = [pid for pid, _ in ours]
        self.log("processes", signalled=sorted(signalled), left=left,
                 ambiguous={str(p): a[:300] for p, a in sorted(ambiguous.items())}, unresolved=sorted(unresolved))
        return {"signalled": sorted(signalled), "left": left, "ambiguous": sorted(ambiguous),
                "unresolved": sorted(unresolved)}

    def remove_plugin_data(self):
        """Remove the plugin data folders of the ids this session owns that did not exist before its first link;
        any other new plunge-dev* folder is left and reported. Returns {removed, not_ours}."""
        if self.data_before is None:
            self.log("plugin-data", skipped="no record from before the session")
            return {"removed": [], "not_ours": []}
        now = plugin_data_dirs()
        if now is None:
            raise Stop("plugin data folder unreadable after the session")
        removed, not_ours = [], []
        for name in sorted(now - self.data_before):
            path = os.path.join(TERN_PLUGIN_DATA, name)
            if name in self.observed and not os.path.islink(path) and os.path.isdir(path):
                shutil.rmtree(path)
                removed.append(name)
            else:
                not_ours.append(name)
        self.log("plugin-data", before=sorted(self.data_before), removed=removed, not_ours=not_ours)
        return {"removed": removed, "not_ours": not_ours}

    def ids_changed(self):
        """The default listing's session, tab and pane ids before and after, compared: ids gone that were there
        before, and new ids that are not ours. Reported, never repaired. None when the listing fails."""
        if self.before is None:
            return {"missing": [], "added": [], "skipped": "no listing from before the session"}
        d = ls_json()
        if d is None:
            return None
        before = {i for _, i in listing_ids(self.before) if isinstance(i, int)}
        after = {i for _, i in listing_ids(d) if isinstance(i, int)}
        ours = {i for _, i in self.created}
        return {"missing": sorted(before - after), "added": sorted(after - before - ours)}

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
        if self.launcher and self.link_pending:
            # first of all: the frozen CLI may start, build into a link or link nothing more
            facts["barrier"] = self._stage("barrier", self.raise_barrier)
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
        if self.launcher and self.link_pending:
            # each obligation in its own stage: one exception never skips the rest
            # no `plunge stop`: it would unlink by its own rules; every unlink is an exact-target stage below
            facts["processes"] = self._stage("stop-processes", self.stop_processes)
            facts["unlinked"] = self.unlink_owned_all()
            self._stage("recheck-wait", lambda: sleep(RECHECK_S))
            facts["processes_after"] = self._stage("recheck-processes", self.stop_processes)
            facts["unlinked_again"] = self.unlink_owned_all("recheck-unlink")
            facts["unlink_ok"] = all(v in ("unlinked", "absent") for v in facts["unlinked"].values())
        else:
            facts["unlink_ok"] = self._stage("unlink", self.unlink) if self.link_pending else None
        if self.sock_ours:
            if facts["window_exited"] is not False:
                self._stage("socket", lambda: os.path.lexists(self.sock) and os.remove(self.sock))
            elif os.path.lexists(self.sock):
                facts["socket_kept"] = self.sock  # its window may still be listening on it
        facts["link_after"] = self._stage("link-after", self.link_after) or "unknown"
        if self.launcher:
            facts["dev_ids_not_ours"] = self.dev_not_ours
        facts["leftover"] = self._stage("leftovers", self.leftovers)
        facts["ids_changed"] = self._stage("ids-after", self.ids_changed)
        if self.launcher and self.link_pending:
            # only once every id is unlinked and our window is gone: nothing may still write those folders
            if facts["link_after"] == "absent" and facts["window_exited"] is not False:
                facts["plugin_data_removed"] = self._stage("plugin-data", self.remove_plugin_data)
            else:
                facts["plugin_data_removed"] = None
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
        ids = "the session's plunge-dev ids" if self.launcher else PLUGIN_ID
        if self.link_pending:
            if not facts.get("unlink_ok") and facts.get("link_after") != "absent":
                needs_user.append("unlink of %s failed" % ids)
        if facts.get("link_after") != "absent":
            needs_user.append("%s link state after the session: %s" % (ids, facts.get("link_after")))
        if self.launcher and self.link_pending:
            p = facts.get("processes_after") if isinstance(facts.get("processes_after"), dict) else facts.get("processes")
            if not isinstance(p, dict):
                needs_user.append("check for the frozen CLI's processes failed")
            elif p.get("left"):
                needs_user.append("watchers still running: %s" % ", ".join(str(x) for x in p["left"]))
            amb = sorted(set((facts.get("processes") or {}).get("ambiguous") or []) |
                         set((facts.get("processes_after") or {}).get("ambiguous") or []))
            if amb:
                needs_user.append("processes naming the frozen CLI with unexpected command lines, left alone: %s"
                                  % ", ".join(str(x) for x in amb))
            unres = sorted(set((facts.get("processes") or {}).get("unresolved") or []) |
                           set((facts.get("processes_after") or {}).get("unresolved") or []))
            if unres:
                needs_user.append("candidate processes `ps` could not inspect, left alone: %s"
                                  % ", ".join(str(x) for x in unres))
            again = [pid for pid, v in (facts.get("unlinked_again") or {}).items() if v == "unlinked"]
            if again:
                needs_user.append("relinked after the cleanup (unlinked again): %s" % ", ".join(again))
            if facts.get("dev_ids_not_ours"):
                needs_user.append("plunge-dev ids this session does not own, left alone: %s"
                                  % ", ".join(facts["dev_ids_not_ours"]))
            data = facts.get("plugin_data_removed")
            if isinstance(data, dict) and data.get("not_ours"):
                needs_user.append("plugin data folders this session does not own, left alone: %s"
                                  % ", ".join(data["not_ours"]))
        changed = facts.get("ids_changed")
        if changed is None:
            needs_user.append("before/after id comparison failed (tern ls)")
        elif changed["missing"] or changed["added"]:
            needs_user.append("ids changed outside the session: gone %s, new %s" % (changed["missing"], changed["added"]))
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
        if self.launcher:
            self.report["own_panes"] = self.own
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
    ap.add_argument("--game", default="bench", choices=sorted(GAME_GAIN) + [LAUNCHER])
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
            print("[live] live session quota used up (%d)" % quota.cap(quota.load()))
            return EXIT_QUOTA
        s = Session(args, live_dir, quota, root)
        try:
            s.prepare()
        except (Stop, OSError, ValueError) as e:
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
        notify("Opening a Plunge test window for about %d minutes. Please click nothing in it."
               % (5 if s.launcher else 2))
        return s.execute()
    finally:
        lock.close()


if __name__ == "__main__":
    sys.exit(main())
