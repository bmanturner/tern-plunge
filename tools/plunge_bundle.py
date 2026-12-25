"""Bundle relative-require Luau modules into a few Tern UI modules.

Tern's UI bundle `require` goes by file stem and allows at most 32 modules, so the build collects
every module reachable from the entries through relative `require("./...")` calls (and the engine
aliases `@plunge`, `@plunge-test`), wraps each source module in a function keyed by its canonical path
(project-relative, or `game/...` for a game folder outside the project; see Layout), packs the functions
into generated modules (`plunge_b1.luau`, ...) and writes a small `ui.luau` loader that runs each module
body once, on its first require, exactly as the `luau` CLI does.

With `staged`, the loader does almost nothing when Tern loads it (the UI init budget is 50 ms): it
returns a pane program whose `mount` shows a loading element and then, from a 16 ms `ui.every` timer,
compiles one bundle module per callback, runs the entry in the next one and mounts the entry's program
in the one after (docs/engine/building.md, "Staged loading").
"""

import os
import re

from plunge_luau import BuildError, LuauSyntaxError, lex, lua_string, render, scan_requires

CHUNK_PREFIX = "plunge_b"
DEFAULT_CHUNK_BYTES = 64 * 1024
STAGED_MARK = "plunge:staged"
LOADING_KEY = "plunge-loading"
MAX_CHUNKS = 30


class Module:
    __slots__ = ("key", "path", "source", "toks", "requires", "deps", "body")

    def __init__(self, key, path, source):
        self.key = key          # canonical path: repo-relative (game/... outside it), no extension, no /init
        self.path = path        # absolute file path
        self.source = source
        self.toks = None
        self.requires = []      # Require records
        self.deps = []          # (Require, target key)
        self.body = ""          # rendered source with rewritten requires


class Bundle:
    def __init__(self, files, modules, chunks, startup_keys, startup_bytes, total_bytes, staged=False):
        self.files = files                  # {file name: text}: ui.luau and every chunk module
        self.modules = modules              # {key: Module} in bundle order
        self.chunks = chunks                # [(stem, [keys], bytes)]
        self.startup_keys = startup_keys    # keys that run when the entry loads
        self.startup_bytes = startup_bytes  # bytes of ui.luau plus every chunk those keys live in
        self.total_bytes = total_bytes      # bytes of ui.luau plus every chunk
        self.staged = staged                # the loader stages loading over timer callbacks
        self.loader_bytes = _size(files.get("ui.luau", ""))
        self.largest = max(chunks, key=lambda c: c[2]) if chunks else None  # (stem, keys, bytes)


def _inside(path, folder):
    return os.path.commonpath([folder, path]) == folder


def _rel(path, root):
    try:
        return os.path.relpath(path, root).replace(os.sep, "/")
    except ValueError:
        return path


# `require("@name")`: the engine aliases, as the `.luaurc` that plunge writes into a user's game folder.
ALIASES = {"plunge": "engine/src/plunge.luau", "plunge-test": "engine/tests/testkit.luau"}
GAME_PREFIX = "game"


class Layout:
    """Where modules live: the project root and, for a game outside it, the game folder. Modules under the
    project root are keyed by their project-relative path (`engine/src/plunge`); modules of a game outside
    it by `game/` and their path in the game folder (`game/main`)."""

    def __init__(self, root, game_dir=None):
        self.root = os.path.abspath(root)
        game = os.path.abspath(game_dir) if game_dir else None
        self.game = game if game and not _inside(game, self.root) else None

    def in_game(self, path):
        return self.game is not None and _inside(os.path.abspath(path), self.game)

    def show(self, path):
        """`path` for messages: relative to the game folder (outside the project) or to the project."""
        path = os.path.abspath(path)
        if self.in_game(path):
            return _rel(path, self.game)
        if _inside(path, self.root):
            return _rel(path, self.root)
        return path


def _layout(root):
    return root if isinstance(root, Layout) else Layout(root)


def located(message, path=None, line=None, shown=None):
    """A BuildError about `path` (absolute; `shown` is how messages name it) at `line`. Its `.file`,
    `.line` and `.message` (without the location) let callers point at the place."""
    where = shown if shown is not None else path
    if where is not None and line:
        text = "%s:%d: %s" % (where, line, message)
    elif where is not None:
        text = "%s: %s" % (where, message)
    else:
        text = message
    e = BuildError(text)
    e.file, e.line, e.message = path, line or None, message
    return e


