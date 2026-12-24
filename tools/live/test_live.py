"""Unit tests for tools/live/live.py with every external command faked (no Tern, no ioreg, no window).

    python3 -m unittest tools/live/test_live.py
"""
import importlib.util
import json
import os
import plistlib
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import live  # noqa: E402

_spec = importlib.util.spec_from_file_location("clock_measure", os.path.join(HERE, "measures", "clock.py"))
clock_measure = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(clock_measure)

USER_SESSION = {"id": 10, "name": "Foglet Home", "shown": True, "parked": [],
                "tabs": [{"id": 11, "shown": True, "blocks": [{"id": 3 * 2 ** 44 + 5, "program": "/bin/zsh"}]}]}


class FakeProc:
    def __init__(self, world, pid):
        self.world = world
        self.pid = pid
        self.returncode = None

    def poll(self):
        return self.returncode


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

    def now(self):
        return self.t

    def socket_ready(self, path):
        return self.alive and path == self.sock

    def launch(self, cmd, log_path, env):
        self.calls.append(("launch",) + tuple(cmd))
        assert cmd[:2] == ["tern", "--control"]
        self.sock, self.rundir = cmd[2], cmd[3]
        os.makedirs(env["STENCIL_LOG_DIR"], exist_ok=True)
        with open(os.path.join(env["STENCIL_LOG_DIR"], "tern.log"), "w") as f:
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
        self.alive = False
        self.proc.returncode = 0
        self.detached = [s for s in self.ours if s["tabs"]]
        self.ours = []

    def _close(self, pane):
        for s in self.ours:
            for t in s["tabs"]:
                t["blocks"] = [b for b in t["blocks"] if b["id"] != pane]
            s["tabs"] = [t for t in s["tabs"] if t["blocks"]]
        self.ours = [s for s in self.ours if s["tabs"]]

    def _open_block(self):
        block = {"id": 104, "program": self.block_program, "title": "Plunge Bench", "focused": True}
        if self.block_in_user_session:
            USER_TAB = json.loads(json.dumps(USER_SESSION))
            USER_TAB["tabs"][0]["blocks"].append(block)
            self.ours.append(USER_TAB)
        else:
            self.ours[0]["tabs"].append({"id": 103, "shown": True, "blocks": [block]})
        self.focused = 104
        if self.idle_after_open is not None:
            self.idle = self.idle_after_open

    def _build(self, cmd):
        out = cmd[cmd.index("--out") + 1]
        gain = cmd[cmd.index("--max-gain") + 1]
        os.makedirs(os.path.join(out, "bin"))
        os.makedirs(os.path.join(out, "tests"))
        with open(os.path.join(out, "plugin.toml"), "w") as f:
            f.write('# Generated by tools/build.py\nid = "bench"\nname = "Bench"\n\n'
                    '[[blocks]]\nid = "bench"\ntitle = "Plunge Bench"\n')
        with open(os.path.join(out, "host.luau"), "w") as f:
            f.write('local HELPER_ARGS: { string } = { "--max-gain", "%s" } -- plunge:helper\n' % gain)
        open(os.path.join(out, "bin", "plunge-helper"), "w").close()
        return 0, "", ""

    def sh(self, cmd, timeout=30, env=None):
        self.calls.append(tuple(cmd))
        key = " ".join(cmd[:3]) if cmd[0] == "tern" and cmd[1] != "ctl" else (
            "ctl " + cmd[4] if cmd[:2] == ["tern", "ctl"] else cmd[0])
        if key in self.raise_on:
            raise self.raise_on[key]
        if cmd[0] == sys.executable:
            return self._build(cmd)
        if cmd[0] == "ioreg":
            if cmd[1:3] == ["-c", "IOHIDSystem"]:
                return self.idle_probe_code, '  | "HIDIdleTime" = %d\n' % int(self.idle * 1e9), ""
            if cmd[1:3] == ["-n", "Root"]:
                user = {"kCGSSessionOnConsoleKey": True}
                if self.locked:
                    user["CGSSessionScreenIsLocked"] = True
                d = {"IOConsoleLocked": False, "IOConsoleUsers": [user]}
                return self.lock_probe_code, plistlib.dumps(d).decode(), ""
            return 0, '"CurrentPowerState" = 4\n', ""
        if cmd[0] in ("caffeinate",):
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
                if not self.alive:
                    return 1, "", "no window 3"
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
        self.saved = {k: getattr(live, k) for k in ("sh", "launch", "socket_ready", "sleep", "clock")}
        live.sh = self.w.sh
        live.launch = self.w.launch
        live.socket_ready = self.w.socket_ready
        live.sleep = self.w.sleep
        live.clock = self.w.now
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
        """Abort: nothing closed, nothing but quit after the stop, unlinked, quota counted."""
        self.assertEqual(self.w.closes(), [])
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
                           (lambda w: setattr(w, "idle", 120.0), "user active")):
            w = World(self.tmp + "/" + why.replace(" ", "-"))
            setup(w)
            live.sh, live.sleep, live.clock = w.sh, w.sleep, w.now
            ok, reason, _ = live.start_gate()
            self.assertFalse(ok)
            self.assertIn(why, reason)
        live.sh, live.sleep, live.clock = self.w.sh, self.w.sleep, self.w.now
        self.w.locked = True
        self.assertEqual(self.run_live("--wait", "600"), live.EXIT_POSTPONED)
        self.assertEqual(self.quota_used(), 0)
        self.assertFalse(any(c[:3] == ("tern", "plugin", "link") for c in self.w.calls))
        self.assertFalse(any(c[0] == "launch" for c in self.w.calls))
        self.assertGreaterEqual(self.w.t - 1000.0, 540)  # waited, re-checking every 60 s

    def test_wake_does_not_count_as_the_user_coming_back(self):
        self.assertFalse(live.user_back(39.0, self.w.now() - 40.0))  # idle reset by our own wake 40 s ago
        self.assertTrue(live.user_back(5.0, self.w.now() - 40.0))  # input after the wake
        self.assertTrue(live.user_back(39.0, None))
        self.assertFalse(live.user_back(61.0, None))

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
        self.assertTrue(r["needs_user"])  # our session was left for the user, never closed by us
        self.assertTrue(any("left something behind" in n for n in self.w.notes))
        self.assertIn("Needs the user", r["progress_line"])

    def test_user_coming_back_mid_measure_aborts_before_the_next_input(self):
        self.w.idle_after_open = 10.0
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
        self.assertTrue(any("window process" in n for n in r["needs_user"]))
        self.assertTrue(any("link state" in n for n in r["needs_user"]))
        self.assertEqual(self.w.closes(), [])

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


