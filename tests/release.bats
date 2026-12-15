#!/usr/bin/env bats

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../.github/scripts/release.py"
  export PYTHONPATH="${SCRIPT%/*}" PYTHONDONTWRITEBYTECODE=1
  cd "$BATS_TEST_TMPDIR" || return 1
}

@test "release: conventional commits select the largest applicable bump" {
  python3 - <<'PY'
from release import next_tag

for messages, expected in [
    ([], None),
    (["docs: readme", "test: add fixture", "chore: fix: spelling"], None),
    (["fix: repair"], "v1.2.4"),
    (["perf(shell): faster"], "v1.2.4"),
    (["fix: repair", "feat(ui): add", "perf: faster"], "v1.3.0"),
    (["feat: add", "refactor(cli)!: remove"], "v2.0.0"),
    (["docs: change\n\nBREAKING CHANGE: removed"], "v2.0.0"),
    (["fix: change\n\nBREAKING-CHANGE: removed"], "v2.0.0"),
]:
    assert next_tag("v1.2.3", messages) == expected, messages
assert next_tag("v0.4.3", ["feat!: remove"]) == "v0.5.0"
PY
}

@test "release: dispatch rejects stale tips, absent checks, skipped jobs and red runs" {
  python3 - <<'PY'
import release

ci = dict(id=1, path=".github/workflows/ci.yml", head_sha="tip", conclusion="success")
oss = dict(id=2, path=".github/workflows/oss-readiness.yml", head_sha="tip", conclusion="success")
runs = [ci, oss]
jobs = {1: ["lint", "test", "audit"], 2: ["No private identity / content / secret leaks"]}
branch = "tip"
result = "success"

def api(path):
    if path == "git/ref/heads/feat/chezmoi":
        return {"object": {"sha": branch}}
    if path.startswith("actions/runs?event=push&"):
        return {"workflow_runs": runs, "total_count": len(runs)}
    names = jobs[int(path.split("/")[2])]
    return {"total_count": len(names), "jobs": [
        {"name": n, "conclusion": "skipped" if n == "skipped-extra" else result} for n in names
    ]}

release.api = api
assert release.green("tip")
branch = "newer"
assert not release.green("tip")
branch = "tip"
for result in ["skipped", "failure", None]:
    assert not release.green("tip")
result = "success"
jobs[1].remove("test")
assert not release.green("tip")
jobs[1].append("test")
filtered = dict(ci, id=3, path=".github/workflows/migration-inventory.yml")
runs.append(filtered)
jobs[3] = ["offline-core"]
assert not release.green("tip")
jobs[3].append("linux-controls")
assert release.green("tip")
jobs[3].append("skipped-extra")
assert not release.green("tip")
runs.pop()
for runs in [[ci], [oss], [], [ci, dict(oss, conclusion="failure")],
             [dict(ci, head_sha="other"), oss], [dict(ci, conclusion=None), oss]]:
    assert not release.green("tip"), runs
PY
}

@test "release: publish one annotated tag and notes per eligible range" {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GITHUB_REPOSITORY=example/dotfiles
  git init -q --bare remote.git
  git init -q -b feat/chezmoi work
  cd work || return 1
  git remote add origin ../remote.git
  git config user.name Example
  git config user.email test@example.com
  cat > gh <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> calls
SH
  chmod +x gh
  export PATH="$PWD:$PATH"
  publish() {
    GITHUB_SHA="$(git rev-parse HEAD)" python3 -c 'import release; release.green = lambda sha: True; release.publish()'
  }
  git commit -q --allow-empty -m 'feat: first'
  GITHUB_SHA="$(git rev-parse HEAD)" python3 -c 'import release; release.green = lambda sha: False; release.publish()'
  [ -z "$(git tag)" ]
  [ ! -e calls ]
  publish
  [ "$(git --git-dir=../remote.git cat-file -t v0.1.0)" = tag ]
  [ "$(git rev-parse v0.1.0^{})" = "$(git rev-parse HEAD)" ]
  grep -F 'feat: first' changelog.md
  git commit -q --allow-empty -m 'docs: instructions'
  publish
  [ "$(wc -l < calls)" -eq 1 ]
  git commit -q --allow-empty -m 'fix: second'
  publish
  grep -Fx 'release create v0.1.1 --verify-tag --title v0.1.1 --notes-file changelog.md' calls
  grep -F 'fix: second' changelog.md
  ! grep -F 'feat: first' changelog.md
  cp changelog.md expected
  TAG=v0.1.1 python3 "$SCRIPT" --notes
  cmp expected changelog.md
  publish
  [ "$(wc -l < calls)" -eq 2 ]
}

@test "release: reject untrusted, red and outdated events before checkout" {
  workflow="$BATS_TEST_DIRNAME/../.github/workflows/release-on-need.yml"
  ruby -ryaml -e 'puts YAML.load_file(ARGV[0]).fetch("jobs").fetch("publish").fetch("steps").first.fetch("run")' "$workflow" > gate.sh
  export GITHUB_REF=refs/heads/feat/chezmoi GITHUB_REPOSITORY=example/dotfiles
  export GITHUB_SHA=tip GITHUB_OUTPUT="$PWD/result" GITHUB_EVENT_NAME=workflow_run
  export EVENT=push RESULT=success HEAD_SHA=tip SOURCE=example/dotfiles
  bash -e gate.sh
  grep -Fx 'eligible=true' result
  : > result
  RESULT=failure bash -e gate.sh
  EVENT=pull_request bash -e gate.sh
  SOURCE=fork/dotfiles bash -e gate.sh
  HEAD_SHA=old bash -e gate.sh
  GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/other bash -e gate.sh
  [ ! -s result ]
  GITHUB_EVENT_NAME=workflow_dispatch bash -e gate.sh
  grep -Fx 'eligible=true' result
}

@test "release: expected jobs match every default branch push workflow" {
  python3 - <<'PY'
import json
from pathlib import Path
import subprocess
import release

root = Path(release.__file__).resolve().parents[2]
required, filtered = {}, {}
for path in (root / ".github/workflows").glob("*.y*ml"):
    workflow = json.loads(subprocess.check_output([
        "ruby", "-rjson", "-ryaml", "-e",
        "puts JSON.dump(YAML.safe_load(File.read(ARGV.first), aliases: true))", str(path)
    ]))
    triggers = workflow.get("on", workflow.get("true"))
    if "push" not in triggers:
        continue
    push = triggers["push"] or {}
    if "tags" in push:
        continue
    jobs = {job.get("name", key) for key, job in workflow["jobs"].items()}
    target = filtered if "paths" in push else required
    target[str(path.relative_to(root))] = jobs
assert required == release.REQUIRED
assert filtered == release.PATH_FILTERED
PY
}
