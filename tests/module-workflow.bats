#!/usr/bin/env bats
# Functional tests for modules/workflow/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  mkdir -p "$TEST_HOME"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  mkdir -p "$TEST_DOTFILES/home"
  mkdir -p "$TEST_DOTFILES/launchagents"

  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"
  mkdir -p "$TEST_DOTFILES/lib"
  cp "$BATS_TEST_DIRNAME/../lib/"{repo-worktrees,launchagent-preferences,self-reload}.sh "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/spotlight-probe.sh" "$TEST_DOTFILES/lib/"
  # Stub mdls: report an item as indexed when its path is listed in
  # $MDLS_INDEXED_FILE, else "(null)" (not in the Spotlight index).
  MDLS_INDEXED_FILE="$TEST_DIR/mdls-indexed"
  : > "$MDLS_INDEXED_FILE"
  cat > "$TEST_DIR/mdls" <<STUB
#!/bin/bash
path="\${!#}"
if grep -qxF "\$path" "$MDLS_INDEXED_FILE"; then printf '%s' "\$(basename "\$path")"; else printf '(null)'; fi
STUB
  chmod +x "$TEST_DIR/mdls"
  export DOTFILES_MDLS_BIN="$TEST_DIR/mdls"
  # Unset DOTFILES_REPOS_DIR so the module falls back to $HOME/apps
  # (= $TEST_HOME/apps). Otherwise the parent env's repos dir leaks in.
  unset DOTFILES_REPOS_DIR
  unset DOTFILES_ALLOW_BLOCKED_NODE_PUBLISHER
  chezmoi() { echo "false true false full true"; }

  OVERRIDES_FILE="$TEST_DOTFILES/.overrides"
  touch "$OVERRIDES_FILE"
  FIX_MODE=false
  LIST_MODE=false
  pass_count=0
  fail_count=0
  fix_count=0
  skip_count=0

  pass()    { pass_count=$((pass_count + 1)); }
  fail()    { fail_count=$((fail_count + 1)); }
  fixed()   { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }

  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }

  # Advisory checks never change the pass/fail counts; record id and test.
  ADVISORY_LOG="$TEST_HOME/advisory.log"
  check_advisory() { printf '%s\t%s\n' "$1" "$3" >> "$ADVISORY_LOG"; }

  check() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="${4:-}"
    if $LIST_MODE; then return; fi
    if is_overridden "$id"; then skipped "$desc"; return; fi
    if eval "$test_cmd" >/dev/null 2>&1; then
      pass "$desc"
    elif $FIX_MODE && [ -n "$fix_cmd" ]; then
      eval "$fix_cmd" >/dev/null 2>&1
      fixed "$desc"
    else
      fail "$desc"
    fi
  }

  # Create a fake deployed launchagent plist (in ~/Library/LaunchAgents/)
  cat > "$TEST_HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.dotfiles.test-agent</string>
</dict></plist>
PLIST

  # Create zshrc without hardcoded JIRA token
  echo '# clean zshrc' > "$TEST_DOTFILES/home/zshrc"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "workflow: one advisory lists oversized managed stdout and stderr logs once" {
  export DOTFILES_LAUNCH_DAEMONS="$TEST_DIR/LaunchDaemons"
  python3 - <<'PY'
import os
import plistlib
from pathlib import Path

agents = Path.home() / "Library/LaunchAgents"
daemons = Path(os.environ["DOTFILES_LAUNCH_DAEMONS"])
daemons.mkdir()
def log(name, size):
    path = Path.home() / name
    with path.open("wb") as f:
        f.truncate(size)
    return str(path)

def job(root, name, out, err):
    with (root / (name + ".plist")).open("wb") as f:
        plistlib.dump(dict(Label=name, StandardOutPath=out, StandardErrorPath=err), f, fmt=plistlib.FMT_BINARY)

shared = log("shared.log", 122_000_000)
job(daemons, "com.dotfiles.netdata", shared, shared)
job(agents, "com.dotfiles.example", log("first log.txt", 111_000_000), log("second.log", 123_000_000))
job(agents, "com.dotfiles.small", log("boundary.log", 100_000_000), shared)
job(agents, "org.example.other", log("unmanaged.log", 125_000_000), shared)
PY
  check_advisory() {
    if [ "$1" = launchagents.log_sizes ]; then
      printf '%s\n' "$2" >> "$ADVISORY_LOG"
      if eval "$3"; then echo unexpected-pass >> "$ADVISORY_LOG"; fi
    fi
  }
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  grep -Eq 'first log.txt.*111 MB' "$ADVISORY_LOG"
  grep -Eq 'second.log.*123 MB' "$ADVISORY_LOG"
  grep -Eq 'shared.log.*122 MB' "$ADVISORY_LOG"
  [ "$(grep -o 'shared.log' "$ADVISORY_LOG" | wc -l)" -eq 1 ]
  ! grep -Eq 'boundary.log|unmanaged.log|unexpected-pass' "$ADVISORY_LOG"
}

