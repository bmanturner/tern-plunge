"""A user's game folder (docs/design/tinkerers.md, "A user's game folder"), the registry and Tern's links."""

import json
import os
import re
import signal
import subprocess

from .core import DEMOS, GAMES_SRC, REPO, CliError, read_json, run, same_path, write_json

GITIGNORE_LINES = (".plunge/", "gen/", ".luaurc")
# Folders the watcher and the analyzer never look into.
SKIP_DIRS = {".plunge", "gen", ".git", "node_modules"}
SHARE_DIR = "play"  # `plunge share` builds the package here, at the top of the game folder


def source_dirs(folder, dirs, top):
    """The sub-folders of one os.walk step that hold the game's own source: none of SKIP_DIRS, no hidden
    one, and at the top of the game folder not the shared package (play/ once it holds a plugin.toml)."""
    shared = top and SHARE_DIR in dirs and os.path.isfile(os.path.join(folder, SHARE_DIR, "plugin.toml"))
    return sorted(d for d in dirs if d not in SKIP_DIRS and not d.startswith(".")
                  and not (shared and d == SHARE_DIR))


# --- names -----------------------------------------------------------------------------------------

def slugify(name):
    s = name.lower().replace(" ", "-").replace("_", "-")
    s = re.sub(r"[^a-z0-9-]", "", s)
    s = re.sub(r"-+", "-", s).strip("-")
    return s


def check_name(name):
    """The slug for NAME, or CliError bad-name / reserved."""
    slug = slugify(name)
    if not (1 <= len(slug) <= 20) or not slug[0].isalpha():
        raise CliError("bad-name", "%r doesn't make a usable name: use 1-20 letters, digits or dashes, "
                                   "starting with a letter (like \"moon-miner\")." % name)
    if slug in DEMOS or slug == "dev" or slug.startswith("dev-"):
        raise CliError("reserved", "%r is taken by Plunge itself (%s). Pick another name." % (
            slug, "a demo" if slug in DEMOS else "the dev ids"))
    return slug


# --- the game folder -------------------------------------------------------------------------------

class Game:
    """A folder holding game.json. `plugin_id` follows $PLUNGE_ID; game.json keeps plunge-<slug>."""

    def __init__(self, ctx, folder):
        self.ctx = ctx
        self.dir = os.path.abspath(folder)
        manifest = read_json(os.path.join(self.dir, "game.json"))
        if not isinstance(manifest, dict):
            raise CliError("not-a-game", "%s has no readable game.json." % self.dir)
        self.manifest = manifest
        mid = manifest.get("id") if isinstance(manifest.get("id"), str) else ""
        self.slug = mid[len("plunge-"):] if mid.startswith("plunge-") else (mid or slugify(os.path.basename(self.dir)))
        self.plugin_id = "%s-%s" % (ctx.id_base, self.slug)
        self.name = manifest.get("name") if isinstance(manifest.get("name"), str) else self.slug
        blocks = manifest.get("blocks") if isinstance(manifest.get("blocks"), list) else []
        first = blocks[0] if blocks and isinstance(blocks[0], dict) else {}
        self.block = first.get("id") or "game"
        self.title = first.get("title") or self.name
        self.kind = "%s.%s" % (self.plugin_id, self.block)
        self.entry = manifest.get("entry") if isinstance(manifest.get("entry"), str) else "main.luau"
        self.starter = manifest.get("starter") if isinstance(manifest.get("starter"), str) else None

    def path(self, *parts):
        return os.path.join(self.dir, *parts)

    @property
    def plunge_dir(self):
        return self.path(".plunge")

    @property
    def build_dir(self):
        return self.path(".plunge", "build")

    @property
    def state_path(self):
        return self.path(".plunge", "state.json")

    def state(self):
        s = read_json(self.state_path)
        return s if isinstance(s, dict) else None

    def write_state(self, status, error=None, built_at=None):
        import time
        write_json(self.state_path, {"status": status, "builtAt": built_at if built_at is not None else
                                     round(time.time(), 1), "id": self.plugin_id,
                                     "error": error if status == "error" else None})

    def luau_files(self, tests=True):
        """The game's own .luau files, relative to its folder (never .plunge/, gen/, play/ or hidden folders)."""
        found = []
        for root, dirs, files in os.walk(self.dir):
            rel_root = os.path.relpath(root, self.dir)
            dirs[:] = source_dirs(root, dirs, rel_root == ".")
            if not tests and rel_root.split(os.sep)[0] == "tests":
                dirs[:] = []
                continue
            for f in sorted(files):
                if f.endswith(".luau"):
                    found.append(os.path.normpath(os.path.join(rel_root, f)))
        return found


