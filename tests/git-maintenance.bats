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
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  export DOTFILES_REPOS_DIR="$HOME/apps"
  unset BASH_ENV ENV DOTFILES_GIT_MAINTENANCE
  # Default to no launchd even on macOS (where /bin/launchctl always exists);
  # make_launchctl_stub opts a test into the stubbed scheduler.
  export DOTFILES_LAUNCHCTL="$TEST_DIR/no-launchctl"
  mkdir -p "$HOME/Library/LaunchAgents" "$DOTFILES_REPOS_DIR/tooling" "$TEST_DIR/bin"
  render_gitconfig
}

teardown() {
  rm -rf "$TEST_DIR"
}

# What `dotfiles apply` does to ~/.gitconfig, as far as this script cares: the
# whole file is written again, and it includes ~/.gitconfig.local.
render_gitconfig() {
  printf '[include]\n\tpath = ~/.gitconfig.local\n' > "$GIT_CONFIG_GLOBAL"
}

registrations() {
  git config --global --includes --get-all maintenance.repo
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

# assert_no_scheduler_writes: an absent launchctl.calls means the stub was
# never invoked (zero calls). A present log must be readable and contain no
# bootout or bootstrap; read errors fail rather than passing as zero calls.
assert_no_scheduler_writes() {
  local calls="$TEST_DIR/launchctl.calls" matches rc=0
  if [ ! -e "$calls" ] && [ ! -L "$calls" ]; then
    return 0
  fi
  matches="$(grep -E '^(bootout|bootstrap) ' "$calls")" || rc=$?
  case "$rc" in
    0)
      printf 'unexpected launchctl scheduler write:\n%s\n' "$matches" >&2
      return 1
      ;;
    1)
      return 0
      ;;
    *)
      printf 'could not read launchctl call log %s (grep status %s)\n' "$calls" "$rc" >&2
      return "$rc"
      ;;
  esac
}

# plist_args <plist>: ProgramArguments, one per line, without plutil.
plist_args() {
  awk '
    /<key>ProgramArguments<\/key>/ { on=1; next }
    on && /<string>/ { sub(/.*<string>/, ""); sub(/<\/string>.*/, ""); print }
    on && /<\/array>/ { exit }
  ' "$1"
}

# seed_hourly_plist: writes the hourly plist `git maintenance start` writes on
# macOS, so --check and stale-load logic also run on Linux CI (Git only writes
# LaunchAgent plists on macOS).
seed_hourly_plist() {
  local plist="$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist" h cal=""
  for h in $(seq 1 23); do
    cal="$cal<dict><key>Hour</key><integer>$h</integer><key>Minute</key><integer>17</integer></dict>"
  done
  cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>org.git-scm.git.hourly</string>
<key>ProgramArguments</key><array>
<string>/usr/bin/git</string>
<string>for-each-repo</string>
<string>--config=maintenance.repo</string>
<string>maintenance</string>
<string>run</string>
<string>--schedule=hourly</string>
</array>
<key>StartCalendarInterval</key><array>$cal</array>
</dict></plist>
PLIST
}

# seed_loaded_scheduler [hourly|daily]: what the launchctl stub's `print`
# returns for org.git-scm.git.hourly. Call after make_launchctl_stub.
seed_loaded_scheduler() {
  local schedule="${1:-hourly}"
  {
    printf 'gui/501/org.git-scm.git.hourly = {\n\tstate = not running\n\targuments = {\n'
    printf '\t\t/usr/bin/git\n\t\tfor-each-repo\n\t\t--config=maintenance.repo\n\t\tmaintenance\n\t\trun\n\t\t--schedule=%s\n' "$schedule"
    printf '\t}\n}\n'
  } > "$TEST_DIR/launchd/org.git-scm.git.hourly"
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
  [[ "$output" == *"dotfiles-git-maintenance [--check|--migrate]"* ]]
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
  regs="$(registrations)"
  [ "$regs" = "$want_alpha"$'\n'"$want_beta" ]
  [ "$(git -C "$want_alpha" config maintenance.strategy)" = "incremental" ]
  [ "$(git -C "$want_beta" config maintenance.strategy)" = "incremental" ]

  # Idempotent: a second run adds no duplicate maintenance.repo entries.
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(registrations)" = "$regs" ]
}

@test "registration never adds the caller's working directory" {
  make_launchctl_stub
  seed_hourly_plist
  seed_loaded_scheduler
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  local caller="$TEST_DIR/caller"
  init_repo "$caller"
  local want
  want="$(cd "$DOTFILES_REPOS_DIR/tooling/dotfiles" && pwd -P)"

  (cd "$caller" && "$SCRIPT" >/dev/null)

  local regs
  regs="$(registrations)"
  [ "$regs" = "$want" ]
}

