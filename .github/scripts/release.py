"""Publish the checked-out default branch tip, or write notes for a manual tag."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys


REQUIRED = {
    ".github/workflows/ci.yml": {"lint", "test", "audit"},
    ".github/workflows/oss-readiness.yml": {"No private identity / content / secret leaks"},
}


# These workflows run only for matching paths. Once triggered, every job
# must finish successfully, even when GitHub reports a green workflow.
PATH_FILTERED = {
    ".github/workflows/app-priority-build-budget.yml": {"build-budget"},
    ".github/workflows/app-priority-linux.yml": {"linux-fixture"},
    ".github/workflows/bats-selector-benchmark.yml": {"selector"},
    ".github/workflows/guard-standalone.yml": {"standalone"},
    ".github/workflows/hook-build-budget.yml": {"build-budget"},
    ".github/workflows/hook-status-fixture.yml": {"fixture"},
    ".github/workflows/migration-inventory.yml": {"offline-core", "linux-controls"},
}


def next_tag(previous, messages):
    major, minor, patch = map(int, previous[1:].split("."))
    bump = 0
    for message in messages:
        header = re.match(r"([\w-]+)(?:\([^()\n]+\))?(!?): ", message)
        if (header and header[2]) or re.search(r"^BREAKING[ -]CHANGE: ", message, re.M):
            return f"v{major + 1}.0.0" if major else f"v0.{minor + 1}.0"
        if header:
            bump = max(bump, {"feat": 2, "fix": 1, "perf": 1}.get(header[1], 0))
    if bump == 2:
        return f"v{major}.{minor + 1}.0"
    if bump:
        return f"v{major}.{minor}.{patch + 1}"
    return None


def output(*args):
    return subprocess.check_output(args, encoding="utf-8", errors="replace").strip()


def api(path):
    return json.loads(output("gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"))


def green(sha):
    # Dispatch must pass the same push checks. A successful workflow can
    # include skipped jobs, so require each expected job by name as well.
    data = api(f"actions/runs?event=push&branch=feat%2Fchezmoi&head_sha={sha}&per_page=100")
    runs = data["workflow_runs"]
    if len(runs) != data["total_count"] or not REQUIRED.keys() <= {r["path"] for r in runs}:
        return False
    for run in runs:
        if run["head_sha"] != sha or run["conclusion"] != "success":
            return False
        required = REQUIRED.get(run["path"]) or PATH_FILTERED.get(run["path"])
        if not required:
            return False
        result = api(f"actions/runs/{run['id']}/jobs?per_page=100")
        jobs = result["jobs"]
        if len(jobs) != result["total_count"] or any(j["conclusion"] != "success" for j in jobs):
            return False
        if not required <= {j["name"] for j in jobs}:
            return False
    return api("git/ref/heads/feat/chezmoi")["object"]["sha"] == sha


def previous_tag(ref):
    tags = output("git", "tag", "--merged", ref, "--sort=-v:refname", "--list", "v*")
    for tag in tags.splitlines():
        if tag != ref and re.fullmatch(r"v\d+\.\d+\.\d+", tag):
            return tag
    return None


def write_notes(previous, tag):
    span = f"{previous}..{tag}" if previous else tag
    subjects = output("git", "log", "--no-merges", "--format=- %s (%h)", span)
    notes = f"## What's Changed\n\n{subjects}\n"
    if previous:
        comparison = f"{previous}...{tag}"
        repo = os.environ["GITHUB_REPOSITORY"]
        notes += f"\n**Full Changelog**: [`{comparison}`](https://github.com/{repo}/compare/{comparison})\n"
    Path("changelog.md").write_text(notes, encoding="utf-8")


def publish():
    sha = os.environ["GITHUB_SHA"]
    previous = previous_tag(sha)
    span = f"{previous}..{sha}" if previous else sha
    messages = output("git", "log", "-z", "--format=%B", span).split("\0")
    tag = next_tag(previous or "v0.0.0", messages)
    if not tag:
        print("::notice::No release needed.")
        return
    if output("git", "rev-parse", "HEAD") != sha or not green(sha):
        print("::notice::Branch moved or required push checks are missing or not green.")
        return
    subprocess.run(["git", "-c", "user.name=github-actions[bot]",
                    "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                    "tag", "-a", tag, sha, "-m", tag], check=True)
    write_notes(previous, tag)
    subprocess.run(["git", "push", "origin", f"refs/tags/{tag}"], check=True)
    subprocess.run(["gh", "release", "create", tag, "--verify-tag", "--title", tag,
                    "--notes-file", "changelog.md"], check=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["--notes"]:
        manual = os.environ["TAG"]
        write_notes(previous_tag(manual), manual)
    else:
        publish()
