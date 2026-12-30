#!/usr/bin/env bats
# Tests for review — PR checkout and review workflow

load test_helper

REVIEW_CMD="$BATS_TEST_DIRNAME/../bin/review"

setup() {
  TEST_DIR="$(mktemp -d)"

  # Stub gh to avoid real GitHub API calls
  GH_STUB="$TEST_DIR/gh"
  cat > "$GH_STUB" << 'STUB'
#!/bin/bash
if [ "$1 $2" = "pr diff" ] && [ "$4" != --name-only ]; then exit 1; fi
echo "[gh] $*"
STUB
  chmod +x "$GH_STUB"

  export PATH="$TEST_DIR:$PATH"
  export DOTFILES_REAL_GH="$GH_STUB"
  [ "$(gh pr list)" = "[gh] pr list" ]
}

teardown() {
  rm -rf "$TEST_DIR"
}

# ── Script basics ────────────────────────────────────────────────

@test "review script exists and is executable" {
  [ -f "$REVIEW_CMD" ]
  [ -x "$REVIEW_CMD" ]
}

@test "review uses set -euo pipefail" {
  grep -q 'set -euo pipefail' "$REVIEW_CMD"
}

# ── No-args behavior ────────────────────────────────────────────

@test "review with no args lists open PRs and exits 0" {
  run "$REVIEW_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Open PRs"* ]]
  [[ "$output" == *"[gh] pr list"* ]]
}

@test "review with no args shows usage hint" {
  run "$REVIEW_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: review"* ]]
}

# ── PR checkout ──────────────────────────────────────────────────

@test "review with PR number calls gh pr checkout" {
  # Need a git repo for gh operations
  TEST_REPO="$TEST_DIR/repo"
  git init --quiet "$TEST_REPO"
  cd "$TEST_REPO"
  git commit --no-verify --allow-empty -m "init" --quiet

  run bash -c "echo 'n' | '$REVIEW_CMD' 123"
  [[ "$output" == *"[gh] pr checkout 123"* ]]
}

@test "review lists changed files for the PR" {
  TEST_REPO="$TEST_DIR/repo"
  git init --quiet "$TEST_REPO"
  cd "$TEST_REPO"
  git commit --no-verify --allow-empty -m "init" --quiet

  run bash -c "echo 'n' | '$REVIEW_CMD' 456"
  [[ "$output" == *"[gh] pr diff 456 --name-only"* ]]
}

@test "review shows Files changed section" {
  TEST_REPO="$TEST_DIR/repo"
  git init --quiet "$TEST_REPO"
  cd "$TEST_REPO"
  git commit --no-verify --allow-empty -m "init" --quiet

  run bash -c "echo 'n' | '$REVIEW_CMD' 789"
  [[ "$output" == *"Files changed"* ]]
}

# ── Test runner detection ────────────────────────────────────────

review_package() {
  cd "$TEST_DIR"
  # Only expose fixture runners and the utilities review needs. Tests can add a Yarn stub.
  local tool
  for tool in dirname grep jq mkdir date; do
    ln -s "$(command -v "$tool")" "$TEST_DIR/$tool"
  done
  local runner="${1:-npm}"
  cat > "$runner" <<'STUB'
#!/bin/bash
echo "${0##*/} $*" >> calls
exit "${SUITE_STATUS:-1}"
STUB
  chmod +x "$runner"
  run env PATH="$TEST_DIR" DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_DIR/stats" \
    "$REVIEW_CMD" 123 <<< $'y\nn'
}

@test "review reports npm failure and stops before logging or offering the browser" {
  echo '{"scripts":{"test":"exit 1"}}' > "$TEST_DIR/package.json"
  review_package
  [ "$status" -eq 1 ]
  [[ "$output" == *"Tests failed (exit 1)"* ]]
  [[ "$output" != *"No test script found"* ]]
  [[ "$output" != *"Open in browser?"* ]]
  [ "$(cat calls)" = "npm test" ]
  [ ! -s stats ]
}

@test "review skips npm when there is no test script" {
  echo '{"scripts":{"build":"exit 0"}}' > "$TEST_DIR/package.json"
  review_package
  [ "$status" -eq 0 ]
  [[ "$output" == *"No test script found"* ]]
  [[ "$output" == *"Open in browser?"* ]]
  [ ! -e calls ]
}

@test "review offers the browser after one passing suite" {
  echo '{"scripts":{"test":"exit 0"}}' > "$TEST_DIR/package.json"
  export SUITE_STATUS=0
  review_package
  [ "$status" -eq 0 ]
  [ "$(cat calls)" = "npm test" ]
  [[ "$output" == *"Run tests?"*"Open in browser?"* ]]
  [[ "$output" != *"Tests failed"* ]]
  [ -s stats ]
}

@test "review runs the Makefile test target before package scripts" {
  echo '{"scripts":{"test":"exit 1"}}' > "$TEST_DIR/package.json"
  printf 'test:\n\t@true\n' > "$TEST_DIR/Makefile"
  printf '%s\n' '#!/bin/bash' 'echo "make $*" >> calls' > "$TEST_DIR/make"
  chmod +x "$TEST_DIR/make"
  review_package
  [ "$status" -eq 0 ]
  [ "$(cat calls)" = "make test" ]
}

@test "review preserves npm exit 7 even when Yarn could pass" {
  echo '{"scripts":{"test":"exit 7"}}' > "$TEST_DIR/package.json"
  printf '%s\n' '#!/bin/bash' 'echo "yarn $*" >> calls' > "$TEST_DIR/yarn"
  chmod +x "$TEST_DIR/yarn"
  export SUITE_STATUS=7
  review_package
  [ "$status" -eq 7 ]
  [[ "$output" == *"Tests failed (exit 7)"* ]]
  [ "$(cat calls)" = "npm test" ]
}

@test "review uses Yarn when npm is absent" {
  echo '{"scripts":{"test":"exit 0"}}' > "$TEST_DIR/package.json"
  export SUITE_STATUS=0
  review_package yarn
  [ "$status" -eq 0 ]
  [ "$(cat calls)" = "yarn test" ]
}

@test "review checks for package.json to detect test runner" {
  grep -q 'package.json' "$REVIEW_CMD"
}

@test "review supports npm test and yarn test" {
  grep -q 'npm test' "$REVIEW_CMD"
  grep -q 'yarn test' "$REVIEW_CMD"
}

# ── Browser integration ─────────────────────────────────────────

@test "review offers to open PR in browser" {
  grep -q 'gh pr view.*--web' "$REVIEW_CMD"
}

@test "review prints PR number in checkout message" {
  grep -q 'Checking out PR' "$REVIEW_CMD"
}

@test "review read commands have timeouts" {
  # All read commands should have -t for timeout to prevent hanging in CI
  while IFS= read -r line; do
    if echo "$line" | grep -q '^\s*read ' && ! echo "$line" | grep -q '\-t '; then
      fail "read command without timeout: $line"
    fi
  done < "$REVIEW_CMD"
}