@test "starting the scheduler from a caller repo never registers the caller" {
  [ -x /bin/launchctl ] || skip "git maintenance start writes LaunchAgents only on macOS"
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  local caller="$TEST_DIR/caller"
  init_repo "$caller"
  local want
  want="$(cd "$DOTFILES_REPOS_DIR/tooling/dotfiles" && pwd -P)"

  (cd "$caller" && "$SCRIPT" >/dev/null)

  local regs
  regs="$(registrations)"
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

@test "with launchctl, --check reports a missing scheduler and leaves a loaded one alone" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"

  run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing $HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"* ]]

  seed_hourly_plist
  seed_loaded_scheduler
  local plist="$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
  cp "$plist" "$TEST_DIR/hourly.before"

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already loaded"* ]]

  run "$SCRIPT" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"org.git-scm.git.hourly loaded"* ]]

  assert_no_scheduler_writes
  cmp "$TEST_DIR/hourly.before" "$plist"
}

@test "git maintenance start writes and bootstraps the hourly plist" {
  [ -x /bin/launchctl ] || skip "git maintenance start writes LaunchAgents only on macOS"
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local plist="$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
  assert_file "$plist"
  run plist_args "$plist"
  [ "$status" -eq 0 ]
  [[ "$output" == *"for-each-repo"* ]]
  [[ "$output" == *"--config=maintenance.repo"* ]]
  [[ "$output" == *"--schedule=hourly"* ]]
  grep -q '^bootstrap ' "$TEST_DIR/launchctl.calls"
}

@test "a stale live scheduler is reported by --check and reloaded" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  seed_hourly_plist
  seed_loaded_scheduler daily

  run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"runs other arguments than"* ]]

  if [ -x /bin/launchctl ]; then
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    run "$SCRIPT" --check
    [ "$status" -eq 0 ]
  fi
}

@test "registrations survive a new ~/.gitconfig, with the timer on or off" {
  grep -qF 'path = ~/.gitconfig.local' "$REPO_ROOT/dot_gitconfig.tmpl"
  make_launchctl_stub
  seed_hourly_plist
  seed_loaded_scheduler
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  init_repo "$DOTFILES_REPOS_DIR/tooling/beta"
  run "$SCRIPT"
  [ "$status" -eq 0 ]

  render_gitconfig
  [ "$(registrations | wc -l | tr -d ' ')" -eq 2 ]

  rm -f "$HOME/Library/LaunchAgents/"org.git-scm.git.*.plist
  DOTFILES_GIT_MAINTENANCE=0 run "$SCRIPT"
  [ "$status" -eq 0 ]
  render_gitconfig
  [ "$(registrations | wc -l | tr -d ' ')" -eq 2 ]
  [ -z "$(compgen -G "$HOME/Library/LaunchAgents/org.git-scm.git.*.plist")" ]
}

@test "the pre-render script moves old lines out of ~/.gitconfig once" {
  git config --global --add maintenance.repo "$DOTFILES_REPOS_DIR/alpha"
  git config --global --add maintenance.repo "$DOTFILES_REPOS_DIR/beta"
  local script="$REPO_ROOT/.chezmoiscripts/run_before_20-git-maintenance-repos.sh"

  CHEZMOI_SOURCE_DIR="$REPO_ROOT" DOTFILES_GIT_MAINTENANCE=0 run bash "$script"
  [ "$status" -eq 0 ]
  CHEZMOI_SOURCE_DIR="$REPO_ROOT" run bash "$script"
  [ "$status" -eq 0 ]
  render_gitconfig

  [ "$(registrations)" = "$DOTFILES_REPOS_DIR/alpha"$'\n'"$DOTFILES_REPOS_DIR/beta" ]
}

@test "DOTFILES_GIT_MAINTENANCE=0 opts out without touching git config or launchd" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  DOTFILES_GIT_MAINTENANCE=0 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled"* ]]
  run registrations
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_DIR/launchctl.calls" ]
}

@test "the scheduler command prefetches new commits into refs/prefetch" {
  local repo="$DOTFILES_REPOS_DIR/tooling/dotfiles"
  git init -q --bare "$TEST_DIR/origin.git"
  init_repo "$TEST_DIR/seed"
  git -C "$TEST_DIR/seed" remote add origin "$TEST_DIR/origin.git"
  git -C "$TEST_DIR/seed" push -q origin HEAD:main
  git clone -q -b main "$TEST_DIR/origin.git" "$repo"
  git -C "$TEST_DIR/seed" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m new
  git -C "$TEST_DIR/seed" push -q origin HEAD:main

  local cmdv=() arg
  if [ -x /bin/launchctl ]; then
    make_launchctl_stub
    "$SCRIPT" >/dev/null
    while IFS= read -r arg; do cmdv+=("$arg"); done < <(plist_args "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist")
  else
    (cd "$repo" && git maintenance register)
    cmdv=(git for-each-repo --config=maintenance.repo maintenance run --schedule=hourly)
  fi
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
  seed_hourly_plist
  seed_loaded_scheduler
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  doctor_env
  source "$REPO_ROOT/modules/git/doctor.sh"
  [[ " ${fail_messages[*]} " == *" git.maintenance_scheduler "* ]]

  doctor_env true
  source "$REPO_ROOT/modules/git/doctor.sh"
  [ "$fix_count" -ge 1 ]
  [[ " ${fail_messages[*]} " != *" git.maintenance_scheduler "* ]]
  [ "$(registrations)" = "$(cd "$DOTFILES_REPOS_DIR/tooling/dotfiles" && pwd -P)" ]
}

