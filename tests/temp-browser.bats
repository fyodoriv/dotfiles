#!/usr/bin/env bats
# temp-browser: one locked, disposable browser for agents.
# TEMP_BROWSER_CHROME points at a stub, so no real browser starts.

SCRIPT="$BATS_TEST_DIRNAME/../bin/temp-browser"

assert_keychain_isolation_flags() {
  local args="$1" flag missing=0
  for flag in --use-mock-keychain --password-store=basic; do
    if ! grep -qx -- "$flag" "$args"; then
      missing=$((missing + 1))
    fi
  done
  printf 'missing-required-flags=%s\n' "$missing"
  [ "$missing" -eq 0 ]
}

setup() {
  TEST_DIR="$(mktemp -d)"
  export TEMP_BROWSER_STATE_DIR="$TEST_DIR/state"
  export TEMP_BROWSER_READY_TIMEOUT=0
  export TEMP_BROWSER_PORT=9399
  cat > "$TEST_DIR/fake-chrome" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "${TEMP_BROWSER_STATE_DIR}/launch-args"
exec sleep 300
STUB
  chmod +x "$TEST_DIR/fake-chrome"
  export TEMP_BROWSER_CHROME="$TEST_DIR/fake-chrome"
  # A fake bin/agent-browser-1password: records each call, and whether the
  # browser had started by then.
  export ONEPASSWORD_CALLS="$TEST_DIR/1password.calls"
  cat > "$TEST_DIR/fake-1password" <<'STUB'
#!/bin/bash
launched=no
[ -e "${TEMP_BROWSER_STATE_DIR}/launch-args" ] && launched=yes
echo "$* launched=$launched" >> "$ONEPASSWORD_CALLS"
exit "${ONEPASSWORD_RC:-0}"
STUB
  chmod +x "$TEST_DIR/fake-1password"
  export TEMP_BROWSER_1PASSWORD="$TEST_DIR/fake-1password"
}

wait_for_line() { local i; for i in $(seq 50); do grep -q -- "$1" "$2" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

@test "acquire seeds 1Password before the browser starts and turns it on after" {
  "$SCRIPT" acquire --owner a --reason r >/dev/null
  profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  grep -qx -- "seed $profile launched=no" "$ONEPASSWORD_CALLS"
  wait_for_line "^enable 9399 " "$ONEPASSWORD_CALLS"
}

@test "a failing 1Password helper never blocks acquire" {
  export ONEPASSWORD_RC=1
  run "$SCRIPT" acquire --owner a --reason r
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "9399" ]
}

teardown() {
  local pid
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid" 2>/dev/null || true)"
  [ -z "$pid" ] || kill "$pid" 2>/dev/null || true
  rm -rf "$TEST_DIR"
}

@test "acquire prints the CDP port and records the lock" {
  run "$SCRIPT" acquire --owner agent-a --reason "bot sign-in"
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "9399" ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = "agent-a" ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/reason")" = "bot sign-in" ]
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  kill -0 "$pid"
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/expires")" -gt "$(date +%s)" ]
}

@test "acquire launches headless with a fresh profile and the port" {
  "$SCRIPT" acquire --owner a --reason r >/dev/null
  profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  [ -d "$profile" ]
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$TEMP_BROWSER_STATE_DIR/launch-args" ] && break; sleep 0.1; done
  grep -qx -- '--headless=new' "$TEMP_BROWSER_STATE_DIR/launch-args"
  assert_keychain_isolation_flags "$TEMP_BROWSER_STATE_DIR/launch-args"
  grep -qx -- '--remote-debugging-port=9399' "$TEMP_BROWSER_STATE_DIR/launch-args"
  grep -qx -- "--user-data-dir=$profile" "$TEMP_BROWSER_STATE_DIR/launch-args"
}

