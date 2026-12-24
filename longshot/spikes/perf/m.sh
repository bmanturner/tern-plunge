#!/bin/bash
# usage: ./m.sh LABEL [warm_ms] [measure_ms] -> writes raw/LABEL.json (perf since) and prints a summary
L=$1; WARM=${2:-500}; MEAS=${3:-1000}
R=/tmp/tern-engine-spike/perf/${RAWDIR:-raw}; mkdir -p $R
./ctl.sh wait $WARM >/dev/null
./ctl.sh perf mark >/dev/null
./ctl.sh wait $MEAS >/dev/null
./ctl.sh perf since > $R/$L.json
python3 - "$R/$L.json" "$L" <<'PY'
import json,sys
L=sys.argv[2]; d=json.load(open(sys.argv[1]))
g=lambda k:(d.get(k) or {}).get('p50')
g95=lambda k:(d.get(k) or {}).get('p95')
print(f"{L:28s} frames={d['frames']} real_s={d['seconds']} hz={d.get('refreshHz')} present={d.get('present')} gap={d.get('gap')} dropped={d.get('dropped')} displays={d.get('displays')} cpu={g('cpu')}/{g95('cpu')} update={g('update')}/{g95('update')} style={g('style')} layout={g('layout')} paint={g('paint')} plan={g('plan')} frag={g('fragments')} gpu={g('gpu')}/{g95('gpu')} restyled={g('restyled')} laidOut={g('laidOut')} draws={g('draws')} over cpu/gpu={d['cpuOverBudget']}/{d['gpuOverBudget']}")
PY
