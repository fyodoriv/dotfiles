#!/usr/bin/env bats
# bin/dotfiles-guard-limits: agents propose agent-usage-guard limits; only the
# owner approves them (owner request 2026-11-29).

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME/.claude" "$HOME/.local/bin"
  touch "$HOME/.local/bin/claude"
  CMD="$REPO_ROOT/bin/dotfiles-guard-limits"
  ENV_SCRIPT="$REPO_ROOT/.chezmoiscripts/run_after_claude-settings-env.sh"
  LIMITS="$HOME/.config/dotfiles/guard-limits.env"
  LOG="$HOME/.local/state/dotfiles/guard-limits.log"
  SETTINGS="$HOME/.claude/settings.json"
  # Give the terminal tests a known parent, independent of the test runner.
  cat > "$TEST_DIR/ps" <<'SH'
#!/bin/sh
case "$2:$4" in
  ppid=:99999999) echo 1 ;;
  comm=:99999999) echo "$TEST_PARENT" ;;
  ppid=:*) echo 99999999 ;;
  comm=:*) echo bash ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$TEST_DIR/ps"
  export PATH="$TEST_DIR:$PATH" TEST_PARENT=zsh
  export DOTFILES_GUARD_LIMITS_NO_DIALOG=1
  unset AGENT_PUBLIC_WRITE_GUARD DEVIN_SESSION_ID CLAUDE_CODE_SSE_PORT CLAUDECODE \
    CLAUDE_CODE_ENTRYPOINT CODEX_AGENT CODEX_SANDBOX OPENCODE
}

teardown() { rm -rf "$TEST_DIR"; }

# in_tty <answer> <command...>: runs the command on a fake terminal (a pty is
# its stdin and controlling terminal) and types <answer> and Return into it.
in_tty() {
  python3 - "$@" <<'PY'
import os, pty, sys, time
answer = sys.argv[1].encode() + b"\n"
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
out = b""
sent = False
deadline = time.time() + 60
while time.time() < deadline:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    if not sent and b'Type "approve"' in out:
        os.write(fd, answer)
        sent = True
_, status = os.waitpid(pid, 0)
sys.stdout.write(out.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(status))
PY
}

@test "show lists each limit with its default and 4x ceiling" {
  run bash "$CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"AGENT_GUARD_AGENT_MAX"*"10"*"10"*"40"*"default"* ]]
  [[ "$output" == *"AGENT_GUARD_AGENT_TOKENS_MAX"*"25000000"*"100000000"* ]]
  [[ "$output" == *"AGENT_GUARD_ROLLING_MAX"*"40"*"160"* ]]
}

@test "set without a terminal refuses, changes nothing, and logs it" {
  echo '{"env":{}}' > "$SETTINGS"
  cp "$SETTINGS" "$TEST_DIR/before"
  run bash "$CMD" set AGENT_GUARD_AGENT_MAX 20 < /dev/null
  [ "$status" -eq 3 ]
  [[ "$output" == *"No owner approval"* ]]
  [[ "$output" == *"dotfiles guard-limits set AGENT_GUARD_AGENT_MAX 20"* ]]
  [ ! -e "$LIMITS" ]
  cmp "$TEST_DIR/before" "$SETTINGS"
  grep -q 'decision=proposed changes=AGENT_GUARD_AGENT_MAX:10>20$' "$LOG"
  grep -q 'decision=refused-no-approver changes=AGENT_GUARD_AGENT_MAX:10>20$' "$LOG"
}

# Replace the fixed osascript path only in an isolated copy of the command.
run_dialog() {
  mkdir -p "$TEST_DIR/bin"
  ln -s "$REPO_ROOT/.chezmoiscripts" "$TEST_DIR/.chezmoiscripts"
  sed 's|^OSASCRIPT=/usr/bin/osascript$|OSASCRIPT="$HOME/osascript"|' "$CMD" > "$TEST_DIR/bin/guard"
  grep -qx 'OSASCRIPT="$HOME/osascript"' "$TEST_DIR/bin/guard"
  printf '#!/bin/bash\necho %s\n' "$1" > "$HOME/osascript"
  chmod +x "$HOME/osascript"
  run env CI= DOTFILES_GUARD_LIMITS_NO_DIALOG=0 bash "$TEST_DIR/bin/guard" set AGENT_GUARD_AGENT_MAX 20 < /dev/null
}

@test "a dialog timeout refuses the change without logging an owner denial" {
  run_dialog timeout
  [ "$status" -eq 1 ]
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
  [ "$(grep -c 'decision=refused-timeout ' "$LOG")" -eq 1 ]
  ! grep -q 'decision=denied-dialog ' "$LOG"
}

