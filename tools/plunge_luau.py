"""Luau source helpers for the Plunge build: a lexer, require scanning, rendering, JSON -> Luau.

Python 3.9 standard library only. The lexer understands enough Luau to find `require` calls outside
strings and comments, tell whether each one runs when its module loads (top level) or later (inside
a function), strip comments without touching strings, and rewrite string literals in place.
"""

import json
import math
import re

KEYWORDS = frozenset(
    "and break do else elseif end false for function if in local nil not or repeat return then "
    "true until while".split()
)

_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_NUMBER = re.compile(
    r"0[xX][0-9A-Fa-f_]*|0[bB][01_]*|"
    r"(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9][0-9_]*)(?:[eE][+-]?[0-9_]+)?"
)
_LONG_OPEN = re.compile(r"\[(=*)\[")
_OPS = ("...", "..=", "//=", "==", "~=", "<=", ">=", "->", "::", "..", "//",
        "+=", "-=", "*=", "/=", "%=", "^=")
_IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


class BuildError(Exception):
    """A problem the user must fix; the message is printed as-is. `file` (relative to the game folder when
    inside it) and `line` say where, when known; build entry points fill them in on the way out."""

    file = None
    line = None
    message = None


class LuauSyntaxError(BuildError):
    pass


class Tok:
    __slots__ = ("kind", "text", "start", "end", "line")

    def __init__(self, kind, text, start, end, line):
        self.kind = kind  # name, number, string, op, comment
        self.text = text
        self.start = start
        self.end = end
        self.line = line

    def __repr__(self):
        return "Tok(%s, %r, line %d)" % (self.kind, self.text, self.line)


class Require:
    """One literal `require("spec")` call."""

    __slots__ = ("spec", "index", "line", "eager")
    # index: of the string token in the full token list (comments included)

    def __init__(self, spec, index, line, eager):
        self.spec = spec      # the path string as written
        self.index = index    # index of the string token in the full token list
        self.line = line
        self.eager = eager    # True when it runs as the module loads (not inside a function)


def _err(path, line, msg):
    return LuauSyntaxError("%s:%d: %s" % (path, line, msg))


def _scan_quoted(src, i, path, line):
    quote = src[i]
    j, n = i + 1, len(src)
    while j < n:
        ch = src[j]
        if ch == "\\":
            j += 2
            continue
        if ch == quote:
            return j + 1
        if ch == "\n":
            break
        j += 1
    raise _err(path, line, "unfinished string")


def _scan_long(src, i, path, line):
    """`i` points at the `[` of a long bracket; returns the index after its closing bracket."""
    m = _LONG_OPEN.match(src, i)
    close = "]" + m.group(1) + "]"
    j = src.find(close, m.end())
    if j < 0:
        raise _err(path, line, "unfinished long string or comment")
    return j + len(close)


def _scan_interp(src, i, path, line):
    """`i` points at a backtick; returns the index after the closing backtick."""
    j, n = i + 1, len(src)
    while j < n:
        ch = src[j]
        if ch == "\\":
            j += 2
            continue
        if ch == "`":
            return j + 1
        if ch == "{":
            _, j = _lex(src, j + 1, path, line, until_brace=True)
            continue
        if ch == "\n":
            break
        j += 1
    raise _err(path, line, "unfinished interpolated string")


def _lex(src, i, path, line, until_brace=False):
    toks = []
    n = len(src)
    depth = 0
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
            continue
        if c in " \t\r\f\v":
            i += 1
            continue
        start = i
        if c == "-" and src.startswith("--", i):
            if _LONG_OPEN.match(src, i + 2):
                i = _scan_long(src, i + 2, path, line)
            else:
                j = src.find("\n", i)
                i = n if j < 0 else j
            kind = "comment"
        elif c == "_" or ("a" <= c <= "z") or ("A" <= c <= "Z"):
            i = _NAME.match(src, i).end()
            kind = "name"
        elif c == '"' or c == "'":
            i = _scan_quoted(src, i, path, line)
            kind = "string"
        elif c == "`":
            i = _scan_interp(src, i, path, line)
            kind = "string"
        elif c == "[" and _LONG_OPEN.match(src, i):
            i = _scan_long(src, i, path, line)
            kind = "string"
        elif ("0" <= c <= "9") or (c == "." and i + 1 < n and "0" <= src[i + 1] <= "9"):
            i = _NUMBER.match(src, i).end()
            kind = "number"
        else:
            for op in _OPS:
                if src.startswith(op, i):
                    i += len(op)
                    break
            else:
                i += 1
            kind = "op"
            if until_brace:
                if c == "{":
                    depth += 1
                elif c == "}":
                    if depth == 0:
                        return toks, i
                    depth -= 1
        text = src[start:i]
        toks.append(Tok(kind, text, start, i, line))
        line += text.count("\n")
    if until_brace:
        raise _err(path, line, "unfinished interpolation in a string")
    return toks, i


