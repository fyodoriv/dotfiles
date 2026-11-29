#!/bin/bash
# One task source per repo. Reads the backend this repo declares
# (agent-hooks/task-backend.sh) and fails when a second source exists:
#   - github-issues or jira, but a root TASKS.md is present;
#   - two declaration files that name different backends.
# Prints where the tasks live, so `make lint-tasks` says it.
#
# Stubs for tests:
#   TASK_SOURCE_ROOT — the repo root to check (default: this checkout).
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ROOT="${TASK_SOURCE_ROOT:-$DOTFILES_DIR}"
# shellcheck source=../../agent-hooks/task-backend.sh
source "$DOTFILES_DIR/agent-hooks/task-backend.sh"

rc=0
backend="$(task_backend_declared "$ROOT")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "✗ fix the task backend declarations: keep one source of tasks" >&2
  exit 1
fi

case "$backend" in
  github-issues|jira)
    if [ -e "$ROOT/TASKS.md" ]; then
      echo "✗ backend is $backend, but TASKS.md exists. One repo has one task source." >&2
      echo "  Move its tasks to $backend, then delete TASKS.md." >&2
      exit 1
    fi
    repo="$(task_backend_repo "$ROOT")"
    if [ "$backend" = github-issues ]; then
      echo "✓ tasks live in GitHub issues${repo:+ ($repo)}: gh issue list${repo:+ --repo $repo} --label tasks.md --state open"
    else
      echo "✓ tasks live in Jira; no TASKS.md"
    fi
    ;;
  *)
    echo "✓ tasks live in TASKS.md (backend $backend)"
    ;;
esac
