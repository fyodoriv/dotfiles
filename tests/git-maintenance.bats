#!/usr/bin/env bats
# Tests for bin/dotfiles-git-maintenance (X01, #1214): bin/git-maintain and
# com.dotfiles.git-maintain are replaced by `git maintenance register` and
# Git's own scheduler (org.git-scm.git.hourly). A launchctl stub keeps every
# test away from the real launchd session.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
SCRIPT="$REPO_ROOT/bin/dotfiles-git-maintenance"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export DOTFILES_DIR="$REPO_ROOT"
  export GIT_CONFIG_GLOBAL="$TEST_DIR/gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  export DOTFILES_REPOS_DIR="$HOME/apps"
  unset BASH_ENV ENV DOTFILES_GIT_MAINTENANCE
  # Default to no launchd even on macOS (where /bin/launchctl always exists);
  # make_launchctl_stub opts a test into the stubbed scheduler.
  export DOTFILES_LAUNCHCTL="$TEST_DIR/no-launchctl"
  : > "$GIT_CONFIG_GLOBAL"
  mkdir -p "$HOME/Library/LaunchAgents" "$DOTFILES_REPOS_DIR/tooling" "$TEST_DIR/bin"
}

teardown() {
  rm -rf "$TEST_DIR"
}

init_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m seed
}

# make_launchctl_stub: records calls and stores each bootstrapped job's
# arguments in $TEST_DIR/launchd/<label> in `launchctl print` format.
make_launchctl_stub() {
  mkdir -p "$TEST_DIR/stub" "$TEST_DIR/launchd"
  cat > "$TEST_DIR/stub/launchctl" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$TEST_DIR/launchctl.calls"
case "\$1" in
  print)
    f="$TEST_DIR/launchd/\${2##*/}"
    [ -f "\$f" ] || exit 113
    cat "\$f"
    ;;
  bootout)
    rm -f "$TEST_DIR/launchd/\${2##*/}"
    ;;
  bootstrap)
    label="\$(basename "\$3" .plist)"
    {
      printf 'gui/501/%s = {\n\tstate = not running\n\targuments = {\n' "\$label"
      awk '
        /<key>ProgramArguments<\/key>/ { on=1; next }
        on && /<string>/ { sub(/.*<string>/, ""); sub(/<\/string>.*/, ""); print "\t\t" \$0 }
        on && /<\/array>/ { exit }
      ' "\$3"
      printf '\t}\n}\n'
    } > "$TEST_DIR/launchd/\$label"
    ;;
esac
exit 0
STUB
  chmod +x "$TEST_DIR/stub/launchctl"
  export DOTFILES_LAUNCHCTL="$TEST_DIR/stub/launchctl"
  export PATH="$TEST_DIR/stub:/usr/bin:/bin"
}

# plist_args <plist>: ProgramArguments, one per line, without plutil.
plist_args() {
  awk '
    /<key>ProgramArguments<\/key>/ { on=1; next }
    on && /<string>/ { sub(/.*<string>/, ""); sub(/<\/string>.*/, ""); print }
    on && /<\/array>/ { exit }
  ' "$1"
}

@test "retired git-maintain script, plist template, and test file are gone" {
  [ ! -e "$REPO_ROOT/bin/git-maintain" ]
  [ ! -e "$REPO_ROOT/launchagents/com.dotfiles.git-maintain.plist.tmpl" ]
  [ ! -e "$REPO_ROOT/tests/git-maintain.bats" ]
}

@test "script uses /bin/bash, strict mode, and prints help" {
  [ -x "$SCRIPT" ]
  [ "$(head -n 1 "$SCRIPT")" = "#!/bin/bash" ]
  grep -q '^set -euo pipefail' "$SCRIPT"
  run "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles-git-maintenance [--check]"* ]]
  run "$SCRIPT" --bogus
  [ "$status" -eq 2 ]
}

@test "registers primary checkouts in apps and apps/tooling, skipping worktrees and symlink aliases" {
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  init_repo "$DOTFILES_REPOS_DIR/tooling/beta"
  mkdir -p "$DOTFILES_REPOS_DIR/tooling/wt/linked"
  printf 'gitdir: %s/alpha/.git\n' "$DOTFILES_REPOS_DIR" > "$DOTFILES_REPOS_DIR/tooling/wt/linked/.git"
  ln -s "$DOTFILES_REPOS_DIR/tooling/beta" "$DOTFILES_REPOS_DIR/beta-alias"

  run "$SCRIPT"
  [ "$status" -eq 0 ]

  local want_alpha want_beta regs
  want_alpha="$(cd "$DOTFILES_REPOS_DIR/alpha" && pwd -P)"
  want_beta="$(cd "$DOTFILES_REPOS_DIR/tooling/beta" && pwd -P)"
  regs="$(git config --global --get-all maintenance.repo)"
  [ "$regs" = "$want_alpha"$'\n'"$want_beta" ]
  [ "$(git -C "$want_alpha" config maintenance.strategy)" = "incremental" ]
  [ "$(git -C "$want_beta" config maintenance.strategy)" = "incremental" ]

  # Idempotent: a second run adds no duplicate maintenance.repo entries.
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(git config --global --get-all maintenance.repo)" = "$regs" ]
}

@test "neither registration nor scheduler start adds the caller's working directory" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  local caller="$TEST_DIR/caller"
  init_repo "$caller"
  local want
  want="$(cd "$DOTFILES_REPOS_DIR/tooling/dotfiles" && pwd -P)"

  (cd "$caller" && "$SCRIPT" >/dev/null)

  local regs
  regs="$(git config --global --get-all maintenance.repo)"
  [ "$regs" = "$want" ]
  assert_file "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
}

