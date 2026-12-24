#!/bin/bash
# usage: ./ctl.sh COMMAND...   Talks to $CTL_SOCK: the private headless serve by default,
# or the separate real window when CTL_SOCK=/tmp/tern-plunge-perf.sock.
exec tern ctl --control "${CTL_SOCK:-/tmp/tern-engine-spike/perf/ctl.sock}" "$@"
