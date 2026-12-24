#!/bin/bash
# Real-time pacing without a window: a private `tern serve` (own socket, sandboxed HOME) left idle for
# real seconds keeps its clock running while the heartbeat timer is pending, so host wall time and the
# bundle's counters can be compared. usage: ./serve_rt.sh ["Block title"] [sound button] [seconds]
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(cd "$HERE/../../.." && pwd)/out/spikes/runtime
TITLE=${1:-Spike Relay Two}; SND=${2:-s6}; SECS=${3:-3}
mkdir -p "$OUT/home" "$OUT/serve" "$OUT/logs" "$OUT/serve-logs"
SOCK=$OUT/rt.sock
rm -f "$SOCK" "$OUT/logs/"*
export HOME=$OUT/home STENCIL_LOG_DIR=$OUT/serve-logs PLUNGE_RT_OUT=$OUT/logs
tern serve --control "$SOCK" --out "$OUT/serve" > "$OUT/serve/serve.log" 2>&1 &
SERVE=$!
for i in $(seq 100); do [ -S "$SOCK" ] && break; sleep 0.1; done
c() { tern ctl --control "$SOCK" "$@"; }
hud() { c tree ".hud div" | grep -o '"text":"[^"]*"' | sed 's/"text":"//; s/"$//' | grep -E "^(every|simA|snd|reissue|kd=)"; }
c size 1200 700 >/dev/null
c plugins load "$HERE/pkg" >/dev/null
sleep 1 # serve reloads a freshly loaded package once, ~0.3 s later (MEASURED); open the block after that
c palette "\"New $TITLE\"" >/dev/null
c key Enter >/dev/null
c wait 300 >/dev/null
c click ".b-$SND" >/dev/null; c wait 50 >/dev/null
c click .b-p16 >/dev/null; c wait 50 >/dev/null
sleep "$SECS"
c click .b-report >/dev/null
echo "--- after ${SECS}s real time, heartbeat 16 ms, sound button $SND"; hud; cat "$OUT/logs/"summary-*.txt
c click .b-busy300 >/dev/null
sleep 1
c click .b-report >/dev/null
echo "--- after a 300 ms busy host handler and 1 s real time"; hud; head -3 "$OUT/logs/"summary-*.txt; grep snd_delay "$OUT/logs/"summary-*.txt
c quit >/dev/null 2>&1
sleep 0.5; kill $SERVE 2>/dev/null; wait $SERVE 2>/dev/null
