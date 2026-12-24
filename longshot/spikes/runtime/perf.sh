#!/bin/bash
# Frame cost of the heartbeat path, headless, through a private `tern serve` (own socket, sandboxed HOME).
# usage: ./perf.sh   -> out/spikes/runtime/perf/<cell>.json and one summary line per cell
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(cd "$HERE/../../.." && pwd)/out/spikes/runtime
mkdir -p "$OUT/home" "$OUT/perf" "$OUT/logs" "$OUT/serve-logs"
SOCK=$OUT/ctl.sock
rm -f "$SOCK"
export HOME=$OUT/home STENCIL_LOG_DIR=$OUT/serve-logs PLUNGE_RT_OUT=$OUT/logs
tern serve --control "$SOCK" --out "$OUT/perf" > "$OUT/perf/serve.log" 2>&1 &
SERVE=$!
for i in $(seq 100); do [ -S "$SOCK" ] && break; sleep 0.1; done
c() { tern ctl --control "$SOCK" "$@"; }
c size 1200 700 >/dev/null
c plugins load "$HERE/pkg" >/dev/null
c palette '"New Spike Clock"' >/dev/null
c key Enter >/dev/null
c wait 500 >/dev/null
cell() { # name, then clicks
  local name=$1; shift
  for b in "$@"; do c click ".b-$b" >/dev/null; done
  c wait 300 >/dev/null
  c perf on >/dev/null
  c perf mark >/dev/null
  c wait 2000 >/dev/null
  c perf since > "$OUT/perf/$name.json"
  python3 - "$OUT/perf/$name.json" "$name" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
def find(o, path=""):
    if isinstance(o, dict):
        for k, v in o.items():
            yield from find(v, path + "." + k)
    elif isinstance(o, (int, float)):
        yield path, o
flat = dict(find(d))
keys = [k for k in flat if any(w in k for w in ("frames", "update", "cpu", "gpu", "gap", "dropped"))]
print(sys.argv[2], " ".join(f"{k.lstrip('.')}={flat[k]:.3g}" for k in sorted(keys)[:40]))
PY
}
cell idle stop
cell beat16 p16 start
cell beat8 p8
cell beat33 p33
c quit >/dev/null 2>&1
sleep 0.5; kill $SERVE 2>/dev/null; wait $SERVE 2>/dev/null
