# Builds the FINDINGS table from raw/<cell>.json (perf since output of each cell).
import json, os
R = '/tmp/tern-engine-spike/perf/raw/'
def load(l):
    p = R + l + '.json'
    if not os.path.exists(p): return None
    d = json.load(open(p))
    return d if d.get('frames') else None
def g(d, k, q='p50'):
    v = d.get(k) if d else None
    return v[q] if v else None
idle = g(load('idle-100'), 'update')
DRY = {'el-inline': 'el-inline', 'el-will': 'el-inline', 'el-flow': 'el-inline', 'el-trans': 'el-inline',
       'el-lefttop': 'el-lefttop', 'cv-full': 'cv-full', 'cv-split': 'cv-split', 'cv-image': 'cv-image',
       'cv-camera': 'cv-camera', 'svg': 'svg'}
M = ['el-inline', 'el-will', 'el-flow', 'el-lefttop', 'el-trans', 'el-keyframes', 'el-kfsame', 'cv-full',
     'cv-split', 'cv-image', 'cv-camera', 'cv-static', 'cv-csscam', 'svg']
print('| method | N | Lua ms/tick (dry Δ) | update ms p50 (Lua+ops+style+layout) | style / layout ms p50 | CPU ms/frame p50 / p95 | GPU ms/frame p50 / p95 | restyled / laidOut per frame | 60 fps? |')
print('|---|---|---|---|---|---|---|---|---|')
for m in M:
    for n in (100, 500, 2000, 5000):
        d = load(f'{m}-{n}')
        dl = DRY.get(m)
        dd = load(f'{dl}-{n}-dry') if dl else None
        lua = f"{g(dd,'update') - idle:.3f}" if dd else ('0 (no per-tick Lua)' if m.startswith('el-k') else ('~0' if m in ('cv-static', 'cv-csscam') else '—'))
        if not d:
            print(f'| {m} | {n} | {lua} | FAULT (see notes) | | | | | no |'); continue
        cpu95 = g(d, 'cpu', 'p95'); gpu95 = g(d, 'gpu', 'p95')
        ok = 'yes' if cpu95 <= 16.7 and gpu95 <= 16.7 else 'no'
        print(f"| {m} | {n} | {lua} | {g(d,'update')} | {g(d,'style')} / {g(d,'layout')} | {g(d,'cpu')} / {cpu95} | {g(d,'gpu')} / {gpu95} | {g(d,'restyled'):.0f} / {g(d,'laidOut'):.0f} | {ok} |")
