"""Unit tests for tools/live/live.py with every external command faked (no Tern, no ioreg, no window).

    python3 -m unittest tools/live/test_live.py
"""
import importlib.util
import json
import os
import plistlib
import re
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import live  # noqa: E402

def _load(name):
    spec = importlib.util.spec_from_file_location(name + "_measure", os.path.join(HERE, "measures", name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


clock_measure = _load("clock")
demo_measure = _load("demo")
TITLES = {"bench": "Plunge Bench", "dungeon": "Plunge Dungeon", "platformer": "Plunge Platformer"}

USER_SESSION = {"id": 10, "name": "Remote Box", "shown": True, "parked": [],
                "tabs": [{"id": 11, "shown": True, "blocks": [{"id": 3 * 2 ** 44 + 5, "program": "/bin/zsh"}]}]}


class FakeProc:
    def __init__(self, world, pid):
        self.world = world
        self.pid = pid
        self.returncode = None

    def poll(self):
        return self.returncode

    def terminate(self):
        self.world.calls.append(("terminate", self.pid))
        if not self.world.stubborn:
            self.returncode = -15
            self.world.alive = False

    def kill(self):
        self.world.calls.append(("kill", self.pid))
        if not self.world.stubborn:
            self.returncode = -9
            self.world.alive = False


class World:
    """A fake Tern daemon, window and macOS probes. Tests tweak attributes and hooks before running."""

    def __init__(self, tmp):
        self.tmp = tmp
        self.calls = []
        self.notes = []
        self.t = 1000.0
        self.idle = 400.0
        self.idle_after_open = None  # idle once our block is open (the user comes back)
        self.locked = False
        self.lock_probe_code = 0
        self.idle_probe_code = 0
        self.app = [671]
        self.plugins = os.path.join(tmp, "plugins")
        os.makedirs(self.plugins)
        self.linked = False
        self.link_result = None  # (code, out) override; the link still takes effect
        self.raise_on = {}  # command key -> exception to raise
        self.fail_ctl = set()
        self.prompt_at_launch = False
        self.extra_window_pids = []
        self.block_program = "plunge-dev.bench"
        self.block_in_user_session = False
        self.ls_after_fails = False
        self.lose_focus_after = None  # a control verb after which the user's pane has focus
        self.display_code, self.display_out = 0, "0\n"
        self.woke_at = None  # caffeinate resets the idle time; it then climbs with the clock
        self.touch_after_wake = False  # someone uses the machine right after our wake
        self.touch_at_after_wake = None  # seconds after the wake when someone touches it once
        self.stubborn = False  # the window process ignores quit, terminate and kill
        self.signal_in_launch = None  # a signal delivered while the process is being created
        self.key_gone_after_quit = False  # our window's key stops resolving once it has exited
        self.window_ls_after_quit = None  # 'timeout', 'malformed' or 'other-key': `ls --window 3` fails oddly
        self.game = "bench"
        self.helper_gain = None  # a build that ignores --max-gain writes this instead
        self.shell_moves_after_quit = False  # our shell pane no longer looks like ours after the exit
        self.lock_after_wake = False
        self.socket_never = False  # the window never answers on its socket
        self.interrupt_in_startup = False  # Ctrl-C while we wait for the socket
        self.extra_local_pane = False  # a third local pane shows up in our window with the block
        self.shell_vanishes = False  # our shell's tab is gone once the block opens
        self.prompt_before_close = False  # a prompt line lands after the last check, before the closes
        self.user_sessions = [USER_SESSION]  # what the default window lists besides what we left detached
        self._armed = False
        self.logf = None
        self.proc = None
        self.alive = False
        self.ours = []  # our window's sessions
        self.detached = []
        self.focused = None
        self.palette = False
        self.sock = None
        self.rundir = None

    # -- seams
    def sleep(self, s):
        self.t += s
        if self.interrupt_in_startup and self.proc is not None and self.proc.returncode is None:
            self.interrupt_in_startup = False
            raise KeyboardInterrupt()

    def now(self):
        return self.t

    def socket_ready(self, path):
        return self.alive and path == self.sock and not self.socket_never

    def launch(self, cmd, log_path, env):
        self.calls.append(("launch",) + tuple(cmd))
        assert cmd[:2] == ["tern", "--control"]
        self.sock, self.rundir = cmd[2], cmd[3]
        open(self.sock, "w").close()  # stands in for the window's socket file
        if self.signal_in_launch is not None:
            os.kill(os.getpid(), self.signal_in_launch)
        os.makedirs(env["STENCIL_LOG_DIR"], exist_ok=True)
        self.logf = os.path.join(env["STENCIL_LOG_DIR"], "tern.log")
        with open(self.logf, "w") as f:
            f.write("window started\n")
            if self.prompt_at_launch:
                f.write("offering tool install for zsh\n")
        self.alive = True
        self.proc = FakeProc(self, 900)
        self.ours = [{"id": 100, "name": "Default", "shown": True, "parked": [],
                      "tabs": [{"id": 101, "shown": True,
                                "blocks": [{"id": 102, "cwd": self.rundir, "program": "/bin/zsh", "focused": True}]}]}]
        self.focused = 102
        return self.proc

    # -- the fake world's view
    def _label(self):
        for s in self.ours + [USER_SESSION]:
            for t in s["tabs"]:
                for b in t["blocks"]:
                    if b["id"] == self.focused:
                        return b.get("title") or os.path.basename(b.get("cwd") or "")
        return None

    def _state(self):
        label = self._label()
        return {"ok": True, "tabs": [{"title": label, "active": True}], "palette": self.palette,
                "focused": {"id": self.focused, "label": label, "cwd": self.rundir}}

    def _quit(self):
        if self.stubborn:
            return
        self.alive = False
        self.proc.returncode = 0
        # as seen live: the closed window's sessions stay parked in the daemon under its key
        if self.key_gone_after_quit:
            self.detached = [s for s in self.ours if s["tabs"]]
            self.ours = []
        if self.shell_moves_after_quit:
            for s in self.ours:
                for t in s["tabs"]:
                    for b in t["blocks"]:
                        if b["id"] == 102:
                            b["cwd"] = "/elsewhere"

    def _close(self, pane):
        for s in self.ours:
            for t in s["tabs"]:
                t["blocks"] = [b for b in t["blocks"] if b["id"] != pane]
            s["tabs"] = [t for t in s["tabs"] if t["blocks"]]
        self.ours = [s for s in self.ours if s["tabs"]]

    def _open_block(self):
        program = self.block_program if self.game == "bench" else "plunge-dev." + self.game
        block = {"id": 104, "program": program, "title": TITLES[self.game], "focused": True}
        if self.block_in_user_session:
            USER_TAB = json.loads(json.dumps(USER_SESSION))
            USER_TAB["tabs"][0]["blocks"].append(block)
            self.ours.append(USER_TAB)
        else:
            self.ours[0]["tabs"].append({"id": 103, "shown": True, "blocks": [block]})
        if self.extra_local_pane:
            self.ours[0]["tabs"][0]["blocks"].append({"id": 105, "cwd": "/somewhere", "program": "/bin/zsh"})
        if self.shell_vanishes:
            self.ours[0]["tabs"] = self.ours[0]["tabs"][1:]
        self.focused = 104
        if self.idle_after_open is not None:
            self.idle = self.idle_after_open
            self.woke_at = None

    def _build(self, cmd):
        self.game = cmd[2]
        out = cmd[cmd.index("--out") + 1]
        gain = cmd[cmd.index("--max-gain") + 1]
        os.makedirs(os.path.join(out, "bin"))
        os.makedirs(os.path.join(out, "tests"))
        with open(os.path.join(out, "plugin.toml"), "w") as f:
            f.write('# Generated by tools/build.py\nid = "%s"\nname = "X"\n\n[[blocks]]\nid = "%s"\ntitle = "%s"\n'
                    % (self.game, self.game, TITLES[self.game]))
        with open(os.path.join(out, "host.luau"), "w") as f:
            f.write('local HELPER_ARGS: { string } = { "--max-gain", "%s" } -- plunge:helper\n'
                    % (self.helper_gain or gain))
        open(os.path.join(out, "bin", "plunge-helper"), "w").close()
        return 0, "", ""

    def sh(self, cmd, timeout=30, env=None):
        self.calls.append(tuple(cmd))
        key = " ".join(cmd[:3]) if cmd[0] == "tern" and cmd[1] != "ctl" else (
            "ctl " + cmd[4] if cmd[:2] == ["tern", "ctl"] else cmd[0])
        if key in self.raise_on:
            raise self.raise_on[key]
        if cmd[0] == sys.executable and cmd[1] == "-c":
            return self.display_code, self.display_out, ""
        if cmd[0] == sys.executable:
            return self._build(cmd)
        if cmd[0] == "ioreg":
            if cmd[1:3] == ["-c", "IOHIDSystem"]:
                idle = self.idle
                if self.woke_at is not None:
                    idle = 3.0 if self.touch_after_wake else self.t - self.woke_at
                    if self.touch_at_after_wake is not None and idle > self.touch_at_after_wake:
                        idle -= self.touch_at_after_wake  # reset by a touch, then climbing again
                return self.idle_probe_code, '  | "HIDIdleTime" = %d\n' % int(idle * 1e9), ""
            if cmd[1:3] == ["-n", "Root"]:
                user = {"kCGSSessionOnConsoleKey": True}
                if self.locked:
                    user["CGSSessionScreenIsLocked"] = True
                d = {"IOConsoleLocked": False, "IOConsoleUsers": [user]}
                return self.lock_probe_code, plistlib.dumps(d).decode(), ""
            raise AssertionError("unexpected ioreg %r" % (cmd,))
        if cmd[0] == "caffeinate":
            self.t += 5
            self.woke_at = self.t
            self.display_out = "0\n"
            if self.lock_after_wake:
                self.locked = True
            return 0, "", ""
        if cmd[0] == "osascript":
            self.notes.append(cmd[2])
            return 0, "", ""
        if cmd[0] == "pgrep":
            if cmd[1] == "-xf":
                return (0 if self.app else 1), "".join("%d\n" % p for p in self.app), ""
            pids = ([900] if self.alive else []) + self.extra_window_pids
            return (0 if pids else 1), "".join("%d\n" % p for p in pids), ""
        assert cmd[0] == "tern", cmd
        if cmd[1] == "ls":
            if "--window" in cmd:
                if self.proc is None or (not self.alive and self.key_gone_after_quit):
                    return 1, "", "tern: no window has key 3; window keys: , 5\n"
                if not self.alive and self.window_ls_after_quit == "timeout":
                    return 124, "", "timed out after 30s: tern ls --json --window 3"
                if not self.alive and self.window_ls_after_quit == "malformed":
                    return 0, '{"sessions": [', ""
                if not self.alive and self.window_ls_after_quit == "other-key":
                    return 1, "", "tern: no window has key 31; window keys: 31\n"
                if self._armed:
                    self._armed = False
                    with open(self.logf, "a") as f:
                        f.write("keychain access requested\n")
                return 0, json.dumps({"sessions": self.ours, "detached": []}), ""
            if self.ls_after_fails and self.proc is not None and not self.alive:
                return 1, "", "daemon gone"
            return 0, json.dumps({"sessions": self.user_sessions, "detached": self.detached}), ""
        if cmd[1] == "inspect":
            clients = [{"kind": "window", "window": "", "conn": 1}, {"kind": "cli", "window": "", "conn": 50}]
            if self.alive:
                clients.append({"kind": "window", "window": "3", "conn": 7})
            return 0, json.dumps({"clients": clients}), ""
        if cmd[1] == "plugin":
            verb = cmd[2]
            if verb == "dir":
                return 0, json.dumps({"dir": self.plugins}), ""
            if verb == "list":
                plugins = [{"id": "plunge-dev"}] if self.linked else []
                return 0, json.dumps({"plugins": plugins, "problems": []}), ""
            if verb == "link":
                self.linked = True
                with open(os.path.join(self.plugins, "plunge-dev.path"), "w") as f:
                    f.write(cmd[3] + "\n")
                return self.link_result or (0, "linked plunge-dev 0.1.0 \u2192 %s\n" % cmd[3], "")
            if verb == "unlink":
                if not self.linked:
                    return 1, "", "tern plugin: no plugin plunge-dev"
                self.linked = False
                os.remove(os.path.join(self.plugins, "plunge-dev.path"))
                return 0, "unlinked plunge-dev\n", ""
        if cmd[1] == "close":
            self._close(int(cmd[4]))
            return 0, "", ""
        if cmd[1] == "ctl":
            assert cmd[2:4] == ["--control", self.sock], cmd
            if not self.alive:
                return 1, "", "connection refused"
            verb = cmd[4]
            if verb in self.fail_ctl:
                return 1, '{"ok":false,"error":"nope"}', ""
            if verb == "state":
                return 0, json.dumps(self._state()), ""
            if verb == "quit":
                self._quit()
                return 0, '{"ok":true}', ""
            if verb == "palette":
                self.palette = True
            if verb == "key" and cmd[5] == "Enter" and self.palette:
                self.palette = False
                self._open_block()
            if verb == "tree":
                return 0, json.dumps({"ok": True, "nodes": [{"text": "tick=1 every=1 upd=1 sim=1 host=1 stale-n=4"}]}), ""
            if verb == self.lose_focus_after:
                self.focused = USER_SESSION["tabs"][0]["blocks"][0]["id"]
            if verb == "resize" and self.prompt_before_close:
                self._armed = True
            return 0, '{"ok":true}', ""
        raise AssertionError("unexpected command %r" % (cmd,))

    # -- assertions' helpers
    def ctl_verbs(self):
        return [c[4] for c in self.calls if c[:2] == ("tern", "ctl")]

    def closes(self):
        return [c for c in self.calls if c[:2] == ("tern", "close")]

    def index(self, call):
        return self.calls.index(call)


class LiveTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="plunge-live-test-")
        self.root = os.path.join(self.tmp, "root")
        os.makedirs(os.path.join(self.root, "tools", "live", "measures"))
        self.live_dir = os.path.join(self.root, "out", "live")
        self.w = World(self.tmp)
        self.saved = {k: getattr(live, k) for k in ("sh", "launch", "socket_ready", "sleep", "clock", "SOCK_DIR")}
        live.sh = self.w.sh
        live.launch = self.w.launch
        live.socket_ready = self.w.socket_ready
        live.sleep = self.w.sleep
        live.clock = self.w.now
        live.SOCK_DIR = os.path.join(self.tmp, "socks")
        os.makedirs(live.SOCK_DIR)
        self.addCleanup(self.restore)

    def restore(self):
        for k, v in self.saved.items():
            setattr(live, k, v)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def measure(self, name, body):
        with open(os.path.join(self.root, "tools", "live", "measures", name + ".py"), "w") as f:
            f.write(body)

    def run_live(self, *extra):
        argv = ["--game", "bench", "--block", "Plunge Bench"] + list(extra)
        devnull = open(os.devnull, "w")
        self.addCleanup(devnull.close)
        old = sys.stdout
        sys.stdout = devnull
        try:
            return live.main(argv, live_dir=self.live_dir, root=self.root)
        finally:
            sys.stdout = old

    def report(self):
        runs = [d for d in os.listdir(self.live_dir) if os.path.isdir(os.path.join(self.live_dir, d))]
        self.assertEqual(len(runs), 1)
        with open(os.path.join(self.live_dir, runs[0], "report.json")) as f:
            return json.load(f)

    def quota_used(self):
        path = os.path.join(self.live_dir, "quota.json")
        if not os.path.exists(path):
            return 0
        with open(path) as f:
            return json.load(f)["used"]

    def assert_abort_path(self):
        """Abort: nothing closed while the window runs, nothing but quit after the stop, after its exit closes
        only of our own pane ids, unlinked, quota counted."""
        quit_call = ("tern", "ctl", "--control", self.w.sock, "quit")
        self.assertIn(quit_call, self.w.calls)
        quit_at = self.w.index(quit_call)
        self.assertEqual([c for c in self.w.calls[:quit_at] if c[:2] == ("tern", "close")], [])
        self.assertTrue({c[4] for c in self.w.closes()} <= {"102", "104"})
        self.assertIn("quit", self.w.ctl_verbs())
        quit_at = self.w.ctl_verbs().index("quit")
        self.assertEqual(self.w.ctl_verbs()[quit_at:], ["quit"])
        self.assertFalse(self.w.linked)
        self.assertEqual(self.quota_used(), 1)

    # -- the start gate

    def test_gate_stays_closed_on_failed_probes_and_postpones_without_counting(self):
        for setup, why in ((lambda w: setattr(w, "idle_probe_code", 1), "idle probe failed"),
                           (lambda w: setattr(w, "lock_probe_code", 1), "screen unknown"),
                           (lambda w: setattr(w, "locked", True), "screen locked"),
                           (lambda w: setattr(w, "idle", 120.0), "user active"),
                           (lambda w: setattr(w, "display_code", 1), "display probe failed")):
            w = World(self.tmp + "/" + why.replace(" ", "-"))
            setup(w)
            live.sh, live.sleep, live.clock = w.sh, w.sleep, w.now
            ok, reason = live.start_gate()
            self.assertFalse(ok)
            self.assertIn(why, reason)
            self.assertFalse(any(c[0] == "caffeinate" for c in w.calls))
        live.sh, live.sleep, live.clock = self.w.sh, self.w.sleep, self.w.now
        self.w.locked = True
        self.assertEqual(self.run_live("--wait", "600"), live.EXIT_POSTPONED)
        self.assertEqual(self.quota_used(), 0)
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") for c in self.w.calls))
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))
        self.assertGreaterEqual(self.w.t - 1000.0, 540)  # waited, re-checking every 60 s

    # -- waking a sleeping display

    def test_woken_display_waits_for_idle_to_recover_before_any_command(self):
        self.w.display_out = "1\n"
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_OK)
        wake = self.w.index(("caffeinate", "-u", "-t", "5"))
        first_tern = min(i for i, c in enumerate(self.w.calls) if c[0] in ("tern", "launch"))
        self.assertLess(wake, first_tern)
        self.assertGreaterEqual(self.w.t - self.w.woke_at, 65)
        self.assertEqual(self.report()["result"], "ok")

    def test_wake_followed_by_a_touch_or_a_lock_postpones_without_counting(self):
        for flag in ("touch_after_wake", "lock_after_wake"):
            with self.subTest(flag=flag):
                self.tearDown_world()
                self.w.display_out = "1\n"
                setattr(self.w, flag, True)
                self.assertEqual(self.run_live(), live.EXIT_POSTPONED)
                self.assertIn(("caffeinate", "-u", "-t", "5"), self.w.calls)
                self.assertFalse(any(c[0] in ("tern", "launch") for c in self.w.calls))
                self.assertEqual(self.quota_used(), 0)

    def test_idle_lower_than_the_time_since_the_wake_is_real_input(self):
        self.w.display_out = "1\n"
        self.w.touch_at_after_wake = 20  # idle resets 20 s after the wake, then climbs past 65 s in time
        self.assertEqual(self.run_live("--wait", "0"), live.EXIT_POSTPONED)
        self.assertIn("input after the wake", self.report()["result"])
        self.assertFalse(any(c[0] in ("tern", "launch") for c in self.w.calls))
        self.assertEqual(self.quota_used(), 0)

    def test_input_one_second_after_the_wake_postpones(self):
        self.w.display_out = "1\n"
        self.w.touch_at_after_wake = 1  # idle stays 1 s behind the time since the wake
        self.assertEqual(self.run_live("--wait", "0"), live.EXIT_POSTPONED)
        self.assertIn("input after the wake", self.report()["result"])
        self.assertFalse(any(c[0] in ("tern", "launch") for c in self.w.calls))
        self.assertEqual(self.quota_used(), 0)

    def test_no_idle_exemption_after_a_wake_during_the_session(self):
        self.w.display_out = "1\n"
        self.w.idle_after_open = 59.0
        self.measure("keys", "def measure(s):\n    s.ctl('key', '1')\n    return {}\n")
        self.assertEqual(self.run_live("--measure", "keys", "--size", ""), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertIn("user back", self.report()["result"])

    # -- a clean run

    def test_success_closes_only_its_verified_panes_then_quits_and_unlinks(self):
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_OK)
        r = self.report()
        self.assertEqual(r["result"], "ok")
        closes = self.w.closes()
        self.assertEqual(closes, [("tern", "close", "--window", "3", "104"), ("tern", "close", "--window", "3", "102")])
        quit_at = self.w.index(("tern", "ctl", "--control", self.w.sock, "quit"))
        self.assertLess(self.w.index(closes[-1]), quit_at)
        self.assertLess(quit_at, self.w.index(("tern", "plugin", "unlink", "plunge-dev")))
        self.assertEqual(self.w.ctl_verbs()[-1], "quit")
        self.assertEqual(sorted(r["facts"]["leftover"]), [])
        self.assertFalse(self.w.linked)
        self.assertEqual(self.quota_used(), 1)
        self.assertEqual(self.w.notes[-1].count("Opening a Plunge test window"), 1)
        # the frozen package: tests dropped, id replaced, gain capped
        pkg = os.path.join(self.live_dir, r["run"], "pkg")
        self.assertFalse(os.path.exists(os.path.join(pkg, "tests")))
        with open(os.path.join(pkg, "plugin.toml")) as f:
            self.assertIn('id = "plunge-dev"', f.read())
        build = [c for c in self.w.calls if c[0] == sys.executable][0]
        self.assertEqual(build[build.index("--max-gain") + 1], "0.2")

    # -- abort paths

    def test_prompt_line_aborts_with_only_quit(self):
        self.w.prompt_at_launch = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertNotIn("palette", self.w.ctl_verbs())
        r = self.report()
        self.assertIn("prompt line", r["result"])
        # after the exit our verified shell is closed by id under our key; nothing is left
        self.assertEqual(self.w.closes(), [("tern", "close", "--window", "3", "102")])
        self.assertEqual(r["facts"]["leftover"], [])
        self.assertEqual(r["needs_user"], [])

    def test_abort_closes_our_verified_panes_after_the_exit_block_first(self):
        self.w.idle_after_open = 10.0
        self.measure("keys", "def measure(s):\n    s.ctl('key', '1')\n    return {}\n")
        self.assertEqual(self.run_live("--measure", "keys", "--size", ""), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertEqual([c[4] for c in self.w.closes()], ["104", "102"])
        exit_check = max(i for i, c in enumerate(self.w.calls) if c[:2] == ("pgrep", "-f"))
        self.assertLess(exit_check, self.w.index(self.w.closes()[0]))
        r = self.report()
        self.assertEqual(r["facts"]["leftover"], [])
        self.assertEqual(r["needs_user"], [])

    def test_abort_leaves_panes_when_the_key_is_gone_or_they_are_not_verifiably_ours(self):
        for flag, left in (("key_gone_after_quit", "pane:102"), ("shell_moves_after_quit", "pane:102")):
            with self.subTest(flag=flag):
                self.tearDown_world()
                setattr(self.w, flag, True)
                self.w.prompt_at_launch = True
                self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
                self.assertEqual(self.w.closes(), [])
                r = self.report()
                self.assertIn(left, r["facts"]["leftover"])
                self.assertIn("Needs the user", r["progress_line"])
                self.assertTrue(any("left something behind" in n for n in self.w.notes))

    def test_window_listing_failures_are_unknown_not_gone(self):
        for mode in ("timeout", "malformed", "other-key"):
            with self.subTest(mode=mode):
                self.tearDown_world()
                self.w.window_ls_after_quit = mode
                self.w.prompt_at_launch = True
                self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
                self.assertEqual(self.w.closes(), [])  # never closed blind
                r = self.report()
                self.assertIsNone(r["facts"]["leftover"])
                self.assertIn("leftover check failed (tern ls)", r["needs_user"])
                self.assertTrue(any("left something behind" in n for n in self.w.notes))

    def test_the_exact_no_window_answer_counts_as_gone(self):
        self.w.key_gone_after_quit = True
        self.w.prompt_at_launch = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertEqual(self.w.closes(), [])
        r = self.report()
        # the listing is known: what the daemon kept (detached here) is reported as ours, not as unknown
        self.assertIsNotNone(r["facts"]["leftover"])
        self.assertIn("pane:102", r["facts"]["leftover"])
        self.assertNotIn("leftover check failed (tern ls)", r["needs_user"])
        self.assertEqual(live.ls_window("4")[0], "unknown")  # a world where key 4 lists fine is not 'gone'

    def test_user_coming_back_mid_measure_aborts_before_the_next_input(self):
        self.w.idle_after_open = 59.0  # any idle under 60 s is the user, whatever happened before
        self.measure("keys", "def measure(s):\n    s.ctl('key', '1')\n    return {}\n")
        self.assertEqual(self.run_live("--measure", "keys", "--size", ""), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertNotIn("key 1", [" ".join(c[4:]) for c in self.w.calls if c[:2] == ("tern", "ctl")])
        self.assertIn("user back", self.report()["result"])

    def test_failed_control_command_aborts(self):
        self.w.fail_ctl = {"click"}
        self.measure("clicks", "def measure(s):\n    s.ctl('click', '.pl-game')\n    s.ctl('key', '1')\n    return {}\n")
        self.assertEqual(self.run_live("--measure", "clicks", "--size", ""), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertNotIn(("key", "1"), [c[4:] for c in self.w.calls if c[:2] == ("tern", "ctl")])

    def test_focus_lost_mid_measure_aborts_before_the_next_command(self):
        self.w.lose_focus_after = "perf"
        self.measure("refocus", "def measure(s):\n    s.ctl('perf', 'on')\n    s.ctl('key', '1')\n    return {}\n")
        self.assertEqual(self.run_live("--measure", "refocus", "--size", ""), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertNotIn(("key", "1"), [c[4:] for c in self.w.calls if c[:2] == ("tern", "ctl")])
        self.assertIn("is not ours", self.report()["result"])

    def test_exception_and_interrupt_in_the_measure_take_the_abort_path(self):
        for body in ("def measure(s):\n    raise ValueError('boom')\n",
                     "def measure(s):\n    raise KeyboardInterrupt()\n"):
            with self.subTest(body=body):
                self.tearDown_world()
                self.measure("bad", body)
                self.assertEqual(self.run_live("--measure", "bad", "--size", ""), live.EXIT_FAILED)
                self.assert_abort_path()

    def tearDown_world(self):
        shutil.rmtree(self.live_dir, ignore_errors=True)
        shutil.rmtree(self.w.plugins, ignore_errors=True)
        self.w = World(tempfile.mkdtemp(dir=self.tmp))
        live.sh, live.launch, live.socket_ready = self.w.sh, self.w.launch, self.w.socket_ready
        live.sleep, live.clock = self.w.sleep, self.w.now

    # -- ownership

    def test_foreign_or_misidentified_blocks_are_rejected_and_never_closed(self):
        for setup, why in ((lambda w: setattr(w, "block_program", "plunge-dev-other.bench"), "not this run's"),
                           (lambda w: setattr(w, "block_in_user_session", True), "not this run's")):
            with self.subTest(why=why):
                self.tearDown_world()
                setup(self.w)
                self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
                self.assert_abort_path()
                r = self.report()
                self.assertIn(why, r["result"])
                self.assertNotIn("pane:104", r["facts"]["leftover"])  # never recorded as ours

    def test_block_must_leave_exactly_our_two_local_panes(self):
        for flag in ("extra_local_pane", "shell_vanishes"):
            with self.subTest(flag=flag):
                self.tearDown_world()
                setattr(self.w, flag, True)
                self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
                self.assert_abort_path()
                self.assertNotIn("resize", self.w.ctl_verbs())
                self.assertIn("not exactly our shell and block", self.report()["result"])

    def test_prompt_line_before_the_closes_stops_them(self):
        self.w.prompt_before_close = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assert_abort_path()
        r = self.report()
        self.assertIn("prompt line", r["result"])
        self.assertIn("close_failed", r["facts"])

    def test_interrupt_before_the_socket_terminates_our_process_without_quit(self):
        self.w.socket_never = True
        self.w.interrupt_in_startup = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertNotIn("quit", self.w.ctl_verbs())
        self.assertIn(("terminate", 900), self.w.calls)
        self.assertFalse(self.w.linked)
        r = self.report()
        self.assertIn("interrupted", r["result"])
        self.assertTrue(r["facts"]["window_exited"])

    def test_signal_during_process_creation_still_records_and_stops_the_process(self):
        import signal
        self.w.signal_in_launch = signal.SIGINT
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn(("terminate", 900), self.w.calls)
        self.assertNotIn("quit", self.w.ctl_verbs())
        r = self.report()
        self.assertIn("interrupted", r["result"])
        self.assertTrue(r["facts"]["window_exited"])
        self.assertFalse(os.path.exists(self.w.sock))

    def test_failed_quit_terminates_our_child_then_removes_the_socket(self):
        self.w.prompt_at_launch = True
        self.w.fail_ctl = {"quit"}
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn(("terminate", 900), self.w.calls)
        r = self.report()
        self.assertTrue(r["facts"]["window_exited"])
        self.assertFalse(os.path.exists(self.w.sock))
        self.assertIn("quit failed", r["result"])

    def test_window_that_will_not_exit_keeps_its_socket_and_needs_the_user(self):
        self.w.prompt_at_launch = True
        self.w.stubborn = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn(("kill", 900), self.w.calls)
        self.assertTrue(os.path.exists(self.w.sock))
        r = self.report()
        self.assertFalse(r["facts"]["window_exited"])
        self.assertTrue(any("socket" in n and "kept" in n for n in r["needs_user"]))
        self.assertIn("Needs the user", r["progress_line"])

    def test_socket_that_never_appears_terminates_our_process(self):
        self.w.socket_never = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertEqual(self.w.ctl_verbs(), [])
        self.assertIn(("terminate", 900), self.w.calls)
        self.assertIn("did not appear", self.report()["result"])

    def test_a_socket_path_someone_else_holds_is_left_alone(self):
        orig = live.link_state

        def link_state_and_squat():
            run = [d for d in os.listdir(self.live_dir) if os.path.isdir(os.path.join(self.live_dir, d))][0]
            open(os.path.join(live.SOCK_DIR, "tern-plunge-live-%s.sock" % run), "w").close()
            return orig()
        live.link_state = link_state_and_squat
        self.addCleanup(setattr, live, "link_state", orig)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn("already exists", self.report()["result"])
        self.assertEqual(len(os.listdir(live.SOCK_DIR)), 1)  # still there
        self.assertFalse(any(c[0] == "launch" or c[:2] == ("tern", "ctl") for c in self.w.calls))
        self.assertEqual(self.quota_used(), 0)

    def test_first_state_must_be_our_tab(self):
        orig = self.w.launch

        def launch_into_user_pane(cmd, log_path, env):
            p = orig(cmd, log_path, env)
            self.w.focused = USER_SESSION["tabs"][0]["blocks"][0]["id"]
            return p
        live.launch = launch_into_user_pane
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertEqual(self.w.ctl_verbs(), ["state", "quit"])
        # nothing was recorded as ours, yet the tab left in the run directory is still reported
        self.assertTrue(any("pane:102" in n for n in self.report()["needs_user"]))

    def test_a_second_window_process_aborts(self):
        self.w.extra_window_pids = [901]
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assert_abort_path()
        self.assertEqual(self.w.ctl_verbs(), ["quit"])

    # -- the link

    def test_link_that_reports_failure_but_took_effect_is_unlinked(self):
        self.w.link_result = (124, "", "timed out")
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertFalse(self.w.linked)
        self.assertIn(("tern", "plugin", "unlink", "plunge-dev"), self.w.calls)
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))

    def test_interrupt_during_link_still_unlinks(self):
        def interrupted_link(cmd, timeout=30, env=None):
            if cmd[:3] == ["tern", "plugin", "link"]:
                World.sh(self.w, cmd, timeout, env)  # the link lands, then the interrupt arrives
                raise KeyboardInterrupt()
            return World.sh(self.w, cmd, timeout, env)
        live.sh = interrupted_link
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertFalse(self.w.linked)
        self.assertIn("interrupted", self.report()["result"])

    def test_existing_link_aborts_before_linking_or_counting(self):
        open(os.path.join(self.w.plugins, "plunge-dev.path"), "w").close()
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") for c in self.w.calls))
        self.assertFalse(any(c[:3] == ("tern", "plugin", "unlink") for c in self.w.calls))
        self.assertEqual(self.quota_used(), 0)
        self.assertIn("already linked", self.report()["result"])

    # -- quota and lock

    def test_quota_is_enforced_and_reserved_per_session(self):
        os.makedirs(self.live_dir)
        with open(os.path.join(self.live_dir, "quota.json"), "w") as f:
            json.dump({"max": 8, "used": 7, "sessions": [], "firstJob": {"max": 20, "used": 5}}, f)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_OK)
        self.assertEqual(self.quota_used(), 8)
        calls = len(self.w.calls)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_QUOTA)
        self.assertEqual(len(self.w.calls), calls)  # nothing ran
        with open(os.path.join(self.live_dir, "quota.json")) as f:
            self.assertEqual(json.load(f)["firstJob"], {"max": 20, "used": 5})  # the first job's record is kept

    def test_quota_never_exceeds_8_whatever_the_file_says(self):
        os.makedirs(self.live_dir)
        with open(os.path.join(self.live_dir, "quota.json"), "w") as f:
            json.dump({"max": 20, "used": 8, "sessions": []}, f)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_QUOTA)
        self.assertEqual(self.w.calls, [])
        with open(os.path.join(self.live_dir, "quota.json"), "w") as f:
            json.dump({"max": 3, "used": 3, "sessions": []}, f)  # a lower max in the file wins
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_QUOTA)
        with open(os.path.join(self.live_dir, "quota.json"), "w") as f:
            json.dump({"max": 20, "used": 7, "sessions": []}, f)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_OK)
        with open(os.path.join(self.live_dir, "quota.json")) as f:
            self.assertEqual(json.load(f)["max"], 8)

    def test_quota_without_its_file_counts_the_session_log(self):
        os.makedirs(self.live_dir)
        with open(os.path.join(self.live_dir, "sessions.log"), "w") as f:
            f.write("a bench clock ok\n" * 20)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_QUOTA)

    def test_held_lock_refuses_a_second_run(self):
        held = live.acquire_lock(self.live_dir)
        self.addCleanup(held.close)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_BUSY)
        self.assertEqual(self.w.calls, [])

    # -- cleanup

    def test_cleanup_stages_survive_exceptions_and_the_report_is_written(self):
        self.w.raise_on = {"ctl quit": RuntimeError("quit exploded"),
                           "tern plugin unlink": OSError("unlink exploded")}
        self.w.prompt_at_launch = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertTrue(r["result"].startswith("failed"))
        steps = [s["step"] for s in r["steps"]]
        self.assertGreaterEqual(steps.count("stage-error"), 2)
        self.assertIn("window-exit", steps)  # later stages ran
        unlink_at = self.w.index(("tern", "plugin", "unlink", "plunge-dev"))
        self.assertIn(("tern", "plugin", "list", "--json"), self.w.calls[unlink_at:])
        self.assertIn(("tern", "ls", "--json"), self.w.calls[unlink_at:])
        self.assertIn(("terminate", 900), self.w.calls)  # quit blew up: our own child is stopped instead
        self.assertTrue(r["facts"]["window_exited"])
        self.assertTrue(any("link state" in n for n in r["needs_user"]))
        self.assertEqual(self.w.closes(), [("tern", "close", "--window", "3", "102")])  # after the exit only
        self.assertLess(self.w.index(("terminate", 900)), self.w.index(self.w.closes()[0]))

    def test_failed_post_session_inspection_is_a_failure(self):
        self.w.ls_after_fails = True
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("leftover check failed (tern ls)", r["needs_user"])
        self.assertIn("progress_line", r)

    def test_app_pid_change_fails_the_run(self):
        orig = self.w._quit

        def quit_and_app_restarts():
            orig()
            self.w.app = [672]
        self.w._quit = quit_and_app_restarts
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertTrue(any("app pid 671" in n for n in self.report()["needs_user"]))

    # -- the demo games run silent: built and checked at --max-gain 0
    def test_demo_games_build_silent_and_run(self):
        for game in ("dungeon", "platformer"):
            with self.subTest(game=game):
                self.tearDown_world()
                self.assertEqual(self.run_live("--game", game, "--block", TITLES[game], "--dry-run"), live.EXIT_OK)
                build = [c for c in self.w.calls if c[0] == sys.executable and c[1] != "-c"][0]
                self.assertEqual(build[build.index("--max-gain") + 1], "0")

    def test_a_demo_package_with_audible_helper_is_refused(self):
        self.w.helper_gain = "0.2"  # fine for the bench, not for a demo
        self.assertEqual(self.run_live("--game", "dungeon", "--block", "Plunge Dungeon", "--dry-run"), live.EXIT_FAILED)
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))

    def test_other_games_are_refused_by_the_launcher(self):
        import contextlib
        import io
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            self.run_live("--game", "gallery", "--block", "Plunge Gallery")
        self.assertEqual(self.w.calls, [])


