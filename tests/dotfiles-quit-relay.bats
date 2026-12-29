#!/usr/bin/env bats
# bin/dotfiles-quit-relay runs a LaunchAgent Chrome so a macOS restart,
# shut down, or log out can quit it (issue #298). Chrome ignores the quit
# Apple Event; the relay starts a small accessory app (lib/quit-watcher.swift)
# that macOS does ask to quit, and that app sends SIGUSR1 to the relay. The
# relay then sends SIGTERM to Chrome and exits 0. Fakes stand in for Chrome,
# the watcher, and swiftc in most tests. On macOS with swiftc, the last tests
# build the real watcher and simulate a power-off (#910); one also runs a
# real headless test Chrome with its own profile and port.

load test_helper

RELAY="$BATS_TEST_DIRNAME/../bin/dotfiles-quit-relay"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME" "$TEST_DIR/bin"
  # A fake Chrome: records its args, waits, and logs the signal that stops it.
  cat > "$TEST_DIR/bin/fake-chrome" <<EOF2
#!/bin/bash
echo "\$*" > "$TEST_DIR/chrome.args"
echo \$\$ > "$TEST_DIR/chrome.pid"
trap 'echo TERM >> "$TEST_DIR/chrome.log"; exit 0' TERM
while :; do sleep 0.1; done
EOF2
  # A fake watcher: records the relay PID it was given, then waits.
  cat > "$TEST_DIR/bin/fake-watcher" <<EOF2
#!/bin/bash
echo "\$1" > "$TEST_DIR/watcher.relay"
echo \$\$ > "$TEST_DIR/watcher.pid"
while :; do sleep 0.1; done
EOF2
  chmod +x "$TEST_DIR/bin/fake-chrome" "$TEST_DIR/bin/fake-watcher"
  export DOTFILES_QUIT_WATCHER="$TEST_DIR/bin/fake-watcher"
}

teardown() {
  if [ -s "$TEST_DIR/relay.pid" ]; then
    local relay_pid
    relay_pid="$(cat "$TEST_DIR/relay.pid")"
    kill -TERM "$relay_pid" 2>/dev/null || true
    wait "$relay_pid" 2>/dev/null || true
  fi
  rm -rf "$TEST_DIR"
}

wait_for() { local i; for i in $(seq 50); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }

start_relay() {
  "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=1 --headless=new &
  echo $! > "$TEST_DIR/relay.pid"
  wait_for "$TEST_DIR/chrome.pid"
  wait_for "$TEST_DIR/watcher.pid"
}

@test "the relay runs Chrome with its arguments and gives the watcher its own PID" {
  start_relay
  [ "$(cat "$TEST_DIR/chrome.args")" = "--remote-debugging-port=1 --headless=new" ]
  [ "$(cat "$TEST_DIR/watcher.relay")" = "$(cat "$TEST_DIR/relay.pid")" ]
}

@test "a quit request (SIGUSR1 from the watcher) sends SIGTERM to Chrome and the relay exits 0" {
  start_relay
  kill -USR1 "$(cat "$TEST_DIR/relay.pid")"
  rc=0; wait "$(cat "$TEST_DIR/relay.pid")" || rc=$?
  [ "$rc" -eq 0 ]
  [ "$(cat "$TEST_DIR/chrome.log")" = TERM ]
  ! kill -0 "$(cat "$TEST_DIR/chrome.pid")" 2>/dev/null || false
  ! kill -0 "$(cat "$TEST_DIR/watcher.pid")" 2>/dev/null
}

@test "SIGTERM to the relay (launchctl stop) stops Chrome too" {
  start_relay
  kill -TERM "$(cat "$TEST_DIR/relay.pid")"
  wait "$(cat "$TEST_DIR/relay.pid")" || true
  [ "$(cat "$TEST_DIR/chrome.log")" = TERM ]
  ! kill -0 "$(cat "$TEST_DIR/watcher.pid")" 2>/dev/null
}

@test "when Chrome exits on its own, the relay stops the watcher and exits with Chrome's status" {
  printf '#!/bin/bash\necho $$ > "%s/chrome.pid"\nsleep 0.5\nexit 7\n' "$TEST_DIR" > "$TEST_DIR/bin/fake-chrome"
  run "$RELAY" "$TEST_DIR/bin/fake-chrome"
  [ "$status" -eq 7 ]
  ! kill -0 "$(cat "$TEST_DIR/watcher.pid")" 2>/dev/null
}

