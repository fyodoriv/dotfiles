#!/usr/bin/env bats
# X17: the chezmoi doctor module wraps `chezmoi verify` for managed-file drift.
# Every run uses a scratch HOME and a stub or scratch-configured chezmoi first
# on PATH, so the real home folder and chezmoi state are never touched.

load test_helper

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  mkdir -p "$TEST_HOME" "$TEST_DIR/bin" "$TEST_DIR/xdg-config" "$TEST_DIR/xdg-cache" "$TEST_DIR/xdg-state"
  export HOME="$TEST_HOME"
  export XDG_CONFIG_HOME="$TEST_DIR/xdg-config" XDG_CACHE_HOME="$TEST_DIR/xdg-cache" XDG_STATE_HOME="$TEST_DIR/xdg-state"
  export DOTFILES_DOCTOR_NOTIFY=0 DOTFILES_CI=false DOTFILES_ERRORS_LOG=0 DOTFILES_STATS_LOG=0
  export DOTFILES_BREW_PREFIX="$TEST_DIR/no-brew"
  unset BASH_ENV ENV
}

teardown() {
  rm -rf "$TEST_DIR"
}

stub_chezmoi() {
  cat > "$TEST_DIR/bin/chezmoi" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$TEST_DIR/chezmoi.calls"
case "\${1:-}" in
  source-path) echo "$TEST_DIR" ;;
  execute-template) [ "\$2" != '{{ .profile }}' ] || echo "${STUB_PROFILE:-}" ;;
  managed) exit "${STUB_MANAGED_RC:-0}" ;;
  status) exit "${STUB_STATUS_RC:-0}" ;;
  verify) exit "${STUB_VERIFY_RC:-0}" ;;
  doctor) echo "ok version stub" ;;
esac
exit 0
EOF
  chmod +x "$TEST_DIR/bin/chezmoi"
}

json_status() {
  jq -r --arg id "$1" '[.[] | select(.id == $id)][0].status // "missing"'
}

@test "chezmoi doctor runs chezmoi verify and passes when targets match" {
  stub_chezmoi
  run env PATH="$TEST_DIR/bin:$PATH" bash "$REPO_ROOT/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -eq 0 ]
  grep -qx 'verify --exclude=scripts' "$TEST_DIR/chezmoi.calls"
  [ "$(json_status chezmoi.managed_files_current <<< "$output")" = "pass" ]
}

@test "chezmoi doctor reports fail and exits non-zero when chezmoi verify fails" {
  export STUB_VERIFY_RC=1
  stub_chezmoi
  run env PATH="$TEST_DIR/bin:$PATH" bash "$REPO_ROOT/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -ne 0 ]
  grep -qx 'verify --exclude=scripts' "$TEST_DIR/chezmoi.calls"
  [ "$(json_status chezmoi.managed_files_current <<< "$output")" = "fail" ]
}

@test "chezmoi verify catches real file drift and doctor reports it without clobbering edits" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  local real_chezmoi applied="$TEST_DIR/applied"
  real_chezmoi="$(command -v chezmoi)"
  mkdir -p "$applied/bin" "$applied/lib" "$applied/modules/chezmoi" "$TEST_DIR/cfg"
  cp "$REPO_ROOT/bin/dotfiles-doctor" "$applied/bin/dotfiles-doctor"
  cp -R "$REPO_ROOT/lib/." "$applied/lib/"
  cp "$REPO_ROOT/modules/chezmoi/doctor.sh" "$applied/modules/chezmoi/doctor.sh"
  : > "$TEST_DIR/cfg/chezmoi.toml"
  printf 'expected\n' > "$applied/dot_verify-fixture"
  printf '.verify-fixture\n' > "$applied/symlink_dot_verify-link"
  printf '#!/bin/sh\ntouch "%s/sentinel"\n' "$TEST_DIR" > "$applied/run_onchange_verify-sentinel.sh"
  cat > "$TEST_DIR/bin/chezmoi" <<EOF
#!/bin/bash
exec "$real_chezmoi" --config "$TEST_DIR/cfg/chezmoi.toml" \\
  --persistent-state "$TEST_DIR/cfg/state.boltdb" \\
  --source "$applied" --destination "$TEST_HOME" --no-tty "\$@"
EOF
  chmod +x "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH"

  chezmoi apply >/dev/null 2>&1
  [ -f "$TEST_HOME/.verify-fixture" ]
  [ -e "$TEST_DIR/sentinel" ]
  rm -f "$TEST_DIR/sentinel"

  run bash "$applied/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -eq 0 ]
  [ "$(json_status chezmoi.managed_files_current <<< "$output")" = "pass" ]

  printf 'drifted\n' > "$TEST_HOME/.verify-fixture"
  run bash "$applied/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -ne 0 ]
  [ "$(json_status chezmoi.managed_files_current <<< "$output")" = "fail" ]

  run bash "$applied/bin/dotfiles-doctor" --fix --module chezmoi --json
  [ "$status" -ne 0 ]
  [ "$(json_status chezmoi.managed_files_current <<< "$output")" = "fail" ]
  [ "$(cat "$TEST_HOME/.verify-fixture")" = "drifted" ]
  [ ! -e "$TEST_DIR/sentinel" ]
}

@test "a missing sourceDir fails symlink validation and explains how to recover" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  printf 'sourceDir: "%s"\n' "$TEST_DIR/gone" > "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"

  run bash "$REPO_ROOT/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -ne 0 ]
  [ "$(json_status chezmoi.managed_symlinks_valid <<< "$output")" = "fail" ]
  [[ "$output" == *"update sourceDir or run chezmoi init"* ]]
  [ "$(json_status chezmoi.managed_symlinks_inventory <<< "$output")" = "warn" ]
  [ "$(json_status chezmoi.managed_symlinks_current <<< "$output")" = "fail" ]
}

@test "core and full profiles require a nonempty symlink inventory" {
  for STUB_PROFILE in core full; do
    stub_chezmoi
    run env PATH="$TEST_DIR/bin:$PATH" bash "$REPO_ROOT/bin/dotfiles-doctor" --module chezmoi --json
    [ "$status" -ne 0 ]
    [ "$(json_status chezmoi.managed_symlinks_valid <<< "$output")" = "fail" ]
  done
}

@test "failed managed command cannot pass as an empty symlink inventory" {
  STUB_MANAGED_RC=1 stub_chezmoi
  run env PATH="$TEST_DIR/bin:$PATH" bash "$REPO_ROOT/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -ne 0 ]
  [ "$(json_status chezmoi.managed_symlinks_valid <<< "$output")" = "fail" ]
}

@test "failed status command cannot pass as zero symlink drift" {
  STUB_STATUS_RC=1 stub_chezmoi
  run env PATH="$TEST_DIR/bin:$PATH" bash "$REPO_ROOT/bin/dotfiles-doctor" --module chezmoi --json
  [ "$status" -ne 0 ]
  [ "$(json_status chezmoi.managed_symlinks_valid <<< "$output")" = "pass" ]
  [ "$(json_status chezmoi.managed_symlinks_current <<< "$output")" = "fail" ]
}