REPO_FILES = {
    "bin/plunge": "#!/usr/bin/env python3\n",
    "tools/launcher_build.py": "# launcher build\n",
    "tools/build.py": "# game build\n",
    "starters/blank/game.json": '{"id": "plunge-{{slug}}", "blocks": [{"id": "game", "title": "{{name}}"}]}\n',
    "games/dungeon/game.json": '{"id": "plunge-dungeon", "blocks": [{"id": "dungeon", "title": "Plunge Dungeon"}]}\n',
}
BLANK_MAIN = ('local play = game:scene("play")\nfunction play.enter(self: plunge.Scene)\n'
              '\tself.alien = self:spawn("alien", { x = 160, y = 84, scale = 2, sprite = "characters/stand" })\nend\n'
              'function play.hud(self: plunge.Scene, hud: plunge.Hud)\n'
              '\thud:text("hello", "Hi from %s! Arrows or WASD move me.", { at = "top" })\nend\n')
SHELL, LAUNCHER_PANE, DEMO_PANE, GAME_PANE, FILE_PANE, FOREIGN, EXTRA = 102, 104, 105, 106, 107, 199, 150
MEASURE_REL = "tools/live/measures/launcher.py"


class LauncherWorld(World):
    """The World plus the launcher: a frozen repo copy, the builds, the frozen CLI (`list`, `stop --all`), ids
    linked by name, the launcher's screens, `over` blocks (the launcher parked under them, back when they
    close), the New flow (the game, its file block, a watcher) and the watcher's rebuild after an edit."""

    def __init__(self, tmp, data_dir):
        World.__init__(self, tmp)
        self.game = "launcher"
        self.data_dir = data_dir
        self.links = set()
        self.link_fail = set()  # ids whose `link` reports a failure (the link still takes effect)
        self.screen = "home"
        self.name = ""
        self.demo_at = self.new_at = None
        self.over_of = {}  # over block id -> the launcher's block dict parked under it
        self.games_dir = None
        self.main = None
        self.slug = None
        self.x = 160.0
        self.down_at = None
        self.rebuilt = False
        self.watchers = {}  # pid -> command line
        self.plunge_calls = []  # (args, env)
        self.builds = []  # script paths of the builds
        self.drop_setting = None  # a settings key the fake launcher build leaves out
        self.foreign_with_game = False  # a pane that is not ours shows up beside the new game
        self.reset_on_reload = False  # the reload restarts the game (the alien back at the spawn)
        self.idle_after_demo = None  # the user comes back once the demo is open
        self.watcher_mode = "obeys"  # 'obeys' (plunge stop), 'sigterm' (only a signal), 'immortal'
        self.listed = None  # a git listing override
        self.frozen = None
        self.late_parent = None  # 'obeys-barrier' or 'ignores-barrier': a `play --detach` still running at cleanup
        self.relinked = False
        self.file_title_only = False  # the file block lists only its title (state names the path)
        self.raisers = []  # (predicate(cmd), exception): commands that raise instead of answering
        self.back_at_close = None  # the user comes back during the listing after this many `tern close`
        self.closes_seen = 0
        self.foreign_link = None  # (id, target): a link someone else makes during the session
        self.after_launch = None  # a hook run when our window starts
        self.relink_once = False  # the game gets linked again after our first unlinks
        self.parent_relinked = False
        self.args_seq = {}  # pid -> successive `ps` answers (the last one sticks)
        self.ps_fails = set()  # pids `ps` cannot inspect (an error, not "no such process")
        self.placement = "beside"  # what the launcher reports about the file block once the game closes
        self.retarget = {}  # id -> link target written instead of the real one (someone else's link)
        self.stage_unfocused_after_demo = False  # back from under the demo, the stage never takes keyboard focus
        self.unlinked_once = False

    # -- builds and the frozen CLI
    def _git(self, cmd):
        root = cmd[2]
        files = self.listed if self.listed is not None else sorted(REPO_FILES) + [MEASURE_REL]
        return 0, "".join(f + "\0" for f in files if os.path.exists(os.path.join(root, f))), ""

    def _launcher_build(self, cmd):
        self.builds.append(cmd[1])
        self.frozen = os.path.dirname(os.path.dirname(cmd[1]))
        out = cmd[cmd.index("--out") + 1]
        with open(cmd[cmd.index("--settings") + 1][1:]) as f:
            settings = json.load(f)
        self.games_dir = settings["gamesDir"]
        os.makedirs(out)
        with open(os.path.join(out, "plugin.toml"), "w") as f:
            f.write('# Generated by tools/launcher_build.py\nschema = 1\nid = "%s"\n\n[[blocks]]\nid = "launcher"\n'
                    'title = "Plunge"\n' % cmd[cmd.index("--id") + 1])
        rows = "".join("\t%s = %s,\n" % (k, "true" if v is True else live.luau_str(v))
                       for k, v in sorted(settings.items()) if k != self.drop_setting)
        with open(os.path.join(out, "settings.luau"), "w") as f:
            f.write("--!strict\nreturn {\n%s}\n" % rows)
        return 0, '{"ok": true}\n', ""

    def _demo_build(self, cmd):
        self.builds.append(cmd[1])
        out = cmd[cmd.index("--out") + 1]
        os.makedirs(out)
        with open(os.path.join(out, "plugin.toml"), "w") as f:
            f.write('id = "%s"\n\n[[blocks]]\nid = "dungeon"\ntitle = "Plunge Dungeon"\n' % cmd[cmd.index("--id") + 1])
        if self.helper_gain:
            os.makedirs(os.path.join(out, "bin"))
            open(os.path.join(out, "bin", "plunge-helper"), "w").close()
            with open(os.path.join(out, "host.luau"), "w") as f:
                f.write('local A = { "--max-gain", "%s" } -- plunge:helper\n' % self.helper_gain)
        return 0, "", ""

    def _plunge(self, args, env):
        self.plunge_calls.append((tuple(args), env))
        if args[0] == "list":
            demos = [{"demo": "dungeon", "kind": "plunge-dev-dungeon.dungeon", "linked": "plunge-dev-dungeon" in self.links}]
            return 0, json.dumps({"ok": True, "gamesDir": env["PLUNGE_GAMES_DIR"], "games": [], "demos": demos}) + "\n", ""
        if args[:2] == ["stop", "--all"]:
            # like the real one: ends the watchers, unlinks every game linked to its build and every demo id
            # linked to <home>/builds/<id>, attempted by this session or not
            self.watchers = {p: c for p, c in self.watchers.items() if " _watch " not in c}
            builds = os.path.join(env["PLUNGE_HOME"], "builds")
            targets = {"plunge-dev-%s" % d: os.path.join(builds, "plunge-dev-%s" % d)
                       for d in ("dungeon", "platformer", "gallery")}
            if self.slug:
                targets["plunge-dev-" + self.slug] = os.path.join(self.games_dir, self.slug, ".plunge", "build")
            for pid, target in targets.items():
                path = os.path.join(self.plugins, pid + ".path")
                if pid in self.links and os.path.exists(path) and open(path).read().strip() == target:
                    self._unlink(pid)
            return 0, '{"ok": true}\n', ""
        raise AssertionError("unexpected plunge %r" % (args,))

    def kill(self, pid, sig):
        self.calls.append(("kill-pid", pid, int(sig)))
        if pid not in self.watchers:
            raise ProcessLookupError(pid)
        if self.watcher_mode != "immortal":
            del self.watchers[pid]

    # -- links by id
    def _link(self, path):
        with open(os.path.join(path, "plugin.toml")) as f:
            pid = re.search(r'(?m)^id = "([^"]*)"', f.read()).group(1)
        self.links.add(pid)
        with open(os.path.join(self.plugins, pid + ".path"), "w") as f:
            f.write(self.retarget.get(pid, path) + "\n")
        os.makedirs(os.path.join(self.data_dir, pid), exist_ok=True)  # Tern makes its data folder
        if pid in self.link_fail:
            return 124, "", "timed out"
        return 0, "linked %s 0.1.0 \u2192 %s\n" % (pid, path), ""

    def _unlink(self, pid):
        if pid not in self.links:
            return 1, "", "tern plugin: no plugin %s" % pid
        self.links.discard(pid)
        os.remove(os.path.join(self.plugins, pid + ".path"))
        return 0, "unlinked %s\n" % pid, ""

    # -- panes
    def _tab_of(self, pane):
        for s in self.ours:
            for t in s["tabs"]:
                if any(b["id"] == pane for b in t["blocks"]):
                    return s, t
        return None, None

    def _open_block(self):
        self.ours[0]["tabs"].append({"id": 103, "shown": True, "blocks": [
            {"id": LAUNCHER_PANE, "program": "plunge-dev.launcher", "title": "Plunge", "focused": True}]})
        if self.extra_local_pane:
            self.ours[0]["tabs"][0]["blocks"].append({"id": EXTRA, "cwd": "/somewhere", "program": "/bin/zsh"})
        self.focused = LAUNCHER_PANE
        if self.idle_after_open is not None:
            self.idle = self.idle_after_open

    def _over(self, block):
        s, t = self._tab_of(LAUNCHER_PANE)
        i = [b["id"] for b in t["blocks"]].index(LAUNCHER_PANE)
        launcher = t["blocks"][i]
        t["blocks"][i] = block
        s["parked"].append(launcher)
        self.over_of[block["id"]] = launcher
        self.focused = block["id"]

    def _close(self, pane):
        launcher = self.over_of.pop(pane, None)
        if launcher is None:
            World._close(self, pane)
            return
        s, t = self._tab_of(pane)
        t["blocks"] = [launcher if b["id"] == pane else b for b in t["blocks"]]
        s["parked"].remove(launcher)
        if self.focused == pane:
            self.focused = LAUNCHER_PANE

    def _state(self):
        d = World._state(self)
        _, t = self._tab_of(self.focused)
        d["panes"] = [{"id": b["id"], "cols": 80, "rows": 24} for b in (t["blocks"] if t else [])]
        d["file_blocks"] = [{"path": self.main}] if self._tab_of(FILE_PANE)[1] else []
        return d

    # -- the launcher and the game
    def v(self):
        return {"home": "home:dungeon", "starter": "starter:blank"}.get(self.screen, "name:" + self.name)

    def launch(self, cmd, log_path, env):
        p = World.launch(self, cmd, log_path, env)
        if self.after_launch:
            self.after_launch()
        return p

    def _tree(self, selector):
        if selector == ".pl-pill":
            if self.focused != GAME_PANE:
                return 0, '{"ok":true,"count":0,"nodes":[]}', ""
            text = ("LIVE-%s x=%d y=84" % (self.slug, int(self.x)) if self.rebuilt
                    else "Hi from %s! Arrows or WASD move me." % self.slug)
            return 0, json.dumps({"ok": True, "nodes": [{"class": "pl-pill", "text": text}]}), ""
        ok = False
        m = re.match(r"^\.lc-root\[data-([\w-]+)(\^?)='([^']*)'\]$", selector)
        if m and self.focused == LAUNCHER_PANE:
            attr, prefix, val = m.groups()
            cur = {"loaded": "1", "listed-fresh": "1", "v": self.v(),
                   "placement": self.placement if self.slug else ""}.get(attr)
            ok = cur is not None and (cur.startswith(val) if prefix else cur == val)
        elif selector == ".lc-root:focus":
            ok = self.focused == LAUNCHER_PANE and not (self.stage_unfocused_after_demo and DEMO_PANE not in self.over_of
                                                         and any(c[:2] == ("tern", "close") for c in self.calls))
        elif selector == ".pl-root[data-loaded='1']":
            ok = self.focused in (DEMO_PANE, GAME_PANE)
        return 0, json.dumps({"ok": True, "count": int(ok), "nodes": [{"tag": "div"}] if ok else []}), ""

    def _input(self, verb, arg):
        if self.focused == LAUNCHER_PANE:
            if verb == "key" and arg == "n" and self.screen == "home":
                self.screen = "starter"
            elif verb == "key" and arg == "Enter":
                if self.screen == "home":
                    self.demo_at = self.t + 1
                elif self.screen == "starter":
                    self.screen = "name"
                elif self.screen == "name":
                    self.new_at = self.t + 3
            elif verb == "type" and self.screen == "name":
                self.name = arg.strip('"')
        elif self.focused == GAME_PANE and arg == "ArrowRight":
            if verb == "keydown":
                self.down_at = self.t
            elif verb == "keyup" and self.down_at is not None:
                self.x = min(296.0, self.x + 90 * (self.t - self.down_at))
                self.down_at = None

    def _new_game(self):
        self.slug = self.name
        gdir = os.path.join(self.games_dir, self.slug)
        os.makedirs(os.path.join(gdir, ".plunge", "build"))
        self.main = os.path.join(gdir, "main.luau")
        with open(self.main, "w") as f:
            f.write(BLANK_MAIN % self.slug)
        with open(os.path.join(gdir, ".plunge", "state.json"), "w") as f:
            json.dump({"status": "ok", "builtAt": 1.0, "id": "plunge-dev-" + self.slug, "error": None}, f)
        plunge = os.path.join(self.frozen, "bin", "plunge")
        self.watchers[4242] = "%s %s _watch %s" % (sys.executable, plunge, gdir)
        if self.late_parent:
            self.watchers[5151] = "%s %s play %s --detach --no-open --json" % (sys.executable, plunge, gdir)
        if self.foreign_link:
            fid, target = self.foreign_link
            os.makedirs(target, exist_ok=True)
            with open(os.path.join(target, "plugin.toml"), "w") as f:
                f.write('id = "%s"\n' % fid)
            self._link(target)
        with open(os.path.join(gdir, ".plunge", "watch.pid"), "w") as f:
            f.write("4242\n")
        with open(os.path.join(gdir, ".plunge", "build", "plugin.toml"), "w") as f:
            f.write('id = "plunge-dev-%s"\n' % self.slug)
        self._link(os.path.join(gdir, ".plunge", "build"))
        self._over({"id": GAME_PANE, "program": "plunge-dev-%s.game" % self.slug, "title": self.slug})
        _, t = self._tab_of(GAME_PANE)
        t["blocks"].append({"id": FILE_PANE, "title": "main.luau"} if self.file_title_only
                           else {"id": FILE_PANE, "path": self.main, "title": "main.luau"})
        if self.foreign_with_game:
            t["blocks"].append({"id": FOREIGN, "cwd": "/elsewhere", "program": "/bin/zsh"})
        self.focused = FILE_PANE

    def _tick(self):
        if self.demo_at is not None and self.t >= self.demo_at:
            self.demo_at = None
            self._over({"id": DEMO_PANE, "program": "plunge-dev-dungeon.dungeon", "title": "Plunge Dungeon"})
            if self.idle_after_demo is not None:
                self.idle = self.idle_after_demo
        if self.new_at is not None and self.t >= self.new_at:
            self.new_at = None
            self._new_game()
        if self.main and not self.rebuilt and os.path.exists(self.main):
            with open(self.main) as f:
                edited = "LIVE-" in f.read()
            if edited:
                self.rebuilt = True
                with open(os.path.join(os.path.dirname(self.main), ".plunge", "state.json"), "w") as f:
                    json.dump({"status": "ok", "builtAt": 2.0, "id": "plunge-dev-" + self.slug, "error": None}, f)
                if self.reset_on_reload:
                    self.x = 160.0
        if 5151 in self.watchers and not self.alive and self.late_parent == "obeys-barrier":
            # the late `play --detach`: with the barrier up it refuses and exits; without it, it links again
            run = os.path.dirname(os.path.dirname(os.path.dirname(self.main)))
            del self.watchers[5151]
            if not os.path.exists(os.path.join(run, "plunge-home", "stop-all")):
                self.parent_relinked = True
                self._link(os.path.join(os.path.dirname(self.main), ".plunge", "build"))
                self.watchers[4243] = "%s %s _watch %s" % (sys.executable, os.path.join(self.frozen, "bin", "plunge"),
                                                          os.path.dirname(self.main))
        if self.games_dir and self.watcher_mode == "obeys" and os.path.exists(
                os.path.join(os.path.dirname(self.games_dir), "plunge-home", "stop-all")):
            # watchers of the frozen CLI exit at their next poll once the barrier is up
            self.watchers = {p: c for p, c in self.watchers.items() if " _watch " not in c}

        if self.relink_once and not self.relinked and self.unlinked_once and self.slug and not self.alive \
                and "plunge-dev-" + self.slug not in self.links:
            self.relinked = True  # something relinks the game once our first unlinks went through
            self._link(os.path.join(os.path.dirname(self.main), ".plunge", "build"))

    def sleep(self, s):
        World.sleep(self, s)
        self._tick()

    def sh(self, cmd, timeout=30, env=None):
        self._tick()
        for pred, exc in self.raisers:
            if pred(cmd):
                self.calls.append(("raised",) + tuple(cmd))
                raise exc
        if cmd[:2] == ["tern", "close"]:
            self.closes_seen += 1
        if cmd[:3] == ["tern", "plugin", "unlink"]:
            self.unlinked_once = True
        if cmd[:2] == ["tern", "ls"] and "--window" in cmd and self.back_at_close is not None \
                and self.closes_seen >= self.back_at_close:
            self.idle = 10.0
        if cmd[0] == "git":
            self.calls.append(tuple(cmd))
            return self._git(cmd)
        if cmd[0] == sys.executable and cmd[1] != "-c":
            self.calls.append(tuple(cmd))
            script = os.path.basename(cmd[1])
            if script == "launcher_build.py":
                return self._launcher_build(cmd)
            if script == "build.py":
                return self._demo_build(cmd)
            return self._plunge(list(cmd[2:]), env)
        if cmd[:2] == ["pgrep", "-f"] and cmd[2].endswith(os.path.join("bin", "plunge")):
            self.calls.append(tuple(cmd))
            pids = [p for p, c in self.watchers.items() if cmd[2] in c]
            return (0 if pids else 1), "".join("%d\n" % p for p in pids), ""
        if cmd[0] == "ps":
            self.calls.append(tuple(cmd))
            pid = int(cmd[2])
            if pid in self.ps_fails:
                return 2, "", "ps: kvm_getprocs: Operation not permitted\n"
            if self.args_seq.get(pid):
                seq = self.args_seq[pid]
                return 0, (seq.pop(0) if len(seq) > 1 else seq[0]) + "\n", ""
            return (0, self.watchers[pid] + "\n", "") if pid in self.watchers else (1, "", "")
        if cmd[:2] == ["tern", "plugin"] and cmd[2] in ("list", "link", "unlink"):
            self.calls.append(tuple(cmd))
            if cmd[2] == "list":
                return 0, json.dumps({"plugins": [{"id": i} for i in sorted(self.links)], "problems": []}), ""
            return self._link(cmd[3]) if cmd[2] == "link" else self._unlink(cmd[3])
        if cmd[:2] == ["tern", "focus"]:
            self.calls.append(tuple(cmd))
            self.focused = int(cmd[4])
            return 0, "", ""
        if cmd[:2] == ["tern", "ctl"] and self.alive and cmd[4] not in self.fail_ctl:
            if cmd[4] == "tree":
                self.calls.append(tuple(cmd))
                return self._tree(" ".join(cmd[5:]))
            if cmd[4] in ("key", "type", "keydown", "keyup") and not self.palette:
                self._input(cmd[4], cmd[5])
        return World.sh(self, cmd, timeout, env)


class LauncherSessionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="plunge-live-launcher-")
        self.root = os.path.join(self.tmp, "root")
        os.makedirs(os.path.join(self.root, "tools", "live", "measures"))
        shutil.copy(os.path.join(HERE, "measures", "launcher.py"), os.path.join(self.root, "tools", "live", "measures"))
        for rel, text in REPO_FILES.items():
            os.makedirs(os.path.dirname(os.path.join(self.root, rel)), exist_ok=True)
            with open(os.path.join(self.root, rel), "w") as f:
                f.write(text)
        with open(os.path.join(self.root, "untracked-but-ignored.txt"), "w") as f:
            f.write("not for the frozen copy\n")
        self.live_dir = os.path.join(self.root, "out", "live")
        self.data = os.path.join(self.tmp, "plugin-data")
        for name in ("plunge-dev", "tern-rss"):  # there before the session
            os.makedirs(os.path.join(self.data, name))
        self.w = LauncherWorld(self.tmp, self.data)
        names = ("sh", "launch", "socket_ready", "sleep", "clock", "SOCK_DIR", "TERN_PLUGIN_DATA", "kill")
        self.saved = {k: getattr(live, k) for k in names}
        live.sh, live.launch, live.socket_ready = self.w.sh, self.w.launch, self.w.socket_ready
        live.sleep, live.clock, live.kill = self.w.sleep, self.w.now, self.w.kill
        live.TERN_PLUGIN_DATA = self.data
        live.SOCK_DIR = os.path.join(self.tmp, "socks")
        os.makedirs(live.SOCK_DIR)
        self.addCleanup(self.restore)

    def restore(self):
        for k, v in self.saved.items():
            setattr(live, k, v)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_live(self, *extra):
        argv = ["--game", "launcher", "--block", "Plunge", "--size", ""] + list(extra)
        devnull = open(os.devnull, "w")
        self.addCleanup(devnull.close)
        old = sys.stdout
        sys.stdout = devnull
        try:
            return live.main(argv, live_dir=self.live_dir, root=self.root)
        finally:
            sys.stdout = old

    def report(self):
        runs = [d for d in os.listdir(self.live_dir) if os.path.isdir(os.path.join(self.live_dir, d))]
        self.assertEqual(len(runs), 1)
        with open(os.path.join(self.live_dir, runs[0], "report.json")) as f:
            return json.load(f)

    def unlinks(self):
        return [c[3] for c in self.w.calls if c[:3] == ("tern", "plugin", "unlink")]

    def assert_finished_unlinked(self):
        """Every id the session linked is gone (each by its own exact-target unlink, never `plunge stop`), the
        watchers are gone, the launcher unlinked last."""
        self.assertEqual(self.w.links, set())
        self.assertEqual(os.listdir(self.w.plugins), [])
        self.assertFalse(any(c[0] == sys.executable and "stop" in c[2:3] for c in self.w.calls))
        self.assertEqual(self.unlinks()[-1], "plunge-dev")
        self.assertEqual(self.w.watchers, {})

    def own_closes(self):
        return [int(c[4]) for c in self.w.closes()]

    # -- the whole session

    def test_both_flows_run_and_only_our_panes_close_by_id(self):
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_OK)
        r = self.report()
        self.assertEqual(r["result"], "ok")
        # the demo and the game closed mid-session; at the end the file, the launcher, then our shell
        self.assertEqual(self.own_closes(), [DEMO_PANE, GAME_PANE, FILE_PANE, LAUNCHER_PANE, SHELL])
        self.assertTrue(r["measure_result"]["placement"]["beside"])
        self.assertEqual({p["pane"]: p["role"] for p in r["own_panes"]},
                         {SHELL: "shell", LAUNCHER_PANE: "launcher", DEMO_PANE: "demo", GAME_PANE: "game",
                          FILE_PANE: "file"})
        files = {p["pane"]: p["ident"] for p in r["own_panes"]}
        self.assertEqual(files[FILE_PANE], self.w.main)
        self.assertEqual(files[GAME_PANE], "plunge-dev-%s.game" % self.w.slug)
        m = r["measure_result"]
        self.assertEqual(m["demo"]["launcher"], "hidden")
        self.assertTrue(m["demo"]["back"])
        self.assertAlmostEqual(m["edit"]["x"], 268, delta=1)  # 160 + 3 holds x 0.4 s x 90 px/s
        self.assertGreater(m["edit"]["x_after_hold"], m["edit"]["x"])
        self.assertTrue(m["edit"]["hud_before"][0].startswith("Hi from"))
        self.assertTrue(re.match(r"^live[0-9a-f]{4}$", self.w.slug))
        self.assert_finished_unlinked()
        self.assertEqual(set(self.unlinks()), {"plunge-dev", "plunge-dev-dungeon", "plunge-dev-" + self.w.slug})
        self.assertEqual(r["facts"]["leftover"], [])
        self.assertEqual(r["needs_user"], [])
        # the focus went to the game by id before any arrow key
        focus = self.w.index(("tern", "focus", "--window", "3", str(GAME_PANE)))
        first_arrow = min(i for i, c in enumerate(self.w.calls) if c[:2] == ("tern", "ctl") and c[4] == "keydown")
        self.assertLess(focus, first_arrow)

    def test_frozen_copy_settings_and_builds(self):
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_OK)
        r = self.report()
        run = os.path.join(self.live_dir, r["run"])
        frozen = os.path.join(run, "repo")
        self.assertTrue(os.path.isfile(os.path.join(frozen, "bin", "plunge")))
        self.assertFalse(os.path.exists(os.path.join(frozen, "untracked-but-ignored.txt")))
        self.assertEqual(self.w.builds, [os.path.join(frozen, "tools", "launcher_build.py"),
                                         os.path.join(frozen, "tools", "build.py")])
        with open(os.path.join(run, "launcher-settings.json")) as f:
            settings = json.load(f)
        self.assertEqual(settings["idBase"], "plunge-dev")
        self.assertIs(settings["recordCopy"], True)
        self.assertEqual(settings["plunge"], os.path.join(frozen, "bin", "plunge"))
        for key in ("plungeHome", "gamesDir"):
            self.assertTrue(settings[key].startswith(run + os.sep), settings[key])
            self.assertNotIn(os.path.expanduser("~/Plunge"), settings[key])
        demo = [c for c in self.w.calls if c[0] == sys.executable and c[1].endswith("build.py")
                and not c[1].endswith("launcher_build.py")][0]
        self.assertEqual(demo[demo.index("--max-gain") + 1], "0")
        self.assertEqual(demo[demo.index("--id") + 1], "plunge-dev-dungeon")
        self.assertEqual(demo[demo.index("--out") + 1], os.path.join(settings["plungeHome"], "builds", "plunge-dev-dungeon"))
        for args, env in self.w.plunge_calls:  # the frozen CLI always runs with the session's environment
            self.assertEqual((env["PLUNGE_HOME"], env["PLUNGE_ID"], env["PLUNGE_GAMES_DIR"]),
                             (settings["plungeHome"], "plunge-dev", settings["gamesDir"]))
        links = [c[3] for c in self.w.calls if c[:3] == ("tern", "plugin", "link")]
        self.assertEqual(links, [os.path.join(settings["plungeHome"], "builds", "plunge-dev-dungeon"),
                                 os.path.join(run, "pkg")])

    def test_launcher_built_without_a_session_setting_never_links(self):
        self.w.drop_setting = "recordCopy"
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn("recordCopy", self.report()["result"])
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") or c[0] == "launch" for c in self.w.calls))

    def test_audible_demo_build_is_refused(self):
        self.w.helper_gain = "0.2"
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn("not capped at gain 0", self.report()["result"])
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") for c in self.w.calls))

    # -- the pane gate

    def test_an_unexpected_pane_aborts_and_is_never_closed(self):
        self.w.foreign_with_game = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("unexpected pane %d" % FOREIGN, r["result"])
        self.assertNotIn(FOREIGN, self.own_closes())
        quit_at = self.w.index(("tern", "ctl", "--control", self.w.sock, "quit"))
        # nothing of the session's own closed while the window ran, except the demo the measure closed itself
        self.assertEqual([int(c[4]) for c in self.w.calls[:quit_at] if c[:2] == ("tern", "close")], [DEMO_PANE])
        self.assertEqual(self.own_closes()[1:], [FILE_PANE, GAME_PANE, LAUNCHER_PANE, SHELL])
        self.assertEqual(self.w.ctl_verbs()[self.w.ctl_verbs().index("quit"):], ["quit"])
        self.assert_finished_unlinked()

    def test_pane_gate_rejects_unknown_local_panes(self):
        s = live.Session.__new__(live.Session)
        s.own = [{"pane": 1, "role": "shell", "session": 9, "tab": 8, "kind": "shell", "ident": "/run", "closed": False},
                 {"pane": 2, "role": "launcher", "session": 9, "tab": 7, "kind": "block", "ident": "plunge-dev.launcher",
                  "closed": False}]
        s.base_hidden, s.window, s.block_ident = set(), "3", "plunge-dev.launcher"
        s.log = lambda *a, **k: None
        tabs = [{"id": 8, "blocks": [{"id": 1, "cwd": "/run"}]},
                {"id": 7, "blocks": [{"id": 2, "program": "plunge-dev.launcher"}]}]
        listing = {"sessions": [{"id": 9, "tabs": tabs, "parked": []}]}
        s.listing = lambda: json.loads(json.dumps(listing))
        s.pane_gate([1, 2])  # exactly ours
        tabs[1]["blocks"].append({"id": 5, "program": "/bin/zsh"})
        with self.assertRaisesRegex(live.Stop, "not exactly our verified panes"):
            s.pane_gate([1, 2])
        tabs[1]["blocks"].pop()
        listing["sessions"][0]["parked"].append({"id": 6, "program": "/bin/zsh"})
        with self.assertRaisesRegex(live.Stop, "unknown local panes \\[6\\] hidden"):
            s.pane_gate([1, 2])
        listing["sessions"][0]["parked"] = [{"id": 2 ** 44 + 6, "program": "/bin/zsh"}]  # remote: not ours to judge
        tabs[1]["blocks"][0]["program"] = "plunge-dev-other.launcher"
        with self.assertRaisesRegex(live.Stop, "no longer verifiably ours"):
            s.pane_gate([1, 2])

    # -- abort paths unlink every id and stop the watchers

    def test_abort_after_the_game_opened_unlinks_every_id(self):
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("did not survive", r["result"])
        self.assert_finished_unlinked()
        self.assertEqual(r["facts"]["processes_after"], {"signalled": [], "left": [], "ambiguous": [], "unresolved": []})
        self.assertTrue(os.path.isfile(os.path.join(self.live_dir, r["run"], "plunge-home", "stop-all")))
        self.assertEqual(self.own_closes()[1:], [FILE_PANE, GAME_PANE, LAUNCHER_PANE, SHELL])  # after the exit
        self.assertEqual(r["facts"]["leftover"], [])

    def test_user_back_while_the_demo_is_open_aborts_and_unlinks(self):
        self.w.idle_after_demo = 20.0
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("user back", r["result"])
        self.assertEqual(self.own_closes(), [DEMO_PANE, LAUNCHER_PANE, SHELL])  # all after the exit
        quit_at = self.w.index(("tern", "ctl", "--control", self.w.sock, "quit"))
        self.assertLess(quit_at, self.w.index(self.w.closes()[0]))
        self.assert_finished_unlinked()
        self.assertEqual(set(self.unlinks()), {"plunge-dev", "plunge-dev-dungeon"})

    def test_failed_launcher_link_still_unlinks_the_demo(self):
        self.w.link_fail = {"plunge-dev"}
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))
        self.assert_finished_unlinked()
        self.assertEqual(set(self.unlinks()), {"plunge-dev", "plunge-dev-dungeon"})

    def test_existing_dev_link_aborts_before_linking_or_counting(self):
        for existing in ("plunge-dev-dungeon", "plunge-dev-old-game", "plunge-dev"):
            with self.subTest(existing=existing):
                self.setUp()
                open(os.path.join(self.w.plugins, existing + ".path"), "w").close()
                self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
                self.assertIn("already linked", self.report()["result"])
                self.assertFalse(any(c[:3] in (("tern", "plugin", "link"), ("tern", "plugin", "unlink"))
                                     for c in self.w.calls))
                self.assertFalse(os.path.exists(os.path.join(self.live_dir, "quota.json")))

    def test_a_games_folder_pinned_in_the_launchers_data_aborts(self):
        with open(os.path.join(self.data, "plunge-dev", "kv.json"), "w") as f:
            json.dump({"gamesDir": "/Users/someone/Plunge"}, f)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertIn("pins a games folder", self.report()["result"])
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") for c in self.w.calls))

    def test_watchers_that_outlive_plunge_stop_are_signalled_by_pid(self):
        self.w.watcher_mode = "sigterm"
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        self.assertIn(("kill-pid", 4242, 15), self.w.calls)
        self.assertEqual(self.w.watchers, {})
        self.assertEqual(self.report()["facts"]["processes"]["left"], [])

    def test_a_watcher_that_will_not_stop_needs_the_user(self):
        self.w.watcher_mode = "immortal"
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn(("kill-pid", 4242, 9), self.w.calls)
        self.assertIn("watchers still running: 4242", r["needs_user"])
        self.assertIn("Needs the user", r["progress_line"])

    # -- plugin data

    def test_only_plugin_data_folders_the_session_created_are_removed(self):
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_OK)
        r = self.report()
        self.assertEqual(sorted(r["facts"]["plugin_data_removed"]["removed"]), sorted(["plunge-dev-dungeon",
                                                                             "plunge-dev-" + self.w.slug]))
        self.assertEqual(sorted(os.listdir(self.data)), ["plunge-dev", "tern-rss"])

    # -- audit 1: barrier, owned ids only, file identity, early recording, last-moment gates, frozen measure,
    #    independent cleanup stages, before/after ids

    def test_barrier_comes_first_and_a_late_play_cannot_relink(self):
        self.w.late_parent = "obeys-barrier"
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        barrier_step = [s["step"] for s in r["steps"]].index("barrier")
        quit_step = [s["step"] for s in r["steps"]].index("quit")
        self.assertLess(barrier_step, quit_step)
        self.assertFalse(self.w.parent_relinked)  # the late `play` met the barrier and linked nothing
        self.assertEqual(self.w.links, set())
        self.assertNotIn(4243, self.w.watchers)
        self.assert_finished_unlinked()

    def test_a_play_process_that_ignores_the_barrier_is_stopped_by_its_frozen_path(self):
        self.w.late_parent = "ignores-barrier"
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        self.assertIn(("kill-pid", 5151, 15), self.w.calls)
        self.assertEqual(self.w.watchers, {})
        self.assertEqual(self.report()["facts"]["processes_after"]["left"], [])

    def test_a_relink_after_the_unlinks_is_caught_by_the_recheck(self):
        self.w.relink_once = True
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        game = "plunge-dev-" + self.w.slug
        self.assertEqual(r["facts"]["unlinked_again"][game], "unlinked")
        self.assertIn("relinked after the cleanup (unlinked again): %s" % game, r["needs_user"])
        self.assertEqual(self.w.links, set())

    def test_only_owned_ids_with_this_runs_targets_are_unlinked(self):
        other = os.path.join(self.tmp, "someone-else")
        self.w.foreign_link = ("plunge-dev-other", other)
        self.w.reset_on_reload = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertNotIn("plunge-dev-other", self.unlinks())
        self.assertIn("plunge-dev-other", self.w.links)
        self.assertEqual(r["facts"]["dev_ids_not_ours"], ["plunge-dev-other"])
        self.assertTrue(any("does not own, left alone: plunge-dev-other" in n for n in r["needs_user"]))
        self.assertIn("plunge-dev-other", os.listdir(self.data))  # its data folder is not ours either
        self.assertEqual(r["facts"]["plugin_data_removed"]["not_ours"], ["plunge-dev-other"])
        self.assertEqual(r["facts"]["link_after"], "absent")  # every id the session owns is gone

    def test_a_demo_link_elsewhere_stops_before_the_launcher_and_is_left(self):
        self.w.retarget = {"plunge-dev-dungeon": "/somewhere/else"}
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("plunge-dev-dungeon is not linked to this run's", r["result"])
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") and c[3].endswith("pkg") for c in self.w.calls))
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))
        self.assertNotIn("plunge-dev-dungeon", self.unlinks())
        self.assertIn("not this run's", r["facts"]["unlinked"]["plunge-dev-dungeon"])
        self.assertIn("present: plunge-dev-dungeon", r["facts"]["link_after"])

    def test_a_launcher_link_elsewhere_stops_before_the_window(self):
        self.w.retarget = {"plunge-dev": "/somewhere/else"}
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("plunge-dev is not linked to this run's", r["result"])
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))
        self.assertNotIn("plunge-dev", self.unlinks())  # not ours to unlink
        self.assertNotIn("plunge-dev-dungeon", self.w.links)

    def test_a_game_link_elsewhere_stops_the_measure(self):
        orig = live.secrets.token_hex
        live.secrets.token_hex = lambda n: "abcd"
        self.addCleanup(setattr, live.secrets, "token_hex", orig)
        self.w.retarget = {"plunge-dev-liveabcd": "/somewhere/else"}
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("plunge-dev-liveabcd is not linked to its own build", r["result"])
        self.assertNotIn("keydown", self.w.ctl_verbs())
        self.assertNotIn("plunge-dev-liveabcd", self.unlinks())

    def test_no_key_goes_to_the_launcher_before_its_stage_has_focus(self):
        self.w.stage_unfocused_after_demo = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        self.assertIn("keyboard focus inside the launcher's stage not seen within 5 s", self.report()["result"])
        self.assertNotIn(("key", "n"), [c[4:6] for c in self.w.calls if c[:2] == ("tern", "ctl")])
        self.assert_finished_unlinked()

    def test_a_file_block_not_moved_beside_the_game_fails(self):
        self.w.placement = "failed: no file block for x"
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        self.assertIn("placed beside the game not seen", self.report()["result"])

    def test_a_process_ps_cannot_inspect_is_reported_and_never_signalled(self):
        def unreadable_watcher():
            plunge = os.path.join(self.w.frozen, "bin", "plunge")
            self.w.watchers[8181] = "%s %s _watch %s/x" % (sys.executable, plunge, self.w.games_dir)
            self.w.ps_fails.add(8181)
        self.w.watcher_mode = "sigterm"
        self.w.after_launch = unreadable_watcher
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertFalse(any(c[:2] == ("kill-pid", 8181) for c in self.w.calls))
        self.assertEqual(r["facts"]["processes"]["unresolved"], [8181])
        self.assertIn("candidate processes `ps` could not inspect, left alone: 8181", r["needs_user"])

    def test_a_file_pane_known_only_by_its_title_is_never_adopted(self):
        self.w.file_title_only = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("unexpected pane %d" % FILE_PANE, r["result"])
        self.assertNotIn(FILE_PANE, self.own_closes())
        self.assertNotIn(FILE_PANE, [p["pane"] for p in r["own_panes"]])
        self.assert_finished_unlinked()

    def test_an_extra_pane_at_the_block_gate_still_closes_the_verified_launcher(self):
        self.w.extra_local_pane = True
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("not exactly our shell and block", r["result"])
        self.assertEqual(self.own_closes(), [LAUNCHER_PANE, SHELL])  # after the exit; never the extra pane
        quit_at = self.w.index(("tern", "ctl", "--control", self.w.sock, "quit"))
        self.assertLess(quit_at, self.w.index(self.w.closes()[0]))
        self.assertEqual([p["role"] for p in r["own_panes"]], ["shell", "launcher"])

    def test_user_back_during_a_close_listing_stops_the_next_close(self):
        self.w.back_at_close = 3  # the demo and the game (mid-session), the file at teardown; then the user is back
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("user back", r["result"])
        quit_at = self.w.index(("tern", "ctl", "--control", self.w.sock, "quit"))
        before_quit = [int(c[4]) for c in self.w.calls[:quit_at] if c[:2] == ("tern", "close")]
        self.assertEqual(before_quit, [DEMO_PANE, GAME_PANE, FILE_PANE])  # the launcher's close was refused

    def test_own_command_rechecks_idle_after_its_probes(self):
        s = live.Session.__new__(live.Session)
        gates = []

        def gate():
            gates.append(1)
            if len(gates) == 2:
                raise live.Stop("user back (idle 3 s)")
        s.input_gate, s.prompt_gate, s.check_own = gate, lambda: None, lambda rec: None
        s.state = lambda: {"focused": {"id": 7}}
        s.own = [{"pane": 7, "role": "game", "closed": False}]
        s.closed_ours, s.window = False, "3"
        sent = []
        orig = live.sh
        live.sh = lambda cmd, timeout=30, env=None: sent.append(cmd) or (0, "", "")
        self.addCleanup(setattr, live, "sh", orig)
        with self.assertRaisesRegex(live.Stop, "user back"):
            s.focus_pane(7)
        self.assertEqual(sent, [])

    def test_the_measure_runs_from_the_frozen_copy(self):
        def edit_working_tree():  # an edit made while the run waited for the gate
            with open(os.path.join(self.root, MEASURE_REL), "w") as f:
                f.write("def measure(s):\n    raise RuntimeError('working tree measure')\n")
        self.w.after_launch = edit_working_tree
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_OK)
        self.assertEqual(self.report()["result"], "ok")

    def test_any_symlink_stops_before_the_gate(self):
        for target in ("/etc/hosts", "bin/plunge"):  # out of the repo or inside it: the copy takes none
            with self.subTest(target=target):
                self.setUp()
                os.symlink(target, os.path.join(self.root, "a-link"))
                self.w.listed = sorted(REPO_FILES) + [MEASURE_REL, "a-link"]
                self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
                self.assertIn("a-link is a symlink", self.report()["result"])
                self.assertFalse(any(c[:3] == ("tern", "plugin", "link") or c[0] in ("launch", "ioreg")
                                     for c in self.w.calls))

    def test_one_raising_unlink_does_not_skip_the_others(self):
        self.w.raisers = [(lambda c: c[:4] == ["tern", "plugin", "unlink", "plunge-dev-dungeon"], OSError("boom"))]
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("plunge-dev", self.unlinks())  # attempted after the raise
        self.assertNotIn("plunge-dev", self.w.links)
        self.assertIn("cleanup errors", r["result"])
        self.assertIn("plunge-dev-dungeon", r["facts"]["link_after"])

    def test_a_raising_process_probe_does_not_skip_the_unlinks(self):
        self.w.reset_on_reload = True
        self.w.watcher_mode = "sigterm"
        self.w.raisers = [(lambda c: c[:2] == ["pgrep", "-f"], OSError("pgrep exploded"))]
        self.assertEqual(self.run_live("--measure", "launcher"), live.EXIT_FAILED)
        r = self.report()
        self.assertIsNone(r["facts"]["processes"])
        self.assertIn("check for the frozen CLI's processes failed", r["needs_user"])
        self.assertEqual(self.w.links, set())  # every owned id unlinked by its exact target all the same

    def test_cleanup_never_runs_plunge_stop_which_would_unlink_by_its_own_rules(self):
        # a demo this session never linked, linked to where the real `plunge stop --all` would unlink it
        def platformer_linked():
            run = [d for d in os.listdir(self.live_dir) if os.path.isdir(os.path.join(self.live_dir, d))][0]
            target = os.path.join(self.live_dir, run, "plunge-home", "builds", "plunge-dev-platformer")
            os.makedirs(target)
            with open(os.path.join(target, "plugin.toml"), "w") as f:
                f.write('id = "plunge-dev-platformer"\n')
            self.w._link(target)
        self.w.after_launch = platformer_linked
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertIn("plunge-dev-platformer", self.w.links)  # never attempted, so never unlinked
        self.assertNotIn("plunge-dev-platformer", self.unlinks())
        self.assertEqual(r["facts"]["dev_ids_not_ours"], ["plunge-dev-platformer"])
        self.assertFalse(any(c[0] == sys.executable and "stop" in c[2:3] for c in self.w.calls))

    def test_unexpected_command_lines_naming_the_frozen_cli_are_reported_not_signalled(self):
        def odd_processes():
            plunge = os.path.join(self.w.frozen, "bin", "plunge")
            self.w.watchers[7171] = "/usr/bin/env python3 %s _watch %s/x" % (plunge, self.w.games_dir)
            self.w.watchers[7272] = "%s %s stop --all" % (sys.executable, plunge)
            self.w.watchers[7373] = "%s %s _watch /Users/someone/game" % (sys.executable, plunge)
        self.w.watcher_mode = "sigterm"  # they would not leave by themselves at the barrier
        self.w.after_launch = odd_processes
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertFalse(any(c[0] == "kill-pid" for c in self.w.calls))
        self.assertEqual(r["facts"]["processes"]["ambiguous"], [7171, 7272, 7373])
        self.assertIn("processes naming the frozen CLI with unexpected command lines, left alone: 7171, 7272, 7373",
                      r["needs_user"])

    def test_a_process_is_checked_again_right_before_its_signal(self):
        def watcher_whose_pid_is_reused():
            plunge = os.path.join(self.w.frozen, "bin", "plunge")
            ours = "%s %s _watch %s/x" % (sys.executable, plunge, self.w.games_dir)
            self.w.watchers[6161] = ours
            self.w.args_seq[6161] = [ours, "/bin/zsh -l"]  # gone and reused between discovery and signal
        self.w.after_launch = watcher_whose_pid_is_reused
        self.run_live("--dry-run")
        self.assertFalse(any(c[:2] == ("kill-pid", 6161) for c in self.w.calls))

    def test_plugin_data_of_an_id_never_seen_linked_is_left(self):
        orig = live.secrets.token_hex
        live.secrets.token_hex = lambda n: "abcd"
        self.addCleanup(setattr, live.secrets, "token_hex", orig)
        self.w.after_launch = lambda: os.makedirs(os.path.join(self.data, "plunge-dev-liveabcd"))
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)  # the folder is reported
        r = self.report()
        self.assertEqual(r["facts"]["plugin_data_removed"], {"removed": ["plunge-dev-dungeon"],
                                                             "not_ours": ["plunge-dev-liveabcd"]})
        self.assertIn("plunge-dev-liveabcd", os.listdir(self.data))

    def test_a_raising_catalog_read_in_cleanup_still_unlinks_by_link_file(self):
        self.w.raisers = [(lambda c: c[:3] == ["tern", "plugin", "list"] and self.w.proc is not None
                           and not self.w.alive, OSError("catalog gone"))]
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        self.assertEqual(set(self.unlinks()), {"plunge-dev", "plunge-dev-dungeon"})
        self.assertEqual(self.w.links, set())

    def test_ids_that_change_outside_the_session_are_reported(self):
        def user_pane_closes():
            user = json.loads(json.dumps(USER_SESSION))
            user["tabs"][0]["blocks"] = []
            user["tabs"].append({"id": 12, "shown": True, "blocks": [{"id": 3 * 2 ** 44 + 9, "program": "/bin/zsh"}]})
            self.w.user_sessions = [user]
        self.w.after_launch = user_pane_closes
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertEqual(r["facts"]["ids_changed"], {"missing": [3 * 2 ** 44 + 5], "added": [12, 3 * 2 ** 44 + 9]})
        self.assertTrue(any(n.startswith("ids changed outside the session") for n in r["needs_user"]))

    def test_plugin_data_is_kept_while_any_id_is_still_linked(self):
        orig = self.w._unlink

        def stuck(pid):
            return (1, "", "busy") if pid == "plunge-dev-dungeon" else orig(pid)
        self.w._unlink = stuck
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_FAILED)
        r = self.report()
        self.assertIsNone(r["facts"]["plugin_data_removed"])
        self.assertIn("plunge-dev-dungeon", os.listdir(self.data))
        self.assertTrue(any("plunge-dev-dungeon" in n for n in r["needs_user"]))