@test "a missed watcher start time cannot block normal Chrome exit (#1724)" {
  export FIXTURE="$TEST_DIR" PATH="$TEST_DIR/bin:$PATH"
  # Chrome is the first lookup. Fail the next one, for the watcher.
  cat > "$TEST_DIR/bin/ps" <<'STUB'
#!/bin/bash
if [ ! -e "$FIXTURE/first" ]; then
  touch "$FIXTURE/first"
elif [ ! -e "$FIXTURE/missed" ]; then
  touch "$FIXTURE/missed"
  exit 1
fi
exec /bin/ps "$@"
STUB
  chmod +x "$TEST_DIR/bin/ps"
  printf '#!/bin/bash\nsleep 0.5\nexit 7\n' > "$TEST_DIR/bin/fake-chrome"
  # Like the real watcher, exit when the relay disappears. Bound the red case.
  cat > "$TEST_DIR/bin/fake-watcher" <<'STUB'
#!/bin/bash
for ((i=0; i<70; i++)); do
  kill -0 "$1" 2>/dev/null || exit 0
  sleep 0.1
done
touch "$FIXTURE/stuck"
STUB
  run "$RELAY" "$TEST_DIR/bin/fake-chrome"
  [ "$status" -eq 7 ]
  [ -f "$TEST_DIR/missed" ]
  [ ! -e "$TEST_DIR/stuck" ]
}

@test "without a watcher (no swiftc), Chrome still runs, and the relay says why" {
  export DOTFILES_QUIT_WATCHER="" DOTFILES_SWIFTC=/nonexistent/swiftc
  printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/bin/fake-chrome"
  run "$RELAY" "$TEST_DIR/bin/fake-chrome"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"swiftc"* ]]
}

# A fake bin/agent-tab-window: records its port, then exits with $WINDOW_RC.
fake_window_helper() {
  printf '#!/bin/bash\necho "$1" > "%s/window.port"\nexit "${WINDOW_RC:-0}"\n' "$TEST_DIR" > "$TEST_DIR/bin/fake-window"
  chmod +x "$TEST_DIR/bin/fake-window"
  export DOTFILES_AGENT_TAB_WINDOW="$TEST_DIR/bin/fake-window"
}

@test "a windowless Chrome gets agent-tab-window on its CDP port at start (#911)" {
  fake_window_helper
  "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333 --silent-launch &
  echo $! > "$TEST_DIR/relay.pid"
  wait_for "$TEST_DIR/window.port"
  [ "$(cat "$TEST_DIR/window.port")" = 9333 ]
}

@test "when agent-tab-window fails, Chrome and the relay keep running (#911)" {
  fake_window_helper
  export WINDOW_RC=1
  "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333 --silent-launch &
  echo $! > "$TEST_DIR/relay.pid"
  wait_for "$TEST_DIR/window.port"
  sleep 0.3
  kill -0 "$(cat "$TEST_DIR/relay.pid")"
  kill -0 "$(cat "$TEST_DIR/chrome.pid")"
}

@test "no agent-tab-window without --silent-launch or with port 0 (#911)" {
  fake_window_helper
  printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/bin/fake-chrome"
  run "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333
  [ "$status" -eq 0 ]
  run "$RELAY" "$TEST_DIR/bin/fake-chrome" --silent-launch --remote-debugging-port=0
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/window.port" ]
}

# A fake bin/agent-browser-1password: records each call, and whether Chrome
# had started by then; exits with $ONEPASSWORD_RC.
fake_1password_helper() {
  cat > "$TEST_DIR/bin/fake-1password" <<EOF2
#!/bin/bash
started=no
[ -e "$TEST_DIR/chrome.pid" ] && started=yes
echo "\$* started=\$started" >> "$TEST_DIR/1password.calls"
exit "\${ONEPASSWORD_RC:-0}"
EOF2
  chmod +x "$TEST_DIR/bin/fake-1password"
  export DOTFILES_AGENT_BROWSER_1PASSWORD="$TEST_DIR/bin/fake-1password"
}