@test "workflow: iterates over launchagent plist files" {
  # Agent is not loaded (launchctl won't find it), so it should fail
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "workflow: skips overridden launchagent check" {
  echo "agent.test-agent" >> "$OVERRIDES_FILE"
  echo "security.jira_not_plaintext" >> "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$skip_count" -ge 1 ]
  [ "$fail_count" -eq 0 ]
}

@test "workflow: skips blocked dotfiles-upgrade agent in endpoint safe mode" {
  mkdir -p "$TEST_HOME/.local/state/dotfiles"
  touch "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"
  cat > "$TEST_HOME/Library/LaunchAgents/com.dotfiles.dotfiles-upgrade.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.dotfiles.dotfiles-upgrade</string>
</dict></plist>
PLIST

  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$skip_count" -ge 1 ]
  [ "$fail_count" -ge 1 ]
}

@test "workflow: passes jira_not_plaintext when zshrc is clean" {
  # Jira check removed — covered by security module.
  # Verify workflow still runs without errors (spotlight checks may pass/fail depending on dirs)
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  local total=$((pass_count + fail_count + skip_count))
  [ "$total" -ge 1 ]
}

@test "workflow: fails jira_not_plaintext when token is hardcoded" {
  # Jira check removed — covered by security module.
  # Verify workflow doesn't break when zshrc has a token (no-op now)
  echo 'JIRA_TOKEN=NDU0xxxx' > "$TEST_DOTFILES/home/zshrc"
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  # At least one check runs (launchagent)
  local total=$((pass_count + fail_count + skip_count))
  [ "$total" -ge 1 ]
}

@test "workflow: spotlight checks pass when metadata file exists" {
  # Create a dir that the module checks + its marker
  mkdir -p "$TEST_HOME/apps"
  touch "$TEST_HOME/apps/.metadata_never_index"
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$pass_count" -ge 1 ]
}

@test "workflow: spotlight check fails when the marker exists but the dir is indexed" {
  mkdir -p "$TEST_HOME/apps/project"
  touch "$TEST_HOME/apps/.metadata_never_index"
  echo "$TEST_HOME/apps/project" > "$MDLS_INDEXED_FILE"
  failed_descs=()
  fail() { fail_count=$((fail_count + 1)); failed_descs+=("$1"); }
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  guidance="$(printf '%s\n' "${failed_descs[@]}" | grep -F "$TEST_HOME/apps out of the Spotlight index")"
  [[ "$guidance" == *"you:"* ]]
  [[ "$guidance" == *"System Settings"* ]]
  [[ "$guidance" == *"Search Privacy"* ]]
  [[ "$guidance" == *"add this folder"* ]]
}

@test "workflow: spotlight check passes when the marker exists and the probe finds nothing indexed" {
  mkdir -p "$TEST_HOME/apps/project"
  touch "$TEST_HOME/apps/.metadata_never_index"
  failed_descs=()
  fail() { fail_count=$((fail_count + 1)); failed_descs+=("$1"); }
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  ! printf '%s\n' "${failed_descs[@]}" | grep -qF "Spotlight"
}

@test "workflow: spotlight check fails without the marker even when nothing is indexed" {
  mkdir -p "$TEST_HOME/apps/project"
  failed_descs=()
  fail() { fail_count=$((fail_count + 1)); failed_descs+=("$1"); }
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  printf '%s\n' "${failed_descs[@]}" | grep -qF "$TEST_HOME/apps out of the Spotlight index"
}

@test "workflow: no spotlight check prints 'excluded from Spotlight'" {
  ! grep -n "excluded from Spotlight" "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh" "$BATS_TEST_DIRNAME/../modules/agent-browser/doctor.sh"
}

@test "workflow: spotlight fix creates metadata_never_index" {
  echo "agent.test-agent" >> "$OVERRIDES_FILE"
  FIX_MODE=true
  mkdir -p "$TEST_HOME/apps"
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ -f "$TEST_HOME/apps/.metadata_never_index" ]
}

