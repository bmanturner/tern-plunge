"""Brief criterion 4 in a real window: the launcher's two flows, run by tools/live/live.py (never directly):
  python3 tools/live/live.py --game launcher --block Plunge --measure launcher

`measure(session)`, after live.py opened the frozen launcher (`plunge-dev`) from the palette and verified it:
  (a) reads only: the launcher's `data-loaded`, a game list fetched by this run's CLI (`data-listed-fresh`, never
      a list cached by an earlier session) and its focus on Plunge Dungeon (`data-v='home:dungeon'`);
  (b) Enter: the `plunge-dev-dungeon` block must appear in the launcher's slot (same session and tab; the
      window's active tab shows it and no longer shows the launcher), focused; the demo package must be the
      silent one live.py built (not rebuilt by the launcher); the demo's stage loads; then the demo pane is
      closed by id and the launcher must be back in that slot with focus;
  (c) N, the blank starter, the name `live<4 hex>`, Enter: within 120 s the game block `plunge-dev-<slug>.game`
      in the launcher's slot and a file block on `<games>/<slug>/main.luau` beside it (same tab, both shown),
      each recorded as ours as it appears; the game's package must be silent;
  (d) the game focused, its greeting read from the HUD; ArrowRight held three times (0.4 s each), then
      main.luau edited on disk (the HUD line now prints the alien's position); the watcher's rebuild
      (`.plunge/state.json` `builtAt` advances with status ok) and Tern's reload must show the new HUD text in
      the same game pane, with x at least 30 px right of the starter's spawn (160): the moved state survived the
      reload. One more hold must move the readout (it is live);
  (e) the game pane closed by id: the launcher must be back in its slot with main.luau still beside it, and its
      stage must report `data-placement='beside'` (the file block was moved to the game's right).
Every command goes through the session's gates (focus, prompt, idle before input; pane ownership for focus and
close). Waits for new panes read only `state` and the daemon's listing. Any failed step stops the session
with its reason.
"""
import json
import os
import re

LC = ".lc-root"
STARTER = "blank"
SPAWN = (160, 84)  # where the blank starter's alien starts (checked in main.luau before the edit)
MOVED_MIN = 30  # px right of the spawn that only the held keys explain
HOLDS, HOLD_S = 3, 0.4
READY_S = 20.0
LISTED_S = 30.0
STEP_S = 5.0
OPEN_S = 30.0
BACK_S = 10.0
NEW_S = 120.0
BUILD_S = 60.0
RELOAD_S = 30.0
POLL_S = 0.25
KEYS = frozenset(("Enter", "n", "ArrowRight"))
HUD_RE = re.compile(r'(?m)^([ \t]*)hud:text\("hello", "Hi from [^"\n]*", \{ at = "top" \}\)[ \t]*$')
SPAWN_RE = re.compile(r'self\.alien = self:spawn\("alien", \{ x = %d, y = %d,' % SPAWN)


def _json(out):
    try:
        return json.loads(out)
    except (TypeError, ValueError):
        return None


def nodes(session, selector):
    """The visible matches' nodes (none when nothing matches or the read was refused)."""
    code, out = session.ctl("tree", selector, allow_fail=True)
    d = _json(out) if code == 0 else None
    n = d.get("nodes") if isinstance(d, dict) else None
    return [x for x in n if isinstance(x, dict)] if isinstance(n, list) else []


def count(session, selector):
    code, out = session.ctl("tree", selector, allow_fail=True)
    d = _json(out) if code == 0 else None
    if not isinstance(d, dict):
        return 0
    if isinstance(d.get("count"), int):
        return d["count"]
    return len(d.get("nodes") or [])


def wait_count(session, selector, seconds, what):
    deadline = session.now() + seconds
    while count(session, selector) < 1:
        if session.now() >= deadline:
            session.abort("%s not seen within %g s" % (what, seconds))
        session.pause(POLL_S)


def wait_stage_focus(session):
    """Before the first key after the launcher (re)gains its pane: keyboard focus inside its stage, as the
    headless scenarios wait for it (`expect-node ".lc-root:focus"`)."""
    wait_count(session, LC + ":focus", STEP_S, "keyboard focus inside the launcher's stage")


def pills(session):
    return [n.get("text") for n in nodes(session, ".pl-pill") if isinstance(n.get("text"), str)]


def wait_pills(session, test, seconds, what):
    deadline = session.now() + seconds
    while True:
        texts = pills(session)
        hit = test(texts)
        if hit:
            return texts, hit
        if session.now() >= deadline:
            session.abort("%s not seen within %g s (HUD: %r)" % (what, seconds, texts[:4]))
        session.pause(POLL_S)


def key(session, verb, k):
    if k not in KEYS:
        session.abort("key %r is not one the launcher measure sends" % k)
    session.ctl(verb, k)


def hold(session, k, seconds):
    key(session, "keydown", k)
    session.pause(seconds)
    key(session, "keyup", k)


def shown(d):
    panes = d.get("panes") if isinstance(d, dict) else None
    return [p.get("id") for p in panes if isinstance(p, dict)] if isinstance(panes, list) else None


