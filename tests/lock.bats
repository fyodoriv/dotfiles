#!/usr/bin/env bats
# Tests for lib/lock.sh — lock acquisition, release, stale detection

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR"
  export DOTFILES_LOCK="$TEST_DIR/.dotfiles.lock"
  LOCK_LIB="$BATS_TEST_DIRNAME/../lib/lock.sh"

  # lock.sh calls warn() from colors.sh — provide a stub
  warn() { echo "WARN: $1"; }
  export -f warn
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "lock.sh exists and is sourceable" {
  [ -f "$LOCK_LIB" ]
  source "$LOCK_LIB"
}

@test "acquire_lock creates lock file" {
  source "$LOCK_LIB"
  acquire_lock "test-caller"
  [ -f "$DOTFILES_LOCK" ]
}

@test "lock file contains PID on first line" {
  source "$LOCK_LIB"
  acquire_lock "test-caller"
  local lock_pid
  lock_pid=$(head -1 "$DOTFILES_LOCK")
  [ "$lock_pid" = "$$" ]
}

@test "lock file contains caller name on second line" {
  source "$LOCK_LIB"
  acquire_lock "my-script"
  local lock_caller
  lock_caller=$(sed -n '2p' "$DOTFILES_LOCK")
  [ "$lock_caller" = "my-script" ]
}

@test "acquire_lock defaults caller to 'unknown'" {
  source "$LOCK_LIB"
  acquire_lock
  local lock_caller
  lock_caller=$(sed -n '2p' "$DOTFILES_LOCK")
  [ "$lock_caller" = "unknown" ]
}

@test "release_lock removes lock file" {
  source "$LOCK_LIB"
  acquire_lock "test-caller"
  [ -f "$DOTFILES_LOCK" ]
  release_lock
  [ ! -f "$DOTFILES_LOCK" ]
}

@test "acquire_lock fails when held by a live process" {
  source "$LOCK_LIB"
  # Start a background sleep so we have a live PID that's definitely ours
  sleep 60 &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "other-caller" > "$DOTFILES_LOCK"
  run acquire_lock "test-caller"
  kill "$bg_pid" 2>/dev/null; wait "$bg_pid" 2>/dev/null || true
  [ "$status" -eq 1 ]
  [[ "$output" == *"locked by other-caller"* ]]
}