@test "without launchctl, --check tracks repo registration only" {
  PATH="/usr/bin:/bin"
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"unregistered repos for git maintenance"* ]]

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  run "$SCRIPT" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok: 1 repo(s) registered for git maintenance"* ]]
}

@test "with launchctl and no repos anywhere, --check passes without a scheduler" {
  make_launchctl_stub
  run "$SCRIPT" --check
  [ "$status" -eq 0 ]
  [ "$output" = "ok: no repos to maintain" ]
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No repos to maintain"* ]]
  [ ! -e "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist" ]
}

@test "with launchctl, starts Git's hourly scheduler once and leaves a loaded job alone" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"

  run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing $HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"* ]]

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local plist="$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
  assert_file "$plist"
  run plist_args "$plist"
  [ "$status" -eq 0 ]
  [[ "$output" == *"for-each-repo"* ]]
  [[ "$output" == *"--config=maintenance.repo"* ]]
  [[ "$output" == *"--schedule=hourly"* ]]

  run "$SCRIPT" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"org.git-scm.git.hourly loaded"* ]]

  local starts
  starts="$(grep -c '^bootstrap ' "$TEST_DIR/launchctl.calls")"
  cp "$plist" "$TEST_DIR/hourly.before"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already loaded"* ]]
  [ "$(grep -c '^bootstrap ' "$TEST_DIR/launchctl.calls")" = "$starts" ]
  cmp "$TEST_DIR/hourly.before" "$plist"
}

@test "a stale live scheduler is reported by --check and reloaded" {
  [ -x /usr/bin/plutil ] || skip "launchagent_plist_args uses macOS plutil"
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  "$SCRIPT" >/dev/null

  local live="$TEST_DIR/launchd/org.git-scm.git.hourly"
  sed -i.bak 's/--schedule=hourly/--schedule=daily/' "$live" && rm -f "$live.bak"

  run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"runs other arguments than"* ]]

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  run "$SCRIPT" --check
  [ "$status" -eq 0 ]
}

@test "DOTFILES_GIT_MAINTENANCE=0 opts out without touching git config or launchd" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  DOTFILES_GIT_MAINTENANCE=0 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled"* ]]
  run git config --global --get-all maintenance.repo
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_DIR/launchctl.calls" ]
}

@test "the generated scheduler command prefetches new commits into refs/prefetch" {
  make_launchctl_stub
  local repo="$DOTFILES_REPOS_DIR/tooling/dotfiles"
  git init -q --bare "$TEST_DIR/origin.git"
  init_repo "$TEST_DIR/seed"
  git -C "$TEST_DIR/seed" remote add origin "$TEST_DIR/origin.git"
  git -C "$TEST_DIR/seed" push -q origin HEAD:main
  git clone -q -b main "$TEST_DIR/origin.git" "$repo"
  git -C "$TEST_DIR/seed" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m new
  git -C "$TEST_DIR/seed" push -q origin HEAD:main

  "$SCRIPT" >/dev/null

  local plist="$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
  local cmdv=() arg
  while IFS= read -r arg; do cmdv+=("$arg"); done < <(plist_args "$plist")
  [ "${#cmdv[@]}" -gt 1 ]

  (cd "$TEST_DIR" && "${cmdv[@]}" >/dev/null 2>&1)
  [ -n "$(git -C "$repo" for-each-ref refs/prefetch)" ]
}

# ── git doctor check ──────────────────────────────────────────────────

doctor_env() {
  FIX_MODE="${1:-false}"
  LIST_MODE=false
  pass_count=0; fail_count=0; fix_count=0; skip_count=0
  fail_messages=()
  OVERRIDES_FILE="$TEST_DIR/overrides"; : > "$OVERRIDES_FILE"
  pass() { pass_count=$((pass_count + 1)); }
  fail() { fail_count=$((fail_count + 1)); fail_messages+=("$1"); }
  fixed() { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }
  check() {
    local id="$1" desc="$2" t="$3" f="$4"
    if is_overridden "$id"; then skipped "$desc"; return; fi
    if eval "$t" >/dev/null 2>&1; then pass "$desc"; return; fi
    if [ "$FIX_MODE" = true ] && [ -n "$f" ] && eval "$f" >/dev/null 2>&1; then fixed "$desc"; return; fi
    fail "$id"
  }
  check_advisory() { :; }
  check_managed() { :; }
  check_symlink() { :; }
  export XCODE_LICENSE_PROBE=/usr/bin/true
}

@test "git doctor: git.maintenance_scheduler fails when unregistered and --fix registers the repos" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  doctor_env
  source "$REPO_ROOT/modules/git/doctor.sh"
  [[ " ${fail_messages[*]} " == *" git.maintenance_scheduler "* ]]

  doctor_env true
  source "$REPO_ROOT/modules/git/doctor.sh"
  [ "$fix_count" -ge 1 ]
  [[ " ${fail_messages[*]} " != *" git.maintenance_scheduler "* ]]
  [ "$(git config --global --get-all maintenance.repo)" = "$(cd "$DOTFILES_REPOS_DIR/tooling/dotfiles" && pwd -P)" ]
}

@test "git doctor: git.maintenance_scheduler is skipped when DOTFILES_GIT_MAINTENANCE=0" {
  make_launchctl_stub
  export DOTFILES_GIT_MAINTENANCE=0
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  doctor_env
  source "$REPO_ROOT/modules/git/doctor.sh"
  [ "$skip_count" -ge 1 ]
  [[ " ${fail_messages[*]} " != *" git.maintenance_scheduler "* ]]
  run git config --global --get-all maintenance.repo
  [ "$status" -eq 1 ]
  ! grep -qE '^(bootout|bootstrap) ' "$TEST_DIR/launchctl.calls"
}
