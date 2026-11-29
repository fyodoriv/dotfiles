#!/usr/bin/env bats
# PreToolUse Edit/Write hook: one repo has one task source. An agent may not
# edit a root TASKS.md in a repo whose declared backend is github-issues or jira.

HOOK="$BATS_TEST_DIRNAME/../agent-hooks/block-tasks-md-edit.sh"

setup() {
  REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$REPO/.git" "$REPO/tests/fixtures"
}

run_hook() {
  local json
  json="$(jq -cn --arg f "$1" --arg d "${2:-$REPO}" --arg t "${3:-Write}" \
    '{tool_name:$t,tool_input:{file_path:$f,content:"x"},cwd:$d}')"
  run env -u DOTFILES_ALLOW_TASKS_MD_EDIT bash -c 'printf "%s" "$1" | bash "$2"' _ "$json" "$HOOK"
}

@test "blocks a root TASKS.md edit in a github-issues repo, with the gh commands" {
  printf 'task_backend: github-issues\nrepo: owner/repo\n' > "$REPO/Agentfile.yaml"
  for tool in Write Edit MultiEdit; do
    run_hook "$REPO/TASKS.md" "$REPO" "$tool"
    [ "$status" -eq 2 ] || { echo "not blocked: $tool"; return 1; }
    [[ "$output" == *"keeps its tasks in GitHub issues, not TASKS.md"* ]]
    [[ "$output" == *"gh issue list --repo owner/repo --label tasks.md --state open"* ]]
    [[ "$output" == *"--label priority/P2"* ]]
    [[ "$output" == *"--add-assignee @me"* ]]
    [[ "$output" == *"Closes #<N>"* ]]
  done
}

@test "blocks a relative TASKS.md path resolved against the session folder" {
  printf 'task_backend: github-issues\n' > "$REPO/Agentfile.yaml"
  run_hook "TASKS.md" "$REPO"
  [ "$status" -eq 2 ]
  [[ "$output" == *"GitHub issues"* ]]
}

@test "reads .agents/tasks.config.yaml and .tasksmd.json too" {
  mkdir -p "$REPO/.agents"
  printf 'task_backend: jira\n' > "$REPO/.agents/tasks.config.yaml"
  run_hook "$REPO/TASKS.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"keeps its tasks in Jira"* ]]

  rm -r "$REPO/.agents"
  printf '{\n  "backend": "github-issues",\n  "repo": "owner/json"\n}\n' > "$REPO/.tasksmd.json"
  run_hook "$REPO/TASKS.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--repo owner/json"* ]]
}

@test "blocks when the declarations disagree" {
  printf 'task_backend: github-issues\n' > "$REPO/Agentfile.yaml"
  printf '{"backend": "tasks-md"}\n' > "$REPO/.tasksmd.json"
  run_hook "$REPO/TASKS.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"declares more than one task backend"* ]]
}

@test "allows TASKS.md in a repo that uses the file" {
  run_hook "$REPO/TASKS.md"
  [ "$status" -eq 0 ]
  printf 'task_backend: tasks-md\n' > "$REPO/Agentfile.yaml"
  run_hook "$REPO/TASKS.md"
  [ "$status" -eq 0 ]
  printf 'task_backend: git-native\n' > "$REPO/Agentfile.yaml"
  run_hook "$REPO/TASKS.md"
  [ "$status" -eq 0 ]
}

@test "allows other files and a fixture TASKS.md below the root" {
  printf 'task_backend: github-issues\n' > "$REPO/Agentfile.yaml"
  run_hook "$REPO/README.md"
  [ "$status" -eq 0 ]
  run_hook "$REPO/tests/fixtures/TASKS.md"
  [ "$status" -eq 0 ]
  run_hook "$BATS_TEST_TMPDIR/no-repo/TASKS.md"
  [ "$status" -eq 0 ]
}

@test "DOTFILES_ALLOW_TASKS_MD_EDIT=1 turns the hook off" {
  printf 'task_backend: github-issues\n' > "$REPO/Agentfile.yaml"
  json="$(jq -cn --arg f "$REPO/TASKS.md" '{tool_input:{file_path:$f}}')"
  run env DOTFILES_ALLOW_TASKS_MD_EDIT=1 bash -c 'printf "%s" "$1" | bash "$2"' _ "$json" "$HOOK"
  [ "$status" -eq 0 ]
}

@test "the hook is registered, installed, and timed" {
  local root="$BATS_TEST_DIRNAME/.."
  grep -q 'hooks/block-tasks-md-edit.sh' "$root/Agentfile.yaml"
  grep -q 'matcher: "Edit|Write|MultiEdit"' "$root/Agentfile.yaml"
  grep -q 'block-tasks-md-edit.sh' "$root/.chezmoiscripts/run_after_agent-hooks.sh"
  grep -q 'task-backend.sh' "$root/.chezmoiscripts/run_after_agent-hooks.sh"
  grep -q '^hook-block-tasks-md-edit' "$root/config/perf-budget.tsv"
}