def luaurc_aliases():
    return {"plunge": os.path.join(REPO, "engine", "src", "plunge"),
            "plunge-test": os.path.join(REPO, "engine", "tests", "testkit")}


def ensure_luaurc(folder):
    """Writes .luaurc when it is missing or its aliases point elsewhere (other keys are kept)."""
    path = os.path.join(folder, ".luaurc")
    want = luaurc_aliases()
    data = read_json(path)
    if not isinstance(data, dict):
        data = {}
    aliases = data.get("aliases") if isinstance(data.get("aliases"), dict) else {}
    if all(aliases.get(k) == v for k, v in want.items()):
        return False
    aliases.update(want)
    data["aliases"] = aliases
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    return True


def ensure_gitignore(folder):
    path = os.path.join(folder, ".gitignore")
    try:
        with open(path, "r", encoding="utf-8") as f:
            text = f.read()
    except OSError:
        text = ""
    have = {line.strip() for line in text.splitlines()}
    missing = [line for line in GITIGNORE_LINES if line not in have]
    if missing:
        if text and not text.endswith("\n"):
            text += "\n"
        with open(path, "w", encoding="utf-8") as f:
            f.write(text + "\n".join(missing) + "\n")


# --- watcher pid -----------------------------------------------------------------------------------

def watcher_pid(game):
    """The pid in .plunge/watch.pid when that process is alive and is a plunge watcher, else None."""
    try:
        with open(game.path(".plunge", "watch.pid"), "r") as f:
            pid = int(f.read().strip())
    except (OSError, ValueError):
        return None
    if pid <= 0 or pid == os.getpid():
        return None
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return None
    except PermissionError:
        pass
    code, out, _ = run(["ps", "-o", "stat=,command=", "-p", str(pid)])
    if code != 0 or "plunge" not in out or out.strip().startswith("Z"):
        return None
    return pid


def stop_watcher(game, wait=3.0):
    """Stops the game's watcher; returns its pid, or None when none ran."""
    import time
    pid = watcher_pid(game)
    if pid is None:
        return None
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    end = time.time() + wait
    while time.time() < end:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        # a watcher started by this process (tests) must be reaped to disappear
        try:
            if os.waitpid(pid, os.WNOHANG)[0] == pid:
                break
        except ChildProcessError:
            pass
        time.sleep(0.05)
    else:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        os.unlink(game.path(".plunge", "watch.pid"))
    except OSError:
        pass
    return pid


# --- Tern ------------------------------------------------------------------------------------------

class Tern:
    """Tern's plugin links, read once per command (`tern plugin list --json`)."""

    def __init__(self, ctx):
        self.ctx = ctx
        self.exe = ctx.tool("tern")
        self._plugins = None
        self._dir = None

    def require(self):
        if not self.exe:
            raise CliError("no-tern", "Tern's command line tool wasn't found. Run `plunge doctor` to see how to fix it.")
        return self.exe

    def plugins(self, fresh=False):
        """Tern's plugins by id, as `tern plugin list --json` gives them."""
        if self._plugins is None or fresh:
            self._plugins = {}
            if self.exe:
                code, out, _ = run([self.exe, "plugin", "list", "--json"], timeout=30)
                if code == 0:
                    try:
                        data = json.loads(out)
                        self._plugins = {p.get("id"): p for p in data.get("plugins", []) if isinstance(p, dict)}
                    except (ValueError, AttributeError):
                        pass
        return self._plugins

    def ids(self, fresh=False):
        return self.plugins(fresh).keys()

    def plugin_dir(self):
        if self._dir is None and self.exe:
            code, out, _ = run([self.exe, "plugin", "dir"], timeout=30)
            self._dir = out.strip() if code == 0 else ""
        return self._dir or None

    def link_target(self, plugin_id):
        """Where a linked id points (its .path file or symlink), or None."""
        d = self.plugin_dir()
        if not d:
            return None
        path_file = os.path.join(d, plugin_id + ".path")
        try:
            with open(path_file, "r", encoding="utf-8") as f:
                return f.read().strip() or None
        except OSError:
            pass
        link = os.path.join(d, plugin_id)
        return os.path.realpath(link) if os.path.islink(link) else None

    def linked(self, plugin_id, folder=None):
        """Is the id linked (and, given `folder`, linked to that folder: a link whose target can't be read is not
        a match, so `stop` never unlinks it and `play` links its own folder)?"""
        if plugin_id not in self.ids():
            return False
        if folder is None:
            return True
        target = self.link_target(plugin_id)
        return target is not None and same_path(target, folder)

    def ensure_linked(self, plugin_id, folder):
        """Links `folder` unless the id already points at it. Returns True when it linked."""
        if self.linked(plugin_id, folder):
            return False
        self.ctx.refuse_if_stopped()
        code, out, err = run([self.require(), "plugin", "link", folder], timeout=60)
        if code != 0:
            raise CliError("link-failed", "Tern couldn't link %s: %s" % (plugin_id, (err or out).strip()))
        self._plugins = None
        return True

    def unlink(self, plugin_id, force=False):
        """Unlinks the id when it is linked (`force`: even when Tern's list doesn't show it, as for a link
        whose folder is gone). Returns True when it unlinked."""
        if not force and plugin_id not in self.ids():
            return False
        code, out, err = run([self.require(), "plugin", "unlink", plugin_id], timeout=60)
        if code != 0:
            raise CliError("unlink-failed", "Tern couldn't unlink %s: %s" % (plugin_id, (err or out).strip()))
        self._plugins = None
        return True


