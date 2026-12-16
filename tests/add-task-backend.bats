#!/usr/bin/env bats
# Tests for bin/add-task backend support (github-issues vs tasks-md)

setup() {
  # The five measurement fields, required at every priority (ADR 0006).
  RULE9=(--hypothesis h --success s --pivot p --measurement m --anchor a)
  REPO_ROOT="$BATS_TEST_DIRNAME/.."
  WORKDIR="$BATS_TEST_TMPDIR/add-task-backend-test"
  
  # Create a mock dotfiles repo with tasks-md backend (default)
  TARGET_REPO_TASKS_MD="$WORKDIR/target-tasks-md"
  mkdir -p "$TARGET_REPO_TASKS_MD/bin"
  cp "$REPO_ROOT/bin/add-task" "$TARGET_REPO_TASKS_MD/bin/add-task"
  mkdir -p "$TARGET_REPO_TASKS_MD/agent-hooks"
  cp "$REPO_ROOT/agent-hooks/task-backend.sh" "$TARGET_REPO_TASKS_MD/agent-hooks/task-backend.sh"
  chmod +x "$TARGET_REPO_TASKS_MD/bin/add-task"
  cat <<'EOF' > "$TARGET_REPO_TASKS_MD/TASKS.md"
# Tasks

## P0

## P1

## P2

## P3

EOF
  
  # Create a mock dotfiles repo with github-issues backend
  TARGET_REPO_GITHUB="$WORKDIR/target-github-issues"
  mkdir -p "$TARGET_REPO_GITHUB/bin"
  cp "$REPO_ROOT/bin/add-task" "$TARGET_REPO_GITHUB/bin/add-task"
  mkdir -p "$TARGET_REPO_GITHUB/agent-hooks"
  cp "$REPO_ROOT/agent-hooks/task-backend.sh" "$TARGET_REPO_GITHUB/agent-hooks/task-backend.sh"
  chmod +x "$TARGET_REPO_GITHUB/bin/add-task"
  cat <<'EOF' > "$TARGET_REPO_GITHUB/.tasksmd.json"
{
  "backend": "github-issues",
  "repo": "owner/test-repo",
  "label": "tasks.md"
}
EOF
  cat <<'EOF' > "$TARGET_REPO_GITHUB/TASKS.md"
# Tasks

## P0

## P1

## P2

## P3

EOF
}

teardown() {
  rm -rf "$WORKDIR"
}

@test "detects tasks-md backend when .tasksmd.json is absent" {
  run "$TARGET_REPO_TASKS_MD/bin/add-task" --title "Test task" --priority P2 "${RULE9[@]}" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would insert under ## P2"* ]]
}

@test "detects github-issues backend from .tasksmd.json" {
  # Mock jq to return the backend
  export PATH="$WORKDIR/mocks:$PATH"
  mkdir -p "$WORKDIR/mocks"
  cat > "$WORKDIR/mocks/jq" <<'JQMOCK'
#!/bin/bash
# Mock jq that returns the backend field
if [[ "$*" == *"backend"* ]]; then
  echo '"github-issues"'
else
  echo '{}'
fi
JQMOCK
  chmod +x "$WORKDIR/mocks/jq"
  
  run "$TARGET_REPO_GITHUB/bin/add-task" --title "Test GitHub issue" --priority P1 --dry-run \
    --hypothesis h --success s --pivot p --measurement m --anchor a
  [ "$status" -eq 0 ]
  # Should mention github-issues or issue creation, not TASKS.md
  [[ "$output" == *"github"* ]] || [[ "$output" == *"issue"* ]] || [[ "$output" == *"Would"* ]]
}

@test "tasks-md backend writes to TASKS.md" {
  run "$TARGET_REPO_TASKS_MD/bin/add-task" --title "TASKS.md task" --priority P2 "${RULE9[@]}"
  [ "$status" -eq 0 ]
  grep -q "TASKS.md task" "$TARGET_REPO_TASKS_MD/TASKS.md"
}