@test "acquire --headed sends visible mode to the launch hook" {
  cat > "$TEST_DIR/hook" <<'STUB'
#!/bin/bash
printf '%s' "$TEMP_BROWSER_HEADED" > "$TEMP_BROWSER_STATE_DIR/headed-mode"
nohup sleep 300 >/dev/null 2>&1 </dev/null &
echo "$!"
STUB
  chmod +x "$TEST_DIR/hook"
  export TEMP_BROWSER_LAUNCH="$TEST_DIR/hook"
  export TEMP_BROWSER_HEADED=0
  run "$SCRIPT" acquire --headed --owner a --reason signin
  [ "$status" -eq 0 ]
  [ "$output" = "9399" ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/headed-mode")" = 1 ]
  run "$SCRIPT" acquire --owner a --reason signin
  [ "$status" -eq 0 ]
  [ "$output" = "9399" ]
}

@test "headless acquire keeps stdout port-only and warns on stderr" {
  "$SCRIPT" acquire --owner a --reason r > "$TEST_DIR/stdout" 2> "$TEST_DIR/stderr"
  [ "$(cat "$TEST_DIR/stdout")" = 9399 ]
  grep -qF 'headless: no window; use --headed if a person must sign in' "$TEST_DIR/stderr"
}

@test "headed acquire cannot silently reuse the owner's headless browser" {
  "$SCRIPT" acquire --owner a --reason r >/dev/null
  original_pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  run "$SCRIPT" acquire --headed --owner a --reason signin
  [ "$status" -eq 1 ]
  [[ "$output" == *'release'* ]]
  [[ "$output" == *'--headed'* ]]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")" = "$original_pid" ]
  kill -0 "$original_pid"
  rm "$TEMP_BROWSER_STATE_DIR/lock/headed"
  run "$SCRIPT" acquire --headed --owner a --reason signin
  [ "$status" -eq 1 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")" = "$original_pid" ]
}

@test "acquire seeds a magenta theme so the temp browser stands out" {
  "$SCRIPT" acquire --owner a --reason r >/dev/null
  profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  prefs="$profile/Default/Preferences"
  [ "$(jq -r '.browser.theme.user_color2' "$prefs")" = "-2817799" ]
  [ "$(jq -r '.browser.theme.follows_system_colors' "$prefs")" = "false" ]
  [ "$(jq -r '.profile.name' "$prefs")" = "🟪 TEMP BOT" ]
}

@test "second acquirer is refused with holder name and reason" {
  "$SCRIPT" acquire --owner agent-a --reason "bot sign-in" >/dev/null
  run "$SCRIPT" acquire --owner agent-b --reason other
  [ "$status" -ne 0 ]
  [[ "$output" == *"agent-a"* ]]
  [[ "$output" == *"bot sign-in"* ]]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = "agent-a" ]
}

@test "acquire requires owner and reason" {
  run "$SCRIPT" acquire --owner a
  [ "$status" -eq 2 ]
  run "$SCRIPT" acquire --reason r
  [ "$status" -eq 2 ]
}

@test "dead browser pid is discarded and taken over" {
  "$SCRIPT" acquire --owner agent-a --reason r >/dev/null
  old_profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  kill "$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  sleep 0.2
  run "$SCRIPT" acquire --owner agent-b --reason r2
  [ "$status" -eq 0 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = "agent-b" ]
  [ ! -e "$old_profile" ]
}

@test "expired lease is discarded, its browser stopped, and taken over" {
  "$SCRIPT" acquire --owner agent-a --reason r >/dev/null
  old_pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  echo 1 > "$TEMP_BROWSER_STATE_DIR/lock/expires"
  run "$SCRIPT" acquire --owner agent-b --reason r2
  [ "$status" -eq 0 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = "agent-b" ]
  sleep 0.2
  ! kill -0 "$old_pid" 2>/dev/null
}