wait_for_line() { local i; for i in $(seq 50); do grep -q -- "$1" "$2" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

@test "a Chrome with a profile and a CDP port gets 1Password seeded before it starts and turned on after" {
  fake_1password_helper
  "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333 "--user-data-dir=$TEST_DIR/profile" &
  echo $! > "$TEST_DIR/relay.pid"
  wait_for "$TEST_DIR/chrome.pid"
  grep -qx -- "seed $TEST_DIR/profile started=no" "$TEST_DIR/1password.calls"
  wait_for_line "^enable 9333 " "$TEST_DIR/1password.calls"
}

@test "when the 1Password helper fails, Chrome and the relay keep running" {
  fake_1password_helper
  export ONEPASSWORD_RC=1
  "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333 "--user-data-dir=$TEST_DIR/profile" &
  echo $! > "$TEST_DIR/relay.pid"
  wait_for "$TEST_DIR/chrome.pid"
  wait_for_line "^enable 9333" "$TEST_DIR/1password.calls"
  sleep 0.3
  kill -0 "$(cat "$TEST_DIR/relay.pid")"
  kill -0 "$(cat "$TEST_DIR/chrome.pid")"
}

@test "quit skips a reused 1Password helper PID" {
  export FIXTURE="$TEST_DIR" DOTFILES_AGENT_BROWSER_1PASSWORD="$TEST_DIR/bin/helper"
  cat > "$TEST_DIR/bin/helper" <<'STUB'
#!/bin/bash
[ "$1" = enable ] || exit 0
echo $$ > "$FIXTURE/helper.pid"
STUB
  # Simulate reuse after the helper exits. Record attempted signals without
  # ever sending one to the retired PID.
  cat > "$TEST_DIR/bin/ps" <<'STUB'
#!/bin/bash
if [ -f "$FIXTURE/reused" ] && [[ " $* " == *" $(cat "$FIXTURE/helper.pid") "* ]]; then
  echo 'Mon Jan  1 00:00:00 2001'
else
  exec /bin/ps "$@"
fi
STUB
  cat > "$TEST_DIR/signals" <<'STUB'
kill() {
  if [ -f "$FIXTURE/reused" ] && [ "${!#}" = "$(cat "$FIXTURE/helper.pid")" ]; then
    [ "$1" = -0 ] || echo "$*" >> "$FIXTURE/wrong-signal"
    return 0
  fi
  builtin kill "$@"
}
STUB
  chmod +x "$TEST_DIR/bin/helper" "$TEST_DIR/bin/ps"
  PATH="$TEST_DIR/bin:$PATH" BASH_ENV="$TEST_DIR/signals" \
    "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333 "--user-data-dir=$TEST_DIR/profile" &
  relay=$!
  echo "$relay" > "$TEST_DIR/relay.pid"
  wait_for "$TEST_DIR/helper.pid"
  for _ in $(seq 50); do kill -0 "$(cat "$TEST_DIR/helper.pid")" 2>/dev/null || break; sleep 0.1; done
  ! kill -0 "$(cat "$TEST_DIR/helper.pid")" 2>/dev/null || false
  touch "$TEST_DIR/reused"
  kill -TERM "$relay"
  wait "$relay"
  rm "$TEST_DIR/relay.pid"
  [ ! -e "$TEST_DIR/wrong-signal" ]
}

@test "no 1Password helper without a profile or with port 0" {
  fake_1password_helper
  printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/bin/fake-chrome"
  run "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=9333
  [ "$status" -eq 0 ]
  run "$RELAY" "$TEST_DIR/bin/fake-chrome" --remote-debugging-port=0 "--user-data-dir=$TEST_DIR/profile"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/1password.calls" ]
}

@test "the agent-browser Chrome LaunchAgent runs Chrome through the relay" {
  plist="$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.agent-browser-chrome.plist.tmpl"
  args="$(awk '/<key>ProgramArguments<\/key>/,/<\/array>/' "$plist" | sed -n 's/.*<string>\(.*\)<\/string>.*/\1/p')"
  [[ "$(sed -n 1p <<< "$args")" == */launchagents/bin/dotfiles-agent-browser-chrome ]]
  [ "$(sed -n 2p <<< "$args")" = /bin/bash ]
  [[ "$(sed -n 3p <<< "$args")" == */bin/dotfiles-quit-relay ]]
  [ "$(sed -n 4p <<< "$args")" = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]
}

@test "the agent-browser Chrome starts with --silent-launch, not --no-startup-window, so a quit event ends it (#348)" {
  plist="$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.agent-browser-chrome.plist.tmpl"
  args="$(awk '/<key>ProgramArguments<\/key>/,/<\/array>/' "$plist")"
  [[ "$args" == *"<string>--silent-launch</string>"* ]]
  [[ "$args" != *"--no-startup-window"* ]]
}

@test "the quit watcher Swift source type-checks" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires the macOS Swift SDK and AppKit"
  command -v swiftc >/dev/null 2>&1 || skip "swiftc not installed"
  swiftc -typecheck "$BATS_TEST_DIRNAME/../lib/quit-watcher.swift"
}

