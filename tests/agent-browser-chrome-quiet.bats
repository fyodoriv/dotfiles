#!/usr/bin/env bats
# The quiet purpose-Chrome launcher and the apply that keeps an unchanged
# purpose Chrome running (core options chrome.quiet_launch and friends, #913).

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
QUIET="$REPO_ROOT/bin/agent-browser-chrome-quiet"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME" "$TEST_DIR/stub"
  export PATH="$TEST_DIR/stub:$PATH"
  PROFILE="$TEST_DIR/profile"
  mkdir -p "$PROFILE/Default/Sessions"
  echo old > "$PROFILE/Default/Sessions/Session_1"
  echo old > "$PROFILE/Default/Sessions/Tabs_1"
  echo keep > "$PROFILE/Default/Cookies"
  # The fake Chrome records its args and waits up to 5 s for the window helper.
  cat > "$TEST_DIR/chrome" << STUB
#!/bin/bash
printf '%s\n' "\$@" > "$TEST_DIR/chrome.args"
[ -n "\${WAIT_FOR:-}" ] || exit 0
for _ in \$(seq 50); do
  grep -q "\$WAIT_FOR" "$TEST_DIR/curl.log" 2>/dev/null && break
  sleep 0.1
done
exit 0
STUB
  chmod +x "$TEST_DIR/chrome"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# stub_curl <json/list body>: a curl that logs its args and answers /json/list.
stub_curl() {
  printf '%s\n' "$1" > "$TEST_DIR/list.json"
  cat > "$TEST_DIR/stub/curl" << STUB
#!/bin/bash
echo "curl \$*" >> "$TEST_DIR/curl.log"
case "\$*" in *json/list*) cat "$TEST_DIR/list.json" ;; esac
exit 0
STUB
  chmod +x "$TEST_DIR/stub/curl"
}

@test "--help prints the usage and exits 0" {
  run bash "$QUIET" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: agent-browser-chrome-quiet"* ]]
}

@test "no args exits 2" {
  run bash "$QUIET"
  [ "$status" -eq 2 ]
}

@test "empties Default/Sessions, keeps cookies, and runs Chrome with the same args" {
  run bash "$QUIET" "$TEST_DIR/chrome" "--user-data-dir=$PROFILE" --restore-last-session
  [ "$status" -eq 0 ]
  [ -d "$PROFILE/Default/Sessions" ]
  [ -z "$(ls -A "$PROFILE/Default/Sessions")" ]
  [ "$(cat "$PROFILE/Default/Cookies")" = keep ]
  [ "$(cat "$TEST_DIR/chrome.args")" = "$(printf '%s\n' "--user-data-dir=$PROFILE" --restore-last-session)" ]
}

@test "without --user-data-dir it clears nothing" {
  run bash "$QUIET" "$TEST_DIR/chrome" --restore-last-session
  [ "$status" -eq 0 ]
  [ -f "$PROFILE/Default/Sessions/Session_1" ]
}

@test "opens one background window when Chrome has no page" {
  stub_curl '[]'
  WAIT_FOR='json/new' run bash "$QUIET" "$TEST_DIR/chrome" --remote-debugging-port=9223 "--user-data-dir=$PROFILE"
  [ "$status" -eq 0 ]
  grep -q 'http://127.0.0.1:9223/json/list' "$TEST_DIR/curl.log"
  [ "$(grep -c -- '-X PUT http://127.0.0.1:9223/json/new?about:blank' "$TEST_DIR/curl.log")" -eq 1 ]
}

@test "opens no window when Chrome already has a page" {
  stub_curl '[{"id": "A", "type": "page", "url": "https://example.com/"}]'
  WAIT_FOR='json/list' run bash "$QUIET" "$TEST_DIR/chrome" --remote-debugging-port=9223
  [ "$status" -eq 0 ]
  sleep 0.5
  ! grep -q 'json/new' "$TEST_DIR/curl.log"
}

# --- apply keeps an unchanged purpose Chrome running ---

