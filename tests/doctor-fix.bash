# Exercise the real child shell and post-repair check without running other fixes.
load_doctor_fix() {
  source <(sed -n '/^_timeout()/,/^}/p; /^_fix()/,/^}/p; /^_fix_hint()/,/^}/p; /^_check_begin()/,/^}/p; /^_check_end()/,/^}/p; /^_run_test()/,/^}/p' \
    "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor")
  FIX_TIMEOUT=10
  _check_limit=0
  _check_dir=""
  FIX_MODE=true
  QUIET_MODE=true
  fixed() { printf '%s\n' "$1" >> "$TEST_DIR/fixed"; }
  fail() { echo "$1" >&2; return 1; }
}
