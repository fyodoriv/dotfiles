#!/usr/bin/env bats
# Tests for bin/dotfiles-reload-launchagents — ship-it Step 13 LaunchAgent reload.

RELOAD_CMD="$BATS_TEST_DIRNAME/../bin/dotfiles-reload-launchagents"

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  STUB_DIR="$TEST_DIR/stubs"
  mkdir -p "$TEST_HOME/Library/Application Support/Claude/claude-code"
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$STUB_DIR"

  cat > "$STUB_DIR/launchctl" << STUB
#!/bin/bash
echo "launchctl \$*" >> "$TEST_DIR/launchctl.log"
exit 0
STUB
  chmod +x "$STUB_DIR/launchctl"

  cat > "$STUB_DIR/pkill" << STUB
#!/bin/bash
echo "pkill \$*" >> "$TEST_DIR/pkill.log"
exit 0
STUB
  chmod +x "$STUB_DIR/pkill"

  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)"
  cat > "$STUB_DIR/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) printf '%s\n' "$REPO_ROOT" ;;
  execute-template)
    case "\$2" in
      *git_maintenance*) echo "false false false full true" ;;
      *keep_awake_tools*) [ -n "\${TEST_KEEP_AWAKE:-}" ] && echo "\$TEST_KEEP_AWAKE" || exit 1 ;;
      *is_enterprise*) echo "\${DOTFILES_IS_ENTERPRISE:-false}" ;;
      *profile*) echo "\${DOTFILES_PROFILE:-full}" ;;
    esac ;;
esac
STUB
  chmod +x "$STUB_DIR/chezmoi"

  export PATH="$STUB_DIR:$PATH"
  export ORIG_HOME="$HOME"
  export HOME="$TEST_HOME"
}

teardown() {
  export HOME="$ORIG_HOME"
  rm -rf "$TEST_DIR"
}

_deploy_core_plists() {
  local label
  for label in \
    com.dotfiles.gui-path \
    com.dotfiles.network-resilience \
    com.dotfiles.agent-keepawake \
      com.dotfiles.chrome-profile \
    com.dotfiles.agent-browser-chrome; do
    printf '%s\n' '<?xml version="1.0"?><plist/>' > "$TEST_HOME/Library/LaunchAgents/${label}.plist"
  done
}

@test "dotfiles-reload-launchagents exists and is executable" {
  [ -x "$RELOAD_CMD" ]
}

@test "dotfiles-reload-launchagents has bash shebang and strict mode" {
  head -1 "$RELOAD_CMD" | grep -q '#!/bin/bash'
  grep -q 'set -o errexit' "$RELOAD_CMD"
}

@test "--help shows usage and exits 0" {
  run bash "$RELOAD_CMD" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles-reload-launchagents"* ]]
  [[ "$output" == *"--kickstart"* ]]
  [[ "$output" == *"--kill-chrome"* ]]
}

@test "development checkout reload is report-only" {
  mkdir -p "$TEST_DIR/development"
  cat > "$STUB_DIR/chezmoi" <<STUB
#!/bin/bash
[ "\${1:-}" = "source-path" ] && printf '%s\n' "$TEST_DIR/development"
STUB
  chmod +x "$STUB_DIR/chezmoi"
  _deploy_core_plists

  DOTFILES_IS_ENTERPRISE=true run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"report-only outside the applied checkout"* ]]
  [ ! -f "$TEST_DIR/launchctl.log" ]
}

@test "bootstrap mode bootouts and bootstraps all core LaunchAgents" {
  _deploy_core_plists

  run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]

  [ -f "$TEST_DIR/launchctl.log" ]
  grep -c 'bootout' "$TEST_DIR/launchctl.log" | grep -q '^5$'
  grep -c 'bootstrap' "$TEST_DIR/launchctl.log" | grep -q '^5$'
  grep -q 'com.dotfiles.network-resilience' "$TEST_DIR/launchctl.log"
  grep -q 'com.dotfiles.gui-path' "$TEST_DIR/launchctl.log"
  grep -q 'com.dotfiles.agent-keepawake' "$TEST_DIR/launchctl.log"
  grep -q 'com.dotfiles.chrome-profile' "$TEST_DIR/launchctl.log"
  grep -q 'com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
  ! grep -q 'com.dotfiles.tooling-chrome' "$TEST_DIR/launchctl.log"
}

