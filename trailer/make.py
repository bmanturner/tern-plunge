#!/usr/bin/env python3
"""Makes Plunge's launch trailer: `out/trailer/plunge-trailer.mp4` (1920×1080, 60 fps, 46.4 s).

    python3 trailer/make.py [--only music|cards|film|cut] [--take NAME]...

Runs music.py (the chiptune bed), cards.py (captions, end card), film.py (the takes, filmed headless in a
sandbox) and cut.py (the edit), stopping at the first failure. `--take` refilms only those takes (with
`--only film`, or before the cut). The edit itself lives in `edl.py`. Needs ffmpeg (`brew install ffmpeg`).
"""

import argparse
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
STEPS = ["music", "cards", "film", "cut"]


def main(argv=None):
    ap = argparse.ArgumentParser(prog="trailer/make.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--only", choices=STEPS, help="run one step")
    ap.add_argument("--take", action="append", default=[], help="film only this take (repeatable)")
    args = ap.parse_args(argv)
    missing = [t for t in ("ffmpeg", "ffprobe") if not shutil.which(t)]
    if missing:
        print("make: %s not on PATH; install it with `brew install ffmpeg`" % " and ".join(missing))
        return 1
    for step in [args.only] if args.only else STEPS:
        cmd = [sys.executable, os.path.join(HERE, step + ".py")]
        if step == "film":
            for take in args.take:
                cmd += ["--take", take]
        print("make: %s" % step, flush=True)
        if subprocess.run(cmd).returncode != 0:
            print("make: %s failed" % step)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