def module_key(path, root):
    layout = _layout(root)
    path = os.path.abspath(path)
    rel = GAME_PREFIX + "/" + _rel(path, layout.game) if layout.in_game(path) else _rel(path, layout.root)
    if rel.endswith(".luau"):
        rel = rel[:-5]
    if rel.endswith("/init"):
        rel = rel[:-5]
    return rel


def resolve(spec, from_path, root, line=0):
    """The file a `require(spec)` in `from_path` loads, as the `luau` CLI resolves it.

    `./x` and `../x` are relative to the requiring module's own path: for `a/b.luau` that is `a/`,
    and for `a/b/init.luau` (module `a/b`) it is also `a/`. `@self/x` inside `a/b/init.luau` is `a/b/x`.
    `@plunge` and `@plunge-test` are the engine aliases (ALIASES). A path names `x.luau` or `x/init.luau`;
    both existing is an error. A module of a game outside the project may reach only its own folder and
    the aliases; other modules may reach the project (and the game folder, for the UI adapter).
    """
    layout = _layout(root)
    shown = layout.show(from_path)

    def fail(message):
        return located('require("%s")%s' % (spec, message), os.path.abspath(from_path), line, shown)

    if spec.startswith("@") and spec[1:] in ALIASES:
        target = os.path.join(layout.root, ALIASES[spec[1:]])
        if not os.path.isfile(target):
            raise fail(": the engine module %s is missing" % _rel(target, layout.root))
        return os.path.abspath(target)
    is_init = os.path.basename(from_path) == "init.luau"
    module_dir = os.path.dirname(from_path)
    if spec.startswith("@self/"):
        if not is_init:
            raise fail(': @self works only in init.luau; use "./"')
        base, rest = module_dir, spec[len("@self/"):]
    elif spec.startswith("./") or spec.startswith("../"):
        base, rest = (os.path.dirname(module_dir) if is_init else module_dir), spec
    elif spec.startswith("@"):
        raise fail(" names an unknown alias; the engine is %s" % " or ".join('"@%s"' % a for a in ALIASES))
    else:
        raise fail(' is not a relative path; write "./%s" or "../..." '
                   "(Tern's stem lookup is never used from source)" % spec)
    target = os.path.abspath(os.path.normpath(os.path.join(base, rest)))
    if layout.in_game(from_path):
        if not _inside(target, layout.game):
            raise fail(' leaves the game folder (the engine is "@plunge")')
    elif not _inside(target, layout.root) and not layout.in_game(target):
        raise fail(" leaves the project folder")
    found = [p for p in (target + ".luau", os.path.join(target, "init.luau")) if os.path.isfile(p)]
    if not found:
        raise fail(": no module at %s.luau or %s/init.luau" % (layout.show(target), layout.show(target)))
    if len(found) > 1:
        raise fail(" is ambiguous: both %s and %s exist" % (layout.show(found[0]), layout.show(found[1])))
    return os.path.abspath(found[0])


def _read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def collect(entries, root, overrides=None, strip=True):
    """Load every module reachable from `entries` (file paths). Returns {key: Module} in DFS
    post-order (dependencies first). `overrides` maps absolute file paths to replacement source.
    `root` is the project folder or a Layout."""
    layout = _layout(root)
    overrides = {os.path.abspath(k): v for k, v in (overrides or {}).items()}
    modules = {}
    order = []
    by_path = {}

    def load(path):
        path = os.path.abspath(path)
        if path in by_path:
            return by_path[path]
        key = module_key(path, layout)
        source = overrides[path] if path in overrides else _read(path)
        m = Module(key, path, source)
        by_path[path] = m
        modules[key] = m
        shown = layout.show(path)
        try:
            m.toks = lex(source, shown)
            m.requires = scan_requires(m.toks, shown)
        except LuauSyntaxError as e:
            raise _syntax_error(e, path, shown)
        for r in m.requires:
            target = load(resolve(r.spec, path, layout, r.line))
            m.deps.append((r, target.key))
        replace = {r.index: lua_string(target_key) for r, target_key in m.deps}
        m.body = render(source, m.toks, replace, strip=strip)
        order.append(m)
        return m

    for e in entries:
        if not os.path.isfile(e):
            raise BuildError("missing entry module %s" % layout.show(e))
        load(e)
    _check_cycles(modules)
    return {m.key: m for m in order}