@test "dotfiles-reload-launchagents no longer manages dotfiles mcp-memory agents" {
  ! grep -q 'com.dotfiles.mcp-memory' "$RELOAD_CMD"
}

@test "kickstart mode uses kickstart -k instead of bootstrap" {
  _deploy_core_plists

  run bash "$RELOAD_CMD" --kickstart
  [ "$status" -eq 0 ]

  grep -q 'kickstart -k' "$TEST_DIR/launchctl.log"
  ! grep -q 'bootstrap' "$TEST_DIR/launchctl.log"
}

@test "--kill-chrome invokes pkill before bootstrap" {
  _deploy_core_plists

  run bash "$RELOAD_CMD" --kill-chrome
  [ "$status" -eq 0 ]

  [ -f "$TEST_DIR/pkill.log" ]
  grep -q 'remote-debugging-port=922' "$TEST_DIR/pkill.log"
}

@test "CDP Chrome bootstrap failure auto-retries with port-specific pkill" {
  _deploy_core_plists

  cat > "$STUB_DIR/launchctl" << STUB
#!/bin/bash
echo "launchctl \$*" >> "$TEST_DIR/launchctl.log"
if [[ "\$1" == bootstrap* ]] && [[ "\$3" == *agent-browser-chrome.plist ]]; then
  if ! grep -q 'agent-browser-chrome-retry' "$TEST_DIR/launchctl.log" 2>/dev/null; then
    echo "agent-browser-chrome-retry" >> "$TEST_DIR/launchctl.log"
    exit 1
  fi
fi
exit 0
STUB
  chmod +x "$STUB_DIR/launchctl"

  DOTFILES_IS_ENTERPRISE=true run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]

  grep -q 'remote-debugging-port=9223' "$TEST_DIR/pkill.log"
  grep -c 'bootstrap' "$TEST_DIR/launchctl.log" | grep -q '^6$'
}

@test "dry-run prints actions without calling launchctl" {
  _deploy_core_plists

  run bash "$RELOAD_CMD" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run]"* ]]
  ! grep -qE "launchctl (bootout|bootstrap|kickstart)" "$TEST_DIR/launchctl.log"
}

@test "missing plist is skipped with warning" {
  touch "$TEST_HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"

  run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip"* ]]
  grep -q 'com.dotfiles.gui-path' "$TEST_DIR/launchctl.log"
  ! grep -q 'com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log" || true
}

@test "profile-skipped agents are reported as not applicable, not as not deployed" {
  # A Mac without the enterprise flag: dotfiles apply skips chrome-profile
  # on purpose.
  local label
  for label in com.dotfiles.gui-path; do
    printf '%s\n' '<?xml version="1.0"?><plist/>' > "$TEST_HOME/Library/LaunchAgents/${label}.plist"
  done

  DOTFILES_IS_ENTERPRISE=false DOTFILES_PROFILE=full \
    run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"com.dotfiles.chrome-profile — not applicable for this profile"* ]]
  [[ "$output" != *"chrome-profile — plist not deployed"* ]]
}

@test "an agent apply should deploy still warns when its plist is missing" {
  DOTFILES_IS_ENTERPRISE=false DOTFILES_PROFILE=full \
    run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"com.dotfiles.gui-path — plist not deployed"* ]]
  [[ "$output" == *"run dotfiles apply first"* ]]
}

@test "missing agent-keepawake warns by default only on full (#1121)" {
  mkdir -p "$HOME/Library/Application Support/Claude/claude-code"
  unset DOTFILES_KEEP_AWAKE_TOOLS KEEP_AWAKE_TOOLS

  DOTFILES_PROFILE=full run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"com.dotfiles.agent-keepawake — plist not deployed ("*"agent-keepawake.plist missing; run dotfiles apply first)"* ]]

  DOTFILES_PROFILE=core run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"com.dotfiles.agent-keepawake — not applicable for this profile"* ]]
}

@test "missing agent-keepawake respects the chezmoi opt-in and opt-out (#1121)" {
  mkdir -p "$HOME/Library/Application Support/Claude/claude-code"
  unset DOTFILES_KEEP_AWAKE_TOOLS KEEP_AWAKE_TOOLS
  cat > "$STUB_DIR/chezmoi" <<STUB
#!/bin/bash
case "\$1" in
  source-path) echo "$REPO_ROOT" ;;
  execute-template)
    if [[ "\$2" == *keep_awake_tools* ]]; then echo "\$TEST_KEEP_AWAKE"; else echo "false false false full true"; fi ;;
