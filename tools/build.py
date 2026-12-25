#!/usr/bin/env python3
"""Build a Plunge game into a Tern plugin folder.

    python3 tools/build.py GAME [--out OUT] [--id ID] [--no-strip] [--max-gain G] [--quiet] [--json]
    python3 tools/build.py --gen [GAME]      only regenerate GAME's gen/ (data JSON, assets section)

GAME is a folder name under games/ or the path of any folder holding a game.json. OUT defaults to
dist/<name> for a game inside the project and GAME/.plunge/build for one outside it. See
docs/engine/building.md.
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import plunge_build  # noqa: E402
from plunge_luau import BuildError  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/build.py", description="Build a Plunge game into a Tern plugin.")
    ap.add_argument("game", nargs="?", help="folder name under games/, or the path of a folder with a game.json")
    ap.add_argument("--out", help="output folder (default dist/<game>, or GAME/.plunge/build outside the project)")
    ap.add_argument("--id", help="plugin id to use instead of game.json's id (block kinds follow)")
    ap.add_argument("--gen", action="store_true",
                    help="only generate the game's gen/: data JSON and the assets section's maps, atlases, "
                         "data and manifest (every game under games/ when none is named)")
    ap.add_argument("--no-strip", action="store_true", help="keep comments and layout in bundled modules")
    ap.add_argument("--max-gain", type=float, metavar="G",
                    help="cap the helper's master gain at G (0..1): lowers every --max-gain in helperArgs "
                         "above G and adds one when there is none (refused for a helper without the host half)")
    ap.add_argument("--quiet", action="store_true", help="print only warnings and errors")
    ap.add_argument("--json", action="store_true",
                    help='print one JSON object: {"ok": true, "changed", "warnings", "out"} or '
                         '{"ok": false, "error": {"file", "line", "message"}}')
    args = ap.parse_args(argv)

    try:
        if args.gen:
            names = [args.game] if args.game else plunge_build.games()
            for name in names:
                game = plunge_build.Game(name)
                plan = plunge_build.asset_plan(game)
                written = plunge_build.gen(game, plan)
                if not args.quiet:
                    print("%s: %d generated module(s)%s" % (game.name, len(written), "".join(
                        "\n  " + game.show(p) for p in written)))
                for w in plan.warnings:
                    print("warning: %s" % w, file=sys.stderr)
            return 0
        if not args.game:
            ap.error("name a game (one of: %s) or a game folder" % ", ".join(plunge_build.games()))
        report = plunge_build.build(args.game, args.out, strip=not args.no_strip, max_gain=args.max_gain,
                                    id=args.id)
    except BuildError as e:
        if args.json:
            print(json.dumps({"ok": False, "error": {"file": getattr(e, "file", None),
                                                     "line": getattr(e, "line", None),
                                                     "message": getattr(e, "message", None) or str(e)}}))
        else:
            print("error: %s" % e, file=sys.stderr)
        return 1
    if args.json:
        print(json.dumps({"ok": True, "changed": report.changed, "warnings": report.warnings,
                          "out": report.out}))
        return 0
    if not args.quiet:
        print("\n".join(report.lines))
    for w in report.warnings:
        print("warning: %s" % w, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
