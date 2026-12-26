#!/usr/bin/env python3
"""Cut a Plunge release: the changelog's Unreleased section becomes version X.Y.Z.

    python3 tools/release.py X.Y.Z [--push]

Refuses unless the checkout is on `main` with no changes to tracked files, is not behind `origin/main`, X.Y.Z
is a version above the current one (`VERSION`), its tag does not exist yet, and `CHANGELOG.md`'s
`## [Unreleased]` section says something. Then it moves that section under `## [X.Y.Z] - <today>` (leaving an
empty Unreleased above it), writes `VERSION`, commits `Release vX.Y.Z` and makes the annotated tag `vX.Y.Z`
whose message is the section. Nothing leaves the machine unless `--push`: then it pushes `main` and the tag
(the tag is what `plunge update` follows) and, with `gh` on PATH, makes the GitHub release.
"""

import argparse
import datetime
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERSION_FILE = os.path.join(ROOT, "VERSION")
CHANGELOG = os.path.join(ROOT, "CHANGELOG.md")
SEMVER = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
UNRELEASED = "## [Unreleased]"
BRANCH = "main"
REMOTE = "origin"


class Refused(Exception):
    pass


def git(*args, check=True, input=None):
    p = subprocess.run(["git"] + list(args), cwd=ROOT, input=input, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, universal_newlines=True)
    if check and p.returncode != 0:
        raise Refused("git %s failed: %s" % (" ".join(args), (p.stderr or p.stdout).strip()))
    return p.returncode, p.stdout.strip()


def numbers(version):
    m = SEMVER.match(version or "")
    return tuple(int(n) for n in m.groups()) if m else None


def read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def split_changelog(text):
    """(before, notes, after): the text up to and including the Unreleased heading, that section's notes
    (stripped) and the rest from the next `## [` heading on."""
    lines = text.split("\n")
    try:
        at = lines.index(UNRELEASED)
    except ValueError:
        raise Refused("CHANGELOG.md has no %r heading." % UNRELEASED)
    end = next((i for i in range(at + 1, len(lines)) if lines[i].startswith("## [")), len(lines))
    return "\n".join(lines[:at + 1]), "\n".join(lines[at + 1:end]).strip("\n"), "\n".join(lines[end:])


def release_changelog(text, version, date):
    """The changelog with Unreleased's notes under `## [version] - date`, and those notes."""
    before, notes, after = split_changelog(text)
    if not notes.strip():
        raise Refused("CHANGELOG.md's Unreleased section is empty: say what changed first.")
    section = "## [%s] - %s\n\n%s\n" % (version, date, notes)
    return before + "\n\n" + section + ("\n" + after if after else ""), notes


def check(version):
    """Every reason not to release now, checked before anything is written. Returns the current version."""
    new = numbers(version)
    if new is None:
        raise Refused("%r isn't a version: X.Y.Z, like 0.2.0." % version)
    current = read(VERSION_FILE).strip()
    if numbers(current) is None or new <= numbers(current):
        raise Refused("%s isn't above the current version, %s." % (version, current))
    code, branch = git("symbolic-ref", "-q", "--short", "HEAD", check=False)
    if code != 0 or branch != BRANCH:
        raise Refused("Releases are cut from %s; this checkout is on %s." % (BRANCH, branch or "a detached HEAD"))
    if git("status", "--porcelain", "--untracked-files=no")[1]:
        raise Refused("Tracked files have changes: commit or stash them first.")
    release_changelog(read(CHANGELOG), version, "")
    if git("rev-parse", "-q", "--verify", "refs/tags/v" + version, check=False)[0] == 0:
        raise Refused("The tag v%s exists already." % version)
    git("fetch", "--quiet", REMOTE)
    code, behind = git("rev-list", "--count", "HEAD..%s/%s" % (REMOTE, BRANCH), check=False)
    if code != 0:
        raise Refused("There's no %s/%s to compare with." % (REMOTE, BRANCH))
    if int(behind):
        raise Refused("%s is %s commit(s) behind %s/%s: pull first." % (BRANCH, behind, REMOTE, BRANCH))
    return current


def release(version, push):
    current = check(version)
    date = datetime.date.today().isoformat()
    text, notes = release_changelog(read(CHANGELOG), version, date)
    write(CHANGELOG, text)
    write(VERSION_FILE, version + "\n")
    tag = "v" + version
    git("add", "CHANGELOG.md", "VERSION")
    git("commit", "-q", "-m", "Release " + tag)
    message = "Plunge %s - %s\n\n%s\n" % (version, date, notes)  # `#` lines kept: the notes' ### headings
    git("tag", "-a", tag, "-F", "-", "--cleanup=whitespace", input=message)
    commit = git("rev-parse", "--short", "HEAD")[1]
    print("Released %s (%s → %s): commit %s, tag %s." % (tag, current, version, commit, tag))
    title = "Plunge " + version
    push_cmd = ["git", "push", "--atomic", REMOTE, BRANCH, tag]
    gh_line = "gh release create %s --title '%s' --notes \"$(git tag -l --format='%%(contents:body)' %s)\"" % (
        tag, title, tag)
    if not push:
        print("Nothing is pushed yet. To publish it:")
        print("  " + " ".join(push_cmd))
        print("  " + gh_line)
        return
    git(*push_cmd[1:])
    print("Pushed %s and %s to %s." % (BRANCH, tag, REMOTE))
    gh = shutil.which("gh")
    if gh is None:
        print("gh isn't on PATH, so there's no GitHub release yet. Make it with:")
        print("  " + gh_line)
        return
    p = subprocess.run([gh, "release", "create", tag, "--title", title, "--notes", notes], cwd=ROOT)
    if p.returncode != 0:
        raise Refused("gh release create failed (exit %d); the tag is pushed. Try again: %s" % (
            p.returncode, gh_line))
    print("Made the GitHub release %s." % title)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tools/release.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("version", metavar="X.Y.Z")
    ap.add_argument("--push", action="store_true", help="push main and the tag, then make the GitHub release")
    args = ap.parse_args(argv)
    try:
        release(args.version, args.push)
    except Refused as err:
        print("release: %s" % err, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
