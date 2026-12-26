"""The `plunge` commands (docs/design/tinkerers.md, "The CLI"; reference: docs/cli.md)."""

import argparse
import glob
import json
import os
import shutil
import sys
import time

from . import builder, share, update
from .checks import doctor_checks, run_setup
from .core import (DEMOS, GAMES_SRC, PROMPT_MD, REPO, BIN, STARTERS, STARTERS_DIR, CliError, Ctx, Out,
                   display_path, run, same_path, shell_quote, version)
from .games import (SHARE_DIR, Game, Tern, check_name, demo_object, ensure_gitignore, ensure_luaurc,
                    game_object, known_games, resolve_game, slugify, stop_watcher, watcher_pid)
from .watch import start_detached, watch

COMMANDS = (
    ("new", "make a game in ./NAME from a starter"),
    ("play", "build, link into Tern, rebuild on save (hot reload)"),
    ("stop", "stop watching and unlink it"),
    ("test", "Luau tests + headless Tern scenarios"),
    ("share", "package a game so anyone with Tern can play it"),
    ("list", "your games and their state"),
    ("setup", "link the launcher and demos; check Tern, luau, cargo"),
    ("update", "update Plunge and your friends' games"),
    ("doctor", "say what's missing and how to fix it"),
    ("prompt", "print a prompt for your AI agent"),
    ("config", "read or set settings (games-dir, auto-update)"),
)

TEXT_LIMIT = 2 * 1024 * 1024
COPY_IGNORE = shutil.ignore_patterns(".plunge", "gen", ".luaurc", "__pycache__", ".DS_Store")


def palette_hint(game_title):
    return "⌘K → New %s block" % game_title


def open_hint(out, title):
    """Tern's CLI cannot open a plugin block (only shells, files and harness scripts), so `play` says
    where the palette row is, inside a pane ("beside this pane") or outside one."""
    if os.environ.get("TERN_PANE_SOCKET"):
        out.say("Open it beside this pane: %s" % palette_hint(title))
    else:
        out.say("Open it in Tern: %s" % palette_hint(title))


def cmd_ref(game):
    """How to name the game in a follow-up command: its folder under the current one, else its slug when
    that finds it (a registered game), else its path."""
    shown = display_path(game.dir)
    if shown.startswith("./"):
        return shell_quote(shown[2:])
    if shown == ".":
        return "."
    try:
        found = resolve_game(game.ctx, game.slug)
        if same_path(found.dir, game.dir):
            return game.slug
    except CliError:
        pass
    return shell_quote(shown)


# --- new -------------------------------------------------------------------------------------------

def _escape(value, ext):
    if ext in (".json", ".luau", ".lua"):
        return json.dumps(value, ensure_ascii=False)[1:-1]
    return value


