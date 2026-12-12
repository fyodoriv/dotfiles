#!/bin/bash
# Check the installed native hook entry point and its performance row (macOS).
#
# Runs in .github/workflows/hook-status-fixture.yml on pushes, nightly and by
# hand, and in CI's one ready-PR macOS job (scripts/pr-macos-smoke.sh) when a
# PR touches the native hook. It edits two hook files for the timing and puts
# them back on exit, so later steps see a clean tree.
set -euo pipefail

export XDG_DATA_HOME="$RUNNER_TEMP/native-hook-data"
guard=agent-hooks/block-dangerous-git.sh
legacy=agent-hooks/block-dangerous-git-legacy.sh
report="$RUNNER_TEMP/hook-gate.json"
restore() {
  git checkout -- "$guard"
  rm -f "$legacy"
}
trap restore EXIT

./bin/hook-status-native install
git show origin/feat/chezmoi:"$guard" > "$legacy"
PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run bats tests/app-priority-native.bats tests/hook-status-native.bats
PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run bats tests/agent-hooks-block-dangerous-git.bats
# The gate uses a scratch HOME. Keep this fixture's artifact path in both copies.
python3 -c 'import os,shlex; from pathlib import Path; marker="set -euo pipefail\n"; extra="set -euo pipefail; export XDG_DATA_HOME="+shlex.quote(os.environ["XDG_DATA_HOME"])+"\n"; paths=[Path("agent-hooks/block-dangerous-git.sh"),Path("agent-hooks/block-dangerous-git-legacy.sh")]; [(lambda s,p: (s.count(marker)==1 or (_ for _ in ()).throw(ValueError("guard marker")),p.write_text(s.replace(marker,extra))))(p.read_text(),p) for p in paths]'

# Exit 1 means a row got slower or went over its ceiling. With the shortcut
# installed, every command but `git status` pays a fixed dispatch cost: a hash
# check, a native start, and a copy of stdin before the shell guard runs again
# (issue #1020). The repo-query row sees it as +17-22%. On a push the base is
# HEAD itself, so that cost is all the step check measures. The plain perf
# gate in `make check` times every row without the shortcut and still catches
# a real slowdown, so here the step check judges only this fixture's row.
# Ceilings, setup errors (exit 2) and other problems still fail.
status=0
PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run --exclusive scripts/perf-gate.sh --force --json > "$report" || status=$?
[ "$status" -le 1 ] || { echo "hook fixture: perf gate setup error (exit $status)" >&2; exit "$status"; }
jq -r '.commands[] | "\(.name)\t\(.verdict)\tratio \(.ratio)\tpaired \(.paired_delta_ms) ms"' "$report"
jq '.commands[] | select(.name == "hook-block-dangerous-git")' "$report"
jq -e '.commands[] | select(.name == "hook-block-dangerous-git") | .ratio <= 0.50' "$report"
jq -e 'all(.commands[]; .verdict != "over-ceiling")' "$report"
# Every problem must be a `slower` row; any other kind fails.
jq -e '(.problems | length) == ([.commands[] | select(.verdict == "slower")] | length)' "$report"

HOOK_STATUS_INSTALLED=1 PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run --exclusive python3 scripts/hook-status-owned-benchmark.py
./bin/hook-status-native rollback
test ! -L "$XDG_DATA_HOME/dotfiles/native/hook-status/current"
