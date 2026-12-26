#!/usr/bin/env python3
"""`bin/plunge` for the `updated` scenarios (launcher/tests/updated/): `plunge update` answers as if it had just
updated Plunge to 0.2.0 and Comet Dash, the friend's game (no git, no network: the sandbox never updates for
real). Every other command runs the real bin/plunge."""

import json
import os
import sys

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))

if sys.argv[1:2] == ["update"]:
    print(json.dumps({
        "ok": True, "skipped": None,
        "plunge": {"state": "updated", "from": "0.1.0", "to": "0.2.0", "fromCommit": "1a2b3c4",
                   "toCommit": "5d6e7f8", "message": None},
        "friends": [{"id": "comet-dash", "name": "Comet Dash", "origin": "github.com/ana/games", "state": "updated",
                     "from": "0000000", "to": "9a8b7c6", "message": None}],
    }))
    sys.exit(0)
os.execv(sys.executable, [sys.executable, os.path.join(REPO, "bin", "plunge")] + sys.argv[1:])
