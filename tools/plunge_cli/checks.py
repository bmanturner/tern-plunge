"""`plunge doctor` checks and `plunge setup` (tools, helper, launcher, demos)."""

import os
import shutil
import sys

from . import builder
from .core import (BIN, DEMOS, GAMES_SRC, HELPER_BIN, HELPER_DIR, LAUNCHER_BUILD_PY, REPO, TOOL_NAMES, CliError,
                   run, same_path)
from .core import version as plunge_version
from .games import Tern

LUAU_FIX = "Install Luau (it brings luau and luau-analyze): brew install luau"


def path_line():
    """The line that puts plunge on PATH. macOS resolves /tmp and /var to /private/…; show the short form
    people typed when it names the same folder."""
    bindir = os.path.join(REPO, "bin")
    for short in ("/tmp", "/var"):
        if bindir.startswith("/private" + short + "/") and same_path(bindir[len("/private"):], bindir):
            bindir = bindir[len("/private"):]
    return 'export PATH="%s:$PATH"' % bindir


def on_path(ctx):
    found = shutil.which("plunge", path=ctx.environ.get("PATH", ""))
    return bool(found) and same_path(found, BIN)


def helper_stale():
    """True when the helper binary is missing or older than its sources."""
    if not os.path.isfile(HELPER_BIN):
        return True
    built = os.path.getmtime(HELPER_BIN)
    newest = 0.0
    for name in ("Cargo.toml", "Cargo.lock"):
        p = os.path.join(HELPER_DIR, name)
        if os.path.isfile(p):
            newest = max(newest, os.path.getmtime(p))
    for root, _dirs, files in os.walk(os.path.join(HELPER_DIR, "src")):
        for f in files:
            newest = max(newest, os.path.getmtime(os.path.join(root, f)))
    return newest > built


def _writable(folder):
    """The folder is writable, or the nearest existing parent is (so it can be made)."""
    probe = folder
    while not os.path.exists(probe):
        parent = os.path.dirname(probe)
        if parent == probe:
            return False
        probe = parent
    return os.path.isdir(probe) and os.access(probe, os.W_OK | os.X_OK)


def check(name, ok, required, detail, fix):
    return {"name": name, "ok": bool(ok), "required": required, "detail": detail, "fix": None if ok else fix}


def doctor_checks(ctx, tern):
    checks = []
    ver = plunge_version()
    checks.append(check("plunge", ver, False, "%s (%s)" % (ver, REPO) if ver else "no VERSION file in %s" % REPO,
                        "Get a complete checkout: git clone https://github.com/bmanturner/tern-plunge.git"))
    v = sys.version_info
    checks.append(check("python", v >= (3, 9), True, "%d.%d.%d" % (v[0], v[1], v[2]),
                        "Plunge needs Python 3.9 or newer (macOS ships it: xcode-select --install)"))
    exe = ctx.tool("tern")
    version = ""
    if exe:
        code, o, e = run([exe, "--version"], timeout=30)
        version = (o or e).strip().splitlines()[0] if code == 0 and (o or e).strip() else "found"
    checks.append(check("tern", exe, True, "%s (%s)" % (version, exe) if exe else "not found",
                        "Install Tern, open it once, then run plunge setup from a shell where `tern` works"))
    for name in ("luau", "luau-analyze"):
        path = ctx.tool(name)
        checks.append(check(name, path, True, path or "not found", LUAU_FIX))
    cargo = ctx.tool("cargo")
    checks.append(check("cargo", cargo, False, cargo or "not found (optional: sound and gamepads)",
                        "Optional, for sound and gamepads: install Rust from https://rustup.rs, then plunge setup"))
    stale = helper_stale()
    if not stale:
        detail = "built"
    elif os.path.isfile(HELPER_BIN):
        detail = "built, but older than helper/src"
    else:
        detail = "not built (games run silently without it)"
    checks.append(check("helper", not stale, False, detail,
                        "plunge setup builds it" if cargo else "Needs cargo (above); games run silently meanwhile"))
    launcher = tern.linked(ctx.id_base) if exe else False
    checks.append(check("launcher", launcher, False, "%s linked" % ctx.id_base if launcher else "not linked",
                        "plunge setup links it (then ⌘K → New Plunge block in Tern)"))
    checks.append(check("plunge on PATH", on_path(ctx), False, "yes" if on_path(ctx) else "no (%s works)" % BIN,
                        "Add to ~/.zshrc: " + path_line()))
    gd = ctx.games_dir
    checks.append(check("games folder", _writable(gd), True, gd + ("" if os.path.isdir(gd) else " (made when needed)"),
                        "Pick a folder you can write to: plunge config games-dir ~/somewhere"))
    return checks


def run_setup(ctx, out):
    """Records tools, builds the helper (cargo only), builds and links the launcher and the demos.
    Returns {linked, pathLine, onPath, checks, failures}."""
    failures = []
    # 1. tools, recorded for Tern's daemon (its PATH may be smaller than the shell's)
    tools = {}
    for name in TOOL_NAMES:
        tools[name] = ctx.tool(name)
    ctx.config["tools"] = tools
    ctx.save_config()
    out.progress("Tools: " + ", ".join("%s %s" % (k, "✓" if v else "missing") for k, v in tools.items()))

    # 2. the helper, only with cargo, only when missing or stale
    if tools["cargo"] and helper_stale():
        out.progress("Building the sound and gamepad helper (cargo build --release; first time takes a minute)…")
        code, o, e = run([tools["cargo"], "build", "--release"], cwd=HELPER_DIR, timeout=1800)
        if code != 0:
            failures.append("helper build failed: " + ((e or o).strip().splitlines() or ["?"])[-1])
    elif not tools["cargo"]:
        out.progress("No cargo: skipping the helper (games run silently).")

    # 3. the launcher and the demos, built into <home>/builds/<id> and linked
    tern = Tern(ctx)
    linked = []
    if not tern.exe:
        failures.append("tern not found, so nothing was linked")
    else:
        launcher_id = ctx.id_base
        if os.path.isfile(LAUNCHER_BUILD_PY):
            dest = ctx.builds_dir(launcher_id)
            out.progress("Building the launcher…")
            code, o, e = run([sys.executable, LAUNCHER_BUILD_PY, "--out", dest, "--id", launcher_id],
                             cwd=REPO, timeout=600)
            if code != 0:
                failures.append("launcher build failed: " + ((e or o).strip().splitlines() or ["?"])[-1])
            else:
                _link(tern, launcher_id, dest, failures, linked)
        else:
            out.progress("Launcher: not built (tools/launcher_build.py isn't in this checkout yet).")
        for demo in DEMOS:
            plugin_id = ctx.demo_id(demo)
            dest = ctx.builds_dir(plugin_id)
            out.progress("Building the %s demo…" % demo)
            ok, _changed, error, _w = builder.build_package(demo, dest, plugin_id, os.path.join(GAMES_SRC, demo))
            if not ok:
                failures.append("%s demo: %s" % (demo, builder.format_error(error)))
                continue
            _link(tern, plugin_id, dest, failures, linked)
    checks = doctor_checks(ctx, Tern(ctx))
    return {"linked": linked, "pathLine": path_line(), "onPath": on_path(ctx), "checks": checks,
            "failures": failures}


def _link(tern, plugin_id, dest, failures, linked):
    try:
        tern.ensure_linked(plugin_id, dest)
        linked.append(plugin_id)
    except CliError as err:
        failures.append(err.message)
