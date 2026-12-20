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
  case "\$2" in
    501) printf '/usr/bin/caffeinate -ims -w 777\n' ;;
    502) printf '/usr/bin/caffeinate -ims -w 888\n' ;;
    503) printf '/usr/bin/caffeinate -i -t 300\n' ;;
  esac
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
  chmod +x "$TEST_DIR/bin/launchctl" "$TEST_DIR/bin/osascript"
}

@test "--check reports remaining manager state without changing anything" {
  stub_ps_with_pids
  stub_launchctl_and_osascript true
  printf '501\t777\t/usr/bin/caffeinate\n' > "$STATE_DIR/agent-keepawake-caffeinate.tsv"
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  plist com.dotfiles.agent-keepawake

  run bash "$RETIRE" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"remaining: manager caffeinate pid 501"* ]]
  [[ "$output" == *"remaining: manager-owned Amphetamine session marker"* ]]
  [[ "$output" == *"remaining: com.dotfiles.agent-keepawake"* ]]
  [ -f "$STATE_DIR/agent-keepawake-caffeinate.tsv" ]
  [ -f "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  if grep -Eq '^(launchctl bootout|osascript .*end session)' "$CALL_LOG"; then
    echo "--check mutated state" >&2
    return 1
  fi
}

@test "retirement stops only the recorded manager caffeinate child, never user caffeinate" {
  stub_ps_with_pids
  stub_launchctl_and_osascript false
  printf '501\t777\t/usr/bin/caffeinate\n' > "$STATE_DIR/agent-keepawake-caffeinate.tsv"

  run bash -c '
    kill() {
      if [ "${1:-}" = -0 ]; then
        case "${2:-}" in 501|502|503) return 0 ;; *) return 1 ;; esac
      fi
      echo "kill $*" >> "$CALL_LOG"
      return 0
    }
    export -f kill
    source "'"$RETIRE"'"
  '
  [ "$status" -eq 0 ]
  grep -qx 'kill 501' "$CALL_LOG"
  ! grep -q 'kill 502' "$CALL_LOG"
  ! grep -q 'kill 503' "$CALL_LOG"
  [ ! -e "$STATE_DIR/agent-keepawake-caffeinate.tsv" ]
}

@test "retirement leaves a user-started Amphetamine session (no marker) alone" {
  stub_launchctl_and_osascript true
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  if grep -q '^osascript ' "$CALL_LOG"; then
    echo "touched Amphetamine without an owner marker" >&2
    return 1
  fi
}

@test "retirement ends the manager-owned Amphetamine session and unloads retired jobs" {
  stub_launchctl_and_osascript true
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"
  printf 'stale\n' > "$STATE_DIR/agent-keepawake-amphetamine-error"
  plist com.dotfiles.agent-keepawake
  plist com.dotfiles.cascade-caffeinate

  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ended manager-owned Amphetamine session"* ]]
  grep -q 'end session' "$CALL_LOG"
  grep -q 'launchctl bootout gui/'"$UID"'/com.dotfiles.agent-keepawake' "$CALL_LOG"
  grep -q 'launchctl bootout gui/'"$UID"'/com.dotfiles.cascade-caffeinate' "$CALL_LOG"
  [ ! -e "$AGENTS/com.dotfiles.agent-keepawake.plist" ]
  [ ! -e "$AGENTS/com.dotfiles.cascade-caffeinate.plist" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-error" ]

  run bash "$RETIRE" --check
  [ "$status" -eq 0 ]
}

@test "retirement never launches Amphetamine when it is not running" {
  stub_launchctl_and_osascript true
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/bin/pgrep"
  chmod +x "$TEST_DIR/bin/pgrep"
  printf 'owner=dotfiles-agent-keepawake\nclosed_display=enabled\n' > "$STATE_DIR/agent-keepawake-amphetamine-owner"

  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ ! -e "$STATE_DIR/agent-keepawake-amphetamine-owner" ]
  if grep -q '^osascript ' "$CALL_LOG"; then
    echo "launched Amphetamine while it was not running" >&2
    return 1
  fi
}

@test "sleepwatcher and keep_awake_tools remain intact after retirement" {
  stub_launchctl_and_osascript false
  plist com.dotfiles.sleepwatcher
  run bash "$RETIRE"
  [ "$status" -eq 0 ]
  [ -f "$AGENTS/com.dotfiles.sleepwatcher.plist" ]
  ! grep -q 'sleepwatcher' "$CALL_LOG"
  ! grep -q 'pmset' "$CALL_LOG"
}

plist() {
  local label="$1"
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key><string>%s</string></dict></plist>\n' \
    "$label" > "$AGENTS/$label.plist"
}
