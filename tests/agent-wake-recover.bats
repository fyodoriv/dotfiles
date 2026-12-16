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

@test "dotfiles-agent-wake-recover kicks network-resilience and agent-keepawake" {
  grep -q 'dotfiles_heal_kickstart_network_resilience' "$WAKE_BIN"
  grep -q 'dotfiles_agent_kickstart_keepawake_agent' "$WAKE_BIN"
}

@test "dotfiles-agent-wake-recover verifies CDP LaunchAgent labels" {
  grep -q 'com.dotfiles.agent-browser-chrome' "$WAKE_BIN"
  ! grep -q 'com.dotfiles.tooling-chrome' "$WAKE_BIN"
}

@test "dotfiles-agent-wake-recover does not run agentbrew status" {
  ! grep -q 'agentbrew status' "$WAKE_BIN"
}

@test "dotfiles-agent-wake-recover --dry-run exits 0" {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME/.local/share/dotfiles/logs"
  run bash "$WAKE_BIN" --dry-run
  rm -rf "$TEST_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]
}

@test "wake recovery reaches CDP within 20 seconds when both kickstarts hang" {
  export HOME="$BATS_TEST_TMPDIR/home" HEAL_SKIP_PS=1
  mkdir -p "$HOME/bin"
  cat > "$HOME/bin/launchctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$HOME/launchctl.log"
if [ "$1" = kickstart ]; then
  exec sleep 60
fi
STUB
  chmod +x "$HOME/bin/launchctl"
  export PATH="$HOME/bin:$PATH"

  run timeout 20 bash "$WAKE_BIN" --quiet
  [ "$status" -eq 0 ]
  for job in network-resilience agent-keepawake; do
    grep -Fxq "kickstart -k gui/$(id -u)/com.dotfiles.$job" "$HOME/launchctl.log"
    grep -Fxq "start com.dotfiles.$job" "$HOME/launchctl.log"
  done
  log="$HOME/.local/share/dotfiles/logs/agent-wake-recover.log"
  grep -Fq 'ok: com.dotfiles.agent-browser-chrome loaded' "$log"
  grep -Fq 'wake-recover complete' "$log"
}
