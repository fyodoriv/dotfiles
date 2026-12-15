#!/usr/bin/env bats
# Functional tests for modules/mise/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"
  mkdir -p "$TEST_HOME" "$TEST_DOTFILES/scripts" "$TEST_DOTFILES/bin" "$TEST_DOTFILES/mise/hooks" "$TEST_DIR/bin"
  printf '[dotfiles]\n' > "$TEST_DOTFILES/mise/config.toml"
  cp "$BATS_TEST_DIRNAME/../mise/hooks/track-targets.sh" "$TEST_DOTFILES/mise/hooks/"

  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"
  cp "$BATS_TEST_DIRNAME/../scripts/lint-mise-preset.sh" "$TEST_DOTFILES/scripts/"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-mise" "$TEST_DOTFILES/bin/"
  chmod +x "$TEST_DOTFILES/scripts/lint-mise-preset.sh" "$TEST_DOTFILES/bin/dotfiles-mise"

  OVERRIDES_FILE="$TEST_DOTFILES/.overrides"
  touch "$OVERRIDES_FILE"
  FIX_MODE=false
  LIST_MODE=false
  JSON_MODE=false
  pass_count=0
  fail_count=0
  fix_count=0
  skip_count=0
  export CALLS="$TEST_DIR/calls"
  : > "$CALLS"

  pass()    { pass_count=$((pass_count + 1)); }
  fail()    { fail_count=$((fail_count + 1)); }
  fixed()   { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  _json_add() { :; }
  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }

  check() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="${4:-}"
    printf '%s|%s\n' "$id" "$fix_cmd" >> "$TEST_DIR/registered"
    if $LIST_MODE; then return; fi
    if is_overridden "$id"; then skipped "$desc"; return; fi
    if eval "$test_cmd" >/dev/null 2>&1; then
      pass "$desc"
    elif $FIX_MODE && [ -n "$fix_cmd" ]; then
      if eval "$fix_cmd" >/dev/null 2>&1; then fixed "$desc"; else fail "$desc"; fi
    else
      fail "$desc"
    fi
  }

  cat > "$TEST_DIR/bin/mise" <<'SH'
#!/bin/bash
printf 'mise %s\n' "$*" >> "$CALLS"
case "$1" in
  --version) echo "2026.12.2 macos-arm64 (2026-12-03)" ;;
  bootstrap)
    if [ "${2:-}" = status ] || [ "${3:-}" = status ]; then
      exit "${MISE_STATUS_RC:-0}"
    fi ;;
esac
exit 0
SH
  chmod +x "$TEST_DIR/bin/mise"
  export PATH="$TEST_DIR/bin:$PATH"
  unset DOTFILES_MISE_FORCE_CHECK MISE_STATUS_RC
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "mise module has important severity" {
  [ "$(cat "$BATS_TEST_DIRNAME/../modules/mise/severity")" = "important" ]
}

@test "mise module lists both check IDs in list mode without running probes" {
  LIST_MODE=true
  run bash -c '
    LIST_MODE=true
    check() { printf "%s\n" "$1"; }
    source "'"$BATS_TEST_DIRNAME"'/../modules/mise/doctor.sh"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"mise.preset_ownership"* ]]
  [[ "$output" == *"mise.bootstrap_status"* ]]
  [ ! -s "$CALLS" ]
}

@test "mise bootstrap status is skipped until the pilot is adopted" {
  source "$BATS_TEST_DIRNAME/../modules/mise/doctor.sh"
  [ "$pass_count" -eq 1 ]
  [ "$skip_count" -eq 1 ]
  [ "$fail_count" -eq 0 ]
}

@test "mise bootstrap status passes when adopted and status --missing exits 0" {
  mkdir -p "$HOME/.config/mise"
  : > "$HOME/.config/mise/config.toml"
  source "$BATS_TEST_DIRNAME/../modules/mise/doctor.sh"
  [ "$pass_count" -eq 2 ]
  [ "$fail_count" -eq 0 ]
  grep -q "bootstrap status --missing" "$CALLS"
}

@test "mise bootstrap status fails on drift and --fix runs dotfiles-mise apply" {
  mkdir -p "$HOME/.config/mise"
  : > "$HOME/.config/mise/config.toml"
  export MISE_STATUS_RC=1
  source "$BATS_TEST_DIRNAME/../modules/mise/doctor.sh"
  [ "$fail_count" -eq 1 ]

  FIX_MODE=true
  # The stub fails `status` until `apply` clears the drift marker.
  cat > "$TEST_DIR/bin/mise" <<'SH'
#!/bin/bash
printf 'mise %s\n' "$*" >> "$CALLS"
if [ "$1" = "--version" ]; then echo "2026.12.2 macos-arm64"; exit 0; fi
if [ "$1" = "dot" ] && [ "$2" = "status" ]; then echo '{"files":[]}'; exit 0; fi
if [ "$1" = "dot" ] && [ "$2" = "capture" ]; then touch "$CALLS.applied"; exit 0; fi
if [ "$1" = "bootstrap" ] && [ "$2" = "status" ]; then [ -f "$CALLS.applied" ] && exit 0 || exit 1; fi
if [ "$1" = "bootstrap" ] && [ "$2" = "settings" ]; then exit 0; fi
exit 0
SH
  chmod +x "$TEST_DIR/bin/mise"
  source "$BATS_TEST_DIRNAME/../modules/mise/doctor.sh"
  [ "$fix_count" -eq 1 ]
  [ -f "$CALLS.applied" ]
}

@test "mise preset ownership check fails when the preset declares an agentbrew path" {
  mkdir -p "$TEST_DOTFILES/mise/hooks"
  printf '[dotfiles]\n"~/.claude" = { source = "claude", mode = "copy" }\n' > "$TEST_DOTFILES/mise/config.toml"
  source "$BATS_TEST_DIRNAME/../modules/mise/doctor.sh"
  [ "$fail_count" -eq 1 ]
  [ "$pass_count" -eq 0 ]
}
