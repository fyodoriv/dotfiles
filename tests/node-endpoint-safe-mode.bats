#!/usr/bin/env bats

setup() {
  # The dotfiles BASH_ENV hook prepends real shim dirs, and DOTFILES_REPOS_DIR
  # points the agentbrew shim at a real checkout. Keep tests hermetic.
  unset BASH_ENV ENV DOTFILES_REPOS_DIR
  export TEST_HOME="$BATS_TEST_TMPDIR/home"
  export FAKE_BIN="$BATS_TEST_TMPDIR/bin"
  export LAUNCHCTL_LOG="$BATS_TEST_TMPDIR/launchctl.log"
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$FAKE_BIN"

  cat >"$FAKE_BIN/uname" <<'EOF'
#!/bin/bash
echo Darwin
EOF
  cat >"$FAKE_BIN/node" <<EOF
#!/bin/bash
# fake-publisher: node-foundation
touch "$BATS_TEST_TMPDIR/node-executed"
exit 99
EOF
  # Binaries marked node-foundation report the blocked Team ID; others report
  # a different publisher.
  cat >"$FAKE_BIN/codesign" <<'EOF'
#!/bin/bash
target="${*: -1}"
if grep -q 'fake-publisher: node-foundation' "$target" 2>/dev/null; then
  cat >&2 <<'SIG'
Authority=Developer ID Application: Node.js Foundation (HX7739G8FX)
TeamIdentifier=HX7739G8FX
SIG
else
  cat >&2 <<'SIG'
Authority=Developer ID Application: Example Packager (EXAMPLE123)
TeamIdentifier=EXAMPLE123
SIG
fi
EOF
  export AGENT_NODE_DIR="$BATS_TEST_TMPDIR/agent-node/bin"
  mkdir -p "$AGENT_NODE_DIR"
  cat >"$AGENT_NODE_DIR/node" <<EOF
#!/bin/bash
touch "$BATS_TEST_TMPDIR/agent-node-executed"
exit 0
EOF
  chmod +x "$AGENT_NODE_DIR/node"
  # Fake launchctl: logs every call and keeps the disabled labels in a file,
  # one per line, so print-disabled answers like launchd does.
  export LAUNCHD_DISABLED="$BATS_TEST_TMPDIR/launchd-disabled"
  : >"$LAUNCHD_DISABLED"
  cat >"$FAKE_BIN/launchctl" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"$LAUNCHCTL_LOG"
case "\$1" in
  print-disabled)
    printf '\tdisabled services = {\n'
    while IFS= read -r label; do
      printf '\t\t"%s" => disabled\n' "\$label"
    done <"$LAUNCHD_DISABLED"
    printf '\t}\n'
    ;;
  disable) printf '%s\n' "\${2##*/}" >>"$LAUNCHD_DISABLED" ;;
  enable)
    grep -vxF "\${2##*/}" "$LAUNCHD_DISABLED" >"$LAUNCHD_DISABLED.tmp"
    mv "$LAUNCHD_DISABLED.tmp" "$LAUNCHD_DISABLED"
    ;;
esac
exit 0
EOF
  chmod +x "$FAKE_BIN/uname" "$FAKE_BIN/node" "$FAKE_BIN/codesign" "$FAKE_BIN/launchctl"
}

# Write a LaunchAgent plist whose program and PATH are given.
write_job() {
  local label="$1" program="$2" job_path="$3"
  cat >"$TEST_HOME/Library/LaunchAgents/$label.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array><string>$program</string><string>cli.js</string></array>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$job_path</string></dict>
</dict></plist>
EOF
}

@test "blocked Node helper preserves the uvx memory daemon and disables Node jobs" {
  touch \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist" \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.competitor-watch.plist" \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.mcp-memory.plist" \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.mcp-memory-maintain.plist" \
    "$TEST_HOME/Library/LaunchAgents/com.dotfiles.dotfiles-upgrade.plist"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Disabled 3 unattended agentbrew job(s)"* ]]
  [ -f "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked" ]
  [ ! -e "$BATS_TEST_TMPDIR/node-executed" ]
  ! grep -q 'com.agentbrew.mcp-memory$' "$LAUNCHCTL_LOG" || false
  grep -q 'disable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
  grep -q 'bootout gui/.*/com.agentbrew.competitor-watch' "$LAUNCHCTL_LOG"
  grep -q 'disable gui/.*/com.agentbrew.mcp-memory-maintain' "$LAUNCHCTL_LOG"
  grep -q 'disable gui/.*/com.dotfiles.dotfiles-upgrade' "$LAUNCHCTL_LOG"
  grep -q 'bootout gui/.*/com.dotfiles.dotfiles-upgrade' "$LAUNCHCTL_LOG"
}