@test "an explicit dialog denial still logs denied-dialog" {
  run_dialog Deny
  [ "$status" -eq 1 ]
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
  grep -q 'decision=denied-dialog ' "$LOG"
}

@test "--yes, --force and --approve are refused as approval" {
  for flag in --yes -y --force --approve; do
    run bash "$CMD" set AGENT_GUARD_AGENT_MAX 20 "$flag" < /dev/null
    [ "$status" -eq 2 ]
    [[ "$output" == *"not accepted"* ]]
  done
  [ ! -e "$LIMITS" ]
}

@test "the owner approves at a terminal: values saved and written to settings.json" {
  echo '{"model":"m","env":{"FOO":"bar"}}' > "$SETTINGS"
  run in_tty approve bash "$CMD" set AGENT_GUARD_AGENT_MAX 20 AGENT_GUARD_AGENT_TOKENS_MAX 50000000 AGENT_GUARD_ROLLING_MAX 80
  [ "$status" -eq 0 ]
  [[ "$output" == *"Approved"* ]]
  grep -qx 'AGENT_GUARD_AGENT_MAX=20' "$LIMITS"
  grep -qx 'AGENT_GUARD_AGENT_TOKENS_MAX=50000000' "$LIMITS"
  grep -qx 'AGENT_GUARD_ROLLING_MAX=80' "$LIMITS"
  ! grep -q 'AGENT_GUARD_DEPTH_MAX' "$LIMITS" || false
  [ "$(stat -f '%Lp' "$LIMITS" 2>/dev/null || stat -c '%a' "$LIMITS")" = "600" ]
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_MAX' "$SETTINGS")" = "20" ]
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_TOKENS_MAX' "$SETTINGS")" = "50000000" ]
  [ "$(jq -r '.env.AGENT_GUARD_ROLLING_MAX' "$SETTINGS")" = "80" ]
  [ "$(jq -r '.env.FOO' "$SETTINGS")" = "bar" ]
  grep -q 'decision=approved-tty' "$LOG"
}

@test "any answer other than approve at the terminal changes nothing" {
  run in_tty y bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 1 ]
  [[ "$output" == *"Not approved"* ]]
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
  grep -q 'decision=denied-tty' "$LOG"
}

@test "an agent shell gets no terminal approval, even on a terminal" {
  run in_tty approve env CLAUDECODE=1 bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 3 ]
  [[ "$output" == *"CLAUDECODE is set"* ]]
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
}

@test "an agent ancestor blocks approval even when the terminal answers approve" {
  export TEST_PARENT=/opt/bin/codex
  run in_tty approve bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 3 ]
  [[ "$output" == *"it runs under an agent (codex)"* ]]
  [[ "$output" != *'Type "approve"'* ]]
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
  grep -q 'decision=refused-no-approver ' "$LOG"
}

@test "an unreadable process tree blocks terminal approval" {
  export TEST_PARENT=""
  run in_tty approve bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 3 ]
  [[ "$output" == *"the process tree cannot be read"* ]]
  [[ "$output" != *'Type "approve"'* ]]
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
  grep -q 'decision=refused-no-approver ' "$LOG"
}

# The real command pins an absolute path. Replace it only in a scratch copy
# and verify the substitution before enabling dialogs, even on macOS.
stub_dialog() {
  mkdir -p "$TEST_DIR/bin" "$TEST_DIR/.chezmoiscripts"
  cp "$ENV_SCRIPT" "$TEST_DIR/.chezmoiscripts/"
  sed 's|^OSASCRIPT=/usr/bin/osascript$|OSASCRIPT="$DOTFILES_DIR/bin/osascript"|' "$CMD" > "$TEST_DIR/bin/dotfiles-guard-limits"
  CMD="$TEST_DIR/bin/dotfiles-guard-limits"
  grep -Fxq 'OSASCRIPT="$DOTFILES_DIR/bin/osascript"' "$CMD"
  cat > "$TEST_DIR/bin/osascript" <<'SH'
#!/bin/sh
echo "$DIALOG_REPLY"
exit "$DIALOG_STATUS"
SH
  chmod +x "$TEST_DIR/bin/osascript"
  unset CI DOTFILES_GUARD_LIMITS_NO_DIALOG
  export CLAUDECODE=1
}

@test "Approve in the dialog saves an agent proposal" {
  stub_dialog
  run env DIALOG_REPLY=Approve DIALOG_STATUS=0 bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 0 ]
  grep -q 'decision=approved-dialog ' "$LOG"
  grep -qx 'AGENT_GUARD_AGENT_MAX=20' "$LIMITS"
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_MAX' "$SETTINGS")" = 20 ]
}

