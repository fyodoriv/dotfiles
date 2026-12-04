"""Churn of the files each plan retires, over the last 90 days.

Usage, from the repo root: python3 docs/upstream-consolidation/churn.py
A commit counts once per set; a commit whose subject starts with "fix" is a fix.
The window and baseline come from common.py, so reruns give the same numbers.
"""
import glob
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
import retire_map  # noqa: E402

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


def main():
    owned = common.owned_files()
    tc, tf = common.commit_stats(owned)
    tl = common.count_lines(owned)
    print(f"window: 90 days ending at {common.ANCHOR} (since {common.SINCE})")
    print(f"owned runtime: {tl} lines, {tc} commits, {tf} fix commits")
    plan_b = files(retire_map.PLAN_B)
    plan_a = files(retire_map.PLAN_B + retire_map.PLAN_A_EXTRA)
    cut = expand(SCOPE_CUT)
    verified = files(r for r in retire_map.PLAN_B if r[1] in retire_map.VERIFIED_BY)
    sets = {
        "mediator": verified,
        "plan B": plan_b,
        "plan A": plan_a,
        "scope cut": cut,
        "B+cut": sorted(set(plan_b) | set(cut)),
        "A+cut": sorted(set(plan_a) | set(cut)),
    }
    for name, paths in sets.items():
        c, f = common.commit_stats(paths)
        n = common.count_lines(paths)
        print(f"{name:10} files={len(paths):3} lines={n:6} ({100*n/tl:4.1f}%) commits={c:4} ({100*c/tc:4.1f}%) fixes={f:3} ({100*f/tf:4.1f}%)")
    print("\nwork outside runtime code, same window:")
    for path in ("tests", "docs/plans", "rust"):
        print(f"  commits touching {path}/: {common.commit_stats([path])[0]}")
    only = sum(1 for _, fs in common.log() if fs and all(f.startswith(("rust/", "docs/plans/")) for f in fs))
    print(f"  commits touching only docs/plans/ or rust/: {only}")


if __name__ == "__main__":
    main()