@test "status shows holder, reason, pid, and lease expiry" {
  run "$SCRIPT" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"free"* ]]
  "$SCRIPT" acquire --owner agent-a --reason "bot sign-in" >/dev/null
  run "$SCRIPT" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"owner: agent-a"* ]]
  [[ "$output" == *"reason: bot sign-in"* ]]
  [[ "$output" == *"pid: $(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"* ]]
  [[ "$output" == *"lease expires:"* ]]
  [[ "$output" == *"port: 9399"* ]]
}

@test "release stops the browser, deletes the profile, frees the lock" {
  "$SCRIPT" acquire --owner agent-a --reason r >/dev/null
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  run "$SCRIPT" release --owner agent-a
  [ "$status" -eq 0 ]
  sleep 0.2
  ! kill -0 "$pid" 2>/dev/null || false
  [ ! -e "$profile" ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/lock" ]
  run "$SCRIPT" acquire --owner agent-b --reason r
  [ "$status" -eq 0 ]
}

@test "release by another owner is refused" {
  "$SCRIPT" acquire --owner agent-a --reason r >/dev/null
  run "$SCRIPT" release --owner agent-b
  [ "$status" -ne 0 ]
  [[ "$output" == *"agent-a"* ]]
  [ -d "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "release when free succeeds" {
  run "$SCRIPT" release --owner agent-a
  [ "$status" -eq 0 ]
}

@test "same owner re-acquire keeps the browser and prints the port" {
  "$SCRIPT" acquire --owner agent-a --reason r >/dev/null
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  run "$SCRIPT" acquire --owner agent-a --reason r
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "9399" ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")" = "$pid" ]
}

@test "failed launch frees the lock" {
  export TEMP_BROWSER_CHROME="$TEST_DIR/missing-chrome"
  run "$SCRIPT" acquire --owner agent-a --reason r
  [ "$status" -ne 0 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "temp-browser never raises windows" {
  ! grep -qE 'osascript|activate|open -a' "$SCRIPT"
}

@test "busy exit code is 3 (documented contract)" {
  "$SCRIPT" acquire --owner agent-a --reason r >/dev/null
  run "$SCRIPT" acquire --owner agent-b --reason r2
  [ "$status" -eq 3 ]
  run "$SCRIPT" release --owner agent-b
  [ "$status" -eq 3 ]
  run "$SCRIPT" --help
  [[ "$output" == *"Exit 3"* ]]
  grep -q 'exit 3' "$BATS_TEST_DIRNAME/../docs/agent-browser-policy.md"
}

@test "acquire --wait takes the lock after release and prints the holder once" {
  "$SCRIPT" acquire --owner agent-a --reason "bot sign-in" >/dev/null
  ( sleep 0.3; "$SCRIPT" release --owner agent-a >/dev/null ) &
  releaser=$!
  run "$SCRIPT" acquire --owner agent-b --reason waiting --wait --timeout 3
  wait "$releaser"
  [ "$status" -eq 0 ]
  [ "$output" = 9399 ] || [[ "$output" == *$'\n'9399 ]]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = agent-b ]
  [ "$(grep -c 'held by agent-a' <<< "$output")" -eq 1 ]
}

@test "acquire --wait times out with exit 3 and one holder notice" {
  "$SCRIPT" acquire --owner agent-a --reason "bot sign-in" >/dev/null
  SECONDS=0
  run "$SCRIPT" acquire --owner agent-b --reason waiting --wait --timeout 1
  [ "$status" -eq 3 ]
  [ "$SECONDS" -lt 4 ]
  [ "$(grep -c 'held by agent-a' <<< "$output")" -eq 1 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = agent-a ]
}

@test "acquire --wait rejects an invalid timeout before launching" {
  run "$SCRIPT" acquire --owner agent-b --reason waiting --wait --timeout nope
  [ "$status" -eq 2 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "cleanup does not launch a second browser before the old process exits" {
  cat > "$TEST_DIR/fake-chrome" <<'STUB'
#!/bin/bash
if [ -n "${OLD_BROWSER_PID_FILE:-}" ] && kill -0 "$(cat "$OLD_BROWSER_PID_FILE")" 2>/dev/null; then
  echo overlap > "${TEMP_BROWSER_STATE_DIR}/overlap"
fi
trap '' TERM
while :; do sleep 0.1; done
STUB
  chmod +x "$TEST_DIR/fake-chrome"
  "$SCRIPT" acquire --owner agent-a --reason first >/dev/null
  export OLD_BROWSER_PID_FILE="$TEST_DIR/old-pid"
  cat "$TEMP_BROWSER_STATE_DIR/lock/pid" > "$OLD_BROWSER_PID_FILE"
  ( sleep 0.3; "$SCRIPT" release --owner agent-a >/dev/null ) &
  releaser=$!
  run "$SCRIPT" acquire --owner agent-b --reason second --wait --timeout 6
  wait "$releaser"
  [ "$status" -eq 0 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/overlap" ]
  ! kill -0 "$(cat "$OLD_BROWSER_PID_FILE")" 2>/dev/null || false
  kill -9 "$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")" 2>/dev/null || true
}

@test "lease expiry during --wait still prints the holder once" {
  "$SCRIPT" acquire --owner agent-a --reason expiring >/dev/null
  echo $(( $(date +%s) + 1 )) > "$TEMP_BROWSER_STATE_DIR/lock/expires"
  run "$SCRIPT" acquire --owner agent-b --reason waiting --wait --timeout 4
  [ "$status" -eq 0 ]
  [ "$(grep -c 'held by agent-a' <<< "$output")" -eq 1 ]
}

@test "a delayed cleanup cannot delete the replacement lock" {
  cat > "$TEST_DIR/mv" <<'STUB'
#!/bin/bash
if [ ! -e "${TEMP_BROWSER_STATE_DIR}/mv-delayed" ]; then
  touch "${TEMP_BROWSER_STATE_DIR}/mv-delayed"
  for _ in $(seq 1 50); do
    [ -e "${TEMP_BROWSER_STATE_DIR}/second-done" ] && break
    sleep 0.1
  done
else
  touch "${TEMP_BROWSER_STATE_DIR}/second-done"
fi
/bin/mv "$@"
STUB
  chmod +x "$TEST_DIR/mv"
  export PATH="$TEST_DIR:$PATH"
  "$SCRIPT" acquire --owner agent-a --reason first >/dev/null
  old_chrome_pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  echo 999999 > "$TEMP_BROWSER_STATE_DIR/lock/pid"
  ( "$SCRIPT" release --owner agent-a >/dev/null ) &
  releaser=$!
  run "$SCRIPT" acquire --owner agent-b --reason second --wait --timeout 30
  wait "$releaser"
  kill "$old_chrome_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = agent-b ]
}

@test "a dead cleanup owner does not wedge release" {
  "$SCRIPT" acquire --owner agent-a --reason first >/dev/null
  printf '999999 dead-token\n' > "$TEMP_BROWSER_STATE_DIR/lock/cleanup"
  run "$SCRIPT" release --owner agent-a
  [ "$status" -eq 0 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "a legacy lease stays held until release stops its matching browser" {
  printf '#!/bin/bash\nexec -a "$*" sleep 300\n' > "$TEMP_BROWSER_CHROME"
  "$SCRIPT" acquire --owner a --reason first >/dev/null
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  rm "$TEMP_BROWSER_STATE_DIR/lock/start"
  run "$SCRIPT" acquire --owner b --reason second
  if [ "$status" -ne 3 ]; then kill "$pid" || true; fi
  [ "$status" -eq 3 ]
  "$SCRIPT" release --owner a
  ! kill -0 "$pid" 2>/dev/null
}

@test "a failed start time lookup stops the just-launched browser" {
  printf '#!/bin/bash\necho "$2" > "$TEMP_BROWSER_STATE_DIR/launched"\nexit 1\n' > "$TEST_DIR/ps"
  chmod +x "$TEST_DIR/ps"
  export PATH="$TEST_DIR:$PATH"
  run "$SCRIPT" acquire --owner a --reason first
  [ "$status" -eq 1 ]
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/launched")"
  if kill -0 "$pid" 2>/dev/null; then kill "$pid"; return 1; fi
  [ ! -d "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "an expired lease never stops a replacement with the same PID" {
  "$SCRIPT" acquire --owner a --reason first >/dev/null
  lock="$TEMP_BROWSER_STATE_DIR/lock"
  replacement="$(cat "$lock/pid")"
  echo 'Mon Jan  1 00:00:00 2001' > "$lock/start"
  echo 1 > "$lock/expires"
  run "$SCRIPT" acquire --owner b --reason second
  survived=no
  if kill -0 "$replacement" 2>/dev/null; then
    survived=yes
    kill "$replacement"
  fi
  [ "$status" -eq 0 ]
  [ "$survived" = yes ]
}

@test "a PID-less headed lease cannot hand out an old CDP endpoint" {
  lock="$TEMP_BROWSER_STATE_DIR/lock"
  mkdir -p "$lock"
  echo 1 > "$lock/expires"
  echo 1 > "$lock/headed"
  echo 9399 > "$lock/port"
  printf '#!/bin/bash\necho old-browser\n' > "$TEST_DIR/curl"
  chmod +x "$TEST_DIR/curl"
  export PATH="$TEST_DIR:$PATH" TEMP_BROWSER_READY_TIMEOUT=1
  run "$SCRIPT" acquire --owner b --reason second
  [ "$status" -eq 1 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/launch-args" ]
  [ ! -e "$ONEPASSWORD_CALLS" ]
}

@test "a new port cannot discard a PID-less browser on its recorded port (#1724)" {
  local lock="$TEMP_BROWSER_STATE_DIR/lock" profile="$TEMP_BROWSER_STATE_DIR/profile.live"
  mkdir -p "$lock" "$profile"
  echo 1 > "$lock/expires"
  echo 1 > "$lock/headed"
  echo 9399 > "$lock/port"
  echo "$profile" > "$lock/profile"
  printf '#!/bin/bash\n[[ "${!#}" == http://127.0.0.1:9399/json/version ]]\n' > "$TEST_DIR/curl"
  chmod +x "$TEST_DIR/curl"
  export PATH="$TEST_DIR:$PATH" TEMP_BROWSER_READY_TIMEOUT=1 TEMP_BROWSER_PORT=9230
  run "$SCRIPT" acquire --owner b --reason second
  [ "$status" -eq 1 ]
  [ -d "$profile" ]
  [ "$(cat "$lock/port")" = 9399 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/launch-args" ]
}

@test "a new empty lock allows the acquirer to write its PID" {
  mkdir -p "$TEMP_BROWSER_STATE_DIR/lock"
  run "$SCRIPT" acquire --owner b --reason second
  [ "$status" -eq 3 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/lock/owner" ]
}

@test "an empty lock left by an interrupted mkdir becomes recoverable" {
  mkdir -p "$TEMP_BROWSER_STATE_DIR/lock"
  touch -t 200101010000 "$TEMP_BROWSER_STATE_DIR/lock"
  run "$SCRIPT" acquire --owner b --reason second
  [ "$status" -eq 0 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = b ]
}

@test "an expired PID-less acquisition is recoverable" {
  "$SCRIPT" acquire --owner agent-a --reason first >/dev/null
  old_chrome_pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  rm "$TEMP_BROWSER_STATE_DIR/lock/pid"
  echo 1 > "$TEMP_BROWSER_STATE_DIR/lock/expires"
  run "$SCRIPT" acquire --owner agent-b --reason second
  kill "$old_chrome_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [ "$(cat "$TEMP_BROWSER_STATE_DIR/lock/owner")" = agent-b ]
}

@test "a live PID-less acquisition remains held" {
  mkdir -p "$TEMP_BROWSER_STATE_DIR/lock"
  printf 'agent-a\n' > "$TEMP_BROWSER_STATE_DIR/lock/owner"
  printf '%s\n' "$$" > "$TEMP_BROWSER_STATE_DIR/lock/acquirer"
  echo $(( $(date +%s) + 60 )) > "$TEMP_BROWSER_STATE_DIR/lock/expires"
  run "$SCRIPT" acquire --owner agent-b --reason second
  [ "$status" -eq 3 ]
  [ -d "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "TEMP_BROWSER_LAUNCH hook gets profile and port; its pid is recorded" {
  cat > "$TEST_DIR/hook" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "${TEMP_BROWSER_STATE_DIR}/hook-args"
nohup sleep 300 >/dev/null 2>&1 </dev/null &
echo "launching" >&2
echo "$!"
STUB
  chmod +x "$TEST_DIR/hook"
  export TEMP_BROWSER_LAUNCH="$TEST_DIR/hook"
  run "$SCRIPT" acquire --owner a --reason r
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "9399" ]
  profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  [ "$(sed -n 1p "$TEMP_BROWSER_STATE_DIR/hook-args")" = "$profile" ]
  [ "$(sed -n 2p "$TEMP_BROWSER_STATE_DIR/hook-args")" = "9399" ]
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  kill -0 "$pid"
  [ ! -e "$TEMP_BROWSER_STATE_DIR/launch-args" ]
}

@test "TEMP_BROWSER_LAUNCH hook that prints no pid frees the lock" {
  printf '#!/bin/bash\necho nope\n' > "$TEST_DIR/hook"
  chmod +x "$TEST_DIR/hook"
  export TEMP_BROWSER_LAUNCH="$TEST_DIR/hook"
  run "$SCRIPT" acquire --owner a --reason r
  [ "$status" -eq 1 ]
  [ ! -e "$TEMP_BROWSER_STATE_DIR/lock" ]
}

@test "TEMP_BROWSER_HEADED=1 launches in the background without headless" {
  cat > "$TEST_DIR/fake-open" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "${TEMP_BROWSER_STATE_DIR}/open-args"
while [ "$#" -gt 0 ] && [ "$1" != "--args" ]; do shift; done
shift
nohup "$FAKE_CHROME_LOOP" "$@" >/dev/null 2>&1 </dev/null &
STUB
  cat > "$TEST_DIR/chrome-loop" <<'STUB'
#!/bin/bash
while :; do sleep 1; done
STUB
  chmod +x "$TEST_DIR/fake-open" "$TEST_DIR/chrome-loop"
  export FAKE_CHROME_LOOP="$TEST_DIR/chrome-loop"
  export TEMP_BROWSER_OPEN="$TEST_DIR/fake-open"
  export TEMP_BROWSER_HEADED=1
  run "$SCRIPT" acquire --owner a --reason r
  [ "$status" -eq 0 ]
  args="$TEMP_BROWSER_STATE_DIR/open-args"
  grep -qx -- '-g' "$args"
  grep -qx -- '-n' "$args"
  ! grep -q -- '--headless' "$args" || false
  assert_keychain_isolation_flags "$args"
  grep -qx -- '--remote-debugging-port=9399' "$args"
  profile="$(cat "$TEMP_BROWSER_STATE_DIR/lock/profile")"
  pid="$(cat "$TEMP_BROWSER_STATE_DIR/lock/pid")"
  ps -p "$pid" -o command= | grep -q -- "--user-data-dir=$profile"
}

@test "headed launch never activates or raises" {
  ! grep -qE 'osascript|activate|open -a|open -n -a' "$SCRIPT" || false
  grep -q -- '-g -n -a' "$SCRIPT"
}