@test "dialog denial, timeout and cancellation all leave settings unchanged" {
  stub_dialog
  for reply in Deny timeout 'User canceled. (-128)'; do
    rc=0
    if [[ "$reply" == *-128* ]]; then rc=1; fi
    run env DIALOG_REPLY="$reply" DIALOG_STATUS="$rc" bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
    [ "$status" -eq 1 ]
    expected=denied-dialog
    if [ "$reply" = timeout ]; then expected=refused-timeout; fi
    [[ "$(tail -1 "$LOG")" == *"decision=$expected "* ]]
    [ ! -e "$LIMITS" ]
    [ ! -e "$SETTINGS" ]
  done
}

@test "a failed dialog cannot approve even if it prints Approve" {
  stub_dialog
  run env DIALOG_REPLY=Approve DIALOG_STATUS=1 bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 3 ]
  grep -q 'decision=refused-no-approver ' "$LOG"
  [ ! -e "$LIMITS" ]
  [ ! -e "$SETTINGS" ]
}

@test "a value above the ceiling is refused before anyone is asked" {
  run in_tty approve bash "$CMD" set AGENT_GUARD_AGENT_MAX 41
  [ "$status" -eq 2 ]
  [[ "$output" == *"above its hard ceiling 40"* ]]
  [[ "$output" != *"Type \"approve\""* ]]
  [ ! -e "$LIMITS" ]
  grep -q 'decision=refused-ceiling changes=AGENT_GUARD_AGENT_MAX:10>41$' "$LOG"
}

@test "unknown keys and non-numbers are refused" {
  run bash "$CMD" set AGENT_GUARD_LIMIT_DENY_PERCENT 99 < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown key"* ]]
  run bash "$CMD" set AGENT_GUARD_AGENT_MAX 0 < /dev/null
  [ "$status" -eq 2 ]
  run bash "$CMD" set AGENT_GUARD_AGENT_MAX '20;rm' < /dev/null
  [ "$status" -eq 2 ]
  [ ! -e "$LIMITS" ]
}

@test "the env script ignores a hand-edited value above the ceiling" {
  mkdir -p "$(dirname "$LIMITS")"
  printf 'AGENT_GUARD_AGENT_MAX=999\nAGENT_GUARD_ROLLING_MAX=80\nAGENT_GUARD_DEPTH_MAX=x\n' > "$LIMITS"
  run bash "$ENV_SCRIPT" --print-desired
  [ "$(printf '%s' "$output" | jq -r '.AGENT_GUARD_AGENT_MAX')" = "10" ]
  [ "$(printf '%s' "$output" | jq -r '.AGENT_GUARD_ROLLING_MAX')" = "80" ]
  [ "$(printf '%s' "$output" | jq -r '.AGENT_GUARD_DEPTH_MAX')" = "2" ]
  run bash "$CMD"
  [[ "$output" == *"AGENT_GUARD_AGENT_MAX"*"ignored"* ]]
  [[ "$output" == *"AGENT_GUARD_ROLLING_MAX"*"approved"* ]]
}

env_pins_verdict() {
  local DOTFILES_DIR="$REPO_ROOT"
  check() {
    [ "$1" = claude.env_pins ] || return 0
    if eval "$3"; then echo pass; else echo fail; fi
  }
  check_advisory() { :; }
  source "$REPO_ROOT/modules/claude/doctor.sh"
}

# The real claude.guard_limits_approved check: pass, or warn (advisory).
approved_verdict() {
  local DOTFILES_DIR="$REPO_ROOT"
  check() { :; }
  check_advisory() {
    [ "$1" = claude.guard_limits_approved ] || return 0
    if eval "$3" >/dev/null 2>&1; then echo pass; else echo warn; fi
  }
  source "$REPO_ROOT/modules/claude/doctor.sh"
}

@test "check: a hand edit warns in the doctor, naming the key and both values" {
  mkdir -p "$(dirname "$LIMITS")"
  printf 'AGENT_GUARD_AGENT_MAX=40\n' > "$LIMITS"
  run bash "$CMD" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"changed without owner approval"* ]]
  [[ "$output" == *"AGENT_GUARD_AGENT_MAX: file 40, approved 10"* ]]
  [ "$(approved_verdict)" = warn ]
}

@test "check: a proposal, refusal or denial does not count as approval" {
  mkdir -p "$(dirname "$LIMITS")" "$(dirname "$LOG")"
  run bash "$CMD" set AGENT_GUARD_AGENT_MAX 20 < /dev/null
  [ "$status" -eq 3 ]
  printf '2026-12-16T00:00:00Z id=1 decision=denied-dialog changes=AGENT_GUARD_AGENT_MAX:10>20\n' >> "$LOG"
  printf 'AGENT_GUARD_AGENT_MAX=20\n' > "$LIMITS"
  run bash "$CMD" check
  [ "$status" -eq 1 ]
  [ "$(approved_verdict)" = warn ]
}

