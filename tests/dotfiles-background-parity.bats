#!/usr/bin/env bats
# bin/dotfiles-background-parity (#1424): a read-only snapshot of the background
# setup, a compare against another Mac's snapshot, and the stale-plist list.
# Each Mac is a fixture HOME with its own launchd state file. A launchctl stub
# stands in for launchd and a chezmoi stub renders @HOME@ in a template, so
# nothing real is loaded.

REPO="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  ROOT="$TEST_DIR/repo"
  mkdir -p "$ROOT/bin" "$ROOT/lib" "$ROOT/launchagents" "$ROOT/.chezmoiscripts" "$TEST_DIR/bin"
  cp "$REPO/bin/dotfiles-background-parity" "$ROOT/bin/"
  cp "$REPO/lib/"{background-parity,launchagent-preferences}.sh "$ROOT/lib/"
  # The real skip rules (should_skip_agent) decide which jobs a Mac wants.
  cp "$REPO/.chezmoiscripts/run_onchange_launchagents.sh.tmpl" "$ROOT/.chezmoiscripts/"
  SCRIPT="$ROOT/bin/dotfiles-background-parity"

  # launchd state is one file per Mac: the labels that are loaded.
  cat > "$TEST_DIR/bin/launchctl" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$HOME/.launchctl-calls"
touch "$HOME/.loaded"
case "$1" in
  print) grep -qx "${2##*/}" "$HOME/.loaded" || exit 113 ;;
  print-disabled) cat "$HOME/.disabled" 2>/dev/null || true ;;
  list) printf 'PID\tStatus\tLabel\n'; awk '{ print "-\t0\t" $0 }' "$HOME/.loaded" ;;
esac
exit 0
STUB
  # chezmoi renders @HOME@ only, like the home directory in a real template.
  cat > "$TEST_DIR/bin/chezmoi" <<'STUB'
#!/bin/bash
[ "$1" = execute-template ] || exit 0
sed "s|@HOME@|$HOME|g"
STUB
  cat > "$TEST_DIR/bin/pmset" <<'STUB'
#!/bin/bash
cat "$HOME/.pmset" 2>/dev/null
STUB
  chmod +x "$TEST_DIR/bin/"{launchctl,chezmoi,pmset}
  export PATH="$TEST_DIR/bin:$PATH"
  export DOTFILES_LAUNCHCTL="$TEST_DIR/bin/launchctl"
  export DOTFILES_PMSET_BIN="$TEST_DIR/bin/pmset"
  export DOTFILES_TELEMETRY_STATE="$TEST_DIR/no-telemetry.json"

  job_template gui-path
  job_template morning
  job_template capslock-control
}

teardown() { rm -rf "$TEST_DIR"; }

# job_template <short>: the source of a job. A template renders @HOME@.
job_template() {
  cat > "$ROOT/launchagents/com.dotfiles.$1.plist.tmpl" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>com.dotfiles.$1</string>
<key>Program</key><string>@HOME@/apps/dotfiles/launchagents/bin/dotfiles-$1</string>
<key>ProgramArguments</key><array><string>@HOME@/apps/dotfiles/launchagents/bin/dotfiles-$1</string><string>/bin/bash</string></array>
</dict></plist>
PLIST
}

# mac <name> <profile>: switch to a fixture Mac. A full profile with the
# morning schedule on wants morning; a core profile does not.
mac() {
  export HOME="$TEST_DIR/$1"
  mkdir -p "$HOME/Library/LaunchAgents"
  : > "$HOME/.loaded"
  : > "$HOME/.launchctl-calls"
  export DOTFILES_PARITY_SETTINGS="profile=${2:-full}
auto_sync=true
morning_schedule=true
morning_hour=8
dotfiles_dir=apps/dotfiles
capslock_control=true"
}

# install_job <short>: render the job into this Mac and load it.
install_job() {
  sed "s|@HOME@|$HOME|g" "$ROOT/launchagents/com.dotfiles.$1.plist.tmpl" > "$HOME/Library/LaunchAgents/com.dotfiles.$1.plist"
  printf 'com.dotfiles.%s\n' "$1" >> "$HOME/.loaded"
}

