"""Shared ground for the `plunge` CLI: where things live, settings, tool lookup, output and errors.

Contract: docs/design/tinkerers.md ("Names, folders and environment", "The CLI").
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BIN = os.path.join(REPO, "bin", "plunge")
BUILD_PY = os.path.join(REPO, "tools", "build.py")
LAUNCHER_BUILD_PY = os.path.join(REPO, "tools", "launcher_build.py")
STARTERS_DIR = os.path.join(REPO, "starters")
GAMES_SRC = os.path.join(REPO, "games")
HELPER_DIR = os.path.join(REPO, "helper")
HELPER_BIN = os.path.join(HELPER_DIR, "target", "release", "plunge-helper")
PROMPT_MD = os.path.join(REPO, "docs", "agent-prompt.md")
VERSION_FILE = os.path.join(REPO, "VERSION")  # Plunge's version, the one source (tools/release.py writes it)

STARTERS = ("blank", "topdown", "platformer", "tiny")
DEMOS = ("dungeon", "platformer", "gallery")
TOOL_NAMES = ("tern", "luau", "luau-analyze", "cargo")
USUAL_DIRS = ("/Applications/Tern.app/Contents/MacOS", "/opt/homebrew/bin", "/usr/local/bin", "~/.cargo/bin")
STOP_ALL = "stop-all"  # in $PLUNGE_HOME: while it exists nothing starts, builds into a link or links


class CliError(Exception):
    """A failure the user sees as `{"ok": false, "error": {"code", "message"}}` (exit 1, or 2 for usage)."""

    def __init__(self, code, message, exit_code=1, extra=None):
        Exception.__init__(self, message)
        self.code = code
        self.message = message
        self.exit_code = exit_code
        self.extra = extra or {}


# --- files -----------------------------------------------------------------------------------------

def read_json(path, default=None):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, value, indent=2):
    """Writes atomically (temporary file in the same folder, then rename)."""
    folder = os.path.dirname(path)
    os.makedirs(folder, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=folder)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(value, f, indent=indent)
            f.write("\n")
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def version():
    """This checkout's Plunge version (`0.1.0`), from VERSION; None when it is missing."""
    try:
        with open(VERSION_FILE, "r", encoding="utf-8") as f:
            return f.read().strip() or None
    except OSError:
        return None


