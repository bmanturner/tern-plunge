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
            return 0, json.dumps({"sessions": [USER_SESSION], "detached": self.detached}), ""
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
            json.dump({"max": 20, "used": 19, "sessions": []}, f)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_OK)
        self.assertEqual(self.quota_used(), 20)
        calls = len(self.w.calls)
        self.assertEqual(self.run_live("--dry-run"), live.EXIT_QUOTA)
        self.assertEqual(len(self.w.calls), calls)  # nothing ran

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
