#!/usr/bin/env python3
"""Build a Plunge game into a Tern plugin folder.

    python3 tools/build.py <game> [--out dist/<game>] [--no-strip] [--max-gain G] [--quiet]
    python3 tools/build.py --gen [<game>]      only regenerate games/<game>/gen/ (data JSON, assets section)

See docs/engine/building.md.
"""

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import plunge_build  # noqa: E402
from plunge_luau import BuildError  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/build.py", description="Build games/<game>/ into a Tern plugin.")
    ap.add_argument("game", nargs="?", help="folder name under games/")
    ap.add_argument("--out", help="output folder (default dist/<game>)")
    ap.add_argument("--gen", action="store_true",
                    help="only generate games/<game>/gen/: data JSON and the assets section's maps, atlases, "
                         "data and manifest (every game when none is named)")
    ap.add_argument("--no-strip", action="store_true", help="keep comments and layout in bundled modules")
    ap.add_argument("--max-gain", type=float, metavar="G",
                    help="cap the helper's master gain at G (0..1): lowers every --max-gain in helperArgs "
                         "above G and adds one when there is none (refused for a helper without the host half)")
    ap.add_argument("--quiet", action="store_true", help="print only warnings and errors")
    args = ap.parse_args(argv)

    try:
        if args.gen:
            names = [args.game] if args.game else plunge_build.games()
            for name in names:
                game = plunge_build.Game(name)
                plan = plunge_build.asset_plan(game)
                written = plunge_build.gen(game, plan)
                if not args.quiet:
                    print("%s: %d generated module(s)%s" % (name, len(written), "".join(
                        "\n  " + plunge_build.rel(p) for p in written)))
                for w in plan.warnings:
                    print("warning: %s" % w, file=sys.stderr)
            return 0
        if not args.game:
            ap.error("name a game (one of: %s)" % ", ".join(plunge_build.games()))
        report = plunge_build.build(args.game, args.out, strip=not args.no_strip, max_gain=args.max_gain)
    except BuildError as e:
        print("error: %s" % e, file=sys.stderr)
        return 1
    if not args.quiet:
        print("\n".join(report.lines))
    for w in report.warnings:
        print("warning: %s" % w, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
