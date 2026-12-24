#!/bin/bash
# Waits (up to MAX seconds, default 4 h) until tools/live/live.py's start gate opens (screen unlocked, user
# idle >= 5 min), then notifies the user that a test window is coming and runs one live session.
# usage: tools/live/when_idle.sh [GAME] [BLOCK] [MEASURE] [MAX]
cd "$(dirname "$0")/../.." || exit 1
GAME=${1:-bench}; BLOCK=${2:-Plunge Bench}; MEASURE=${3:-clock}; MAX=${4:-14400}
python3 tools/build.py "$GAME" --quiet >/dev/null || { echo "[when_idle] build failed"; exit 1; }
start=$(date +%s)
while :; do
	if python3 tools/live/live.py --check-only >/dev/null 2>&1; then break; fi
	if [ $(( $(date +%s) - start )) -ge "$MAX" ]; then echo "[when_idle] no idle window within ${MAX}s"; exit 3; fi
	sleep 60
done
osascript -e 'display notification "Opening a Plunge test window for about 2 minutes. Please click nothing in it." with title "Plunge longshot" sound name "Glass"' >/dev/null 2>&1
exec python3 tools/live/live.py --game "$GAME" --block "$BLOCK" --measure "$MEASURE"
