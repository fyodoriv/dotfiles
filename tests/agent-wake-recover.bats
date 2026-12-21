#!/usr/bin/env bats
# Tests for bin/dotfiles-agent-wake-recover

WAKE_BIN="$BATS_TEST_DIRNAME/../bin/dotfiles-agent-wake-recover"

@test "dotfiles-agent-wake-recover exists and is executable" {
  [ -x "$WAKE_BIN" ]
}

@test "dotfiles-agent-wake-recover valid bash syntax" {
  run bash -n "$WAKE_BIN"
  [ "$status" -eq 0 ]
}

@test "dotfiles-agent-wake-recover supports --dry-run and --quiet" {
  grep -q '\-\-dry-run' "$WAKE_BIN"
  grep -q '\-\-quiet' "$WAKE_BIN"
}

@test "dotfiles-agent-wake-recover invokes heal-stuck-agents --fix --quiet" {
  grep -q 'dotfiles-heal-stuck-agents' "$WAKE_BIN"
  grep -q '\-\-fix' "$WAKE_BIN"
  grep -q '\-\-quiet' "$WAKE_BIN"
}

@test "dotfiles-agent-wake-recover never kickstarts network-resilience or keep-awake (#1389)" {
  run bash -c "grep -vE '^[[:space:]]*#' '$WAKE_BIN' | grep -q 'kickstart'"
  [ "$status" -eq 1 ]
  run grep -q 'keepawake' "$WAKE_BIN"
  [ "$status" -eq 1 ]
  run grep -q 'network-resilience' "$WAKE_BIN"
  [ "$status" -eq 1 ]
}

@test "wakeup runs network-watchdog --quiet directly once per wake" {
  local wakeup="$BATS_TEST_DIRNAME/../home/wakeup"
  [ "$(grep -c '^network-watchdog --quiet &$' "$wakeup")" -eq 1 ]
  [ "$(grep -c '^dotfiles-agent-wake-recover --quiet &$' "$wakeup")" -eq 1 ]
  run grep -q 'launchctl' "$wakeup"
  [ "$status" -eq 1 ]
}

@test "dotfiles-agent-wake-recover verifies CDP LaunchAgent labels" {
  grep -q 'com.dotfiles.agent-browser-chrome' "$WAKE_BIN"
  run grep -q 'com.dotfiles.tooling-chrome' "$WAKE_BIN"
  [ "$status" -eq 1 ]
}

@test "dotfiles-agent-wake-recover does not run agentbrew status" {
  run grep -q 'agentbrew status' "$WAKE_BIN"
  [ "$status" -eq 1 ]
}

@test "dotfiles-agent-wake-recover --dry-run exits 0" {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME/.local/share/dotfiles/logs"
  run bash "$WAKE_BIN" --dry-run
  rm -rf "$TEST_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]
  [[ "$output" != *"kickstart"* ]]
}

@test "wake recovery makes zero launchctl kickstarts and reaches CDP check within 20 seconds" {
  export HOME="$BATS_TEST_TMPDIR/home" HEAL_SKIP_PS=1
  mkdir -p "$HOME/bin"
  cat > "$HOME/bin/launchctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$HOME/launchctl.log"
if [ "$1" = kickstart ] || [ "$1" = start ]; then
  exec sleep 60
fi
if [ "$1" = print ]; then
  exit 0
fi
STUB
  chmod +x "$HOME/bin/launchctl"
  export PATH="$HOME/bin:$PATH"

  run timeout 20 bash "$WAKE_BIN" --quiet
  [ "$status" -eq 0 ]
  if [ -f "$HOME/launchctl.log" ]; then
    run grep -Eq '^(kickstart|start) ' "$HOME/launchctl.log"
    [ "$status" -eq 1 ]
  fi
  log="$HOME/.local/share/dotfiles/logs/agent-wake-recover.log"
  grep -Fq 'ok: com.dotfiles.agent-browser-chrome loaded' "$log"
  grep -Fq 'wake-recover complete' "$log"
}