# --- the objects the CLI prints --------------------------------------------------------------------

def game_object(ctx, game, tern, registry=None):
    state = game.state()
    entry = None
    for g in (registry if registry is not None else ctx.registry()):
        if same_path(g["dir"], game.dir):
            entry = g
            break
    return {
        "name": game.name,
        "slug": game.slug,
        "dir": game.dir,
        "main": game.path(game.entry),
        "id": game.plugin_id,
        "kind": game.kind,
        "starter": game.starter,
        "status": state.get("status", "new") if state else "new",
        "error": state.get("error") if state and state.get("status") == "error" else None,
        "linked": tern.linked(game.plugin_id, game.build_dir),
        "watching": watcher_pid(game) is not None,
        "lastPlayed": entry.get("lastPlayed") if entry else None,
    }


def demo_object(ctx, demo, tern):
    manifest = read_json(os.path.join(GAMES_SRC, demo, "game.json"), {}) or {}
    blocks = manifest.get("blocks") or [{}]
    plugin_id = ctx.demo_id(demo)
    return {"name": manifest.get("name", demo), "demo": demo, "id": plugin_id,
            "kind": "%s.%s" % (plugin_id, blocks[0].get("id", demo)),
            "linked": tern.linked(plugin_id, ctx.builds_dir(plugin_id))}


def known_games(ctx, prune=True):
    """The games folder's games plus the registry's, deduplicated by real path; gone folders dropped
    (and pruned from games.json)."""
    seen, games = set(), []

    def add(folder):
        real = os.path.realpath(folder)
        if real in seen or not os.path.isfile(os.path.join(folder, "game.json")):
            return False
        try:
            games.append(Game(ctx, folder))
        except CliError:
            return False
        seen.add(real)
        return True

    gd = ctx.games_dir
    if os.path.isdir(gd):
        for name in sorted(os.listdir(gd)):
            if not name.startswith("."):
                add(os.path.join(gd, name))
    registry = ctx.registry()
    kept = []
    for entry in registry:
        if os.path.isfile(os.path.join(entry["dir"], "game.json")):
            kept.append(entry)
            add(entry["dir"])
    if prune and len(kept) != len(registry):
        ctx.save_registry(kept)
    return games


def resolve_game(ctx, arg):
    """DIR as given; else NAME's slug under the current folder; else a known game by slug or folder name."""
    arg = arg or "."
    cands = [arg]
    slug = slugify(arg)
    if slug and slug != arg:
        cands.append(slug)
    for c in cands:
        if os.path.isfile(os.path.join(c, "game.json")):
            return Game(ctx, c)
    if os.sep not in arg:
        for g in known_games(ctx, prune=False):
            if slug in (g.slug, slugify(os.path.basename(g.dir))):
                return g
    if os.path.isdir(arg):
        raise CliError("not-a-game", "%s has no game.json. Make a game with `plunge new NAME`, or cd into one." %
                       os.path.abspath(arg))
    raise CliError("not-a-game", "No game called %r here or in your games. `plunge list` shows them." % arg)


def spawn_detached(cmd, cwd, log_path, env=None):
    """Starts `cmd` in its own session, stdin /dev/null, output to `log_path`; returns its pid."""
    os.makedirs(os.path.dirname(log_path), exist_ok=True)
    with open(log_path, "wb") as log:
        p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                             start_new_session=True, close_fds=True)
    return p.pid