@test "apply-time agentbrew sync exits before blocked Node executes" {
  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 CHEZMOI_SOURCE_DIR="$PWD" \
    bash .chezmoiscripts/run_after_agentbrew-sync.sh

  [ "$status" -eq 0 ]
  [[ "$output" == *"agentbrew sync skipped"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/node-executed" ]
}

@test "doctor gates Node-dependent modules behind explicit exception opt-in" {
  grep -q 'DOTFILES_ALLOW_BLOCKED_NODE_PUBLISHER' bin/dotfiles-doctor
  grep -q 'agentbrew|agentbrew-\*|resilience' bin/dotfiles-doctor
  grep -q '_agentbrew_runtime_allowed' bin/dotfiles-doctor
  grep -q 'Node.js Foundation publisher is blocked' bin/dotfiles-doctor
}

@test "standalone doctor health footer does not execute blocked agentbrew runtime" {
  cat >"$FAKE_BIN/agentbrew" <<EOF
#!/bin/bash
touch "$BATS_TEST_TMPDIR/agentbrew-executed"
exit 99
EOF
  cat >"$FAKE_BIN/chezmoi" <<'EOF'
#!/bin/bash
case "$1" in
  execute-template) echo true ;;
  doctor) exit 0 ;;
esac
EOF
  chmod +x "$FAKE_BIN/agentbrew" "$FAKE_BIN/chezmoi"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    bin/dotfiles-doctor --module agentbrew

  [ "$status" -eq 0 ]
  [[ "$output" == *"agentbrew skipped: Node.js Foundation publisher is blocked"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/node-executed" ]
  [ ! -e "$BATS_TEST_TMPDIR/agentbrew-executed" ]
}

@test "security doctor verifies recurring Node safe mode and unloaded jobs" {
  grep -q 'security.recurring_automation_no_blocked_node' modules/security/doctor.sh
  grep -q 'security.blocked_node_jobs_unloaded' modules/security/doctor.sh
  grep -q 'security.node_publisher_exception' modules/security/doctor.sh
  grep -q 'com.agentbrew.mcp-memory' modules/security/doctor.sh
}

@test "TASKS pre-commit lint never spawns blocked Node" {
  # Since #72 the hook skips npx only where the endpoint marker exists.
  grep -q 'endpoint-node-publisher-blocked' git-hooks/pre-commit
  grep -q 'TASKS.md lint skipped' git-hooks/pre-commit
}

@test "agent Node opt-in keeps agentbrew jobs on that Node and still stops Topgrade" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"
  touch "$TEST_HOME/Library/LaunchAgents/com.dotfiles.dotfiles-upgrade.plist"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Disabled 0 unattended agentbrew job(s)"* ]]
  [[ "$output" == *"approved agent Node $AGENT_NODE_DIR/node"* ]]
  [ -f "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked" ]
  ! grep -q 'disable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG" || false
  grep -q 'enable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
  grep -q 'disable gui/.*/com.dotfiles.dotfiles-upgrade' "$LAUNCHCTL_LOG"
  [ ! -e "$BATS_TEST_TMPDIR/node-executed" ]
}

@test "safe mode off: a disabled job on the approved agent Node is enabled again" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Re-enabled com.agentbrew.check"*"approved agent Node $AGENT_NODE_DIR/node"* ]]
  grep -q 'enable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
  ! grep -q 'disable gui/' "$LAUNCHCTL_LOG" || false
  [ ! -s "$LAUNCHD_DISABLED" ]
  [ ! -e "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked" ]
}