class LauncherHelpersTest(unittest.TestCase):
    def test_file_blocks_are_known_by_their_path(self):
        path = "/tmp/run/games/live1a2b/main.luau"
        for b in ({"path": path}, {"args": ["file://%s#L42" % path]}, {"title": "main.luau", "url": "file://" + path},
                  {"command": path + ":12"}):
            self.assertTrue(live.file_matches(b, path), b)
        for b in ({"title": "main.luau"}, {"path": "/tmp/other/main.luau"}, {"cwd": os.path.dirname(path)}):
            self.assertFalse(live.file_matches(b, path), b)

    def test_hidden_blocks_are_found_wherever_they_nest(self):
        listing = {"sessions": [{"id": 1, "tabs": [{"id": 2, "title": "t", "blocks": [
            {"id": 3, "program": "x", "under": {"id": 4, "title": "Plunge"}}]}], "parked": [{"id": 5, "cwd": "/"}]}]}
        self.assertEqual(live.block_like_ids(listing), {3, 4, 5})
        self.assertIn(("any", 4), live.listing_ids(listing))  # the leftover check sees a block nested in another

    def test_dev_ids(self):
        for ok in ("plunge-dev", "plunge-dev-dungeon", "plunge-dev-live1a2b"):
            self.assertTrue(live.DEV_ID_RE.match(ok))
        for bad in ("plunge", "plunge-dungeon", "plunge-devx", "plunge-dev-"):
            self.assertFalse(live.DEV_ID_RE.match(bad))


