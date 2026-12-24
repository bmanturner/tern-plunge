"""Live-window check of the adapter's clock, relay and fit on the bench block.

Run by tools/live/live.py (never directly):
  python3 tools/live/live.py --game bench --block "Plunge Bench" --measure clock

`measure(session)` runs the seven checks of docs/engine/tern-adapter.md ("Live-window check") against
the open bench block (games/bench) and returns a dict. Every command goes through `session.ctl`, which
re-checks that the focused pane is our block and the window log has no prompt line before each, and
that the user is still idle before each input; any failed command stops the session. A missing or
unreadable `.bench-status` stops it too (`session.abort`). Timing windows are real time: `perf mark`,
5 s, `perf since`, then the block's `.bench-status` line (`key=value` pairs, read with `tree`).
Screenshots are only `shot` of our own window (recorded as skipped if the command is refused).

Bench only, and silent: it refuses any game but `bench` and sends only the bench keys below, none of
which plays a sound (4 is a timed `ping` to the helper, never a `play` line).
Bench keys: 1 idle, 2 2000 sprites, 3 busy host 300 ms, 4 a timed silent `ping` per step, 5 heartbeat
16 ms, 6 heartbeat 8 ms, r reset counters, x a counted test key.
"""
import json
import time

WINDOW_S = 5.0
SIZES = ((1000, 640), (1480, 900), (2000, 1200))
BENCH_KEYS = frozenset(("1", "2", "3", "4", "5", "6", "r", "x"))
REQUIRED = ("tick", "every", "upd", "sim", "host", "stale-n")
LOADED = ".pl-root[data-loaded]"
READY_S = 20.0


def _json(out):
    try:
        return json.loads(out)
    except ValueError:
        return None


def _find_text(obj):
    """The bench status from a `tree .bench-status` reply: the texts of every matching node, joined (the
    bundle splits the status over several elements because `tree` truncates a node's text at about 200
    chars). None when it does not look like the bench status."""
    nodes = obj.get("nodes") if isinstance(obj, dict) else None
    if not isinstance(nodes, list):
        return None
    text = " ".join(n["text"] for n in nodes if isinstance(n, dict) and isinstance(n.get("text"), str) and n["text"])
    return text if "every=" in text and "upd=" in text else None


def _parse(text):
    values = {}
    for part in text.split():
        if "=" in part:
            k, v = part.split("=", 1)
            values[k] = v
    return values


def status(session):
    """The bench status as a dict of strings; stops the session when it cannot be read."""
    _, out = session.ctl("tree", ".bench-status")
    text = _find_text(_json(out))
    if text is None:
        session.abort("no .bench-status line in the focused block")
    values = _parse(text)
    missing = [k for k in REQUIRED if k not in values]
    if missing:
        session.abort(".bench-status lacks %s" % ", ".join(missing))
    return values


def wait_ready(session, timeout=READY_S):
    """The bundle loads in stages: wait (reads only, no input) until the stage reports `data-loaded` and
    `.bench-status` has every required key. Stops the session when that does not happen within `timeout`."""
    why = "never polled"
    deadline = time.monotonic() + timeout
    while True:
        code, out = session.ctl("tree", LOADED, allow_fail=True)
        found = _json(out) if code == 0 else None
        if not isinstance(found, dict) or not found.get("count"):  # no match is `{"ok":true,"count":0}`
            why = "stage not loaded"
        else:
            code, out = session.ctl("tree", ".bench-status", allow_fail=True)
            text = _find_text(_json(out)) if code == 0 else None
            missing = [k for k in REQUIRED if k not in _parse(text or "")]
            if text is not None and not missing:
                return
            why = "no .bench-status line" if text is None else ".bench-status lacks %s" % ", ".join(missing)
        if time.monotonic() >= deadline:
            session.abort("bench block not ready after %g s: %s" % (timeout, why))
        time.sleep(0.5)


def _num(values, key):
    try:
        return float(values.get(key, ""))
    except ValueError:
        return None


def _triple(values, key):
    """'p50/p95/max' -> [p50, p95, max] floats, or None."""
    parts = (values.get(key) or "").split("/")
    try:
        return [float(p) for p in parts] if len(parts) == 3 else None
    except ValueError:
        return None


def _perf_summary(d):
    if not isinstance(d, dict):
        return None
    out = {}
    for k in ("frames", "seconds", "refreshHz", "present", "dropped", "displays", "settled"):
        if k in d:
            out[k] = d[k]
    for k in ("cpu", "gpu", "update", "gap"):
        v = d.get(k)
        if isinstance(v, dict):
            out[k] = {q: v.get(q) for q in ("p50", "p95", "max") if q in v}
    return out


def _bench_key(session, k):
    if k not in BENCH_KEYS:
        session.abort("key %r is not a bench key" % k)
    return k


def key(session, k, pause=0.05):
    session.ctl("key", _bench_key(session, k))
    time.sleep(pause)


def window(session, name, seconds=WINDOW_S):
    """Reset the counters, measure `seconds` of real time, return perf + status + derived rates."""
    key(session, "r", 0.4)
    session.ctl("perf", "mark")
    time.sleep(seconds)
    _, out = session.ctl("perf", "since")
    perf = _perf_summary(_json(out))
    st = status(session)
    host = _num(st, "host") or 0.0
    secs = host / 1000.0 if host > 0 else seconds
    rates = {}
    for k in ("every", "upd", "beats", "hbeats", "relay-req", "relay-fired", "steps"):
        v = _num(st, k)
        if v is not None:
            rates[k + "/s"] = round(v / secs, 2)
    sim = _num(st, "sim")
    count = _num(st, "count")
    result = {
        "perf": perf,
        "status": st,
        "rates": rates,
        "sim/host": round(sim / host, 4) if sim is not None and host > 0 else None,
        "count/host": round(count / host, 4) if count is not None and host > 0 else None,
        "drawn/s": round(perf["frames"] / perf["seconds"], 2) if perf and perf.get("seconds") else None,
    }
    session.log("measure-window", name=name, simhost=result["sim/host"], rates=rates,
                drawn=result["drawn/s"])
    return result