@test "safe mode off: a disabled job that runs the blocked Node stays off" {
  write_job com.agentbrew.check "$FAKE_BIN/node" "$FAKE_BIN:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" != *"Re-enabled"* ]]
  ! grep -q 'enable gui/' "$LAUNCHCTL_LOG" || false
  grep -qx com.agentbrew.check "$LAUNCHD_DISABLED"
}

@test "safe mode off without an agent Node leaves launchd alone" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$LAUNCHCTL_LOG" ]
}

@test "apply-time sync enables a job that sync moved onto the agent Node" {
  # Before sync the job runs the blocked Node; the fake sync rewrites it onto
  # the approved agent Node, as agentbrew does through the shim.
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  mv "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist" "$BATS_TEST_TMPDIR/rewritten.plist"
  write_job com.agentbrew.check "$FAKE_BIN/node" "$FAKE_BIN:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"
  cat >"$FAKE_BIN/agentbrew" <<EOF
#!/bin/bash
[ "\$1" = sync ] && cp "$BATS_TEST_TMPDIR/rewritten.plist" "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist"
exit 0
EOF
  chmod +x "$FAKE_BIN/agentbrew"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    CHEZMOI_SOURCE_DIR="$PWD" DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bash .chezmoiscripts/run_after_agentbrew-sync.sh

  [ "$status" -eq 0 ]
  [[ "$output" == *"Re-enabled com.agentbrew.check"* ]]
  grep -q 'enable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
  [ ! -s "$LAUNCHD_DISABLED" ]
}

@test "agent Node opt-in still disables a job whose program is the blocked Node" {
  write_job com.agentbrew.check "$FAKE_BIN/node" "$AGENT_NODE_DIR:/usr/bin:/bin"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Disabled 1 unattended agentbrew job(s)"* ]]
  grep -q 'disable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
}

@test "agent Node signed by the blocked publisher is ignored" {
  write_job com.agentbrew.check "$FAKE_BIN/node" "$FAKE_BIN:/usr/bin:/bin"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 DOTFILES_AGENT_NODE_BIN="$FAKE_BIN/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Disabled 1 unattended agentbrew job(s)"* ]]
  [[ "$output" != *"approved agent Node"* ]]
}

@test "missing agent Node path is ignored" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 DOTFILES_AGENT_NODE_BIN="$BATS_TEST_TMPDIR/missing/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Disabled 1 unattended agentbrew job(s)"* ]]
  grep -q 'disable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
}

@test "apply-time agentbrew sync runs on the approved agent Node" {
  cat >"$FAKE_BIN/agentbrew" <<EOF
#!/bin/bash
command -v node >>"$BATS_TEST_TMPDIR/agentbrew-node"
exit 0
EOF
  chmod +x "$FAKE_BIN/agentbrew"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 CHEZMOI_SOURCE_DIR="$PWD" \
    DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bash .chezmoiscripts/run_after_agentbrew-sync.sh

  [ "$status" -eq 0 ]
  [[ "$output" != *"agentbrew sync skipped"* ]]
  [[ "$output" == *"agentbrew sync uses approved agent Node"* ]]
  [ "$(sort -u "$BATS_TEST_TMPDIR/agentbrew-node")" = "$AGENT_NODE_DIR/node" ]
  [ ! -e "$BATS_TEST_TMPDIR/node-executed" ]
}

@test "doctor runs the agentbrew module and footer on the approved agent Node" {
  cat >"$FAKE_BIN/agentbrew" <<EOF
#!/bin/bash
command -v node >>"$BATS_TEST_TMPDIR/agentbrew-node"
exit 0
EOF
  cat >"$FAKE_BIN/chezmoi" <<'EOF'
#!/bin/bash
case "$1" in
  execute-template) echo true ;;
  doctor) exit 0 ;;
esac
EOF
  chmod +x "$FAKE_BIN/agentbrew" "$FAKE_BIN/chezmoi"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bin/dotfiles-doctor --module agentbrew

  [[ "$output" != *"skipped: Node.js Foundation publisher is blocked"* ]]
  [ -s "$BATS_TEST_TMPDIR/agentbrew-node" ]
  [ "$(sort -u "$BATS_TEST_TMPDIR/agentbrew-node")" = "$AGENT_NODE_DIR/node" ]
  [ ! -e "$BATS_TEST_TMPDIR/node-executed" ]
}