# run_install: runs install_plist from the launchagents script for the
# purpose Chrome, with launchctl stubbed. CHROME_OPTS sets the core options.
run_install() {
  local src="$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  sed -n '/^install_plist() {/,/^}/p' "$src" > "$TEST_DIR/install.sh"
  bash -c '
    SOURCE_DIR="$1"; failed=0; failed_names=()
    should_skip_agent() { return 1; }
    self_reload_should_defer() { return 1; }
    _core_option() { case " $CHROME_OPTS " in *" $1 "*) echo true ;; *) echo false ;; esac; }
    source "$2"
    install_plist "$1/launchagents/com.dotfiles.agent-browser-chrome.plist.tmpl" \
      com.dotfiles.agent-browser-chrome.plist com.dotfiles.agent-browser-chrome agent-browser-chrome
  ' _ "$REPO_ROOT" "$TEST_DIR/install.sh"
}

# stub_launchd: chezmoi renders the template; launchctl logs its calls and
# prints a running job whose args and env are those of the installed plist.
stub_launchd() {
  cat > "$TEST_DIR/stub/chezmoi" << STUB
#!/bin/bash
sed -e "s|{{ .chezmoi.homeDir }}|$HOME|g" -e "s|{{ .dotfiles_dir }}|.dotfiles|g"
STUB
  cat > "$TEST_DIR/stub/launchctl" << STUB
#!/bin/bash
echo "launchctl \$*" >> "$TEST_DIR/launchctl.log"
plist="$HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
if [ "\$1" = print ]; then
  [ -f "$TEST_DIR/loaded" ] || exit 113
  printf 'x = {\n\tstate = running\n\targuments = {\n'
  i=0
  while v="\$(/usr/bin/plutil -extract "ProgramArguments.\$i" raw -o - "\$plist" 2>/dev/null)"; do
    printf '\t\t%s\n' "\$v"; i=\$((i + 1))
  done
  printf '\t}\n\tenvironment = {\n'
  /usr/bin/plutil -convert json -o - "\$plist" | jq -r '.EnvironmentVariables | to_entries[] | "\t\t\(.key) => \(.value)"'
  printf '\t}\n}\n'
fi
[ "\$1" = bootstrap ] && touch "$TEST_DIR/loaded"
exit 0
STUB
  chmod +x "$TEST_DIR/stub/chezmoi" "$TEST_DIR/stub/launchctl"
  mkdir -p "$HOME/Library/LaunchAgents"
}

@test "a second apply with nothing changed does not reload the purpose Chrome" {
  command -v jq >/dev/null || skip "needs jq"
  stub_launchd
  export CHROME_OPTS="chrome.quiet_launch chrome.no_freeze chrome.restart_on_crash"
  run run_install
  [ "$status" -eq 0 ]
  [ "$(grep -c 'bootstrap .*com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log")" -eq 1 ]
  plist="$HOME/Library/LaunchAgents/com.dotfiles.agent-browser-chrome.plist"
  grep -q 'agent-browser-chrome-quiet' "$plist"
  grep -q -- '--disable-renderer-backgrounding' "$plist"
  [ "$(plutil -extract KeepAlive.SuccessfulExit raw -o - "$plist")" = false ]

  : > "$TEST_DIR/launchctl.log"
  run run_install
  [ "$status" -eq 0 ]
  [[ "$output" == *"running and unchanged; not restarted"* ]]
  ! grep -q 'bootout' "$TEST_DIR/launchctl.log"
  ! grep -q 'bootstrap' "$TEST_DIR/launchctl.log"
  [ ! -e "$plist.tmp" ]
}

@test "an apply that changes an option reloads the purpose Chrome" {
  command -v jq >/dev/null || skip "needs jq"
  stub_launchd
  export CHROME_OPTS="chrome.no_freeze"
  run run_install
  [ "$status" -eq 0 ]

  : > "$TEST_DIR/launchctl.log"
  export CHROME_OPTS="chrome.no_freeze chrome.restart_on_crash"
  run run_install
  [ "$status" -eq 0 ]
  grep -q 'bootout gui/[0-9]*/com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
  grep -q 'bootstrap .*com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
}

@test "an apply reloads an unchanged purpose Chrome that is not running" {
  command -v jq >/dev/null || skip "needs jq"
  stub_launchd
  run run_install
  [ "$status" -eq 0 ]
  rm -f "$TEST_DIR/loaded"

  : > "$TEST_DIR/launchctl.log"
  run run_install
  [ "$status" -eq 0 ]
  grep -q 'bootstrap .*com.dotfiles.agent-browser-chrome' "$TEST_DIR/launchctl.log"
}
