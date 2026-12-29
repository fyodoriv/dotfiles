#!/usr/bin/env bats
# A [user] section in the chezmoi-managed ~/.gitconfig is drift. chezmoi asks to
# overwrite it, and that prompt fails with "could not open a new TTY" when
# there is no terminal. Identity belongs in ~/.gitconfig.local.
# All emails below are placeholders. Every HOME is a tmpdir.

REPO="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  unset BASH_ENV DOTFILES_REPOS_DIR DOTFILES_DIR DOTFILES_IS_AGENT \
    CHEZMOI_SOURCE_DIR CHEZMOI_WORKING_TREE
  export GIT_CONFIG_GLOBAL="$TEST_DIR/unused-global"
  export GIT_CONFIG_NOSYSTEM=1

  # Minimal chezmoi source: a static gitconfig plus the real migrate script.
  SRC="$TEST_DIR/src"
  mkdir -p "$SRC/.chezmoiscripts" "$SRC/lib" "$TEST_DIR/cfg"
  printf '[include]\n\tpath = ~/.gitconfig.local\n[pull]\n\trebase = true\n' > "$SRC/dot_gitconfig"
  cp "$REPO/lib/gitconfig-user-migrate.sh" "$SRC/lib/"
  cp "$REPO/.chezmoiscripts/run_before_10-gitconfig-user-migrate.sh" "$SRC/.chezmoiscripts/"
  printf 'sourceDir: %s\n' "$SRC" > "$TEST_DIR/cfg/chezmoi.yaml"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# Headless apply: setsid drops the controlling terminal, as a LaunchAgent has.
headless_apply() {
  setsid_cmd=""
  command -v setsid >/dev/null 2>&1 && setsid_cmd="setsid"
  $setsid_cmd chezmoi apply --no-tty --config "$TEST_DIR/cfg/chezmoi.yaml" \
    --source "$SRC" --destination "$HOME" --persistent-state "$TEST_DIR/state.boltdb" "$@" \
    </dev/null 2>&1
}

@test "apply fails on untracked [user] email without migration (baseline)" {
  run headless_apply
  [ "$status" -eq 0 ]
  printf '[user]\n\temail = me@example.com\n' >> "$HOME/.gitconfig"
  rm "$SRC/.chezmoiscripts/run_before_10-gitconfig-user-migrate.sh"
  run headless_apply
  [ "$status" -ne 0 ]
}

@test "apply exits 0 and keeps the email in .gitconfig.local" {
  run headless_apply
  [ "$status" -eq 0 ]
  printf '[user]\n\tname = Test User\n\temail = me@example.com\n' >> "$HOME/.gitconfig"
  run headless_apply
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(git config -f "$HOME/.gitconfig.local" user.email)" = "me@example.com" ]
  [ "$(git config -f "$HOME/.gitconfig.local" user.name)" = "Test User" ]
  ! grep -q '^\[user\]' "$HOME/.gitconfig" || false
  # Effective identity through the include is unchanged.
  [ "$(git config --file "$HOME/.gitconfig" --includes user.email)" = "me@example.com" ]
}

@test "migration keeps existing local keys and backs up conflicting values" {
  run headless_apply
  [ "$status" -eq 0 ]
  printf '[user]\n\temail = old@example.com\n' >> "$HOME/.gitconfig"
  printf '[user]\n\temail = keep@example.com\n' > "$HOME/.gitconfig.local"
  run headless_apply
  [ "$status" -eq 0 ]
  [ "$(git config -f "$HOME/.gitconfig.local" user.email)" = "keep@example.com" ]
  grep -q 'old@example.com' "$HOME/.gitconfig.user-backup"
  [ "$(stat -f %Lp "$HOME/.gitconfig.user-backup" 2>/dev/null || stat -c %a "$HOME/.gitconfig.user-backup")" = "600" ]
}

@test "forced apply stops before replacing identity without the migration library" {
  printf '[user]\n\temail = me@example.com\n' > "$HOME/.gitconfig"
  cp "$HOME/.gitconfig" "$TEST_DIR/original"
  rm "$SRC/lib/gitconfig-user-migrate.sh"
  run headless_apply --force
  [ "$status" -ne 0 ]
  grep -Fq 'gitconfig-user-migrate.sh' <<< "$output"
  cmp "$TEST_DIR/original" "$HOME/.gitconfig"
}

