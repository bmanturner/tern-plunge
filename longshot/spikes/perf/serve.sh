#!/bin/bash
# Starts a private headless Tern on ./ctl.sock with a sandboxed HOME and log dir, loads the package
# and opens the bench block. Never touches the user's running Tern.
cd /tmp/tern-engine-spike/perf
mkdir -p home logs
export HOME=/tmp/tern-engine-spike/perf/home STENCIL_LOG_DIR=/tmp/tern-engine-spike/perf/logs STENCIL_PERF=${STENCIL_PERF:-100000}
nohup tern serve --control /tmp/tern-engine-spike/perf/ctl.sock --out /tmp/tern-engine-spike/perf/out-serve > serve.log 2>&1 &
for i in $(seq 50); do [ -S ctl.sock ] && break; sleep 0.1; done
./ctl.sh size 1280 800 >/dev/null
./ctl.sh plugins load /tmp/tern-engine-spike/perf/pkg >/dev/null
./ctl.sh palette '"New Sprite Bench"' >/dev/null
./ctl.sh key Enter >/dev/null
./ctl.sh wait 500 >/dev/null
./ctl.sh tree .status
