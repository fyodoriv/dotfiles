#!/bin/bash
# Blocks an agent edit to a repo's root TASKS.md when that repo keeps its
# tasks somewhere else (declared backend github-issues or jira). One repo has
# one task source; parallel sessions that edit a second copy of the queue
# conflict and lose work (owner decision 2026-11-29).
# Receives Claude Code PreToolUse tool input (Edit, Write, MultiEdit) as JSON
# on stdin. The backend comes from agent-hooks/task-backend.sh.
# Allowed: every other file, a TASKS.md below the repo root (a fixture), and
# any repo whose backend is the file (tasks-md, the default) or git-native.
# DOTFILES_ALLOW_TASKS_MD_EDIT=1 turns the hook off. It works only when
# exported before Claude Code starts.

set -euo pipefail

[ "${DOTFILES_ALLOW_TASKS_MD_EDIT:-}" = 1 ] && exit 0

input=$(cat)

# Fast exit: most edits are not to a TASKS.md.
case "$input" in
  *TASKS.md*) ;;
  *) exit 0 ;;
esac

_json_field() {
  printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - -- - 2>/dev/null || true
}

file="$(_json_field tool_input.file_path)"
case "$file" in
  TASKS.md|*/TASKS.md) ;;
  *) exit 0 ;;
esac

case "$file" in
  /*) ;;
  *)
    cwd="$(_json_field cwd)"
    file="${cwd:-$PWD}/$file"
    ;;
esac
dir="${file%/*}"

# The repo root: the nearest folder (or parent) that holds .git.
root=""
d="$dir"
while [ -n "$d" ] && [ "$d" != / ]; do
  if [ -e "$d/.git" ]; then
    root="$d"
    break
  fi
  d="${d%/*}"
done
# Only the root queue counts. A TASKS.md deeper in the tree is a fixture.
[ -n "$root" ] && [ "$dir" = "$root" ] || exit 0

_hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=refuse.sh
source "$_hook_dir/refuse.sh" || exit 2
# shellcheck source=task-backend.sh
source "$_hook_dir/task-backend.sh"

rc=0
backend="$(task_backend_declared "$root" 2>/dev/null)" || rc=$?
if [ "$rc" -eq 3 ]; then
  refuse "$root declares more than one task backend.
One repo has one task source. Make Agentfile.yaml, .agents/tasks.config.yaml
and .tasksmd.json agree (or keep only one), then retry."
fi

case "$backend" in
  github-issues)
    repo="$(task_backend_repo "$root")" || repo=""
    repo_flag=""
    [ -n "$repo" ] && repo_flag=" --repo $repo"
    refuse "$root keeps its tasks in GitHub issues, not TASKS.md.
One repo has one task source. Do not create or edit TASKS.md here.
  List:  gh issue list$repo_flag --label tasks.md --state open
  Add:   gh issue create$repo_flag --title \"<title>\" --label tasks.md --label priority/P2 \\
           --body \"<- **ID**: …, Hypothesis, Measurement, Success, Pivot, Anchor lines>\"
  Claim: gh issue edit <N>$repo_flag --add-assignee @me
  Done:  put \"Closes #<N>\" in the PR body."
    ;;
  jira)
    refuse "$root keeps its tasks in Jira, not TASKS.md.
One repo has one task source. Do not create or edit TASKS.md here.
Add or update the task in the Jira project the repo declares."
    ;;
esac
exit 0