def fill_placeholders(folder, name, slug):
    for root, _dirs, files in os.walk(folder):
        for f in files:
            path = os.path.join(root, f)
            try:
                if os.path.getsize(path) > TEXT_LIMIT:
                    continue
                with open(path, "rb") as fh:
                    raw = fh.read()
                text = raw.decode("utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            if "{{" not in text:
                continue
            ext = os.path.splitext(f)[1].lower()
            new = text.replace("{{name}}", _escape(name, ext)).replace("{{slug}}", slug)
            if new != text:
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(new)


def cmd_new(ctx, args, out):
    ctx.refuse_if_stopped()
    name = args.name.strip()
    if any(ord(c) < 32 for c in name):
        raise CliError("bad-name", "Names can't hold control characters.")
    slug = check_name(name)
    starter = args.starter or "blank"
    src = os.path.join(STARTERS_DIR, starter)
    if starter not in STARTERS or not os.path.isfile(os.path.join(src, "game.json")):
        have = [s for s in STARTERS if os.path.isfile(os.path.join(STARTERS_DIR, s, "game.json"))]
        raise CliError("no-starter", "There's no %r starter. Pick one of: %s." % (
            starter, ", ".join(have) if have else "(none found in %s)" % STARTERS_DIR))
    parent = os.path.abspath(os.path.expanduser(args.dir or "."))
    dest = os.path.join(parent, slug)
    if os.path.lexists(dest):
        raise CliError("exists", "%s already exists. Pick another name, or play it: plunge play %s" % (
            display_path(dest), shell_quote(display_path(dest))))
    os.makedirs(parent, exist_ok=True)
    shutil.copytree(src, dest, ignore=COPY_IGNORE)
    fill_placeholders(dest, name, slug)
    manifest_path = os.path.join(dest, "game.json")
    with open(manifest_path, "r", encoding="utf-8") as f:
        manifest = json.load(f)
    if manifest.get("starter") != starter or manifest.get("name") != name:
        manifest["starter"] = starter
        manifest["name"] = name
        with open(manifest_path, "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent="\t", ensure_ascii=False)
            f.write("\n")
    ensure_luaurc(dest)
    ensure_gitignore(dest)
    ctx.touch_registry(dest)
    game = Game(ctx, dest)
    obj = game_object(ctx, game, Tern(ctx))
    out.result({"game": obj})
    out.say("Made %s in %s (%s starter)." % (name, display_path(dest), starter))
    out.say("Next: plunge play %s   then edit %s" % (cmd_ref(game), display_path(game.path(game.entry))))


# --- play ------------------------------------------------------------------------------------------

def _play_demo(ctx, args, out):
    demo = args.demo
    if demo not in DEMOS:
        raise CliError("no-demo", "There's no %r demo. Pick one of: %s." % (demo, ", ".join(DEMOS)))
    tern = Tern(ctx)
    tern.require()
    plugin_id = ctx.demo_id(demo)
    dest = ctx.builds_dir(plugin_id)
    out.progress("Building the %s demo…" % demo)
    ok, _changed, error, _warnings = builder.build_package(demo, dest, plugin_id, os.path.join(GAMES_SRC, demo))
    if not ok:
        raise CliError("build-failed", "The %s demo didn't build: %s" % (demo, builder.format_error(error)),
                       extra={"buildError": error})
    tern.ensure_linked(plugin_id, dest)
    obj = demo_object(ctx, demo, tern)
    out.result({"demo": obj, "watcher": None})
    out.say("%s is linked as %s." % (obj["name"], plugin_id))
    open_hint(out, obj["name"])


def cmd_play(ctx, args, out):
    ctx.refuse_if_stopped()
    if args.demo:
        if args.dir:
            raise CliError("usage", "Give a game folder or --demo, not both.", exit_code=2)
        return _play_demo(ctx, args, out)
    tern = Tern(ctx)
    tern.require()
    game = resolve_game(ctx, args.dir)
    ensure_luaurc(game.dir)
    ctx.touch_registry(game.dir, played=time.time())
    if args.detach:
        if watcher_pid(game) is None:
            game.write_state("building")
        t0 = time.time()
        pid, started = start_detached(ctx, game)
        out.result({"game": game_object(ctx, game, tern), "watcher": {"pid": pid, "started": started}})
        if not out.json:  # --json returns at once (the launcher polls `plunge list`)
            _report_background_build(ctx, game, tern, out, t0, started)
        out.say("%s %s in the background (pid %d; log %s)." % (
            "Watching" if started else "Already watching", game.name, pid,
            display_path(game.path(".plunge", "play.log"))))
        if not args.no_open:
            open_hint(out, game.title)
        out.say("plunge stop %s stops it and unlinks the game." % cmd_ref(game))
        return
    # a foreground `play` takes over from a detached watcher (two would race on the same build)
    if not args.once and stop_watcher(game) is not None:
        out.progress("Took over from the background watcher.")
    out.progress("Building %s…" % game.name)
    r = builder.build_game(ctx, game, log=out.progress)
    if r["ok"]:
        linked = tern.ensure_linked(game.plugin_id, game.build_dir)
        out.say("Built %s in %.1fs%s." % (game.name, r["seconds"],
                                         ", linked as " + game.plugin_id if linked else " (%s)" % game.plugin_id))
        if not args.no_open:
            open_hint(out, game.title)
    elif args.once:
        raise CliError("build-failed", "%s didn't build: %s\nFix it and run plunge play again." % (
            game.name, builder.format_error(r["error"])), extra={"game": game_object(ctx, game, tern)})
    else:
        out.say("%s didn't build: %s" % (game.name, builder.format_error(r["error"])))
    if args.once:
        out.result({"game": game_object(ctx, game, tern), "watcher": None})
        out.say("Next: edit %s, then plunge play %s again (or leave plunge play running to rebuild on save)." % (
            display_path(game.path(game.entry)), cmd_ref(game)))
        return
    out.result({"game": game_object(ctx, game, tern), "watcher": {"pid": os.getpid(), "started": True}})
    out.say("Watching %s for saves. Ctrl-C stops watching; the game stays linked." % display_path(game.dir))
    watch(ctx, game, detached=False, first_build=False, say=out.progress)
    out.say("\nStopped watching. %s stays linked; plunge stop %s unlinks it." % (game.name, cmd_ref(game)))


def _report_background_build(ctx, game, tern, out, t0, started, timeout=15.0):
    """Waits (human mode only) for the watcher's first build to land in state.json and says how it went,
    as a foreground `play` would."""
    if started:
        out.progress("Building %s…" % game.name)
    end = t0 + timeout
    state = game.state() or {}
    while state.get("status") == "building" and time.time() < end:
        time.sleep(0.1)
        state = game.state() or {}
    status = state.get("status")
    if status == "error":
        out.say("%s didn't build: %s  (fix it and save)" % (game.name, builder.format_error(state.get("error") or {})))
        return
    if status != "ok":
        out.say("Still building after %ds; the log below says how it ends." % timeout)
        return
    # the watcher links right after it writes the state
    while not tern.linked(game.plugin_id, game.build_dir) and time.time() < end:
        time.sleep(0.1)
        tern.ids(fresh=True)
    linked = tern.linked(game.plugin_id, game.build_dir)
    if started:
        out.say("Built %s in %.1fs%s." % (game.name, time.time() - t0,
                                         ", linked as " + game.plugin_id if linked else " (not linked yet)"))
    else:
        out.say("%s is built%s." % (game.name, " and linked as " + game.plugin_id if linked else ""))


def cmd_watch(ctx, args, out):
    """Hidden: the detached watcher `play --detach` starts."""
    game = Game(ctx, args.dir)
    ensure_luaurc(game.dir)
    reason = watch(ctx, game, detached=True, first_build=True, say=lambda s: print(s, flush=True))
    print("watcher stopped: %s" % reason, flush=True)


# --- stop ------------------------------------------------------------------------------------------

def cmd_stop(ctx, args, out):
    tern = Tern(ctx)
    stopped = []
    if args.all:
        targets, demos = known_games(ctx), list(DEMOS)
    elif args.demo:
        if args.demo not in DEMOS:
            raise CliError("no-demo", "There's no %r demo. Pick one of: %s." % (args.demo, ", ".join(DEMOS)))
        targets, demos = [], [args.demo]
    else:
        try:
            targets, demos = [resolve_game(ctx, args.dir)], []
        except CliError:
            orphan = _orphan_id(ctx, tern, args.dir)
            if not orphan:
                raise
            tern.unlink(orphan, force=True)
            out.result({"stopped": [orphan]})
            out.say("Unlinked %s (its folder is gone)." % orphan)
            return
    for game in targets:
        pid = stop_watcher(game)
        unlinked = False
        if tern.linked(game.plugin_id, game.build_dir):
            unlinked = tern.unlink(game.plugin_id)
        if pid or unlinked:
            stopped.append(game.plugin_id)
            out.say("Stopped %s (%s)." % (game.name, game.plugin_id))
    for demo in demos:
        plugin_id = ctx.demo_id(demo)
        if tern.linked(plugin_id, ctx.builds_dir(plugin_id)) and tern.unlink(plugin_id):
            stopped.append(plugin_id)
            out.say("Unlinked the %s demo (%s)." % (demo, plugin_id))
    out.result({"stopped": stopped})
    if not stopped:
        out.say("Nothing was playing. Nothing to stop.")
    elif len(targets) == 1 and not demos:
        out.say("plunge play %s brings it back." % cmd_ref(targets[0]))


def _orphan_id(ctx, tern, arg):
    """A linked `<base>-<slug>` whose folder is gone, named by slug or id. (Tern's list may leave it out:
    the link file is what counts.)"""
    if not arg:
        return None
    prefix = ctx.id_base + "-"
    for cand in (arg, prefix + slugify(arg)):
        if cand.startswith(prefix):
            target = tern.link_target(cand)
            if target and not os.path.exists(target):
                return cand
    return None


# --- test ------------------------------------------------------------------------------------------

def _tail(text, lines=30):
    parts = text.strip().splitlines()
    return "\n".join(parts[-lines:])


def run_steps(ctx, game, out, no_tern):
    """`plunge test`'s steps (analyze, unit, build into .plunge/test-build, tern). Returns (steps, shots)."""
    ensure_luaurc(game.dir)
    steps = []

    def step(name, ok, detail):
        steps.append({"name": name, "ok": ok, "detail": detail})
        mark = "✓" if ok else "✗"
        first, _, rest = detail.partition("\n")
        out.progress("%s %s  %s" % (mark, name, first))
        if rest and not ok:
            out.progress("    " + rest.replace("\n", "\n    "))

    # analyze (gen/ first, so generated modules are current)
    builder.generate(game)
    ran, error, raw = builder.analyze(ctx, game, tests=True)
    if not ran:
        step("analyze", False, "luau-analyze not found (plunge doctor says how to get it)")
    elif error:
        step("analyze", False, builder.format_error(error) + "\n" + _tail(raw))
    else:
        step("analyze", True, "%d file(s)" % len(game.luau_files(tests=True)))

    # unit tests
    luau = ctx.tool("luau")
    unit_files = sorted(os.path.relpath(f, game.dir) for f in glob.glob(game.path("tests", "*.test.luau")))
    if not unit_files:
        step("unit", True, "no tests/*.test.luau")
    elif not luau:
        step("unit", False, "luau not found (plunge doctor says how to get it)")
    for rel in unit_files if luau else []:
        code, o, e = run([luau, rel], cwd=game.dir, timeout=300)
        text = (o + e).strip()
        if code == 0:
            step("unit " + rel, True, text.splitlines()[-1] if text else "passed")
        else:
            step("unit " + rel, False, "exit %d\n%s" % (code, _tail(text)))

    # build into .plunge/test-build
    test_build = game.path(".plunge", "test-build")
    ok, _changed, berror, warnings = builder.build_package(game.dir, test_build, game.plugin_id, game.dir)
    step("build", ok, ("%d warning(s)" % len(warnings) if warnings else "built") if ok
         else builder.format_error(berror))

    # headless Tern scenarios
    shots_dir = game.path(".plunge", "shots")
    scenarios = sorted(glob.glob(game.path("tests", "*.txt")))
    shots = []
    if no_tern:
        step("tern", True, "skipped (--no-tern)")
    elif not scenarios:
        step("tern", True, "no tests/*.txt scenarios")
    elif not ok:
        step("tern", False, "skipped: the build failed")
    elif not ctx.tool("tern"):
        step("tern", False, "tern not found (plunge doctor says how to get it)")
    else:
        shutil.rmtree(shots_dir, ignore_errors=True)
        os.makedirs(shots_dir, exist_ok=True)
        out.progress("  running %d scenario(s) headless…" % len(scenarios))
        code, o, e = run([ctx.tool("tern"), "plugin", "test", test_build] + scenarios + ["--out", shots_dir],
                         cwd=game.dir, timeout=900)
        # light-theme shots first, then the -dark ones
        shots = sorted(glob.glob(os.path.join(shots_dir, "**", "*.png"), recursive=True),
                       key=lambda p: (p.endswith("-dark.png"), p))
        if code == 0:
            light = [p for p in shots if not p.endswith("-dark.png")]
            step("tern", True, "%d scenario(s), %d shot(s) (+ dark-theme copies)" % (len(scenarios), len(light)))
        else:
            step("tern", False, "exit %d\n%s" % (code, _tail(o + e)))
    return steps, shots


def cmd_test(ctx, args, out):
    game = resolve_game(ctx, args.dir)
    steps, shots = run_steps(ctx, game, out, args.no_tern)
    failed = [s for s in steps if not s["ok"]]
    if failed:
        raise CliError("tests-failed", "%d of %d step(s) failed: %s" % (
            len(failed), len(steps), ", ".join(s["name"] for s in failed)), extra={"steps": steps, "shots": shots})
    out.result({"steps": steps, "shots": shots})
    light = [display_path(p) for p in shots if not p.endswith("-dark.png")]
    if len(light) == 1:
        out.say("Shots: %s" % light[0])
    elif light:
        out.say("Shots:\n" + "\n".join("  " + p for p in light))
    out.say("All green. Next: plunge play %s" % cmd_ref(game))


# --- share -----------------------------------------------------------------------------------------

def cmd_share(ctx, args, out):
    game = resolve_game(ctx, args.dir)
    play = game.path(SHARE_DIR)
    share.check_dir(game)
    pid = share.share_id(ctx, game, args.id)
    if args.no_test:
        ensure_luaurc(game.dir)
        steps = []
    else:
        steps, shots = run_steps(ctx, game, out, False)
        failed = [s for s in steps if not s["ok"]]
        if failed:
            raise CliError("tests-failed", "%d of %d step(s) failed: %s. Fix them, or share anyway with --no-test." % (
                len(failed), len(steps), ", ".join(s["name"] for s in failed)), extra={"steps": steps, "shots": shots})

    ok, changed, error, warnings = builder.build_package(game.dir, play, pid, game.dir)
    if not ok:
        raise CliError("build-failed", "%s didn't build: %s" % (game.name, builder.format_error(error)),
                       extra={"buildError": error})
    for w in warnings:
        out.progress("warning: " + w)

    files, size = share.stats(play)
    snd = share.sound(game, play)
    zip_path = share.write_zip(game, play) if args.zip else None
    state, src = share.git_state(ctx, game)
    install = "tern plugin install " + shell_quote(src) if src else None
    out.result({"game": game_object(ctx, game, Tern(ctx)), "steps": steps,
                "share": {"dir": play, "id": pid, "version": game.manifest.get("version"), "changed": changed,
                          "files": files, "bytes": size, "sound": None if snd in ("none", "missing") else snd,
                          "git": state, "install": install, "zip": zip_path}})

    ref = cmd_ref(game)
    out.say("Shared %s as %s in %s (%d files, %d KB)%s." % (game.name, pid, display_path(play), files,
                                                          max(1, round(size / 1024)), "" if changed else " (no change)"))
    if snd == "missing":
        out.say("No sound in this package: the sound helper isn't built (plunge setup builds it).")
    elif snd != "none":
        out.say("Sound is built for %s; on other machines the game plays silently." % snd)
    if zip_path:
        out.say("Wrote %s. Send it; they run:" % display_path(zip_path))
        out.say("  unzip %s.zip && tern plugin install ./%s" % (game.slug, game.slug))
        out.say("  then " + palette_hint(game.title))
        return
    shown = display_path(game.dir)
    if shown.startswith("./"):
        shown = shown[2:]
    gitc = "git" if shown == "." else "git -C " + shell_quote(shown)
    if state in ("none", "no-github"):
        out.say("To share a link, put this folder on GitHub and run plunge share %s again." % ref)
        out.say("To share a file instead: plunge share %s --zip" % ref)
        return
    if state == "ignored":
        out.say("%s/ is ignored by git here: take it out of .gitignore, then share again." % SHARE_DIR)
        return
    if state == "dirty":
        out.say("Commit and push it:")
        out.say("  %s add %s && %s commit -m %s && %s push -u origin HEAD" % (
            gitc, SHARE_DIR, gitc, shell_quote("Share " + game.name), gitc))
    elif state == "unpushed":
        out.say("Push it:")
        out.say("  %s push -u origin HEAD" % gitc)
    out.say("It's pushed. Anyone with Tern can play it:" if state == "pushed"
            else "Anyone with Tern can then play it:")
    out.say("  " + install)
    out.say("  then " + palette_hint(game.title))
    out.say("After a change: plunge share %s, push, and they run it again with --force." % ref)


# --- list ------------------------------------------------------------------------------------------

def sorted_games(objs):
    played = sorted((g for g in objs if g["lastPlayed"]), key=lambda g: -g["lastPlayed"])
    never = sorted((g for g in objs if not g["lastPlayed"]), key=lambda g: (g["name"].lower(), g["dir"]))
    return played + never


def cmd_list(ctx, args, out):
    tern = Tern(ctx)
    registry = ctx.registry()
    known = known_games(ctx)
    games = sorted_games([game_object(ctx, g, tern, registry) for g in known])
    # known_games may have pruned the registry; lastPlayed comes from the copy read before
    friends = share.friends(ctx, tern, known)
    payload = {"gamesDir": ctx.games_dir, "games": games, "friends": friends}
    demos = [demo_object(ctx, d, tern) for d in DEMOS] if args.all else None
    if demos is not None:
        payload["demos"] = demos
    out.result(payload)
    if not games:
        out.say("No games yet. Make one: plunge new \"Moon Miner\"")
    else:
        out.say("Your games:")
        width = max(len(g["name"]) for g in games)
        for g in games:
            flags = [g["status"]] + (["linked"] if g["linked"] else []) + (["watching"] if g["watching"] else [])
            out.say("  %-*s  %-22s %s" % (width, g["name"], " ".join(flags), display_path(g["dir"])))
            if g["error"]:
                out.say("  %-*s  ↳ %s" % (width, "", builder.format_error(g["error"])))
    if demos is not None:
        out.say("Demos:")
        for d in demos:
            out.say("  %-20s %s plunge play --demo %s" % (d["name"], "linked  " if d["linked"] else "        ",
                                                           d["demo"]))
    if friends:
        out.say("From friends:")
        for f in friends:
            out.say("  %-20s %-28s %s" % (f["name"], "from " + f["from"] if f["from"] else
                                          "v" + f["version"] if f["version"] else "", palette_hint(f["name"])))
    if games:
        out.say(list_hint(ctx, games[0]))


def list_hint(ctx, g):
    """One line that fits the most recent game's state."""
    game = Game(ctx, g["dir"])
    ref = cmd_ref(game)
    main = display_path(g["main"])
    if g["status"] == "error" and g["error"]:
        e = g["error"]
        where = display_path(game.path(e["file"])) if e.get("file") else main
        if e.get("file") and e.get("line"):
            where += ":%d" % e["line"]
        return "Next: fix %s (%s)%s" % (where, e.get("message") or "build failed",
                                         "; it rebuilds on save" if g["watching"] else ", then plunge play %s" % ref)
    if g["watching"]:
        return "Next: edit %s; it reloads on save" % main
    if g["linked"]:
        return "Next: edit %s, then plunge play %s to rebuild on save" % (main, ref)
    return "Next: plunge play %s" % ref


# --- setup / doctor --------------------------------------------------------------------------------

def _print_checks(out, checks):
    for c in checks:
        mark = "✓" if c["ok"] else ("✗" if c["required"] else "·")
        out.say("%s %-14s %s" % (mark, c["name"], c["detail"]))
        if not c["ok"] and c["fix"]:
            out.say("  %-14s → %s" % ("", c["fix"]))


def cmd_doctor(ctx, args, out):
    checks = doctor_checks(ctx, Tern(ctx))
    bad = [c for c in checks if c["required"] and not c["ok"]]
    _print_checks(out, checks)
    if bad:
        raise CliError("checks-failed", "%d required check(s) failed: %s" % (
            len(bad), ", ".join(c["name"] for c in bad)), extra={"checks": checks})
    out.result({"checks": checks})
    optional = [c for c in checks if not c["ok"]]
    out.say("All set%s. Next: plunge new \"Moon Miner\"" % (
        " (the · lines are optional)" if optional else ""))


def cmd_setup(ctx, args, out):
    result = run_setup(ctx, out)
    _print_checks(out, result["checks"])
    bad = [c for c in result["checks"] if c["required"] and not c["ok"]]
    if result["failures"] or bad:
        problems = result["failures"] + ["%s: %s" % (c["name"], c["detail"]) for c in bad]
        raise CliError("setup-failed", "Setup didn't finish: " + "; ".join(problems), extra={
            "linked": result["linked"], "pathLine": result["pathLine"], "checks": result["checks"]})
    out.result({"linked": result["linked"], "pathLine": result["pathLine"], "checks": result["checks"]})
    out.say("")
    if result["onPath"]:
        out.say("plunge is on your PATH.")
    else:
        out.say("Put plunge on your PATH: add this line to ~/.zshrc (or your shell's startup file):")
        out.say("  " + result["pathLine"])
    if ctx.id_base in result["linked"]:
        out.say("In Tern: ⌘K → New Plunge block opens the launcher. Or: plunge new \"Moon Miner\"")
    else:
        out.say("Next: plunge new \"Moon Miner\"")


def cmd_update(ctx, args, out):
    result = update.run_update(ctx, out, args.auto)
    out.result(result)
    update.say_result(ctx, out, result)


# --- prompt / config -------------------------------------------------------------------------------

def prompt_text():
    try:
        with open(PROMPT_MD, "r", encoding="utf-8") as f:
            text = f.read()
    except OSError:
        raise CliError("no-prompt", "The agent prompt (%s) is missing." % PROMPT_MD)
    return text.replace("{{repo}}", REPO).replace("{{plunge}}", BIN).replace(
        "{{docs}}", os.path.join(REPO, "docs"))


def cmd_prompt(ctx, args, out):
    text = prompt_text()
    out.result({"prompt": text})
    out.say(text.rstrip("\n"))


CONFIG_KEYS = ("games-dir", "auto-update")
CONFIG_ENV = {"games-dir": "PLUNGE_GAMES_DIR", "auto-update": "PLUNGE_AUTO_UPDATE"}


def config_values(ctx):
    return {"games-dir": ctx.games_dir, "auto-update": "on" if ctx.auto_update else "off"}


def cmd_config(ctx, args, out):
    if args.key is None:
        values = config_values(ctx)
        out.result({"config": values})
        for k, v in values.items():
            out.say("%s  %s" % (k, v))
        return
    if args.key not in CONFIG_KEYS:
        raise CliError("unknown-key", "There's no %r setting. Settings: %s." % (args.key, ", ".join(CONFIG_KEYS)))
    if args.value is not None:
        if args.key == "games-dir":
            value = os.path.abspath(os.path.expanduser(args.value))
            if os.path.exists(value) and not os.path.isdir(value):
                raise CliError("bad-value", "%s is a file, not a folder." % value)
            ctx.config["gamesDir"] = value
            said = "Games folder: %s" % value
        else:
            value = args.value.lower()
            if value not in ("on", "off"):
                raise CliError("bad-value", "auto-update is on or off, not %r." % args.value)
            ctx.config["autoUpdate"] = value == "on"
            said = ("Auto-update on: the launcher checks for updates once a day." if value == "on" else
                    "Auto-update off. plunge update still updates when you ask.")
        ctx.save_config()
        values = config_values(ctx)
        out.result({"config": values})
        out.say(said)
        if values[args.key] != value:
            out.say("(%s is set, so %s wins while it is.)" % (CONFIG_ENV[args.key], values[args.key]))
        return
    values = config_values(ctx)
    out.result({"config": values})
    out.say(values[args.key])


# --- argument parsing ------------------------------------------------------------------------------

class Parser(argparse.ArgumentParser):
    def error(self, message):
        if message.startswith("argument COMMAND: invalid choice"):
            message = "unknown command. Commands: %s (plunge --help)" % ", ".join(c for c, _ in COMMANDS)
        raise CliError("usage", message, exit_code=2, extra={"_usage": self.format_usage()})


def make_parser():
    p = Parser(prog="plunge", usage="plunge COMMAND [ARGS] [--json]",
               description="Plunge: make small games that run in a Tern pane.",
               epilog="Every command takes --json (one JSON object on stdout) and --help. "
                      "Start here: plunge new \"Moon Miner\". Reference: docs/cli.md")
    p.add_argument("--version", action="store_true", help="print plunge's version")
    p.add_argument("--json", action="store_true", help=argparse.SUPPRESS)
    sub = p.add_subparsers(dest="command", metavar="COMMAND", title="commands", parser_class=Parser)
    common = Parser(add_help=False)
    common.add_argument("--json", action="store_true", help="print one JSON object on stdout")
    helps = dict(COMMANDS)

    def add(name):
        return sub.add_parser(name, help=helps[name], description=helps[name], parents=[common])

    s = add("new")
    s.add_argument("name", metavar="NAME", help="the game's name, like \"Moon Miner\" (folder: moon-miner)")
    s.add_argument("--starter", metavar="|".join(STARTERS), help="what to start from (default: blank)")
    s.add_argument("--dir", metavar="PARENT", help="make it inside PARENT (default: the current folder)")

    s = add("play")
    s.add_argument("dir", nargs="?", metavar="DIR", help="the game folder (default: .) or a game's name")
    s.add_argument("--demo", metavar="|".join(DEMOS), help="build and link a demo instead")
    s.add_argument("--once", action="store_true", help="build and link, then exit (no watching)")
    s.add_argument("--detach", action="store_true", help="watch in the background and return at once")
    s.add_argument("--no-open", action="store_true", help="don't say how to open it")

    s = add("stop")
    s.add_argument("dir", nargs="?", metavar="DIR", help="the game folder (default: .) or a game's name")
    s.add_argument("--demo", metavar="|".join(DEMOS), help="unlink a demo instead")
    s.add_argument("--all", action="store_true", help="every game and demo")

    s = add("test")
    s.add_argument("dir", nargs="?", metavar="DIR", help="the game folder (default: .) or a game's name")
    s.add_argument("--no-tern", action="store_true", help="skip the headless Tern scenarios")

    s = add("share")
    s.add_argument("dir", nargs="?", metavar="DIR", help="the game folder (default: .) or a game's name")
    s.add_argument("--zip", action="store_true", help="also write NAME.zip beside the game folder")
    s.add_argument("--id", metavar="ID",
                   help="plugin id to share it under (default: the one shared before, else plunge-NAME)")
    s.add_argument("--no-test", action="store_true", help="share without running the tests first")

    s = add("list")
    s.add_argument("--all", action="store_true", help="add the demos")

    add("setup")
    s = add("update")
    s.add_argument("--auto", action="store_true",
                   help="what the launcher runs: skip when checked in the last 20 h or auto-update is off")
    add("doctor")
    add("prompt")

    s = add("config")
    s.add_argument("key", nargs="?", metavar="KEY", help="games-dir or auto-update")
    s.add_argument("value", nargs="?", metavar="VALUE", help="the new value")

    w = sub.add_parser("_watch", parents=[common])
    w.add_argument("dir")
    # keep the hidden watcher out of the help's command list
    sub._choices_actions = [a for a in sub._choices_actions if a.dest != "_watch"]
    return p


HANDLERS = {"new": cmd_new, "play": cmd_play, "stop": cmd_stop, "test": cmd_test, "share": cmd_share,
            "list": cmd_list, "setup": cmd_setup, "update": cmd_update, "doctor": cmd_doctor, "prompt": cmd_prompt,
            "config": cmd_config, "_watch": cmd_watch}


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    out = Out("--json" in argv)
    parser = make_parser()
    try:
        args = parser.parse_args(argv)
        if not args.command and args.version:
            out.result({"version": version()})
            out.say("plunge %s" % (version() or "(no VERSION file)"))
            return 0
        if not args.command:
            parser.print_help()
            return 0
        out = Out(getattr(args, "json", False))
        HANDLERS[args.command](Ctx(), args, out)
        return 0
    except CliError as err:
        usage = err.extra.pop("_usage", None)
        if usage and not out.json:
            sys.stderr.write(usage)
        out.error(err)
        return err.exit_code
    except KeyboardInterrupt:
        return 130
