#!/usr/bin/env bats
# The endpoint-hardening scripts sign Homebrew bottles and link shims into the
# Homebrew prefix, outside $HOME. They exist for a managed endpoint-security
# agent, so they run only where `endpoint_hardening` is true, or where
# DOTFILES_MANAGED_ENDPOINT=1 (endpoint-policy safe mode, set by an org
# overlay). endpoint_hardening defaults to owner_machine: the owner's Macs
# keep signing, a new user's Mac skips it.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
SCRIPTS=(run_after_endpoint-security.sh run_at_login_endpoint-bootstrap.sh run_at_login_sign-uv-python.sh)

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  SRC="$TEST_DIR/dotfiles"
  mkdir -p "$TEST_HOME" "$SRC/bin" "$SRC/.chezmoiscripts"
  CALLS="$TEST_DIR/calls.log"
  : > "$CALLS"
  # Every helper the scripts call logs its name and succeeds.
  for helper in adhoc-sign-jq adhoc-sign-curl adhoc-sign-ggrep adhoc-sign-uv-pythons \
      adhoc-sign-bottles adhoc-sign-endpoint-shims link-jq-shim link-curl-shim \
      link-grep-shim link-python-shim; do
    printf '#!/bin/bash\necho %s >> "%s"\n' "$helper" "$CALLS" > "$SRC/bin/dotfiles-$helper"
    chmod +x "$SRC/bin/dotfiles-$helper"
  done
  for s in "${SCRIPTS[@]}"; do
    cp "$REPO_ROOT/.chezmoiscripts/$s" "$SRC/.chezmoiscripts/$s"
  done
}

teardown() { rm -rf "$TEST_DIR"; }

_init_config() {
  local email="$1"
  copy_init_config_template "$REPO_ROOT" "$TEST_DIR/src"
  HOME="$TEST_HOME" chezmoi init --source "$TEST_DIR/src" --config-path "$TEST_DIR/cfg.yaml" \
    --promptDefaults \
    --promptString "Git commit name for work/default identity=Alex Example" \
    --promptString "Git commit email for work/default identity=$email" >/dev/null 2>&1
}

@test "new user's config turns endpoint hardening off for chezmoi scripts" {
  _init_config alex@example.com
  grep -q '^  endpoint_hardening: false' "$TEST_DIR/cfg.yaml"
  grep -qE '^  DOTFILES_ENDPOINT_HARDENING: "0"' "$TEST_DIR/cfg.yaml"
}

@test "owner's config keeps endpoint hardening on" {
  _init_config fyodor@sent.com
  grep -q '^  endpoint_hardening: true' "$TEST_DIR/cfg.yaml"
  grep -qE '^  DOTFILES_ENDPOINT_HARDENING: "1"' "$TEST_DIR/cfg.yaml"
}

@test "endpoint_hardening override wins over owner_machine" {
  # A new user on a Mac with an endpoint agent sets the key by hand.
  printf 'data:\n  endpoint_hardening: true\n' > "$TEST_DIR/cfg.yaml"
  copy_init_config_template "$REPO_ROOT" "$TEST_DIR/src"
  HOME="$TEST_HOME" chezmoi init --source "$TEST_DIR/src" --config "$TEST_DIR/cfg.yaml" \
    --config-path "$TEST_DIR/cfg.yaml" --promptDefaults \
    --promptString "Git commit email for work/default identity=alex@example.com" >/dev/null 2>&1
  grep -q '^  owner_machine: false' "$TEST_DIR/cfg.yaml"
  grep -qE '^  DOTFILES_ENDPOINT_HARDENING: "1"' "$TEST_DIR/cfg.yaml"
}

@test "scripts skip all signing and linking when DOTFILES_ENDPOINT_HARDENING=0" {
  for s in "${SCRIPTS[@]}"; do
    run env HOME="$TEST_HOME" DOTFILES_DIR="$SRC" CHEZMOI_SOURCE_DIR="$SRC" DOTFILES_ENDPOINT_HARDENING=0 \
      bash "$SRC/.chezmoiscripts/$s"
    [ "$status" -eq 0 ] || { echo "$s: $output"; return 1; }
    [[ "$output" == *"Skipping endpoint hardening"* ]] || { echo "$s: $output"; return 1; }
  done
  [ ! -s "$CALLS" ] || { cat "$CALLS"; return 1; }
  [ ! -e "$TEST_HOME/.local/state/dotfiles/endpoint-ready" ]
}

@test "owner's apply (DOTFILES_ENDPOINT_HARDENING=1) still signs bottles" {
  run env HOME="$TEST_HOME" DOTFILES_DIR="$SRC" CHEZMOI_SOURCE_DIR="$SRC" DOTFILES_ENDPOINT_HARDENING=1 \
    bash "$SRC/.chezmoiscripts/run_after_endpoint-security.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx adhoc-sign-bottles "$CALLS"
  grep -qx adhoc-sign-uv-pythons "$CALLS"
}

