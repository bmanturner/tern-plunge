"""The `plunge play` watcher: polls the game folder about 4 times a second and rebuilds on change.

Detached watchers (the launcher's) also exit when the game folder disappears, when the game is no longer
linked, or when the launcher ($PLUNGE_ID) is no longer linked, checked every 5 s, so nothing outlives an
unlink. "No longer" means: was linked at some point while this watcher ran.
"""

import fcntl
import os
import signal
import sys
import time
from contextlib import contextmanager

from .builder import build_game, format_error
from .core import BIN
from .games import SKIP_DIRS, Tern, spawn_detached, watcher_pid

POLL = 0.25
LINK_CHECK = 5.0


def snapshot(folder):
    """{relative path: (mtime_ns, size)} for every file outside .plunge/, gen/ and hidden folders."""
    snap = {}
    for root, dirs, files in os.walk(folder):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not d.startswith(".")]
        for f in files:
            p = os.path.join(root, f)
            try:
                st = os.stat(p)
            except OSError:
                continue
            snap[os.path.relpath(p, folder)] = (st.st_mtime_ns, st.st_size)
    return snap


def pid_path(game):
    return game.path(".plunge", "watch.pid")


def write_pid(game, pid):
    os.makedirs(game.plunge_dir, exist_ok=True)
    with open(pid_path(game), "w") as f:
        f.write("%d\n" % pid)


def clear_pid(game):
    try:
        with open(pid_path(game), "r") as f:
            if int(f.read().strip()) != os.getpid():
                return
        os.unlink(pid_path(game))
    except (OSError, ValueError):
        pass


@contextmanager
def watch_lock(game):
    """Serializes "is a watcher running? else start one" between concurrent `play --detach` calls."""
    os.makedirs(game.plunge_dir, exist_ok=True)
    with open(game.path(".plunge", "watch.lock"), "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def start_detached(ctx, game):
    """Starts a detached watcher unless one runs. Returns (pid, started)."""
    with watch_lock(game):
        pid = watcher_pid(game)
        if pid is not None:
            return pid, False
        ctx.refuse_if_stopped()
        cmd = [sys.executable, BIN, "_watch", game.dir]
        pid = spawn_detached(cmd, game.dir, game.path(".plunge", "play.log"), env=dict(ctx.environ))
        write_pid(game, pid)
        return pid, True


def _stamp():
    return time.strftime("%H:%M:%S")


def rebuild(ctx, game, tern, say):
    """One build and, when it worked, a link if the id isn't linked to this folder yet."""
    r = build_game(ctx, game, log=say)
    if not r["ok"]:
        say("%s  %s  (fix it and save)" % (_stamp(), format_error(r["error"])))
        return r
    linked = tern.ensure_linked(game.plugin_id, game.build_dir) if tern.exe else False
    if linked:
        say("%s  built and linked as %s (%.1fs)" % (_stamp(), game.plugin_id, r["seconds"]))
    else:
        say("%s  rebuilt%s (%.1fs)" % (_stamp(), "" if r["changed"] else ", package unchanged", r["seconds"]))
    return r


def watch(ctx, game, detached, first_build, say):
    """Runs until Ctrl-C/SIGTERM, or (detached) one of the exit conditions. `first_build`: build before
    watching (detached watchers do the first build themselves)."""
    def on_term(_sig, _frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, on_term)
    write_pid(game, os.getpid())
    tern = Tern(ctx)
    game_json = game.path("game.json")
    was_linked = launcher_was_linked = False
    try:
        snap = snapshot(game.dir)
        if ctx.stopped():
            say("%s  plunge is stopped; bye" % _stamp())
            return "stopped-all"
        if first_build:
            say("%s  building %s" % (_stamp(), game.plugin_id))
            rebuild(ctx, game, tern, say)
        last_check = 0.0
        while True:
            if detached and time.time() - last_check >= LINK_CHECK:
                last_check = time.time()
                ids = tern.ids(fresh=True)
                if game.plugin_id in ids:
                    was_linked = True
                elif was_linked:
                    say("%s  %s is no longer linked; bye" % (_stamp(), game.plugin_id))
                    return "unlinked"
                if ctx.id_base in ids:
                    launcher_was_linked = True
                elif launcher_was_linked:
                    say("%s  the launcher (%s) is no longer linked; bye" % (_stamp(), ctx.id_base))
                    return "launcher-unlinked"
            time.sleep(POLL)
            if ctx.stopped():
                say("%s  plunge is stopped; bye" % _stamp())
                return "stopped-all"
            if not os.path.isfile(game_json):
                say("%s  %s is gone; bye" % (_stamp(), game.dir))
                return "gone"
            now = snapshot(game.dir)
            if now != snap:
                snap = now
                rebuild(ctx, game, tern, say)
                if game.plugin_id in tern.ids():
                    was_linked = True
    except KeyboardInterrupt:
        return "stopped"
    finally:
        if os.path.isdir(game.plunge_dir):
            clear_pid(game)
