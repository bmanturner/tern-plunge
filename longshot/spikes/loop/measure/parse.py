# Reads `tern plugin test` output of a tickgrid scenario; prints per-tick interval stats per timer.
import re, sys
step = int(sys.argv[1]); t = 0; last = {}; fires = {}
seen_first = False
for line in sys.stdin:
    if "-dark" in line and line.strip().endswith(")"): break
    m = re.search(r'"t(\d+)=(\d+)"', line)
    if not m: continue
    ms, n = int(m.group(1)), int(m.group(2))
    if ms == 17 and seen_first: t += step   # t17 is printed first in each boxes block
    if ms == 17: seen_first = True
    if ms in last and n > last[ms]:
        fires.setdefault(ms, []).extend([t] * (n - last[ms]))
    last[ms] = n
for ms, f in sorted(fires.items()):
    d = [b - a for a, b in zip(f, f[1:])]
    print(f"every({ms}) step={step}ms: ticks={len(f)} intervals n={len(d)} mean={sum(d)/len(d):.3f} min={min(d)} max={max(d)} hist={ {k: d.count(k) for k in sorted(set(d))} }")