def lex(src, path="<source>"):
    """All tokens of `src`, comments included (whitespace is the gap between tokens)."""
    toks, _ = _lex(src, 0, path, 1)
    return toks


# Tokens after which `if` starts an if-expression rather than an if-statement.
_EXPR_OPS = frozenset(["=", "(", ",", "{", "[", "+", "-", "*", "/", "//", "%", "^", "..", "==", "~=",
                       "<", ">", "<=", ">=", "+=", "-=", "*=", "/=", "//=", "%=", "^=", "..=", "#"])
_EXPR_WORDS = frozenset(["return", "and", "or", "not", "in", "until", "while", "if", "elseif"])


def function_depths(toks):
    """For each token (comments skipped, None for them) the number of enclosing function bodies.

    Tracks `function`/`do`/`if`/`repeat` blocks against `end`/`until`, telling if-expressions
    (which have no `end`) from if-statements by the token before them. Malformed input never raises;
    it only makes the answer less precise.
    """
    depths = [None] * len(toks)
    blocks = []      # "function", "do", "if", "repeat"
    ifs = []         # "stmt" or "expr", innermost last
    fdepth = 0
    prev = None      # previous significant token text (names, keywords and ops alike)
    prev_kind = None
    after_branch_expr = False  # the previous token was `then`/`else` of an if-expression
    for k, t in enumerate(toks):
        if t.kind == "comment":
            continue
        depths[k] = fdepth
        branch_expr = False
        if t.kind == "name":
            w = t.text
            if prev in (".", ":") and prev_kind == "op":
                pass  # a field or method name, never a keyword in valid code
            elif w == "function":
                blocks.append("function")
                fdepth += 1
            elif w == "do" or w == "repeat":
                blocks.append(w)
            elif w == "if":
                if prev is None:
                    expr = False
                elif prev in ("then", "else") and prev_kind == "name":
                    expr = after_branch_expr
                elif prev_kind == "op":
                    expr = prev in _EXPR_OPS
                elif prev_kind == "name":
                    expr = prev in _EXPR_WORDS
                else:
                    expr = False
                if expr:
                    ifs.append("expr")
                else:
                    ifs.append("stmt")
                    blocks.append("if")
            elif w == "then":
                branch_expr = bool(ifs) and ifs[-1] == "expr"
            elif w == "else":
                if ifs and ifs[-1] == "expr":
                    ifs.pop()
                    branch_expr = True
            elif w == "end" or w == "until":
                if blocks:
                    b = blocks.pop()
                    if b == "function":
                        fdepth -= 1
                    elif b == "if":
                        while ifs and ifs[-1] == "expr":
                            ifs.pop()
                        if ifs:
                            ifs.pop()
        after_branch_expr = branch_expr
        prev = t.text
        prev_kind = t.kind
    return depths


def string_value(tok, path):
    """The value of a plain quoted string token (no escapes, as require paths are written)."""
    text = tok.text
    if text[:1] not in ("'", '"'):
        raise _err(path, tok.line, "require path must be a plain quoted string, not %s" % text[:40])
    body = text[1:-1]
    if "\\" in body:
        raise _err(path, tok.line, "require path %s must not contain escapes" % text)
    return body


def scan_requires(toks, path="<source>"):
    """Every `require(...)` in `toks`; raises on a require that is not a literal call."""
    sig = [k for k, t in enumerate(toks) if t.kind != "comment"]
    depths = function_depths(toks)
    found = []
    for pos, k in enumerate(sig):
        t = toks[k]
        if t.kind != "name" or t.text != "require":
            continue
        before = toks[sig[pos - 1]] if pos > 0 else None
        if before is not None and before.kind == "op" and before.text in (".", ":"):
            continue  # a field named require
        idx = sig[pos + 1:pos + 4]
        nxt = [toks[j] for j in idx]
        if nxt and nxt[0].kind == "op" and nxt[0].text == "=" and before is not None \
                and before.kind == "op" and before.text in ("{", ",", ";"):
            continue  # a table field `require = ...`
        if len(nxt) >= 3 and nxt[0].text == "(" and nxt[1].kind == "string" and nxt[2].text == ")":
            si = idx[1]
        elif nxt and nxt[0].kind == "string":
            si = idx[0]
        else:
            raise _err(path, t.line, "require must be called with one string literal (a relative path)")
        s = toks[si]
        spec = string_value(s, path)
        found.append(Require(spec, si, s.line, depths[k] == 0))
    return found


