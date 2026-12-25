#!/usr/bin/env python3
"""Play a Plunge game headless from commands (agent playtesting). Wraps tools/play.luau.

    python3 tools/play.py <game> "<command>; <command>; ..." [more command strings] [--no-gen]

<game> is a folder name under games/ (`hello`), a game folder (`games/hello`, or any folder holding a
game.json, such as a user's game whose modules `require("@plunge")` through its .luaurc) or a module path
(`games/hello/main.luau`). The game's generated data modules are refreshed first
(`tools/build.py --gen <game>`). Each output line is one JSON object; see docs/engine/agents.md.

Files: `replay <file.json>` reads a recording; `recording <file.json>` writes the recording so far.
Examples:
    python3 tools/play.py hello "press right; steps 30; snapshot @box.x"
    python3 tools/play.py hello "record; press right; steps 60; recording out/play/run.json"
    python3 tools/play.py hello "replay out/play/run.json; verify"
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLAY = os.path.join("tools", "play.luau")
LOADERS = os.path.join(ROOT, "out", "play")


def split_commands(text):
    """Splits on `;` outside JSON brackets and quotes."""
    out, cur, depth, quote, escape = [], [], 0, False, False
    for ch in text:
        if quote:
            cur.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                quote = False
            continue
        if ch == '"':
            quote = True
        elif ch in "{[":
            depth += 1
        elif ch in "}]":
            depth = max(0, depth - 1)
        elif ch == ";" and depth == 0:
            out.append("".join(cur).strip())
            cur = []
            continue
        cur.append(ch)
    out.append("".join(cur).strip())
    return [c for c in out if c]


def resolve_game(arg):
    """(absolute path of the game's module, what `tools/build.py --gen` takes or None): the game's name
    under games/, or the folder of a game outside the repository that holds a game.json."""
    candidates = [arg, os.path.join(ROOT, arg), os.path.join(ROOT, "games", arg)]
    for path in candidates:
        path = os.path.abspath(path)
        if os.path.isdir(path):
            entry = "main.luau"
            config = os.path.join(path, "game.json")
            if os.path.isfile(config):
                with open(config, "r", encoding="utf-8") as f:
                    entry = json.load(f).get("entry", entry)
            path = os.path.join(path, entry)
        elif not path.endswith(".luau") and os.path.isfile(path + ".luau"):
            path += ".luau"
        if os.path.isfile(path):
            rel = os.path.relpath(path, ROOT)
            if rel.startswith(".."):
                folder = os.path.dirname(path)
                return path, folder if os.path.isfile(os.path.join(folder, "game.json")) else None
            parts = rel.replace(os.sep, "/").split("/")
            name = parts[1] if len(parts) > 2 and parts[0] == "games" else None
            if name and not os.path.isfile(os.path.join(ROOT, "games", name, "game.json")):
                name = None
            return path, name
    sys.exit("play: no game at %s (a folder under games/, a game folder or a .luau module)" % arg)


def make_loader(path):
    """A module inside the repository that returns the game module at `path` outside it. Luau's relative
    requires cannot climb to the filesystem root, so play.luau requires out/play/game-…/main, whose
    .luaurc aliases `@game` to the game's folder (the game's own .luaurc gives it `@plunge`, which is
    the same engine module play.luau requires). Returns the loader folder."""
    os.makedirs(LOADERS, exist_ok=True)
    folder = tempfile.mkdtemp(prefix="game-", dir=LOADERS)
    with open(os.path.join(folder, ".luaurc"), "w", encoding="utf-8") as f:
        json.dump({"aliases": {"game": os.path.dirname(path)}}, f)
    with open(os.path.join(folder, "main.luau"), "w", encoding="utf-8") as f:
        f.write("return require(%s)\n" % json.dumps("@game/" + os.path.basename(path)[:-len(".luau")]))
    return folder


def prepare(commands):
    """Reads replay files; returns (commands for play.luau, {index: absolute file} for recordings)."""
    out, writes = [], {}
    for cmd in commands:
        word, _, rest = cmd.partition(" ")
        rest = rest.strip()
        if word == "replay" and rest and not rest.startswith("{"):
            with open(rest, "r", encoding="utf-8") as f:
                data = json.load(f)
            cmd = "replay " + json.dumps(data, separators=(",", ":"), ensure_ascii=False)
        elif word == "recording" and rest:
            writes[len(out)] = os.path.abspath(rest)
        out.append(cmd)
    return out, writes


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/play.py", description="Play a Plunge game headless from commands.")
    ap.add_argument("game", help="games/<name>, <name>, or a module path")
    ap.add_argument("commands", nargs="*", help='command strings, each split on ";"')
    ap.add_argument("--no-gen", action="store_true", help="skip regenerating the game's data modules")
    args = ap.parse_args(argv)

    path, target = resolve_game(args.game)
    if target and not args.no_gen:
        gen = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build.py"), "--gen", target, "--quiet"],
                             cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if gen.returncode != 0:
            sys.stderr.write(gen.stdout.decode("utf-8", "replace"))
            return gen.returncode

    commands = []
    for text in args.commands:
        commands += split_commands(text)
    commands, writes = prepare(commands)

    loader = None
    shown = None  # the start line's "game" for a game outside the repository (else play.luau's)
    if os.path.relpath(path, ROOT).startswith(".."):
        shown = path[:-len(".luau")]
        loader = make_loader(path)
        path = os.path.join(loader, "main.luau")
    try:
        return run(os.path.relpath(path, ROOT).replace(os.sep, "/")[:-len(".luau")], commands, writes, shown)
    finally:
        if loader:
            shutil.rmtree(loader, ignore_errors=True)


def run(module, commands, writes, shown):
    proc = subprocess.Popen(["luau", PLAY, "-a", module] + commands, cwd=ROOT, stdout=subprocess.PIPE)
    index = -1  # command index of the current line; the first line is the start line
    for raw in proc.stdout:
        line = raw.decode("utf-8", "replace").rstrip("\n")
        if index == -1 and shown is not None:
            try:
                obj = json.loads(line)
            except ValueError:
                obj = None
            if isinstance(obj, dict) and obj.get("cmd") == "start":
                obj["game"] = shown
                line = json.dumps(obj, separators=(",", ":"), sort_keys=True, ensure_ascii=False)
        if index in writes:
            try:
                obj = json.loads(line)
            except ValueError:
                obj = None
            if isinstance(obj, dict) and obj.get("cmd") == "recording" and "value" in obj:
                path = writes[index]
                os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
                with open(path, "w", encoding="utf-8") as f:
                    json.dump(obj["value"], f, separators=(",", ":"), ensure_ascii=False)
                    f.write("\n")
                value = obj.pop("value")
                obj["written"] = os.path.relpath(path)
                obj["steps"] = value.get("steps") if isinstance(value, dict) else None
                line = json.dumps(obj, separators=(",", ":"), sort_keys=True, ensure_ascii=False)
        print(line, flush=True)
        index += 1
    return proc.wait()


if __name__ == "__main__":
    sys.exit(main())
