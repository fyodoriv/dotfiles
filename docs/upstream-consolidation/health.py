"""Maintainer health for each candidate, from the GitHub API.

Usage, from the repo root: python3 docs/upstream-consolidation/health.py
Needs an authenticated `gh`. For each repo it prints:
- human commits on the default branch in the 365 days before AS_OF;
- the share of those commits by the top author (bus-factor signal);
- GitHub releases published in the 90 days before AS_OF.
"""
import subprocess
import sys
from collections import Counter
from datetime import datetime, timedelta, timezone

AS_OF = datetime(2026, 12, 3, tzinfo=timezone.utc)
REPOS = [
    "twpayne/chezmoi", "nix-darwin/nix-darwin", "nix-community/home-manager", "Homebrew/brew",
    "topgrade-rs/topgrade", "osquery/osquery", "fleetdm/fleet", "Nukesor/pueue", "jdx/mise",
    "usnistgov/macos_security", "johnste/finicky", "vercel-labs/agent-browser", "caksoylar/keymap-drawer",
    "toy/blueutil", "ghostty-org/ghostty", "Homebrew/homebrew-autoupdate", "macadmins/nudge",
]


def gh(path, jq):
    # One value per line, across all pages; only the field we need.
    out = subprocess.run(["gh", "api", "--paginate", path, "--jq", jq],
                         check=True, capture_output=True, text=True).stdout
    return [line for line in out.split("\n") if line]


def main():
    repos = sys.argv[1:] or REPOS
    since_year = (AS_OF - timedelta(days=365)).strftime("%Y-%m-%dT%H:%M:%SZ")
    since_q = AS_OF - timedelta(days=90)
    until = AS_OF.strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"as of {AS_OF.date()}: repo | human commits 365d | top author share | releases 90d", flush=True)
    for repo in repos:
        authors = Counter(gh(f"repos/{repo}/commits?since={since_year}&until={until}&per_page=100",
                             ".[] | (.author.login // .commit.author.name)"))
        total = sum(authors.values())
        for name in [a for a in authors if "bot" in a.lower()]:
            del authors[name]
        human = sum(authors.values())
        top, top_n = authors.most_common(1)[0] if authors else ("-", 0)
        dates = gh(f"repos/{repo}/releases?per_page=100", ".[] | .published_at // empty")
        recent = [d for d in dates if since_q <= datetime.fromisoformat(d.replace("Z", "+00:00")) <= AS_OF]
        share = f"{100 * top_n / human:.0f}% ({top})" if human else "-"
        print(f"{repo} | {human} of {total} | {share} | {len(recent)}", flush=True)


if __name__ == "__main__":
    main()
