#!/bin/bash
# usage: ./cell.sh METHOD N [dry=0|1] [crt=0|1] [warm_ms] [measure_ms]
# Rebuilds the bench with METHOD and N sprites, then records `perf since` over measure_ms of app time.
# If the UI instance faulted, prints the fault and reloads the package.
M=$1; N=$2; DRY=${3:-0}; CRT=${4:-0}; WARM=${5:-500}; MEAS=${6:-1000}
L="$M-$N"; [ "$DRY" = 1 ] && L="$L-dry"; [ "$CRT" = 1 ] && L="$L-crt"
for try in 1 2 3; do
  ./ctl.sh click .stop >/dev/null
  ./ctl.sh click .dry-$DRY >/dev/null
  ./ctl.sh click .crt-$CRT >/dev/null
  ./ctl.sh click .n-$N >/dev/null
  ./ctl.sh click .m-$M >/dev/null
  ./ctl.sh tree .status | grep -q "method=$M n=$N " && break
  ./ctl.sh tree .status | grep -q "method=" || break   # faulted: let m.sh/FAULT report it
  ./ctl.sh wait 1000 >/dev/null
done
./m.sh "$L" "$WARM" "$MEAS"
S=$(./ctl.sh tree .status | grep -o '"text":"[^"]*"')
if [ -z "$S" ]; then
  echo "    FAULT($L) $(./ctl.sh tree .plugin-ui | grep -o '"text":"[^"]\{0,120\}')"
  if [ -n "$CTL_SOCK" ]; then echo "    real window: not reloading; stop"; exit 1; fi
  ./ctl.sh plugins load /tmp/tern-engine-spike/perf/pkg >/dev/null
  for i in $(seq 40); do ./ctl.sh wait 250 >/dev/null; ./ctl.sh tree .status | grep -q 'method=none' && break; done
  ./ctl.sh wait 1000 >/dev/null
else
  echo "    status($L) $S"
fi