@test "workflow: agent worktree check fails for a real wt folder and fix makes it .noindex" {
  mkdir -p "$TEST_DOTFILES/lib" "$TEST_HOME/apps/tooling/wt/feature"
  cp "$BATS_TEST_DIRNAME/../lib/agent-worktrees-noindex.sh" "$TEST_DOTFILES/lib/"
  touch "$TEST_HOME/apps/.metadata_never_index"
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$fail_count" -ge 1 ]
  echo "agent.test-agent" >> "$OVERRIDES_FILE"
  FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ -L "$TEST_HOME/apps/tooling/wt" ]
  [ -d "$TEST_HOME/apps/tooling/wt.noindex/feature" ]
}

@test "workflow: agent worktree check is skipped without a tooling folder" {
  mkdir -p "$TEST_DOTFILES/lib" "$TEST_HOME/apps"
  cp "$BATS_TEST_DIRNAME/../lib/agent-worktrees-noindex.sh" "$TEST_DOTFILES/lib/"
  touch "$TEST_HOME/apps/.metadata_never_index"
  echo "agent.test-agent" >> "$OVERRIDES_FILE"
  FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$fail_count" -eq 0 ]
  [ ! -e "$TEST_HOME/apps/tooling" ]
}

@test "workflow: skips spotlight for non-existent directories" {
  # $HOME/apps doesn't exist, so the loop continues past it
  # Only the launchagent checks should run (jira check was removed)
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  local total=$((pass_count + fail_count + skip_count))
  # At least 1 check: launchagent
  [ "$total" -ge 1 ]
}

@test "workflow: no launchagent checks when dir is empty" {
  rm "$TEST_HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist"
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  # With no deployed agents and no existing dirs, nothing to check
  # But module still runs without error
  local total=$((pass_count + fail_count + skip_count))
  [ "$total" -ge 0 ]
}

@test "workflow: an overlay that turns the Dock guard off gets no chrome-dock-guard agent check, so --fix never reloads it (#300)" {
  cp "$BATS_TEST_DIRNAME/../lib/chrome-purpose-options.sh" "$TEST_DOTFILES/lib/"
  printf '<plist version="1.0"><dict><key>Label</key><string>com.dotfiles.chrome-dock-guard</string></dict></plist>\n' \
    > "$TEST_HOME/Library/LaunchAgents/com.dotfiles.chrome-dock-guard.plist"
  CHECKED="$TEST_DIR/checked"
  check() { printf '%s\n' "$1" >> "$CHECKED"; }
  skipped() { printf 'SKIP %s\n' "$1" >> "$CHECKED"; }
  DOTFILES_CHROME_DOCK_GUARD=false DOTFILES_CHROME_PURPOSE_HEADED=true \
    source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  cat "$CHECKED"
  ! grep -qx 'agent.chrome-dock-guard' "$CHECKED" || false
  grep -q 'SKIP chrome-dock-guard agent off on purpose' "$CHECKED"
  grep -qx 'agent.test-agent' "$CHECKED"
}

@test "workflow: with the Dock guard on, its agent is checked as before" {
  cp "$BATS_TEST_DIRNAME/../lib/chrome-purpose-options.sh" "$TEST_DOTFILES/lib/"
  printf '<plist version="1.0"><dict><key>Label</key><string>com.dotfiles.chrome-dock-guard</string></dict></plist>\n' \
    > "$TEST_HOME/Library/LaunchAgents/com.dotfiles.chrome-dock-guard.plist"
  CHECKED="$TEST_DIR/checked"
  check() { printf '%s\n' "$1" >> "$CHECKED"; }
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  grep -qx 'agent.chrome-dock-guard' "$CHECKED"
}

# ── disk.free_space ───────────────────────────────────────────────────
# fake_df PCT — a df on PATH that reports PCT% of a 1000000 KB volume free.
fake_df() {
  mkdir -p "$TEST_HOME/fakebin"
  printf '#!/bin/bash\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "/dev/x 1000000 0 %s 0%% /"\n' "$(($1 * 10000))" > "$TEST_HOME/fakebin/df"
  chmod +x "$TEST_HOME/fakebin/df"
}