@test "a failed local identity write stops even forced apply until retry" {
  run headless_apply
  [ "$status" -eq 0 ]
  printf '[user]\n\temail = old@example.com\n' >> "$HOME/.gitconfig"
  cp "$HOME/.gitconfig" "$TEST_DIR/original"
  # Git cannot take its write lock, even when the test runs as root.
  touch "$HOME/.gitconfig.local.lock"
  run headless_apply --force
  [ "$status" -ne 0 ]
  cmp "$TEST_DIR/original" "$HOME/.gitconfig"
  [ ! -e "$HOME/.gitconfig.local" ]
  rm "$HOME/.gitconfig.local.lock"
  run headless_apply
  [ "$status" -eq 0 ]
  [ "$(git config -f "$HOME/.gitconfig.local" user.email)" = old@example.com ]
}

@test "failed conflict backup leaves both Git identities intact" {
  run headless_apply
  [ "$status" -eq 0 ]
  printf '[user]\n\temail = old@example.com\n' >> "$HOME/.gitconfig"
  printf '[user]\n\temail = keep@example.com\n' > "$HOME/.gitconfig.local"
  cp "$HOME/.gitconfig" "$TEST_DIR/original"
  # A directory rejects append even when CI runs as root.
  mkdir "$HOME/.gitconfig.user-backup"
  run headless_apply
  [ "$status" -ne 0 ]
  cmp "$TEST_DIR/original" "$HOME/.gitconfig"
  [ "$(git config -f "$HOME/.gitconfig.local" user.email)" = keep@example.com ]
  [[ "$output" != *"conflicting values kept"* ]]
  rmdir "$HOME/.gitconfig.user-backup"
  run headless_apply
  [ "$status" -eq 0 ]
  grep -qF old@example.com "$HOME/.gitconfig.user-backup"
}

@test "migration does not print the email" {
  run headless_apply
  printf '[user]\n\temail = secret-token@example.com\n' >> "$HOME/.gitconfig"
  run headless_apply
  [ "$status" -eq 0 ]
  [[ "$output" != *"secret-token"* ]]
}

@test "forced apply preserves an identity in a damaged Git config" {
  run headless_apply
  [ "$status" -eq 0 ]
  printf '[user]\n\temail = old@example.com\n[broken\n' >> "$HOME/.gitconfig"
  cp "$HOME/.gitconfig" "$TEST_DIR/original"
  run headless_apply --force
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot migrate [user]"* ]]
  cmp "$TEST_DIR/original" "$HOME/.gitconfig"
  [ ! -e "$HOME/.gitconfig.local" ]
}

@test "an unreadable Git config path fails migration" {
  source "$REPO/lib/gitconfig-user-migrate.sh"
  ln -s missing-config "$HOME/.gitconfig"
  run gitconfig_user_migrate
  [ "$status" -eq 1 ]
  [ -L "$HOME/.gitconfig" ]
  [ ! -e "$HOME/.gitconfig.local" ]
}

@test "migration ignores a named user subsection without a plain user section" {
  source "$REPO/lib/gitconfig-user-migrate.sh"
  printf '[user "example"]\n\temail = named@example.com\n' > "$HOME/.gitconfig"
  cp "$HOME/.gitconfig" "$TEST_DIR/original"
  run gitconfig_user_migrate
  [ "$status" -eq 0 ]
  cmp "$TEST_DIR/original" "$HOME/.gitconfig"
  [ ! -e "$HOME/.gitconfig.local" ]
}

@test "migration is a no-op when the managed file has no [user]" {
  source "$REPO/lib/gitconfig-user-migrate.sh"
  printf '[pull]\n\trebase = true\n' > "$HOME/.gitconfig"
  run gitconfig_user_migrate
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$HOME/.gitconfig.local" ]
}

# ── doctor ───────────────────────────────────────────────────────────

doctor_env() {
  DOTFILES_DIR="$REPO"
  OVERRIDES_FILE="$TEST_DIR/.overrides"; touch "$OVERRIDES_FILE"
  FIX_MODE="${1:-false}"; LIST_MODE=false
  pass_count=0; fail_count=0; fix_count=0; skip_count=0; fail_messages=()
  pass() { pass_count=$((pass_count + 1)); }
  fail() { fail_count=$((fail_count + 1)); fail_messages+=("$1"); }
  fixed() { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }
  check() {
    local id="$1" desc="$2" t="$3" f="$4"
    [ "${MERGIRAF_ONLY:-false}" != true ] || [ "$id" = git.mergiraf ] || return 0
    if is_overridden "$id"; then skipped "$desc"; return; fi
    if eval "$t" >/dev/null 2>&1; then pass "$desc"; return; fi
    if [ "$FIX_MODE" = true ] && [ -n "$f" ] && eval "$f" >/dev/null 2>&1; then fixed "$desc"; return; fi
    fail "$id"
  }
  check_advisory() {
    if [ "$1" = git.mergiraf ] && ! eval "$3"; then
      mergiraf_hint="$4"
    fi
  }
  check_managed() { :; }
  check_symlink() { :; }
  chezmoi() { return 1; }
}

