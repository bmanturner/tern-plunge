"""`plunge update`: Plunge's own checkout (fast-forward to the latest release tag, then `plunge setup`) and the
friends' games installed from git (`tern plugin install SRC --force` when their repository moved). The launcher
runs `--auto` each time it opens: at most once a day, one update at a time.

Contract: docs/design/tinkerers.md ("The CLI"); reference: docs/cli.md ("update").
"""

import fcntl
import json
import os
import re
import subprocess
import sys
import time

from . import share
from .core import BIN, REPO, read_json, run, same_path, version, write_json
from .games import Tern, known_games

UPDATE_JSON = "update.json"  # in $PLUNGE_HOME: the last check's time and result
LOCK = "update.lock"  # in $PLUNGE_HOME: held (flock) while an update runs
AUTO_EVERY = 20 * 3600  # --auto checks again this long after a check that reached everything
RETRY_EVERY = 3600  # ...and this long after one that couldn't (offline, or a step failed)
GIT_TIMEOUT = 30
RELEASE_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")  # tools/release.py tags vX.Y.Z
SETUP_TIMEOUT = 3600  # a helper rebuild with cargo takes minutes


def git_env(ctx):
    """Git never asks anything: no terminal prompt, no credential manager dialog, ssh in batch mode."""
    env = dict(ctx.environ)
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GCM_INTERACTIVE"] = "never"
    env["GIT_SSH_COMMAND"] = (ctx.environ.get("GIT_SSH_COMMAND") or "ssh") + " -o BatchMode=yes"
    return env


def _last_line(text):
    lines = [l.strip() for l in (text or "").strip().splitlines() if l.strip()]
    return lines[-1] if lines else ""


def skip_reason(ctx, auto, now):
    """Why `--auto` does nothing now ("off", "recent"), else None. A plain `plunge update` always checks."""
    if not auto:
        return None
    if not ctx.auto_update:
        return "off"
    last = read_json(os.path.join(ctx.home, UPDATE_JSON), {})
    at = last.get("checkedAt") if isinstance(last, dict) else None
    if isinstance(at, (int, float)) and 0 <= now - at < (AUTO_EVERY if last.get("complete") else RETRY_EVERY):
        return "recent"
    return None


def lock(ctx):
    """The update lock (held until this process ends), or None when another update holds it."""
    os.makedirs(ctx.home, exist_ok=True)
    f = open(os.path.join(ctx.home, LOCK), "a")
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        f.close()
        return None
    return f


# --- Plunge itself ---------------------------------------------------------------------------------

def _plunge(state, before, after=None, head=None, tip=None, message=None):
    """`from`/`to`: versions (this checkout's, the latest release's); `fromCommit`/`toCommit`: short commits."""
    return {"state": state, "from": before, "to": after, "fromCommit": head[:7] if head else None,
            "toCommit": tip[:7] if tip else None, "message": message}


def latest_release(tags):
    """The highest `vX.Y.Z` tag among `tags` (by number, so v0.10.0 beats v0.9.0), or None."""
    found = [(tuple(int(n) for n in m.groups()), t) for t in tags for m in [RELEASE_TAG.match(t)] if m]
    return max(found)[1] if found else None


