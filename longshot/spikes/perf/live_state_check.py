#!/usr/bin/env python3
"""Rule-4 gate for the live-daemon window: reads `tern ctl --control SOCK state` JSON on stdin and prints
OK only when the shown, focused tab is our new LOCAL tab in /tmp/tern-engine-spike/perf (or, with
--bench, our Sprite Bench block). Anything else prints STOP and exits 1: then send only `quit`."""
import json
import sys

d = json.load(sys.stdin)
f = d.get("focused") or {}
active = [t["title"] for t in d.get("tabs", []) if t.get("active")]
local = isinstance(f.get("id"), int) and f["id"] < 2 ** 44  # remote hosts' pane ids sit above 2^44
want = "Sprite Bench" if "--bench" in sys.argv else "perf"
cwd_ok = "--bench" in sys.argv or f.get("cwd") == "/private/tmp/tern-engine-spike/perf"
ok = local and cwd_ok and active == [want] and f.get("label") == want
print(("OK" if ok else "STOP"), f"focused={f.get('id')} label={f.get('label')!r} cwd={f.get('cwd')!r} active={active}")
sys.exit(0 if ok else 1)
