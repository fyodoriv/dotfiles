#!/usr/bin/env bats
# Keep all sync operations inside a temporary tooling root.

load test_helper

# These jobs skip while a real-time app runs (lib/realtime-hold.sh); keep
# them running here even when a game is open on this Mac.
export DOTFILES_REALTIME_HOLD=0

SCRIPT="$BATS_TEST_DIRNAME/../bin/tooling-sync"

setup() {
  TEST_DIR="$(mktemp -d)"
  export XDG_DATA_HOME="$TEST_DIR/xdg"
  export TOOLING_ROOT="$TEST_DIR/tooling"
  log_file="$XDG_DATA_HOME/tooling-sync/sync.log"
  mkdir -p "$XDG_DATA_HOME/tooling-sync"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "tooling-sync --help prints usage and exits 0" {
  run "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"tooling-sync"* ]]
  [[ "$output" == *"--force"* ]]
  [[ "$output" == *"--dry-run"* ]]
  [[ "$output" == *"--help"* ]]
}

@test "tooling-sync -h is equivalent to --help" {
  run "$SCRIPT" -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"tooling-sync"* ]]
}

@test "tooling-sync rejects unknown arguments with exit 64" {
  run "$SCRIPT" --bogus
  [ "$status" -eq 64 ]
  [[ "$output" == *"unknown argument: --bogus"* ]]
}

@test "tooling-sync --dry-run leaves the stamp and log alone" {
  seq 5000 > "$log_file"
  run "$SCRIPT" --dry-run --force
  [ "$status" -eq 0 ]
  [ ! -f "$XDG_DATA_HOME/tooling-sync/last-run" ]
  [ "$(wc -l < "$log_file")" -eq 5000 ]
}

@test "tooling-sync without --force respects the rate-limit stamp" {
  mkdir -p "$XDG_DATA_HOME/tooling-sync"
  # Stamp = now (so rate limit not yet expired).
  date +%s > "$XDG_DATA_HOME/tooling-sync/last-run"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  # No log appended because we exited before the work loop.
  [ ! -s "$XDG_DATA_HOME/tooling-sync/sync.log" ]
}

@test "tooling-sync --force ignores the rate-limit stamp" {
  mkdir -p "$XDG_DATA_HOME/tooling-sync"
  date +%s > "$XDG_DATA_HOME/tooling-sync/last-run"
  # --force --dry-run together: bypasses rate limit AND skips real I/O.
  # Should print the dry-run header.
  run "$SCRIPT" --force --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"=== tooling-sync start (dry-run=1 force=1) ==="* ]]
}

@test "tooling-sync leaves staged work and dirty TASKS.md untouched" {
  export GIT_CONFIG_GLOBAL=/dev/null
  local repo="$TOOLING_ROOT/agentbrew" remote="$TEST_DIR/origin.git"
  git init -q -b main "$repo"
  git -C "$repo" config user.name Tester
  git -C "$repo" config user.email tester@example.com
  echo original > "$repo/TASKS.md"
  git -C "$repo" add -- TASKS.md
  git -C "$repo" commit -qm initial
  git clone -q --bare "$repo" "$remote"
  git -C "$repo" remote add origin "$remote"

  echo staged > "$repo/other.txt"
  git -C "$repo" add -- other.txt
  echo pending >> "$repo/TASKS.md"
  local before count
  before=$(git -C "$repo" rev-parse HEAD)
  count=$(git -C "$repo" rev-list --count HEAD)

  run "$SCRIPT" --force
  [ "$status" -eq 0 ]
  grep -Fq "OK   fetch  $repo" "$log_file"
  [ "$(git -C "$repo" rev-list --count HEAD)" -eq "$count" ]
  [ "$(git -C "$repo" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$remote" rev-parse main)" = "$before" ]
  [ "$(git -C "$repo" diff --cached --name-only)" = other.txt ]
  [ "$(git -C "$repo" diff --name-only)" = TASKS.md ]
  grep -qx pending "$repo/TASKS.md"
}

@test "tooling-sync writes the stamp on a real run (no --dry-run)" {
  rm -f "$XDG_DATA_HOME/tooling-sync/last-run"
  # Real run with --force so we don't depend on rate-limit state.
  run "$SCRIPT" --force
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/tooling-sync/last-run" ]
}

@test "tooling-sync help describes a clean fast-forward without publication" {
  run "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"fast-forward a clean checkout"* ]]
  [[ "$output" == *"remote unchanged"* ]]
  [[ "$output" != *"push"* ]]
}