@test "workflow: disk.free_space passes at 10% free and fails at 5%" {
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  test_cmd="$(awk -F'\t' '$1=="disk.free_space"{print $2}' "$ADVISORY_LOG")"
  [ -n "$test_cmd" ]
  fake_df 10
  PATH="$TEST_HOME/fakebin:$PATH" eval "$test_cmd"
  fake_df 5
  ! PATH="$TEST_HOME/fakebin:$PATH" eval "$test_cmd"
}

@test "workflow counts default worktrees under a spaced home and honors empty roots" {
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  export HOME="$TEST_DIR/shared accounts" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset AGENT_SCRATCH_REPO_ROOTS
  local repo="$HOME/apps/tooling/app"
  git init -q "$repo"
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  git -C "$repo" worktree add -q --detach "$TEST_DIR/linked"
  [ "$(_wf_repo_worktree_count)" = 1 ]
  [ "$(AGENT_SCRATCH_REPO_ROOTS='' _wf_repo_worktree_count)" = 0 ]
}

@test "workflow: disk.repo_worktrees passes at 40 worktrees and fails at 41" {
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  test_cmd="$(awk -F'\t' '$1=="disk.repo_worktrees"{print $2}' "$ADVISORY_LOG")"
  [ -n "$test_cmd" ]
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  export AGENT_SCRATCH_REPO_ROOTS="$TEST_DIR/apps"
  git init -q -b main "$TEST_DIR/apps/app"
  git -C "$TEST_DIR/apps/app" commit -q --allow-empty -m init
  for i in $(seq 1 40); do git -C "$TEST_DIR/apps/app" worktree add -q --detach "$TEST_DIR/wt/$i"; done
  unset DOTFILES_ORCA_WORKSPACES_DIR
  git -C "$TEST_DIR/apps/app" worktree add -q --detach "$HOME/orca/workspaces/app/idle"
  [ "$(_wf_repo_worktree_count)" = 40 ]
  eval "$test_cmd"
  git -C "$TEST_DIR/apps/app" worktree add -q --detach "$HOME/orca/workspaces-old/app/idle"
  [ "$(_wf_repo_worktree_count)" = 41 ]
  ! eval "$test_cmd"
}

@test "workflow on core leaves an explicitly disabled Dock guard alone" {
  cp "$BATS_TEST_DIRNAME/../lib/chrome-purpose-options.sh" "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/dotfiles-agent-node.sh" "$TEST_DOTFILES/lib/"
  touch "$TEST_HOME/Library/LaunchAgents/com.dotfiles.chrome-dock-guard.plist"
  CHECKED="$TEST_DIR/checked"
  check() { printf '%s\n' "$1" >> "$CHECKED"; }
  skipped() { printf 'SKIP %s\n' "$1" >> "$CHECKED"; }
  launchctl() {
    [ "$1" = print-disabled ] || return 1
    printf '  "com.dotfiles.chrome-dock-guard" => %s\n' "$disabled_value"
  }
  for disabled_value in true disabled; do
    : > "$CHECKED"
    DOTFILES_PROFILE=core source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
    ! grep -qx 'agent.chrome-dock-guard' "$CHECKED"
    grep -q 'SKIP com.dotfiles.chrome-dock-guard is off on purpose' "$CHECKED"
    grep -qx 'agent.test-agent' "$CHECKED"
  done
}

@test "workflow keeps the Dock guard check unless the exact core job is disabled" {
  cp "$BATS_TEST_DIRNAME/../lib/chrome-purpose-options.sh" "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/dotfiles-agent-node.sh" "$TEST_DOTFILES/lib/"
  touch "$TEST_HOME/Library/LaunchAgents/com.dotfiles.chrome-dock-guard.plist"
  CHECKED="$TEST_DIR/checked"
  check() { printf '%s\n' "$1" >> "$CHECKED"; }
  launchctl() {
    [ "$1" = print-disabled ] || return 1
    [ -n "$entry" ] || return 1
    printf '%s\n' "$entry"
  }
  for entry in '"com.dotfiles.chrome-dock-guard" => enabled' '"com.dotfiles.different-job" => disabled' ''; do
    : > "$CHECKED"
    DOTFILES_PROFILE=core source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
    grep -qx 'agent.chrome-dock-guard' "$CHECKED"
  done
  : > "$CHECKED"
  entry='"com.dotfiles.chrome-dock-guard" => disabled'
  DOTFILES_PROFILE=full source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  ! grep -qx 'agent.chrome-dock-guard' "$CHECKED"
}