@test "git doctor: --fix starts a missing scheduler on macOS" {
  [ -x /bin/launchctl ] || skip "git maintenance start writes LaunchAgents only on macOS"
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  doctor_env true
  source "$REPO_ROOT/modules/git/doctor.sh"
  [ "$fix_count" -ge 1 ]
  [[ " ${fail_messages[*]} " != *" git.maintenance_scheduler "* ]]
  assert_file "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
}

@test "git doctor: git.maintenance_scheduler is skipped when DOTFILES_GIT_MAINTENANCE=0" {
  make_launchctl_stub
  export DOTFILES_GIT_MAINTENANCE=0
  init_repo "$DOTFILES_REPOS_DIR/tooling/dotfiles"
  doctor_env
  source "$REPO_ROOT/modules/git/doctor.sh"
  [ "$skip_count" -ge 1 ]
  [[ " ${fail_messages[*]} " != *" git.maintenance_scheduler "* ]]
  run registrations
  [ "$status" -eq 1 ]
  assert_no_scheduler_writes
}

@test "assert_no_scheduler_writes allows no calls, catches a bootstrap write, and keeps read errors visible" {
  make_launchctl_stub
  run assert_no_scheduler_writes
  [ "$status" -eq 0 ]

  seed_hourly_plist
  seed_loaded_scheduler
  "$DOTFILES_LAUNCHCTL" print "gui/501/org.git-scm.git.hourly" >/dev/null
  run assert_no_scheduler_writes
  [ "$status" -eq 0 ]

  "$DOTFILES_LAUNCHCTL" bootstrap "gui/501" "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
  run assert_no_scheduler_writes
  [ "$status" -eq 1 ]
  [[ "$output" == *"unexpected launchctl scheduler write:"* ]]
  [[ "$output" == *"bootstrap gui/501"* ]]

  rm -f "$TEST_DIR/launchctl.calls"
  mkdir "$TEST_DIR/launchctl.calls"
  run assert_no_scheduler_writes
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not read launchctl call log"* ]]
}

@test "git maintenance false stops an installed schedule and keeps registrations" {
  make_launchctl_stub
  init_repo "$DOTFILES_REPOS_DIR/alpha"
  seed_hourly_plist
  local git_path
  git_path="$(command -v git)"
  "$git_path" config --global --add maintenance.repo "$DOTFILES_REPOS_DIR/alpha"
  printf '#!/bin/bash\nprintf "false\\n"\n' > "$TEST_DIR/stub/chezmoi"
  cat > "$TEST_DIR/stub/git" <<STUB
#!/bin/bash
if [ "\$*" = 'maintenance stop' ]; then
  echo stop >> "$TEST_DIR/git.calls"
  rm -f "\$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist"
else
  exec "$git_path" "\$@"
fi
STUB
  chmod +x "$TEST_DIR/stub/"{chezmoi,git}
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/git.calls")" = stop ]
  [ ! -e "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist" ]
  [ "$(registrations)" = "$DOTFILES_REPOS_DIR/alpha" ]
  assert_no_scheduler_writes
}

@test "git maintenance false still succeeds when git maintenance stop fails" {
  make_launchctl_stub
  seed_hourly_plist
  printf '#!/bin/bash\nprintf "false\\n"\n' > "$TEST_DIR/stub/chezmoi"
  local git_path
  git_path="$(command -v git)"
  cat > "$TEST_DIR/stub/git" <<STUB
#!/bin/bash
[ "\$*" = 'maintenance stop' ] && exit 1
exec "$git_path" "\$@"
STUB
  chmod +x "$TEST_DIR/stub/"{chezmoi,git}
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Git maintenance disabled"* ]]
  [[ "$output" == *"Could not stop Git's maintenance scheduler"* ]]
  [ -e "$HOME/Library/LaunchAgents/org.git-scm.git.hourly.plist" ]
  assert_no_scheduler_writes
}

@test "a broken .git folder gives a warning and the next repo is still registered (#1676)" {
  mkdir -p "$DOTFILES_REPOS_DIR/aaa-broken/.git"
  init_repo "$DOTFILES_REPOS_DIR/zzz-good"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Skipped $DOTFILES_REPOS_DIR/aaa-broken"* ]] || { echo "$output"; return 1; }
  registrations | grep -q 'zzz-good'
  run bash "$SCRIPT" --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
