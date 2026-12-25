#!/usr/bin/env bats
# Each doctor check has a time limit, and the summary names failing checks (#1505).

REPO_ROOT="$BATS_TEST_DIRNAME/.."

# A copy of the repo that chezmoi calls its source, so --fix really repairs.
setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" VERIFY_REPO="$TEST_DIR/repo"
  mkdir -p "$HOME" "$VERIFY_REPO/bin" "$VERIFY_REPO/modules/slow" "$TEST_DIR/bin"
  cp -R "$REPO_ROOT/lib" "$VERIFY_REPO/lib"
  cp "$REPO_ROOT/bin/dotfiles-doctor" "$VERIFY_REPO/bin/dotfiles-doctor"
  cat > "$TEST_DIR/bin/chezmoi" <<'STUB'
#!/bin/bash
case "$1" in
  source-path) printf '%s\n' "$VERIFY_REPO" ;;
  diff) exec sleep 60 ;;
  doctor) printf 'RESULT CHECK MESSAGE\n%s\n' "${CHEZMOI_DOCTOR_LINE:-ok version fine}" ;;
  *) exit 1 ;;
esac
STUB
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/bin/agentbrew"
  chmod +x "$TEST_DIR/bin/chezmoi" "$TEST_DIR/bin/agentbrew"
  export PATH="$TEST_DIR/bin:$PATH" DOTFILES_DOCTOR_NOTIFY=0 DOTFILES_CHECK_TIMEOUT=2
}

teardown() {
  rm -rf "$TEST_DIR"
}

module() {
  cat > "$VERIFY_REPO/modules/slow/doctor.sh"
}

doctor() {
  SECONDS=0
  run bash "$VERIFY_REPO/bin/dotfiles-doctor" "$@"
  [ "$SECONDS" -lt 30 ]
}

@test "timeout: hanging checks end, fail or warn, and run no fix" {
  # `! sleep` looks true when the watchdog kills the sleep.
  module <<'EOF'
hangs() { sleep 60; }
check "slow.hangs" "hanging check" "hangs" "touch '$HOME/fix-ran'"
check "slow.negated" "negated hanging check" "! sleep 60" ""
check_advisory "slow.advisory" "hanging advisory" "sleep 60 | cat"
check "slow.after" "check after the hangs" "true" ""
EOF
  doctor --module slow --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"hanging check (timed out after 2s)"* ]]
  [[ "$output" == *"negated hanging check (timed out after 2s)"* ]]
  [[ "$output" == *"hanging advisory (timed out after 2s)"* ]]
  [[ "$output" == *"check after the hangs"* ]]
  [[ "$output" == *"Failing checks: slow.hangs slow.negated"* ]]
  [ ! -e "$HOME/fix-ran" ]
}

@test "timeout: a grandchild that ignores TERM is killed" {
  module <<'EOF'
stubborn() {
  local out
  out="$(bash -c 'bash -c "trap \"\" TERM; exec sleep 60"; true')"
}
check "slow.stubborn" "stubborn check" "stubborn" ""
EOF
  doctor --module slow
  [[ "$output" == *"stubborn check (timed out after 2s)"* ]]
}

@test "timeout: a repair's verify and a managed-file check say timed out" {
  printf 'a\n' > "$TEST_DIR/source"
  printf 'b\n' > "$TEST_DIR/managed"
  module <<EOF
check "slow.verify" "slow verify" '[ -f "\$HOME/fixed" ] && sleep 60' 'touch "\$HOME/fixed"'
check_managed "slow.managed" "$TEST_DIR/source" "$TEST_DIR/managed"
EOF
  doctor --module slow --fix
  [ -e "$HOME/fixed" ]
  [[ "$output" == *"slow verify"*"fix ran but the check timed out after 2s"* ]]
  [[ "$output" == *"managed → dotfiles (timed out after 2s)"* ]]
  [[ "$output" != *"chezmoi diff failed"* ]]
}

@test "timeout: a limit of 08 is eight seconds" {
  module <<'EOF'
check "slow.octal" "octal limit" "sleep 60" ""
EOF
  DOTFILES_CHECK_TIMEOUT=08 doctor --module slow
  [[ "$output" == *"octal limit (timed out after 8s)"* ]]
}

@test "timeout: DOTFILES_CHECK_TIMEOUT=0 turns the limit off" {
  module <<'EOF'
check "slow.short" "three second check" "sleep 3" ""
EOF
  DOTFILES_CHECK_TIMEOUT=0 doctor --module slow
  [ "$status" -eq 0 ]
  [[ "$output" != *"timed out"* ]]
}

@test "summary: chezmoi and agentbrew failures are named too" {
  module <<'EOF'
check "slow.ok" "quick check" "true" ""
EOF
  export CHEZMOI_DOCTOR_LINE='error x-check broken'
  DOTFILES_CI=0 doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failing checks: "*"chezmoi.x-check"* ]]
  [[ "$output" == *"Failing checks: "*"agentbrew.status"* ]]
}