# uninstall_job <short>: remove the job's plist and unload it.
uninstall_job() {
  rm -f "$HOME/Library/LaunchAgents/com.dotfiles.$1.plist"
  grep -vx "com.dotfiles.$1" "$HOME/.loaded" > "$HOME/.loaded.new" || true
  mv "$HOME/.loaded.new" "$HOME/.loaded"
}

# healthy_mac <name> <profile>: all wanted jobs installed and loaded.
healthy_mac() {
  mac "$1" "${2:-full}"
  install_job gui-path
  install_job capslock-control
  [ "${2:-full}" != full ] || install_job morning
}

# line <regex>: the output has a matching line.
line() { printf '%s\n' "$output" | grep -Eq -- "$1"; }

@test "history parity uses the owner default and saved ages on either profile" {
  job_template agent-history
  for profile in core full; do
    healthy_mac main "$profile"
    DOTFILES_PARITY_SETTINGS+=$'\nowner_machine=true'
    run "$SCRIPT"
    line '^job com.dotfiles.agent-history want=on state=missing '
    DOTFILES_PARITY_SETTINGS+=$'\nagent_history_days=0'
    run "$SCRIPT"
    line '^job com.dotfiles.agent-history want=off state=off '
    mac other "$profile"
    DOTFILES_PARITY_SETTINGS+=$'\nowner_machine=false\nagent_history_days=21'
    run "$SCRIPT"
    line '^job com.dotfiles.agent-history want=on state=missing '
  done
}

@test "a snapshot lists each job with want, state, launcher name and a plist hash" {
  healthy_mac main
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "# dotfiles background-parity v1" ]
  line '^job com.dotfiles.gui-path want=on state=loaded name=dotfiles-gui-path plist=[0-9a-f]{64}$'
  line '^job com.dotfiles.morning want=on state=loaded name=dotfiles-morning plist=[0-9a-f]{64}$'
  line '^setting profile=full$'
}

@test "a job that settings turn off shows as off, and a missing wanted job as missing" {
  healthy_mac core core
  uninstall_job capslock-control
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  line '^job com.dotfiles.morning want=off state=off name=- plist=-$'
  line '^job com.dotfiles.capslock-control want=on state=missing name=- plist=-$'
}

@test "the dashboards setting decides whether its jobs are wanted" {
  job_template mac-dashboard
  healthy_mac main
  export DOTFILES_PARITY_SETTINGS="$DOTFILES_PARITY_SETTINGS
dashboards=true"
  install_job mac-dashboard
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  line '^job com.dotfiles.mac-dashboard want=on state=loaded '
}

@test "a launchd-disabled job shows as disabled" {
  healthy_mac main
  printf '\t"com.dotfiles.gui-path" => disabled\n' > "$HOME/.disabled"
  : > "$HOME/.loaded"
  run "$SCRIPT"
  line '^job com.dotfiles.gui-path want=on state=disabled '
}

@test "a snapshot holds no home path, no host name and no environment value" {
  healthy_mac main
  sed -i.bak 's|</dict></plist>|<key>EnvironmentVariables</key><dict><key>TOKEN</key><string>s3cret-value</string></dict></dict></plist>|' \
    "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"
  rm -f "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist.bak"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"s3cret-value"* ]]
  [[ "$output" != *"$HOME"* ]]
  [[ "$output" != *"$(hostname)"* ]]
}

@test "the plist hash is the same on two Macs that have different home paths" {
  healthy_mac main
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second
  "$SCRIPT" > "$TEST_DIR/second.snap"
  [ "$(grep '^job ' "$TEST_DIR/main.snap")" = "$(grep '^job ' "$TEST_DIR/second.snap")" ]
}

