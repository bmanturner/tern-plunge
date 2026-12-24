#!/bin/bash
# Runs one live session as soon as tools/live/live.py's start gate opens (screen unlocked, user idle >= 5 min),
# waiting up to MAX seconds (default 4 h). live.py does the waiting, waking, notifying and launching in one
# process under one gate, so a display wake is never followed by a second idle check. It builds its own frozen,
# gain-capped package. Exit codes are live.py's: 0 ok, 1 failed, 3 postponed (nothing counted), 4 another
# run holds the lock, 5 quota used up.
# usage: tools/live/when_idle.sh [GAME] [BLOCK] [MEASURE] [MAX]
cd "$(dirname "$0")/../.." || exit 1
GAME=${1:-bench}; BLOCK=${2:-Plunge Bench}; MEASURE=${3:-clock}; MAX=${4:-14400}
exec python3 tools/live/live.py --game "$GAME" --block "$BLOCK" --measure "$MEASURE" --wait "$MAX"
