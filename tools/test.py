#!/usr/bin/env python3
"""The one test command: every check of the project, each reported PASS/FAIL/SKIP with its time.

    python3 tools/test.py [--only STEP[,STEP]] [--game NAME] [-k PATTERN] [--quiet]

Steps: gen (data JSON -> Luau), luau (luau-analyze, the launcher included), lint (globals the Tern UI
bundle lacks, the launcher's bundle included), unit (Luau unit tests), tools (Python unittest, the CLI's
included), helper (cargo test), build (tools/build.py for every game), tern (tern plugin test on built
games), starters (`plunge new` + `plunge test` for each starter, in the sandbox), launcher (build the
launcher, then its headless scenarios with launcher/tests/run.py). `--only` takes any step but gen; gen runs
whenever luau, unit, build or tern does, and tern builds first. Exits non-zero if any step failed.
See docs/engine/building.md.
"""

import argparse
import fnmatch
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import plunge_build  # noqa: E402
import sandbox  # noqa: E402
from plunge_luau import BuildError, forbidden_globals, lex  # noqa: E402

ROOT = plunge_build.ROOT
STEPS = ("luau", "lint", "unit", "tools", "helper", "build", "tern", "starters", "launcher")
ANALYZE_DIR = os.path.join(ROOT, "out", "analyze")
HOST_ADAPTER = os.path.join(ROOT, "engine", "tern", "host_main.luau")
PLUNGE_BIN = os.path.join(ROOT, "bin", "plunge")
STARTERS_DIR = os.path.join(ROOT, "starters")
STARTERS_OUT = os.path.join(ROOT, "out", "starters")  # the starters step's sandbox root, kept for its shots
LAUNCHER_DIR = os.path.join(ROOT, "launcher")
LAUNCHER_BUILD = os.path.join(ROOT, "tools", "launcher_build.py")
LAUNCHER_RUN = os.path.join(LAUNCHER_DIR, "tests", "run.py")


class Result:
    def __init__(self, step, status, seconds, detail="", output=""):
        self.step = step
        self.status = status  # PASS, FAIL, SKIP
        self.seconds = seconds
        self.detail = detail
        self.output = output


class Runner:
    def __init__(self, quiet):
        self.quiet = quiet
        self.results = []

    def say(self, text=""):
        if not self.quiet:
            print(text, flush=True)

    def record(self, result):
        self.results.append(result)
        line = "%-4s %-8s %7.2fs  %s" % (result.status, result.step, result.seconds, result.detail)
        print(line, flush=True)
        if result.output and (result.status == "FAIL" or not self.quiet):
            print(_indent(result.output.rstrip("\n")), flush=True)


def _indent(text, limit=200):
    lines = text.split("\n")
    if len(lines) > limit:
        lines = lines[:limit // 2] + ["... (%d lines cut)" % (len(lines) - limit)] + lines[-limit // 2:]
    return "\n".join("    " + l for l in lines)


def _run(cmd, cwd=ROOT, timeout=600, env=None):
    """(exit code, combined output); 127 when the program is missing, 124 on timeout."""
    try:
        p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           timeout=timeout, env=env)
        return p.returncode, p.stdout.decode("utf-8", "replace")
    except FileNotFoundError:
        return 127, "%s: command not found" % cmd[0]
    except subprocess.TimeoutExpired as e:
        out = (e.stdout or b"").decode("utf-8", "replace")
        return 124, out + "\ntimed out after %ds" % timeout