@test "retired, unexpected and agentbrew jobs are listed" {
  healthy_mac main
  local agents="$HOME/Library/LaunchAgents"
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' > "$agents/com.dotfiles.heal-stuck-agents.plist"
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' > "$agents/com.dotfiles.mystery.plist"
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string><key>ProgramArguments</key><array><string>/opt/bin/uvx</string></array></dict></plist>\n' > "$agents/com.agentbrew.mcp-memory.plist"
  printf 'com.agentbrew.mcp-memory\n' >> "$HOME/.loaded"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  line '^retired com.dotfiles.heal-stuck-agents$'
  line '^unexpected com.dotfiles.mystery$'
  line '^agentbrew com.agentbrew.mcp-memory state=loaded name=uvx plist=[0-9a-f]{64}$'
}

@test "the power settings dotfiles manages are listed, and absent keys show a dash" {
  healthy_mac main
  cat > "$HOME/.pmset" <<'PMSET'
Battery Power:
 lidwake              1
 sleep                15
 displaysleep         15
AC Power:
 sleep                1
 womp                 0
 ignored              9
PMSET
  run "$SCRIPT"
  line '^power ac sleep=1$'
  line '^power ac womp=0$'
  line '^power ac powermode=-$'
  line '^power battery sleep=15$'
  line '^power battery lidwake=1$'
  [[ "$output" != *ignored* ]]
}

@test "the snapshot is read-only: launchd is only asked to print or list" {
  healthy_mac main
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  ! grep -Eq '^(bootstrap|bootout|load|unload|kickstart|enable|disable) ' "$HOME/.launchctl-calls"
}

@test "compare: the same setup has 0 drift and exits 0" {
  healthy_mac main
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 0 ]
  [ "$output" = "summary: 0 drift, 0 intended" ]
}

@test "compare: each difference names the one command that fixes it" {
  healthy_mac main
  cat > "$HOME/.pmset" <<'PMSET'
AC Power:
 sleep                1
PMSET
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' > "$HOME/Library/LaunchAgents/com.agentbrew.mcp-memory.plist"
  printf 'com.agentbrew.mcp-memory\n' >> "$HOME/.loaded"
  "$SCRIPT" > "$TEST_DIR/main.snap"

  healthy_mac second
  uninstall_job gui-path
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' > "$HOME/Library/LaunchAgents/com.dotfiles.heal-stuck-agents.plist"
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' > "$HOME/Library/LaunchAgents/com.dotfiles.agent-keepawake.plist"
  printf '<plist version="1.0"><dict><key>Label</key><string>x</string></dict></plist>\n' > "$HOME/Library/LaunchAgents/com.dotfiles.mystery.plist"
  printf 'AC Power:\n sleep                5\n' > "$HOME/.pmset"
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"

  [ "$status" -eq 1 ]
  line '^drift job com.dotfiles.gui-path: missing\. Fix: dotfiles apply$'
  line '^drift retired com.dotfiles.heal-stuck-agents: .* Fix: dotfiles-launchagent-drift --fix$'
  line '^drift retired com.dotfiles.agent-keepawake: .* Fix: dotfiles-retire-keepawake$'
  line '^drift unexpected com.dotfiles.mystery: .* Fix: dotfiles apply$'
  line '^drift agentbrew com.agentbrew.mcp-memory: in the snapshot, not here\. Fix: agentbrew sync$'
  line '^drift power ac sleep: here=5 snapshot=1\. Fix: manual step: .*sudo'
  [ "${lines[${#lines[@]}-1]}" = "summary: 6 drift, 0 intended" ]
}

@test "compare: a difference that a setting causes is intended, not drift" {
  healthy_mac main full
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second core
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 0 ]
  line '^intended setting profile: here=core snapshot=full$'
  line '^intended job com.dotfiles.morning: this Mac turns it off, the snapshot turned it on'
  [ "${lines[${#lines[@]}-1]}" = "summary: 0 drift, 2 intended" ]
}

@test "compare: an installed job that this Mac settings turn off is drift" {
  healthy_mac main core
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second core
  # Installed here although the core profile turns it off.
  install_job morning
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 1 ]
  line '^drift job com.dotfiles.morning: installed, but this Mac settings turn it off\. Fix: dotfiles apply$'
}

