#!/usr/bin/env bats
# macos_preferences (#922): macOS preferences are opt-in. With the setting
# off (a new user's default), apply changes no defaults key, pmset value,
# Dock item, or login item, and doctor --fix skips the macos module.

load test_helper

REPO="$BATS_TEST_DIRNAME/.."
TMPL="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_onchange_macos.sh.tmpl"

setup() {
  TEST_DIR="$(mktemp -d)"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# `chezmoi init` re-renders chezmoi.yaml from .chezmoi.yaml.tmpl.
_render_config() {
  HOME="$TEST_DIR" chezmoi execute-template --init --source "$REPO" \
    --override-data "$1" < "$REPO/.chezmoi.yaml.tmpl"
}

_render_script() {
  HOME="$TEST_DIR" chezmoi execute-template --source "$REPO" \
    --override-data "$1" < "$TMPL"
}

@test "new user (owner_machine false): config saves macos_preferences false" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run _render_config '{"owner_machine":false,"profile":"core"}'
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\n  macos_preferences: false'* ]]
}

@test "owner Mac (owner_machine true, no saved key) keeps macos_preferences true" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run _render_config '{"owner_machine":true,"profile":"full"}'
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\n  macos_preferences: true'* ]]
}

@test "a saved macos_preferences choice survives re-init on both kinds of Mac" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run _render_config '{"owner_machine":true,"macos_preferences":false}'
  [[ "$output" == *$'\n  macos_preferences: false'* ]]
  run _render_config '{"owner_machine":false,"macos_preferences":true}'
  [[ "$output" == *$'\n  macos_preferences: true'* ]]
}

@test "the installer's DOTFILES_MACOS_PREFERENCES wins over the saved choice" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run env DOTFILES_MACOS_PREFERENCES=true HOME="$TEST_DIR" chezmoi execute-template --init \
    --source "$REPO" --override-data '{"owner_machine":false,"macos_preferences":false}' < "$REPO/.chezmoi.yaml.tmpl"
  [[ "$output" == *$'\n  macos_preferences: true'* ]]
  run env DOTFILES_MACOS_PREFERENCES=false HOME="$TEST_DIR" chezmoi execute-template --init \
    --source "$REPO" --override-data '{"owner_machine":true,"macos_preferences":true}' < "$REPO/.chezmoi.yaml.tmpl"
  [[ "$output" == *$'\n  macos_preferences: false'* ]]
}

@test "with macos_preferences off, the rendered apply script changes nothing" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  local stubs="$TEST_DIR/stubs" log="$TEST_DIR/calls.log" tool
  mkdir -p "$stubs"
  for tool in defaults sudo pmset killall osascript dockutil mdutil; do
    printf '#!/bin/bash\necho "%s $*" >> "%s"\n' "$tool" "$log" > "$stubs/$tool"
    chmod +x "$stubs/$tool"
  done
  _render_script '{"owner_machine":false,"profile":"full"}' > "$TEST_DIR/macos.sh"
  run env PATH="$stubs:$PATH" bash "$TEST_DIR/macos.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping macOS preferences"* ]]
  [[ "$output" == *"dotfiles config set macos_preferences true"* ]]
  [ ! -s "$log" ] || { cat "$log"; return 1; }
}

@test "with macos_preferences on, the rendered apply script runs macos.sh" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run _render_script '{"owner_machine":false,"macos_preferences":true,"profile":"core"}'
  [ "$status" -eq 0 ]
  [[ "$output" != *"Skipping macOS preferences"* ]]
  [[ "$output" == *'/macos.sh"'* ]]
}

@test "turning macos_preferences on changes the script hash, so the next apply re-runs it" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  grep -q '^# macos_preferences: {{ dig "macos_preferences" (dig "owner_machine" false .) . }}$' "$TMPL"
  off="$(_render_script '{"owner_machine":false,"macos_preferences":false,"profile":"core"}' | head -9)"
  on="$(_render_script '{"owner_machine":false,"macos_preferences":true,"profile":"core"}' | head -9)"
  [ "$off" != "$on" ]
}

@test "doctor reads macos_preferences with the apply script's default" {
  grep -qF 'MACOS_PREFERENCES="${DOTFILES_MACOS_PREFERENCES:-$(chezmoi execute-template '"'"'{{ dig "macos_preferences" (dig "owner_machine" false .) . }}'"'" \
    "$REPO/bin/dotfiles-doctor"
}

@test "the macos doctor module runs no check when macos_preferences is off" {
  local log="$TEST_DIR/checks.log"
  check() { echo "$1" >> "$log"; }
  check_defaults() { echo "$1" >> "$log"; }
  MACOS_PREFERENCES=false LIST_MODE=false
  # shellcheck source=/dev/null
  source "$REPO/modules/macos/doctor.sh"
  [ ! -s "$log" ] || { cat "$log"; return 1; }
}

@test "list mode still records the macos check IDs when macos_preferences is off" {
  local log="$TEST_DIR/checks.log"
  check() { echo "$1" >> "$log"; }
  check_defaults() { echo "$1" >> "$log"; }
  MACOS_PREFERENCES=false LIST_MODE=true
  # shellcheck source=/dev/null
  source "$REPO/modules/macos/doctor.sh"
  grep -qx 'macos.key_repeat' "$log"
  grep -qx 'macos.pmset_ac_sleep_1' "$log"
}
