#!/usr/bin/env bats
# Tests for bin/dotfiles-retire-keepawake (#1389): reconcile only the
# assertions the removed keep-awake manager owned; keep user protections.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
RETIRE="$REPO_ROOT/bin/dotfiles-retire-keepawake"

setup() {
  TEST_DIR="$(mktemp -d)"
  ORIG_HOME="$HOME"
  ORIG_PATH="$PATH"
  export HOME="$TEST_DIR/home"
  export STATE_DIR="$TEST_DIR/state/dotfiles"
  export AGENTS="$HOME/Library/LaunchAgents"
  mkdir -p "$STATE_DIR" "$AGENTS" "$TEST_DIR/bin" "$TEST_DIR/Amphetamine.app"
  export XDG_STATE_HOME="$TEST_DIR/state"
  export AMPHETAMINE_APP_PATH="$TEST_DIR/Amphetamine.app"
  export DOTFILES_RETIRE_OSASCRIPT="$TEST_DIR/bin/osascript"
  export DOTFILES_LAUNCHCTL="$TEST_DIR/bin/launchctl"
  export CALL_LOG="$TEST_DIR/calls.log"
  : > "$CALL_LOG"
  export PATH="$TEST_DIR/bin:$ORIG_PATH"
}

teardown() {
  export HOME="$ORIG_HOME"
  rm -rf "$TEST_DIR"
}

stub_ps_with_pids() {
  cat > "$TEST_DIR/bin/ps" <<EOF
#!/bin/bash
echo "ps \$*" >> "$CALL_LOG"
if [ "\$1" = -p ]; then
  printf '/usr/bin/caffeinate -ims -w 777\n'
  exit 0
fi
exec /bin/ps "$@"
EOF
  chmod +x "$TEST_DIR/bin/ps"
}

stub_launchctl_and_osascript() {
  local ampy_active="${1:-false}"
  cat > "$TEST_DIR/bin/launchctl" <<EOF
#!/bin/bash
echo "launchctl \$*" >> "$CALL_LOG"
case "\$1" in
  print) [ "\${2##*/}" = com.dotfiles.agent-keepawake ] && [ -f "$TEST_DIR/manager-loaded" ]; exit \$? ;;
  print-disabled) exit 1 ;;
  bootout) [ "\${2##*/}" != com.dotfiles.agent-keepawake ] || rm -f "$TEST_DIR/manager-loaded" ;;
esac
exit 0
EOF
  cat > "$TEST_DIR/bin/osascript" <<EOF
#!/bin/bash
echo "osascript \$*" >> "$CALL_LOG"
case "\$*" in
  *"session is active"*) printf '%s\n' "$ampy_active" ;;
  *"end session"*) printf 'ended\n' >> "$CALL_LOG" ;;
esac
exit 0
EOF
  printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/bin/pgrep"
  chmod +x "$TEST_DIR/bin/launchctl" "$TEST_DIR/bin/osascript" "$TEST_DIR/bin/pgrep"
}

@test "--check reports remaining manager state without changing anything" {
  stub_ps_with_pids
  stub_launchctl_and_osascript true
  touch "$TEST_DIR/manager-loaded"
  printf '%s\t777\t/usr/bin/caffeinate\n' "$$" > "$STATE_DIR/agent-keepawake-caffeinate.tsv"
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  plist com.dotfiles.agent-keepawake

  run bash "$RETIRE" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"remaining: manager caffeinate pid $$"* ]]
  [[ "$output" == *"remaining: manager-owned Amphetamine session marker"* ]]
  [[ "$output" == *"remaining: com.dotfiles.agent-keepawake"* ]]
  [ -f "$STATE_DIR/agent-keepawake-caffeinate.tsv" ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  if grep -Eq '^(launchctl bootout|osascript .*end session)' "$CALL_LOG"; then
    echo "--check mutated state" >&2
    return 1
  fi
}

write_kill_spy() {
  cat > "$TEST_DIR/kill-env.sh" <<'EOF'
kill() {
  if [ "${1:-}" = -0 ]; then
    builtin kill -0 "${2:-}" 2>/dev/null
    return $?
  fi
  echo "kill $*" >> "$CALL_LOG"
  return 0
}
EOF
}