@test "compare: a plist that differs with the same settings is drift" {
  healthy_mac main
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second
  sed -i.bak 's|/bin/bash|/bin/zsh|' "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"
  rm -f "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist.bak"
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 1 ]
  line '^drift job com.dotfiles.gui-path: the plist differs from the snapshot\. Fix: dotfiles apply$'
}

@test "compare: a plist that differs because a plist setting differs is intended" {
  healthy_mac main
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second
  export DOTFILES_PARITY_SETTINGS="${DOTFILES_PARITY_SETTINGS/dotfiles_dir=apps\/dotfiles/dotfiles_dir=apps/tooling/dotfiles}"
  sed -i.bak 's|/bin/bash|/bin/zsh|' "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"
  rm -f "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist.bak"
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 0 ]
  line '^intended job com.dotfiles.gui-path: the plist differs because setting dotfiles_dir differs$'
}

@test "compare: a job disabled in launchd names the manual step" {
  healthy_mac main
  "$SCRIPT" > "$TEST_DIR/main.snap"
  healthy_mac second
  printf '\t"com.dotfiles.gui-path" => disabled\n' > "$HOME/.disabled"
  : > "$HOME/.loaded"
  install_job morning
  install_job capslock-control
  run "$SCRIPT" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 1 ]
  line "^drift job com.dotfiles.gui-path: disabled in launchd\. Fix: launchctl enable gui/$(id -u)/com.dotfiles.gui-path \(manual step\), then dotfiles apply$"
}

@test "compare: a file that is not a snapshot is refused" {
  healthy_mac main
  echo "hello" > "$TEST_DIR/not-a-snapshot"
  run "$SCRIPT" --compare "$TEST_DIR/not-a-snapshot"
  [ "$status" -eq 2 ]
  [[ "$output" == *"not a background-parity v1 snapshot"* ]]
  run "$SCRIPT" --compare "$TEST_DIR/missing"
  [ "$status" -eq 2 ]
  run "$SCRIPT" --compare
  [ "$status" -eq 2 ]
  run "$SCRIPT" --bogus
  [ "$status" -eq 2 ]
}

@test "stale: history uses the owner default and respects a saved zero" {
  healthy_mac main
  job_template agent-history
  install_job agent-history
  printf 'old\n' > "$HOME/Library/LaunchAgents/com.dotfiles.agent-history.plist"
  DOTFILES_PARITY_SETTINGS+=$'\nowner_machine=true'
  run "$SCRIPT" --stale
  [ "$status" -eq 1 ]
  line '^stale com.dotfiles.agent-history: older than its template'
  DOTFILES_PARITY_SETTINGS+=$'\nagent_history_days=0'
  run "$SCRIPT" --stale
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "stale: an installed plist older than its template is listed" {
  healthy_mac main
  printf '<plist version="1.0"><dict><key>Label</key><string>old</string></dict></plist>\n' > "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"
  run "$SCRIPT" --stale
  [ "$status" -eq 1 ]
  line '^stale com.dotfiles.gui-path: older than its template\. Fix: dotfiles apply'
  [[ "$output" != *morning* ]]
}

@test "stale: current plists, jobs that settings turn off and disabled jobs are not listed" {
  healthy_mac main core
  run "$SCRIPT" --stale
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # morning is off here: an old plist for it is not this check's business.
  printf 'old\n' > "$HOME/Library/LaunchAgents/com.dotfiles.morning.plist"
  # A job disabled in launchd is left alone, like apply does.
  printf '\t"com.dotfiles.gui-path" => disabled\n' > "$HOME/.disabled"
  printf 'old\n' > "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"
  run "$SCRIPT" --stale
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "dotfiles background-parity is listed in the dispatcher, help and telemetry names" {
  grep -q '^  background-parity)$' "$REPO/bin/dotfiles"
  grep -q '^  background-parity \[--compare FILE\]' "$REPO/bin/dotfiles"
  grep -q 'COMMAND_NAMES=.* background-parity ' "$REPO/bin/dotfiles-telemetry"
}