def _syntax_error(e, path, shown):
    """The lexer's "<shown>:<line>: message" as a located BuildError."""
    text = str(e)
    m = re.match(r"^%s:(\d+): (.*)$" % re.escape(shown), text, re.S)
    if not m:
        return located(text, path, None, shown)
    return located(m.group(2), path, int(m.group(1)), shown)


def _check_cycles(modules):
    """A cycle of requires that all run at load time can never finish loading: report it."""
    state = {}
    stack = []

    def visit(key):
        state[key] = 1
        stack.append(key)
        m = modules[key]
        for r, target in m.deps:
            if not r.eager:
                continue
            s = state.get(target)
            if s == 1:
                cycle = stack[stack.index(target):] + [target]
                raise BuildError("require cycle at load time: %s (move one require into a function "
                                 "so it runs later)" % " -> ".join(cycle))
            if s is None:
                visit(target)
        stack.pop()
        state[key] = 2

    for key in modules:
        if key not in state:
            visit(key)


def startup_set(modules, entry_keys):
    """Keys of the modules that run while the entries load (eager requires, transitively)."""
    seen = set()
    todo = list(entry_keys)
    while todo:
        key = todo.pop()
        if key in seen:
            continue
        seen.add(key)
        for r, target in modules[key].deps:
            if r.eager:
                todo.append(target)
    return seen


def _wrap(m):
    return "[%s] = function(require, ...)\n%s\nend,\n" % (lua_string(m.key), m.body.rstrip("\n"))


def _chunk_text(stem, items):
    keys = [m.key for m in items]
    head = "--!nonstrict\n-- Generated by tools/build.py (%s: %d modules). Do not edit.\nreturn {\n" % (
        stem, len(keys))
    return head + "".join(_wrap(m) for m in items) + "}\n"