def _run_json(cmd, env, timeout=600):
    """(exit code, the one JSON object on stdout or None, stderr) of a `--json` command."""
    try:
        p = subprocess.run(cmd, cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except subprocess.TimeoutExpired:
        return 124, None, "timed out after %ds" % timeout
    try:
        obj = json.loads(p.stdout.decode("utf-8", "replace"))
    except ValueError:
        obj = None
    return p.returncode, obj, p.stderr.decode("utf-8", "replace")


def _rel(p):
    return os.path.relpath(p, ROOT).replace(os.sep, "/")


def _games(only):
    names = plunge_build.games()
    if only:
        if only not in names:
            raise SystemExit("no game %r (games with a game.json: %s)" % (only, ", ".join(names) or "none"))
        return [only]
    return names


# --- steps ---------------------------------------------------------------------------------------

def step_gen(r, games):
    t0 = time.time()
    errors, lines = [], []
    for name in games:
        try:
            written = plunge_build.gen(plunge_build.Game(name))
            lines.append("%s: %d data module(s)" % (name, len(written)))
        except BuildError as e:
            errors.append("%s: %s" % (name, e))
    r.record(Result("gen", "FAIL" if errors else "PASS", time.time() - t0,
                    "%d game(s)" % len(games), "\n".join(errors or ([] if r.quiet else lines))))


def _luau_files(dirs, games):
    files = []
    for d in dirs:
        files += glob.glob(os.path.join(ROOT, d, "**", "*.luau"), recursive=True)
    for name in games:
        gdir = os.path.join(ROOT, "games", name)
        for f in glob.glob(os.path.join(gdir, "**", "*.luau"), recursive=True):
            if os.path.relpath(f, gdir).split(os.sep)[0] != "gen":
                files.append(f)
    return sorted(set(files))


_DIAG = re.compile(r"^(\S.*?\.luau)(\(\d+,\d+\).*)$")


def _dedupe_diagnostics(text):
    """luau-analyze reports a module once per path it reached it by (`./x` and `/abs/x`): print each
    diagnostic once, with a repo-relative path. A diagnostic is its first line plus continuation lines."""
    records, seen = [], set()
    current = None
    for line in text.splitlines():
        m = _DIAG.match(line)
        if m:
            path = m.group(1)
            if os.path.isabs(path):
                path = os.path.relpath(path, ROOT)
            path = os.path.normpath(path).replace(os.sep, "/")
            current = [path + m.group(2)]
            records.append(current)
        elif current is not None:
            current.append(line)
        else:
            records.append([line])
    out = []
    for rec in records:
        key = "\n".join(rec)
        if key not in seen:
            seen.add(key)
            out.append(key)
    return "\n".join(out)


def step_analyze(r, games):
    t0 = time.time()
    files = _luau_files(["engine/src", "engine/tern", "engine/tests"], games)
    files = [f for f in files if os.path.abspath(f) != HOST_ADAPTER]
    outputs = []
    failed = False
    if files:
        code, out = _run(["luau-analyze"] + [_rel(f) for f in files], timeout=600)
        if code != 0:
            failed = True
            outputs.append(_dedupe_diagnostics(out))
    count = len(files)
    # Host halves use Tern's `tern` global, which luau-analyze cannot load from Tern's definition file
    # (luau-lsp syntax). They are analyzed as copies under out/analyze/, below a .luaurc that declares
    # `tern` (typed any).
    os.makedirs(ANALYZE_DIR, exist_ok=True)
    with open(os.path.join(ANALYZE_DIR, ".luaurc"), "w") as f:
        json.dump({"languageMode": "strict", "globals": ["tern"]}, f)
    if os.path.isfile(HOST_ADAPTER):
        tern_dir = os.path.join(ANALYZE_DIR, "tern")
        os.makedirs(tern_dir, exist_ok=True)
        copy = os.path.join(tern_dir, "host_main.luau")
        shutil.copyfile(HOST_ADAPTER, copy)
        # the modules it requires sit beside it, as in the package
        with open(HOST_ADAPTER, "r", encoding="utf-8") as f:
            mods, errors = plunge_build.host_modules(f.read())
        for mod, full in mods:
            shutil.copyfile(full, os.path.join(tern_dir, mod + ".luau"))
        if errors:
            failed = True
            outputs.extend(errors)
        code, out = _run(["luau-analyze", _rel(copy)], timeout=120)
        count += 1
        if code != 0:
            failed = True
            outputs.append(_dedupe_diagnostics(out).replace(_rel(copy), _rel(HOST_ADAPTER)))
    if os.path.isfile(os.path.join(LAUNCHER_DIR, "plugin.toml")) and os.path.isfile(LAUNCHER_BUILD):
        n, out = _analyze_launcher()
        count += n
        if out:
            failed = True
            outputs.append(out)
    r.record(Result("luau", "FAIL" if failed else "PASS", time.time() - t0,
                    "luau-analyze, %d file(s)" % count, "\n".join(outputs)))


def launcher_ui_modules():
    """The launcher's UI-bundle files (relative to launcher/): plugin.toml's `[ui.main]` entry, then its
    `modules`. Read with a few regexes: Python 3.9 has no TOML parser."""
    with open(os.path.join(LAUNCHER_DIR, "plugin.toml"), "r", encoding="utf-8") as f:
        text = f.read()
    m = re.search(r"^\[ui\.main\]\s*$(.*?)(?=^\s*\[[^\]\n]*\]\s*$|\Z)", text, re.M | re.S)
    if not m:
        return []
    table = m.group(1)
    entry = re.search(r'^entry\s*=\s*"([^"]+)"', table, re.M)
    modules = re.search(r"^modules\s*=\s*\[(.*?)\]", table, re.M | re.S)
    return ([entry.group(1)] if entry else []) + (re.findall(r'"([^"]+)"', modules.group(1)) if modules else [])


def _analyze_launcher():
    """luau-analyze over the launcher, as built by tools/launcher_build.py into out/analyze/launcher (its
    halves require the generated settings.luau). In the UI bundle a module is required by its bare name
    (`require("art")`); the analyzed copy says `require("./art")`. Returns (file count, diagnostics)."""
    import launcher_build
    pkg = os.path.join(ANALYZE_DIR, "launcher")
    try:
        launcher_build.build(pkg)
    except (launcher_build.BuildError, OSError) as e:
        return 0, "launcher: tools/launcher_build.py failed: %s" % e
    names = [n[:-len(".luau")] for n in launcher_ui_modules() if n.endswith(".luau")]
    bare = re.compile(r"""require\((["'])(%s)\1\)""" % "|".join(map(re.escape, names))) if names else None
    files = sorted(glob.glob(os.path.join(pkg, "*.luau")))
    for path in files:
        with open(path, "r", encoding="utf-8") as f:
            src = f.read()
        fixed = bare.sub(r'require("./\2")', src) if bare else src
        if fixed != src:
            with open(path, "w", encoding="utf-8") as f:
                f.write(fixed)
    code, out = _run(["luau-analyze"] + [_rel(f) for f in files], timeout=300)
    if code == 0:
        return len(files), ""
    out = _dedupe_diagnostics(out)
    for path in files:
        name = os.path.basename(path)
        if os.path.isfile(os.path.join(LAUNCHER_DIR, name)):
            out = out.replace(_rel(path), "launcher/" + name)
    return len(files), out


def shipped_luau(games):
    """Luau that ends up in a UI bundle: engine/src, engine/tern but the host half, and each game's
    sources outside tests/ and gen/."""
    files = glob.glob(os.path.join(ROOT, "engine", "src", "**", "*.luau"), recursive=True)
    files += [f for f in glob.glob(os.path.join(ROOT, "engine", "tern", "**", "*.luau"), recursive=True)
              if os.path.abspath(f) != HOST_ADAPTER]
    for name in games:
        gdir = os.path.join(ROOT, "games", name)
        for f in glob.glob(os.path.join(gdir, "**", "*.luau"), recursive=True):
            if os.path.relpath(f, gdir).split(os.sep)[0] not in ("tests", "gen"):
                files.append(f)
    return sorted(set(files))


def _lint(files, shown=_rel):
    """Uses of globals the Tern UI bundle lacks, one line each, under the paths `shown` gives."""
    problems = []
    for f in files:
        with open(f, "r", encoding="utf-8") as fh:
            src = fh.read()
        try:
            uses = forbidden_globals(lex(src, shown(f)))
        except BuildError as e:
            problems.append(str(e))
            continue
        problems += ["%s:%d: %s does not exist in the Tern UI bundle" % (shown(f), line, name)
                     for line, name in uses]
    return problems


def step_lint(r, games):
    t0 = time.time()
    files = shipped_luau(games)
    if os.path.isfile(os.path.join(LAUNCHER_DIR, "plugin.toml")):
        files += [os.path.join(LAUNCHER_DIR, n) for n in launcher_ui_modules()]
    problems = _lint(files)
    r.record(Result("lint", "FAIL" if problems else "PASS", time.time() - t0,
                    "forbidden globals, %d file(s), %d problem(s)" % (len(files), len(problems)),
                    "\n".join(problems)))


def _match(path, pattern):
    if not pattern:
        return True
    if any(c in pattern for c in "*?["):
        return fnmatch.fnmatch(path, pattern) or fnmatch.fnmatch(os.path.basename(path), pattern)
    return pattern in path


def step_unit(r, games, pattern):
    t0 = time.time()
    files = sorted(glob.glob(os.path.join(ROOT, "engine", "tests", "*.test.luau")))
    for name in games:
        files += sorted(glob.glob(os.path.join(ROOT, "games", name, "tests", "*.test.luau")))
    files = [f for f in files if _match(_rel(f), pattern)]

    def one(f):
        s = time.time()
        code, out = _run(["luau", _rel(f)], timeout=300)
        return f, code, out, time.time() - s

    with ThreadPoolExecutor(max_workers=max(2, os.cpu_count() or 4)) as pool:
        results = list(pool.map(one, files))
    failed = [x for x in results if x[1] != 0]
    lines = []
    for f, code, out, secs in results:
        status = "PASS" if code == 0 else "FAIL"
        if code != 0 or not r.quiet:
            lines.append("%s %6.2fs  %s" % (status, secs, _rel(f)))
        if code != 0:
            lines.append(_indent(out.rstrip("\n"), 60))
    detail = "%d file(s), %d failed" % (len(files), len(failed))
    r.record(Result("unit", "FAIL" if failed else "PASS", time.time() - t0, detail, "\n".join(lines)))


def step_tools(r):
    t0 = time.time()
    code, out, summary = 0, "", []
    for start in ("tools/tests", "tools/live"):
        c, o = _run([sys.executable, "-m", "unittest", "discover", "-s", start], timeout=600)
        code = code or c
        out += o
        summary += [l for l in o.strip().split("\n") if l.startswith("Ran ")]
    r.record(Result("tools", "PASS" if code == 0 else "FAIL", time.time() - t0,
                    "python unittest" + (", " + "; ".join(summary) if summary else ""), out if code != 0 else ""))


def step_helper(r):
    t0 = time.time()
    helper = os.path.join(ROOT, "helper")
    if not os.path.isfile(os.path.join(helper, "Cargo.toml")):
        r.record(Result("helper", "SKIP", 0.0, "no helper/Cargo.toml"))
        return
    if shutil.which("cargo") is None:
        r.record(Result("helper", "FAIL", 0.0, "cargo is not on PATH"))
        return
    code, out = _run(["cargo", "test", "--quiet"], cwd=helper, timeout=1800)
    r.record(Result("helper", "PASS" if code == 0 else "FAIL", time.time() - t0, "cargo test",
                    out if code != 0 else ""))


def step_build(r, games):
    t0 = time.time()
    built, lines, errors = [], [], []
    for name in games:
        try:
            report = plunge_build.build(name)
            built.append(name)
            lines += report.lines
            lines += ["warning: " + w for w in report.warnings]
        except BuildError as e:
            errors.append("%s: %s" % (name, e))
    out = "\n".join(errors + ([] if r.quiet else lines))
    r.record(Result("build", "FAIL" if errors else "PASS", time.time() - t0,
                    "%d of %d game(s) built" % (len(built), len(games)), out))
    return built


def step_tern(r, built):
    t0 = time.time()
    if shutil.which("tern") is None:
        r.record(Result("tern", "FAIL", 0.0, "tern is not on PATH"))
        return
    lines, failed, ran = [], [], 0
    for name in built:
        pkg = os.path.join(ROOT, "dist", name)
        if not glob.glob(os.path.join(pkg, "tests", "*.txt")):
            lines.append("%s: no scenarios" % name)
            continue
        out_dir = os.path.join(ROOT, "out", "tern", name)
        shutil.rmtree(out_dir, ignore_errors=True)
        os.makedirs(out_dir, exist_ok=True)
        s = time.time()
        code, out = _run(["tern", "plugin", "test", _rel(pkg), "--out", _rel(out_dir)], timeout=900)
        ran += 1
        shots = sorted(glob.glob(os.path.join(out_dir, "**", "*.png"), recursive=True))
        status = "PASS" if code == 0 else "FAIL"
        lines.append("%s %6.2fs  %s (%d shot(s))" % (status, time.time() - s, name, len(shots)))
        lines += ["    " + _rel(p) for p in shots]
        if code != 0:
            failed.append(name)
            lines.append(_indent(out.rstrip("\n"), 80))
    r.record(Result("tern", "FAIL" if failed else "PASS", time.time() - t0,
                    "tern plugin test, %d package(s), %d failed" % (ran, len(failed)), "\n".join(lines)))


def starters():
    """Starter names: folders of starters/ with a game.json."""
    if not os.path.isdir(STARTERS_DIR):
        return []
    return sorted(d for d in os.listdir(STARTERS_DIR) if os.path.isfile(os.path.join(STARTERS_DIR, d, "game.json")))


def _starter_game_luau(gdir):
    """A made game's own .luau files (not .plunge/, gen/ or hidden folders)."""
    found = []
    for base, dirs, files in os.walk(gdir):
        dirs[:] = sorted(d for d in dirs if d != "gen" and not d.startswith("."))
        found += [os.path.join(base, f) for f in sorted(files) if f.endswith(".luau")]
    return found


def step_starters(r):
    """Every starter as a newcomer gets it: `plunge new --starter S` then `plunge test`, all in one sandbox
    root (out/starters, kept for the shots). Also the forbidden-globals lint over each starter's shipped Luau
    and luau-analyze over the made copies (they carry the .luaurc `plunge new` writes)."""
    t0 = time.time()
    names = starters()
    if not names:
        r.record(Result("starters", "SKIP", 0.0, "no starters/*/game.json"))
        return
    shutil.rmtree(STARTERS_OUT, ignore_errors=True)
    env = sandbox.env(STARTERS_OUT, cargo=False)
    games_dir = os.path.join(STARTERS_OUT, "games")
    before = sandbox.user_plugins()
    lines, failed, made = [], [], {}
    for name in names:
        s = time.time()
        gdir = os.path.join(games_dir, "t-" + name)
        code, obj, err = _run_json([sys.executable, PLUNGE_BIN, "new", "t-" + name, "--starter", name,
                                    "--dir", games_dir, "--json"], env, timeout=120)
        if code != 0 or not (obj or {}).get("ok"):
            failed.append(name)
            lines.append("FAIL %6.2fs  %s: plunge new failed (exit %d)" % (time.time() - s, name, code))
            lines.append(_indent(json.dumps(obj) if obj else err.rstrip("\n"), 40))
            continue
        made[name] = gdir
        code, obj, err = _run_json([sys.executable, PLUNGE_BIN, "test", gdir, "--json"], env, timeout=900)
        obj = obj or {}
        ok = code == 0 and obj.get("ok")
        steps = ", ".join("%s %s" % (st.get("name"), "ok" if st.get("ok") else "FAILED") for st in obj.get("steps", []))
        shots = obj.get("shots", [])
        lines.append("%s %6.2fs  %s: %s (%d shot(s))" % ("PASS" if ok else "FAIL", time.time() - s, name,
                                                          steps or "no steps", len(shots)))
        lines += ["    " + _rel(p) for p in shots]
        if not ok:
            failed.append(name)
            detail = [json.dumps(obj["error"])] if obj.get("error") else []
            detail += ["%s: %s" % (st.get("name"), st.get("detail")) for st in obj.get("steps", []) if not st.get("ok")]
            lines.append(_indent("\n".join(detail + [err.rstrip("\n")]), 60))

    # The lint reads the starters themselves; luau-analyze needs the copies' .luaurc (`@plunge`).
    shipped = []
    for name in names:
        sdir = os.path.join(STARTERS_DIR, name)
        shipped += [f for f in _starter_game_luau(sdir) if os.path.relpath(f, sdir).split(os.sep)[0] != "tests"]
    problems = _lint(shipped)
    if problems:
        failed.append("lint")
        lines += ["lint: " + p for p in problems]
    copies = [f for gdir in made.values() for f in _starter_game_luau(gdir)]
    if copies:
        code, out = _run(["luau-analyze"] + copies, timeout=300)
        if code != 0:
            failed.append("luau-analyze")
            out = _dedupe_diagnostics(out)
            for name, gdir in made.items():
                out = out.replace(_rel(gdir) + "/", "starters/%s/" % name)
            lines.append("luau-analyze:")
            lines.append(_indent(out, 80))

    after = sandbox.user_plugins()
    if before != after:
        failed.append("user plugins")
        lines.append("the user's own `tern plugin list` CHANGED: before %r, after %r" % (before, after))
    passed = len([n for n in names if n not in failed])
    r.record(Result("starters", "FAIL" if failed else "PASS", time.time() - t0,
                    "%d of %d starter(s) green; lint %d file(s), luau-analyze %d file(s)"
                    % (passed, len(names), len(shipped), len(copies)), "\n".join(lines)))


def step_launcher(r):
    """tools/launcher_build.py into out/launcher/pkg, then launcher/tests/run.py (the headless scenarios; it
    makes and checks its own sandbox, and crops the shots into out/launcher/shots)."""
    t0 = time.time()
    missing = [_rel(p) for p in (os.path.join(LAUNCHER_DIR, "plugin.toml"), LAUNCHER_BUILD, LAUNCHER_RUN)
               if not os.path.isfile(p)]
    if missing:
        r.record(Result("launcher", "SKIP", 0.0, "missing " + ", ".join(missing)))
        return
    pkg = os.path.join(ROOT, "out", "launcher", "pkg")
    code, out = _run([sys.executable, LAUNCHER_BUILD, "--out", pkg, "--quiet"], timeout=120)
    if code != 0:
        r.record(Result("launcher", "FAIL", time.time() - t0, "tools/launcher_build.py failed", out))
        return
    code, out = _run([sys.executable, LAUNCHER_RUN], timeout=3600)
    scenarios = sum(int(n) for n in re.findall(r"^run: tern plugin test \S+ \((\d+) scenarios\)", out, re.M))
    shots = len(re.findall(r"^shot: ", out, re.M))
    detail = "built %s; %d scenario(s), %d shot(s) in out/launcher/shots" % (_rel(pkg), scenarios, shots)
    missing = re.findall(r"^run: MISSING shot (.+)$", out, re.M)
    if missing:
        detail += "; missing: " + ", ".join(missing)
    if code == 0:  # run.py's own progress and shot lines; the full Tern log only on failure
        out = "\n".join(l for l in out.splitlines() if l.startswith(("run:", "shot:"))) if not r.quiet else ""
    r.record(Result("launcher", "PASS" if code == 0 else "FAIL", time.time() - t0, detail, out))


# --- main ----------------------------------------------------------------------------------------

def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/test.py", description="Run every Plunge check.")
    ap.add_argument("--only", action="append", default=[],
                    help="run only these steps (comma-separated, repeatable): " + ", ".join(STEPS))
    ap.add_argument("--game", help="limit game-specific work to games/NAME")
    ap.add_argument("-k", dest="pattern", help="run only Luau unit test files whose path contains PATTERN "
                                               "(or matches it as a glob)")
    ap.add_argument("--quiet", action="store_true", help="print step lines, failures and the summary only")
    args = ap.parse_args(argv)

    only = set()
    for o in args.only:
        only.update(x.strip() for x in o.split(",") if x.strip())
    bad = sorted(only - set(STEPS))
    if bad:
        ap.error("unknown step(s) %s; choose from %s" % (", ".join(bad), ", ".join(STEPS)))
    want = set(only) if only else set(STEPS)
    if "tern" in want:
        want.add("build")

    games = _games(args.game)
    r = Runner(args.quiet)
    t0 = time.time()
    if want & {"luau", "unit", "build", "tern"}:
        step_gen(r, games)
    if "luau" in want:
        step_analyze(r, games)
    if "lint" in want:
        step_lint(r, games)
    if "unit" in want:
        step_unit(r, games, args.pattern)
    if "tools" in want:
        step_tools(r)
    if "helper" in want:
        step_helper(r)
    built = step_build(r, games) if "build" in want else []
    if "tern" in want:
        step_tern(r, built)
    if "starters" in want:
        step_starters(r)
    if "launcher" in want:
        step_launcher(r)

    print()
    print("%-8s %-4s %8s  %s" % ("step", "", "time", "detail"))
    for x in r.results:
        print("%-8s %-4s %7.2fs  %s" % (x.step, x.status, x.seconds, x.detail))
    failed = [x.step for x in r.results if x.status == "FAIL"]
    print("%s in %.1fs%s" % ("FAILED" if failed else "ALL PASSED", time.time() - t0,
                            (": " + ", ".join(failed)) if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