def in_slot(d, pane, launcher):
    """The window's active tab shows `pane` and no longer the launcher."""
    sp = shown(d)
    return sp is not None and pane in sp and launcher not in sp


def over(d, pane, launcher):
    """The window focuses `pane`, shown in place of the launcher."""
    return (d.get("focused") or {}).get("id") == pane and in_slot(d, pane, launcher)


def mtime(path):
    try:
        return os.stat(path).st_mtime_ns
    except OSError:
        return None


def read_state(path):
    try:
        with open(path) as f:
            d = json.load(f)
    except (OSError, ValueError):
        return None
    return d if isinstance(d, dict) else None


def readout(name):
    rx = re.compile(r"LIVE-%s x=(-?\d+) y=(-?\d+)" % re.escape(name))

    def test(texts):
        for t in texts:
            m = rx.search(t)
            if m:
                return int(m.group(1)), int(m.group(2))
        return None
    return test


def step_demo(session, r):
    """(b) Enter on Plunge Dungeon: the demo becomes the pane; closing it brings the launcher back."""
    launcher, shell = session.block, session.shell
    session.wait_focus(launcher, STEP_S, shown=[launcher])
    demo_manifest = os.path.join(session.demo_pkg, "plugin.toml")
    built = mtime(demo_manifest)
    wait_stage_focus(session)
    key(session, "key", "Enter")
    t0 = session.now()
    found, _ = session.await_panes({"demo": ("block", session.demo_ident)}, OPEN_S,
                                   lambda d, f: "demo" in f and over(d, f["demo"], launcher),
                                   "the dungeon demo over the launcher")
    demo = found["demo"]
    session.wait_focus(demo, STEP_S, shown=[demo], hidden=[launcher])
    if mtime(demo_manifest) != built or not session.silent(session.demo_pkg):
        session.abort("the demo package changed after live.py built it silent")
    lw = session.pane_gate([shell, demo], [launcher])
    r["demo"] = {"pane": demo, "seconds": round(session.now() - t0, 2), "launcher": session.where(launcher, lw)}
    session.log("measure-demo-open", **r["demo"])
    wait_count(session, ".pl-root[data-loaded='1']", READY_S, "the demo's data-loaded")
    session.close_own(demo)
    session.wait_focus(launcher, BACK_S, shown=[launcher], hidden=[demo])
    session.pane_gate([shell, launcher])
    r["demo"]["back"] = True
    session.log("measure-demo-closed", launcher=launcher)


def step_new(session, r):
    """(c) N, blank starter, a name, Enter: the game over the launcher, main.luau beside it."""
    launcher, shell, name = session.block, session.shell, session.game_name
    wait_count(session, LC + "[data-v^='home:']", STEP_S, "the launcher's home screen")
    wait_stage_focus(session)  # it just came back from under the demo
    key(session, "key", "n")
    wait_count(session, LC + "[data-v='starter:%s']" % STARTER, STEP_S, "the starter step on the blank starter")
    key(session, "key", "Enter")
    wait_count(session, LC + "[data-v='name:']", STEP_S, "the empty name step")
    session.ctl("type", '"%s"' % name)
    wait_count(session, LC + "[data-v='name:%s']" % name, STEP_S, "the typed name %r" % name)
    key(session, "key", "Enter")
    t0 = session.now()
    found, _ = session.await_panes(
        {"game": ("block", session.game_ident), "file": ("file", session.main_path)}, NEW_S,
        # The window's `panes` list leaves out the editor's file pane (session 2: shown [shell, game] with
        # main.luau focused), so a focused file counts as shown.
        lambda d, f: "game" in f and "file" in f and in_slot(d, f["game"], launcher) and (
            f["file"] in (shown(d) or []) or (d.get("focused") or {}).get("id") == f["file"]),
        "the new game over the launcher with main.luau beside it")
    game, code = found["game"], found["file"]
    build = os.path.join(session.games_dir, name, ".plunge", "build")
    if not session.silent(build):
        session.abort("the new game's package ships a helper not capped at gain 0")
    if not session.observe_game():
        session.abort("%s is not linked to its own build in this run's games folder" % session.game_id)
    lw = session.pane_gate([shell, game, code], [launcher])
    r["new"] = {"game": game, "file": code, "seconds": round(session.now() - t0, 2),
                "launcher": session.where(launcher, lw)}
    session.log("measure-new-open", **r["new"])
    return game, code


def step_placement(session, r, game, code):
    """(e) Close the game by id: the launcher must be back in its slot with main.luau still shown beside it, and
    report that the file block was moved to the game's right (`data-placement='beside'`, as the headless
    scenarios read it after the game closes)."""
    launcher, shell = session.block, session.shell
    session.close_own(game)
    # Not `code` in shown: the window's `panes` list leaves the editor's file pane out (see step_new); the
    # pane gate and the launcher's own `data-placement` report say where it is.
    d = session.wait_focus(launcher, BACK_S, shown=[launcher], hidden=[game])
    session.pane_gate([shell, launcher, code])
    wait_count(session, LC + "[data-placement='beside']", STEP_S,
               "the launcher's report that main.luau was placed beside the game")
    r["placement"] = {"beside": True, "shown": shown(d)}
    session.log("measure-placement", **r["placement"])


