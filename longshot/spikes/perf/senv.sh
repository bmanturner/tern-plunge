#!/bin/bash
# Runs a command in a scrubbed environment whose Tern sees nothing of the user's: sandboxed HOME,
# config dir and daemon socket; no TERN_*/PI_* variables leak in from the surrounding Tern pane.
S=/tmp/tern-engine-spike/perf/home-real
exec env -i HOME=$S PATH="/usr/bin:/bin:/usr/sbin:/sbin:/Applications/Tern.app/Contents/MacOS" TMPDIR="$TMPDIR" \
  USER="$USER" LOGNAME="$LOGNAME" SHELL=/bin/zsh LANG=en_US.UTF-8 \
  TERN_CONFIG_DIR=$S/config TERN_DAEMON_SOCKET=$S/d.sock \
  STENCIL_PERF=${STENCIL_PERF:-1} STENCIL_LOG_DIR=/tmp/tern-engine-spike/perf/logs-real2 "$@"