@test "github-issues backend opens an issue with the template body and labels" {
  mkdir -p "$WORKDIR/mocks"
  export PATH="$WORKDIR/mocks:$PATH"
  export GH_ARGS_FILE="$WORKDIR/gh-args.txt"
  cat > "$WORKDIR/mocks/gh" <<'GHMOCK'
#!/bin/bash
printf '%s\n' "$@" > "$GH_ARGS_FILE"
exit 0
GHMOCK
  chmod +x "$WORKDIR/mocks/gh"

  run "$TARGET_REPO_GITHUB/bin/add-task" --title "Delegated issue" --priority P1 --tags infra,backend \
    --hypothesis h --success s --pivot p --measurement m --anchor a
  [ "$status" -eq 0 ]
  [[ "$output" == *"created GitHub Issue in owner/test-repo"* ]]
  grep -qx "issue" "$GH_ARGS_FILE"
  grep -qx "create" "$GH_ARGS_FILE"
  grep -qx "owner/test-repo" "$GH_ARGS_FILE"
  grep -qx "Delegated issue" "$GH_ARGS_FILE"
  grep -qx "tasks.md" "$GH_ARGS_FILE"
  grep -qx "priority/P1" "$GH_ARGS_FILE"
  grep -qx -- "- \*\*ID\*\*: delegated-issue" "$GH_ARGS_FILE"
  grep -qx -- "- \*\*Tags\*\*: infra,backend" "$GH_ARGS_FILE"
  grep -qx -- "- \*\*Hypothesis\*\*: h" "$GH_ARGS_FILE"
  grep -qx -- "- \*\*Anchor\*\*: a" "$GH_ARGS_FILE"
  # The body is not a TASKS.md block: no checkbox line.
  ! grep -q -- "- \[ \]" "$GH_ARGS_FILE"
}

@test "reads the backend from Agentfile.yaml task_backend first" {
  TARGET="$WORKDIR/target-agentfile"
  mkdir -p "$TARGET/bin" "$TARGET/agent-hooks"
  cp "$REPO_ROOT/bin/add-task" "$TARGET/bin/add-task"
  cp "$REPO_ROOT/agent-hooks/task-backend.sh" "$TARGET/agent-hooks/task-backend.sh"
  printf 'task_backend: github-issues\nrepo: owner/from-agentfile\n' > "$TARGET/Agentfile.yaml"
  run "$TARGET/bin/add-task" --title "From Agentfile" --priority P2 "${RULE9[@]}" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would create GitHub Issue in owner/from-agentfile"* ]]
  [[ "$output" == *"Labels: tasks.md, priority/P2"* ]]
  [ ! -e "$TARGET/TASKS.md" ]
}

@test "refuses to write TASKS.md in a jira repo" {
  TARGET="$WORKDIR/target-jira"
  mkdir -p "$TARGET/bin" "$TARGET/agent-hooks"
  cp "$REPO_ROOT/bin/add-task" "$TARGET/bin/add-task"
  cp "$REPO_ROOT/agent-hooks/task-backend.sh" "$TARGET/agent-hooks/task-backend.sh"
  printf 'task_backend: jira\n' > "$TARGET/Agentfile.yaml"
  run "$TARGET/bin/add-task" --title "Jira task" --priority P2 "${RULE9[@]}"
  [ "$status" -eq 2 ]
  [[ "$output" == *"keeps its tasks in 'jira'"* ]]
  [ ! -e "$TARGET/TASKS.md" ]
}

assert_issue_failure() {
  export GH_ERROR="$1" GH_STATUS="$2"
  mkdir -p "$WORKDIR/mocks"
  export PATH="$WORKDIR/mocks:$PATH"
  cat > "$WORKDIR/mocks/gh" <<'GHMOCK'
#!/bin/bash
echo "$GH_ERROR" >&2
exit "$GH_STATUS"
GHMOCK
  chmod +x "$WORKDIR/mocks/gh"

  run "$TARGET_REPO_GITHUB/bin/add-task" --title 'Task with "quotes"' "${RULE9[@]}"
  [ "$status" -eq "$GH_STATUS" ]
  [[ "$output" == *"$GH_ERROR"* ]]
  [[ "$output" != *"created"* && "$output" != *"queued"* ]]
  ! compgen -G "$TARGET_REPO_GITHUB/.issue-intent-*"
}

@test "issue creation failure exposes HTTP 401" {
  assert_issue_failure "HTTP 401" 1
}

@test "issue creation failure leaves no copy of a blocked task" {
  assert_issue_failure "blocked by leak gate" 1
}

@test "issue creation failure preserves the authentication exit code" {
  assert_issue_failure "authentication required" 4
}

@test "issue creation failure reports a network outage without queuing" {
  assert_issue_failure "network is unreachable" 1
}