@test "B2: an installed but unloaded manager with a stale marker leaves the user session alone" {
  stub_launchctl_and_osascript true
  plist com.dotfiles.agent-keepawake
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  run grep -q 'end session' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "a registered job and an old marker cannot identify a replacement session" {
  stub_launchctl_and_osascript true
  plist com.dotfiles.agent-keepawake
  touch "$TEST_DIR/manager-loaded"
  printf 'owner=dotfiles-agent-keepawake\nstarted_at=2026-12-20T00:00:00Z\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  run bash "$RETIRE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Review the session"* ]]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-retirement-pending" ]
  [ ! -e "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  run bash "$RETIRE" --keep-session
  [ "$status" -eq 0 ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-retirement-pending" ]
  run bash "$RETIRE" --check
  [ "$status" -eq 0 ]
  run grep -q 'end session' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "a failed Amphetamine session query stays pending across retries without ending a session" {
  stub_launchctl_and_osascript true
  plist com.dotfiles.agent-keepawake
  touch "$TEST_DIR/manager-loaded"
  cat > "$TEST_DIR/bin/osascript" <<'EOF'
#!/bin/bash
echo "osascript $*" >> "$CALL_LOG"
exit 1
EOF
  chmod +x "$TEST_DIR/bin/osascript"
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  run bash "$RETIRE"
  [ "$status" -eq 1 ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-retirement-pending" ]
  [ ! -e "$AGENTS/com.dotfiles.agent-keepawake.plist" ]

  stub_launchctl_and_osascript true
  run bash "$RETIRE"
  [ "$status" -eq 1 ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  run grep -q 'end session' "$CALL_LOG"
  [ "$status" -eq 1 ]

  stub_launchctl_and_osascript false
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-retirement-pending" ]
}

@test "a failed manager bootout leaves retirement eligible for an automatic retry" {
  stub_launchctl_and_osascript true
  plist com.dotfiles.agent-keepawake
  touch "$TEST_DIR/manager-loaded"
  printf 'owner=dotfiles-agent-keepawake\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  printf '#!/bin/bash\n[ "$1" = print ]\n' > "$TEST_DIR/bin/launchctl"
  chmod +x "$TEST_DIR/bin/launchctl"

  run bash "$RETIRE"
  [ "$status" -eq 1 ]
  [ -f "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-retirement-pending" ]
  [ ! -s "$CALL_LOG" ]

  stub_launchctl_and_osascript false
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  grep -q 'session is active' "$CALL_LOG"
  run grep -q 'end session' "$CALL_LOG"
  [ "$status" -eq 1 ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
}

@test "SF1: retirement boots out the manager before reconciling its children" {
  stub_ps_with_pids
  stub_launchctl_and_osascript true
  printf '%s\t777\t/usr/bin/caffeinate\n' "$$" > "$STATE_DIR/agent-keepawake-caffeinate.tsv"
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  plist com.dotfiles.agent-keepawake
  write_kill_spy
  BASH_ENV="$TEST_DIR/kill-env.sh" run bash "$RETIRE"
  [ "$status" -eq 0 ]
  local bootout_line kill_line
  bootout_line="$(grep -n 'launchctl bootout .*com.dotfiles.agent-keepawake' "$CALL_LOG" | head -1 | cut -d: -f1)"
  kill_line="$(grep -n '^kill ' "$CALL_LOG" | head -1 | cut -d: -f1)"
  [ -n "$bootout_line" ] && [ -n "$kill_line" ] && [ "$bootout_line" -lt "$kill_line" ]
}

@test "SF7: a recorded PID that now runs a different command is never killed" {
  stub_launchctl_and_osascript false
  printf '%s\t777\t/usr/bin/caffeinate\n' "$$" > "$STATE_DIR/agent-keepawake-caffeinate.tsv"
  cat > "$TEST_DIR/bin/ps" <<EOF
#!/bin/bash
if [ "\$1" = -p ]; then printf '/usr/bin/python3 -m http.server\n'; exit 0; fi
exec /bin/ps "\$@"
EOF
  chmod +x "$TEST_DIR/bin/ps"
  write_kill_spy
  BASH_ENV="$TEST_DIR/kill-env.sh" run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ ! -e "$STATE_DIR/agent-keepawake-caffeinate.tsv" ]
  run grep -q '^kill ' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "retirement stops only the recorded manager caffeinate child, never user caffeinate" {
  stub_ps_with_pids
  stub_launchctl_and_osascript false
  printf '%s\t777\t/usr/bin/caffeinate\n' "$$" > "$STATE_DIR/agent-keepawake-caffeinate.tsv"

  cat > "$TEST_DIR/kill-env.sh" <<'EOF'
kill() {
  if [ "${1:-}" = -0 ]; then
    builtin kill -0 "${2:-}" 2>/dev/null
    return $?
  fi
  echo "kill $*" >> "$CALL_LOG"
  return 0
}
EOF
  BASH_ENV="$TEST_DIR/kill-env.sh" run bash "$RETIRE"
  [ "$status" -eq 0 ]
  grep -qx "kill $$" "$CALL_LOG"
  [ "$(grep -c '^kill ' "$CALL_LOG")" -eq 1 ]
  [ ! -e "$STATE_DIR/agent-keepawake-caffeinate.tsv" ]
}

@test "retirement leaves a user-started Amphetamine session (no marker) alone" {
  stub_launchctl_and_osascript true
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  run grep -q '^osascript ' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "retirement leaves the job and plist alone if it cannot save a backup" {
  stub_launchctl_and_osascript true
  plist com.dotfiles.agent-keepawake
  mkdir -p "$HOME/.local/share/dotfiles"
  touch "$HOME/.local/share/dotfiles/retired-launchagents"

  run bash "$RETIRE"
  [ "$status" -eq 1 ]
  [ -f "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  run grep -q 'launchctl bootout' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "dry run describes the loaded manager without mutating its state" {
  stub_launchctl_and_osascript true
  touch "$TEST_DIR/manager-loaded"
  plist com.dotfiles.agent-keepawake
  printf 'owner=dotfiles-agent-keepawake\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"

  run bash "$RETIRE" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"an active Amphetamine session needs manual review"* ]]
  [ -f "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-retirement-pending" ]
  run grep -Eq '^(launchctl bootout|osascript )' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "retirement backs up both plists and clears the marker after session review" {
  stub_launchctl_and_osascript true
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  printf 'stale\n' > "$STATE_DIR/agent-keepawake-amphetamine-error"
  plist com.dotfiles.agent-keepawake
  plist com.dotfiles.cascade-caffeinate
  touch "$TEST_DIR/manager-loaded"
  cp "$AGENTS/com.dotfiles.agent-keepawake.plist" "$TEST_DIR/manager.plist"
  cp "$AGENTS/com.dotfiles.cascade-caffeinate.plist" "$TEST_DIR/cascade.plist"

  run bash "$RETIRE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Review the session"* ]]
  run grep -q 'end session' "$CALL_LOG"
  [ "$status" -eq 1 ]
  stub_launchctl_and_osascript false
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  grep -q 'launchctl bootout gui/'"$UID"'/com.dotfiles.agent-keepawake' "$CALL_LOG"
  grep -q 'launchctl bootout gui/'"$UID"'/com.dotfiles.cascade-caffeinate' "$CALL_LOG"
  [ ! -e "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  [ ! -e "$AGENTS/com.dotfiles.cascade-caffeinate.plist" ]
  local backups="$HOME/.local/share/dotfiles/retired-launchagents"
  cmp "$TEST_DIR/manager.plist" "$backups"/com.dotfiles.agent-keepawake.*/com.dotfiles.agent-keepawake.plist
  cmp "$TEST_DIR/cascade.plist" "$backups"/com.dotfiles.cascade-caffeinate.*/com.dotfiles.cascade-caffeinate.plist
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-error" ]

  run bash "$RETIRE" --check
  [ "$status" -eq 0 ]
}

@test "retirement never launches Amphetamine when it is not running" {
  stub_launchctl_and_osascript true
  plist com.dotfiles.agent-keepawake
  touch "$TEST_DIR/manager-loaded"
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/bin/pgrep"
  chmod +x "$TEST_DIR/bin/pgrep"
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"

  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  run grep -q '^osascript ' "$CALL_LOG"
  [ "$status" -eq 1 ]
}

@test "sleepwatcher and keep_awake_tools remain intact after retirement" {
  stub_launchctl_and_osascript false
  plist com.dotfiles.sleepwatcher
  touch "$STATE_DIR/agent-keepawake-caffeinate.tsv.tmp.2147483647" \
    "$STATE_DIR/agent-keepawake-caffeinate.tsv.tmp.$$"
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ -f "$AGENTS/com.dotfiles.sleepwatcher.plist" ]
  [ ! -e "$STATE_DIR/agent-keepawake-caffeinate.tsv.tmp.2147483647" ]
  [ -e "$STATE_DIR/agent-keepawake-caffeinate.tsv.tmp.$$" ]
  ! grep -q 'sleepwatcher' "$CALL_LOG" || false
  ! grep -q 'pmset' "$CALL_LOG"
}

plist() {
  local label="$1"
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>%s</string></dict></plist>\n' \
    "$label" > "$AGENTS/$label.plist"
}

@test "a retired keep-awake job does not boot itself out mid-run" {
  stub_launchctl_and_osascript true
  touch "$TEST_DIR/manager-loaded"
  plist com.dotfiles.agent-keepawake

  export DOTFILES_RELOAD_MARKER_DIR="$TEST_DIR/pending"
  DOTFILES_RELOAD_SELF_LABEL=com.dotfiles.agent-keepawake run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deferred removal of com.dotfiles.agent-keepawake"* ]]
  [ -f "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  [ -f "$TEST_DIR/manager-loaded" ]
  [ -f "$DOTFILES_RELOAD_MARKER_DIR/com.dotfiles.agent-keepawake" ]
  [ ! -s "$CALL_LOG" ]
}