esac
STUB

  DOTFILES_PROFILE=core TEST_KEEP_AWAKE=true run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"com.dotfiles.agent-keepawake — plist not deployed"* ]]

  DOTFILES_PROFILE=full TEST_KEEP_AWAKE=false run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"com.dotfiles.agent-keepawake — not applicable for this profile"* ]]
}

@test "reload list holds only dotfiles-owned agents (no watchman)" {
  ! grep -q 'com.github.facebook.watchman' "$RELOAD_CMD"
}

# A running agent Chrome whose loaded job matches its plist (#310): the
# launchctl stub prints that job, nothing for the others.
_running_chrome() {
  local loaded_port="$1"
  _deploy_core_plists
  /usr/bin/plutil -create xml1 "$TEST_HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  /usr/bin/plutil -insert ProgramArguments -array "$TEST_HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  /usr/bin/plutil -insert ProgramArguments.0 -string /x/chrome "$TEST_HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  /usr/bin/plutil -insert ProgramArguments.1 -string --remote-debugging-port=9223 "$TEST_HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  /usr/bin/plutil -insert EnvironmentVariables -dictionary "$TEST_HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  /usr/bin/plutil -insert EnvironmentVariables.LANG -string "${PLIST_LANG:-C.UTF-8}" "$TEST_HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  cat > "$STUB_DIR/launchctl" << STUB
#!/bin/bash
echo "launchctl \$*" >> "$TEST_DIR/launchctl.log"
if [ "\$1" = print ] && [ "\${2##*/}" = com.dotfiles.agent-browser-chrome ]; then
  printf 'x = {\n\tstate = running\n\targuments = {\n\t\t/x/chrome\n\t\t--remote-debugging-port=$loaded_port\n\t}\n\tenvironment = {\n\t\tLANG => C.UTF-8\n\t\tXPC_SERVICE_NAME => x\n\t}\n}\n'
fi
exit 0
STUB
  chmod +x "$STUB_DIR/launchctl"
}

@test "a running agent Chrome whose plist is unchanged is not restarted (#310)" {
  _running_chrome 9223
  run bash "$RELOAD_CMD"
  echo "$output"
  [ "$status" -eq 0 ]
  ! grep -q 'bootout gui/[0-9]*/com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
  ! grep -q 'bootstrap .*com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
  [[ "$output" == *"com.dotfiles.agent-browser-chrome is running and unchanged"* ]]
  grep -q 'bootout gui/[0-9]*/com.dotfiles.gui-path' "$TEST_DIR/launchctl.log"
}

@test "a running agent Chrome whose plist changed is reloaded" {
  _running_chrome 9999
  run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  grep -q 'bootout gui/[0-9]*/com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
}

@test "--kill-chrome restarts the agent Chrome even when unchanged" {
  _running_chrome 9223
  run bash "$RELOAD_CMD" --kill-chrome
  [ "$status" -eq 0 ]
  grep -q 'bootout gui/[0-9]*/com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
}

@test "a running agent Chrome whose plist environment changed is reloaded" {
  PLIST_LANG=en_US.UTF-8 _running_chrome 9223
  run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  grep -q 'bootout gui/[0-9]*/com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
}

@test "deferred reload holds a gated job and its marker when settings are unreadable" {
  local label=com.dotfiles.dotfiles-sync
  local marker="$HOME/.local/state/dotfiles/pending-reload/$label"
  mkdir -p "${marker%/*}"
  touch "$marker" "$HOME/Library/LaunchAgents/$label.plist"
  cat > "$STUB_DIR/chezmoi" <<STUB
#!/bin/bash
[ "\${1:-}" = source-path ] && { printf '%s\n' "$REPO_ROOT"; exit 0; }
exit 1
STUB
  run bash "$RELOAD_CMD" --deferred
  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not read chezmoi schedule settings"* ]]
  [ -f "$marker" ]
  ! grep -Eq 'bootout|bootstrap' "$TEST_DIR/launchctl.log"
}

@test "reload with no usable applied checkout is report-only" {
  _deploy_core_plists
  printf '#!/bin/bash\nexit 127\n' > "$STUB_DIR/chezmoi"
  run bash "$RELOAD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"report-only outside the applied checkout"* ]]
  [ ! -e "$TEST_DIR/launchctl.log" ]
}