@test "launchagent check flags a job whose program is the blocked Node" {
  source lib/dotfiles-agent-node.sh
  write_job com.agentbrew.check "$FAKE_BIN/node" "/usr/bin:/bin"
  PATH="$FAKE_BIN:$PATH" dotfiles_launchagent_runs_blocked_node \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist"
}

@test "launchagent check passes a job that runs only the approved Node" {
  source lib/dotfiles-agent-node.sh
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  ! PATH="$FAKE_BIN:$PATH" dotfiles_launchagent_runs_blocked_node \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist"
}

@test "security doctor only requires blocked-Node jobs to be unloaded" {
  grep -q 'dotfiles_launchagent_runs_blocked_node' modules/security/doctor.sh
  grep -q 'dotfiles_agent_node_bin' modules/security/doctor.sh
}

@test "launchagent check passes a job whose blocked fnm bin follows the approved Node" {
  source lib/dotfiles-agent-node.sh
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:$FAKE_BIN:/usr/bin:/bin"
  ! PATH="$FAKE_BIN:$PATH" dotfiles_launchagent_runs_blocked_node \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist"
}

@test "launchagent check flags a job whose first node on PATH is the blocked one" {
  source lib/dotfiles-agent-node.sh
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$FAKE_BIN:$AGENT_NODE_DIR:/usr/bin:/bin"
  PATH="$FAKE_BIN:$PATH" dotfiles_launchagent_runs_blocked_node \
    "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist"
}

@test "agent Node opt-in keeps a job whose blocked fnm bin follows the approved Node" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:$FAKE_BIN:/usr/bin:/bin"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bin/dotfiles-disable-blocked-node-automation

  [ "$status" -eq 0 ]
  [[ "$output" == *"Disabled 0 unattended agentbrew job(s)"* ]]
  ! grep -q 'disable gui/.*/com.agentbrew.check' "$LAUNCHCTL_LOG"
}

# Source the security module with check helpers that only record check ids.
security_check_ids() {
  env -i HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_DIR="$PWD" DOTFILES_MODULE_DIR="$PWD" "$@" \
    /bin/bash -c '
      check() { echo "$1"; }
      check_advisory() { echo "$1"; }
      check_symlink() { echo "$1"; }
      check_managed() { echo "$1"; }
      pass() { :; }; fail() { :; }; fixed() { :; }; skipped() { :; }; audit_warn() { :; }
      is_overridden() { return 1; }
      FIX_MODE=false; LIST_MODE=false; QUIET_MODE=true
      source modules/security/doctor.sh
    ' 2>/dev/null
}

@test "unmanaged Mac with official Node does not require Node jobs unloaded" {
  run security_check_ids
  [[ "$output" != *"security.blocked_node_jobs_unloaded"* ]]
}

@test "managed endpoint with official Node requires Node jobs unloaded" {
  run security_check_ids DOTFILES_MANAGED_ENDPOINT=1
  [[ "$output" == *"security.blocked_node_jobs_unloaded"* ]]
}

# Source the security module; print the agent Node job check as
# "result|description|fix", running only that check's test command.
security_agent_node_check() {
  env -i HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_DIR="$PWD" DOTFILES_MODULE_DIR="$PWD" "$@" \
    /bin/bash -c '
      check() {
        [ "$1" = security.agent_node_jobs_enabled ] || return 0
        if eval "$3" >/dev/null 2>&1; then r=pass; else r=fail; fi
        printf "%s|%s|%s\n" "$r" "$2" "$4"
      }
      check_advisory() { :; }; check_symlink() { :; }; check_managed() { :; }
      pass() { :; }; fail() { :; }; fixed() { :; }; skipped() { :; }; audit_warn() { :; }
      is_overridden() { return 1; }
      FIX_MODE=false; LIST_MODE=false; QUIET_MODE=true
      source modules/security/doctor.sh
    ' 2>/dev/null
}

@test "security doctor fails when a job is disabled while an approved agent Node exists" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"

  run security_agent_node_check DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node"

  [[ "$output" == "fail|com.agentbrew.check disabled while an approved agent Node exists|"*"bin/dotfiles-disable-blocked-node-automation"* ]]
}