@test "a Chrome that ignores SIGTERM is killed after the grace time, so it cannot block the restart" {
  printf '#!/bin/bash\necho $$ > "%s/chrome.pid"\ntrap "" TERM\nwhile :; do sleep 0.1; done\n' "$TEST_DIR" > "$TEST_DIR/bin/fake-chrome"
  DOTFILES_QUIT_GRACE=1 start_relay
  SECONDS=0
  kill -USR1 "$(cat "$TEST_DIR/relay.pid")"
  rc=0; wait "$(cat "$TEST_DIR/relay.pid")" || rc=$?
  [ "$rc" -eq 0 ]
  [ "$SECONDS" -lt 5 ]
  ! kill -0 "$(cat "$TEST_DIR/chrome.pid")" 2>/dev/null
}

# A copy of the relay and the watcher source, and a fake swiftc that logs
# each build, so the build cache can be checked without Swift (#910).
fake_build_tree() {
  mkdir -p "$TEST_DIR/repo/bin" "$TEST_DIR/repo/lib"
  cp "$RELAY" "$TEST_DIR/repo/bin/dotfiles-quit-relay"
  cp "$BATS_TEST_DIRNAME/../lib/process-start.sh" "$TEST_DIR/repo/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/quit-watcher.swift" "$TEST_DIR/repo/lib/"
  cat > "$TEST_DIR/bin/swiftc" <<EOF2
#!/bin/bash
# Called as: swiftc -O -o <out> <source>
echo "\$*" >> "$TEST_DIR/builds.log"
[ -z "\${FAKE_SWIFTC_FAIL:-}" ] || exit 1
printf '#!/bin/bash\nwhile :; do sleep 0.1; done\n' > "\$3"
chmod +x "\$3"
EOF2
  printf '#!/bin/bash\necho ran >> "%s/chrome.ran"\n' "$TEST_DIR" > "$TEST_DIR/bin/fake-chrome"
  chmod +x "$TEST_DIR/bin/swiftc" "$TEST_DIR/bin/fake-chrome"
  export DOTFILES_QUIT_WATCHER="" DOTFILES_SWIFTC="$TEST_DIR/bin/swiftc"
}

builds() { if [ -f "$TEST_DIR/builds.log" ]; then wc -l < "$TEST_DIR/builds.log" | tr -d ' '; else echo 0; fi; }
source_sha() { shasum -a 256 "$TEST_DIR/repo/lib/quit-watcher.swift" | cut -d' ' -f1; }

@test "the relay builds the quit watcher once, reuses it, and rebuilds it when the source changes (#910)" {
  fake_build_tree
  local relay="$TEST_DIR/repo/bin/dotfiles-quit-relay" bin="$HOME/.local/share/dotfiles/bin/quit-watcher"
  run "$relay" "$TEST_DIR/bin/fake-chrome"
  [ "$status" -eq 0 ]
  [ "$(builds)" -eq 1 ]
  [[ "$(sed -n 1p "$TEST_DIR/builds.log")" == "-O -o $bin.tmp "*/lib/quit-watcher.swift ]]
  [ -x "$bin" ]
  [ "$(cat "$bin.sha")" = "$(source_sha)" ]
  # Same source: the cached binary is used.
  run "$relay" "$TEST_DIR/bin/fake-chrome"
  [ "$status" -eq 0 ]
  [ "$(builds)" -eq 1 ]
  # Changed source: one rebuild, and the cache records the new hash.
  echo '// changed' >> "$TEST_DIR/repo/lib/quit-watcher.swift"
  run "$relay" "$TEST_DIR/bin/fake-chrome"
  [ "$status" -eq 0 ]
  [ "$(builds)" -eq 2 ]
  [ "$(cat "$bin.sha")" = "$(source_sha)" ]
  [ "$(wc -l < "$TEST_DIR/chrome.ran" | tr -d ' ')" -eq 3 ]
}