FULL = "tick=1 every=40 upd=40 sim=1000 host=1000 stale-ms=1/2/3 stale-n=4 dt=1/2/3"


class ClockMeasureTest(unittest.TestCase):
    class Session:
        """Reads only `tree`: the stage is unloaded for `loading` polls, then `.bench-status` answers each
        text of `texts` in turn (the last one for good)."""

        def __init__(self, texts, game="bench", loading=0):
            self.texts = list(texts)
            self.loading = loading
            self.args = type("A", (), {"game": game, "size": None})()
            self.sent = []

        def ctl(self, *args, allow_fail=False):
            self.sent.append(args)
            if args[0] != "tree":
                return 0, '{"ok":true}'
            if args[1] == clock_measure.LOADED:
                if self.loading > 0:
                    self.loading -= 1
                    return 0, '{"ok":true,"count":0,"nodes":[]}'  # what tree answers for no match
                return 0, '{"ok":true,"count":1,"nodes":[{"tag":"div"}]}'
            text = self.texts.pop(0) if len(self.texts) > 1 else (self.texts[0] if self.texts else None)
            if text is None:
                return self._fail(allow_fail)
            # Like the bundle: the status split over several `.bench-status` nodes (3 pairs each), plus an
            # empty spare one.
            pairs = text.split()
            nodes = [{"class": "bench-status", "text": " ".join(pairs[i:i + 3])} for i in range(0, len(pairs), 3)]
            nodes.append({"class": "bench-status", "text": ""})
            return 0, json.dumps({"ok": True, "nodes": nodes})

        def _fail(self, allow_fail):
            if not allow_fail:
                raise live.Stop("ctl failed")
            return 1, '{"ok":false,"error":"no element matches"}'

        def abort(self, reason):
            raise live.Stop(reason)

        def log(self, *a, **k):
            pass

    class FakeTime:
        def __init__(self):
            self.t = 0.0

        def sleep(self, s):
            self.t += s

        def monotonic(self):
            return self.t

    def setUp(self):
        real = clock_measure.time
        clock_measure.time = self.FakeTime()
        self.addCleanup(setattr, clock_measure, "time", real)

    def test_waits_for_the_staged_load_and_a_complete_status_before_any_input(self):
        s = self.Session(["tick=1 every=1 upd=1", "tick=2 every=2 upd=2 sim=1 host=1", FULL], loading=3)
        clock_measure.measure(s)
        first_other = next(i for i, a in enumerate(s.sent) if a[0] != "tree")
        self.assertEqual(s.sent[first_other][0], "perf")
        reads = s.sent[:first_other]
        self.assertEqual(sum(1 for a in reads if a[1] == clock_measure.LOADED), 6)  # 3 unloaded + 3 status polls
        self.assertLess(clock_measure.time.t, 60)

    def test_never_ready_stops_after_20_s_with_no_input(self):
        for texts, loading, why in (([FULL], 10 ** 6, "stage not loaded"),
                                    (["tick=1 every=1 upd=1 sim=1 host=1"], 0, "lacks stale-n"),
                                    ([], 0, "no .bench-status")):
            with self.subTest(why=why):
                clock_measure.time = self.FakeTime()
                s = self.Session(texts, loading=loading)
                with self.assertRaisesRegex(live.Stop, "not ready after 20 s: .*%s" % re.escape(why)):
                    clock_measure.measure(s)
                self.assertTrue(all(a[0] == "tree" for a in s.sent))
                self.assertGreaterEqual(clock_measure.time.t, 20)

    def test_other_games_are_refused_before_anything_is_sent(self):
        s = self.Session([FULL], game="dungeon")
        with self.assertRaisesRegex(live.Stop, "bench game only"):
            clock_measure.measure(s)
        self.assertEqual(s.sent, [])

    def test_only_bench_keys_are_sent(self):
        s = self.Session([FULL])
        with self.assertRaisesRegex(live.Stop, "not a bench key"):
            clock_measure.key(s, "m")
        self.assertEqual(s.sent, [])

    def test_no_staleness_samples_fail_the_check(self):
        text = "tick=1 every=40 upd=40 sim=1000 host=1000 stale-ms=- stale-n=- dt=1/2/3"
        s = self.Session([text])
        r = clock_measure.measure(s)
        self.assertFalse(r["pass"]["stale_samples_p16"])
        self.assertFalse(r["idle_p8"]["pass_stale"])
        sent_keys = {a[1] for a in s.sent if a[0] in ("key", "keydown", "keyup")}
        self.assertTrue(sent_keys <= clock_measure.BENCH_KEYS)