@test "security doctor passes when agent Node jobs are enabled" {
  write_job com.agentbrew.check "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"

  run security_agent_node_check DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node"

  [[ "$output" == "pass|agentbrew jobs on the approved agent Node are enabled|"* ]]
}

@test "security doctor ignores a disabled blocked-Node job and a missing agent Node" {
  write_job com.agentbrew.check "$FAKE_BIN/node" "$FAKE_BIN:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"

  run security_agent_node_check DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node"
  [[ "$output" == "pass|"* ]]

  run security_agent_node_check
  [ -z "$output" ]
}

# A fixture copy of the helper with a preference file where one label is off.
agent_node_off_fixture() {
  export FIXLIB="$BATS_TEST_TMPDIR/fixlib"
  mkdir -p "$FIXLIB"
  cp lib/dotfiles-agent-node.sh "$FIXLIB/"
  cat >"$FIXLIB/launchagent-preferences.sh" <<'PREFS'
launchagent_read_preferences() { :; }
launchagent_preference_off() { [ "$1" = com.agentbrew.off ]; }
PREFS
}

@test "a disabled job the owner setting keeps off is not enabled or listed" {
  agent_node_off_fixture
  write_job com.agentbrew.off "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  write_job com.agentbrew.on "$AGENT_NODE_DIR/node" "$AGENT_NODE_DIR:/usr/bin:/bin"
  printf '%s\n' com.agentbrew.off com.agentbrew.on >"$LAUNCHD_DISABLED"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_AGENT_NODE_BIN="$AGENT_NODE_DIR/node" \
    bash -c 'source "$FIXLIB/dotfiles-agent-node.sh"; dotfiles_agent_node_disabled_jobs; dotfiles_enable_agent_node_jobs'

  [ "$status" -eq 0 ]
  [[ "$output" == *"Re-enabled com.agentbrew.on"* ]]
  [[ "$output" != *"Re-enabled com.agentbrew.off"* ]]
  grep -q 'enable gui/.*/com.agentbrew.on' "$LAUNCHCTL_LOG"
  [ "$(grep -c 'enable gui/.*/com.agentbrew.off' "$LAUNCHCTL_LOG")" -eq 0 ]
  grep -qx com.agentbrew.off "$LAUNCHD_DISABLED"
}

@test "upgrade --dry-run previews safe mode without changing jobs (#1763)" {
  write_job com.agentbrew.check "$FAKE_BIN/node" "$FAKE_BIN"
  write_job com.dotfiles.dotfiles-upgrade /bin/bash /usr/bin

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" \
    DOTFILES_MANAGED_ENDPOINT=1 \
    bin/dotfiles-upgrade --dry-run

  [ "$status" -eq 0 ]
  [[ "$output" == *"Preview only. These jobs would be disabled. Nothing changed."* ]]
  [[ "$output" == *"com.agentbrew.check"* ]]
  [[ "$output" == *"com.dotfiles.dotfiles-upgrade"* ]]
  [[ "$output" == *"Software upgrade skipped"* ]]
  [[ "$output" != *"✓ Disabled"* ]]
  [ ! -e "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked" ]
  [ ! -s "$LAUNCHD_DISABLED" ]
  ! grep -qE '^(disable|bootout|enable) ' "$LAUNCHCTL_LOG" 2>/dev/null || false
}

@test "preview lists no job that is disabled already (#1766)" {
  write_job com.agentbrew.check "$FAKE_BIN/node" "$FAKE_BIN:/usr/bin:/bin"
  write_job com.agentbrew.other "$FAKE_BIN/node" "$FAKE_BIN:/usr/bin:/bin"
  echo com.agentbrew.check >"$LAUNCHD_DISABLED"

  run env HOME="$TEST_HOME" PATH="$FAKE_BIN:/usr/bin:/bin" DOTFILES_MANAGED_ENDPOINT=1 \
    bin/dotfiles-disable-blocked-node-automation --dry-run

  [ "$status" -eq 3 ]
  [[ "$output" == *"com.agentbrew.other"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"com.agentbrew.check"* ]] || { echo "$output"; return 1; }
}