@test "when the watcher build fails, Chrome still runs and the relay says why (#910)" {
  fake_build_tree
  export FAKE_SWIFTC_FAIL=1
  run "$TEST_DIR/repo/bin/dotfiles-quit-relay" "$TEST_DIR/bin/fake-chrome"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the build failed"* ]]
  [ -s "$TEST_DIR/chrome.ran" ]
  [ ! -e "$HOME/.local/share/dotfiles/bin/quit-watcher" ]
  [ ! -e "$HOME/.local/share/dotfiles/bin/quit-watcher.tmp" ]
}

@test "when Chrome exits at once, the relay still stops the new watcher and exits (#910)" {
  # /bin/bash 3.2 could lose the SIGTERM sent to a watcher that had not
  # started yet, and the relay then waited forever. It shows when Chrome is
  # gone before the watcher starts (the cache lookup gives it time), about
  # every other run on macOS, so 10 runs show it.
  fake_build_tree
  local run relay_pid i
  for run in $(seq 10); do
    "$TEST_DIR/repo/bin/dotfiles-quit-relay" "$TEST_DIR/bin/fake-chrome" &
    relay_pid=$!
    for i in $(seq 50); do kill -0 "$relay_pid" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$relay_pid" 2>/dev/null; then
      echo "run $run: the relay still runs after 5 s"
      pkill -KILL -f "$HOME/.local/share/dotfiles/bin/quit-watcher" || true
      wait "$relay_pid" || true
      return 1
    fi
    wait "$relay_pid"
  done
  [ "$(builds)" -eq 1 ]
}

require_swift() {
  [[ "$OSTYPE" == darwin* ]] || skip "requires macOS AppKit"
  command -v swiftc >/dev/null 2>&1 || skip "swiftc not installed"
}

# Starts the relay with the real watcher (built into the test HOME) in test
# mode, and waits until the watcher can take a simulated power-off.
start_real_relay() {
  export DOTFILES_QUIT_WATCHER="" DOTFILES_QUIT_WATCHER_TEST=1 DOTFILES_QUIT_GRACE=10
  "$RELAY" "$@" 2> "$TEST_DIR/relay.err" &
  echo $! > "$TEST_DIR/relay.pid"
  local i
  for i in $(seq 1800); do
    grep -q 'quit-watcher: ready' "$TEST_DIR/relay.err" 2>/dev/null && return 0
    sleep 0.1
  done
  cat "$TEST_DIR/relay.err"
  return 1
}

# Posts a simulated willPowerOffNotification in the watcher, then checks that
# the relay ended Chrome with SIGTERM (well inside the 10 s grace) and exit 0.
simulate_power_off() {
  local relay_pid watcher_pid rc=0
  relay_pid="$(cat "$TEST_DIR/relay.pid")"
  watcher_pid="$(pgrep -P "$relay_pid" -x quit-watcher)"
  [ -n "$watcher_pid" ]
  SECONDS=0
  kill -USR2 "$watcher_pid"
  wait "$relay_pid" || rc=$?
  echo "relay exit $rc after ${SECONDS}s"
  [ "$rc" -eq 0 ]
  [ "$SECONDS" -lt 5 ]
  ! kill -0 "$watcher_pid" 2>/dev/null
}

@test "a simulated power-off makes the real quit watcher end Chrome within seconds (#910)" {
  require_swift
  start_real_relay "$TEST_DIR/bin/fake-chrome"
  wait_for "$TEST_DIR/chrome.pid"
  simulate_power_off
  [ "$(cat "$TEST_DIR/chrome.log")" = TERM ]
  ! kill -0 "$(cat "$TEST_DIR/chrome.pid")" 2>/dev/null
}

@test "a real test Chrome (own profile and port) quits within seconds of a simulated power-off (#910)" {
  require_swift
  local chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" profile="$TEST_DIR/chrome-profile" i
  [ -x "$chrome" ] || skip "Google Chrome not installed"
  start_real_relay "$chrome" --headless=new --silent-launch --remote-debugging-port=0 \
    --user-data-dir="$profile" --no-first-run --no-default-browser-check \
    --use-mock-keychain --password-store=basic
  for i in $(seq 300); do [ -s "$profile/DevToolsActivePort" ] && break; sleep 0.1; done
  [ -s "$profile/DevToolsActivePort" ]
  simulate_power_off
  for i in $(seq 50); do pgrep -f -- "--user-data-dir=$profile" >/dev/null || break; sleep 0.1; done
  ! pgrep -f -- "--user-data-dir=$profile"
}
