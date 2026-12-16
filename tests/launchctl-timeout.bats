#!/usr/bin/env bats
# Tests for lib/launchctl-timeout.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR"
  LAUNCHCTL_LOG="$TEST_DIR/launchctl.log"
  LIB="$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh"
  mkdir -p "$TEST_DIR/bin"
  cat > "$TEST_DIR/bin/launchctl" <<'LAUNCHCTL'
#!/bin/bash
echo "launchctl $*" >> "$LAUNCHCTL_LOG"
case "$1" in
  kickstart)
    if [ "${LAUNCHCTL_HANG:-0}" = "1" ]; then
      trap '' TERM
      echo "$$" > "$HOME/kickstart.pid"
      exec sleep 6
    fi
    exit 0
    ;;
esac
exit 0
LAUNCHCTL
  chmod +x "$TEST_DIR/bin/launchctl"
  export PATH="$TEST_DIR/bin:$PATH"
  warn() { echo "WARN: $*"; }
  export -f warn
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "launchagent_program_path reads ProgramArguments" {
  mkdir -p "$TEST_DIR/agents"
  cat > "$TEST_DIR/agents/job.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>ProgramArguments</key><array><string>/opt/bin/foo</string></array>
</dict></plist>
EOF
  source "$LIB"
  run launchagent_program_path "$TEST_DIR/agents/job.plist"
  [ "$status" -eq 0 ]
  [ "$output" = "/opt/bin/foo" ]
}

@test "launchctl_kickstart_with_timeout stops a client that ignores TERM" {
  source "$LIB"
  export LAUNCHCTL_HANG=1
  export LAUNCHCTL_LOG
  SECONDS=0
  run launchctl_kickstart_with_timeout "gui/501/com.example.job" 1
  [ "$SECONDS" -le 3 ]
  [[ "$output" == *"kickstart timed out after 1s"* ]]
  [ -s "$HOME/kickstart.pid" ]
  [ "$status" -eq 124 ]
  ! kill -0 "$(cat "$HOME/kickstart.pid")" 2>/dev/null
}
