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
