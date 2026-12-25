#!/usr/bin/env bats
# Each doctor check has a time limit, and the summary names failing checks (#1505).

REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME" "$TEST_DIR/extra/slow"
  export DOTFILES_DOCTOR_FIXTURE_DIR="$TEST_DIR/extra"
  export DOTFILES_CHECK_TIMEOUT=2
  # `! sleep` looks true when the watchdog kills the sleep.
  cat > "$TEST_DIR/extra/slow/doctor.sh" <<'EOF'
hangs() { sleep 60; }
check "slow.hangs" "hanging check" "hangs" "touch '$HOME/fix-ran'"
check "slow.negated" "negated hanging check" "! sleep 60" ""
check_advisory "slow.advisory" "hanging advisory" "sleep 60 | cat"
check "slow.after" "check after the hangs" "true" ""
EOF
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "timeout: hanging checks end, fail or warn, and run no fix" {
  SECONDS=0
  run "$REPO_ROOT/bin/dotfiles-doctor" --module slow --fix
  [ "$SECONDS" -lt 30 ]
  [ "$status" -eq 1 ]
  [[ "$output" == *"hanging check (timed out after 2s)"* ]]
  [[ "$output" == *"negated hanging check (timed out after 2s)"* ]]
  [[ "$output" == *"hanging advisory (timed out after 2s)"* ]]
  [[ "$output" == *"check after the hangs"* ]]
  [[ "$output" == *"Failing checks: slow.hangs slow.negated"* ]]
  [ ! -e "$HOME/fix-ran" ]
}

@test "timeout: DOTFILES_CHECK_TIMEOUT=0 turns the limit off" {
  printf 'check "slow.short" "three second check" "sleep 3" ""\n' > "$TEST_DIR/extra/slow/doctor.sh"
  DOTFILES_CHECK_TIMEOUT=0 run "$REPO_ROOT/bin/dotfiles-doctor" --module slow
  [ "$status" -eq 0 ]
  [[ "$output" != *"timed out"* ]]
}