@test "doctor: git.gitconfig_no_user fails when [user] drift is present" {
  doctor_env
  printf '[user]\n\temail = me@example.com\n' > "$HOME/.gitconfig"
  source "$REPO/modules/git/doctor.sh"
  [[ " ${fail_messages[*]} " == *" git.gitconfig_no_user "* ]]
}

@test "doctor: git.gitconfig_no_user passes on a clean managed file" {
  doctor_env
  printf '[pull]\n\trebase = true\n' > "$HOME/.gitconfig"
  source "$REPO/modules/git/doctor.sh"
  [[ " ${fail_messages[*]} " != *" git.gitconfig_no_user "* ]]
}

@test "doctor: --fix migrates the drift" {
  doctor_env true
  printf '[user]\n\temail = me@example.com\n' > "$HOME/.gitconfig"
  source "$REPO/modules/git/doctor.sh"
  [ "$(git config -f "$HOME/.gitconfig.local" user.email)" = "me@example.com" ]
  ! grep -q '^\[user\]' "$HOME/.gitconfig"
}

mergiraf_doctor_env() {
  doctor_env
  MERGIRAF_ONLY=true
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  printf '[include]\n\tpath = ~/.gitconfig.local\n' > "$GIT_CONFIG_GLOBAL"
  command() {
    if [ "$*" = '-v mergiraf' ]; then
      "$MERGIRAF_AVAILABLE"
    else
      builtin command "$@"
    fi
  }
}

@test "doctor registers Mergiraf only on repair and the second repair is a no-op" {
  MERGIRAF_AVAILABLE=true
  mergiraf_doctor_env
  printf '[user]\n\tname = Test User\n' > "$HOME/.gitconfig.local"
  cp "$HOME/.gitconfig.local" "$TEST_DIR/before"
  source "$REPO/modules/git/doctor.sh"
  [ "${fail_messages[*]}" = git.mergiraf ]
  cmp "$HOME/.gitconfig.local" "$TEST_DIR/before"

  FIX_MODE=true
  source "$REPO/modules/git/doctor.sh"
  [ "$fix_count" -eq 1 ]
  [ "$(git config --global --includes --get merge.mergiraf.name)" = mergiraf ]
  [ "$(git config --global --includes --get merge.mergiraf.driver)" = 'mergiraf merge --git %O %A %B -s %S -x %X -y %Y -p %P -l %L' ]
  [ "$(git config --global --includes --get merge.mergiraf.recursive)" = binary ]
  [ "$(git config --global --includes --get user.name)" = 'Test User' ]
  [ ! -e "$HOME/.gitattributes" ]
  [ ! -e "$HOME/.config/git/attributes" ]

  cp "$HOME/.gitconfig.local" "$TEST_DIR/registered"
  source "$REPO/modules/git/doctor.sh"
  [ "$fix_count" -eq 1 ]
  cmp "$HOME/.gitconfig.local" "$TEST_DIR/registered"
}

@test "doctor gives an install hint without writing config when Mergiraf is missing" {
  MERGIRAF_AVAILABLE=false
  mergiraf_doctor_env
  FIX_MODE=true
  source "$REPO/modules/git/doctor.sh"
  [[ "$mergiraf_hint" == *'brew install mergiraf'* ]]
  [ "$fail_count" -eq 0 ]
  [ "$fix_count" -eq 0 ]
  [ ! -e "$HOME/.gitconfig.local" ]
}

@test "doctor keeps the identity bootstrap and skips inactive Git includes" {
  MERGIRAF_AVAILABLE=true
  mergiraf_doctor_env
  FIX_MODE=true
  source "$REPO/modules/git/doctor.sh"
  [[ "$mergiraf_hint" == *'onboarding guide'* ]]
  [ ! -e "$HOME/.gitconfig.local" ]

  printf '[user]\n\tname = Test User\n' > "$HOME/.gitconfig.local"
  printf '[pull]\n\trebase = true\n' > "$GIT_CONFIG_GLOBAL"
  cp "$HOME/.gitconfig.local" "$TEST_DIR/before"
  mergiraf_hint=
  source "$REPO/modules/git/doctor.sh"
  [[ "$mergiraf_hint" == *'onboarding guide'* ]]
  [ "$fix_count" -eq 0 ]
  cmp "$HOME/.gitconfig.local" "$TEST_DIR/before"
}
