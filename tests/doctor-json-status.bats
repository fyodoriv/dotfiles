#!/usr/bin/env bats
# Tests for dotfiles-doctor JSON output status accuracy under --fix mode.
#
# Bug fixed by this commit: the four `check*` helpers in bin/dotfiles-doctor
# (check, check_symlink, check_managed, check_defaults) emitted
# `_json_add "$id" "fixed" "$desc"` unconditionally after `_fix` returned,
# but `_fix` itself decides whether the fix actually worked (calls
# `fixed` on success or `fail` on failure). Result: `--json --fix` runs
# reported `"status":"fixed"` even when the fix command failed.
#
# Console counters were correct because `_fix` increments them
# directly; only the JSON output drifted from the truth.
#
# This test asserts the JSON status reflects the real `_fix` outcome by
# running a fixture module whose check fails AND whose fix command also
# fails — expected status: `fail`, not `fixed`.

REPO_ROOT="$BATS_TEST_DIRNAME/.."
source "$BATS_TEST_DIRNAME/helpers/doctor-status-diagnostic.bash"

setup() {
  TEST_DIR="$(mktemp -d)"
  export DOTFILES_DOCTOR_FIXTURE_DIR="$REPO_ROOT/tests/fixtures"
  # `--fix` only runs fixes from the applied checkout (`chezmoi source-path`).
  # From a worktree that guard makes every fix report-only, so a "fix
  # succeeded" case fails and a "fix failed" case passes for the wrong
  # reason. Report this checkout as the applied one.
  mkdir -p "$TEST_DIR/bin"
  printf '#!/bin/bash\n[ "$1" = source-path ] && { (cd "%s" && pwd -P); exit 0; }\nexit 0\n' "$REPO_ROOT" > "$TEST_DIR/bin/chezmoi"
  chmod +x "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "repeated --module runs all five selected modules in order" {
  export DOTFILES_DOCTOR_FIXTURE_DIR="$TEST_DIR/modules"
  local name args=()
  for name in first second third fourth fifth; do
    mkdir -p "$DOTFILES_DOCTOR_FIXTURE_DIR/$name"
    printf 'echo %s >> "$DOTFILES_DOCTOR_FIXTURE_DIR/seen"\n' "$name" > "$DOTFILES_DOCTOR_FIXTURE_DIR/$name/doctor.sh"
    args+=(--module "$name")
  done
  run "$REPO_ROOT/bin/dotfiles-doctor" --json "${args[@]}"
  [ "$status" -eq 0 ]
  [ "$(cat "$DOTFILES_DOCTOR_FIXTURE_DIR/seen")" = $'first\nsecond\nthird\nfourth\nfifth' ]
}

@test "json-fix-status: fixture module is shipped" {
  [ -f "$REPO_ROOT/tests/fixtures/json-fail-fix-module/doctor.sh" ]
  # The fixture must use `false` as BOTH the check command AND the fix command.
  # That's the precise scenario the bug surfaced on.
  grep -q '"false"' "$REPO_ROOT/tests/fixtures/json-fail-fix-module/doctor.sh"
}

@test "json-fix-status: --json --fix reports status=fail when fix command fails" {
  # Capture JSON output, then jq-parse the entry for our fixture check.
  # `|| true` because dotfiles-doctor exits 1 when any check fails;
  # we want stdout, not the exit code (bats `set -e` aborts on $? != 0).
  local out
  out="$("$REPO_ROOT/bin/dotfiles-doctor" --module json-fail-fix-module --json --fix 2>/dev/null || true)"
  # First JSON object is the fixture check (doctor emits its module first).
  # Pull its status via jq if available, else grep.
  local status
  if command -v jq >/dev/null 2>&1; then
    status="$(printf '%s' "$out" | jq -r '.[] | select(.id == "json-fail-fix-module.fix_command_always_fails") | .status')"
  else
    # Fallback string match — the JSON output uses "id":"..." then "status":"..."
    status="$(printf '%s' "$out" | grep -oE '"id":"json-fail-fix-module[^}]*"status":"[^"]+"' | grep -oE '"status":"[^"]+"$' | sed 's/"status":"\([^"]*\)"/\1/')"
  fi
  [ "$status" = "fail" ]
  # Negative assertion: definitely NOT "fixed"
  [ "$status" != "fixed" ]
}

