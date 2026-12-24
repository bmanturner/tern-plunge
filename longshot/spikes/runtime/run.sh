#!/bin/bash
# usage: [RUN=label] ./run.sh scen/NAME.txt [tern shot args...]
# Prepends `plugins load <pkg>`, runs it once (light theme) and copies the host's logs to out/spikes/runtime/runs/NAME/.
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
OUT=$ROOT/out/spikes/runtime
name=${RUN:-$(basename "$1" .txt)}
mkdir -p "$OUT/logs" "$OUT/scen" "$OUT/runs/$name"
rm -f "$OUT/logs/"* "$OUT/runs/$name/"*
{ echo "plugins load $HERE/pkg"; cat "$1"; } > "$OUT/scen/$name.txt"
src=$1
shift
PLUNGE_RT_OUT=$OUT/logs tern shot "$OUT/scen/$name.txt" --theme light --out "$OUT/runs" "$@" > "$OUT/runs/$name/stdout.txt" 2>&1
code=$?
cp "$OUT/logs/"* "$OUT/runs/$name/" 2>/dev/null
echo "exit=$code  -> $OUT/runs/$name"
exit $code
