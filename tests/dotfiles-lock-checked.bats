#!/usr/bin/env bats

load test_helper

SCRIPT="$BATS_TEST_DIRNAME/../bin/dotfiles-lock-checked"

setup() {
  STUB_DIR="$BATS_TEST_TMPDIR/stubs"; mkdir -p "$STUB_DIR"
  COUNT="$STUB_DIR/count"
  : > "$COUNT"
}

teardown() {
  rm -rf "$STUB_DIR"
}

# stub_cmd <name> <body>: write an executable stub that logs each call.
stub_cmd() {
  printf '#!/bin/bash\necho x >> "%s"\n%s\n' "$COUNT" "$2" > "$STUB_DIR/$1"
  chmod +x "$STUB_DIR/$1"
}

@test "passes through a clean run with its exit code 0" {
  stub_cmd ok 'echo "applied 3 files"'
  run "$SCRIPT" --wait 0 -- "$STUB_DIR/ok"
  [ "$status" -eq 0 ]
  [[ "$output" == *"applied 3 files"* ]]
}

@test "keeps the exit code of a failed command without retry" {
  stub_cmd bad 'echo boom; exit 3'
  run "$SCRIPT" --wait 0 -- "$STUB_DIR/bad"
  [ "$status" -eq 3 ]
  [ "$(wc -l < "$COUNT" | tr -d ' ')" -eq 1 ]
}

@test "lock skip with exit 0 is reported as not applied" {
  stub_cmd skip 'echo "[lock] Skipping — locked by upgrade (pid 9) — fix: wait"; exit 0'
  run "$SCRIPT" --wait 0 --retries 2 -- "$STUB_DIR/skip"
  [ "$status" -eq 75 ]
  [[ "$output" == *"not applied"* ]]
  [ "$(wc -l < "$COUNT" | tr -d ' ')" -eq 3 ]
}

@test "lock timeout with exit 0 is reported as not applied" {
  stub_cmd tmo 'echo "[lock] Timed out after 120s — still locked by upgrade (pid 9)"'
  run "$SCRIPT" --wait 0 --retries 0 -- "$STUB_DIR/tmo"
  [ "$status" -eq 75 ]
  [[ "$output" == *"not applied"* ]]
}

@test "re-runs after a lock skip and succeeds when the lock frees" {
  stub_cmd flaky '[ "$(wc -l < "'"$COUNT"'")" -ge 2 ] && { echo done; exit 0; }; echo "[lock] Skipping — locked by upgrade"'
  run "$SCRIPT" --wait 0 --retries 3 -- "$STUB_DIR/flaky"
  [ "$status" -eq 0 ]
  [[ "$output" == *"done"* ]]
  [ "$(wc -l < "$COUNT" | tr -d ' ')" -eq 2 ]
}

@test "--log: lock skip without Summary means did not run" {
  printf '[lock] Skipping — locked by apply\n' > "$STUB_DIR/up.log"
  run "$SCRIPT" --log "$STUB_DIR/up.log"
  [ "$status" -eq 75 ]
  [[ "$output" == *"did not run"* ]]
}

@test "--log: a log with a Summary section ran" {
  printf 'lots\n── Summary ──\nBrew: OK\n' > "$STUB_DIR/up.log"
  run "$SCRIPT" --log "$STUB_DIR/up.log"
  [ "$status" -eq 0 ]
}

@test "--log: a missing log means did not run" {
  run "$SCRIPT" --log "$STUB_DIR/nope.log"
  [ "$status" -eq 75 ]
}

@test "usage error without a command" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
}

@test "a live lock overrides an old Summary until the next upgrade runs" {
  export HOME="$BATS_TEST_TMPDIR/home"
  export DOTFILES_LOCK="$HOME/.dotfiles.lock"
  local log="$HOME/.local/share/dotfiles/logs/dotfiles-upgrade.log"
  mkdir -p "$(dirname "$log")"
  printf '── Summary ──\n' > "$log"
  printf '%s\nsync\n' "$$" > "$DOTFILES_LOCK"
  stub_cmd topgrade 'exit 0'

  run env DOTFILES_UPGRADE_LOCK_WAIT=0 PATH="$STUB_DIR:/usr/bin:/bin" "$BATS_TEST_DIRNAME/../bin/dotfiles-upgrade" --yes < /dev/null
  [ "$status" -eq 75 ]
  [[ "$output" == *"[lock] Timed out"* ]]
  [ ! -s "$COUNT" ]
  grep -Fq '[lock] Skipping' "$log"
  run "$SCRIPT" --log "$log"
  [ "$status" -eq 75 ]
  [[ "$output" == *"lock-skipped"* ]]

  printf '── dotfiles-upgrade 2026-01-01 12:00 ──\n── Summary ──\n' >> "$log"
  run "$SCRIPT" --log "$log"
  [ "$status" -eq 0 ]
}

@test "--log: a new upgrade without a Summary cannot reuse an old Summary" {
  printf '── Summary ──\n── dotfiles-upgrade 2026-01-01 12:00 ──\n' > "$STUB_DIR/up.log"
  run "$SCRIPT" --log "$STUB_DIR/up.log"
  [ "$status" -eq 75 ]
}

@test "a live lock prevents doctor from reporting health or fixes" {
  export HOME="$BATS_TEST_TMPDIR/home"
  export DOTFILES_LOCK="$HOME/.dotfiles.lock"
  mkdir -p "$HOME"
  printf '%s\nsync\n' "$$" > "$DOTFILES_LOCK"
  local mode
  for mode in --quiet --fix; do
    run "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$mode"
    [ "$status" -eq 75 ]
    [[ "$output" == *"[lock] Skipping"* ]]
  done
}

@test "a weekly upgrade without a terminal waits for the sync to free the lock (#1697)" {
  export HOME="$BATS_TEST_TMPDIR/home"
  export DOTFILES_LOCK="$HOME/.dotfiles.lock"
  export DOTFILES_BREW_BOTTLE_AUDIT_PREFIXES="$HOME/Cellar"
  mkdir -p "$HOME"
  printf '%s\nsync\n' "$$" > "$DOTFILES_LOCK"
  stub_cmd topgrade 'exit 0'
  # The "sync" frees the lock after a moment.
  (sleep 3; rm -f "$DOTFILES_LOCK") 3>&- &

  run env PATH="$STUB_DIR:/usr/bin:/bin" "$BATS_TEST_DIRNAME/../bin/dotfiles-upgrade" --yes < /dev/null

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -s "$COUNT" ]
}