@test "a config without the key (written before the gate) keeps signing" {
  run env -u DOTFILES_ENDPOINT_HARDENING HOME="$TEST_HOME" DOTFILES_DIR="$SRC" CHEZMOI_SOURCE_DIR="$SRC" \
    bash "$SRC/.chezmoiscripts/run_at_login_endpoint-bootstrap.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx adhoc-sign-jq "$CALLS"
  [ -f "$TEST_HOME/.local/state/dotfiles/endpoint-ready" ]
}

@test "brew bundle signs only from the applied source with endpoint hardening on" {
  local config="$TEST_DIR/cfg.yaml" script="$TEST_DIR/temp/brew.sh" setting
  mkdir -p "$TEST_DIR/temp" "$TEST_DIR/mock"
  : > "$SRC/Brewfile.core"
  printf '#!/bin/bash\necho "$1" >> "%s"\n' "$CALLS" > "$TEST_DIR/mock/brew"
  chmod +x "$TEST_DIR/mock/brew"

  for setting in true false; do
    : > "$CALLS"
    printf 'data:\n  profile: core\n  is_enterprise: false\n  brew_skip: []\n  endpoint_hardening: %s\n' "$setting" > "$config"
    HOME="$TEST_HOME" chezmoi execute-template --config "$config" --source "$SRC" \
      < "$REPO_ROOT/.chezmoiscripts/run_onchange_brew.sh.tmpl" > "$script"
    run grep -F 'apps/tooling/dotfiles' "$script"
    [ "$status" -eq 1 ]
    run env HOME="$TEST_HOME" PATH="$TEST_DIR/mock:$PATH" bash "$script"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    if [ "$setting" = true ]; then
      grep -Fq "$SRC/bin" "$script"
      diff -u <(printf '%s\n' bundle adhoc-sign-jq adhoc-sign-curl adhoc-sign-ggrep adhoc-sign-bottles) "$CALLS"
    else
      [ "$(cat "$CALLS")" = bundle ]
    fi
  done
}

@test "endpoint LaunchAgents follow the rendered hardening setting" {
  local installer="$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  local plist="$REPO_ROOT/launchagents/com.dotfiles.adhoc-sign-bottles.plist.tmpl"
  local setting agent expected config="$TEST_DIR/cfg.yaml"
  for setting in false true; do
    printf 'data:\n  profile: core\n  dotfiles_dir: dotfiles\n  endpoint_hardening: %s\n' "$setting" > "$config"
    HOME="$TEST_HOME" chezmoi execute-template --config "$config" --source "$REPO_ROOT" \
      < "$installer" > "$TEST_DIR/install.sh"
    source <(sed -n '/^ENDPOINT_HARDENING=/p; /^should_skip_agent() {/,/^}/p' "$TEST_DIR/install.sh")
    expected=0
    [ "$setting" = false ] || expected=1
    for agent in endpoint-bootstrap adhoc-sign-bottles; do
      run should_skip_agent "$agent"
      [ "$status" -eq "$expected" ] || { echo "$agent: skip returned $status for $setting"; return 1; }
    done
    HOME="$TEST_HOME" chezmoi execute-template --config "$config" --source "$REPO_ROOT" \
      < "$plist" > "$TEST_DIR/job.plist"
    python3 - "$TEST_DIR/job.plist" "$expected" <<'PYTHON'
import plistlib
import sys
with open(sys.argv[1], "rb") as job:
    assert plistlib.load(job)["EnvironmentVariables"]["DOTFILES_ENDPOINT_HARDENING"] == sys.argv[2]
PYTHON
  done
}

@test "chezmoi scriptEnv never sets DOTFILES_MANAGED_ENDPOINT (endpoint-policy safe mode)" {
  # That variable turns on safe mode (mcpm off, Node automation off). The
  # owner's Mac is not a managed endpoint, and an org overlay sets it itself.
  _init_config fyodor@sent.com
  run grep -n 'DOTFILES_MANAGED_ENDPOINT' "$TEST_DIR/cfg.yaml"
  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
}

@test "a managed endpoint (DOTFILES_MANAGED_ENDPOINT=1) still hardens with endpoint_hardening off" {
  run env HOME="$TEST_HOME" DOTFILES_DIR="$SRC" CHEZMOI_SOURCE_DIR="$SRC" \
    DOTFILES_ENDPOINT_HARDENING=0 DOTFILES_MANAGED_ENDPOINT=1 \
    bash "$SRC/.chezmoiscripts/run_after_endpoint-security.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx adhoc-sign-bottles "$CALLS"
}

@test "the install e2e needs no endpoint-hardening skip variable" {
  run grep -n 'DOTFILES_SKIP_ENDPOINT_HARDENING' "$REPO_ROOT"/tests/e2e/*.sh "$REPO_ROOT"/.chezmoiscripts/*
  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
}