@test "tooling-sync reports a failed fetch and retains the failure in the capped log" {
  mkdir -p "$TOOLING_ROOT/agentbrew/.git" "$TEST_DIR/bin"
  cat > "$TEST_DIR/bin/git" <<'EOF'
#!/bin/bash
case "$3" in
  branch) echo main ;;
  fetch) exit 1 ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$TEST_DIR/bin/git"
  export PATH="$TEST_DIR/bin:$PATH"
  seq 5000 > "$log_file"

  run "$SCRIPT" --force
  [ "$status" -eq 1 ]
  [ "$(wc -l < "$log_file")" -eq 1000 ]
  [[ "$(tail -n 1 "$log_file")" == *"FAIL fetch"* ]]
}

@test "tooling-sync keeps the newest 1000 lines after a successful run" {
  seq 5000 > "$log_file"
  run "$SCRIPT" --force
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$log_file")" -eq 1000 ]
  grep -qx 5000 "$log_file"
  [[ "$(tail -n 1 "$log_file")" == *"tooling-sync done"* ]]
}

# A local origin and an agentbrew clone of it, one commit each.
_commit() {
  git -C "$1" commit -q -m "$2" --only -- "$(_new_file "$1" "$2")"
}

_new_file() {
  echo "$2" > "$1/$2"
  git -C "$1" add -- "$2"
  echo "$2"
}

_clone_agentbrew() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.com
  export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.com
  git init -q -b main "$TEST_DIR/origin"
  _commit "$TEST_DIR/origin" first
  git clone -q "$TEST_DIR/origin" "$TOOLING_ROOT/agentbrew"
}

@test "tooling-sync reports a checkout that diverged from its remote (#1699)" {
  _clone_agentbrew
  _commit "$TEST_DIR/origin" theirs
  _commit "$TOOLING_ROOT/agentbrew" ours

  run "$SCRIPT" --force
  [ "$status" -eq 1 ]
  grep -q 'FAIL pull .*cannot fast-forward' "$log_file"
  ! grep -q 'diverged or no matching' "$log_file" || false
  ! grep -q '(ok)' "$log_file"
}

@test "tooling-sync reports a branch that the remote does not have (#1699)" {
  _clone_agentbrew
  git -C "$TOOLING_ROOT/agentbrew" switch -q -c local-only

  run "$SCRIPT" --force
  [ "$status" -eq 1 ]
  grep -q 'FAIL pull .*(local-only)' "$log_file"
}

@test "tooling-sync reports a checkout with no branch (#1699)" {
  _clone_agentbrew
  git -C "$TOOLING_ROOT/agentbrew" switch -q --detach

  run "$SCRIPT" --force
  [ "$status" -eq 1 ]
  grep -q 'FAIL pull .*no branch checked out' "$log_file"
}

@test "tooling-sync accepts a checkout that is ahead of its remote (#1699)" {
  _clone_agentbrew
  _commit "$TOOLING_ROOT/agentbrew" ours

  run "$SCRIPT" --force
  [ "$status" -eq 0 ]
  ! grep -q 'FAIL' "$log_file"
}

@test "tooling-sync stops before overwriting locally ignored notes (#1782)" {
  _clone_agentbrew
  local repo="$TOOLING_ROOT/agentbrew" before
  before=$(git -C "$repo" rev-parse HEAD)
  echo /notes.txt >> "$repo/.git/info/exclude"
  echo personal > "$repo/notes.txt"
  _commit "$TEST_DIR/origin" notes.txt

  run "$SCRIPT" --force
  [ "$(cat "$repo/notes.txt")" = personal ]
  [ "$(git -C "$repo" rev-parse HEAD)" = "$before" ]
  [ "$status" -eq 1 ]
  grep -Fq 'Sync stopped: incoming change would overwrite notes.txt' "$log_file"
}

@test "tooling-sync keeps an ignored directory when upstream adds a file there (#1782)" {
  _clone_agentbrew
  local repo="$TOOLING_ROOT/agentbrew" before
  before=$(git -C "$repo" rev-parse HEAD)
  echo /notes/ >> "$repo/.git/info/exclude"
  mkdir "$repo/notes"
  echo personal > "$repo/notes/local.txt"
  _commit "$TEST_DIR/origin" notes

  run "$SCRIPT" --force
  [ "$(cat "$repo/notes/local.txt")" = personal ]
  [ "$(git -C "$repo" rev-parse HEAD)" = "$before" ]
  [ "$status" -eq 1 ]
}

@test "tooling-sync fast-forwards past unrelated ignored notes (#1782)" {
  _clone_agentbrew
  local repo="$TOOLING_ROOT/agentbrew"
  echo /notes.txt >> "$repo/.git/info/exclude"
  echo personal > "$repo/notes.txt"
  _commit "$TEST_DIR/origin" unrelated

  run "$SCRIPT" --force
  [ "$status" -eq 0 ]
  [ "$(cat "$repo/notes.txt")" = personal ]
  [ "$(git -C "$repo" rev-parse HEAD)" = "$(git -C "$TEST_DIR/origin" rev-parse HEAD)" ]
  grep -Fq 'OK   pull' "$log_file"
}