def same_path(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


# --- where things live -----------------------------------------------------------------------------

def plunge_home(environ=None):
    e = os.environ if environ is None else environ
    if e.get("PLUNGE_HOME"):
        return os.path.abspath(os.path.expanduser(e["PLUNGE_HOME"]))
    base = e.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    return os.path.join(base, "plunge")


class Ctx:
    """One command's view of the machine: Plunge home, settings, registry, id base and tools."""

    def __init__(self, environ=None):
        self.environ = os.environ if environ is None else environ
        self.home = plunge_home(self.environ)
        self.config_path = os.path.join(self.home, "config.json")
        self.registry_path = os.path.join(self.home, "games.json")
        self.config = read_json(self.config_path, {}) or {}
        if not isinstance(self.config, dict):
            self.config = {}
        self.id_base = self.environ.get("PLUNGE_ID") or "plunge"
        self._tools = {}

    # settings
    @property
    def games_dir(self):
        if self.environ.get("PLUNGE_GAMES_DIR"):
            return os.path.abspath(os.path.expanduser(self.environ["PLUNGE_GAMES_DIR"]))
        if self.config.get("gamesDir"):
            return os.path.abspath(os.path.expanduser(self.config["gamesDir"]))
        return os.path.join(os.path.expanduser("~"), "Plunge")

    @property
    def auto_update(self):
        """Does `plunge update --auto` (the launcher's daily check) run? $PLUNGE_AUTO_UPDATE (on|off) wins over
        config.json's autoUpdate; on by default."""
        env = (self.environ.get("PLUNGE_AUTO_UPDATE") or "").lower()
        if env in ("on", "off"):
            return env == "on"
        return self.config.get("autoUpdate") is not False

    def save_config(self):
        write_json(self.config_path, self.config)

    def builds_dir(self, plugin_id):
        return os.path.join(self.home, "builds", plugin_id)

    def stopped(self):
        """Is the stop-all barrier ($PLUNGE_HOME/stop-all) up? Then `new` and `play` refuse, no link is made
        and detached watchers exit."""
        return os.path.exists(os.path.join(self.home, STOP_ALL))

    def refuse_if_stopped(self):
        if self.stopped():
            raise CliError("stopped", "Plunge is stopped (%s exists); nothing starts or links until it is "
                                      "removed." % os.path.join(self.home, STOP_ALL))

    def demo_id(self, demo):
        return "%s-%s" % (self.id_base, demo)

    # registry
    def registry(self):
        data = read_json(self.registry_path, {}) or {}
        games = data.get("games") if isinstance(data, dict) else None
        return [g for g in (games or []) if isinstance(g, dict) and isinstance(g.get("dir"), str)]

    def save_registry(self, games):
        write_json(self.registry_path, {"games": games})

    def touch_registry(self, game_dir, played=None):
        """Adds the game to games.json (deduplicated by real path); `played` stamps lastPlayed."""
        real = os.path.realpath(game_dir)
        games = self.registry()
        entry = None
        for g in games:
            if os.path.realpath(g["dir"]) == real:
                entry = g
                break
        if entry is None:
            entry = {"dir": os.path.abspath(game_dir), "lastPlayed": None}
            games.append(entry)
        if played is not None:
            entry["lastPlayed"] = int(played)
        self.save_registry(games)
        return entry

    # tools
    def tool(self, name):
        """PATH first, then config.json's record, then the usual folders; None when not found."""
        if name not in self._tools:
            self._tools[name] = find_tool(name, self.config.get("tools"), self.environ)
        return self._tools[name]


def _executable(path):
    return bool(path) and os.path.isfile(path) and os.access(path, os.X_OK)


def find_tool(name, recorded=None, environ=None):
    e = os.environ if environ is None else environ
    path = shutil.which(name, path=e.get("PATH", ""))
    if path:
        return os.path.abspath(path)
    if isinstance(recorded, dict) and _executable(recorded.get(name)):
        return recorded[name]
    home = e.get("HOME") or os.path.expanduser("~")
    for d in USUAL_DIRS:
        d = home + d[1:] if d.startswith("~") else d
        cand = os.path.join(d, name)
        if _executable(cand):
            return cand
    return None


def run(cmd, cwd=None, timeout=None, env=None):
    """Runs a command; returns (exit code, stdout, stderr) as text. A missing program is exit 127."""
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=timeout)
    except OSError as err:
        return 127, "", str(err)
    except subprocess.TimeoutExpired:
        return 124, "", "timed out after %ss" % timeout
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


# --- output ----------------------------------------------------------------------------------------

class Out:
    """`--json`: one object on stdout, everything else on stderr. Otherwise short human lines on stdout."""

    def __init__(self, as_json):
        self.json = as_json

    def say(self, text=""):
        """A line of the human answer (dropped with --json)."""
        if not self.json:
            print(text, flush=True)

    def progress(self, text):
        """A progress line: stderr with --json, else stdout."""
        stream = sys.stderr if self.json else sys.stdout
        print(text, file=stream, flush=True)

    def result(self, payload):
        if self.json:
            body = {"ok": True}
            body.update(payload)
            sys.stdout.write(json.dumps(body) + "\n")
            sys.stdout.flush()

    def error(self, err):
        if self.json:
            body = {"ok": False, "error": {"code": err.code, "message": err.message}}
            body.update(err.extra)
            sys.stdout.write(json.dumps(body) + "\n")
            sys.stdout.flush()
        else:
            print("plunge: " + err.message, file=sys.stderr, flush=True)


def display_path(path):
    """`./moon-miner` under the current folder, `~/…` under home, else absolute."""
    path = os.path.abspath(path)
    cwd = os.getcwd()
    # /var → /private/var and friends: compare real paths too
    for p in (path, os.path.realpath(path)):
        if p == cwd:
            return "."
        if p.startswith(cwd + os.sep):
            return "./" + os.path.relpath(p, cwd)
    home = os.path.expanduser("~")
    if path.startswith(home + os.sep):
        return "~/" + os.path.relpath(path, home)
    return path


def shell_quote(s):
    if s and all(c.isalnum() or c in "-_./~:@%+=," for c in s):
        return s
    return "'" + s.replace("'", "'\\''") + "'"