class ClockMeasureTest(unittest.TestCase):
    class Session:
        def __init__(self, tree, game="bench"):
            self.tree = tree
            self.args = type("A", (), {"game": game, "size": None})()
            self.sent = []

        def ctl(self, *args, allow_fail=False):
            self.sent.append(args)
            return 0, json.dumps(self.tree) if args[0] == "tree" else '{"ok":true}'

        def abort(self, reason):
            raise live.Stop(reason)

        def log(self, *a, **k):
            pass

    def test_missing_bench_status_or_other_game_stops_before_input(self):
        s = self.Session({"ok": True, "nodes": []})
        with self.assertRaisesRegex(live.Stop, "bench-status"):
            clock_measure.measure(s)
        self.assertEqual([a[0] for a in s.sent], ["tree"])
        s = self.Session({"ok": True, "nodes": []}, game="dungeon")
        with self.assertRaisesRegex(live.Stop, "bench game only"):
            clock_measure.measure(s)
        self.assertEqual(s.sent, [])

    def test_only_bench_keys_are_sent(self):
        s = self.Session({})
        with self.assertRaisesRegex(live.Stop, "not a bench key"):
            clock_measure.key(s, "m")
        self.assertEqual(s.sent, [])

    def test_no_staleness_samples_fail_the_check(self):
        text = "tick=1 every=40 upd=40 sim=1000 host=1000 stale-ms=- stale-n=- dt=1/2/3"
        s = self.Session({"ok": True, "nodes": [{"text": text}]})
        clock_measure.time = type("T", (), {"sleep": staticmethod(lambda _s: None)})
        try:
            r = clock_measure.measure(s)
        finally:
            import time as _time
            clock_measure.time = _time
        self.assertFalse(r["pass"]["stale_samples_p16"])
        self.assertFalse(r["idle_p8"]["pass_stale"])
        sent_keys = {a[1] for a in s.sent if a[0] in ("key", "keydown", "keyup")}
        self.assertTrue(sent_keys <= clock_measure.BENCH_KEYS)


if __name__ == "__main__":
    unittest.main()