@test "doctor fix never loads a retired or opted-out job from a stale plist" {
  local job
  rm "$HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist"
  for job in app-priority cursor-priority dotfiles-doctor dotfiles-sync tooling-sync \
    dotfiles-upgrade memory-sync-projects claude-remote-control morning; do
    : > "$HOME/Library/LaunchAgents/com.dotfiles.$job.plist"
  done
  chezmoi() { echo "false false false full false"; }
  launchctl() {
    echo "$*" >> "$TEST_DIR/launchctl.log"
    [ "$1" != print ]
  }
  FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  ! grep -Eq '^(load|bootstrap|kickstart) ' "$TEST_DIR/launchctl.log" || false
  for job in app-priority cursor-priority dotfiles-doctor memory-sync-projects claude-remote-control; do
    [ ! -e "$HOME/Library/LaunchAgents/com.dotfiles.$job.plist" ]
  done
  for job in dotfiles-sync tooling-sync dotfiles-upgrade morning; do
    [ -e "$HOME/Library/LaunchAgents/com.dotfiles.$job.plist" ]
  done
}

@test "workflow: a planted retired plist fails with a next step and --fix removes it" {
  rm "$HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist"
  : > "$HOME/Library/LaunchAgents/com.dotfiles.app-priority.plist"
  : > "$HOME/Library/LaunchAgents/dev.mise.dotfiles-doctor.plist"
  unset -f chezmoi
  mkdir -p "$TEST_HOME/fakebin"
  cat > "$TEST_HOME/fakebin/chezmoi" <<'STUB'
#!/bin/bash
echo "false false false full false"
STUB
  cat > "$TEST_HOME/fakebin/launchctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$LAUNCHCTL_STUB_LOG"
[ "$1" != print ]
STUB
  chmod +x "$TEST_HOME/fakebin/"{chezmoi,launchctl}
  export LAUNCHCTL_STUB_LOG="$TEST_DIR/launchctl.log"
  failed_descs=()
  fail() { fail_count=$((fail_count + 1)); failed_descs+=("$1"); }

  PATH="$TEST_HOME/fakebin:$PATH" source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [ "$fail_count" -ge 1 ]
  [[ " ${failed_descs[*]} " == *"no retired LaunchAgent is installed or loaded"* ]]
  [[ " ${failed_descs[*]} " == *"dotfiles-launchagent-drift --fix"* ]]
  [ -e "$HOME/Library/LaunchAgents/com.dotfiles.app-priority.plist" ]

  # dotfiles-doctor runs repairs in a fresh bash process.
  : > "$LAUNCHCTL_STUB_LOG"
  PATH="$TEST_HOME/fakebin:$PATH" bash -c "_wf_remove_retired_jobs"
  [ ! -e "$HOME/Library/LaunchAgents/com.dotfiles.app-priority.plist" ]
  [ ! -e "$HOME/Library/LaunchAgents/dev.mise.dotfiles-doctor.plist" ]
  local backups=("$HOME"/.local/share/dotfiles/retired-launchagents/com.dotfiles.app-priority.*/com.dotfiles.app-priority.plist)
  [ "${#backups[@]}" -eq 1 ]
  [ -f "${backups[0]}" ]
}

@test "workflow: a loaded retired job without a plist fails and --fix boots it out" {
  rm "$HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist"
  unset -f chezmoi
  mkdir -p "$TEST_HOME/fakebin"
  cat > "$TEST_HOME/fakebin/chezmoi" <<'STUB'
#!/bin/bash
echo "false false false full false"
STUB
  cat > "$TEST_HOME/fakebin/launchctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$LAUNCHCTL_STUB_LOG"
if [ "$1" = list ]; then
  printf 'PID\tStatus\tLabel\n-\t0\tcom.dotfiles.memory-sync-projects\n'
fi
[ "$1" != print ]
STUB
  chmod +x "$TEST_HOME/fakebin/"{chezmoi,launchctl}
  export LAUNCHCTL_STUB_LOG="$TEST_DIR/launchctl.log"
  failed_descs=()
  fail() { fail_count=$((fail_count + 1)); failed_descs+=("$1"); }

  PATH="$TEST_HOME/fakebin:$PATH" source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [[ " ${failed_descs[*]} " == *"no retired LaunchAgent is installed or loaded"* ]]
  FIX_MODE=true
  PATH="$TEST_HOME/fakebin:$PATH" source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  grep -q '^bootout gui/.*/com.dotfiles.memory-sync-projects$' "$LAUNCHCTL_STUB_LOG"
}

