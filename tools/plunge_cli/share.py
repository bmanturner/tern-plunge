"""`plunge share`: the game's built package in play/, the id it is shared under, and how a friend gets it."""

import os
import platform
import re
import zipfile

from .core import DEMOS, CliError, display_path, run
from .games import SHARE_DIR

ID = re.compile(r"[a-z][a-z0-9-]{0,31}")
MANIFEST_ID = re.compile(r'^id = "([^"]+)"$', re.M)
GITHUB = re.compile(r"^(?:https?://(?:[^@/]+@)?github\.com/|git@github\.com:|ssh://git@github\.com/)"
                    r"([^/]+)/([^/]+?)(?:\.git)?/?$")


def reserved_ids(ctx):
    return ({ctx.id_base, "plunge"} | {ctx.demo_id(d) for d in DEMOS} | {"plunge-" + d for d in DEMOS})


def _manifest(play):
    try:
        with open(os.path.join(play, "plugin.toml"), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def share_id(ctx, game, wanted):
    """`wanted`, else the id play/ was shared under before, else plunge-SLUG (never $PLUNGE_ID's)."""
    if wanted is None:
        m = MANIFEST_ID.search(_manifest(game.path(SHARE_DIR)) or "")
        return m.group(1) if m else "plunge-" + game.slug
    if not ID.fullmatch(wanted):
        raise CliError("bad-id", "%r isn't a usable id: a lowercase letter, then lowercase letters, digits or "
                                 "dashes, at most 32 (like \"moon-miner-ana\")." % wanted)
    if wanted in reserved_ids(ctx):
        raise CliError("bad-id", "%r is Plunge's own id. Pick another." % wanted)
    return wanted


def check_dir(game):
    """Refuse a play/ that holds anything but an earlier share: the build replaces everything in it."""
    from plunge_build import GENERATED_MARK  # only here: the build module is heavy for every other command
    play = game.path(SHARE_DIR)
    if not os.path.lexists(play):
        return
    if os.path.isdir(play) and not os.path.islink(play):
        if not os.listdir(play) or (_manifest(play) or "").startswith(GENERATED_MARK):
            return
    raise CliError("share-dir-taken", "%s holds your own files, and plunge share writes the game's package there. "
                                      "Move them to another folder, then share again." % display_path(play))


def stats(folder):
    """(files, bytes) under folder."""
    files = size = 0
    for root, _dirs, names in os.walk(folder):
        for name in names:
            files += 1
            size += os.path.getsize(os.path.join(root, name))
    return files, size


def sound(game, play):
    """"none" (the game has no sound helper), "missing" (it has one, not built), else the helper's platform."""
    if game.manifest.get("helper") is not True:
        return "none"
    if not os.path.isfile(os.path.join(play, "bin", "plunge-helper")):
        return "missing"
    system = platform.system()
    return "%s %s" % ({"Darwin": "macOS"}.get(system, system), platform.machine())


def git_state(ctx, game):
    """(state, src): where play/ stands in git, and the `tern plugin install` source once it's on GitHub.
    state: none (no repository), no-github (no GitHub origin), ignored, dirty, unpushed or pushed.
    Only reads: never adds, commits or pushes."""
    git = ctx.tool("git")
    if not git:
        return "none", None

    def g(*args):
        return run([git] + list(args), cwd=game.dir, timeout=20)

    code, prefix, _ = g("rev-parse", "--show-prefix")
    if code != 0:
        return "none", None
    code, url, _ = g("remote", "get-url", "origin")
    m = GITHUB.match(url.strip()) if code == 0 else None
    if not m:
        return "no-github", None
    src = "github.com/%s/%s/%s%s" % (m.group(1), m.group(2), prefix.strip(), SHARE_DIR)
    if g("check-ignore", "-q", SHARE_DIR)[0] == 0:
        return "ignored", src
    if g("status", "--porcelain", "--", SHARE_DIR)[1].strip():
        return "dirty", src
    code, count, _ = g("rev-list", "--count", "@{u}..HEAD", "--", SHARE_DIR)
    if code != 0 or int(count.strip() or 0) > 0:
        return "unpushed", src
    return "pushed", src


def write_zip(game, play):
    """SLUG.zip beside the game folder, holding play/ as SLUG/ (executable bits kept). Replaces an old one."""
    path = os.path.join(os.path.dirname(game.dir), game.slug + ".zip")
    with zipfile.ZipFile(path + ".tmp", "w", zipfile.ZIP_DEFLATED) as zf:
        for root, dirs, names in os.walk(play):
            dirs.sort()
            for name in sorted(names):
                full = os.path.join(root, name)
                zf.write(full, "%s/%s" % (game.slug, os.path.relpath(full, play).replace(os.sep, "/")))
    os.replace(path + ".tmp", path)
    return path