@test "json-fix-status: --json --fix reports status=fixed when fix command succeeds" {
  # Build a fixture with a check that initially fails but a fix command
  # that ACTUALLY works. We use a tmpfile: the check tests `[ -f X ]`
  # (initially missing), the fix is `touch X`.
  local target="$TEST_DIR/fix-target"
  local green_dir="$TEST_DIR/extra/json-fix-success-module"
  mkdir -p "$green_dir"
  cat > "$green_dir/doctor.sh" <<DOCTOR
check "json-fix-success-module.fix_command_succeeds" \\
  "synthetic check fixable by touching a file" \\
  "[ -f '$target' ]" \\
  "touch '$target'"
DOCTOR
  export DOTFILES_DOCTOR_FIXTURE_DIR="$TEST_DIR/extra"
  local out
  out="$("$REPO_ROOT/bin/dotfiles-doctor" --module json-fix-success-module --json --fix 2>/dev/null)"
  local status
  if command -v jq >/dev/null 2>&1; then
    status="$(printf '%s' "$out" | jq -r '.[] | select(.id == "json-fix-success-module.fix_command_succeeds") | .status')"
  else
    status="$(printf '%s' "$out" | grep -oE '"id":"json-fix-success-module[^}]*"status":"[^"]+"' | grep -oE '"status":"[^"]+"$' | sed 's/"status":"\([^"]*\)"/\1/')"
  fi
  [ "$status" = "fixed" ]
  # Sanity: the fix actually ran and created the target file
  [ -f "$target" ]
}

@test "json-fix-status: --json (no --fix) reports status=fail with fix command in JSON" {
  # Without --fix, the check should never claim "fixed" regardless of
  # fix_cmd. Status must be "fail" + the fix command surfaces as the
  # `fix` field (so consumers know what would have been tried).
  local out
  out="$("$REPO_ROOT/bin/dotfiles-doctor" --module json-fail-fix-module --json 2>/dev/null || true)"
  local status fix
  if command -v jq >/dev/null 2>&1; then
    status="$(printf '%s' "$out" | jq -r '.[] | select(.id == "json-fail-fix-module.fix_command_always_fails") | .status')"
    fix="$(printf '%s' "$out" | jq -r '.[] | select(.id == "json-fail-fix-module.fix_command_always_fails") | .fix')"
  else
    status="$(printf '%s' "$out" | grep -oE '"id":"json-fail-fix-module[^}]*' | grep -oE '"status":"[^"]+"' | head -1 | sed 's/"status":"\([^"]*\)"/\1/')"
    fix="false"
  fi
  [ "$status" = "fail" ]
  [ "$fix" = "false" ]
}

@test "json-fix-status: check_defaults uses macOS boolean literals when fixing" {
  [[ "$OSTYPE" != linux* ]] || skip "requires the macOS defaults database and boolean conversion"
  local domain="$TEST_DIR/defaults-bool"
  local module_dir="$TEST_DIR/extra/defaults-bool-module"
  mkdir -p "$module_dir"

  defaults write "$domain" TestBool -bool true
  cat > "$module_dir/doctor.sh" <<DOCTOR
check_defaults "defaults-bool-module.test_bool" \\
  "synthetic boolean defaults check" \\
  "$domain" TestBool "0" bool
DOCTOR

  export DOTFILES_DOCTOR_FIXTURE_DIR="$TEST_DIR/extra"
  local out
  out="$(DOTFILES_CI=false "$REPO_ROOT/bin/dotfiles-doctor" --module defaults-bool-module --json --fix 2>/dev/null)"

  local status
  if command -v jq >/dev/null 2>&1; then
    status="$(printf '%s' "$out" | jq -r '.[] | select(.id == "defaults-bool-module.test_bool") | .status')"
  else
    status="$(printf '%s' "$out" | grep -oE '"id":"defaults-bool-module[^}]*"status":"[^"]+"' | grep -oE '"status":"[^"]+"$' | sed 's/"status":"\([^"]*\)"/\1/')"
  fi
  doctor_require_fixed "$status"
  [ "$(defaults read "$domain" TestBool)" = "0" ]
}

@test "json-fix-status: boolean failure diagnostic is bounded" {
  [ "$(doctor_status_category fixed)" = fixed ]
  [ "$(doctor_status_category fail)" = fail ]
  [ "$(doctor_status_category skipped)" = skipped ]
  [ "$(doctor_status_category skip)" = skip ]
  [ "$(doctor_status_category pass)" = pass ]
  [ "$(doctor_status_category '')" = empty ]
  [ "$(doctor_status_category PRIVATE_CANARY_123)" = unexpected ]
  run doctor_require_fixed PRIVATE_CANARY_123
  [ "$status" -eq 1 ]
  [ "$output" = 'doctor boolean status category: unexpected' ]
}
