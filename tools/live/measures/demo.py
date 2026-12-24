"""Real-window numbers for the demos (dungeon, platformer), run by tools/live/live.py (never directly):
  python3 tools/live/live.py --game dungeon --block "Plunge Dungeon" --measure demo
  python3 tools/live/live.py --game platformer --block "Plunge Platformer" --measure demo

`measure(session)`: a read-only wait (<= 20 s) for the staged bundle's `data-loaded`; the title scene; Enter
to start, and the scene must turn to `level` within 10 s; then two timing windows (`perf mark` ... `perf
since`), idle in the level and holding ArrowRight; one `shot` of our window; Escape, and the scene must show
`pause`. Every command goes through `session.ctl` (focus, prompt and idle gates; a failed command stops the
session). The live package is silent (`--max-gain 0`).

Steps per second: `tree` does not report attributes, so the window times the game's own tick with
`expect-node`, which returns when a selector first matches: it waits for `data-tick` to reach a value ending
in 00-04, then alternately 50-54 and 00-04, six crossings in all, i.e. 300 ticks (+-4: the stage mirrors the
tick once per drawn frame, so a crossing is seen within the 5-value window). Each window lasts about 5 s.
Pass: steps/s within 60 +- 1 in both windows, drawn frames/s >= 30, CPU p95 < 16 ms.
"""
import json
import time

LOADED = ".pl-root[data-loaded]"
READY_S = 20.0
SCENE_S = 10.0
PAUSE_S = 5.0
CROSSINGS = 6
TICKS_PER_CROSSING = 50
GAMES = ("dungeon", "platformer")
KEYS = frozenset(("Enter", "Escape", "ArrowRight"))


def _json(out):
    try:
        return json.loads(out)
    except ValueError:
        return None


def _count(session, selector):
    """How many elements match (0 when none or the read was refused)."""
    code, out = session.ctl("tree", selector, allow_fail=True)
    d = _json(out) if code == 0 else None
    return (d.get("count") or 0) if isinstance(d, dict) else 0


def _rect(session, selector):
    code, out = session.ctl("tree", selector, allow_fail=True)
    d = _json(out) if code == 0 else None
    nodes = d.get("nodes") if isinstance(d, dict) else None
    return nodes[0].get("rect") if nodes and isinstance(nodes[0], dict) else None


def _wait_for(session, selector, seconds, what):
    deadline = time.monotonic() + seconds
    while _count(session, selector) < 1:
        if time.monotonic() >= deadline:
            session.abort("%s not seen within %g s" % (what, seconds))
        time.sleep(0.25)


def scene(name):
    return ".pl-root[data-scene='%s']" % name


def _key(session, verb, k):
    if k not in KEYS:
        session.abort("key %r is not one the demo measure sends" % k)
    session.ctl(verb, k)


def _crossing(session, suffixes):
    sel = ",".join(".pl-root[data-tick$='%02d']" % n for n in suffixes)
    session.ctl("expect-node", '"%s"' % sel)  # waits up to 20 s; a timeout fails the command and stops
    return time.monotonic()


def steps_per_second(session):
    """(steps/s, ticks, seconds) from six 50-tick crossings of the stage's `data-tick`."""
    a, b = range(0, 5), range(50, 55)
    start = _crossing(session, a)
    end = start
    for i in range(CROSSINGS):
        end = _crossing(session, b if i % 2 == 0 else a)
    ticks = CROSSINGS * TICKS_PER_CROSSING
    seconds = end - start
    return (round(ticks / seconds, 2) if seconds > 0 else None), ticks, round(seconds, 3)


def _perf(d):
    if not isinstance(d, dict):
        return None
    out = {k: d[k] for k in ("frames", "seconds", "refreshHz", "dropped") if k in d}
    for k in ("cpu", "gpu", "update", "gap"):
        v = d.get(k)
        if isinstance(v, dict):
            out[k] = {q: v.get(q) for q in ("p50", "p95", "max") if q in v}
    return out


def window(session, name, hold=None):
    """One timing window; `hold` is a key held down for its length (released only when it completes)."""
    if hold:
        _key(session, "keydown", hold)
    session.ctl("perf", "mark")
    rate, ticks, seconds = steps_per_second(session)
    _, out = session.ctl("perf", "since")
    if hold:
        _key(session, "keyup", hold)
    perf = _perf(_json(out))
    drawn = round(perf["frames"] / perf["seconds"], 2) if perf and perf.get("frames") and perf.get("seconds") else None
    cpu95 = ((perf or {}).get("cpu") or {}).get("p95")
    result = {
        "steps/s": rate, "ticks": ticks, "seconds": seconds, "drawn/s": drawn, "perf": perf,
        "fit": {"root": _rect(session, ".pl-root"), "game": _rect(session, ".pl-game")},
        "pass_steps": rate is not None and abs(rate - 60.0) <= 1.0,
        "pass_drawn": drawn is not None and drawn >= 30.0,
        "pass_cpu": isinstance(cpu95, (int, float)) and cpu95 < 16.0,
    }
    session.log("measure-window", name=name, steps=rate, drawn=drawn, cpu95=cpu95)
    return result


def measure(session):
    game = getattr(session.args, "game", None)
    if game not in GAMES:
        session.abort("the demo measure runs on %s only (got %r)" % (" or ".join(GAMES), game))
    r = {}
    _wait_for(session, LOADED, READY_S, "data-loaded")  # reads only: the bundle loads in stages
    _wait_for(session, scene("title"), SCENE_S, "the title scene")
    _key(session, "key", "Enter")
    _wait_for(session, scene("level"), SCENE_S, "the level scene after Enter")
    time.sleep(1.0)  # the dissolve into the level
    r["idle"] = window(session, "idle")
    r["run_right"] = window(session, "run_right", hold="ArrowRight")
    code, out = session.ctl("shot", "%s-level" % game, allow_fail=True)
    r["shot"] = {"ok": code == 0, "reply": (out or "").strip()[:300]}
    _key(session, "key", "Escape")
    deadline = time.monotonic() + PAUSE_S
    paused = False
    while not paused and time.monotonic() < deadline:
        paused = _count(session, scene("pause")) >= 1
        if not paused:
            time.sleep(0.25)
    r["paused"] = paused
    session.log("measure-pause", paused=paused)
    r["pass"] = {
        "steps_60_idle": r["idle"]["pass_steps"],
        "steps_60_run": r["run_right"]["pass_steps"],
        "drawn_30": r["idle"]["pass_drawn"] and r["run_right"]["pass_drawn"],
        "cpu_p95_under_16ms": r["idle"]["pass_cpu"] and r["run_right"]["pass_cpu"],
        "pause_scene": paused,
    }
    return r
