#!/bin/bash
# Pure-Lua spin of B thousand loop iterations inside every 16 ms UI timer tick (el-keyframes N=100,
# which sends no per-tick ops): shows where bundle Lua time lands in the frame and where the budget trips.
cd /tmp/tern-engine-spike/perf
for b in 0 100 300 1000 3000 10000; do
  ./ctl.sh click .stop >/dev/null; ./ctl.sh click .burn-$b >/dev/null
  ./ctl.sh click .n-100 >/dev/null; ./ctl.sh click .m-el-keyframes >/dev/null
  ./m.sh burn-$b 300 2000
  echo "    after: $(./ctl.sh tree .status | grep -o "method=[^\"]*") $(./ctl.sh tree .plugin-ui | grep -o "UI timer exceeded [0-9]*ms")"
  ./ctl.sh tree .status | grep -q method= || { ./ctl.sh plugins load /tmp/tern-engine-spike/perf/pkg >/dev/null; ./ctl.sh wait 2000 >/dev/null; }
done
./ctl.sh plugins load /tmp/tern-engine-spike/perf/pkg >/dev/null
