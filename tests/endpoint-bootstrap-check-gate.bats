#!/usr/bin/env bats
# The doctor expects com.dotfiles.endpoint-bootstrap only when apply installs
# it: endpoint_hardening on (same default as apply).

load test_helper

@test "security doctor checks endpoint-bootstrap only with endpoint_hardening on" {
  DOCTOR="$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  grep -B2 '"security.endpoint_bootstrap_la"' "$DOCTOR" | grep -q 'if \[ "$_endpoint_hardening_on" = "true" \]; then'
}

@test "doctor reads endpoint_hardening with the launchagents default" {
  grep -q 'dig "endpoint_hardening" true .' "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor"
  grep -q 'dig "endpoint_hardening" true .' "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
}

# Run the gated block with stub check functions; print the check ids it adds.
_bootstrap_checks() {
  local block
  block="$(sed -n '/^# Apply installs endpoint-bootstrap only/,/^fi$/p' "$BATS_TEST_DIRNAME/../modules/security/doctor.sh")"
  ( ENDPOINT_HARDENING="$1"; check() { echo "$1"; }; check_advisory() { echo "$1"; }; eval "$block" )
}

@test "endpoint_hardening on (true or 1) runs the endpoint-bootstrap checks" {
  for v in true 1 ""; do
    run _bootstrap_checks "$v"
    [[ "$output" == *"security.endpoint_bootstrap_la"* ]]
    [[ "$output" == *"security.endpoint_bootstrap_sentinel"* ]]
    [[ "$output" == *"security.adhoc_sign_launchagent"* ]]
  done
}

@test "endpoint_hardening off (false or 0) skips the endpoint-bootstrap checks" {
  for v in false 0; do
    run _bootstrap_checks "$v"
    [ -z "$output" ]
  done
}

# Endpoint-agent PATH and publisher checks warn only where an endpoint agent
# runs; a Mac with endpoint_hardening off got about 10 warnings it never needs.
@test "bash minimal-PATH and Homebrew-sandbox checks run only with endpoint_hardening on" {
  DOCTOR="$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  grep -B3 '"security.bash_minimal_path_endpoint"' "$DOCTOR" | grep -q 'if \[ "$_endpoint_hardening_on" = "true" \]; then'
  grep -q 'if \[ "$_endpoint_hardening_on" = "true" \] && \[ -d /opt/homebrew/bin \]; then' "$DOCTOR"
  grep -B2 '"security.python3_publisher_authority"' "$DOCTOR" | grep -q 'case "${ENDPOINT_HARDENING:-true}" in true|1)'
}

_path_check_ids() {
  _endpoint_hardening_on="$1"
  check_advisory() { printf '%s\n' "$1"; }
  source <(sed -n '/^# Agent \/ CI sandboxes/,/^# Agent tool shells/p' "$BATS_TEST_DIRNAME/../modules/security/doctor.sh")
}

@test "endpoint hardening off keeps common zsh PATH checks and skips bash endpoint checks" {
  run _path_check_ids false
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^security.zsh_minimal_path_')" -eq 4 ]
  [[ "$output" != *security.bash_minimal_path_* ]]
}

@test "endpoint hardening on registers both shell PATH check sets" {
  run _path_check_ids true
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^security.zsh_minimal_path_')" -eq 4 ]
  [ "$(printf '%s\n' "$output" | grep -c '^security.bash_minimal_path_')" -eq 4 ]
}

# Run the python3 shim signature block with stub checks; print the check ids.
_python_publisher_check_ids() {
  local block fixture="$BATS_TEST_TMPDIR/dotfiles"
  mkdir -p "$fixture/bin" "$BATS_TEST_TMPDIR/stub"
  ln -sf /bin/bash "$fixture/bin/python3"
  printf '#!/bin/bash\nexit 0\n' >"$BATS_TEST_TMPDIR/stub/codesign"
  chmod +x "$BATS_TEST_TMPDIR/stub/codesign"
  block="$(sed -n '/^if \[ -L "\$DOTFILES_DIR\/bin\/python3" \] && command -v codesign/,/^fi$/p' \
    "$BATS_TEST_DIRNAME/../modules/security/doctor.sh")"
  [ -n "$block" ] || return 2
  (
    DOTFILES_DIR="$fixture" ENDPOINT_HARDENING="$1" DOTFILES_ALLOW_PUBLISHER_NA_PYTHON="$2"
    PATH="$BATS_TEST_TMPDIR/stub:$PATH"
    check_advisory() { printf '%s\n' "$1"; }
    eval "$block"
  )
}

@test "python3 publisher advisory runs under endpoint hardening without the exception (#784)" {
  for v in true 1 ""; do
    run _python_publisher_check_ids "$v" 0
    [ "$status" -eq 0 ]
    [[ "$output" == *"security.python3_publisher_authority"* ]]
  done
}

@test "python3 publisher advisory is silent once the exception is approved (#784)" {
  run _python_publisher_check_ids true 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"security.python3_shim_target_signed"* ]]
  [[ "$output" != *"security.python3_publisher_authority"* ]]
}

@test "python3 publisher advisory is silent with endpoint hardening off (#784)" {
  run _python_publisher_check_ids false 0
  [ "$status" -eq 0 ]
  [[ "$output" != *"security.python3_publisher_authority"* ]]
}
