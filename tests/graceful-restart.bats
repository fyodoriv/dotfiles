#!/usr/bin/env bats
# Tests for graceful-restart script

load test_helper

GRACEFUL_CMD="$BATS_TEST_DIRNAME/../bin/graceful-restart"

@test "graceful-restart script exists and is executable" {
  [ -f "$GRACEFUL_CMD" ]
  [ -x "$GRACEFUL_CMD" ]
}

@test "graceful-restart script has correct shebang" {
  head -1 "$GRACEFUL_CMD" | grep -q '#!/bin/bash'
}

@test "graceful-restart script uses strict mode" {
  grep -q 'set -euo pipefail' "$GRACEFUL_CMD"
}

@test "graceful-restart script sources colors.sh" {
  grep -q 'source.*lib/colors.sh' "$GRACEFUL_CMD"
}

@test "graceful-restart defines blocker patterns" {
  grep -q 'BLOCKERS=' "$GRACEFUL_CMD"
}

@test "graceful-restart checks for yarn, webpack, tsc, jest, vitest" {
  grep -q 'arn install' "$GRACEFUL_CMD"
  grep -q 'arn build' "$GRACEFUL_CMD"
  grep -q 'ebpack serve' "$GRACEFUL_CMD"
  grep -q 'sc --build' "$GRACEFUL_CMD"
  grep -q 'Jest tests' "$GRACEFUL_CMD"
  grep -q 'Vitest tests' "$GRACEFUL_CMD"
}

@test "graceful-restart checks for gradle, npm, git operations" {
  grep -q 'gradlew' "$GRACEFUL_CMD"
  grep -q 'pm install' "$GRACEFUL_CMD"
  grep -q 'Git rebase' "$GRACEFUL_CMD"
  grep -q 'Git merge' "$GRACEFUL_CMD"
}

@test "graceful-restart checks for dotfiles processes" {
  grep -q 'Dotfiles sync' "$GRACEFUL_CMD"
  grep -q 'Dotfiles doctor' "$GRACEFUL_CMD"
}

@test "graceful-restart excludes agent processes from blocker check" {
  grep -q 'cursor.agent\|claude-bg\|devin' "$GRACEFUL_CMD"
}

@test "graceful-restart detects dirty repos in ~/apps" {
  grep -q 'git -C.*status --porcelain' "$GRACEFUL_CMD"
  grep -q 'dirty_repos' "$GRACEFUL_CMD"
}

@test "graceful-restart supports --now flag to skip confirmation" {
  grep -q '\-\-now' "$GRACEFUL_CMD"
  grep -q 'read -r -t 30 answer' "$GRACEFUL_CMD"
}

@test "graceful-restart waits in a loop for blockers to finish" {
  grep -q 'while true' "$GRACEFUL_CMD"
  grep -q 'sleep 3' "$GRACEFUL_CMD"
}

@test "graceful-restart uses osascript to restart" {
  grep -q 'osascript.*restart' "$GRACEFUL_CMD"
}

@test "graceful-restart shows success when no blockers" {
  grep -q 'No blocking processes' "$GRACEFUL_CMD"
}

prepare_restart() {
  export DOTFILES_REPOS_DIR="$TEST_DIR/repos"
  export RESTART_LOG="$TEST_DIR/restarts"
  local stubs="$TEST_DIR/stubs"
  mkdir -p "$stubs" "$DOTFILES_REPOS_DIR/demo"
  git -C "$DOTFILES_REPOS_DIR/demo" init -q
  echo original > "$DOTFILES_REPOS_DIR/demo/file"
  git -C "$DOTFILES_REPOS_DIR/demo" add file
  git -C "$DOTFILES_REPOS_DIR/demo" -c user.name=Test -c user.email=test@example.com commit -qm initial

  cat > "$stubs/osascript" <<'STUB'
#!/bin/bash
if [ "$1" = --probe ]; then
  echo restart-stub
  exit 0
fi
echo restart >> "$RESTART_LOG"
STUB
  printf '#!/bin/bash\nexit 0\n' > "$stubs/ps"
  chmod +x "$stubs/osascript" "$stubs/ps"
  export PATH="$stubs:$PATH"
  [ "$(command -v osascript)" = "$stubs/osascript" ] || return 1
  [ "$(osascript --probe)" = restart-stub ] || return 1
  : > "$RESTART_LOG"
}

@test "graceful-restart --now stops for a tracked edit without running processes" {
  prepare_restart
  echo edited > "$DOTFILES_REPOS_DIR/demo/file"

  run "$GRACEFUL_CMD" --now
  [ "$status" -eq 1 ]
  grep -Fx 'Restart stopped: uncommitted changes in demo' <<< "$output"
  [ ! -s "$RESTART_LOG" ]
}

@test "graceful-restart --now requests one restart for a clean checkout and no processes" {
  prepare_restart

  run "$GRACEFUL_CMD" --now
  [ "$status" -eq 0 ]
  [ "$(cat "$RESTART_LOG")" = restart ]
}

@test "graceful-restart --now rechecks a checkout cleaned during the process wait" {
  prepare_restart
  echo edited > "$DOTFILES_REPOS_DIR/demo/file"
  # Simulate a build that ends on the first sleep. Fail on a second wait.
  cat > "$TEST_DIR/stubs/ps" <<'STUB'
#!/bin/bash
if [ ! -f "$DOTFILES_REPOS_DIR/finished" ]; then
  echo "npm run build"
fi
STUB
  cat > "$TEST_DIR/stubs/sleep" <<'STUB'
#!/bin/bash
set -e
[ ! -f "$DOTFILES_REPOS_DIR/finished" ]
echo original > "$DOTFILES_REPOS_DIR/demo/file"
touch "$DOTFILES_REPOS_DIR/finished"
STUB
  chmod +x "$TEST_DIR/stubs/sleep"

  run "$GRACEFUL_CMD" --now
  [ "$status" -eq 0 ]
  [[ "$output" == *"Uncommitted changes in: demo"* ]]
  [ -f "$DOTFILES_REPOS_DIR/finished" ]
  [ "$(cat "$RESTART_LOG")" = restart ]
}