def update_plunge(ctx, out):
    """Fast-forwards the checkout bin/plunge lives in to the latest release (the highest `vX.Y.Z` tag of its
    upstream remote), staying on its branch, then rebuilds with `plunge setup`. Commits on the branch past the
    release are not pulled. Leaves alone a checkout that is not on a branch with an upstream, has tracked
    changes, is past the release already (a development checkout) or has commits of its own beside it (never
    merges or rebases them)."""
    before = version()
    git = ctx.tool("git")
    if not git:
        return _plunge("not-git", before, message="git not found")
    env = git_env(ctx)

    def g(*args):
        return run([git] + list(args), cwd=REPO, timeout=GIT_TIMEOUT, env=env)

    code, top, _ = g("rev-parse", "--show-toplevel")
    if code != 0 or not same_path(top.strip(), REPO):
        return _plunge("not-git", before)
    head = g("rev-parse", "HEAD")[1].strip()
    if g("symbolic-ref", "-q", "HEAD")[0] != 0 or g("rev-parse", "--verify", "-q", "@{u}")[0] != 0:
        return _plunge("no-upstream", before, head=head)
    if g("status", "--porcelain", "--untracked-files=no")[1].strip():
        return _plunge("changed", before, head=head)
    out.progress("Checking Plunge for updates…")
    code, _o, err = g("fetch", "--tags", "--quiet")  # the branch's remote, its tags included
    if code != 0:
        return _plunge("offline", before, head=head, message=_last_line(err) or "git fetch failed")
    tag = latest_release(g("tag", "--list", "v*")[1].split())
    if tag is None:
        return _plunge("current", before, head=head, message="no release yet")
    after = tag[1:]
    tip = g("rev-parse", "--verify", "-q", tag + "^{commit}")[1].strip()
    if tip == head or g("merge-base", "--is-ancestor", tip, head)[0] == 0:
        return _plunge("current", before, after, head, tip)
    if g("merge-base", "--is-ancestor", head, tip)[0] != 0:
        return _plunge("ahead", before, after, head, tip)
    out.progress("Updating Plunge to %s…" % after)
    code, o, err = g("merge", "--ff-only", "--quiet", tip)
    if code != 0:
        return _plunge("failed", before, after, head, tip, _last_line(err or o) or "git merge --ff-only failed")
    return _plunge("updated", before, after, head, tip, rebuild(out))


def rebuild(out):
    """`plunge setup` from the updated checkout: its own code (not this process's, loaded before the merge)
    rebuilds the helper, the launcher and the demos and keeps them linked. None, or why it didn't finish."""
    out.progress("Rebuilding (plunge setup)…")
    try:
        p = subprocess.run([sys.executable, BIN, "setup", "--json"], cwd=REPO, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, timeout=SETUP_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired) as err:
        return "plunge setup didn't finish: %s" % err
    try:
        body = json.loads(_last_line(p.stdout.decode("utf-8", "replace")))
    except ValueError:
        return "plunge setup didn't finish (exit %d)" % p.returncode
    if body.get("ok"):
        return None
    return (body.get("error") or {}).get("message") or "plunge setup failed"


# --- friends' games --------------------------------------------------------------------------------

def install_source(origin):
    """What `tern plugin install` takes to install the same package again, or None. Tern installs a
    repository's sub-folder only in its `github.com/OWNER/REPO/PATH` form; other git URLs only whole."""
    path = (origin.get("path") or "").strip("/")
    m = share.GITHUB.match(origin["url"])
    if m:
        return "github.com/%s/%s" % m.groups() + ("/" + path if path else "")
    return None if path else origin["url"]


def update_friend(tern, git, env, friend, out):
    r = {"id": friend["id"], "name": friend["name"], "origin": friend["from"], "state": "no-origin",
         "from": None, "to": None, "message": None}
    origin = share.read_origin(os.path.join(tern.plugin_dir(), friend["id"]))
    src = install_source(origin) if origin else None
    if src is None:
        return r
    commit = origin.get("commit") if isinstance(origin.get("commit"), str) else ""
    r["from"] = commit[:7] or None
    if not git:
        r.update(state="offline", message="git not found")
        return r
    code, o, err = run([git, "ls-remote", origin["url"], "HEAD"], timeout=GIT_TIMEOUT, env=env)
    tip = o.split()[0] if code == 0 and o.split() else None
    if tip is None:
        r.update(state="offline", message=_last_line(err) or "no default branch there")
        return r
    r["to"] = tip[:7]
    if tip == commit:
        r["state"] = "current"
        return r
    out.progress("Updating %s…" % friend["name"])
    code, o, err = run([tern.exe, "plugin", "install", src, "--force"], timeout=300)
    if code != 0:
        r.update(state="failed", message=_last_line(err or o) or "tern plugin install failed")
    else:
        r["state"] = "updated"
    return r