@test "competing acquisitions allow only one winner" {
  local results_dir start_file worker worker_count
  results_dir="$TEST_DIR/results"
  start_file="$TEST_DIR/start"
  worker="$TEST_DIR/lock-worker.sh"
  worker_count=25
  mkdir -p "$results_dir"

  cat > "$worker" <<'EOF'
#!/usr/bin/env bash
set -u

warn() { :; }
source "$LOCK_LIB"

while [ ! -e "$START_FILE" ]; do
  sleep 0.01
done

if acquire_lock "$WORKER_NAME"; then
  printf 'success\n' > "$RESULTS_DIR/$WORKER_NAME"
  sleep 1
else
  printf 'fail\n' > "$RESULTS_DIR/$WORKER_NAME"
fi
EOF
  chmod +x "$worker"

  local pids=()
  local i
  for ((i = 1; i <= worker_count; i++)); do
    env \
      DOTFILES_LOCK="$DOTFILES_LOCK" \
      LOCK_LIB="$LOCK_LIB" \
      RESULTS_DIR="$results_dir" \
      START_FILE="$start_file" \
      WORKER_NAME="worker-$i" \
      bash "$worker" &
    pids+=("$!")
  done

  touch "$start_file"

  local pid
  for pid in "${pids[@]}"; do
    wait "$pid"
  done

  local successes failures total result_file result_value
  successes=0
  failures=0
  for result_file in "$results_dir"/*; do
    result_value=$(<"$result_file")
    case "$result_value" in
      success) successes=$((successes + 1)) ;;
      fail) failures=$((failures + 1)) ;;
    esac
  done

  total=$((successes + failures))
  [ "$total" -eq "$worker_count" ]
  [ "$successes" -eq 1 ]
  [ "$failures" -eq $((worker_count - 1)) ]
}

@test "a lock file still being written (empty, fresh) counts as held" {
  # acquire_lock creates the file, then writes the PID. Between the two, a
  # second caller saw an empty PID, took it as stale, and also won the lock.
  source "$LOCK_LIB"
  : > "$DOTFILES_LOCK"
  run acquire_lock "second-caller"
  [ "$status" -eq 1 ] || { echo "stole a lock that was still being written: $output"; return 1; }
  [ -f "$DOTFILES_LOCK" ]
  [ ! -s "$DOTFILES_LOCK" ]
}

@test "an empty lock file left by a crash is stale once it is old" {
  source "$LOCK_LIB"
  : > "$DOTFILES_LOCK"
  touch -t 202001010000 "$DOTFILES_LOCK"
  run acquire_lock "new-caller"
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale lock"* ]]
}

@test "acquire_lock steals stale lock (dead PID)" {
  source "$LOCK_LIB"
  # Use a PID that's certainly dead
  printf '%s\n%s\n' "99999" "dead-caller" > "$DOTFILES_LOCK"
  # Ensure that PID is actually dead (it almost certainly is)
  if kill -0 99999 2>/dev/null; then
    skip "PID 99999 is unexpectedly alive"
  fi
  run acquire_lock "new-caller"
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale lock"* ]]
}

@test "stale lock is replaced with new lock info" {
  source "$LOCK_LIB"
  printf '%s\n%s\n' "99999" "dead-caller" > "$DOTFILES_LOCK"
  if kill -0 99999 2>/dev/null; then
    skip "PID 99999 is unexpectedly alive"
  fi
  acquire_lock "replacement"
  local lock_pid lock_caller
  lock_pid=$(head -1 "$DOTFILES_LOCK")
  lock_caller=$(sed -n '2p' "$DOTFILES_LOCK")
  [ "$lock_pid" = "$$" ]
  [ "$lock_caller" = "replacement" ]
}

@test "acquire_lock reclaims a reused group ID only after the lock ages" {
  (
    # Give the unrelated process and the contender their own process groups.
    set -m
    sleep 60 3>&- &
    owner=$!
    trap 'kill "$owner" 2>/dev/null || true; wait "$owner" 2>/dev/null || true' EXIT
    printf '%s\nensure\ngroup\n' "$owner" > "$DOTFILES_LOCK"
    bash -ec '
      source "$1"
      if acquire_lock retry group; then exit 1; fi
      [ "$(head -1 "$DOTFILES_LOCK")" = "$2" ]
      perl -e "utime time, time - 7 * 3600, @ARGV or die" "$DOTFILES_LOCK"
      acquire_lock retry group
      [ "$(head -1 "$DOTFILES_LOCK")" = "$$" ]
      kill -0 -- "-$2"
    ' bash "$LOCK_LIB" "$owner" 3>&- &
    wait $!
  )
}

@test "an old live group keeps its lock when the leader command is unavailable" {
  source "$LOCK_LIB"
  local pgid
  pgid=$(ps -o pgid= -p "$$" | tr -d '[:space:]')
  printf '%s\nensure\ngroup\n' "$pgid" > "$DOTFILES_LOCK"
  touch -t 202001010000 "$DOTFILES_LOCK"
  ps() { return 1; }
  _lock_owner_alive "$pgid" group
}

@test "acquire_lock steals an old lock whose PID was reused by a non-dotfiles process" {
  source "$LOCK_LIB"
  sleep 60 &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "sync" > "$DOTFILES_LOCK"
  touch -t 202001010000 "$DOTFILES_LOCK"
  run acquire_lock "doctor"
  kill "$bg_pid" 2>/dev/null; wait "$bg_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale lock"* ]]
  [[ "$output" == *"not a dotfiles process"* ]]
}

@test "acquire_lock keeps an old lock held by a live dotfiles process" {
  source "$LOCK_LIB"
  printf '#!/bin/bash\nsleep 60\n' > "$TEST_DIR/dotfiles-sync"
  chmod +x "$TEST_DIR/dotfiles-sync"
  "$TEST_DIR/dotfiles-sync" &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "sync" > "$DOTFILES_LOCK"
  touch -t 202001010000 "$DOTFILES_LOCK"
  run acquire_lock "doctor"
  kill "$bg_pid" 2>/dev/null; wait "$bg_pid" 2>/dev/null || true
  [ "$status" -eq 1 ]
  [[ "$output" == *"locked by sync"* ]]
  [ "$(head -1 "$DOTFILES_LOCK")" = "$bg_pid" ]
}

@test "acquire_lock keeps a fresh lock held by a live non-dotfiles process" {
  source "$LOCK_LIB"
  sleep 60 &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "sync" > "$DOTFILES_LOCK"
  run acquire_lock "doctor"
  kill "$bg_pid" 2>/dev/null; wait "$bg_pid" 2>/dev/null || true
  [ "$status" -eq 1 ]
  [ "$(head -1 "$DOTFILES_LOCK")" = "$bg_pid" ]
}

@test "DOTFILES_LOCK_MAX_AGE controls when a reused PID counts as stale" {
  source "$LOCK_LIB"
  sleep 60 &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "sync" > "$DOTFILES_LOCK"
  sleep 2
  DOTFILES_LOCK_MAX_AGE=1 run acquire_lock "doctor"
  kill "$bg_pid" 2>/dev/null; wait "$bg_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
}

@test "a command that judged the old lock stale cannot remove the new one" {
  source "$LOCK_LIB"
  sleep 60 3>&- &
  local winner=$!
  printf '%s\n%s\n' "99999" "dead-caller" > "$DOTFILES_LOCK"
  # Between this command's judgement and its removal, another command takes
  # the old lock over.
  eval "real$(declare -f _lock_owner_alive)"
  _lock_owner_alive() {
    if [ ! -e "$TEST_DIR/taken" ]; then
      : > "$TEST_DIR/taken"
      printf '%s\n%s\n' "$winner" "winner" > "$DOTFILES_LOCK.new"
      mv "$DOTFILES_LOCK.new" "$DOTFILES_LOCK"
      return 1
    fi
    real_lock_owner_alive "$@"
  }
  run acquire_lock "late"
  kill "$winner" 2>/dev/null; wait "$winner" 2>/dev/null || true
  echo "$output"
  [ "$status" -eq 1 ]
  [ "$(head -1 "$DOTFILES_LOCK")" = "$winner" ]
}

@test "two commands that judge one stale lock at the same time: one gets it" {
  printf '%s\n%s\n' "99999" "dead-caller" > "$DOTFILES_LOCK"
  cat > "$TEST_DIR/contender.sh" <<'EOS'
warn() { :; }
source "$LOCK_LIB"
me="$1" other="$2"
eval "real$(declare -f _lock_owner_alive)"
await() {
  local n=0
  until [ -e "$TEST_DIR/$1" ]; do
    [ "$n" -lt 200 ] || exit 1
    n=$((n + 1))
    sleep 0.05
  done
}
_lock_owner_alive() {
  [ "$1" = 99999 ] || { real_lock_owner_alive "$@"; return; }
  : > "$TEST_DIR/judged.$me"
  await "judged.$other"
  # "second" removes only after "first" has its lock: the order that lost it.
  [ "$me" = first ] || await result.first
  return 1
}
if acquire_lock "$me"; then echo won > "$TEST_DIR/result.$me"; else echo refused > "$TEST_DIR/result.$me"; fi
# The winner stays alive until both have an answer.
await "result.$other"
EOS
  export LOCK_LIB TEST_DIR
  bash "$TEST_DIR/contender.sh" first second 3>&- &
  local first=$!
  bash "$TEST_DIR/contender.sh" second first 3>&- &
  local second=$!
  wait "$first" "$second" || true
  [ "$(cat "$TEST_DIR/result.first")" = won ]
  [ "$(cat "$TEST_DIR/result.second")" = refused ]
}

@test "the lock age is a number where stat is the GNU one" {
  source "$LOCK_LIB"
  : > "$DOTFILES_LOCK"
  touch -t 202001010000 "$DOTFILES_LOCK"
  # GNU stat: -f means "file system" and prints text; -c gives the time.
  stat() {
    if [ "$1" = -c ]; then
      perl -e 'print((stat $ARGV[0])[9], "\n")' "$3"
    else
      printf '  File: "%s"\n    ID: 0 Type: apfs\n' "$3"
      return 1
    fi
  }
  run _lock_age
  echo "$output"
  [[ "$output" =~ ^[0-9]+$ ]]
  [ "$output" -gt 86400 ]
}

@test "doctor takes the lock when --fix is any of the arguments" {
  sleep 60 3>&- &
  local owner=$!
  printf '%s\n%s\n' "$owner" "sync" > "$DOTFILES_LOCK"
  local doctor="$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" args bad=""
  for args in "--module editor --fix" "--json --fix --module editor" "--severity critical --fix-all --module editor"; do
    # shellcheck disable=SC2086 # each word is one argument
    run bash "$doctor" $args
    [ "$status" -eq 75 ] || bad="$bad [$args: $status]"
  done
  # Without --fix a filtered run only reads, so it needs no lock.
  run bash "$doctor" --module editor
  kill "$owner" 2>/dev/null; wait "$owner" 2>/dev/null || true
  [ -z "$bad" ] || { echo "ran under a held lock:$bad"; return 1; }
  [ "$status" -ne 75 ]
}

@test "release_lock is safe when no lock file exists" {
  source "$LOCK_LIB"
  [ ! -f "$DOTFILES_LOCK" ]
  release_lock
  [ ! -f "$DOTFILES_LOCK" ]
}

@test "DOTFILES_LOCK can be overridden via env" {
  CUSTOM_LOCK="$TEST_DIR/custom.lock"
  export DOTFILES_LOCK="$CUSTOM_LOCK"
  source "$LOCK_LIB"
  acquire_lock "custom-test"
  [ -f "$CUSTOM_LOCK" ]
  [ ! -f "$TEST_DIR/.dotfiles.lock" ] || [ "$CUSTOM_LOCK" = "$TEST_DIR/.dotfiles.lock" ]
}

@test "lock file has correct format (two lines)" {
  source "$LOCK_LIB"
  acquire_lock "format-test"
  local line_count
  line_count=$(wc -l < "$DOTFILES_LOCK")
  [ "$line_count" -eq 2 ]
}

@test "wait_for_lock steals stale lock then acquires" {
  source "$LOCK_LIB"
  printf '%s\n%s\n' "99999" "dead-caller" > "$DOTFILES_LOCK"
  wait_for_lock "apply" 5
  [ -f "$DOTFILES_LOCK" ]
  lock_caller=$(sed -n '2p' "$DOTFILES_LOCK")
  [ "$lock_caller" = "apply" ]
  release_lock
}

@test "wait_for_lock fails when live process holds lock" {
  source "$LOCK_LIB"
  sleep 30 &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "other-caller" > "$DOTFILES_LOCK"
  run wait_for_lock "apply" 2
  [ "$status" -eq 1 ]
  kill "$bg_pid" 2>/dev/null || true
  wait "$bg_pid" 2>/dev/null || true
}

@test "wait_for_lock says once that it waits, updates at most every 30 s, and says when it gives up" {
  source "$LOCK_LIB"
  sleep 30 &
  local bg_pid=$!
  printf '%s\n%s\n' "$bg_pid" "upgrade" > "$DOTFILES_LOCK"
  # 4 s between updates instead of 30 keeps the test short.
  DOTFILES_LOCK_NOTE_EVERY=4 run wait_for_lock "apply" 9
  kill "$bg_pid" 2>/dev/null || true
  wait "$bg_pid" 2>/dev/null || true
  echo "$output"
  [ "$status" -eq 1 ]
  [ "$(grep -c 'Waiting for the lock held by upgrade (pid '"$bg_pid"')' <<< "$output")" -eq 1 ]
  [ "$(grep -c 'Still waiting' <<< "$output")" -eq 2 ]
  [ "$(grep -c 'Timed out after 9s' <<< "$output")" -eq 1 ]
  [ "$(grep -c 'Skipping' <<< "$output")" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
}

@test "wait_for_lock stops at once when the lock cannot be made" {
  source "$LOCK_LIB"
  DOTFILES_LOCK="$TEST_DIR/missing/.dotfiles.lock"
  SECONDS=0
  run wait_for_lock "apply" 20
  [ "$status" -eq 1 ]
  [ "$SECONDS" -lt 5 ]
  [ "$(grep -c 'Cannot create lock' <<< "$output")" -eq 1 ]
  [[ "$output" != *Waiting* ]]
}

@test "wait_for_lock tries again when the holder let go after the failed try (#1697)" {
  source "$LOCK_LIB"
  eval "real_$(declare -f acquire_lock)"
  # The first try fails and leaves no lock file.
  calls=0
  acquire_lock() { calls=$((calls + 1)); [ "$calls" -gt 1 ] && real_acquire_lock "$@"; }
  run wait_for_lock "upgrade" 5
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "acquire_lock gives up when the lock folder is not writable (#1697)" {
  [ "$(id -u)" -ne 0 ] || skip "root writes to any folder"
  source "$BATS_TEST_DIRNAME/../lib/run-with-timeout.sh"
  mkdir "$TEST_DIR/readonly"
  chmod 500 "$TEST_DIR/readonly"
  export DOTFILES_LOCK="$TEST_DIR/readonly/.dotfiles.lock"
  run run_with_timeout 20 bash -c 'source "$1"; acquire_lock apply' _ "$LOCK_LIB"
  chmod 700 "$TEST_DIR/readonly"
  [ "$status" -eq 1 ] || { echo "status=$status"; return 1; }
  [[ "$output" == *"Cannot create lock"* ]]
}

@test "a folder at the lock path is never acquired (ln would link inside it)" {
  source "$LOCK_LIB"
  mkdir -p "$DOTFILES_LOCK"
  run acquire_lock "apply"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is a directory"* ]]
  [ -z "$(ls -A "$DOTFILES_LOCK")" ]
  SECONDS=0
  run wait_for_lock "apply" 20
  [ "$status" -eq 1 ]
  [ "$SECONDS" -lt 5 ]
  [ -z "$(ls -A "$DOTFILES_LOCK")" ]
}

@test "a symlink at the lock path is refused at once, also a broken one" {
  source "$LOCK_LIB"
  mkdir -p "$TEST_DIR/target"
  ln -s "$TEST_DIR/target" "$DOTFILES_LOCK"
  run acquire_lock "apply"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is a symlink"* ]]
  [ -z "$(ls -A "$TEST_DIR/target")" ]
  rm -f "$DOTFILES_LOCK"
  ln -s "$TEST_DIR/nowhere" "$DOTFILES_LOCK"
  SECONDS=0
  # perl's alarm stops an endless loop (no coreutils timeout needed).
  run perl -e '$SIG{ALRM} = "DEFAULT"; alarm 10; exec @ARGV' bash -c 'source "$1"; wait_for_lock apply 20' _ "$LOCK_LIB"
  [ "$status" -eq 1 ]
  [ "$SECONDS" -lt 5 ]
  [[ "$output" == *"is a symlink"* ]]
}

@test "wait_for_lock prints nothing when the lock is free" {
  source "$LOCK_LIB"
  run wait_for_lock "apply" 5
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "lib/lock.sh shellcheck disable lines carry an inline rationale" {
  # Convention: every `# shellcheck disable=CODE` in lib/lock.sh must end
  # with `# <reason>` so a future reader (or auto-fix tool) knows why
  # the disable is intentional.
  #
  # The SC2064 disable in particular is non-obvious: the trap deliberately
  # expands $DOTFILES_LOCK at registration time so cleanup still works
  # after the variable is unset. Stripping that comment loses the
  # rationale and invites a "fix" that breaks lock cleanup.
  local lib="$BATS_TEST_DIRNAME/../lib/lock.sh"
  local bad
  bad=$(grep -nE '# shellcheck disable=' "$lib" | grep -vE 'disable=[^ ]+ +# .+' || true)
  [ -z "$bad" ] || {
    echo "lib/lock.sh has shellcheck disable lines without inline rationale:"
    echo "$bad"
    echo "convention: '# shellcheck disable=CODE # <reason>'"
    return 1
  }
}