class DemoMeasureTest(unittest.TestCase):
    class FakeTime:
        def __init__(self):
            self.t = 0.0

        def sleep(self, s):
            self.t += s

        def monotonic(self):
            return self.t

    class Session:
        """A demo block: loads after `loading` reads, title -> Enter -> level -> Escape -> pause; the tick runs at
        `rate` steps/s on the fake clock, so each `expect-node` crossing takes 50 / rate s."""

        def __init__(self, clock, game="dungeon", loading=0, rate=60.0, enter_works=True, frames=300, cpu95=6.0):
            self.clock = clock
            self.args = type("A", (), {"game": game, "size": None})()
            self.loading = loading
            self.rate = rate
            self.enter_works = enter_works
            self.frames = frames
            self.cpu95 = cpu95
            self.scene = "title"
            self.sent = []
            self.mark = None

        def ctl(self, *args, allow_fail=False):
            self.sent.append(args)
            verb = args[0]
            if verb == "tree":
                sel = args[1]
                if sel == demo_measure.LOADED:
                    hit = self.loading <= 0
                    self.loading -= 1
                elif "data-scene" in sel:
                    hit = ("'%s'" % self.scene) in sel
                else:
                    hit = True
                nodes = [{"tag": "div", "rect": [0, 0, 100, 60]}] if hit else []
                return 0, json.dumps({"ok": True, "count": len(nodes), "nodes": nodes})
            if verb == "key" and args[1] == "Enter" and self.enter_works and self.scene == "title":
                self.scene = "level"
            if verb == "key" and args[1] == "Escape" and self.scene == "level":
                self.scene = "pause"
            if verb == "expect-node":
                self.clock.t += 50.0 / self.rate
            if verb == "perf" and args[1] == "mark":
                self.mark = self.clock.t
            if verb == "perf" and args[1] == "since":
                secs = self.clock.t - self.mark
                return 0, json.dumps({"frames": self.frames * secs / 5.0, "seconds": secs,
                                      "cpu": {"p50": 2.0, "p95": self.cpu95}, "gpu": {"p50": 1.0, "p95": 2.0},
                                      "update": {"p50": 0.5, "p95": 1.0}})
            return 0, '{"ok":true}'

        def abort(self, reason):
            raise live.Stop(reason)

        def log(self, *a, **k):
            pass

    def setUp(self):
        real = demo_measure.time
        self.clock = demo_measure.time = self.FakeTime()
        self.addCleanup(setattr, demo_measure, "time", real)

    def verbs(self, s):
        return [a[0] + " " + a[1] if len(a) > 1 and a[0] in ("key", "keydown", "keyup", "perf") else a[0]
                for a in s.sent]

    def test_a_clean_run_starts_times_both_windows_and_pauses(self):
        s = self.Session(self.clock, loading=3)
        r = demo_measure.measure(s)
        self.assertEqual(r["idle"]["steps/s"], 60.0)
        self.assertEqual(r["run_right"]["ticks"], 300)
        self.assertTrue(all(r["pass"].values()), r["pass"])
        v = [x for x in self.verbs(s) if x != "tree"]
        self.assertEqual(v[0], "key Enter")  # nothing but reads before the start
        self.assertLess(v.index("keydown ArrowRight"), v.index("keyup ArrowRight"))
        held = v[v.index("keydown ArrowRight"):v.index("keyup ArrowRight")]
        self.assertEqual(held.count("expect-node"), 7)
        self.assertIn("perf mark", held)
        self.assertIn("perf since", held)
        self.assertEqual(v[-1], "key Escape")
        self.assertIn("shot", v)

    def test_slow_steps_or_frames_or_cpu_fail_their_checks(self):
        s = self.Session(self.clock, rate=58.0, frames=120, cpu95=20.0)
        p = demo_measure.measure(s)["pass"]
        self.assertFalse(p["steps_60_idle"])
        self.assertFalse(p["drawn_30"])
        self.assertFalse(p["cpu_p95_under_16ms"])
        self.assertTrue(p["pause_scene"])

    def test_no_level_after_enter_stops_within_10_s(self):
        s = self.Session(self.clock, enter_works=False)
        with self.assertRaisesRegex(live.Stop, "level scene"):
            demo_measure.measure(s)
        self.assertNotIn("perf mark", self.verbs(s))
        self.assertLessEqual(self.clock.t, 10.5)

    def test_never_loaded_stops_after_20_s_with_reads_only(self):
        s = self.Session(self.clock, loading=10 ** 6)
        with self.assertRaisesRegex(live.Stop, "data-loaded not seen within 20 s"):
            demo_measure.measure(s)
        self.assertEqual(set(a[0] for a in s.sent), {"tree"})

    def test_other_games_are_refused(self):
        s = self.Session(self.clock, game="bench")
        with self.assertRaisesRegex(live.Stop, "dungeon or platformer"):
            demo_measure.measure(s)
        self.assertEqual(s.sent, [])


if __name__ == "__main__":
    unittest.main()