def step_edit(session, r, game, code):
    """(d) Move, edit main.luau on disk, and the reloaded game keeps the moved state and shows the edit."""
    launcher, shell, name = session.block, session.shell, session.game_name
    d = session.state()
    if (d.get("focused") or {}).get("id") == game:
        session.wait_focus(game, STEP_S)
    else:
        session.focus_pane(game)
    wait_count(session, ".pl-root[data-loaded='1']", READY_S, "the new game's data-loaded")
    greeting = "Hi from %s!" % name
    before, _ = wait_pills(session, lambda texts: any(greeting in t for t in texts), STEP_S, "the starter's greeting")
    main = session.main_path
    state_path = os.path.join(session.games_dir, name, ".plunge", "state.json")
    with open(main) as f:
        src = f.read()
    m = HUD_RE.search(src)
    if m is None or not SPAWN_RE.search(src):
        session.abort("main.luau is not the blank starter this measure expects (HUD line or spawn)")
    st0 = read_state(state_path)
    if not st0 or st0.get("status") != "ok" or not isinstance(st0.get("builtAt"), (int, float)):
        session.abort("the game's state.json is not a finished build: %r" % (st0,))
    for _ in range(HOLDS):
        hold(session, "ArrowRight", HOLD_S)
    session.input_gate()  # the edit lands in our file block: the user must still be away
    new_line = ('%shud:text("hello", string.format("LIVE-%s x=%%d y=%%d", math.floor(self.alien.x), '
                'math.floor(self.alien.y)), { at = "top" })' % (m.group(1), name))
    tmp = main + ".live-tmp"
    with open(tmp, "w") as f:
        f.write(src[:m.start()] + new_line + src[m.end():])
    os.replace(tmp, main)
    session.log("measure-edit", file=main, line=new_line.strip())
    t0 = session.now()
    deadline = t0 + BUILD_S
    while True:
        st = read_state(state_path) or {}
        if st.get("status") == "error":
            session.abort("the watcher's rebuild failed: %r" % (st.get("error"),))
        if st.get("status") == "ok" and isinstance(st.get("builtAt"), (int, float)) and st["builtAt"] > st0["builtAt"]:
            break
        if session.now() >= deadline:
            session.abort("no rebuild within %g s of the edit (state.json %r)" % (BUILD_S, st))
        session.pause(POLL_S)
    built_s = round(session.now() - t0, 2)
    after, (x, y) = wait_pills(session, readout(name), RELOAD_S, "the edited HUD text after the reload")
    reload_s = round(session.now() - t0, 2)
    session.pane_gate([shell, game, code], [launcher])  # the same game pane, where it was, still the game
    session.log("measure-reloaded", x=x, y=y, built_s=built_s, reload_s=reload_s)
    if abs(y - SPAWN[1]) > 1:
        session.abort("the reloaded alien is at y=%d, not on the spawn row %d" % (y, SPAWN[1]))
    if x < SPAWN[0] + MOVED_MIN:
        session.abort("the reloaded game's alien is at x=%d (spawn %d): its state did not survive" % (x, SPAWN[0]))
    hold(session, "ArrowRight", HOLD_S / 2)
    _, (x2, _y2) = wait_pills(session, lambda texts: (lambda p: p if p and p[0] > x else None)(readout(name)(texts)),
                              STEP_S, "the readout moving after one more hold")
    r["edit"] = {"hud_before": before[:4], "hud_after": after[:4], "x": x, "y": y, "x_after_hold": x2,
                 "spawn": list(SPAWN), "built_s": built_s, "reload_s": reload_s, "pane": game,
                 "builtAt": [st0["builtAt"], st["builtAt"]]}


def measure(session):
    if getattr(session.args, "game", None) != "launcher":
        session.abort("the launcher measure runs on the launcher only (got %r)" % getattr(session.args, "game", None))
    r = {"name": session.game_name, "game": session.game_ident, "demo": session.demo_ident, "main": session.main_path}
    # (a) reads only
    wait_count(session, LC + "[data-loaded='1']", READY_S, "the launcher's data-loaded")
    wait_count(session, LC + "[data-listed-fresh='1']", LISTED_S, "the launcher's fresh game list from this run's CLI")
    wait_count(session, LC + "[data-v='home:dungeon']", STEP_S, "the launcher's focus on Plunge Dungeon")
    session.log("measure-ready")
    step_demo(session, r)
    game, code = step_new(session, r)
    step_edit(session, r, game, code)
    step_placement(session, r, game, code)
    r["pass"] = {"demo_over_and_back": r["demo"].get("back") is True,
                 "new_game_over_with_code_beside": r["placement"]["beside"],
                 "edit_reloaded_keeping_state": True}
    return r
