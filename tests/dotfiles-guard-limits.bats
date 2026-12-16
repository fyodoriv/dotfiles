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
  # No dialog in tests: switching it off can only refuse. Clear agent markers
  # so the terminal path is reachable (CI runs outside an agent).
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
  ! grep -q 'AGENT_GUARD_DEPTH_MAX' "$LIMITS"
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

@test "the doctor check follows the approved values" {
  mkdir -p "$(dirname "$LIMITS")"
  printf 'AGENT_GUARD_AGENT_MAX=20\n' > "$LIMITS"
  bash "$ENV_SCRIPT"
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_MAX' "$SETTINGS")" = "20" ]
  want="$(bash "$ENV_SCRIPT" --print-desired)"
  jq -e --argjson want "$want" '(.env // {}) as $e | all($want | to_entries[]; $e[.key] == .value)' "$SETTINGS"
  grep -q 'guard-limits' "$REPO_ROOT/modules/claude/doctor.sh"
}

@test "dotfiles dispatches guard-limits" {
  grep -q '^  guard-limits)' "$REPO_ROOT/bin/dotfiles"
  grep -q 'guard-limits' "$REPO_ROOT/bin/dotfiles"
}
