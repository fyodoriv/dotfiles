#!/usr/bin/env bats

load test_helper

stage_checkouts() {
  setup_distinct_dotfiles_checkouts "$HOME/apps/tooling/dotfiles" "$TEST_DIR/custom source"
  export CHEZMOI_SOURCE_DIR="$TEST_APPLIED_DOTFILES" DOTFILES_DIR="$TEST_DEV_DOTFILES"
  export CHEZMOI_WORKING_TREE="$TEST_DEV_DOTFILES" DOTFILES_ENDPOINT_HARDENING=1
  export JETBRAINS_APP_DIRS="$HOME/Applications" CALLS="$TEST_DIR/calls"
  mkdir -p "$JETBRAINS_APP_DIRS/WebStorm.app" "$TEST_DIR/tmp"
  touch "$CALLS"
  local root helper
  for root in "$TEST_DEV_DOTFILES" "$TEST_APPLIED_DOTFILES"; do
    mkdir -p "$root"/{bin,lib,agent-hooks,.chezmoiscripts}
    touch "$root/agent-hooks/native-dispatch.sh"
    echo 'agentbrew_locate() { return 1; }' > "$root/lib/agentbrew-locate.sh"
    for helper in bin/dotfiles-adhoc-sign-{jq,bottles,uv-pythons,endpoint-shims} \
      bin/dotfiles-disable-blocked-node-automation bin/jetbrains-install-plugins \
      .chezmoiscripts/run_at_login_endpoint-bootstrap.sh; do
      printf '%s\n' '#!/bin/sh' 'echo "$0" >> "$CALLS"' > "$root/$helper"
      chmod +x "$root/$helper"
    done
  done
  # End sync after recording its first helper. Never invoke a real agentbrew.
  mkdir -p "$HOME/.local/state/dotfiles"
  touch "$HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"
  export DOTFILES_ALLOW_BLOCKED_NODE_PUBLISHER=0
}

run_copy() {
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/$1.sh" "$TEST_DIR/tmp/script.sh"
  run /bin/bash "$TEST_DIR/tmp/script.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  cat "$CALLS"
  [[ "$(<"$CALLS")" != *"$TEST_DEV_DOTFILES/"* ]]
}

@test "apply: login bootstrap signs from the selected source" {
  stage_checkouts
  run_copy run_at_login_endpoint-bootstrap
  grep -Fx "$CHEZMOI_SOURCE_DIR/bin/dotfiles-adhoc-sign-uv-pythons" "$CALLS"
}

@test "apply: legacy login wrapper delegates to the selected source" {
  stage_checkouts
  run_copy run_at_login_sign-uv-python
  grep -Fx "$CHEZMOI_SOURCE_DIR/.chezmoiscripts/run_at_login_endpoint-bootstrap.sh" "$CALLS"
}

@test "apply: JetBrains installer ignores inherited DOTFILES_DIR" {
  stage_checkouts
  run_copy run_after_jetbrains-plugins
  grep -Fx "$CHEZMOI_SOURCE_DIR/bin/jetbrains-install-plugins" "$CALLS"
}

@test "apply: endpoint signing ignores helpers next to the temporary directory" {
  stage_checkouts
  ln -s "$TEST_DEV_DOTFILES/bin" "$TEST_DIR/bin"
  run_copy run_after_endpoint-security
  grep -Fx "$CHEZMOI_SOURCE_DIR/bin/dotfiles-adhoc-sign-bottles" "$CALLS"
}

@test "apply: hooks and agent sync stay in the selected source" {
  stage_checkouts
  run_copy run_after_agent-hooks
  assert_symlink "$HOME/.config/dotfiles/hooks/native-dispatch.sh" "$CHEZMOI_SOURCE_DIR/agent-hooks/native-dispatch.sh"
  run_copy run_after_agentbrew-sync
  grep -Fx "$CHEZMOI_SOURCE_DIR/bin/dotfiles-disable-blocked-node-automation" "$CALLS"
}

@test "apply: missing source files do not trigger standalone fallback discovery" {
  stage_checkouts
  CHEZMOI_SOURCE_DIR="$TEST_DIR/empty"
  mkdir "$CHEZMOI_SOURCE_DIR"
  local script
  for script in run_after_agent-hooks run_after_agentbrew-sync run_after_endpoint-security \
    run_at_login_endpoint-bootstrap run_at_login_sign-uv-python run_after_jetbrains-plugins; do
    run_copy "$script"
  done
  [ ! -L "$HOME/.config/dotfiles/hooks/native-dispatch.sh" ]
  [ ! -s "$CALLS" ]
}

@test "standalone: detached login and JetBrains scripts still find the usual checkout" {
  stage_checkouts
  unset CHEZMOI_SOURCE_DIR DOTFILES_DIR
  local script
  for script in run_at_login_endpoint-bootstrap run_at_login_sign-uv-python run_after_jetbrains-plugins; do
    cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/$script.sh" "$TEST_DIR/tmp/script.sh"
    run /bin/bash "$TEST_DIR/tmp/script.sh"
    [ "$status" -eq 0 ]
  done
  grep -Fx "$TEST_DEV_DOTFILES/bin/dotfiles-adhoc-sign-jq" "$CALLS"
  grep -Fx "$TEST_DEV_DOTFILES/.chezmoiscripts/run_at_login_endpoint-bootstrap.sh" "$CALLS"
  grep -Fx "$TEST_DEV_DOTFILES/bin/jetbrains-install-plugins" "$CALLS"
}
