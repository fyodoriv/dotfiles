#!/usr/bin/env bats
# private_dot_agent-browser/executable_ensure-chrome.sh with stubbed curl,
# launchctl and sleep: no real Chrome or LaunchAgent is touched.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export DOTFILES_DIR="$TEST_DIR/no-dotfiles"
  export CALLS="$TEST_DIR/launchctl.log"
  export ASKS="$TEST_DIR/asks"
  SCRIPT="$BATS_TEST_DIRNAME/../private_dot_agent-browser/executable_ensure-chrome.sh"
  mkdir -p "$HOME/Library/LaunchAgents" "$TEST_DIR/bin"
  : > "$HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  : > "$CALLS"
  : > "$ASKS"
  # The port answers from question number ANSWER_FROM on.
  cat > "$TEST_DIR/bin/curl" <<'STUB'
#!/bin/bash
echo ask >> "$ASKS"
[ "$(wc -l < "$ASKS")" -ge "${ANSWER_FROM:-1}" ]
STUB
  cat > "$TEST_DIR/bin/launchctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$CALLS"
STUB
  printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/bin/sleep"
  chmod +x "$TEST_DIR/bin/curl" "$TEST_DIR/bin/launchctl" "$TEST_DIR/bin/sleep"
  export PATH="$TEST_DIR/bin:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "ensure-chrome: one slow answer does not touch the LaunchAgent" {
  ANSWER_FROM=2 run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already running"* ]]
  [ ! -s "$CALLS" ]
}

@test "ensure-chrome: a silent port starts the job and never uses kickstart -k" {
  ANSWER_FROM=1000 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  grep -q '^kickstart gui/' "$CALLS"
  run grep -e '-k ' "$CALLS"
  [ "$status" -eq 1 ]
}
