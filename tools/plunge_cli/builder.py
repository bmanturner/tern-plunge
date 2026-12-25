"""One build of a game folder: data step, luau-analyze, tools/build.py --json, state.json, link."""

import json
import os
import re
import sys
import time

from .core import BUILD_PY, run

DIAGNOSTIC = re.compile(r"^(.+?)\((\d+),(\d+)\): (\w+): (.*)$")


def parse_analyze(output, game_dir):
    """The first error (Kind ending in Error) in the game's own files as {file, line, message}, or None.
    Lint warnings (LocalUnused, …) and diagnostics outside the game folder never fail a build."""
    for line in output.splitlines():
        m = DIAGNOSTIC.match(line.strip())
        if not m:
            continue
        path, row, _col, kind, message = m.groups()
        full = os.path.normpath(os.path.join(game_dir, path))
        rel = os.path.relpath(full, game_dir)
        if rel.startswith(".."):
            continue
        if kind.endswith("Error"):
            return {"file": rel, "line": int(row), "message": message.strip()}
    return None


def analyze(ctx, game, tests=False):
    """Runs luau-analyze over the game's own Luau. Returns (ran, error or None, raw output)."""
    exe = ctx.tool("luau-analyze")
    if not exe:
        return False, None, ""
    files = game.luau_files(tests=tests)
    if not files:
        return True, None, ""
    code, out, err = run([exe] + files, cwd=game.dir, timeout=300)
    if code == 0:
        return True, None, out + err
    error = parse_analyze(out + err, game.dir)
    if error is None and not any(DIAGNOSTIC.match(l.strip()) for l in (out + err).splitlines()):
        lines = (err or out).strip().splitlines()
        error = {"file": None, "line": None, "message": lines[-1] if lines else "luau-analyze failed (exit %d)" % code}
    return True, error, out + err


def generate(game):
    """The build's data step (gen/), so analysis sees current generated modules. Its failure is left
    for the build itself to report."""
    run([sys.executable, BUILD_PY, "--gen", game.dir], cwd=game.dir, timeout=300)


def build_package(target, out, plugin_id, game_dir):
    """tools/build.py TARGET --out OUT --id ID --json (TARGET: a game folder, or a name under games/).
    Returns (ok, changed, error or None, warnings)."""
    code, stdout, stderr = run([sys.executable, BUILD_PY, target, "--out", out, "--id", plugin_id, "--quiet",
                                "--json"], cwd=game_dir, timeout=600)
    result = None
    for line in reversed(stdout.strip().splitlines()):
        try:
            result = json.loads(line)
            break
        except ValueError:
            continue
    if isinstance(result, dict) and result.get("ok"):
        return True, bool(result.get("changed", True)), None, list(result.get("warnings") or [])
    if isinstance(result, dict) and isinstance(result.get("error"), dict):
        e = result["error"]
        return False, False, {"file": _rel_file(e.get("file"), game_dir), "line": e.get("line"),
                              "message": e.get("message") or "build failed"}, []
    text = (stderr or stdout).strip().splitlines()
    return False, False, {"file": None, "line": None,
                          "message": text[-1] if text else "tools/build.py failed (exit %d)" % code}, []


def _rel_file(path, game_dir):
    if not path:
        return None
    if os.path.isabs(path):
        rel = os.path.relpath(path, game_dir)
        return path if rel.startswith("..") else rel
    return path


def build_game(ctx, game, out=None, analyze_first=True, log=None):
    """Builds the game into `out` (default .plunge/build), writing state.json on the way.
    Returns a dict: ok, changed, error, warnings, seconds."""
    out = out or game.build_dir
    t0 = time.time()
    game.write_state("building")
    error = None
    changed, warnings = False, []
    try:
        if analyze_first and ctx.tool("luau-analyze"):
            generate(game)
            _ran, error, _raw = analyze(ctx, game, tests=False)
        if error is None:
            ok, changed, error, warnings = build_package(game.dir, out, game.plugin_id, game.dir)
    except Exception as e:  # noqa: BLE001 - whatever broke, the state file must not stay "building"
        error = {"file": None, "line": None, "message": "plunge: %s" % e}
        game.write_state("error", error)
        raise
    if error:
        game.write_state("error", error)
    else:
        game.write_state("ok")
    if log:
        for w in warnings:
            log("warning: " + w)
    return {"ok": error is None, "changed": changed, "error": error, "warnings": warnings,
            "seconds": time.time() - t0}


def format_error(error):
    where = error.get("file") or ""
    if where and error.get("line"):
        where += ":%d" % error["line"]
    return (where + ": " if where else "") + (error.get("message") or "build failed")