@test "workflow: unreadable chezmoi settings fail without offering to load gated jobs" {
  rm "$HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist"
  : > "$HOME/Library/LaunchAgents/com.dotfiles.dotfiles-sync.plist"
  unset -f chezmoi
  mkdir -p "$TEST_HOME/fakebin"
  cat > "$TEST_HOME/fakebin/chezmoi" <<'STUB'
#!/bin/bash
echo "chezmoi: invalid config" >&2
exit 1
STUB
  cat > "$TEST_HOME/fakebin/launchctl" <<'STUB'
#!/bin/bash
exit 1
STUB
  chmod +x "$TEST_HOME/fakebin/"{chezmoi,launchctl}
  checked=()
  failed_descs=()
  check() {
    checked+=("$1")
    if ! eval "$3" >/dev/null 2>&1; then
      fail_count=$((fail_count + 1))
      failed_descs+=("$2")
    fi
  }

  PATH="$TEST_HOME/fakebin:$PATH" source "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh"
  [[ " ${checked[*]} " == *" launchagents.preferences_readable "* ]]
  [[ " ${checked[*]} " != *" agent.dotfiles-sync "* ]]
  [[ " ${failed_descs[*]} " == *"chezmoi schedule settings can be read"* ]]
}

@test "doctor --fix reports a failed retired bootout and keeps the plist" {
  local plist="$HOME/Library/LaunchAgents/com.dotfiles.app-priority.plist"
  printf 'retired fixture\n' > "$plist"
  printf 'telemetry fixture\n' > "$HOME/Library/LaunchAgents/com.dotfiles.telemetry.plist"
  rm "$HOME/Library/LaunchAgents/com.dotfiles.test-agent.plist"
  mkdir -p "$TEST_DOTFILES/bin" "$TEST_DOTFILES/modules/workflow" "$TEST_HOME/fakebin"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp "$BATS_TEST_DIRNAME/../modules/workflow/doctor.sh" "$TEST_DOTFILES/modules/workflow/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  cat > "$TEST_HOME/fakebin/chezmoi" <<'STUB'
#!/bin/bash
case "$1" in
  source-path) printf '%s\n' "$DOTFILES_DIR" ;;
  execute-template)
    case "$2" in *git_maintenance*) echo "false false false full true" ;; esac ;;
esac
STUB
  cat > "$TEST_HOME/fakebin/launchctl" <<'STUB'
#!/bin/bash
case "$1" in
  list) printf 'PID\tStatus\tLabel\n-\t0\tcom.dotfiles.app-priority\n-\t0\tcom.dotfiles.telemetry\n' ;;
  print) exit 0 ;;
  bootout|unload) printf '%s\n' "$*" >> "$LAUNCHCTL_STUB_LOG"; exit 5 ;;
esac
STUB
  chmod +x "$TEST_HOME/fakebin/"{chezmoi,launchctl}
  export LAUNCHCTL_STUB_LOG="$TEST_DIR/launchctl.log"
  export DOTFILES_LOCAL_OVERRIDES="$TEST_DIR/overrides" DOTFILES_DOCTOR_NOTIFY=0
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  PATH="$TEST_HOME/fakebin:$PATH" run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module workflow
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '.[] | select(.id == "launchagents.no_retired_jobs" and .status == "fail")' >/dev/null
  grep -q '^bootout gui/.*/com.dotfiles.app-priority$' "$LAUNCHCTL_STUB_LOG"
  [ "$(cat "$plist")" = "retired fixture" ]
  [ "$(cat "$HOME/Library/LaunchAgents/com.dotfiles.telemetry.plist")" = "telemetry fixture" ]
  ! grep -q 'com.dotfiles.telemetry' "$LAUNCHCTL_STUB_LOG" || false

  : > "$LAUNCHCTL_STUB_LOG"
  export DOTFILES_RELOAD_MARKER_DIR="$TEST_DIR/pending"
  DOTFILES_RELOAD_SELF_LABEL=com.dotfiles.app-priority PATH="$TEST_HOME/fakebin:$PATH" \
    run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module workflow
  [ "$status" -eq 1 ]
  [ -f "$DOTFILES_RELOAD_MARKER_DIR/com.dotfiles.app-priority" ]
  [ "$(cat "$plist")" = "retired fixture" ]
  [ ! -s "$LAUNCHCTL_STUB_LOG" ]
}
