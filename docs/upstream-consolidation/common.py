"""Shared scope for the upstream-consolidation scripts.

The window is the 90 days that end at the research commit, so reruns on a
later HEAD give the same numbers. Owned runtime is the nine code dirs plus
the four root macOS scripts (plan A retires those, so they must be in the
baseline too).
"""
import posixpath
import subprocess
from fnmatch import fnmatchcase
from functools import lru_cache

ANCHOR = "d47936e4"
SINCE = "2026-09-04T21:47:08-05:00"  # 90 days before the anchor commit date
OWNED_DIRS = ["bin", "lib", "modules", "agent-hooks", "scripts", ".chezmoiscripts", "launchagents", "home", "dot_config"]
ROOT_SCRIPTS = ["macos.sh", "macos-apps.sh", "macos-visual.sh", "macos-trackpad.sh"]


@lru_cache(maxsize=1)
def owned_files():
    cmd = ["git", "ls-tree", "-rz", "--name-only", ANCHOR, "--", *OWNED_DIRS, *ROOT_SCRIPTS]
    return subprocess.check_output(cmd, text=True).rstrip("\0").split("\0")


def expand(patterns):
    """Match the plans' filename globs within each named directory at ANCHOR."""
    paths = set()
    for pattern in patterns:
        directory, name = posixpath.split(pattern)
        matches = []
        for path in owned_files():
            parent, filename = posixpath.split(path)
            if parent != directory or (filename.startswith(".") and not name.startswith(".")):
                continue
            if fnmatchcase(filename, name):
                matches.append(path)
        if not matches:
            raise SystemExit(f"missing file in map at {ANCHOR}: {pattern}")
        paths.update(matches)
    return sorted(paths)


def count_lines(paths):
    total = 0
    for p in paths:
        blob = subprocess.check_output(["git", "show", f"{ANCHOR}:{p}"])
        total += blob.count(b"\n")
    return total


def log(paths=None):
    """Yield (subject, [files]) for each commit in the window."""
    cmd = ["git", "log", ANCHOR, f"--since={SINCE}", "--format=@@%s", "--name-only"]
    if paths is not None:
        cmd += ["--", *paths]
    subject, files = None, []
    for line in subprocess.check_output(cmd, text=True).splitlines():
        if line.startswith("@@"):
            if subject is not None:
                yield subject, files
            subject, files = line[2:], []
        elif line:
            files.append(line)
    if subject is not None:
        yield subject, files


def commit_stats(paths):
    commits = fixes = 0
    for subject, _ in log(paths):
        commits += 1
        fixes += subject.startswith("fix")
    return commits, fixes