def _loader_text(entry_key, where, stems, staged=False):
    lines = [
        "--!nonstrict",
        "-- Generated by tools/build.py: the UI entry. Module bodies live in %s; each runs once, on"
        % ", ".join(s + ".luau" for s in stems),
        "-- its first require, and its result is cached (the `luau` CLI's semantics)."
        + (" %s: see tools/plunge_bundle.py." % STAGED_MARK if staged else ""),
        "local CHUNK = {",
    ]
    for key, idx in where:
        lines.append("\t[%s] = %d," % (lua_string(key), idx))
    lines.append("}")
    lines.append("local STEM = { %s }" % ", ".join(lua_string(s) for s in stems))
    lines += [
        "local defs, done, value, busy, fetched = {}, {}, {}, {}, {}",
        "local function fetch(i)",
        "\tif not fetched[i] then",
        "\t\tfetched[i] = true",
        "\t\tfor k, f in require(STEM[i]) do",
        "\t\t\tdefs[k] = f",
        "\t\tend",
        "\tend",
        "end",
        "local function load(key)",
        "\tif done[key] then",
        "\t\treturn value[key]",
        "\tend",
        "\tif busy[key] then",
        '\t\terror("plunge bundle: require cycle through " .. key, 2)',
        "\tend",
        "\tlocal def = defs[key]",
        "\tif def == nil then",
        "\t\tlocal i = CHUNK[key]",
        "\t\tif i == nil then",
        '\t\t\terror("plunge bundle: no module " .. tostring(key), 2)',
        "\t\tend",
        "\t\tfetch(i)",
        "\t\tdef = defs[key]",
        "\tend",
        "\tbusy[key] = true",
        "\tlocal v = def(load)",
        "\tbusy[key] = nil",
        "\tdone[key] = true",
        "\tvalue[key] = v",
        "\treturn v",
        "end",
    ]
    if not staged:
        lines.append("return load(%s)" % lua_string(entry_key))
        return "\n".join(lines) + "\n"
    loading = lua_string(LOADING_KEY)
    lines += [
        "-- Staged: one bundle module per timer callback, then the entry, then its mount.",
        "local P = {}",
        "local program, model, timer, stage = nil, nil, nil, 0",
        "local function advance(ui)",
        "\tstage += 1",
        "\tif stage <= #STEM then",
        "\t\tfetch(stage)",
        '\t\tui.attr(%s, "data-loading", stage .. "/" .. #STEM)' % loading,
        "\telseif stage == #STEM + 1 then",
        "\t\tlocal p = load(%s)" % lua_string(entry_key),
        "\t\tfor k, v in p do",
        "\t\t\tif P[k] == nil then",
        "\t\t\t\tP[k] = v",
        "\t\t\tend",
        "\t\tend",
        "\t\tprogram = p",
        "\telse",
        "\t\tui.cancel(timer)",
        "\t\tui.remove(%s)" % loading,
        "\t\tif program.mount then",
        "\t\t\tprogram.mount(ui, model)",
        "\t\tend",
        "\t\tstage = -1",
        "\tend",
        "end",
        "function P.mount(ui, m)",
        "\tmodel = m",
        '\tui.el(%s, "", "div")' % loading,
        '\tui.classes(%s, "pl-loading")' % loading,
        '\tui.attr(%s, "data-loading", "0/" .. #STEM)' % loading,
        '\tui.text(%s, "Loading…")' % loading,
        "\ttimer = ui.every(16, function(u)",
        "\t\tif stage >= 0 then",
        "\t\t\tadvance(u)",
        "\t\tend",
        "\tend)",
        "end",
        "function P.update(ui, m)",
        "\tmodel = m",
        "\tif stage < 0 and program.update then",
        "\t\tprogram.update(ui, m)",
        "\tend",
        "end",
        "function P.event(ui, ev)",
        "\tif stage < 0 and program.event then",
        "\t\tprogram.event(ui, ev)",
        "\tend",
        "end",
        "function P.unmount(ui)",
        "\tif stage < 0 and program.unmount then",
        "\t\tprogram.unmount(ui)",
        "\tend",
        "end",
        "return P",
    ]
    return "\n".join(lines) + "\n"


def _size(text):
    return len(text.encode("utf-8"))


def bundle(entry, root, overrides=None, strip=True, chunk_bytes=DEFAULT_CHUNK_BYTES, max_chunks=MAX_CHUNKS,
           staged=False):
    """Bundle everything `entry` (a file path) requires into ui.luau plus plunge_b<N>.luau modules.
    `root` is the project folder or a Layout (for a game outside it). With `staged`, the entry must return
    a pane program (see the module docstring)."""
    layout = _layout(root)
    modules = collect([entry], layout, overrides, strip)
    entry_key = module_key(os.path.abspath(entry), layout)
    startup = startup_set(modules, [entry_key])
    ordered = [m for m in modules.values() if m.key in startup] + \
              [m for m in modules.values() if m.key not in startup]

    groups = []
    current, current_bytes = [], 0
    for m in ordered:
        size = _size(_wrap(m))
        if current and current_bytes + size > chunk_bytes:
            groups.append(current)
            current, current_bytes = [], 0
        current.append(m)
        current_bytes += size
    if current:
        groups.append(current)
    if len(groups) > max_chunks:
        raise BuildError("the bundle needs %d modules of %d bytes each, more than %d"
                         % (len(groups), chunk_bytes, max_chunks))

    files = {}
    chunks = []
    where = []
    stems = []
    for i, items in enumerate(groups, 1):
        stem = "%s%d" % (CHUNK_PREFIX, i)
        text = _chunk_text(stem, items)
        files[stem + ".luau"] = text
        stems.append(stem)
        chunks.append((stem, [m.key for m in items], _size(text)))
        where += [(m.key, i) for m in items]
    loader = _loader_text(entry_key, where, stems, staged)
    files["ui.luau"] = loader

    loader_bytes = _size(loader)
    total = loader_bytes + sum(c[2] for c in chunks)
    startup_bytes = loader_bytes + sum(c[2] for c in chunks if any(k in startup for k in c[1]))
    return Bundle(files, {m.key: m for m in ordered}, chunks, startup, startup_bytes, total, staged)