def update_friends(ctx, out):
    """Every friend's game installed from git whose repository's default branch moved since: installed
    again. Linked ids are never friends, so never touched."""
    tern = Tern(ctx)
    if not tern.exe:
        return []
    friends = share.friends(ctx, tern, known_games(ctx, prune=False))
    if not friends:
        return []
    git = ctx.tool("git")
    env = git_env(ctx)
    return [update_friend(tern, git, env, f, out) for f in friends]


# --- the command -----------------------------------------------------------------------------------

def run_update(ctx, out, auto):
    """{skipped, plunge, friends}; records the check in update.json."""
    now = time.time()
    skipped = skip_reason(ctx, auto, now)
    held = None if skipped else lock(ctx)
    if not skipped and held is None:
        skipped = "busy"
    if skipped:
        return {"skipped": skipped, "plunge": None, "friends": []}
    try:
        friends = update_friends(ctx, out)  # first: they need nothing of the checkout the Plunge step may move
        plunge = update_plunge(ctx, out)
        trouble = ("offline", "failed")
        rebuild_failed = plunge["state"] == "updated" and plunge["message"]
        complete = plunge["state"] not in trouble and not rebuild_failed and all(
            f["state"] not in trouble for f in friends)
        write_json(os.path.join(ctx.home, UPDATE_JSON), {"checkedAt": int(now), "complete": complete,
                                                         "plunge": plunge, "friends": friends})
        return {"skipped": None, "plunge": plunge, "friends": friends}
    finally:
        held.close()


PLUNGE_LINES = {
    "ahead": "Plunge's checkout has commits of its own beside the latest release; left as it is.",
    "changed": "Plunge's checkout has changes (git status); left as it is.",
    "no-upstream": "Plunge's checkout isn't on a branch that tracks an upstream one; left as it is.",
    "not-git": "Plunge isn't a git checkout here, so it can't update itself.",
}


def say_result(ctx, out, result):
    skipped = result["skipped"]
    if skipped == "off":
        why = ("while PLUNGE_AUTO_UPDATE=off" if (ctx.environ.get("PLUNGE_AUTO_UPDATE") or "").lower() == "off"
               else "(plunge config auto-update on turns it on)")
        out.say("Auto-update is off %s. plunge update checks now." % why)
        return
    if skipped == "recent":
        last = read_json(os.path.join(ctx.home, UPDATE_JSON), {}) or {}
        hours = int((time.time() - last.get("checkedAt", time.time())) // 3600)
        out.say("Checked %s. plunge update checks again now." % (
            "less than an hour ago" if hours < 1 else "%d h ago" % hours))
        return
    if skipped == "busy":
        out.say("Another plunge update is running. Try again in a minute.")
        return
    lines = []
    for f in result["friends"]:
        where = f["origin"] or "its repository"
        if f["state"] == "updated":
            lines.append("%s updated from %s (%s → %s)." % (f["name"], where, f["from"] or "?", f["to"]))
        elif f["state"] == "offline":
            lines.append("Couldn't reach %s for %s (%s); trying again later." % (where, f["name"], f["message"]))
        elif f["state"] == "failed":
            lines.append("%s didn't update: %s" % (f["name"], f["message"]))
    p = result["plunge"]
    if p["state"] == "updated":
        lines.append("Plunge updated (%s → %s)." % (p["from"] or "?", p["to"]))
        if p["message"]:
            lines.append("Its rebuild didn't finish: %s. Run plunge setup." % p["message"])
    elif p["state"] == "offline":
        lines.append("Couldn't reach Plunge's upstream (%s); trying again later." % p["message"])
    elif p["state"] == "failed":
        lines.append("Plunge didn't update: %s" % p["message"])
    elif p["state"] in PLUNGE_LINES:
        lines.append(PLUNGE_LINES[p["state"]])
    for line in lines or ["Everything is up to date."]:
        out.say(line)