# Globals the Tern UI bundle VM lacks (longshot/spikes/globals/FINDINGS.md) or the conventions forbid.
FORBIDDEN_GLOBALS = frozenset(
    "setmetatable getmetatable rawget rawset rawequal xpcall print unpack newproxy vector _G _VERSION "
    "getfenv setfenv loadstring collectgarbage os debug coroutine".split()
)


def forbidden_globals(toks, names=FORBIDDEN_GLOBALS):
    """[(line, name)] for every use of a name in `names` as a bare name: not a field or method after
    `.`/`:`, not a table constructor key (`{ print = 1 }`), never inside strings or comments. A local
    of that name is reported too, since it hides the global and reads as one."""
    sig = [t for t in toks if t.kind != "comment"]
    found = []
    for pos, t in enumerate(sig):
        if t.kind != "name" or t.text not in names:
            continue
        before = sig[pos - 1] if pos > 0 else None
        after = sig[pos + 1] if pos + 1 < len(sig) else None
        if before is not None and before.kind == "op" and before.text in (".", ":"):
            continue
        if after is not None and after.kind == "op" and after.text == "=" and before is not None \
                and before.kind == "op" and before.text in ("{", ",", ";"):
            continue
        found.append((t.line, t.text))
    return found


def render(src, toks, replace=None, strip=True):
    """Source text rebuilt from `toks`, with `replace` ({token index: new text}) applied.

    With `strip`, comments go, every run of whitespace with a newline becomes one newline and any
    other run one space; strings are never touched.
    """
    replace = replace or {}
    out = []
    prev_end = 0
    for k, t in enumerate(toks):
        if strip and t.kind == "comment":
            continue
        gap = src[prev_end:t.start]
        if strip:
            if out:
                if "\n" in gap:
                    out.append("\n")
                elif gap:
                    out.append(" ")
        else:
            out.append(gap)
        out.append(replace.get(k, t.text))
        prev_end = t.end
    if strip:
        out.append("\n")
    else:
        out.append(src[prev_end:])
    return "".join(out)


# --- JSON -> Luau -------------------------------------------------------------------------------

def lua_string(s):
    out = ['"']
    for ch in s:
        o = ord(ch)
        if ch == '"':
            out.append('\\"')
        elif ch == "\\":
            out.append("\\\\")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif o < 32 or o == 127:
            out.append("\\%03d" % o)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def _lua_key(k):
    if _IDENT.match(k) and k not in KEYWORDS and k != "continue":
        return k
    return "[" + lua_string(k) + "]"


def _scalar(v, where):
    if v is True:
        return "true"
    if v is False:
        return "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        if math.isnan(v) or math.isinf(v):
            raise BuildError("%s: NaN and infinity have no JSON form" % where)
        return repr(v)
    if isinstance(v, str):
        return lua_string(v)
    return None


def _to_luau(v, indent, where):
    s = _scalar(v, where)
    if s is not None:
        return s
    pad = "\t" * (indent + 1)
    if isinstance(v, list):
        if not v:
            return "{}"
        parts = []
        for i, item in enumerate(v):
            if item is None:
                raise BuildError("%s[%d]: null inside an array has no Luau form (it would end the array)"
                                 % (where, i))
            parts.append(_to_luau(item, indent + 1, "%s[%d]" % (where, i)))
        if all(not isinstance(item, (list, dict)) for item in v):
            return "{ " + ", ".join(parts) + " }"
        return "{\n" + "".join(pad + p + ",\n" for p in parts) + "\t" * indent + "}"
    if isinstance(v, dict):
        keys = sorted(k for k in v if v[k] is not None)
        if not keys:
            return "{}"
        parts = [_lua_key(k) + " = " + _to_luau(v[k], indent + 1, "%s.%s" % (where, k)) for k in keys]
        if all(not isinstance(v[k], (list, dict)) for k in keys) and sum(len(p) for p in parts) < 100:
            return "{ " + ", ".join(parts) + " }"
        return "{\n" + "".join(pad + p + ",\n" for p in parts) + "\t" * indent + "}"
    if v is None:
        return "nil"
    raise BuildError("%s: unsupported value %r" % (where, v))


def json_to_luau(value, where="$"):
    """A Luau expression for a parsed JSON value: keys sorted, null object fields left out."""
    return _to_luau(value, 0, where)


def _reject_constant(name):
    raise ValueError("%s is not valid JSON" % name)


def load_json(path):
    with open(path, "r", encoding="utf-8") as f:
        try:
            return json.load(f, parse_constant=_reject_constant)
        except ValueError as e:
            raise BuildError("%s: invalid JSON: %s" % (path, e))
