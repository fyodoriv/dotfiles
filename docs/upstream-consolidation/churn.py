"""Churn of the files each plan retires, over the last 90 days.

Usage, from the repo root: python3 docs/upstream-consolidation/churn.py
A commit counts once per set; a commit whose subject starts with "fix" is a fix.
"""
import glob
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import retire_map  # noqa: E402

OWNED = ["bin", "lib", "modules", "agent-hooks", "scripts", ".chezmoiscripts", "launchagents", "home", "dot_config"]

# Features outside the owner's must-keep list that score 0 or less in docs/feature-guide.md.
SCOPE_CUT = [
    "bin/local-ai-*", "bin/local-models", "bin/ollama-launchagent", "lib/local-ai-*.py", "lib/mlx-shell-autostart.sh",
    ".chezmoiscripts/run_after_install_local_llm.sh.tmpl", "launchagents/com.dotfiles.local-ai-warmup.plist.tmpl",
    "launchagents/com.dotfiles.ollama.plist.tmpl", "modules/local-ai/*", "modules/local-llm/*",
    "bin/dotfiles-telemetry", "launchagents/com.dotfiles.telemetry.plist.tmpl", "bin/slack-draft", "bin/kimi-goal",
    "bin/kimi-usage", "launchagents/com.dotfiles.claude-remote-control.plist.tmpl", "bin/hook-status-native",
    "modules/obsidian/*", "modules/home-theater/*",
]


def expand(patterns):
    return sorted({p for f in patterns for p in glob.glob(f)})


def files(rows):
    return expand(f for row in rows for f in row[2])


def stats(paths):
    log = subprocess.check_output(
        ["git", "log", "--since=90 days ago", "--format=@@%s", "--name-only", "--", *paths], text=True)
    commits = fixes = 0
    for line in log.splitlines():
        if line.startswith("@@"):
            commits += 1
            fixes += line[2:].startswith("fix")
    lines = 0
    for p in paths:
        with open(p, errors="ignore") as fh:
            lines += sum(1 for _ in fh)
    return commits, fixes, lines


def main():
    owned = subprocess.check_output(["git", "ls-files", *OWNED], text=True).split()
    tc, tf, tl = stats(owned)
    print(f"owned runtime: {tl} lines, {tc} commits, {tf} fix commits (90 days)")
    plan_b = files(retire_map.PLAN_B)
    plan_a = files(retire_map.PLAN_B + retire_map.PLAN_A_EXTRA)
    cut = expand(SCOPE_CUT)
    sets = {
        "plan B": plan_b,
        "plan A": plan_a,
        "scope cut": cut,
        "B+cut": sorted(set(plan_b) | set(cut)),
        "A+cut": sorted(set(plan_a) | set(cut)),
    }
    for name, paths in sets.items():
        c, f, n = stats(paths)
        print(f"{name:10} files={len(paths):3} lines={n:6} commits={c:4} ({100*c/tc:4.1f}%) fixes={f:3} ({100*f/tf:4.1f}%)")


if __name__ == "__main__":
    main()