@test "check: an approved change passes, and drift after it warns" {
  echo '{"env":{}}' > "$SETTINGS"
  run in_tty approve bash "$CMD" set AGENT_GUARD_AGENT_MAX 20 AGENT_GUARD_ROLLING_MAX 80
  [ "$status" -eq 0 ]
  run bash "$CMD" check
  [ "$status" -eq 0 ]
  [[ "$output" == *"matches the approved log"* ]]
  [ "$(approved_verdict)" = pass ]
  run in_tty approve bash "$CMD" set AGENT_GUARD_ROLLING_MAX 40
  [ "$status" -eq 0 ]
  ! grep -q ROLLING "$LIMITS" || false
  [ "$(approved_verdict)" = pass ]
  printf 'AGENT_GUARD_AGENT_MAX=20\nAGENT_GUARD_ROLLING_MAX=160\n' > "$LIMITS"
  run bash "$CMD" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"AGENT_GUARD_ROLLING_MAX: file 160, approved 40"* ]]
  [[ "$output" != *"AGENT_GUARD_AGENT_MAX:"* ]]
  [ "$(approved_verdict)" = warn ]
}

@test "check: no file, or a file at the defaults, passes" {
  run bash "$CMD" check
  [ "$status" -eq 0 ]
  [ "$(approved_verdict)" = pass ]
  mkdir -p "$(dirname "$LIMITS")"
  printf '# comment\nAGENT_GUARD_DEPTH_MAX=2\n' > "$LIMITS"
  run bash "$CMD" check
  [ "$status" -eq 0 ]
}

@test "the doctor accepts the approved limit and rejects drift back to the default" {
  mkdir -p "$(dirname "$LIMITS")"
  printf 'AGENT_GUARD_AGENT_MAX=20\n' > "$LIMITS"
  bash "$ENV_SCRIPT"
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_MAX' "$SETTINGS")" = "20" ]
  [ "$(env_pins_verdict)" = pass ]
  jq '.env.AGENT_GUARD_AGENT_MAX = "10"' "$SETTINGS" > "$TEST_DIR/drift"
  mv "$TEST_DIR/drift" "$SETTINGS"
  [ "$(env_pins_verdict)" = fail ]
}

@test "dotfiles dispatches guard-limits" {
  grep -q '^  guard-limits)' "$REPO_ROOT/bin/dotfiles"
  grep -q 'guard-limits' "$REPO_ROOT/bin/dotfiles"
}

@test "set: an approval given while another dialog is open is kept" {
  stub_dialog
  cat > "$TEST_DIR/bin/osascript" <<'SH'
#!/bin/sh
# While the first dialog is open, a second proposal is made and approved.
if [ -z "${NESTED:-}" ]; then
  NESTED=1 bash "$GUARD" set AGENT_GUARD_ROLLING_MAX 80 </dev/null >/dev/null 2>&1 || exit 1
fi
echo Approve
SH
  run env GUARD="$CMD" bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 0 ]
  grep -qx 'AGENT_GUARD_AGENT_MAX=20' "$LIMITS"
  grep -qx 'AGENT_GUARD_ROLLING_MAX=80' "$LIMITS"
  [ "$(jq -r '.env.AGENT_GUARD_ROLLING_MAX' "$SETTINGS")" = 80 ]
  run bash "$CMD" check
  [ "$status" -eq 0 ]
}

@test "set: an approval keeps its limit when the table changes during the dialog" {
  stub_dialog
  cat > "$TEST_DIR/bin/osascript" <<'SH'
#!/bin/sh
# An update adds a limit at the top of the table while the dialog is open.
env_script="$(dirname "$0")/../.chezmoiscripts/run_after_claude-settings-env.sh"
awk '{ sub(/^GUARD_LIMITS_TABLE=\047/, "&AGENT_GUARD_NEW_MAX 5 20\n"); print }' \
  "$env_script" > "$env_script.new" && mv "$env_script.new" "$env_script"
echo Approve
SH
  run bash "$CMD" set AGENT_GUARD_AGENT_MAX 20
  [ "$status" -eq 0 ]
  grep -q 'AGENT_GUARD_NEW_MAX 5 20$' "$TEST_DIR/.chezmoiscripts/run_after_claude-settings-env.sh"
  grep -qx 'AGENT_GUARD_AGENT_MAX=20' "$LIMITS"
  [ "$(grep -c '^AGENT_GUARD_NEW_MAX=' "$LIMITS")" -eq 0 ]
}