def shot(session, name):
    """A shot of our own window, if the window accepts it; else recorded as skipped."""
    code, out = session.ctl("shot", name, allow_fail=True)
    return {"ok": code == 0, "reply": (out or "").strip()[:300]}


def measure(session):
    if getattr(session.args, "game", None) != "bench":
        session.abort("the clock measure runs on the bench game only (got %r)" % getattr(session.args, "game", None))
    r = {}
    wait_ready(session)  # the bench block has loaded and answers before any input
    session.ctl("perf", "on")
    # focus the game box (a click inside the block), then start idle at P=16
    session.ctl("click", ".pl-game")
    time.sleep(0.3)
    key(session, "1")
    key(session, "5", 1.0)

    # 1 + 2. idle at P=16 and P=8: callback rates, merged beats, t deltas, staleness, sim/host
    r["idle_p16"] = window(session, "idle_p16")
    key(session, "6", 1.0)
    r["idle_p8"] = window(session, "idle_p8")
    key(session, "5", 1.0)
    for name in ("idle_p16", "idle_p8"):
        st = r[name]["status"]
        r[name]["dt_ms"] = _triple(st, "dt")
        r[name]["stale_ms"] = _triple(st, "stale-ms")
        n = _num(st, "stale-n")  # `-` or 0: no staleness samples, so the check fails
        r[name]["stale_n"] = n
        r[name]["pass_stale"] = n is not None and n > 0 and r[name]["stale_ms"] is not None
        sh = r[name]["sim/host"]
        r[name]["pass_simhost"] = sh is not None and abs(sh - 1.0) <= 0.01

    # 3. a timed ping on every step: relays requested/fired, beat -> host event delay, helper round trip
    key(session, "4", 0.5)
    w = window(session, "sound")
    st = w["status"]
    w["relay_ms"] = _triple(st, "relay-ms")
    w["relay_beats"] = _triple(st, "relay-beats")
    w["rtt_ms"] = _triple(st, "rtt-ms")
    w["pass_relay_p95"] = w["relay_ms"] is not None and w["relay_ms"][1] < 33.0
    r["sound"] = w

    # 4. keys during relays: 30 presses 16 ms apart and one 500 ms hold, a shot during relays
    key(session, "r", 0.4)
    for _ in range(30):
        session.ctl("key", _bench_key(session, "x"))
        time.sleep(0.016)
    session.ctl("keydown", _bench_key(session, "x"))
    r["keys_shot"] = shot(session, "bench-relays")
    time.sleep(0.5)
    session.ctl("keyup", _bench_key(session, "x"))
    time.sleep(0.5)
    st = status(session)
    r["keys"] = {"kdx": st.get("kdx"), "kux": st.get("kux"), "relay-fired": st.get("relay-fired"),
                 "pass": st.get("kdx") == "31" and st.get("kux") == "31"}
    session.log("measure-keys", **r["keys"])

    # 5. the same load with 2000 canvas sprites drawn from update
    key(session, "2", 1.0)
    w = window(session, "sprites")
    w["relay_ms"] = _triple(w["status"], "relay-ms")
    r["sprites"] = w
    r["sprites_shot"] = shot(session, "bench-sprites")
    key(session, "1", 0.5)

    # 6. a 300 ms busy host handler: late skips, longest t gap (freeze), sim/host after it
    key(session, "r", 0.5)
    key(session, "3", 3.0)
    st = status(session)
    host = _num(st, "host") or 0.0
    sim = _num(st, "sim")
    r["busy"] = {"busy": st.get("busy"), "skips": st.get("skips"), "dt_ms": _triple(st, "dt"),
                 "sim/host": round(sim / host, 4) if sim is not None and host > 0 else None}
    session.log("measure-busy", **r["busy"])

    # 7. window resize to three sizes: the fit follows, and a shot of each
    fits = []
    for w_, h_ in SIZES:
        session.ctl("resize", str(w_), str(h_))
        time.sleep(1.5)
        st = status(session)
        fits.append({"size": "%dx%d" % (w_, h_), "fit": st.get("fit"), "fitn": st.get("fitn"),
                     "shot": shot(session, "bench-fit-%dx%d" % (w_, h_))})
    r["fit"] = fits
    session.log("measure-fit", fits=[(f["size"], f["fit"]) for f in fits])
    if getattr(session.args, "size", None):
        w_, h_ = session.args.size.split("x")
        session.ctl("resize", w_, h_)

    r["pass"] = {
        "simhost_p16": r["idle_p16"]["pass_simhost"],
        "simhost_p8": r["idle_p8"]["pass_simhost"],
        "stale_samples_p16": r["idle_p16"]["pass_stale"],
        "stale_samples_p8": r["idle_p8"]["pass_stale"],
        "relay_p95_under_33ms": r["sound"]["pass_relay_p95"],
        "keys_31": r["keys"]["pass"],
        "fit_changes": len({f["fit"] for f in fits}) == len(fits),
    }
    return r
