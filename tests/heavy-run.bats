#!/usr/bin/env bats
# Tests for bin/heavy-run — heavy commands in shared slots (one by default), at low priority.
# Most tests pin one slot (the old single-lock behavior); the slot tests set more.

SCRIPT="$BATS_TEST_DIRNAME/../bin/heavy-run"
load helpers/realtime-probe

bats_require_minimum_version 1.5.0

# Each test owns its queue and scratch home. The affected gate runs this
# file separately so its workers share one job budget.
setup_file() {
  unset BATS_NO_PARALLELIZE_WITHIN_FILE
}

setup() {
  export HEAVY_RUN_DIR="$BATS_TEST_TMPDIR/hr"
  # A scratch HOME keeps the real heavy_run_* settings out; a probe that
  # prints nothing means memory is fine, so tests do not depend on this Mac.
  export HOME="$BATS_TEST_TMPDIR/home" HEAVY_RUN_SLOTS=1 HEAVY_RUN_RAMP=0 HEAVY_RUN_PROBE=true
  # No real-time app holds the tests, even while one runs on this Mac.
  export HEAVY_RUN_PAUSE_APPS=""
  # A test with a pressure probe must not unload a real model on this Mac.
  export HEAVY_RUN_FREE_MODEL=0
  unset XDG_CONFIG_HOME OLLAMA_HOST HEAVY_RUN_MODEL_IDLE_SECONDS HEAVY_RUN_MAX_LOAD HEAVY_RUN_EXCLUSIVE_WAIT HEAVY_RUN_LOAD_FLOOR HEAVY_RUN_LOAD_PROBE
  unset HEAVY_RUN_REALTIME_SLOTS
  unset HEAVY_RUN_HELD HEAVY_RUN_TOKEN FIFO_RELEASE orphan_pids
  unset BATS_RT_PROBE_ROOT BATS_RT_PROBE_CHILDREN
}

teardown() {
  if [ -n "${orphan_pids:-}" ]; then
    kill -KILL $orphan_pids 2>/dev/null || true
  fi
  rt_probe_cleanup
  if [ -n "${INCOMPLETE_HOLDER:-}" ]; then
    [ -z "${FIFO_RELEASE:-}" ] || release_fifo_holder
    local child live
    for child in "$INCOMPLETE_HOLDER" "${INCOMPLETE_WAITER:-}" "${FAKE_PID:-}"; do
      [ -n "$child" ] || continue
      for live in $(jobs -p); do
        if [ "$live" = "$child" ]; then
          kill -CONT "$child" 2>/dev/null || true
          kill -TERM "$child" 2>/dev/null || true
        fi
      done
      wait "$child" 2>/dev/null || true
    done
    FIFO_RELEASE=""
  fi
  if [ -n "${FIFO_RELEASE:-}" ]; then
    release_fifo_holder
    wait
  fi
}

# Wait up to 5 s until $1 runs (default 1) hold a slot.
wait_held() {
  local i
  for i in $(seq 50); do
    [ "$("$SCRIPT" --status | grep -c "^slot ")" -ge "${1:-1}" ] && return 0
    sleep 0.1
  done
  return 1
}

# Run "$2..." again until the function $1 accepts $output and $lines, for at
# most 10 s (ASK_SECONDS). On failure it prints the last output.
ask_until() {
  local check=$1 limit=${ASK_SECONDS:-10}
  local end=$((SECONDS + limit))
  shift
  while :; do
    run "$@"
    "$check" && return 0
    [ "$SECONDS" -lt "$end" ] || break
    sleep 0.1
  done
  printf '%s not met in %s s (exit %s); last output:\n%s\n' "$check" "$limit" "$status" "$output" >&2
  return 1
}

@test "heavy-run: ask_until asks again until the text is there" {
  asked="$BATS_TEST_TMPDIR/asked"
  late() { echo . >>"$asked"; [ "$(wc -l <"$asked")" -ge 3 ] && echo ready || echo starting; }
  is_ready() { [ "$output" = ready ]; }
  ask_until is_ready late
  [ "$(wc -l <"$asked")" -eq 3 ]
}

@test "heavy-run: ask_until prints the last output when the text never comes" {
  is_ready() { [ "$output" = ready ]; }
  ASK_SECONDS=1 run ask_until is_ready echo "queue 1: starting"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is_ready not met in 1 s"*"queue 1: starting"* ]]
}

@test "heavy-run: runs the command and returns its exit status" {
  run --separate-stderr "$SCRIPT" sh -c 'echo hi; exit 3'
  [ "$status" -eq 3 ]
  [ "$output" = "hi" ]
}

priority_fixture() {
  local fixture="$BATS_TEST_TMPDIR/priority"
  mkdir -p "$fixture"
  cat > "$fixture/HeavyPriorityFixture.pm" <<'PERL'
package HeavyPriorityFixture;
BEGIN {
  *CORE::GLOBAL::getpriority = sub { return 0 + $ENV{FIXTURE_NICE} };
  *CORE::GLOBAL::setpriority = sub {
    die "priority increase attempted\n" if $_[2] < $ENV{FIXTURE_NICE};
    $ENV{FIXTURE_NICE} = $_[2];
    return 1;
  };
}
1;
PERL
  cat > "$fixture/nice" <<'SH'
#!/bin/sh
[ "$1" = -n ] || exit 99
FIXTURE_NICE=$((FIXTURE_NICE + $2))
[ "$FIXTURE_NICE" -le 20 ] || FIXTURE_NICE=20
export FIXTURE_NICE
shift 2
[ "$1" != -- ] || shift
exec "$@"
SH
  chmod +x "$fixture/nice"
  export PATH="$fixture:$PATH" PERL5LIB="$fixture" PERL5OPT=-MHeavyPriorityFixture
}

@test "heavy-run: absolute priority reaches 15 from inherited 0" {
  priority_fixture
  FIXTURE_NICE=0 run "$SCRIPT" sh -c 'echo "$FIXTURE_NICE"'
  [ "$status" -eq 0 ]
  [ "$output" = 15 ]
}

@test "heavy-run: absolute priority reaches 15 from inherited 10" {
  priority_fixture
  FIXTURE_NICE=10 run "$SCRIPT" sh -c 'echo "$FIXTURE_NICE"'
  [ "$status" -eq 0 ]
  [ "$output" = 15 ]
}

@test "heavy-run: absolute priority stays 15 from inherited 15" {
  priority_fixture
  FIXTURE_NICE=15 run "$SCRIPT" sh -c 'echo "$FIXTURE_NICE"'
  [ "$status" -eq 0 ]
  [ "$output" = 15 ]
}

@test "heavy-run: absolute priority rejects inherited 20 without running command" {
  priority_fixture
  FIXTURE_NICE=20 run "$SCRIPT" touch "$BATS_TEST_TMPDIR/ran"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot raise priority"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/ran" ]
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: absolute priority honors a configured target" {
  priority_fixture
  FIXTURE_NICE=10 HEAVY_RUN_NICE=18 run "$SCRIPT" sh -c 'echo "$FIXTURE_NICE"'
  [ "$status" -eq 0 ]
  [ "$output" = 18 ]
}

@test "heavy-run: absolute priority applies configured nested targets without waiting" {
  priority_fixture
  FIXTURE_NICE=10 run "$SCRIPT" sh -c 'HEAVY_RUN_NICE=18 "$1" sh -c '\''echo "$FIXTURE_NICE"'\''; echo "$FIXTURE_NICE"' sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = $'18\n15' ]
}

@test "heavy-run: absolute priority is 15 for a real command" {
  run "$SCRIPT" perl -e 'print getpriority(0, 0), "\n"'
  [ "$status" -eq 0 ]
  [ "$output" = 15 ]
}

@test "heavy-run: two runs never overlap" {
  log="$BATS_TEST_TMPDIR/order"
  "$SCRIPT" sh -c "echo start1 >>'$log'; sleep 1; echo end1 >>'$log'" &
  wait_held
  "$SCRIPT" sh -c "echo start2 >>'$log'; echo end2 >>'$log'"
  wait
  run cat "$log"
  [ "${lines[0]}" = "start1" ]
  [ "${lines[1]}" = "end1" ]
  [ "${lines[2]}" = "start2" ]
  [ "${lines[3]}" = "end2" ]
}

@test "heavy-run: nohup preserves ignored HUP for the wrapper and command" {
  run nohup "$SCRIPT" sh -ec 'kill -HUP "$PPID"; kill -HUP "$$"; echo ok'
  [ "$status" -eq 0 ]
  [ "$output" = ok ]
}

@test "heavy-run: inherited ignored INT and TERM survive the queue and exec" {
  start_fifo_holder
  wait_held
  perl -e '$SIG{INT} = $SIG{TERM} = "IGNORE"; exec @ARGV or die $!' \
    "$SCRIPT" sh -ec 'kill -INT "$$"; kill -TERM "$$"; echo ok' >"$BATS_TEST_TMPDIR/result" &
  pid=$!
  wait_queued 1
  kill -INT "$pid"
  kill -TERM "$pid"
  release_fifo_holder
  wait "$pid"
  [ "$(cat "$BATS_TEST_TMPDIR/result")" = ok ]
}

@test "heavy-run: SIGTERM to the wrapper stops the command and frees the lock only then" {
  log="$BATS_TEST_TMPDIR/order"
  "$SCRIPT" sh -c "trap 'echo term1 >>\"$log\"; exit 143' TERM; echo start1 >>'$log'; sleep 5 & wait" &
  pid=$!
  for i in $(seq 50); do grep -q start1 "$log" 2>/dev/null && break; sleep 0.1; done
  kill -TERM "$pid"
  "$SCRIPT" sh -c "echo start2 >>'$log'"
  wait "$pid" || true
  run cat "$log"
  [ "${lines[0]}" = "start1" ]
  [ "${lines[1]}" = "term1" ]
  [ "${lines[2]}" = "start2" ]
}

@test "heavy-run: --status names the holder, then free" {
  start_holder
  wait_held
  run "$SCRIPT" --status
  [ "${lines[0]}" = "busy: 1/1 slots" ]
  [[ "${lines[1]}" == "slot 1: "*"cmd=perl -e "* ]]
  release_all
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: --status ignores an owner line whose pid is gone" {
  mkdir -p "$HEAVY_RUN_DIR"
  sh -c 'exit 0' & dead=$!
  wait "$dead"
  echo "10:00:00 pid=$dead cwd=/x cmd=old" >"$HEAVY_RUN_DIR/owner"
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: a nested call runs at once and keeps the outer owner line" {
  run --separate-stderr "$SCRIPT" sh -c "'$SCRIPT' sh -c 'echo inner'; '$SCRIPT' --status"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "inner" ]
  [[ "${lines[1]}" == busy:* ]]
}

@test "heavy-run: a nested call reuses an exclusive lock" {
  HEAVY_RUN_EXCLUSIVE_WAIT=2 run "$SCRIPT" --exclusive "$SCRIPT" --exclusive sh -c 'echo "$HEAVY_RUN_SLOT"'
  [ "$status" -eq 0 ]
  [ "$output" = exclusive ]
}

@test "heavy-run: rejects a bad HEAVY_RUN_NICE" {
  HEAVY_RUN_NICE=x run "$SCRIPT" true
  [ "$status" -eq 2 ]
  [[ "$output" == *HEAVY_RUN_NICE* ]]
}

@test "heavy-run: no arguments prints usage and exits 2; --help exits 0" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == Usage:* ]]
  run "$SCRIPT" --help
  [ "$status" -eq 0 ]
}

@test "heavy-run: a leftover background child does not keep the lock" {
  "$SCRIPT" sh -c '(sleep 4 &) ; exit 0'
  start=$(date +%s)
  "$SCRIPT" true
  [ $(( $(date +%s) - start )) -lt 3 ]
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: a command that starts with a dash is not a nice option" {
  run -127 --separate-stderr "$SCRIPT" -n 5 true
}

@test "heavy-run: rejects HEAVY_RUN_NICE above 20" {
  HEAVY_RUN_NICE=25 run "$SCRIPT" true
  [ "$status" -eq 2 ]
}

@test "heavy-run: a stale HEAVY_RUN_HELD does not skip a free lock" {
  mkdir -p "$HEAVY_RUN_DIR"
  HEAVY_RUN_HELD="$HEAVY_RUN_DIR/lock" run "$SCRIPT" sh -c "'$SCRIPT' --status"
  [[ "$output" == busy:* ]]
}

@test "heavy-run: a stale HEAVY_RUN_HELD queues when another run reuses the slot" {
  local saved="$BATS_TEST_TMPDIR/saved" started="$BATS_TEST_TMPDIR/started" waiter
  "$SCRIPT" sh -c 'printf "%s\n" "$HEAVY_RUN_HELD" "$HEAVY_RUN_TOKEN" > "$1"' sh "$saved"
  start_fifo_holder
  wait_held
  {
    read -r HEAVY_RUN_HELD
    read -r HEAVY_RUN_TOKEN
  } < "$saved"
  export HEAVY_RUN_HELD HEAVY_RUN_TOKEN
  "$SCRIPT" touch "$started" &
  waiter=$!
  wait_queued 1
  [ ! -e "$started" ]
  release_fifo_holder
  wait "$waiter"
  [ -e "$started" ]
}

# Wait up to 5 s until --status lists $1 live queue entries, each past its
# first start check: a new ticket reads "(waiting: starting)" until then.
# An optional reason must appear in a queue entry in the same snapshot.
wait_queued() {
  local i s
  for i in $(seq 50); do
    s=$("$SCRIPT" --status)
    if [ "$(grep -c '^queue ' <<<"$s")" -ge "$1" ] && ! grep -q '(waiting: starting)' <<<"$s"; then
      if [ -z "${2:-}" ] || grep '^queue ' <<<"$s" | grep -Fq "(waiting: $2)"; then
        return 0
      fi
    fi
    sleep 0.1
  done
  redact <<<"$s" >&2
  return 1
}
redact() { sed -E 's/ cwd=.*( \((waiting|running))/\1/; s/ cwd=.*//'; }

# The 60-second alarm only bounds an abandoned fixture, not queue acceptance.
start_fifo_holder() {
  FIFO_RELEASE="$BATS_TEST_TMPDIR/release-holder"
  "$SCRIPT" perl -e '$SIG{ALRM} = "DEFAULT"; alarm 60; until (-e $ARGV[0]) { select undef, undef, undef, 0.1 }' "$FIFO_RELEASE" &
}

release_fifo_holder() {
  : > "$FIFO_RELEASE"
}

# Hold a live ticket (an flock on its file) without taking the lock; the pid
# is $FAKE_PID. $1 is the ticket number. Stop it with: kill "$FAKE_PID".
fake_live_ticket() {
  local mode="${2:-complete}" ready="$BATS_TEST_TMPDIR/fake-ticket-ready" i
  mkdir -p "$HEAVY_RUN_DIR/queue"
  perl -e 'use Fcntl ":flock"; use IO::Handle; open(F, ">>", "$ARGV[0]-$$") or die; flock(F, LOCK_EX) or die; print F "pid=$$ cwd=/x cmd=fake\n"; print F "wait=\nproject=fixture\nkind=v2\nexclusive=0\n" if $ARGV[1] eq "complete"; F->flush; close STDOUT; open(R, ">", $ARGV[2]) or die; close R; sleep 30' "$HEAVY_RUN_DIR/queue/$1" "$mode" "$ready" &
  FAKE_PID=$!
  for i in $(seq 50); do [ -e "$ready" ] && return 0; sleep 0.1; done
  return 1
}

@test "heavy-run: multiline commands cannot add ticket or owner fields" {
  export HEAVY_RUN_SLOTS=2
  FIFO_RELEASE="$BATS_TEST_TMPDIR/release-holder"
  timeout 10 "$SCRIPT" sh -c $'true\nproject=x\nproject_id=y\nwhile [ ! -f "$1" ]; do sleep 0.1; done\ntest "$project" = x' sh "$FIFO_RELEASE" $'a\rb' &
  holder=$!
  # A slot lock can precede its owner record. Wait for the displayed command.
  local i
  for i in $(seq 50); do
    run "$SCRIPT" --status
    [ "$status" -eq 0 ]
    [[ "$output" != *"queue project metadata unavailable"* ]]
    [[ "$output" == *"slot "*"cmd=sh -c true"* ]] && break
    sleep 0.1
  done
  [[ "$output" == *"slot "*'true\nproject=x\nproject_id=y\n'*'a\rb'* ]]
  run --separate-stderr timeout 8 "$SCRIPT" echo second
  [ "$status" -eq 0 ]
  [ "$output" = second ]
  release_fifo_holder
  wait "$holder"
}

@test "heavy-run: a multiline working directory cannot add project fields" {
  local dir="$BATS_TEST_TMPDIR/"$'work\r\nproject=other'
  mkdir "$dir"
  cd "$dir"
  unset HEAVY_RUN_PROJECT
  run --separate-stderr timeout 10 "$SCRIPT" sh -c 'printf %s "$PWD"'
  [ "$status" -eq 0 ]
  [ "$output" = "$dir" ]
}

@test "heavy-run: three waiters run in arrival order behind a holder" {
  log="$BATS_TEST_TMPDIR/fifo"
  start_fifo_holder
  wait_held
  for n in A B C; do
    "$SCRIPT" sh -c "echo $n >>'$log'" &
    wait_queued $(( $(printf '%d' "'$n") - 64 ))
  done
  run "$SCRIPT" --status
  [[ "${lines[2]}" == "queue 1: "*"echo A"* ]]
  [[ "${lines[3]}" == "queue 2: "*"echo B"* ]]
  [[ "${lines[4]}" == "queue 3: "*"echo C"* ]]
  release_fifo_holder
  wait
  run cat "$log"
  [ "${lines[0]}" = "A" ]
  [ "${lines[1]}" = "B" ]
  [ "${lines[2]}" = "C" ]
}

# Queue a long command, then a short one, behind a holder; print their run order.
short_and_long_order() {
  log="$BATS_TEST_TMPDIR/short"
  cmd_long="echo long >>'$log'"
  # A test can make the first run of the short command fail: it writes $end.
  end="$BATS_TEST_TMPDIR/prime-end"
  [ -e "$end" ] || : >"$end"
  cmd_short="echo short >>'$log'; . '$end'"
  "$SCRIPT" sh -c "$cmd_short" || true
  : >"$end"
  : >"$log"
  start_fifo_holder
  wait_held
  "$SCRIPT" "$@" sh -c "$cmd_long" &
  wait_queued 1
  "$SCRIPT" sh -c "$cmd_short" &
  wait_queued 2
  sleep "${HOLD_SECONDS:-1}"
  ask_until "${STATUS_CHECK:-true}" "$SCRIPT" --status
  status_lines=("${lines[@]}")
  release_fifo_holder
  wait
  tr '\n' ' ' <"$log"
}

@test "heavy-run: a command that last ran short goes ahead of a longer waiter" {
  [ "$(short_and_long_order)" = "short long " ]
}

# Use actual command keys but deterministic durations. No timing sleeps.
queue_short_commands() {
  local log="$BATS_TEST_TMPDIR/order" history="$HEAVY_RUN_DIR/durations.tsv" label
  export HEAVY_RUN_SHORT_SECONDS=60
  for label in slower first second; do
    "$SCRIPT" sh -c "echo $label >>'$log'"
  done
  awk 'BEGIN {FS=OFS="\t"} {$2 = NR == 1 ? 45 : 3; print}' "$history" > "$history.new"
  mv "$history.new" "$history"
  : > "$log"
  start_fifo_holder
  wait_held
  "$SCRIPT" sh -c "echo unknown >>'$log'" &
  wait_queued 1
  "$SCRIPT" sh -c "echo slower >>'$log'" &
  wait_queued 2
  if [ "$1" = aged ]; then
    # Age only the second ticket. Aging the first would mask overtaking.
    perl -e '
      my @tickets = sort grep { m{/\d+-[1-9]\d*$} } @ARGV;
      die unless @tickets == 2;
      my $then = time() - 301;
      utime $then, $then, $tickets[1] or die;
    ' "$HEAVY_RUN_DIR"/queue/*-*
  fi
  "$SCRIPT" sh -c "echo first >>'$log'" &
  wait_queued 3
  "$SCRIPT" sh -c "echo second >>'$log'" &
  wait_queued 4
  release_fifo_holder
  wait
}

@test "heavy-run: the shortest known runs start first with stable ties" {
  queue_short_commands fresh
  [ "$(cat "$BATS_TEST_TMPDIR/order")" = $'first\nsecond\nslower\nunknown' ]
}

@test "heavy-run: duration sorting stops at a short ticket waiting five minutes" {
  queue_short_commands aged
  [ "$(cat "$BATS_TEST_TMPDIR/order")" = $'unknown\nslower\nfirst\nsecond' ]
}

@test "heavy-run: a run behind a later short run names it as its blocker" {
  blocker_rows() {
    [[ "${lines[2]}" == "queue 1: "*"echo long"*"(waiting: behind queue 2)" ]] &&
      [[ "${lines[3]}" == "queue 2: "*"echo short"*"(waiting: no free slot (1/1 busy))" ]]
  }
  # The status is asked until it matches, so this test needs no hold.
  STATUS_CHECK=blocker_rows HOLD_SECONDS=0
  # No command substitution: it would lose status_lines.
  short_and_long_order >"$BATS_TEST_TMPDIR/out"
}

@test "heavy-run: HEAVY_RUN_SHORT_SECONDS=0 keeps arrival order" {
  export HEAVY_RUN_SHORT_SECONDS=0
  [ "$(short_and_long_order)" = "long short " ]
}

@test "heavy-run: a short run never passes an exclusive waiter" {
  [ "$(short_and_long_order --exclusive)" = "long short " ]
}

@test "heavy-run: a long-waiting run is not passed again" {
  export HEAVY_RUN_SHORT_SECONDS=1 HOLD_SECONDS=7
  [ "$(short_and_long_order)" = "long short " ]
}

@test "heavy-run: a failed run does not count as short" {
  echo 'exit 1' >"$BATS_TEST_TMPDIR/prime-end"
  [ "$(short_and_long_order)" = "long short " ]
}

@test "heavy-run: a killed run does not count as short" {
  echo 'kill -TERM $$' >"$BATS_TEST_TMPDIR/prime-end"
  [ "$(short_and_long_order)" = "long short " ]
}

@test "heavy-run: an older waiter turns the short-first order off" {
  OLD="$BATS_TEST_DIRNAME/fixtures/heavy-run-429"
  log="$BATS_TEST_TMPDIR/order"
  "$SCRIPT" sh -c "echo short >>'$log'"
  : >"$log"
  start_fifo_holder
  wait_held
  "$OLD" sh -c "echo old >>'$log'" &
  wait_queued 1
  "$SCRIPT" sh -c "echo long >>'$log'" &
  wait_queued 2
  "$SCRIPT" sh -c "echo short >>'$log'" &
  wait_queued 3
  # The fixed wait stays: short must not pass the older waiter in this time.
  sleep 1
  older_first_rows() {
    [[ "${lines[2]}" == "queue 1: "*"echo old"*"(waiting: no free slot (1/1 busy))" ]] &&
      [[ "${lines[3]}" == "queue 2: "*"echo long"*"(waiting: behind queue 1)" ]] &&
      [[ "${lines[4]}" == "queue 3: "*"echo short"*"(waiting: behind queue 1)" ]]
  }
  # Ask while the older waiter is queued: after it starts, short goes first again.
  ask_until older_first_rows "$SCRIPT" --status
  release_fifo_holder
  wait
  [ "$(head -n 1 "$log")" = old ]
}

@test "heavy-run: the command history needs this machine's key" {
  "$SCRIPT" true
  [ "$(perl -e 'printf "%o", (stat $ARGV[0])[2] & 07777' "$HEAVY_RUN_DIR/hmac-key")" = 600 ]
  first=$(cut -f1 "$HEAVY_RUN_DIR/durations.tsv")
  # Not the plain hash of the project and the command, which anyone can compute.
  plain=$(printf '%s\0%s' "$BATS_TEST_TMPDIR" true | shasum -a 256 | cut -d' ' -f1)
  HEAVY_RUN_PROJECT="$BATS_TEST_TMPDIR" "$SCRIPT" true
  run grep -c "^$plain" "$HEAVY_RUN_DIR/durations.tsv"
  [ "$output" = 0 ]
  # Without the key file: a new key and an empty history.
  rm "$HEAVY_RUN_DIR/hmac-key"
  "$SCRIPT" true
  [ "$(wc -l <"$HEAVY_RUN_DIR/durations.tsv" | tr -d ' ')" = 1 ]
  [ "$(cut -f1 "$HEAVY_RUN_DIR/durations.tsv")" != "$first" ]
}

@test "heavy-run: status names the blocker behind a browser-limit row" {
  export HEAVY_RUN_SLOTS=2
  log="$BATS_TEST_TMPDIR/browser"
  "$SCRIPT" --browser sh -c "echo b >>'$log'"
  "$SCRIPT" sh -c "echo s >>'$log'"
  FIFO_RELEASE="$BATS_TEST_TMPDIR/release-holder"
  local hold='until (-e $ARGV[0]) { select undef, undef, undef, 0.1 }'
  "$SCRIPT" --browser perl -e "\$SIG{ALRM} = 'DEFAULT'; alarm 60; $hold" "$FIFO_RELEASE" &
  "$SCRIPT" perl -e "\$SIG{ALRM} = 'DEFAULT'; alarm 60; $hold" "$FIFO_RELEASE" &
  wait_held 2
  "$SCRIPT" --browser sh -c "echo b >>'$log'" &
  wait_queued 1
  "$SCRIPT" sh -c "echo long >>'$log'" &
  wait_queued 2
  "$SCRIPT" sh -c "echo s >>'$log'" &
  wait_queued 3
  browser_limit_rows() {
    [[ "$output" == *"queue 1: "*"(waiting: browser limit: 1/1 browser runs)"* ]] &&
      [[ "$output" == *"queue 2: "*"echo long"*"(waiting: behind queue 3)"* ]]
  }
  ask_until browser_limit_rows "$SCRIPT" --status
  release_fifo_holder
  wait
}

@test "heavy-run: a project named like a hold does not change the logged reason" {
  export HEAVY_RUN_SLOTS=2 HEAVY_RUN_PROJECT_SLOTS=1 HEAVY_RUN_PROJECT="real-time-exclusive"
  start_fifo_holder
  wait_held
  "$SCRIPT" true &
  wait_queued 1
  sleep 1
  release_fifo_holder
  wait
  grep -q 'why=project-cap:' "$HEAVY_RUN_DIR/waits.log"
}

@test "heavy-run: the wait log says why a run waited" {
  start_fifo_holder
  wait_held
  "$SCRIPT" true &
  wait_queued 1
  "$SCRIPT" true &
  wait_queued 2
  sleep 2
  release_fifo_holder
  wait
  # Both waiters count the full slot, the one behind the other too.
  [ "$(grep -c 'why=.*slots:[1-9]' "$HEAVY_RUN_DIR/waits.log")" -eq 2 ]
  # A run that did not wait has no reason.
  [[ "$(head -n 1 "$HEAVY_RUN_DIR/waits.log")" != *why=* ]]
}

@test "heavy-run: a dead waiter's ticket does not block the queue and is removed" {
  mkdir -p "$HEAVY_RUN_DIR/queue"
  sh -c 'exit 0' & dead=$!
  wait "$dead"
  echo "pid=$dead cwd=/x cmd=ghost" >"$HEAVY_RUN_DIR/queue/0000000000-$dead"
  run timeout 10 "$SCRIPT" echo ran
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  [ ! -e "$HEAVY_RUN_DIR/queue/0000000000-$dead" ]
}

@test "heavy-run: --status lists the queue in order" {
  start_fifo_holder
  wait_held
  "$SCRIPT" sh -c "echo first" &
  wait_queued 1
  "$SCRIPT" sh -c "echo second" &
  wait_queued 2
  run "$SCRIPT" --status
  [[ "${lines[0]}" == busy:* ]]
  [[ "${lines[2]}" == "queue 1: "*"echo first"* ]]
  [[ "${lines[3]}" == "queue 2: "*"echo second"* ]]
  release_fifo_holder
  wait
}

@test "heavy-run: a waiter stopped by SIGTERM removes its own ticket" {
  "$SCRIPT" sleep 2 &
  wait_held
  "$SCRIPT" true &
  pid=$!
  wait_queued 1
  kill -TERM "$pid"
  rc=0; wait "$pid" || rc=$?
  [ "$rc" -eq 143 ]
  # The gate ticket stays while the first run holds it.
  [ -z "$(ls "$HEAVY_RUN_DIR/queue" | grep -v "^0000000000-0$")" ]
  wait
}

@test "heavy-run: a waiter stopped by SIGINT exits 130 and by SIGHUP exits 129" {
  "$SCRIPT" sleep 3 &
  wait_held
  # Bash ignores INT for background jobs. Model an interruptible caller.
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or die $!' "$SCRIPT" true & pid=$!
  wait_queued 1
  kill -INT "$pid"
  rc=0; wait "$pid" || rc=$?
  [ "$rc" -eq 130 ]
  "$SCRIPT" true & pid=$!
  wait_queued 1
  kill -HUP "$pid"
  rc=0; wait "$pid" || rc=$?
  [ "$rc" -eq 129 ]
  wait
}

@test "heavy-run: interrupted file-output waiters retire before release" {
  local i pid rc live owned ticket
  local -a matches
  start_fifo_holder
  INCOMPLETE_HOLDER=$!
  wait_held
  for ((i=1; i<=20; i++)); do
    kill -0 "$INCOMPLETE_HOLDER"
    perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or die $!' \
      "$SCRIPT" touch "$BATS_TEST_TMPDIR/cancelled-$i" >"$BATS_TEST_TMPDIR/interrupted-$i.log" 2>&1 &
    pid=$!
    INCOMPLETE_WAITER="$pid"
    wait_queued 1
    matches=("$HEAVY_RUN_DIR/queue/"*-"$pid")
    [ "${#matches[@]}" -eq 1 ] && [ -f "${matches[0]}" ]
    ticket="${matches[0]}"
    owned=no
    for live in $(jobs -p); do [ "$live" != "$pid" ] || owned=yes; done
    [ "$owned" = yes ]
    kill -INT "$pid"
    rc=0; wait "$pid" || rc=$?
    INCOMPLETE_WAITER=""
    [ "$rc" -eq 130 ]
    [ ! -e "$ticket" ] && [ ! -e "$ticket.why" ] && [ ! -e "$ticket.grant" ]
  done
  kill -0 "$INCOMPLETE_HOLDER"
  release_fifo_holder
  wait "$INCOMPLETE_HOLDER"
  INCOMPLETE_HOLDER="" FIFO_RELEASE=""
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/sentinel"
  [ -e "$BATS_TEST_TMPDIR/sentinel" ]
  sleep 1
  for ((i=1; i<=20; i++)); do [ ! -e "$BATS_TEST_TMPDIR/cancelled-$i" ]; done
}

@test "heavy-run: each run appends a waited=<seconds> line to the wait log" {
  "$SCRIPT" true
  "$SCRIPT" true
  run cat "$HEAVY_RUN_DIR/waits.log"
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" =~ waited=[0-9]+ ]]
}

@test "heavy-run: wait kinds never disclose a program, argument or project" {
  export HEAVY_RUN_PROJECT=fixture-project
  local log="$HEAVY_RUN_DIR/waits.log" tool
  for tool in cargo make npm fixture-tool; do
    printf '#!/bin/bash\nexit 0\n' > "$BATS_TEST_TMPDIR/$tool"
    chmod +x "$BATS_TEST_TMPDIR/$tool"
  done
  "$SCRIPT" "$BATS_TEST_TMPDIR/cargo" build fixture-argument
  "$SCRIPT" "$BATS_TEST_TMPDIR/make" lint fixture-argument
  "$SCRIPT" "$BATS_TEST_TMPDIR/npm" run test fixture-argument
  "$SCRIPT" --exclusive "$BATS_TEST_TMPDIR/fixture-tool" fixture-argument
  "$SCRIPT" "$BATS_TEST_TMPDIR/fixture-tool" fixture-argument
  [ "$(sed -n 's/.* kind=\([a-z]*\).*/\1/p' "$log")" = $'build\nlint\ntests\ntiming\nunknown' ]
  ! grep -Eq 'cargo|make|npm|fixture-|/' "$log"
}

@test "heavy-run: HEAVY_RUN_WAIT_LOG moves the wait log" {
  HEAVY_RUN_WAIT_LOG="$BATS_TEST_TMPDIR/w.log" "$SCRIPT" true
  grep -q 'waited=' "$BATS_TEST_TMPDIR/w.log"
  [ ! -e "$HEAVY_RUN_DIR/waits.log" ]
}

@test "heavy-run: a ticket of a reused or foreign pid does not block the queue" {
  mkdir -p "$HEAVY_RUN_DIR/queue"
  echo "pid=1 cwd=/x cmd=ghost" >"$HEAVY_RUN_DIR/queue/0000000000-1"
  run timeout 10 "$SCRIPT" echo ran
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  [ ! -e "$HEAVY_RUN_DIR/queue/0000000000-1" ]
}

@test "heavy-run: a SIGKILLed waiter does not block the queue" {
  start_fifo_holder
  holder=$!
  wait_held
  "$SCRIPT" echo victim &
  victim=$!
  wait_queued 1
  sleep "${BATS_HEAVY_RUN_WAITER_DELAY:-0}"
  kill -KILL "$victim"
  rc=0; wait "$victim" 2>/dev/null || rc=$?
  [ "$rc" -eq 137 ]
  release_fifo_holder
  wait "$holder"
  run timeout 15 "$SCRIPT" echo after
  [ "$status" -eq 0 ]
  [ "$output" = "after" ]
  [ -z "$(ls "$HEAVY_RUN_DIR/queue")" ]
  wait
}

@test "heavy-run: a live queue behind a free lock does not make a stale HEAVY_RUN_HELD skip the lock" {
  fake_live_ticket 9999999999
  HEAVY_RUN_HELD="$HEAVY_RUN_DIR/lock" run "$SCRIPT" sh -c "'$SCRIPT' --status"
  kill "$FAKE_PID"
  [[ "${lines[0]}" == busy:* ]]
}

@test "heavy-run: a locked slot with an empty owner leaves the other slot free" {
  export HEAVY_RUN_SLOTS=2
  local owner="$HEAVY_RUN_DIR/slots/s1.owner" i snapshot
  start_fifo_holder
  INCOMPLETE_HOLDER=$!
  # Hold the lock through both windows so even a fast scheduler sees them.
  for i in {1..50}; do
    grep -q '^project=' "$owner" 2>/dev/null && break
    sleep 0.1
  done
  grep -q '^project=' "$owner"
  rm "$owner"
  for i in {1..50}; do
    if [ "$i" -eq 26 ]; then : > "$owner"; fi
    timeout 5 "$SCRIPT" sh -c 'test "$HEAVY_RUN_SLOT" = 2' &
    INCOMPLETE_WAITER=$!
    while kill -0 "$INCOMPLETE_WAITER" 2>/dev/null; do
      snapshot=$("$SCRIPT" --status)
      [[ "$snapshot" != *"queue project metadata unavailable"* ]]
      sleep 0.1
    done
    wait "$INCOMPLETE_WAITER"
    INCOMPLETE_WAITER=""
  done

  # A nonempty record without an identity must still hold admission.
  printf 'incomplete\n' > "$owner"
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/started" &
  INCOMPLETE_WAITER=$!
  wait_queued 1 "queue project metadata unavailable"
  [ ! -e "$BATS_TEST_TMPDIR/started" ]
  release_fifo_holder
  wait "$INCOMPLETE_HOLDER"
  wait "$INCOMPLETE_WAITER"
  [ -e "$BATS_TEST_TMPDIR/started" ]
}

@test "heavy-run: an incomplete live identity holds new admissions" {
  start_fifo_holder
  holder=$!
  INCOMPLETE_HOLDER="$holder"
  wait_held
  marker="$BATS_TEST_TMPDIR/ran"
  "$SCRIPT" touch "$marker" &
  waiter=$!
  INCOMPLETE_WAITER="$waiter"
  wait_queued 1
  local ticket="" candidate number later why i
  for candidate in "$HEAVY_RUN_DIR/queue/"*-"$waiter"; do
    [ -f "$candidate" ] || continue
    ticket="$candidate"
    break
  done
  [ -n "$ticket" ]
  number="${ticket##*/}"
  number="${number%%-*}"
  printf -v later '%010d' "$((10#$number + 1))"
  fake_live_ticket "$later" incomplete
  release_fifo_holder
  wait "$holder"
  why="$ticket.why"
  for i in $(seq 50); do grep -q '^queue project metadata unavailable$' "$why" 2>/dev/null && break; sleep 0.1; done
  [ -f "$why" ]
  grep -q '^queue project metadata unavailable$' "$why"
  [ ! -e "$marker" ]
  kill "$FAKE_PID"
  wait "$FAKE_PID" 2>/dev/null || true
  FAKE_PID=""
  wait "$waiter"
  [ -e "$marker" ]
}

@test "heavy-run: --status skips a ticket nobody holds" {
  mkdir -p "$HEAVY_RUN_DIR/queue"
  echo "pid=1 cwd=/x cmd=ghost" >"$HEAVY_RUN_DIR/queue/0000000000-1"
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: an inaccessible scheduler lock reports permissions and retires the ticket" {
  local lock="$HEAVY_RUN_DIR/sched.lock"
  mkdir -p "$HEAVY_RUN_DIR"
  : > "$lock"
  chmod 400 "$lock"
  # Root can still write a read-only file. A directory also rejects O_RDWR.
  if [ -w "$lock" ]; then rm "$lock"; mkdir "$lock"; fi
  run timeout 10 "$SCRIPT" echo ran
  [ "$status" -ne 0 ]
  [ "$status" -ne 124 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == *"$lock"*permissions* ]]
  ! compgen -G "$HEAVY_RUN_DIR/queue/*-[1-9]*" || false
}

@test "heavy-run: a one-second scheduler lock open failure recovers silently" {
  local lock="$HEAVY_RUN_DIR/sched.lock"
  mkdir -p "$lock"
  timeout 10 "$SCRIPT" echo ran > "$BATS_TEST_TMPDIR/result" 2>&1 &
  local waiter=$!
  rt_probe_wait_path "$HEAVY_RUN_DIR/seq"
  sleep 1
  rmdir "$lock"
  wait "$waiter"
  [ "$(cat "$BATS_TEST_TMPDIR/result")" = ran ]
}

@test "heavy-run: a held scheduler lock waits silently until admission" {
  start_fifo_holder
  wait_held
  timeout 10 "$SCRIPT" echo ran > "$BATS_TEST_TMPDIR/result" 2>&1 &
  local waiter=$!
  wait_queued 1
  release_fifo_holder
  wait "$waiter"
  [ "$(cat "$BATS_TEST_TMPDIR/result")" = ran ]
}

@test "heavy-run: an unusable queue folder warns once and falls back to the plain lock" {
  mkdir -p "$HEAVY_RUN_DIR"
  : >"$HEAVY_RUN_DIR/queue"
  run --separate-stderr "$SCRIPT" echo ran
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
  [[ "$stderr" == *"heavy-run: queue unavailable"* ]]
}

@test "heavy-run: a wait log folder that cannot be made does not stop the command" {
  : >"$BATS_TEST_TMPDIR/afile"
  HEAVY_RUN_WAIT_LOG="$BATS_TEST_TMPDIR/afile/sub/waits.log" run "$SCRIPT" echo ran
  [ "$status" -eq 0 ]
  [ "$output" = "ran" ]
}

@test "heavy-run: an emptied seq file cannot jump the queue" {
  fake_live_ticket 0000000005
  : >"$HEAVY_RUN_DIR/seq"
  marker="$BATS_TEST_TMPDIR/ran"
  "$SCRIPT" sh -c "echo x >'$marker'" &
  waiter=$!
  sleep 1.5
  [ ! -e "$marker" ]
  kill "$FAKE_PID"
  wait "$waiter"
  [ -e "$marker" ]
}

@test "heavy-run: the sweep removes a stale temp ticket nobody holds" {
  mkdir -p "$HEAVY_RUN_DIR/queue"
  echo "pid=1" >"$HEAVY_RUN_DIR/queue/.new-424242"
  touch -t 202001010000 "$HEAVY_RUN_DIR/queue/.new-424242"
  "$SCRIPT" true
  [ -z "$(ls -A "$HEAVY_RUN_DIR/queue")" ]
}

# --- Slots: several runs at once, exclusive runs, and machine checks ---

RELEASE_ALL=""

# Start a run that holds its slot until $BATS_TEST_TMPDIR/release exists.
# Extra arguments go before the command (for example --exclusive).
start_holder() {
  RELEASE_ALL="$BATS_TEST_TMPDIR/release"
  "$SCRIPT" "$@" perl -e '$SIG{ALRM} = "DEFAULT"; alarm 60; until (-e $ARGV[0]) { select undef, undef, undef, 0.05 }' "$RELEASE_ALL" &
}

release_all() {
  : > "$RELEASE_ALL"
  wait
}

# Stubs for the idle-model unload (#1449): /api/ps lists one idle model and two
# pinned ones. `ollama stop` clears the pressure. No test reaches a real server.
expires_in() {
  perl -MPOSIX -e 'print strftime("%Y-%m-%dT%H:%M:%S.5Z", gmtime(time + $ARGV[0]))' "$1"
}

fake_ollama() {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  printf '{"models":[{"name":"llama3.1:8b","expires_at":"%s"},{"name":"forever:1b","expires_at":"2318-01-01T00:00:00Z"},{"name":"long:1b","expires_at":"%s"}]}\n' \
    "$(expires_in 3000)" "$(expires_in 35996400)" > "$BATS_TEST_TMPDIR/ps.json"
  printf '#!/bin/sh\necho "$*" >> "%s/curl.log"\ncat "%s/ps.json"\n' \
    "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" > "$bin/curl"
  printf '#!/bin/sh\necho "$*" >> "%s/ollama.log"\nrm -f "%s/pressure"\n' \
    "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" > "$bin/ollama"
  chmod +x "$bin/curl" "$bin/ollama"
  export PATH="$bin:$PATH" HEAVY_RUN_SLOTS=2 HEAVY_RUN_MEMORY_GUARD=0 HEAVY_RUN_MODEL_IDLE_SECONDS=2
  export HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  unset HEAVY_RUN_FREE_MODEL
}

# A second run stays queued for $1 seconds under pressure.
stays_queued() {
  : >"$BATS_TEST_TMPDIR/pressure"
  start_holder
  wait_held 1
  run timeout "$1" "$SCRIPT" true
  [ "$status" -eq 124 ]
}

@test "heavy-run: free model: memory pressure unloads the idle model and the next run starts" {
  fake_ollama
  start_holder
  wait_held 1
  : >"$BATS_TEST_TMPDIR/pressure"
  run timeout 30 "$SCRIPT" echo second
  [ "$status" -eq 0 ]
  [[ "$output" == *second* ]]
  [ "$(cat "$BATS_TEST_TMPDIR/ollama.log")" = "stop llama3.1:8b" ]
  grep -q 'unload model=llama3.1:8b' "$HEAVY_RUN_DIR/waits.log"
  grep -q 'http://127.0.0.1:11434/api/ps' "$BATS_TEST_TMPDIR/curl.log"
  release_all
}

@test "heavy-run: free model: one unload in 5 minutes when pressure clears and returns" {
  fake_ollama
  start_holder
  wait_held 1
  : >"$BATS_TEST_TMPDIR/pressure"
  run timeout 30 "$SCRIPT" true
  [ "$status" -eq 0 ]
  sleep 1.5  # the scheduler keeps a pressure reading for 1 s
  : >"$BATS_TEST_TMPDIR/pressure"
  # Not `true` again: a command with a short history may start under "warn".
  run timeout 14 "$SCRIPT" echo third
  [ "$status" -eq 124 ]
  [ "$(grep -c '^stop ' "$BATS_TEST_TMPDIR/ollama.log")" -eq 1 ]
  release_all
}

@test "heavy-run: free model: a model in use stays loaded" {
  fake_ollama
  # Each request moves expires_at, so each reading differs.
  cat > "$BATS_TEST_TMPDIR/bin/curl" <<SH
#!/bin/sh
echo . >> "$BATS_TEST_TMPDIR/curl.log"
n=\$(wc -l < "$BATS_TEST_TMPDIR/curl.log" | tr -d ' ')
echo '{"models":[{"name":"busy:1b","expires_at":"$(expires_in 3000 | cut -c1-19).'\$n'Z"}]}'
SH
  stays_queued 14
  [ "$(wc -l < "$BATS_TEST_TMPDIR/curl.log")" -ge 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
  release_all
}

@test "heavy-run: free model: an OLLAMA_HOST on another machine is left alone" {
  fake_ollama
  export OLLAMA_HOST=http://gpu.example.com:11434
  stays_queued 8
  [ ! -e "$BATS_TEST_TMPDIR/curl.log" ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
  release_all
}

@test "heavy-run: free model: a server that never answers is asked once in 5 minutes" {
  fake_ollama
  printf '#!/bin/sh\necho . >> "%s/curl.log"\nexec sleep 30\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/curl"
  stays_queued 16
  [ "$(wc -l < "$BATS_TEST_TMPDIR/curl.log")" -eq 1 ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
  release_all
}

@test "heavy-run: free model: an unreadable answer unloads nothing" {
  fake_ollama
  echo '<html>not json' > "$BATS_TEST_TMPDIR/ps.json"
  stays_queued 8
  [ "$(wc -l < "$BATS_TEST_TMPDIR/curl.log")" -eq 1 ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
  release_all
}

@test "heavy-run: free model: without an installed ollama nothing is asked" {
  fake_ollama
  rm "$BATS_TEST_TMPDIR/bin/ollama"
  # macOS gets timeout from Homebrew, which the short PATH below leaves out.
  ln -s "$(command -v timeout)" "$BATS_TEST_TMPDIR/bin/timeout"
  export PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin"
  stays_queued 8
  [ ! -e "$BATS_TEST_TMPDIR/curl.log" ]
  release_all
}

@test "heavy-run: free model: HEAVY_RUN_FREE_MODEL=0 leaves the model loaded" {
  fake_ollama
  export HEAVY_RUN_FREE_MODEL=0
  stays_queued 8
  [ ! -e "$BATS_TEST_TMPDIR/curl.log" ]
  [ ! -e "$BATS_TEST_TMPDIR/ollama.log" ]
  release_all
  HEAVY_RUN_FREE_MODEL=yes run "$SCRIPT" true
  [ "$status" -eq 2 ]
}

@test "heavy-run: bare status reads an idle queue without creating state" {
  run env HEAVY_RUN_NICE=invalid "$SCRIPT" status
  [ "$status" -eq 0 ]
  [ "$output" = "free: 0/1 slots busy" ]
  [ ! -e "$HEAVY_RUN_DIR" ]
}

@test "heavy-run: bare status reads a busy queue without a ticket" {
  start_holder
  if ! wait_held 1; then
    release_all
    return 1
  fi
  local before after
  before=$(find "$HEAVY_RUN_DIR/queue" -type f -print | sort)
  run env HEAVY_RUN_NICE=invalid "$SCRIPT" status
  after=$(find "$HEAVY_RUN_DIR/queue" -type f -print | sort)
  release_all
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "busy: 1/1 slots" ]
  [ "$before" = "$after" ]
}

@test "heavy-run: bare status alias still allows a status program with an argument" {
  local mock_bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$mock_bin"
  printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$1"' > "$mock_bin/status"
  chmod 700 "$mock_bin/status"
  run env PATH="$mock_bin:$PATH" "$SCRIPT" status fixture-argument
  [ "$status" -eq 0 ]
  [ "$output" = fixture-argument ]
}

@test "heavy-run: slots: three runs share three slots at once, a fourth waits for a free slot" {
  export HEAVY_RUN_SLOTS=3
  start_holder; start_holder; start_holder
  wait_held 3
  marker="$BATS_TEST_TMPDIR/fourth"
  "$SCRIPT" touch "$marker" &
  wait_queued 1
  run "$SCRIPT" --status
  [ "${lines[0]}" = "busy: 3/3 slots" ]
  [[ "${lines[4]}" == "queue 1: "*"(waiting: no free slot (3/3 busy))" ]]
  [ ! -e "$marker" ]
  release_all
  [ -e "$marker" ]
}

@test "heavy-run: slots: each run sees its own HEAVY_RUN_SLOT" {
  export HEAVY_RUN_SLOTS=2
  start_holder
  wait_held 1
  run "$SCRIPT" sh -c 'echo "$HEAVY_RUN_SLOT"'
  release_all
  [ "$output" = 2 ]
}

queue_exclusive_gap() {
  export HEAVY_RUN_SLOTS=20 HEAVY_RUN_PROJECT_SLOTS=20 HEAVY_RUN_SHORT_SECONDS="$1"
  if [ "${4:-}" = overnight ]; then HEAVY_RUN_SLOTS=2; fi
  export CLOCK_FILE="$BATS_TEST_TMPDIR/clock" EVENTS="$BATS_TEST_TMPDIR/events"
  export KEEP_ENDING="$BATS_TEST_TMPDIR/keep-ending"
  local history="$HEAVY_RUN_DIR/durations.tsv"
  # Stay ahead of real file mtimes so a zero ramp never sees a negative age.
  QUEUE_EPOCH=$(( $(date +%s) + 120 ))
  advance() {
    echo "$((QUEUE_EPOCH + ${2:-$1})) $1" > "$CLOCK_FILE.new"
    mv "$CLOCK_FILE.new" "$CLOCK_FILE"
  }
  advance 0
  # The second argument lets wall time move back while elapsed time advances.
  cat > "$BATS_TEST_TMPDIR/QueueClock.pm" <<'PERL'
use Time::HiRes ();
sub reading { open my $f, "<", $ENV{CLOCK_FILE} or die $!; return (split / /, <$f>)[$_[0]] + 0 }
*CORE::GLOBAL::time = sub () { reading(0) };
*Time::HiRes::time = sub () { reading(0) };
*Time::HiRes::clock_gettime = sub { reading(1) };
# While KEEP_ENDING exists, a run whose command ended keeps its owner record.
*CORE::GLOBAL::truncate = sub ($$) {
  select(undef, undef, undef, 0.05) while !ref $_[0] && $_[0] =~ m{/slots/s\d+\.owner$} && -e $ENV{KEEP_ENDING};
  CORE::truncate($_[0], $_[1]);
};
1;
PERL
  export PERL5OPT="-I$BATS_TEST_TMPDIR -MQueueClock"
  local short='echo short >> "$EVENTS"' long='echo long >> "$EVENTS"'
  : > "$BATS_TEST_TMPDIR/release-holder"
  start_fifo_holder
  wait "$!"
  rm "$FIFO_RELEASE"
  "$SCRIPT" sh -c "$short"
  "$SCRIPT" sh -c "$long"
  awk -v holder="${2:-700}" -v later="${3:-800}" 'BEGIN {FS=OFS="\t"} {$2 = NR == 1 ? holder : NR == 2 ? 3 : later; print}' "$history" > "$history.new"
  mv "$history.new" "$history"
  : > "$EVENTS"
  : > "$HEAVY_RUN_DIR/waits.log"
  start_fifo_holder
  wait_held
  if [ "${4:-}" = overnight ]; then
    # Wait for the start record before advancing 40 awake seconds and 8h asleep.
    owner_started() { [[ "$output" == *"key="* ]]; }
    ask_until owner_started cat "$HEAVY_RUN_DIR/slots/s1.owner"
    advance 40 28840
  fi
  "$SCRIPT" --exclusive sh -c 'echo exclusive >> "$EVENTS"' &
  wait_queued 1
  "$SCRIPT" sh -c "$long" &
}

# For a failed wait: what waits, and what started when.
dump_queue() {
  "$SCRIPT" --status | redact >&2
  cat "$HEAVY_RUN_DIR/waits.log" "$HOME/.local/state/dotfiles/heavy-run-waits.log" >&2
  return 1
}

queue_short_batch() {
  local i
  "$SCRIPT" sh -c 'echo unknown >> "$EVENTS"' &
  wait_queued 3
  for i in $(seq 15); do "$SCRIPT" sh -c 'echo short >> "$EVENTS"' & done
}

@test "heavy-run: overnight sleep leaves an exclusive waiter next in line (#1712)" {
  queue_exclusive_gap 60 60 1200 overnight
  wait_queued 2 "exclusive: waiting for 1 running run(s) to end (ends soon)"
  release_fifo_holder
  wait
  [ "$(cat "$EVENTS")" = $'exclusive\nlong' ]
}

@test "heavy-run: a holder that ends after the exclusive deadline holds nobody" {
  queue_exclusive_gap 60 3600 1800
  long_ran() { [ "$output" = long ]; }
  ask_until long_ran cat "$EVENTS"
  advance 4
  release_fifo_holder
  wait
  [ "$(cat "$EVENTS")" = $'long\nexclusive' ]
  grep -q ' waited=4 .* slot=exclusive ' "$HEAVY_RUN_DIR/waits.log"
}

@test "heavy-run: exclusive: a holder that ends within 60s but after the deadline holds nobody" {
  export HEAVY_RUN_EXCLUSIVE_WAIT=30
  queue_exclusive_gap 60 50 3
  long_ran() { [ "$output" = long ]; }
  ask_until long_ran cat "$EVENTS"
  release_fifo_holder
  wait
}

# The holder is far over its history, so it has no known end. New runs keep
# arriving: they pass until the last 120s of the wait, and again after it.
@test "heavy-run: exclusive: an unknown end holds the queue only in the last 120s" {
  queue_exclusive_gap 60 10 3
  local t n=1
  seen() { [ "${#lines[@]}" -eq "$n" ]; }
  for t in 100 300 500 700; do
    advance "$t"
    n=$((n + 1))
    "$SCRIPT" sh -c 'echo short >> "$EVENTS"' &
    ask_until seen cat "$EVENTS"
  done
  advance 790
  "$SCRIPT" sh -c 'echo late >> "$EVENTS"' &
  wait_queued 2 "behind queue 1"
  "$SCRIPT" --status | grep -Fq "(last 120s of its wait)"
  advance 850
  "$SCRIPT" sh -c 'echo late >> "$EVENTS"' &
  wait_queued 3
  ! grep -q late "$EVENTS" || false
  advance 900
  two_late() { [ "$(grep -c '^late$' "$EVENTS")" -eq 2 ]; }
  ask_until two_late cat "$EVENTS"
  release_fifo_holder
  wait
  ! grep -q exclusive "$EVENTS" || false
  run "$SCRIPT" --help
  [[ "$output" == *"last 120s"* ]]
}

@test "heavy-run: strict arrival order costs 700s per short command" {
  queue_exclusive_gap 0
  queue_short_batch
  wait_queued 18
  [ ! -s "$EVENTS" ]
  advance 700
  release_fifo_holder
  wait
  [ "$(head -1 "$EVENTS")" = exclusive ]
  [ "$(grep -c '^short$' "$EVENTS")" -eq 15 ]
  [ "$(grep -c ' waited=700 ' "$HEAVY_RUN_DIR/waits.log")" -eq 18 ]
}

@test "heavy-run: short runs pass an exclusive waiter until 60s before its start" {
  queue_exclusive_gap 60
  queue_short_batch
  all_short() { [ "${#lines[@]}" -eq 15 ] && [ "$(grep -c '^short$' "$EVENTS")" -eq 15 ]; }
  ask_until all_short cat "$EVENTS"
  wait_queued 3 "exclusive: no duration history"
  grep -q 'exclusive: .*does not fit' <<< "$("$SCRIPT" --status)" || dump_queue
  [ "$(grep -c ' waited=0 ' "$HEAVY_RUN_DIR/waits.log")" -eq 16 ]
  # A run is still ending after its echo. Move the clock only after its slot is
  # free: 600s over its history, its end reads as unknown and holds nothing.
  holder_alone() { [ "$(grep -c '^slot ' <<< "$output")" -eq 1 ]; }
  ask_until holder_alone "$SCRIPT" --status
  # Past the old 600s window: the holder ends in 100s, so a short run passes.
  advance 600
  "$SCRIPT" sh -c 'echo short >> "$EVENTS"' &
  sixteen() { [ "$(grep -c '^short$' "$EVENTS")" -eq 16 ]; }
  ask_until sixteen cat "$EVENTS"
  advance 650
  wait_queued 3 "exclusive: waiting for 1 running run(s) to end (ends soon)" || dump_queue
  "$SCRIPT" sh -c 'echo short >> "$EVENTS"' &
  wait_queued 4 "behind queue 1"
  [ "$(grep -c '^short$' "$EVENTS")" -eq 16 ]
  advance 700
  release_fifo_holder
  wait
  [ "$(sed -n '17p' "$EVENTS")" = exclusive ]
  grep -q ' waited=700 .* slot=exclusive ' "$HEAVY_RUN_DIR/waits.log"
}

# Why the test above waits for the free slots: this is what CI showed (#1706).
@test "heavy-run: exclusive: a batch run still ending 600s later holds nobody" {
  queue_exclusive_gap 60
  : > "$KEEP_ENDING"
  queue_short_batch
  all_short() { [ "$(grep -c '^short$' "$EVENTS")" -eq 15 ]; }
  ask_until all_short cat "$EVENTS"
  wait_queued 3 "exclusive: no duration history"
  [ "$("$SCRIPT" --status | grep -c '^slot ')" -eq 16 ]
  advance 600
  # 597s over their 3s history: no known end, so the two long runs pass.
  both_passed() { grep -qx long "$EVENTS" && grep -qx unknown "$EVENTS"; }
  ask_until both_passed cat "$EVENTS"
  rm "$KEEP_ENDING"
  advance 700
  release_fifo_holder
  wait
}

@test "heavy-run: status explains when an older waiter disables backfilling" {
  start_fifo_holder
  wait_held
  "$SCRIPT" --exclusive true &
  wait_queued 1
  "$BATS_TEST_DIRNAME/fixtures/heavy-run-429" true &
  wait_queued 2 "exclusive: waiting for 1 running run(s) to end (older waiter in queue)"
  release_fifo_holder
  wait
}

@test "heavy-run: slots: --exclusive waits for running runs, then blocks later runs" {
  export HEAVY_RUN_SLOTS=4
  log="$BATS_TEST_TMPDIR/order"
  # A holder with a known, short time: the queue is held for it.
  : > "$BATS_TEST_TMPDIR/release"
  start_holder
  wait "$!"
  rm "$RELEASE_ALL"
  start_holder
  wait_held 1
  "$SCRIPT" --exclusive sh -c "echo excl-start >>'$log'; sleep 1; echo excl-end >>'$log'" &
  wait_queued 1 "exclusive: waiting for 1 running run(s) to end (ends soon)"
  "$SCRIPT" sh -c "echo after >>'$log'" &
  wait_queued 2
  run "$SCRIPT" --status
  [[ "${lines[2]}" == "queue 1: "*"[exclusive] (waiting: exclusive: waiting for 1 running run(s) to end (ends soon))" ]]
  [[ "${lines[3]}" == "queue 2: "*"(waiting: behind queue 1)" ]]
  [ ! -e "$log" ]
  : > "$RELEASE_ALL"
  for i in $(seq 50); do grep -q excl-start "$log" 2>/dev/null && break; sleep 0.1; done
  run "$SCRIPT" --status
  [[ "${lines[0]}" == "exclusive: "*"echo excl-start"* ]]
  wait
  run cat "$log"
  [ "${lines[0]}" = "excl-start" ]
  [ "${lines[1]}" = "excl-end" ]
  [ "${lines[2]}" = "after" ]
}

@test "heavy-run: slots: a normal run waits while an exclusive run is active" {
  export HEAVY_RUN_SLOTS=4
  start_holder --exclusive
  for i in $(seq 50); do "$SCRIPT" --status | grep -q '^exclusive: ' && break; sleep 0.1; done
  "$SCRIPT" true &
  wait_queued 1
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "queue 1: "*"(waiting: an exclusive run is active)" ]]
  release_all
  run "$SCRIPT" --status
  [ "$output" = "free: 0/4 slots busy" ]
}

@test "heavy-run: exclusive deadline does not cancel a successful lock" {
  # Advance the clock during the final scheduler pass, when the grant appears.
  cat > "$BATS_TEST_TMPDIR/GrantClock.pm" <<'PERL'
package GrantClock;
use Time::HiRes ();
no warnings 'redefine';
*Time::HiRes::clock_gettime = sub {
  my @grants = glob "$ENV{HEAVY_RUN_DIR}/queue/*.grant";
  return @grants ? 2 : 0;
};
1;
PERL
  run timeout 10 env PERL5LIB="$BATS_TEST_TMPDIR" PERL5OPT=-MGrantClock \
    HEAVY_RUN_EXCLUSIVE_WAIT=2 "$SCRIPT" --exclusive sh -c 'echo "$HEAVY_RUN_SLOT"'
  [ "$status" -eq 0 ]
  [ "$output" = exclusive ]
}

@test "heavy-run: exclusive deadline retires only the waiting run" {
  export HEAVY_RUN_SLOTS=2 HEAVY_RUN_FREE_PROBE='echo 99'
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_exclusive_wait_seconds: 12\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  start_holder
  wait_held 1
  run "$SCRIPT" --status
  [[ "${lines[1]}" =~ ^slot.*\(running:\ [0-9]+s\)$ ]]

  local waiter next retry=0 next_status=0
  marker="$BATS_TEST_TMPDIR/exclusive-started"
  timeout 15 env HEAVY_RUN_EXCLUSIVE_WAIT=5 "$SCRIPT" --exclusive touch "$marker" > "$BATS_TEST_TMPDIR/expired" 2>&1 &
  waiter=$!
  wait_queued 1
  timeout 15 "$SCRIPT" touch "$BATS_TEST_TMPDIR/next-started" &
  next=$!
  wait "$waiter" || retry=$?
  wait "$next" || next_status=$?
  run "$SCRIPT" --status
  release_all

  [ "$retry" -eq 75 ]
  [ "$next_status" -eq 0 ]
  grep -q 'exclusive wait reached 5s' "$BATS_TEST_TMPDIR/expired"
  [ ! -e "$marker" ]
  [ -e "$BATS_TEST_TMPDIR/next-started" ]
  [ "${lines[0]}" = "busy: 1/2 slots" ]
  [[ "$output" != *'queue '* ]]
}

@test "heavy-run: exclusive deadline applies while the ticket sequence is locked" {
  mkdir -p "$HEAVY_RUN_DIR"
  local holder
  perl -MFcntl=:flock -e '
    $SIG{ALRM} = "DEFAULT";
    alarm 15;
    open(my $seq, ">", $ARGV[0]) or die $!;
    flock($seq, LOCK_EX) or die $!;
    open(my $ready, ">", $ARGV[1]) or die $!;
    close $ready;
    until (-e $ARGV[2]) { select undef, undef, undef, 0.05 }
  ' "$HEAVY_RUN_DIR/seq" "$BATS_TEST_TMPDIR/ready" "$BATS_TEST_TMPDIR/release-seq" &
  holder=$!
  for i in $(seq 50); do [ -e "$BATS_TEST_TMPDIR/ready" ] && break; sleep 0.1; done
  [ -e "$BATS_TEST_TMPDIR/ready" ]

  run timeout 8 env HEAVY_RUN_EXCLUSIVE_WAIT=2 "$SCRIPT" --exclusive touch "$BATS_TEST_TMPDIR/exclusive-started"
  : > "$BATS_TEST_TMPDIR/release-seq"
  wait "$holder"
  [ "$status" -eq 75 ]
  [[ "$output" == *'exclusive wait reached 2s'* ]]
  [ ! -e "$BATS_TEST_TMPDIR/exclusive-started" ]
}

wait_for_orphan_cleanup() {
  timeout 3 bash -c '
    while ps -o stat= -p "$1" | grep -q "^[[:space:]]*[^Z[:space:]]"; do
      sleep 0.05
    done
  ' _ "$1"
}

# No other scheduler or status call should be needed to recover a slot.
@test "heavy-run: a SIGKILLed controller leaves no paused command or descendant" {
  rt_probe_setup
  local trial controller root leaf pids="$BATS_RT_PROBE_ROOT/pids"
  for trial in {1..10}; do
    rt_probe_mode clear
    rm -f "$pids"
    "$SCRIPT" perl -MPOSIX -e '
      my $child = fork() // die $!;
      if (!$child) {
        POSIX::setpgid(0, 0) or die $!;
        open(my $f, ">", "$ARGV[0].tmp") or die $!;
        print $f getppid(), " $$\n";
        close $f;
        rename("$ARGV[0].tmp", $ARGV[0]) or die $!;
        sleep 60;
        exit;
      }
      wait;
    ' "$pids" &
    controller=$!
    BATS_RT_PROBE_CHILDREN=$controller
    rt_probe_wait_path "$pids"
    read -r root leaf < "$pids"
    orphan_pids="$root $leaf"
    rt_probe_mode present
    timeout 8 bash -c '
      until [[ $(ps -o stat= -p "$1") == *T* && $(ps -o stat= -p "$2") == *T* ]]; do
        sleep 0.05
      done
    ' _ "$root" "$leaf"
    kill -KILL "$controller"
    wait "$controller" 2>/dev/null || true
    wait_for_orphan_cleanup "$root,$leaf"
    orphan_pids=""
  done
}

pause_shell_with_child() {
  rt_probe_setup
  export HEAVY_RUN_SLOTS=1
  local dir="$BATS_RT_PROBE_ROOT"
  if [ "${1:-}" = change-start ]; then
    export TZ=EST5
    cat > "$dir/bin/ps" <<'PROBE'
#!/bin/sh
case "$*" in
  *lstart=*)
    echo "$TZ" >> "$BATS_RT_PROBE_ROOT/zones"
    if [ -e "$BATS_RT_PROBE_ROOT/release-workload" ]; then
      /bin/ps "$@" | sed 's/$/ changed/'
      exit
    fi ;;
esac
exec /bin/ps "$@"
PROBE
    chmod 700 "$dir/bin/ps"
  fi
  local child='
    $SIG{ALRM} = "DEFAULT"; alarm 30;
    until (-e "release-workload") { select undef, undef, undef, 0.05 }
    print "continued\n";
  '
  "$SCRIPT" sh -c '
    cd "$BATS_RT_PROBE_ROOT" || exit 1
    perl -e "$1" > child-output &
    echo "$$ $!" > pids.tmp
    mv pids.tmp pids
    wait
    exit 17
  ' _ "$child" > "$dir/log" 2>&1 &
  BATS_RT_PROBE_CHILDREN=$!
  rt_probe_wait_path "$dir/pids"
  read -r shell_pid orphan_pids < "$dir/pids"
  rt_probe_mode present
  timeout 8 bash -c '
    until [[ $(ps -o stat= -p "$1") == *T* && $(ps -o stat= -p "$2") == *T* ]]; do
      sleep 0.05
    done
  ' _ "$shell_pid" "$orphan_pids"
  : > "$dir/release-workload"
}

@test "heavy-run: killing only the paused shell resumes its child and frees the slot" {
  pause_shell_with_child
  kill -KILL "$shell_pid"
  local code=0
  wait "$BATS_RT_PROBE_CHILDREN" || code=$?
  [ "$code" -eq 137 ]
  timeout 8 bash -c 'until grep -qx continued "$1"; do sleep 0.05; done' _ "$BATS_RT_PROBE_ROOT/child-output"
  orphan_pids=""
  rt_probe_mode clear
  run timeout 10 "$SCRIPT" echo after
  [ "$status" -eq 0 ]
  [ "$output" = after ]
}

resume_shell_with_child() {
  pause_shell_with_child "$@"
  rt_probe_mode clear
  timeout 8 bash -c 'until grep -qx continued "$1"; do sleep 0.05; done' _ "$BATS_RT_PROBE_ROOT/child-output"
  local code=0
  wait "$BATS_RT_PROBE_CHILDREN" || code=$?
  [ "$code" -eq 17 ]
  orphan_pids=""
  grep -q "heavy-run: resumed" "$BATS_RT_PROBE_ROOT/log"
}

@test "heavy-run: normal resume lets the shell wait for its child and return its status" {
  resume_shell_with_child
}

@test "heavy-run: live descendants resume despite changed start text and both scans use UTC" {
  resume_shell_with_child change-start
  [ "$(cat "$BATS_RT_PROBE_ROOT/zones")" = $'UTC0\nUTC0' ]
}

@test "heavy-run: slots: a SIGKILLed run frees its slot at once" {
  export HEAVY_RUN_SLOTS=1
  local pidfile="$BATS_TEST_TMPDIR/child"
  "$SCRIPT" sh -c 'echo $$ > "$1"; exec sleep 30' _ "$pidfile" &
  victim=$!
  rt_probe_wait_path "$pidfile"
  read -r orphan_pids < "$pidfile"
  kill -KILL "$victim"
  wait "$victim" 2>/dev/null || true
  wait_for_orphan_cleanup "$orphan_pids"
  orphan_pids=""
  run timeout 10 "$SCRIPT" echo after
  [ "$status" -eq 0 ]
  [ "$output" = "after" ]
}

@test "heavy-run: slots: a leftover slot owner line from a dead run reads as free" {
  mkdir -p "$HEAVY_RUN_DIR/slots"
  : >"$HEAVY_RUN_DIR/slots/1"
  echo "10:00:00 pid=1 cwd=/x cmd=ghost" >"$HEAVY_RUN_DIR/slots/1.owner"
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
  run "$SCRIPT" echo ran
  [ "$output" = "ran" ]
}

@test "heavy-run: slots: memory pressure holds extra runs but never the first" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  : >"$BATS_TEST_TMPDIR/pressure"
  start_holder
  wait_held 1
  marker="$BATS_TEST_TMPDIR/second"
  "$SCRIPT" touch "$marker" &
  wait_queued 1
  run "$SCRIPT" --status
  [[ "${lines[2]}" == "queue 1: "*"(waiting: memory pressure warn)" ]]
  [ ! -e "$marker" ]
  rm "$BATS_TEST_TMPDIR/pressure"
  for i in $(seq 50); do [ -e "$marker" ] && break; sleep 0.1; done
  [ -e "$marker" ]
  release_all
}

@test "heavy-run: slots: low free memory holds extra runs but never the first" {
  echo 10 >"$BATS_TEST_TMPDIR/free"
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_FREE_PROBE="cat '$BATS_TEST_TMPDIR/free'"
  start_holder
  wait_held 1
  marker="$BATS_TEST_TMPDIR/second"
  "$SCRIPT" touch "$marker" &
  wait_queued 1
  run "$SCRIPT" --status
  [[ "${lines[2]}" == "queue 1: "*"(waiting: free memory 10% below 25%)" ]]
  [ ! -e "$marker" ]
  echo 60 >"$BATS_TEST_TMPDIR/free"
  for i in $(seq 50); do [ -e "$marker" ] && break; sleep 0.1; done
  [ -e "$marker" ]
  release_all
}

@test "heavy-run: slots: HEAVY_RUN_MIN_FREE_PCT=0 turns the free memory check off" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MIN_FREE_PCT=0 HEAVY_RUN_FREE_PROBE="echo 1"
  start_holder
  wait_held 1
  run "$SCRIPT" echo ran
  [ "$output" = "ran" ]
  release_all
}

@test "heavy-run: low free disk holds the first run until space returns" {
  echo 3 >"$BATS_TEST_TMPDIR/disk"
  # CI=true turns the default floor off; this test checks the default of 15.
  export CI="" HEAVY_RUN_DISK_PROBE="cat '$BATS_TEST_TMPDIR/disk'"
  marker="$BATS_TEST_TMPDIR/first"
  "$SCRIPT" touch "$marker" &
  wait_queued 1
  run "$SCRIPT" --status
  [ "${lines[0]}" = "free: 0/1 slots busy" ]
  [[ "${lines[1]}" == "queue 1: "*"(waiting: free disk 3 GB below 15 GB)" ]]
  [ ! -e "$marker" ]
  echo 40 >"$BATS_TEST_TMPDIR/disk"
  for i in $(seq 50); do [ -e "$marker" ] && break; sleep 0.1; done
  [ -e "$marker" ]
}

@test "heavy-run: HEAVY_RUN_MIN_FREE_DISK_GB sets the floor and 0 turns it off" {
  export CI="" HEAVY_RUN_DISK_PROBE="echo 1"
  HEAVY_RUN_MIN_FREE_DISK_GB=0 run "$SCRIPT" echo ran
  [ "$output" = "ran" ]
  HEAVY_RUN_MIN_FREE_DISK_GB=0.5 run "$SCRIPT" echo ran
  [ "$output" = "ran" ]
}

@test "heavy-run: CI=true turns the default disk floor off" {
  export CI=true HEAVY_RUN_DISK_PROBE="echo 1"
  run "$SCRIPT" echo ran
  [ "$output" = "ran" ]
}

@test "heavy-run: the built-in disk check reads df for the volume of HOME" {
  # The probe must print a GB number like the df reading does.
  grep -q 'df -Pk' "$SCRIPT"
  mkdir -p "$HOME"
  export CI="" HEAVY_RUN_PROBE="" HEAVY_RUN_FREE_PROBE="echo 99" HEAVY_RUN_MIN_FREE_DISK_GB=999999
  "$SCRIPT" true &
  wait_queued 1
  run "$SCRIPT" --status
  [[ "${lines[1]}" =~ \(waiting:\ free\ disk\ [0-9.]+\ GB\ below\ 999999\ GB\)$ ]]
  # A waiter stopped by TERM takes its ticket with it.
  kill -TERM $!
  wait $! || true
}

@test "heavy-run: slots: the ramp spaces out run starts" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_RAMP=30
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1
  run "$SCRIPT" --status
  [[ "${lines[2]}" == *"(waiting: ramp: last run started "*"s ago, next after 30s)" ]]
  release_all
}

@test "heavy-run: slots: HEAVY_RUN_MAX_LOAD holds extra runs above the load" {
  # Floor 1: the cap holds the second run (the default floor 2 lets it start).
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MAX_LOAD=0.0001 HEAVY_RUN_LOAD_FLOOR=1
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1
  run "$SCRIPT" --status
  release_all
  # An idle CI box can show load 0.00; then no wait is a pass too.
  [[ "${lines[2]}" == *"(waiting: load "*" above 0.0001)" ]] || [ "${#lines[@]}" -le 3 ]
}

# dotfiles#1186: on 2026-12-14 agent sessions held the load at 45-62 (cap 40)
# for 30+ min with 1 run going, and the queue never moved.
@test "heavy-run: slots: below the load floor a run starts above the load cap" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MAX_LOAD=40 HEAVY_RUN_LOAD_PROBE="echo 62"
  start_holder
  wait_held 1
  marker="$BATS_TEST_TMPDIR/second"
  "$SCRIPT" touch "$marker" &
  for i in $(seq 50); do [ -e "$marker" ] && break; sleep 0.1; done
  started=no
  [ -e "$marker" ] && started=yes
  release_all
  # Checked before the release: after it, the run starts anyway.
  [ "$started" = yes ]
}

@test "heavy-run: slots: at the load floor the load cap holds the next run" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MAX_LOAD=40 HEAVY_RUN_LOAD_PROBE="echo 62" HEAVY_RUN_LOAD_FLOOR=1
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 62 above 40"
  run "$SCRIPT" --status
  release_all
  [[ "$output" == *"queue 1: "*"(waiting: load 62 above 40)"* ]]
}

@test "heavy-run: slots: --status shows the load from heavy-run runs" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MAX_LOAD=40 HEAVY_RUN_LOAD_PROBE="echo 62"
  start_holder
  wait_held 1
  run "$SCRIPT" --status
  release_all
  [[ "$output" == *"load cap: 40 (setting heavy_run_max_load), load now 62"* ]]
  [[ "$output" =~ load\ from\ heavy-run\ runs:\ about\ [0-9]+\.[0-9]\ cores\ \(1\ running\;\ the\ cap\ holds\ runs\ from\ 2\ running\) ]]
}

@test "heavy-run: slots: rejects a bad HEAVY_RUN_LOAD_FLOOR" {
  for v in x 65 -1 01; do
    HEAVY_RUN_LOAD_FLOOR=$v run "$SCRIPT" true
    [ "$status" -eq 2 ]
    [[ "$output" == *"HEAVY_RUN_LOAD_FLOOR must be 0-64"* ]]
  done
}

@test "heavy-run: slots: the heavy_run_slots setting sets the count; env wins" {
  unset HEAVY_RUN_SLOTS
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_slots: 3\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  run "$SCRIPT" --status
  [ "$output" = "free: 0/3 slots busy" ]
  HEAVY_RUN_SLOTS=2 run "$SCRIPT" --status
  [ "$output" = "free: 0/2 slots busy" ]
}

@test "heavy-run: slots: a raised heavy_run_slots reaches a run already waiting" {
  unset HEAVY_RUN_SLOTS
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_slots: 1\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  start_holder
  wait_held 1
  marker="$BATS_TEST_TMPDIR/second"
  "$SCRIPT" touch "$marker" &
  wait_queued 1
  sleep 0.5
  [ ! -e "$marker" ]
  printf 'data:\n  heavy_run_slots: 2\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  for i in $(seq 50); do [ -e "$marker" ] && break; sleep 0.1; done
  [ -e "$marker" ]
  release_all
}

@test "heavy-run: load reporting preserves the status exit code (#1756)" {
  export HEAVY_RUN_MAX_LOAD=2 HEAVY_RUN_LOAD_PROBE="echo 1"
  mkdir -p "$HEAVY_RUN_DIR"
  run "$SCRIPT" --status
  [ "$status" -eq 0 ]
  [[ "$output" == *"free:"*"load cap: 2"* ]]
  touch "$HEAVY_RUN_DIR/slots"
  run "$SCRIPT" --status
  [[ "$output" == *"Slot usage unknown"*"load cap: 2"* ]]
  [ "$status" -eq 1 ]
}

@test "heavy-run: readable names that cannot be opened hide slot usage (#1756)" {
  mkdir -p "$HEAVY_RUN_DIR/slots"
  local name
  for name in slots/s1 slots/1 lock; do
    # A socket has read permission but cannot be opened as a lock file.
    (cd "$HEAVY_RUN_DIR" && python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$name")
    [ -r "$HEAVY_RUN_DIR/$name" ]
    run "$SCRIPT" --status
    [[ "$output" == *"Slot usage unknown"* && "$output" != *"free:"* ]]
    [ "$status" -eq 1 ]
    rm "$HEAVY_RUN_DIR/$name"
  done
}

@test "heavy-run: status cannot call unreadable slots free (#1756)" {
  start_fifo_holder
  wait_held
  chmod 300 "$HEAVY_RUN_DIR/slots"
  run "$SCRIPT" --status
  chmod 700 "$HEAVY_RUN_DIR/slots"
  release_fifo_holder
  [[ "$output" == *"Slot usage unknown"*"Check access"* ]]
  [[ "$output" != *"free:"* ]]
  [ "$status" -ne 0 ]
}

@test "heavy-run: slots: the default is one slot, whatever the machine size" {
  # 2026-11-01: an automatic 4 slots let several suites and builds run at once, and the owner's Mac froze twice.
  unset HEAVY_RUN_SLOTS
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: slots: a setting with a trailing comment is still read" {
  unset HEAVY_RUN_SLOTS
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_slots: 2  # two at once\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  run "$SCRIPT" --status
  [ "$output" = "free: 0/2 slots busy" ]
}

@test "heavy-run: slots: rejects a bad HEAVY_RUN_SLOTS, HEAVY_RUN_RAMP or HEAVY_RUN_MAX_LOAD" {
  for v in 0 65 x -1; do
    HEAVY_RUN_SLOTS=$v run "$SCRIPT" true
    [ "$status" -eq 2 ]
    [[ "$output" == *HEAVY_RUN_SLOTS* ]]
  done
  HEAVY_RUN_RAMP=x run "$SCRIPT" true
  [ "$status" -eq 2 ]
  HEAVY_RUN_MAX_LOAD=1.2.3 run "$SCRIPT" true
  [ "$status" -eq 2 ]
}

@test "heavy-run: slots: --exclusive with no command prints usage and exits 2" {
  run "$SCRIPT" --exclusive
  [ "$status" -eq 2 ]
  [[ "$output" == Usage:* ]]
}

# A stand-in real-time app with its own process name (pgrep -x matches it).
# Each test gets its own name, so a leftover app never holds another test.
make_fake_app() {
  command -v cc >/dev/null || skip "needs a C compiler"
  # Linux pgrep -x compares at most 15 bytes of the executable name.
  APP="fx-$$-$BATS_TEST_NUMBER"
  printf '#include <unistd.h>\nint main(void){sleep(%s);return 0;}\n' "$1" | cc -x c - -o "$BATS_TEST_TMPDIR/$APP"
  export HEAVY_RUN_PAUSE_APPS="$APP"
  # The stand-in is never the app in front; tests of the front rule opt back in.
  export HEAVY_RUN_PAUSE_FOCUS=0
}

# A stub lsappinfo: the app in front has the pid in $BATS_TEST_TMPDIR/front.
stub_front() {
  mkdir -p "$BATS_TEST_TMPDIR/stub"
  cat > "$BATS_TEST_TMPDIR/stub/lsappinfo" <<EOF
#!/bin/sh
f="$BATS_TEST_TMPDIR/front"
[ -s "\$f" ] || exit 0
case "\$1" in
  front) echo "ASN:0x0-0x1:" ;;
  info) echo "    pid = \$(cat "\$f") !cgsConnection" ;;
esac
EOF
  chmod +x "$BATS_TEST_TMPDIR/stub/lsappinfo"
  export PATH="$BATS_TEST_TMPDIR/stub:$PATH"
  unset HEAVY_RUN_PAUSE_FOCUS
}

periodic_job_hold() {
  DOTFILES_REALTIME_HOLD=1 bash -c 'source "$1"; realtime_app_running' _ "$BATS_TEST_DIRNAME/../lib/realtime-hold.sh"
}

@test "heavy-run: realtime: a listed app open behind another app holds nothing" {
  make_fake_app 30
  stub_front
  echo 1 > "$BATS_TEST_TMPDIR/front"
  "$BATS_TEST_TMPDIR/$APP" &
  local app=$!
  run periodic_job_hold
  [ "$status" -eq 1 ]
  run timeout 10 "$SCRIPT" echo ran
  kill "$app"; wait "$app" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [ "$output" = ran ]
}

wait_for_realtime_status() {
  local reason="$1" i
  for i in $(seq 50); do
    run "$SCRIPT" --status
    [[ "$status" -eq 0 && "$output" == *"waiting: $reason"* ]] && return 0
    sleep 0.1
  done
  return 1
}

spawn_realtime_holder() {
  local name="$1" root="$BATS_RT_PROBE_ROOT"
  "$SCRIPT" perl -e '
    open my $ready, ">", $ARGV[0] or die $!;
    close $ready;
    until (-e $ARGV[1] || -e $ARGV[2]) { select undef, undef, undef, 0.05 }
  ' "$root/$name-ready" "$root/release-workload" "$root/release-$name" 2> "$root/$name.log" &
  REALTIME_HOLDER_PID=$!
  BATS_RT_PROBE_CHILDREN="$BATS_RT_PROBE_CHILDREN $REALTIME_HOLDER_PID"
}

start_realtime_holder() {
  spawn_realtime_holder "$1"
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/$1-ready"
}

wait_for_realtime_log() {
  local name="$1" line="$2" i
  for i in $(seq 100); do
    grep -Fxq "$line" "$BATS_RT_PROBE_ROOT/$name.log" && return 0
    sleep 0.1
  done
  return 1
}

@test "heavy-run: realtime slots: default zero pauses all runs and holds the queue" {
  rt_probe_setup
  start_realtime_holder first
  start_realtime_holder second
  rt_probe_mode present
  wait_for_realtime_log first 'heavy-run: paused: queue-probe-fixture is running (a real-time app)'
  wait_for_realtime_log second 'heavy-run: paused: queue-probe-fixture is running (a real-time app)'
  rt_probe_spawn normal
  wait_for_realtime_status 'queue-probe-fixture is running (a real-time app)'
  [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]
}

@test "heavy-run: realtime slots: one keeps the oldest run active after slot reuse" {
  rt_probe_setup
  export HEAVY_RUN_REALTIME_SLOTS=1
  start_realtime_holder filler
  local filler="$REALTIME_HOLDER_PID"
  start_realtime_holder oldest
  : > "$BATS_RT_PROBE_ROOT/release-filler"
  wait "$filler"
  start_realtime_holder newest
  rt_probe_mode present
  wait_for_realtime_log newest 'heavy-run: paused: queue-probe-fixture is running (a real-time app)'
  run "$SCRIPT" --status
  [ "$status" -eq 0 ]
  grep -Eq '^slot 1: .* \(paused: queue-probe-fixture is running \(a real-time app\)\)$' <<< "$output"
  [ "$(grep -c '(paused:' <<< "$output")" -eq 1 ]
  ! grep -q 'heavy-run: paused:' "$BATS_RT_PROBE_ROOT/oldest.log"
}

@test "heavy-run: realtime slots: admission follows the live cap below the regular slot count" {
  rt_probe_setup
  export HEAVY_RUN_SLOTS=3 HEAVY_RUN_PROJECT_SLOTS=3
  local cfg="$HOME/.config/chezmoi/chezmoi.yaml"
  mkdir -p "$(dirname "$cfg")"
  printf 'data:\n  heavy_run_realtime_slots: 1\n' > "$cfg"
  rt_probe_mode present
  start_realtime_holder first
  spawn_realtime_holder second
  wait_for_realtime_status 'real-time app: 1 of 1 real-time slots in use'
  [ ! -e "$BATS_RT_PROBE_ROOT/second-ready" ]
  printf 'data:\n  heavy_run_realtime_slots: 2\n' > "$cfg.next"
  mv "$cfg.next" "$cfg"
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/second-ready"
  rt_probe_spawn normal
  wait_for_realtime_status 'real-time app: 2 of 2 real-time slots in use'
  [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]
}

@test "heavy-run: realtime slots: all paused runs resume when the app quits" {
  rt_probe_setup
  export HEAVY_RUN_REALTIME_SLOTS=1 HEAVY_RUN_SLOTS=3 HEAVY_RUN_PROJECT_SLOTS=3
  start_realtime_holder first
  start_realtime_holder second
  start_realtime_holder third
  rt_probe_mode present
  wait_for_realtime_log second 'heavy-run: paused: queue-probe-fixture is running (a real-time app)'
  wait_for_realtime_log third 'heavy-run: paused: queue-probe-fixture is running (a real-time app)'
  rt_probe_mode clear
  wait_for_realtime_log second 'heavy-run: resumed'
  wait_for_realtime_log third 'heavy-run: resumed'
}

@test "heavy-run: realtime slots: an invalid override falls back to zero" {
  rt_probe_setup
  local cfg="$HOME/.config/chezmoi/chezmoi.yaml"
  mkdir -p "$(dirname "$cfg")"
  printf 'data:\n  heavy_run_realtime_slots: 2\n' > "$cfg"
  export HEAVY_RUN_REALTIME_SLOTS=9
  start_realtime_holder first
  rt_probe_mode present
  wait_for_realtime_log first 'heavy-run: paused: queue-probe-fixture is running (a real-time app)'
  rt_probe_spawn normal
  wait_for_realtime_status 'queue-probe-fixture is running (a real-time app)'
  [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]
}

@test "heavy-run: realtime: a listed app in front holds runs until focus changes" {
  rt_probe_setup
  stub_front
  rt_probe_mode present
  echo 42 > "$BATS_TEST_TMPDIR/front"
  run periodic_job_hold
  [ "$status" -eq 0 ]
  [ "$output" = queue-probe-fixture ]
  rt_probe_spawn normal
  wait_for_realtime_status 'queue-probe-fixture is in front (a real-time app)'
  [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]
  echo 1 > "$BATS_TEST_TMPDIR/front"
  timeout 5 bash -c 'while [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]; do sleep 0.1; done'
  wait "$BATS_RT_PROBE_PID"
}

@test "heavy-run: realtime: unreadable front holds a running listed app" {
  rt_probe_setup
  stub_front
  : > "$BATS_TEST_TMPDIR/front"
  rt_probe_mode present
  rt_probe_spawn normal
  wait_for_realtime_status 'queue-probe-fixture is running (a real-time app)'
  [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]
}

@test "heavy-run: realtime: second matching pid in front holds runs" {
  rt_probe_setup
  stub_front
  rt_probe_mode multiple
  echo 43 > "$BATS_TEST_TMPDIR/front"
  rt_probe_spawn normal
  wait_for_realtime_status 'queue-probe-fixture is in front (a real-time app)'
  [ ! -e "$BATS_RT_PROBE_ROOT/admitted" ]
}

@test "heavy-run: realtime: no run starts while a listed app runs" {
  make_fake_app 30
  "$BATS_TEST_TMPDIR/$APP" &
  local app=$!
  "$SCRIPT" sh -c "echo ran > '$BATS_TEST_TMPDIR/ran'" &
  local run_pid=$!
  sleep 1.5
  [ ! -e "$BATS_TEST_TMPDIR/ran" ]
  app_holds() { [[ "$output" == *"waiting: $APP is running (a real-time app)"* ]]; }
  ask_until app_holds "$SCRIPT" --status
  kill "$app"; wait "$app" 2>/dev/null || true
  wait "$run_pid"
  [ "$(cat "$BATS_TEST_TMPDIR/ran")" = ran ]
}

@test "heavy-run: realtime: a running run stops while a listed app runs, then goes on" {
  make_fake_app 6
  local out="$BATS_TEST_TMPDIR/out"
  "$SCRIPT" sh -c "for i in 1 2 3 4 5 6 7 8; do echo \$i >> '$out'; sleep 0.5; done" 2>"$BATS_TEST_TMPDIR/err" &
  local run_pid=$! i
  for i in $(seq 100); do [ -s "$out" ] && break; sleep 0.1; done  # the run has started
  "$BATS_TEST_TMPDIR/$APP" &
  local app=$!
  sleep 3.5  # the app check runs every 1 s and is cached for 2 s
  local a b
  a=$(wc -l < "$out"); sleep 0.8; b=$(wc -l < "$out")
  [ "$a" -eq "$b" ]
  wait "$app"
  wait "$run_pid"
  [ "$(wc -l < "$out")" -eq 8 ]
  grep -q "heavy-run: paused: $APP is running" "$BATS_TEST_TMPDIR/err"
  grep -q "heavy-run: resumed" "$BATS_TEST_TMPDIR/err"
}

@test "heavy-run: a paused run that catches TERM stops again until the app clears" {
  rt_probe_setup
  local root="$BATS_RT_PROBE_ROOT" i lines
  "$SCRIPT" perl -e '
    $| = 1;
    $SIG{TERM} = sub { print "caught\n" };
    until (-e $ARGV[0]) {
      print "tick\n";
      select undef, undef, undef, 0.05;
    }
    print "done\n";
  ' "$root/release-workload" > "$root/out" 2> "$root/controller.log" &
  BATS_RT_PROBE_CHILDREN=$!
  for i in $(seq 100); do
    [ -s "$root/out" ] && break
    sleep 0.1
  done
  [ -s "$root/out" ]
  rt_probe_mode present
  for i in $(seq 100); do
    grep -q '^heavy-run: paused:' "$root/controller.log" && break
    sleep 0.1
  done
  grep -q '^heavy-run: paused:' "$root/controller.log"

  kill -TERM "$BATS_RT_PROBE_CHILDREN"
  # The fixed wait gives the run time to stop again before the line count.
  sleep 1
  term_caught() { grep -qx caught <<<"$output"; }
  ask_until term_caught cat "$root/out"
  lines=$(wc -l < "$root/out")
  sleep 1
  [ "$(wc -l < "$root/out")" -eq "$lines" ]

  : > "$root/release-workload"
  rt_probe_mode clear
  wait "$BATS_RT_PROBE_CHILDREN"
  grep -qx done "$root/out"
}

@test "heavy-run: realtime: GeForce NOW is listed by default" {
  grep -q 'HEAVY_RUN_PAUSE_APPS="${HEAVY_RUN_PAUSE_APPS-GeForceNOW}"' "$SCRIPT"
}

@test "heavy-run: realtime probe: first normal holds status two" { rt_probe_unknown normal error2; }
@test "heavy-run: realtime probe: exclusive holds status two" { rt_probe_unknown exclusive error2; }
@test "heavy-run: realtime probe: additional holds status two" { rt_probe_unknown additional error2; }
@test "heavy-run: realtime probe: first normal holds status three" { rt_probe_unknown normal error3; }
@test "heavy-run: realtime probe: exclusive holds status three" { rt_probe_unknown exclusive error3; }
@test "heavy-run: realtime probe: additional holds status three" { rt_probe_unknown additional error3; }
@test "heavy-run: realtime probe: first normal holds an unavailable lookup" { rt_probe_unknown normal missing; }
@test "heavy-run: realtime probe: exclusive holds an unavailable lookup" { rt_probe_unknown exclusive missing; }
@test "heavy-run: realtime probe: additional holds an unavailable lookup" { rt_probe_unknown additional missing; }
@test "heavy-run: realtime probe: first normal holds empty successful output" { rt_probe_unknown normal empty; }
@test "heavy-run: realtime probe: exclusive holds empty successful output" { rt_probe_unknown exclusive empty; }
@test "heavy-run: realtime probe: additional holds empty successful output" { rt_probe_unknown additional empty; }
@test "heavy-run: realtime probe: malformed match remains unknown" { rt_probe_unknown normal malformed; }
@test "heavy-run: realtime probe: contradictory no-match remains unknown" { rt_probe_unknown normal contradictory; }
@test "heavy-run: realtime probe: blank no-match output remains unknown" { rt_probe_unknown normal blank_no_match; }
@test "heavy-run: realtime probe: an extra match output line remains unknown" { rt_probe_unknown normal extra_line; }
@test "heavy-run: realtime probe: verified no-match admits first normal" { rt_probe_clear normal; }
@test "heavy-run: realtime probe: verified no-match admits exclusive" { rt_probe_clear exclusive; }
@test "heavy-run: realtime probe: verified no-match admits additional" { rt_probe_clear additional; }
@test "heavy-run: realtime probe: verified match holds first normal" { rt_probe_present normal; }
@test "heavy-run: realtime probe: verified match holds exclusive" { rt_probe_present exclusive; }

@test "heavy-run: realtime probe: an empty app list does not query the probe" {
  rt_probe_setup
  rt_probe_mode error3
  export HEAVY_RUN_PAUSE_APPS=""
  rt_probe_spawn normal
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/admitted"
  wait "$BATS_RT_PROBE_PID"
  [ ! -e "$BATS_RT_PROBE_ROOT/seen/error3" ]
}

@test "heavy-run: a reused slot pauses again for the same real-time app" {
  rt_probe_setup
  start_fifo_holder
  local leader=$! controller child pidfile trial result
  local mark="$HEAVY_RUN_DIR/slots/s2.paused"
  BATS_RT_PROBE_CHILDREN="$leader"
  wait_held

  # Keep the same scheduler for the initial pause and ten replacements.
  for trial in {0..10}; do
    pidfile="$BATS_RT_PROBE_ROOT/pid-$trial"
    "$SCRIPT" sh -c 'test "$HEAVY_RUN_SLOT" = 2 || exit 1; echo $$ > "$1"; exec sleep 60' _ "$pidfile" &
    controller=$!
    BATS_RT_PROBE_CHILDREN="$leader $controller"
    rt_probe_wait_path "$pidfile"
    child=$(cat "$pidfile")
    [ ! -e "$mark" ]

    # Start the app between probes, away from the two-second cache boundary.
    sleep 0.6
    rt_probe_mode present
    timeout 2 bash -c '
      until [ -f "$1" ] && [[ $(ps -o state= -p "$2") == *T* ]]; do
        sleep 0.05
      done
    ' _ "$mark" "$child"
    [ "$(cat "$mark")" = 'queue-probe-fixture is running (a real-time app)' ]

    # Let the wrapper remove its own mark while the app is still present.
    kill -KILL "$child"
    result=0
    wait "$controller" || result=$?
    [ "$result" -eq 137 ]
    rt_probe_mode clear
  done
}

@test "heavy-run: realtime probe: unknown retains an existing pause until verified clear" {
  rt_probe_setup
  "$SCRIPT" perl -e '$SIG{ALRM}="DEFAULT"; alarm 35; open(my $p,">",$ARGV[0]) or die; print $p $$; close $p; until(-e $ARGV[1]) { select undef,undef,undef,0.05 } open(my $f,">",$ARGV[2]) or die; print $f "continued";' "$BATS_RT_PROBE_ROOT/workload-pid" "$BATS_RT_PROBE_ROOT/release-workload" "$BATS_RT_PROBE_ROOT/continued" > "$BATS_RT_PROBE_ROOT/controller.log" 2>&1 &
  BATS_RT_PROBE_PID=$!
  BATS_RT_PROBE_CHILDREN="$BATS_RT_PROBE_PID"
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/workload-pid"
  local workload i state mark="$HEAVY_RUN_DIR/slots/s1.paused"
  workload=$(cat "$BATS_RT_PROBE_ROOT/workload-pid")
  rt_probe_mode present
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/seen/present"
  for i in $(seq 100); do
    state=$(ps -o state= -p "$workload")
    case "$state" in *T*) break ;; esac
    sleep 0.1
  done
  [[ "$state" == *T* ]]
  [ -e "$mark" ]
  rt_probe_mode error3
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/seen/error3"
  : > "$BATS_RT_PROBE_ROOT/release-workload"
  local observed=false
  for i in $(seq 100); do
    if [ -e "$BATS_RT_PROBE_ROOT/continued" ]; then observed=true; break; fi
    if [ -f "$mark" ] && [ "$(cat "$mark")" = 'real-time app probe unavailable' ]; then
      state=$(ps -o state= -p "$workload")
      case "$state" in *T*) observed=true; break ;; esac
    fi
    sleep 0.1
  done
  $observed
  [ ! -e "$BATS_RT_PROBE_ROOT/continued" ]
  [ "$(cat "$mark")" = 'real-time app probe unavailable' ]
  rt_probe_mode clear
  rt_probe_wait_path "$BATS_RT_PROBE_ROOT/continued"
  wait "$BATS_RT_PROBE_PID"
}

queue_directory_creation_fixture() {
  local fixture="$BATS_TEST_TMPDIR/queue-directory-creation"
  mkdir -p "$fixture"
  cat > "$fixture/HeavyQueueDirectoryFixture.pm" <<'PERL'
package HeavyQueueDirectoryFixture;
use Errno qw(EACCES EEXIST);

BEGIN {
  *CORE::GLOBAL::mkdir = sub {
    my ($path, $mode) = @_;
    $mode //= 0777;
    return CORE::mkdir($path, $mode) unless $path eq $ENV{FIXTURE_DIRECTORY};
    my $case = $ENV{FIXTURE_DIRECTORY_CASE};
    if ($case eq "directory") {
      CORE::mkdir($path, $mode) or die "fixture mkdir failed: $!\n";
    } elsif ($case eq "file") {
      open(my $file, ">", $path) or die "fixture file creation failed: $!\n";
      close($file) or die "fixture file close failed: $!\n";
    }
    open(my $receipt, ">", $ENV{FIXTURE_DIRECTORY_RECEIPT}) or die "fixture receipt failed: $!\n";
    print $receipt "$case\n";
    close($receipt) or die "fixture receipt close failed: $!\n";
    $! = $case eq "denied" ? EACCES : EEXIST;
    return 0;
  };
}
1;
PERL
  export PERL5LIB="$fixture" PERL5OPT=-MHeavyQueueDirectoryFixture LC_ALL=C
  export FIXTURE_DIRECTORY="$HEAVY_RUN_DIR/$1" FIXTURE_DIRECTORY_CASE="$2"
  export FIXTURE_DIRECTORY_RECEIPT="$fixture/injected"
}

assert_adopts_concurrent_queue_directory() {
  queue_directory_creation_fixture "$1" directory
  run --separate-stderr "$SCRIPT" sh -c 'printf "%s\n" "$HEAVY_RUN_HELD"'
  [ "$(cat "$FIXTURE_DIRECTORY_RECEIPT")" = directory ]
  [ -d "$FIXTURE_DIRECTORY" ]
  if [ "$status" -ne 0 ] || [ -n "$stderr" ]; then
    printf 'Expected a normal slot without diagnostics. Exit: %s\n%s\n' "$status" "$stderr" >&2
    return 1
  fi
  [ "$output" = "$HEAVY_RUN_DIR/slots/s1" ]
  [ "$(cat "$HEAVY_RUN_DIR/seq")" = 1 ]
}

@test "heavy-run: adopts an arrival directory another starter creates" {
  assert_adopts_concurrent_queue_directory queue
}

@test "heavy-run: adopts a slots directory another starter creates" {
  assert_adopts_concurrent_queue_directory slots
}

@test "heavy-run: refuses to use a non-directory slots path" {
  queue_directory_creation_fixture slots file
  run --separate-stderr "$SCRIPT" sh -c ': > "$1"' fixture "$BATS_TEST_TMPDIR/launched"
  [ "$(cat "$FIXTURE_DIRECTORY_RECEIPT")" = file ]
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"cannot create"* && "$stderr" == *"File exists"* ]]
  [ -f "$FIXTURE_DIRECTORY" ]
  [ ! -e "$BATS_TEST_TMPDIR/launched" ]
}

@test "heavy-run: a slots directory permission failure stays fatal" {
  queue_directory_creation_fixture slots denied
  run --separate-stderr "$SCRIPT" sh -c ': > "$1"' fixture "$BATS_TEST_TMPDIR/launched"
  [ "$(cat "$FIXTURE_DIRECTORY_RECEIPT")" = denied ]
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"cannot create"* && "$stderr" == *"Permission denied"* ]]
  [ ! -e "$FIXTURE_DIRECTORY" ]
  [ ! -e "$BATS_TEST_TMPDIR/launched" ]
}

@test "heavy-run: project: a run waits at its project cap while another project's run starts" {
  export HEAVY_RUN_SLOTS=10 HEAVY_RUN_PROJECT_SLOTS=2
  HEAVY_RUN_PROJECT=/p/alpha start_holder
  HEAVY_RUN_PROJECT=/p/alpha start_holder
  wait_held 2
  HEAVY_RUN_PROJECT=/p/alpha "$SCRIPT" touch "$BATS_TEST_TMPDIR/a3" &
  wait_queued 1
  HEAVY_RUN_PROJECT=/p/beta "$SCRIPT" touch "$BATS_TEST_TMPDIR/b1"
  [ -e "$BATS_TEST_TMPDIR/b1" ]
  wait_queued 1 "project cap: 2/2 runs of alpha"
  [ ! -e "$BATS_TEST_TMPDIR/a3" ]
  release_all
  [ -e "$BATS_TEST_TMPDIR/a3" ]
}

@test "heavy-run: project: worktrees of one repo share its cap" {
  command -v git >/dev/null || skip "needs git"
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROJECT_SLOTS=1
  local repo="$BATS_TEST_TMPDIR/repo"
  git init -q "$repo"
  git -C "$repo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
  git -C "$repo" worktree add -q "$BATS_TEST_TMPDIR/wt"
  cd "$repo"
  start_holder
  wait_held 1
  cd "$BATS_TEST_TMPDIR/wt"
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/second" &
  wait_queued 1 "project cap: 1/1 runs of repo"
  [ ! -e "$BATS_TEST_TMPDIR/second" ]
  release_all
  [ -e "$BATS_TEST_TMPDIR/second" ]
}

@test "heavy-run: memory guard: under pressure a newer run stops while the oldest goes on" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  local old="$BATS_TEST_TMPDIR/old" new="$BATS_TEST_TMPDIR/new" i
  "$SCRIPT" sh -c "for i in \$(seq 40); do echo \$i >> '$old'; sleep 0.25; done" &
  for i in $(seq 50); do [ -s "$old" ] && break; sleep 0.1; done
  "$SCRIPT" sh -c "for i in \$(seq 12); do echo \$i >> '$new'; sleep 0.25; done" 2>"$BATS_TEST_TMPDIR/err" &
  local new_pid=$!
  for i in $(seq 50); do [ -s "$new" ] && break; sleep 0.1; done
  : >"$BATS_TEST_TMPDIR/pressure"
  sleep 2.5  # the guard asks at most every 2 s
  local n1 o1 n2 o2
  n1=$(wc -l < "$new"); o1=$(wc -l < "$old"); sleep 1; n2=$(wc -l < "$new"); o2=$(wc -l < "$old")
  [ "$n1" -eq "$n2" ]
  [ "$o2" -gt "$o1" ]
  rm "$BATS_TEST_TMPDIR/pressure"
  wait "$new_pid"
  [ "$(wc -l < "$new")" -eq 12 ]
  grep -q "heavy-run: paused: memory pressure warn (the run with the least time left goes first)" "$BATS_TEST_TMPDIR/err"
  grep -q "heavy-run: resumed" "$BATS_TEST_TMPDIR/err"
  wait
}

@test "heavy-run: memory guard: HEAVY_RUN_MEMORY_GUARD=0 keeps a newer run going" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MEMORY_GUARD=0 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  start_holder
  wait_held 1
  local new="$BATS_TEST_TMPDIR/new"
  "$SCRIPT" sh -c "for i in \$(seq 16); do echo \$i >> '$new'; sleep 0.25; done" &
  local new_pid=$! i
  for i in $(seq 50); do [ -s "$new" ] && break; sleep 0.1; done
  : >"$BATS_TEST_TMPDIR/pressure"
  sleep 2.5
  local n1 n2
  n1=$(wc -l < "$new"); sleep 0.8; n2=$(wc -l < "$new")
  [ "$n2" -gt "$n1" ]
  wait "$new_pid"
  release_all
}

@test "heavy-run: --no-pause: under pressure a newer no-pause run goes on beside the oldest" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  start_holder
  wait_held 1
  local new="$BATS_TEST_TMPDIR/new"
  "$SCRIPT" --no-pause sh -c "for i in \$(seq 16); do echo \$i >> '$new'; sleep 0.25; done" 2>"$BATS_TEST_TMPDIR/err" &
  local new_pid=$! i
  for i in $(seq 50); do [ -s "$new" ] && break; sleep 0.1; done
  : >"$BATS_TEST_TMPDIR/pressure"
  sleep 2.5
  local n1 n2
  n1=$(wc -l < "$new"); sleep 0.8; n2=$(wc -l < "$new")
  [ "$n2" -gt "$n1" ]
  wait "$new_pid"
  ! grep -q "heavy-run: paused" "$BATS_TEST_TMPDIR/err" || false
  release_all
}

@test "heavy-run: heavy_run_exclusive_shared=1: an exclusive run starts beside a running run" {
  export HEAVY_RUN_SLOTS=2 HEAVY_RUN_RAMP=0 HEAVY_RUN_EXCLUSIVE_SHARED=1
  start_holder
  wait_held 1
  run timeout 20 "$SCRIPT" --exclusive sh -c 'echo "slot=$HEAVY_RUN_SLOT"'
  [ "$status" -eq 0 ]
  [ "$output" = "slot=2" ]
  release_all
}

@test "heavy-run: --no-pause: runs in a shared slot and hides its internal flag" {
  run "$SCRIPT" --no-pause sh -c 'echo "slot=$HEAVY_RUN_SLOT flag=${HEAVY_RUN_NOPAUSE_RUN-unset}"'
  [ "$status" -eq 0 ]
  [ "$output" = "slot=1 flag=unset" ]
  run "$SCRIPT" --no-pause
  [ "$status" -eq 2 ]
}

@test "heavy-run: project: rejects a bad HEAVY_RUN_PROJECT_SLOTS or HEAVY_RUN_MEMORY_GUARD" {
  HEAVY_RUN_PROJECT_SLOTS=0 run "$SCRIPT" true
  [ "$status" -eq 2 ] && [[ "$output" == *"HEAVY_RUN_PROJECT_SLOTS must be 1-64"* ]]
  HEAVY_RUN_MEMORY_GUARD=yes run "$SCRIPT" true
  [ "$status" -eq 2 ] && [[ "$output" == *"HEAVY_RUN_MEMORY_GUARD must be 0 or 1"* ]]
}

caller_mask_file() {
  local mask="$1" file="$2" mode="$3"
  shift 3
  run sh -c 'umask "$1"; shift; exec "$@"' sh "$mask" "$SCRIPT" "$@" sh -c ': > "$1"' sh "$file"
  [ "$status" -eq 0 ]
  [ "$(perl -e 'printf "%o\n", (stat $ARGV[0])[2] & 07777' "$file")" = "$mode" ]
}

@test "heavy-run: normal command keeps the caller mask" {
  caller_mask_file 022 "$BATS_TEST_TMPDIR/normal" 644
}

@test "heavy-run: exclusive command keeps the caller mask" {
  caller_mask_file 027 "$BATS_TEST_TMPDIR/exclusive" 640 --exclusive
}

@test "heavy-run: nested command keeps its immediate caller mask" {
  local file="$BATS_TEST_TMPDIR/nested"
  local nested='umask 027; exec "$1" sh -c "$2" sh "$3"'
  run sh -c 'umask 022; exec "$@"' sh "$SCRIPT" sh -c "$nested" sh "$SCRIPT" ': > "$1"' "$file"
  [ "$status" -eq 0 ]
  [ "$(perl -e 'printf "%o\n", (stat $ARGV[0])[2] & 07777' "$file")" = 640 ]
}

@test "heavy-run: a restrictive caller mask stays restrictive" {
  caller_mask_file 077 "$BATS_TEST_TMPDIR/private" 600
}

@test "heavy-run: the state folder is private: folder 0700, files 0600" {
  mkdir -p "$HEAVY_RUN_DIR"
  chmod 755 "$HEAVY_RUN_DIR"
  "$SCRIPT" true
  mode() { perl -e 'printf "%o\n", (stat $ARGV[0])[2] & 07777' "$1"; }
  [ "$(mode "$HEAVY_RUN_DIR")" = 700 ]
  [ "$(mode "$HEAVY_RUN_DIR/lock")" = 600 ]
  [ "$(mode "$HEAVY_RUN_DIR/seq")" = 600 ]
  [ "$(mode "$HEAVY_RUN_DIR/slots/s1")" = 600 ]
  [ "$(mode "$HEAVY_RUN_DIR/sched.lock")" = 600 ]
  [ "$(mode "$HEAVY_RUN_DIR/waits.log")" = 600 ]
}

# --- The scheduler: one process decides for the whole queue ---

@test "heavy-run: scheduler: a waiter's ticket gets its reason from the scheduler" {
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1
  ls "$HEAVY_RUN_DIR/queue" | grep -q '\.why$'
  [ "$(cat "$HEAVY_RUN_DIR"/queue/*.why)" = "no free slot (1/1 busy)" ]
  release_all
  [ -z "$(ls "$HEAVY_RUN_DIR/queue" | grep -v '^0000000000-0$')" ]
}

@test "heavy-run: scheduler: a lowered heavy_run_slots holds runs already waiting" {
  unset HEAVY_RUN_SLOTS
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_slots: 1\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  start_holder
  wait_held 1
  marker="$BATS_TEST_TMPDIR/second"
  printf 'data:\n  heavy_run_slots: 3\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  "$SCRIPT" touch "$marker" &
  for i in $(seq 50); do [ -e "$marker" ] && break; sleep 0.1; done
  [ -e "$marker" ]
  printf 'data:\n  heavy_run_slots: 1\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  sleep 1.2
  "$SCRIPT" touch "$marker.3" &
  wait_queued 1
  run "$SCRIPT" --status
  [[ "$output" == *"(waiting: no free slot (1/1 busy))"* ]]
  release_all
  [ -e "$marker.3" ]
}

@test "heavy-run: scheduler: an older heavy-run waiter keeps its place in line" {
  OLD="$BATS_TEST_DIRNAME/fixtures/heavy-run-429"
  log="$BATS_TEST_TMPDIR/order"
  start_holder
  wait_held 1
  # The older code can not see the new slot; only the gate keeps it waiting.
  "$OLD" sh -c "echo old >>'$log'" &
  wait_queued 1
  sleep 1
  [ ! -e "$log" ]
  "$SCRIPT" sh -c "echo new >>'$log'" &
  wait_queued 2
  run "$SCRIPT" --status
  [[ "${lines[2]}" == "queue 1: "*"echo old"*"(waiting: no free slot (1/1 busy))" ]]
  [[ "${lines[3]}" == "queue 2: "*"echo new"*"(waiting: behind queue 1)" ]]
  release_all
  run cat "$log"
  [ "${lines[0]}" = old ]
  [ "${lines[1]}" = new ]
  [ ! -e "$HEAVY_RUN_DIR/gate-open" ]
}

@test "heavy-run: a v2 handoff keeps the next run behind the ramp" {
  export HEAVY_RUN_SLOTS=2 HEAVY_RUN_RAMP=5
  local i scratch scenario
  for i in {1..30}; do
    scenario=v2
    if ((i % 2 == 0)); then scenario=v2-overlap; fi
    scratch="$BATS_TEST_TMPDIR/pass-$i"
    BATS_TEST_TMPDIR="$scratch" HEAVY_RUN_DIR="$scratch/hr" \
      perl "$BATS_TEST_DIRNAME/helpers/heavy-run-legacy-handoff.pl" \
      "$SCRIPT" "$scratch/hr" "$scratch/handoff" "$scenario"
  done
}

@test "heavy-run: scheduler counts a gated legacy slot taken during a pass" {
  run --separate-stderr perl "$BATS_TEST_DIRNAME/helpers/heavy-run-legacy-handoff.pl" \
    "$SCRIPT" "$HEAVY_RUN_DIR" "$BATS_TEST_TMPDIR/handoff"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$stderr" >&2
    return 1
  fi
  [ "$output" = "Observed the legacy slot before grant; younger command ran once after release." ]
}

check_legacy_exclusive_reservation() {
  HEAVY_RUN_SLOTS=2 HEAVY_RUN_EXCLUSIVE_SHARED=0 run --separate-stderr \
    perl "$BATS_TEST_DIRNAME/helpers/heavy-run-legacy-handoff.pl" \
    "$SCRIPT" "$HEAVY_RUN_DIR" "$BATS_TEST_TMPDIR/handoff" "$1"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$stderr" >&2
    return 1
  fi
  [ "$output" = "Observed the exclusive reservation; younger command ran once after release." ]
}

@test "heavy-run: selecting an older exclusive waiter reserves later grants" {
  check_legacy_exclusive_reservation exclusive-select
}

@test "heavy-run: an open gate keeps the older exclusive reservation" {
  check_legacy_exclusive_reservation exclusive-open
}

# Start a waiter from a shell that exits at once, so the waiter is orphaned.
# The shell lives 0.5 s, so the waiter starts with it as parent (a waiter
# that starts under pid 1 is exempt). $1 is the output redirect; the rest is env.
start_orphan() {
  local redirect=$1; shift
  env "$@" sh -c "'$SCRIPT' touch '$BATS_TEST_TMPDIR/ran' $redirect & echo \$! > '$BATS_TEST_TMPDIR/pid'; sleep 0.5"
}

@test "heavy-run: orphans: a waiter whose caller died leaves the queue" {
  start_fifo_holder
  wait_held
  start_orphan '>/dev/null 2>&1'
  local pid i
  pid=$(cat "$BATS_TEST_TMPDIR/pid")
  for i in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  ! kill -0 "$pid" 2>/dev/null || false
  [ "$("$SCRIPT" --status | grep -c '^queue ')" -eq 0 ]
  release_fifo_holder
  wait
  [ ! -e "$BATS_TEST_TMPDIR/ran" ]
}

@test "heavy-run: orphans: a waiter that writes to a file keeps its place and runs" {
  start_fifo_holder
  wait_held
  start_orphan ">'$BATS_TEST_TMPDIR/log' 2>&1"
  wait_queued 1
  sleep 0.6
  [ "$("$SCRIPT" --status | grep -c '^queue ')" -eq 1 ]
  release_fifo_holder
  local i
  for i in $(seq 50); do [ -e "$BATS_TEST_TMPDIR/ran" ] && break; sleep 0.1; done
  [ -e "$BATS_TEST_TMPDIR/ran" ]
}

@test "heavy-run: orphans: HEAVY_RUN_KEEP_ORPHAN=1 or nohup keeps the waiter" {
  start_fifo_holder
  wait_held
  start_orphan '>/dev/null 2>&1' HEAVY_RUN_KEEP_ORPHAN=1
  wait_queued 1
  sleep 0.6
  [ "$("$SCRIPT" --status | grep -c '^queue ')" -eq 1 ]
  sh -c "nohup '$SCRIPT' true >/dev/null 2>&1 & sleep 0.5"
  wait_queued 2
  sleep 0.6
  [ "$("$SCRIPT" --status | grep -c '^queue ')" -eq 2 ]
  release_fifo_holder
  local i
  for i in $(seq 50); do [ -e "$BATS_TEST_TMPDIR/ran" ] && break; sleep 0.1; done
  [ -e "$BATS_TEST_TMPDIR/ran" ]
}

@test "heavy-run: orphans: rejects a bad HEAVY_RUN_KEEP_ORPHAN" {
  run env HEAVY_RUN_KEEP_ORPHAN=yes "$SCRIPT" true
  [ "$status" -eq 2 ]
  [[ "$output" == *"HEAVY_RUN_KEEP_ORPHAN must be 0 or 1"* ]]
}

# --- Auto load cap (heavy_run_max_load: auto).
auto_env() {
  export HEAVY_RUN_SLOTS=2 HEAVY_RUN_MAX_LOAD=auto HEAVY_RUN_CORES=10
  printf '%s\n' "${1:-95}" >"$BATS_TEST_TMPDIR/load"
  export HEAVY_RUN_LOAD_PROBE="cat $BATS_TEST_TMPDIR/load"
}

@test "heavy-run: auto load cap starts at 8 x cores and --status says why" {
  auto_env 3
  run "$SCRIPT" --status
  [ "${lines[1]}" = "load cap: 80 auto, load now 3 (start: 8 x 10 cores)" ]
}

@test "heavy-run: auto load cap reads 'auto' from the setting" {
  unset HEAVY_RUN_MAX_LOAD
  auto_env 3
  unset HEAVY_RUN_MAX_LOAD
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_max_load: auto  # tuned\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 80 auto"* ]]
}

@test "heavy-run: auto load cap drops 20% after a failed run at high load" {
  auto_env 95
  run "$SCRIPT" false
  [ "$status" -eq 1 ]
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 64 auto"*"lowered from 80: a "*" run failed (exit 1) at load 95)" ]]
  # One overload counts once: a second failure within a minute keeps 64.
  run "$SCRIPT" false
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 64 auto"* ]]
}

@test "heavy-run: auto load cap keeps its value after a failure at low load" {
  auto_env 5
  run "$SCRIPT" false
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 80 auto"* ]]
}

@test "heavy-run: auto load cap rises 5% when a run passes while runs waited on load" {
  auto_env 95
  mkdir -p "$HEAVY_RUN_DIR"
  printf '64\told\n' >"$HEAVY_RUN_DIR/load-cap"
  touch -t 202601010000 "$HEAVY_RUN_DIR/load-cap"
  touch "$HEAVY_RUN_DIR/load-waited"
  run "$SCRIPT" true
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 67 auto"*"raised from 64"* ]]
}

@test "heavy-run: auto load cap stays within 2-16 x cores" {
  auto_env 3
  mkdir -p "$HEAVY_RUN_DIR"
  printf '1\tx\n' >"$HEAVY_RUN_DIR/load-cap"
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 20 auto"*"floor 2 x 10 cores)" ]]
  printf '9999\tx\n' >"$HEAVY_RUN_DIR/load-cap"
  run "$SCRIPT" --status
  [[ "${lines[1]}" == "load cap: 160 auto"*"ceiling 16 x 10 cores)" ]]
}

@test "heavy-run: monitor logs each run's exit and load, and a sample line" {
  auto_env 42
  run "$SCRIPT" sh -c 'exit 3'
  [ "$status" -eq 3 ]
  [ "$(head -1 "$HEAVY_RUN_DIR/runs.tsv")" = "$(printf 'time\texit\tseconds\tload_start\tload_peak\tbusy_start\tcap\tproject')" ]
  [ "$(tail -1 "$HEAVY_RUN_DIR/runs.tsv" | cut -f2,4,5,7)" = "$(printf '3\t42\t42\t80')" ]
  [ "$(tail -1 "$HEAVY_RUN_DIR/monitor.tsv" | cut -f2,6)" = "$(printf '42\t80')" ]
  [ "$(stat -f %Lp "$HEAVY_RUN_DIR/runs.tsv" 2>/dev/null || stat -c %a "$HEAVY_RUN_DIR/runs.tsv")" = 600 ]
}

# --browser (#887): a queued run that also counts toward heavy_run_browser_slots.
@test "heavy-run: --browser: a second browser run waits while a plain run starts past it" {
  export HEAVY_RUN_SLOTS=3
  start_holder --browser
  wait_held 1
  "$SCRIPT" --browser touch "$BATS_TEST_TMPDIR/b2" &
  wait_queued 1 "browser limit: 1/1 browser runs"
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/plain"
  [ -e "$BATS_TEST_TMPDIR/plain" ]
  [ ! -e "$BATS_TEST_TMPDIR/b2" ]
  release_all
  [ -e "$BATS_TEST_TMPDIR/b2" ]
}

@test "heavy-run: --browser: heavy_run_browser_slots lets more browser runs go" {
  export HEAVY_RUN_SLOTS=3 HEAVY_RUN_BROWSER_SLOTS=2
  start_holder --browser
  wait_held 1
  "$SCRIPT" --browser touch "$BATS_TEST_TMPDIR/b2"
  [ -e "$BATS_TEST_TMPDIR/b2" ]
  release_all
}

@test "heavy-run: --browser: the setting is read from the chezmoi data" {
  export HEAVY_RUN_SLOTS=3
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_browser_slots: 2\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  start_holder --browser
  wait_held 1
  "$SCRIPT" --browser touch "$BATS_TEST_TMPDIR/b2"
  [ -e "$BATS_TEST_TMPDIR/b2" ]
  release_all
}

@test "heavy-run: --browser: a run with no browser still obeys the slot count" {
  start_holder --browser
  wait_held 1
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/plain" &
  wait_queued 1 "no free slot (1/1 busy)"
  [ ! -e "$BATS_TEST_TMPDIR/plain" ]
  release_all
  [ -e "$BATS_TEST_TMPDIR/plain" ]
}

@test "heavy-run: --browser: --status marks a browser run" {
  start_holder --browser
  wait_held 1
  run "$SCRIPT" --status
  [[ "$output" == *"slot 1: "*"[browser]"* ]]
  release_all
}

@test "heavy-run: --browser: inside a browser run a nested --browser run goes at once" {
  export HEAVY_RUN_SLOTS=2
  run "$SCRIPT" --browser sh -c "'$SCRIPT' --browser touch '$BATS_TEST_TMPDIR/nested'"
  [ "$status" -eq 0 ]
  [ -e "$BATS_TEST_TMPDIR/nested" ]
}

@test "heavy-run: --browser: inside a plain run a nested --browser run does not wait for the browser limit" {
  export HEAVY_RUN_SLOTS=3
  start_holder --browser
  wait_held 1
  run timeout 20 "$SCRIPT" sh -c "'$SCRIPT' --browser touch '$BATS_TEST_TMPDIR/nested'"
  [ "$status" -eq 0 ]
  [ -e "$BATS_TEST_TMPDIR/nested" ]
  release_all
}

@test "heavy-run: --browser: a browser test command counts without the flag" {
  local bin="$BATS_TEST_TMPDIR/bin" cmd
  mkdir -p "$bin"
  # Each stub prints the status of the slot it runs in.
  for cmd in playwright npx pnpm npm make e2e.sh; do
    printf '#!/bin/sh\n"%s" --status\n' "$SCRIPT" >"$bin/$cmd"
    chmod +x "$bin/$cmd"
  done
  unset BASH_ENV # it can put real tools ahead of the stubs
  export PATH="$bin:$PATH"
  for cmd in "playwright test" "npx -y playwright@1 test" "pnpm --filter web e2e" "pnpm exec playwright test" \
    "npm run ui:audit" "make e2e" "e2e.sh" "env CI=1 npx playwright test" "bash -c 'npx playwright test'" \
    "bash -o pipefail -c 'npx playwright test'" "bash -euo pipefail -c 'npx playwright test'"; do
    eval "run \"\$SCRIPT\" $cmd"
    [[ "$output" == *"slot 1: "*"[browser]"* ]] || { echo "not marked: $cmd: $output"; return 1; }
  done
}

@test "heavy-run: --browser: other commands do not count as browser runs" {
  local bin="$BATS_TEST_TMPDIR/bin" cmd
  mkdir -p "$bin"
  for cmd in playwright npm make; do
    printf '#!/bin/sh\n"%s" --status\n' "$SCRIPT" >"$bin/$cmd"
    chmod +x "$bin/$cmd"
  done
  unset BASH_ENV # it can put real tools ahead of the stubs
  export PATH="$bin:$PATH"
  for cmd in "playwright install" "npm test" "npm run build" "make test-all" "make -n e2e" \
    "bash -c 'npm test'"; do
    eval "run \"\$SCRIPT\" $cmd"
    [ "$status" -eq 0 ] && [[ "$output" == *"slot 1: "* ]] || { echo "did not run: $cmd: $output"; return 1; }
    [[ "$output" != *"[browser]"* ]] || { echo "marked: $cmd: $output"; return 1; }
  done
}

@test "heavy-run: --browser and --exclusive work in either order" {
  run -0 "$SCRIPT" --browser --exclusive true
  run -0 "$SCRIPT" --exclusive --browser true
}

@test "heavy-run: all flag orders keep the exclusive slot" {
  local first second third
  local flags=(--browser --exclusive --no-pause)
  for first in "${flags[@]}"; do
    for second in "${flags[@]}"; do
      [ "$first" != "$second" ] || continue
      for third in "${flags[@]}"; do
        [ "$third" != "$first" ] && [ "$third" != "$second" ] || continue
        run -0 "$SCRIPT" "$first" "$second" "$third" sh -c 'echo "$HEAVY_RUN_SLOT"'
        [ "$output" = exclusive ]
      done
    done
  done
}

@test "heavy-run: repeated flags still need a command and count once" {
  local flag
  for flag in --browser --exclusive --no-pause; do
    run -2 "$SCRIPT" "$flag"
    [[ "$output" == *"Usage"* ]]
    run -2 "$SCRIPT" "$flag" "$flag"
    [[ "$output" == *"Usage"* ]]
    run -0 "$SCRIPT" "$flag" "$flag" true
  done
}

@test "heavy-run: the command keeps its own flags" {
  run -0 "$SCRIPT" --browser printf '%s\n' --exclusive --browser --no-pause
  [ "$output" = $'--exclusive\n--browser\n--no-pause' ]
}

@test "heavy-run: an unknown flag still starts the command" {
  run -127 "$SCRIPT" --unknown --exclusive true
  [[ "$output" == *"heavy-run: cannot run --unknown:"* ]]
}

@test "heavy-run: --browser: rejects a bad HEAVY_RUN_BROWSER_SLOTS" {
  HEAVY_RUN_BROWSER_SLOTS=0 run "$SCRIPT" --browser true
  [ "$status" -eq 2 ]
  [[ "$output" == *"HEAVY_RUN_BROWSER_SLOTS must be 1-64"* ]]
}

@test "heavy-run: --browser: the command does not see the internal flag" {
  run "$SCRIPT" --browser sh -c 'env | grep -c HEAVY_RUN_BROWSER_RUN || true'
  [ "$output" = 0 ]
}

# --- Watchdog (#741). The fixtures write their pid so no process is left unchecked.

@test "heavy-run: watchdog: an idle run is stopped and the next ticket gets the slot" {
  local err="$BATS_TEST_TMPDIR/err" pidfile="$BATS_TEST_TMPDIR/child" code=0
  HEAVY_RUN_IDLE_ACTION=stop HEAVY_RUN_IDLE_SECONDS=3 "$SCRIPT" sh -c 'echo $$ > "$1"; exec sleep 120' _ "$pidfile" 2>"$err" &
  local victim=$!
  rt_probe_wait_path "$pidfile"
  read -r orphan_pids <"$pidfile"
  run timeout 40 "$SCRIPT" echo after
  [ "$status" -eq 0 ]
  [ "$output" = "after" ]
  wait "$victim" || code=$?
  [ "$code" -eq 124 ]
  grep -q "stopping the run: idle: no CPU for 3s" "$err"
  grep -q " stopped pid=.*reason=idle" "$HEAVY_RUN_DIR/waits.log"
  run kill -0 "$orphan_pids"
  [ "$status" -ne 0 ]
  orphan_pids=""
}

@test "heavy-run: watchdog: a child that ignores TERM is killed and --status says why" {
  local pidfile="$BATS_TEST_TMPDIR/child" child="$BATS_TEST_TMPDIR/child.sh" code=0 i seen=""
  printf 'trap "" TERM\necho $$ >"$1"\nexec sleep 120\n' >"$child"
  HEAVY_RUN_IDLE_ACTION=stop HEAVY_RUN_IDLE_SECONDS=3 "$SCRIPT" sh -c 'sh "$1" "$2"; true' _ "$child" "$pidfile" 2>/dev/null &
  local victim=$!
  rt_probe_wait_path "$pidfile"
  read -r orphan_pids <"$pidfile"
  for i in $(seq 100); do
    seen=$("$SCRIPT" --status)
    [[ "$seen" != *"(stopping: idle"* ]] || break
    sleep 0.2
  done
  [[ "$seen" == *"(stopping: idle"* ]]
  wait "$victim" || code=$?
  [ "$code" -eq 124 ]
  wait_for_orphan_cleanup "$orphan_pids"
  orphan_pids=""
  run "$SCRIPT" --status
  [ "$output" = "free: 0/1 slots busy" ]
}

@test "heavy-run: watchdog: a busy run is not stopped" {
  HEAVY_RUN_IDLE_ACTION=stop HEAVY_RUN_IDLE_SECONDS=4 run timeout 40 "$SCRIPT" perl -e '$e = time + 10; 1 while time < $e; print "done\n"'
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
}

@test "heavy-run: watchdog: a client of an outside worker is not stopped as idle" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nsleep 8\necho built\n' >"$BATS_TEST_TMPDIR/bin/docker"
  chmod +x "$BATS_TEST_TMPDIR/bin/docker"
  HEAVY_RUN_IDLE_ACTION=stop HEAVY_RUN_IDLE_SECONDS=3 run timeout 40 "$SCRIPT" "$BATS_TEST_TMPDIR/bin/docker"
  [ "$status" -eq 0 ]
  [ "$output" = "built" ]
}

@test "heavy-run: watchdog: HEAVY_RUN_MAX_SECONDS stops a busy run" {
  HEAVY_RUN_MAX_SECONDS=2 run timeout 40 "$SCRIPT" perl -e '1 while 1'
  [ "$status" -eq 124 ]
  [[ "$output" == *"run time passed 2s"* ]]
}

@test "heavy-run: watchdog: the chezmoi setting sets the idle limit and env 0 turns it off" {
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  heavy_run_idle_seconds: 3\n  heavy_run_idle_action: stop\n' >"$HOME/.config/chezmoi/chezmoi.yaml"
  run timeout 40 "$SCRIPT" sleep 120
  [ "$status" -eq 124 ]
  HEAVY_RUN_IDLE_SECONDS=0 run timeout 40 "$SCRIPT" sleep 6
  [ "$status" -eq 0 ]
}

# 0.3 s of CPU in a child, then 2.7 s of sleep: no look may see the child.
@test "heavy-run: watchdog: a run with short bursts of work is not stopped" {
  HEAVY_RUN_IDLE_ACTION=stop HEAVY_RUN_IDLE_SECONDS=8 run timeout 60 "$SCRIPT" sh -c \
    'for i in 1 2 3 4 5 6; do perl -e "1 while (times)[0] < 0.3"; sleep 2.7; done; echo done'
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
}

@test "heavy-run: watchdog: by default an idle run is reported once and not stopped" {
  local code=0 i seen=""
  HEAVY_RUN_IDLE_SECONDS=3 "$SCRIPT" "$(command -v sleep)" 14 2>/dev/null &
  local victim=$!
  for i in $(seq 100); do
    seen=$("$SCRIPT" --status)
    [[ "$seen" != *"(idle for "* ]] || break
    sleep 0.2
  done
  [[ "$seen" == *"(idle for "* ]]
  wait "$victim" || code=$?
  [ "$code" -eq 0 ]
  # The program name only: no folder and no argument.
  [ "$(grep -c " idle pid=[0-9]* slot=1 seconds=[0-9]* cmd=sleep project=" "$HEAVY_RUN_DIR/waits.log")" -eq 1 ]
  run grep " stopped " "$HEAVY_RUN_DIR/waits.log"
  [ "$status" -eq 1 ]
}

@test "heavy-run: watchdog: a run that someone else paused is not idle" {
  local pidfile="$BATS_TEST_TMPDIR/child" code=0
  HEAVY_RUN_IDLE_ACTION=stop HEAVY_RUN_IDLE_SECONDS=3 "$SCRIPT" sh -c \
    'echo $$ > "$1"; kill -STOP $$; echo resumed' _ "$pidfile" >"$BATS_TEST_TMPDIR/out" &
  local victim=$!
  rt_probe_wait_path "$pidfile"
  read -r orphan_pids <"$pidfile"
  sleep 8
  kill -CONT "$orphan_pids"
  wait "$victim" || code=$?
  orphan_pids=""
  [ "$code" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = "resumed" ]
}

@test "heavy-run: watchdog: a bad value prints one warning and uses the default" {
  HEAVY_RUN_IDLE_SECONDS=off HEAVY_RUN_MAX_SECONDS=1h run "$SCRIPT" echo ran
  [ "$status" -eq 0 ]
  [[ "$output" == *'HEAVY_RUN_IDLE_SECONDS value "off" is not valid, using 600'* ]]
  [[ "$output" == *'HEAVY_RUN_MAX_SECONDS value "1h" is not valid, using 0'* ]]
  [[ "$output" == *ran* ]]
}

@test "heavy-run: exclusive: a run with no known end does not hold the queue" {
  export HEAVY_RUN_SLOTS=4
  start_holder
  wait_held 1
  "$SCRIPT" --exclusive true &
  wait_queued 1
  run timeout 15 "$SCRIPT" echo passed
  release_all
  [ "$status" -eq 0 ]
  [ "$output" = passed ]
}

# State as the older version writes it: no paused fields in the owner file, an
# empty last-start and an exclusive ticket without its wait limit.
@test "heavy-run: old and new at once: state files of the older version are read" {
  export HEAVY_RUN_SLOTS=3 HEAVY_RUN_RAMP=1
  mkdir -p "$HEAVY_RUN_DIR/slots" "$HEAVY_RUN_DIR/queue"
  : > "$HEAVY_RUN_DIR/last-start"
  perl -MFcntl=:flock -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e '
    $SIG{ALRM} = "DEFAULT"; alarm 30;
    my ($d, $ready) = @ARGV;
    open(my $l, ">>", "$d/lock") or die; flock($l, LOCK_SH) or die;
    open(my $s, ">>", "$d/slots/s1") or die; flock($s, LOCK_EX) or die;
    open(my $o, ">", "$d/slots/s1.owner") or die;
    printf $o "12:00:00 pid=%d cwd=/x cmd=old\nproject=fixture\nstart=%.3f\nreader=project-id-v1\nnopause=0\nbrowser=0\n", $$, time;
    close $o;
    open(my $t, ">", "$d/queue/0000000001-$$") or die; flock($t, LOCK_EX) or die;
    select((select($t), $| = 1)[0]);
    printf $t "pid=%d cwd=/x cmd=old [exclusive]\nwait=\nproject=fixture\nkind=v2\nexclusive=1\nbrowser=0\nwait_started=%f\n", $$, clock_gettime(CLOCK_MONOTONIC);
    open(my $r, ">", $ready) or die; close $r;
    sleep 30;
  ' "$HEAVY_RUN_DIR" "$BATS_TEST_TMPDIR/old-ready" &
  local old=$! i
  for i in $(seq 50); do [ -e "$BATS_TEST_TMPDIR/old-ready" ] && break; sleep 0.1; done
  run --separate-stderr timeout 15 "$SCRIPT" echo ran
  local ran_status=$status ran_out=$output ran_err=$stderr
  run --separate-stderr "$SCRIPT" --status
  kill "$old"
  wait "$old" || true
  [ "$ran_status" -eq 0 ]
  [ "$ran_out" = ran ]
  [ -z "$ran_err" ]
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "heavy-run: ramp: no pause after a run that already ended" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_RAMP=30
  start_holder
  wait_held 1
  touch -t 200001010000 "$HEAVY_RUN_DIR/last-start"
  "$SCRIPT" true
  run timeout 10 "$SCRIPT" echo next
  release_all
  [ "$status" -eq 0 ]
  [ "$output" = next ]
}

@test "heavy-run: ramp: no pause after a run that is known to be short" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_RAMP=30
  local quick="until [ -e '$BATS_TEST_TMPDIR/release' ]; do sleep 0.05; done"
  : > "$BATS_TEST_TMPDIR/release"
  "$SCRIPT" sh -c "$quick"
  rm "$BATS_TEST_TMPDIR/release"
  start_holder
  wait_held 1
  touch -t 200001010000 "$HEAVY_RUN_DIR/last-start"
  "$SCRIPT" sh -c "$quick" &
  wait_held 2
  run timeout 10 "$SCRIPT" echo next
  release_all
  [ "$status" -eq 0 ]
  [ "$output" = next ]
}

# Two runs with a known time: the older has 500s, the newer 100s. Sets the
# environment to the pressure text $1 and leaves both going, without pressure.
two_known_runs() {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo $1"
  local history="$HEAVY_RUN_DIR/durations.tsv" name i
  local release="$BATS_TEST_TMPDIR/release"
  FIFO_RELEASE="$release"
  : > "$release"
  for name in older newer; do
    "$SCRIPT" sh -c "while [ ! -e '$release' ]; do echo . >> '$BATS_TEST_TMPDIR/$name'; sleep 0.25; done"
  done
  awk 'BEGIN {FS=OFS="\t"} {$2 = NR == 1 ? 500 : 100; print}' "$history" > "$history.new"
  mv "$history.new" "$history"
  rm "$release"
  for name in older newer; do
    "$SCRIPT" sh -c "while [ ! -e '$release' ]; do echo . >> '$BATS_TEST_TMPDIR/$name'; sleep 0.25; done" &
    for i in $(seq 50); do [ -s "$BATS_TEST_TMPDIR/$name" ] && break; sleep 0.1; done
  done
}

# Sets older_grew and newer_grew (lines written in one second under pressure).
grown_under_pressure() {
  : > "$BATS_TEST_TMPDIR/pressure"
  sleep 2.5
  local o n
  o=$(wc -l < "$BATS_TEST_TMPDIR/older") n=$(wc -l < "$BATS_TEST_TMPDIR/newer")
  sleep 1
  older_grew=$(($(wc -l < "$BATS_TEST_TMPDIR/older") - o))
  newer_grew=$(($(wc -l < "$BATS_TEST_TMPDIR/newer") - n))
  rm "$BATS_TEST_TMPDIR/pressure"
  release_fifo_holder
  wait
}

@test "heavy-run: memory guard: under warn the run with the least time left goes on" {
  two_known_runs "memory pressure warn"
  grown_under_pressure
  [ "$newer_grew" -gt 0 ]
  [ "$older_grew" -eq 0 ]
}

@test "heavy-run: memory guard: under critical only the oldest run goes on" {
  two_known_runs "memory pressure critical"
  grown_under_pressure
  [ "$older_grew" -gt 0 ]
  [ "$newer_grew" -eq 0 ]
}

# The real-time rule keeps the oldest run; the newer one has less time left.
# Both holds at once must leave one run going.
both_holds() {
  rt_probe_setup
  export HEAVY_RUN_REALTIME_SLOTS=1
  rt_probe_mode clear
  two_known_runs "$1"
  rt_probe_mode present
  grown_under_pressure
  [ "$older_grew" -gt 0 ]
  [ "$newer_grew" -eq 0 ]
}

@test "heavy-run: memory guard: with one real-time slot under warn one run goes on" {
  both_holds "memory pressure warn"
}

@test "heavy-run: memory guard: with one real-time slot under critical one run goes on" {
  both_holds "memory pressure critical"
}

# A stop by the watchdog rewrites the owner file: the pause total must stay.
@test "heavy-run: a run the watchdog stops keeps its pause total" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  start_holder
  wait_held 1
  local out="$BATS_TEST_TMPDIR/new" i owner="$HEAVY_RUN_DIR/slots/s2.owner"
  HEAVY_RUN_MAX_SECONDS=4 "$SCRIPT" sh -c "trap '' TERM; while :; do echo . >> '$out'; sleep 0.25; done" 2>/dev/null &
  local new_pid=$!
  for i in $(seq 50); do [ -s "$out" ] && break; sleep 0.1; done
  : > "$BATS_TEST_TMPDIR/pressure"
  sleep 3
  rm "$BATS_TEST_TMPDIR/pressure"
  for i in $(seq 100); do grep -q '^stopped=' "$owner" 2>/dev/null && break; sleep 0.1; done
  grep -q '^stopped=' "$owner"
  grep -q '^paused=[1-9]' "$owner"
  wait "$new_pid" || true
  release_all
}

# One run that works about 2s and stands stopped for about 5s.
paused_run() {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="test -e '$BATS_TEST_TMPDIR/pressure' && echo memory pressure warn"
  start_holder
  wait_held 1
  local out="$BATS_TEST_TMPDIR/new" i
  "$SCRIPT" sh -c "for i in \$(seq 8); do echo \$i >> '$out'; sleep 0.25; done" &
  local new_pid=$!
  for i in $(seq 50); do [ -s "$out" ] && break; sleep 0.1; done
  : >"$BATS_TEST_TMPDIR/pressure"
  sleep 5
  rm "$BATS_TEST_TMPDIR/pressure"
  wait "$new_pid"
}

@test "heavy-run: a stopped run keeps its short time in the history" {
  paused_run
  local secs
  secs=$(tail -n 1 "$HEAVY_RUN_DIR/durations.tsv" | cut -f 2)
  release_all
  echo "recorded ${secs}s"
  [ "$secs" -le 4 ]
}

@test "heavy-run: the wait log says how long a run stood stopped" {
  paused_run
  release_all
  cat "$HEAVY_RUN_DIR/waits.log"
  grep -Eq ' paused=([2-9]|1[0-9]) pid=[0-9]+ slot=2$' "$HEAVY_RUN_DIR/waits.log"
}

@test "heavy-run: --status says the load from runs is unknown when ps is not allowed" {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MAX_LOAD=40 HEAVY_RUN_LOAD_PROBE="echo 62"
  local bin="$BATS_TEST_TMPDIR/noperm"
  mkdir -p "$bin"
  printf '#!/bin/sh\necho "ps: operation not permitted" >&2\nexit 1\n' > "$bin/ps"
  chmod +x "$bin/ps"
  start_holder
  wait_held 1
  PATH="$bin:$PATH" run "$SCRIPT" --status
  release_all
  [[ "$output" == *"load from heavy-run runs: unknown (ps is not allowed here; 1 running; "* ]]
  [[ "$output" != *"about 0.0 cores"* ]]
}

# dotfiles#1700: a load rule that also reads the processor, off by default.
# One run holds a slot, the load is 62 over a cap of 40, and the floor is 1.
load_rule_case() {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MAX_LOAD=40 HEAVY_RUN_LOAD_FLOOR=1 HEAVY_RUN_CORES=10
  export HEAVY_RUN_LOAD_PROBE="echo ${1:-62}" HEAVY_RUN_CPU_PROBE="echo ${2:-20}"
}

# Is $1 there within 5 s?
appears() {
  local i
  for i in $(seq 50); do
    [ -e "$1" ] && return 0
    sleep 0.1
  done
  return 1
}

# The last row of the load rule log: load1 recent cpu cap busy waiting old new crash.
load_rule_row() {
  tail -n 1 "$HEAVY_RUN_DIR/load-rule.tsv" | cut -f 2- | tr '\t' ' '
}

@test "heavy-run: load rule off: a free processor changes no start, and both decisions are logged" {
  load_rule_case 62 20
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 62 above 40"
  for i in $(seq 50); do [ -s "$HEAVY_RUN_DIR/load-rule.tsv" ] && break; sleep 0.1; done
  sleep 2
  run "$SCRIPT" --status
  release_all
  [[ "$output" == *"(waiting: load 62 above 40)"* ]]
  [ "$(load_rule_row)" = "62 - 20 40 1 1 hold start 0" ]
  [ "$(ls -l "$HEAVY_RUN_DIR/load-rule.tsv" | cut -c1-10)" = "-rw-------" ]
  ! grep -q true "$HEAVY_RUN_DIR/load-rule.tsv" || false
  grep -Eq ' would=[1-9][0-9]*,0,0,[1-9][0-9]*( |$)' "$HEAVY_RUN_DIR/waits.log"
}

@test "heavy-run: load rule off: a low recent load changes no start" {
  load_rule_case 70 90
  mkdir -p "$HEAVY_RUN_DIR"
  printf '%s 100 \n' "$(($(date +%s) - 30))" >"$HEAVY_RUN_DIR/load-prev"
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 70 above 40"
  sleep 1
  run "$SCRIPT" --status
  release_all
  [[ "$output" == *"(waiting: load 70 above 40)"* ]]
}

@test "heavy-run: load rule on: a high load with a free processor starts the next run" {
  load_rule_case 62 20
  export HEAVY_RUN_BUSY_LOAD_RULE=1
  start_holder
  wait_held 1
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/second" &
  appears "$BATS_TEST_TMPDIR/second" && started=yes || started=no
  release_all
  [ "$started" = yes ]
}

@test "heavy-run: load rule on: a high load with a busy processor still holds" {
  load_rule_case 62 70
  export HEAVY_RUN_BUSY_LOAD_RULE=1
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 62 above 40"
  release_all
}

@test "heavy-run: load rule on: load over 8 x cores with a free processor still holds" {
  load_rule_case 90 20
  export HEAVY_RUN_BUSY_LOAD_RULE=1
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 90 above 40"
  for i in $(seq 50); do [ -s "$HEAVY_RUN_DIR/load-rule.tsv" ] && break; sleep 0.1; done
  release_all
  [ "$(load_rule_row)" = "90 - 20 40 1 1 hold hold 1" ]
}

@test "heavy-run: load rule on: two readings show that the load is already gone" {
  load_rule_case 70 90
  export HEAVY_RUN_BUSY_LOAD_RULE=1
  mkdir -p "$HEAVY_RUN_DIR"
  # 100 thirty seconds ago and 70 now: the last seconds were near 24.
  printf '%s 100 \n' "$(($(date +%s) - 30))" >"$HEAVY_RUN_DIR/load-prev"
  start_holder
  wait_held 1
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/second" &
  appears "$BATS_TEST_TMPDIR/second" && started=yes || started=no
  release_all
  [ "$started" = yes ]
}

# A run of a command that took under a second before, behind a held run.
short_behind_held_run() {
  local marker="$BATS_TEST_TMPDIR/short"
  "$SCRIPT" touch "$marker"
  rm "$marker"
  load_rule_case 62 70
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 62 above 40"
  "$SCRIPT" touch "$marker" &
}

@test "heavy-run: load rule off: a short run waits behind a run held by load" {
  short_behind_held_run
  # Short runs already go first in order; the load cap still holds them.
  wait_queued 1 "behind queue 2"
  sleep 1
  [ ! -e "$BATS_TEST_TMPDIR/short" ]
  release_all
}

@test "heavy-run: load rule on: a run known to take 10 s or less does not wait for load" {
  export HEAVY_RUN_BUSY_LOAD_RULE=1
  short_behind_held_run
  appears "$BATS_TEST_TMPDIR/short" && started=yes || started=no
  run "$SCRIPT" --status
  release_all
  [ "$started" = yes ]
  [[ "$output" == *"(waiting: load 62 above 40)"* ]]
}

@test "heavy-run: rejects a bad HEAVY_RUN_BUSY_LOAD_RULE" {
  HEAVY_RUN_BUSY_LOAD_RULE=yes run "$SCRIPT" true
  [ "$status" -eq 2 ]
  [[ "$output" == *"HEAVY_RUN_BUSY_LOAD_RULE must be 0 or 1"* ]]
}

@test "heavy-run: --load-report sums the last 7 days" {
  mkdir -p "$HEAVY_RUN_DIR"
  local now old
  now=$(date +%Y-%m-%dT%H:%M:%S)
  old=2000-01-01T00:00:00
  {
    # A line of an older heavy-run has no would= and is left out.
    echo "$now waited=999 pid=1 slot=1 kind=tests why=load:999"
    echo "$old waited=500 pid=2 slot=1 kind=tests why=load:500 would=500,500,500,500"
    echo "$now waited=100 pid=3 slot=1 kind=tests why=load:100 would=60,30,0,70"
    echo "$now waited=40 pid=4 slot=1 kind=lint why=load:40 would=0,0,40,40"
    echo "$now waited=10 pid=5 slot=1 kind=lint would=0,0,0,0"
  } >"$HEAVY_RUN_DIR/waits.log"
  {
    printf 'time\tload1\trecent\tcpu\tcap\tbusy\twaiting\told\tnew\tcrash\n'
    printf '%s\t62\t-\t20\t40\t2\t3\thold\tstart\t0\n' "$now"
    printf '%s\t90\t-\t20\t40\t2\t3\thold\thold\t1\n' "$now"
    printf '%s\t90\t-\t20\t40\t2\t3\thold\tstart\t1\n' "$old"
  } >"$HEAVY_RUN_DIR/load-rule.tsv"
  run "$SCRIPT" --load-report
  [ "$status" -eq 0 ]
  [[ "$output" == *"runs: 3"* ]]
  [[ "$output" == *"waiting: 150s; saved by processor 60s, recent load 30s, short lane 40s, all three 110s"* ]]
  [[ "$output" == *"95 of 100 runs waited at most: 100s before, 30s after"* ]]
  [[ "$output" == *"held minutes: 2; the new rule starts in 1"* ]]
  [[ "$output" == *"crash pattern: 1 held minutes; the new rule starts in 0"* ]]
}

# Queue one run, check what it shows as its reason, and take it away again.
waiter_shows() {
  "$SCRIPT" true &
  local pid=$! rc=0
  wait_queued 1 "$1" || rc=1
  kill "$pid"
  wait "$pid" || true
  return "$rc"
}

@test "heavy-run: a waiter does not read the processor or write the load files" {
  load_rule_case 62 20
  export HEAVY_RUN_CPU_PROBE="touch $BATS_TEST_TMPDIR/probed"
  start_holder
  local holder=$! ok=yes
  wait_held 1
  # A running run stays the scheduler. Paused, only the waiter itself can look.
  # Nothing may fail before CONT, or the paused run would hang the test.
  kill -STOP "$holder"
  waiter_shows "load 62 above 40" || ok=no
  export HEAVY_RUN_BUSY_LOAD_RULE=1
  waiter_shows "waiting for the scheduler" || ok=no
  # A saved answer of the scheduler is shown: hold, not the crash pattern.
  echo "0 0 0 0 1 0 -" >"$HEAVY_RUN_DIR/load-verdict"
  waiter_shows "load 62 above 40" || ok=no
  [ ! -e "$BATS_TEST_TMPDIR/probed" ] && [ ! -e "$HEAVY_RUN_DIR/load-prev" ] || ok=no
  kill -CONT "$holder"
  release_all
  [ "$ok" = yes ]
}

@test "heavy-run: load rule off: the logged new decision knows the short lane" {
  local marker="$BATS_TEST_TMPDIR/short"
  "$SCRIPT" touch "$marker"
  load_rule_case 62 70
  start_holder
  wait_held 1
  "$SCRIPT" touch "$marker" &
  wait_queued 1 "load 62 above 40"
  appears "$HEAVY_RUN_DIR/load-rule.tsv"
  release_all
  [ "$(load_rule_row)" = "62 - 70 40 1 1 hold start 0" ]
}

@test "heavy-run: load rule on: a refused ps leaves the load cap as it was" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\ncase " $* " in *" vm.loadavg "*) echo "{ 62 62 62 }"; exit 0 ;; esac\nexit 1\n' \
    >"$BATS_TEST_TMPDIR/bin/sysctl"
  printf '#!/bin/bash\ncase " $* " in *" pcpu= "*) echo "ps: operation not permitted" >&2; exit 1 ;; esac\nexec /bin/ps "$@"\n' \
    >"$BATS_TEST_TMPDIR/bin/ps"
  chmod +x "$BATS_TEST_TMPDIR/bin/sysctl" "$BATS_TEST_TMPDIR/bin/ps"
  load_rule_case
  unset HEAVY_RUN_LOAD_PROBE HEAVY_RUN_CPU_PROBE
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH" HEAVY_RUN_BUSY_LOAD_RULE=1
  start_holder
  wait_held 1
  "$SCRIPT" true &
  wait_queued 1 "load 62 above 40"
  appears "$HEAVY_RUN_DIR/load-rule.tsv"
  release_all
  [ "$(load_rule_row)" = "62 - -1 40 1 1 hold hold 0" ]
}

@test "heavy-run: load rule on: a state folder that cannot be written does not stop a start" {
  load_rule_case 62 70
  echo 70 >"$BATS_TEST_TMPDIR/cpu"
  export HEAVY_RUN_CPU_PROBE="cat $BATS_TEST_TMPDIR/cpu" HEAVY_RUN_BUSY_LOAD_RULE=1
  start_holder
  wait_held 1
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/second" &
  wait_queued 1 "load 62 above 40"
  chmod 500 "$HEAVY_RUN_DIR"
  echo 20 >"$BATS_TEST_TMPDIR/cpu"
  appears "$BATS_TEST_TMPDIR/second" && started=yes || started=no
  chmod 700 "$HEAVY_RUN_DIR"
  release_all
  [ "$started" = yes ]
}

# Short commands with a measured time. Each holds while $BATS_TEST_TMPDIR/hold
# exists, for 20s at most. Pressure is what the file "pressure" says.
short_known_runs() {
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_PROBE="cat '$BATS_TEST_TMPDIR/pressure'"
  local t="$BATS_TEST_TMPDIR" name
  for name in a b; do
    printf '#!/bin/sh\ntouch "%s/%s"\nfor i in $(seq 200); do [ -e "%s/hold" ] || break; sleep 0.1; done\n' \
      "$t" "$name" "$t" >"$t/short_$name"
    chmod +x "$t/short_$name"
    "$SCRIPT" "$t/short_$name"
    rm "$t/$name"
  done
  "$SCRIPT" --browser "$t/short_b"
  rm "$t/b"
  : >"$t/hold"
}

@test "heavy-run: under memory warn one short known run starts beside the one that goes" {
  short_known_runs
  # Arrival order, as for tickets old enough to keep their place.
  export HEAVY_RUN_SHORT_SECONDS=0
  local t="$BATS_TEST_TMPDIR"
  start_holder
  wait_held 1
  echo "memory pressure warn" >"$t/pressure"
  # An unknown run at the head of the queue waits, and hides no short run.
  "$SCRIPT" touch "$t/unknown" &
  wait_queued 1
  "$SCRIPT" "$t/short_a" &
  appears "$t/a"
  # A second short run waits.
  "$SCRIPT" "$t/short_b" &
  wait_queued 2
  sleep 1
  [ ! -e "$t/b" ]
  [ ! -e "$t/unknown" ]
  # Neither of the two runs is paused.
  [ ! -e "$HEAVY_RUN_DIR/slots/s1.paused" ]
  [ ! -e "$HEAVY_RUN_DIR/slots/s2.paused" ]
  # The first short run ends: the second one takes its place.
  rm "$t/hold"
  appears "$t/b"
  [ ! -e "$t/unknown" ]
  rm "$t/pressure"
  appears "$t/unknown"
  release_all
}

@test "heavy-run: under memory warn a known 30s run goes beside, a 31s run waits" {
  short_known_runs
  export HEAVY_RUN_SHORT_SECONDS=0
  local t="$BATS_TEST_TMPDIR" keys
  # The history has one line per pass: key, tab, seconds. The last line counts.
  keys="$(cut -f1 "$HEAVY_RUN_DIR/durations.tsv")"
  printf '%s\t30\n%s\t31\n' "$(head -1 <<<"$keys")" "$(tail -1 <<<"$keys")" >>"$HEAVY_RUN_DIR/durations.tsv"
  start_holder
  wait_held 1
  echo "memory pressure warn" >"$t/pressure"
  "$SCRIPT" "$t/short_b" &
  wait_queued 1
  "$SCRIPT" "$t/short_a" &
  appears "$t/a"
  [ ! -e "$t/b" ]
  rm "$t/pressure" "$t/hold"
  appears "$t/b"
  release_all
}

@test "heavy-run: under memory critical no short run starts, and one beside is paused" {
  short_known_runs
  local t="$BATS_TEST_TMPDIR" i
  start_holder
  wait_held 1
  echo "memory pressure critical" >"$t/pressure"
  "$SCRIPT" "$t/short_a" &
  wait_queued 1
  sleep 1
  [ ! -e "$t/a" ]
  echo "memory pressure warn" >"$t/pressure"
  appears "$t/a"
  echo "memory pressure critical" >"$t/pressure"
  for i in $(seq 50); do [ -e "$HEAVY_RUN_DIR/slots/s2.paused" ] && break; sleep 0.1; done
  [ -e "$HEAVY_RUN_DIR/slots/s2.paused" ]
  [ ! -e "$HEAVY_RUN_DIR/slots/s1.paused" ]
  rm "$t/pressure" "$t/hold"
  release_all
}

@test "heavy-run: under memory warn a short browser run still waits" {
  short_known_runs
  local t="$BATS_TEST_TMPDIR"
  start_holder
  wait_held 1
  echo "memory pressure warn" >"$t/pressure"
  "$SCRIPT" --browser "$t/short_b" &
  wait_queued 1
  sleep 1
  [ ! -e "$t/b" ]
  rm "$t/pressure" "$t/hold"
  appears "$t/b"
  release_all
}

@test "heavy-run: under memory warn no short run goes past an exclusive waiter" {
  short_known_runs
  export HEAVY_RUN_SHORT_SECONDS=0
  local t="$BATS_TEST_TMPDIR"
  start_holder
  wait_held 1
  echo "memory pressure warn" >"$t/pressure"
  "$SCRIPT" touch "$t/unknown" &
  wait_queued 1
  "$SCRIPT" --exclusive touch "$t/excl" &
  wait_queued 2
  "$SCRIPT" "$t/short_a" &
  wait_queued 3 "behind queue 1"
  sleep 1
  # Both the exclusive waiter and the short run wait behind the first.
  [ "$("$SCRIPT" --status | grep -c "behind queue 1")" -eq 2 ]
  [ ! -e "$t/a" ]
  rm "$t/pressure" "$t/hold"
  # The exclusive waiter needs the holder gone, and the short run is behind it.
  : >"$RELEASE_ALL"
  appears "$t/unknown" || dump_queue
  appears "$t/excl" || dump_queue
  appears "$t/a" || dump_queue
  wait
}

@test "heavy-run: under memory warn no run starts beside when its record cannot be written" {
  short_known_runs
  local t="$BATS_TEST_TMPDIR"
  start_holder
  wait_held 1
  echo "memory pressure warn" >"$t/pressure"
  # A folder in its place makes the write fail.
  rm -f "$HEAVY_RUN_DIR/beside"
  mkdir "$HEAVY_RUN_DIR/beside"
  "$SCRIPT" "$t/short_a" &
  wait_queued 1
  sleep 1
  [ ! -e "$t/a" ]
  rmdir "$HEAVY_RUN_DIR/beside"
  appears "$t/a"
  rm "$t/pressure" "$t/hold"
  release_all
}

# A slot that is locked but has no owner file: a run in its first moment (before
# the file) or its last (after the file was emptied). The test keeps it so.
hold_slot_without_owner() {
  mkdir -p "$HEAVY_RUN_DIR/slots"
  RELEASE_ALL="$BATS_TEST_TMPDIR/release"
  perl -MFcntl=:flock -e '$SIG{ALRM} = "DEFAULT"; alarm 60;
    open(my $d, ">>", "$ARGV[0]/lock") or die; flock($d, LOCK_SH) or die;
    open(my $s, ">>", "$ARGV[0]/slots/s1") or die; flock($s, LOCK_EX) or die;
    open(my $r, ">", $ARGV[1]); close $r;
    select(undef, undef, undef, 0.05) until -e $ARGV[2]' \
    "$HEAVY_RUN_DIR" "$BATS_TEST_TMPDIR/held" "$RELEASE_ALL" &
  appears "$BATS_TEST_TMPDIR/held"
}

@test "heavy-run: a slot with no owner file yet lets no long run pass an exclusive waiter" {
  export HEAVY_RUN_SLOTS=4
  hold_slot_without_owner
  "$SCRIPT" --exclusive true &
  wait_queued 1
  "$SCRIPT" touch "$BATS_TEST_TMPDIR/passed" &
  wait_queued 2
  sleep 1
  [ -e "$BATS_TEST_TMPDIR/passed" ] && passed=yes || passed=no
  run "$SCRIPT" --status
  release_all
  [ "$passed" = no ]
  [[ "$output" == *"(waiting: exclusive: waiting for 1 running run(s) to end (a run is starting or ending))"* ]]
}

@test "heavy-run: the grant record says how long a run without an owner file takes" {
  export HEAVY_RUN_SLOTS=4
  local key ticket
  key=$(printf 'a%.0s' $(seq 64))
  # The first run of a folder makes the key file and drops older durations.
  "$SCRIPT" true
  hold_slot_without_owner
  printf '%s\t30\n' "$key" >"$HEAVY_RUN_DIR/durations.tsv"
  # The ticket of that run: granted slot 1, not yet retired.
  mkdir -p "$HEAVY_RUN_DIR/queue"
  ticket="$HEAVY_RUN_DIR/queue/0000000001-999999"
  printf 'pid=999999 cwd=/x cmd=granted\nwait=\nproject=/x\nkind=v2\nexclusive=0\nbrowser=0\nkey=%s\n' "$key" >"$ticket"
  echo s1 >"$ticket.grant"
  perl -MFcntl=:flock -e '$SIG{ALRM} = "DEFAULT"; alarm 60;
    open(my $t, "<", $ARGV[0]) or die; flock($t, LOCK_EX) or die;
    open(my $r, ">", $ARGV[2]); close $r;
    select(undef, undef, undef, 0.05) until -e $ARGV[1]' \
    "$ticket" "$RELEASE_ALL" "$BATS_TEST_TMPDIR/ticket-held" &
  appears "$BATS_TEST_TMPDIR/ticket-held"
  "$SCRIPT" --exclusive true &
  for i in $(seq 50); do
    run "$SCRIPT" --status
    [[ "$output" == *"(ends soon)"* ]] && break
    sleep 0.1
  done
  release_all
  [[ "$output" == *"waiting for 1 running run(s) to end (ends soon)"* ]]
}

# The head of the queue and the run behind it wait under warn, then critical.
@test "heavy-run: the wait log names the memory level and the place in the queue" {
  local pressure="$BATS_TEST_TMPDIR/pressure" log="$HEAVY_RUN_DIR/waits.log"
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MIN_FREE_PCT=0 HEAVY_RUN_PROBE="cat '$pressure' 2>/dev/null || true"
  start_fifo_holder
  wait_held
  echo "memory pressure warn" >"$pressure"
  "$SCRIPT" true &
  wait_queued 1 "memory pressure warn"
  "$SCRIPT" true &
  wait_queued 2
  sleep 2
  echo "memory pressure critical" >"$pressure"
  wait_queued 2 "memory pressure critical"
  sleep 2
  rm "$pressure"
  release_fifo_holder
  wait
  # The head has its own reason; the other run only stands behind it.
  grep -Eq ' why=memory:[0-9]+ would=[0-9,]+ head=memory\.critical:[1-9][0-9]*,memory\.warn:[1-9][0-9]*' "$log"
  grep -Eq ' why=memory:[0-9]+ would=[0-9,]+( head=[^ ]+)? behind=memory\.critical:[1-9][0-9]*,memory\.warn:[1-9][0-9]*$' "$log"
  # A run that did not wait has neither field.
  [ "$(grep -Ec ' (head|behind)=' "$log")" -eq 2 ]
}

@test "heavy-run: --load-report prints waiting hours by reason and place" {
  mkdir -p "$HEAVY_RUN_DIR"
  local now old
  now=$(date +%Y-%m-%dT%H:%M:%S)
  old=2000-01-01T00:00:00
  {
    # An old line has no place.
    echo "$now waited=3600 pid=1 slot=1 kind=tests why=memory:3600 would=0,0,0,0"
    echo "$now waited=7200 pid=2 slot=1 kind=tests why=memory:7200 would=0,0,0,0 head=memory.warn:1800 behind=memory.critical:5400"
    echo "$now waited=3600 pid=3 slot=1 kind=lint would=0,0,0,0 behind=slots:3600"
    echo "$now waited=360 pid=4 slot=1 kind=lint"
    echo "$now paused=3600 pid=4 slot=1"
    echo "$old waited=3600 pid=5 slot=1 kind=tests why=load:3600 would=0,0,0,0 head=load:3600"
  } >"$HEAVY_RUN_DIR/waits.log"
  run "$SCRIPT" --load-report
  [ "$status" -eq 0 ]
  [[ "$output" == *"runs: 3"* ]]
  [[ "$output" =~ memory\ +0\.00\ +0\.00\ +1\.00 ]]
  [[ "$output" =~ memory\.critical\ +0\.00\ +1\.50\ +0\.00 ]]
  [[ "$output" =~ memory\.warn\ +0\.50\ +0\.00\ +0\.00 ]]
  [[ "$output" =~ slots\ +0\.00\ +1\.00\ +0\.00 ]]
  [[ "$output" =~ "no reason"\ +0\.00\ +0\.00\ +0\.10 ]]
  [[ "$output" =~ total\ +0\.50\ +2\.50\ +1\.10 ]]
  [[ "$output" != *$'\n'"load "* ]]
  [[ "$output" == *"with a level and a place: 73% of 14760 waiting seconds"* ]]
}

@test "heavy-run: --load-report takes a number of days" {
  mkdir -p "$HEAVY_RUN_DIR"
  echo "2000-01-01T00:00:00 waited=3600 pid=1 slot=1 kind=tests would=0,0,0,0 head=load:3600" >"$HEAVY_RUN_DIR/waits.log"
  run "$SCRIPT" --load-report 36500
  [ "$status" -eq 0 ]
  [[ "$output" == *"last 36500 days"* ]]
  [[ "$output" =~ load\ +1\.00\ +0\.00\ +0\.00 ]]
  run "$SCRIPT" --load-report week
  [ "$status" -eq 2 ]
}

# An exclusive run that holds nothing must not name the wait of the runs after it.
# $1 is the script of the run that schedules.
skipped_exclusive() {
  local pressure="$BATS_TEST_TMPDIR/pressure" log="$HEAVY_RUN_DIR/waits.log"
  export HEAVY_RUN_SLOTS=4 HEAVY_RUN_MIN_FREE_PCT=0 HEAVY_RUN_PROBE="cat '$pressure' 2>/dev/null || true"
  SCRIPT="$1" start_fifo_holder
  wait_held
  "$SCRIPT" --exclusive true &
  wait_queued 1 "exclusive: waiting for 1 running run(s) to end"
  echo "memory pressure critical" >"$pressure"
  "$SCRIPT" true &
  wait_queued 2 "memory pressure critical"
  "$SCRIPT" true &
  wait_queued 3 "behind queue 2"
  sleep 2
  rm "$pressure"
  release_fifo_holder
  wait
  [ "$(grep -c ' behind=memory\.critical:[1-9]' "$log")" -eq 1 ]
  [ "$(grep -c 'behind=[^ ]*exclusive' "$log")" -eq 0 ]
}
@test "heavy-run: a run behind a memory hold is not counted behind a skipped exclusive run" { skipped_exclusive "$SCRIPT"; }
@test "heavy-run: nor behind a skipped exclusive run of an older scheduler" { old_scheduler; skipped_exclusive "$OLD_SCRIPT"; }

# 0.6 s at the head and 0.6 s behind round to 1 and 1, with waited=1.
@test "heavy-run: --load-report never counts more than a run waited" {
  mkdir -p "$HEAVY_RUN_DIR"
  echo "$(date +%Y-%m-%dT%H:%M:%S) waited=3600 pid=1 slot=1 kind=tests why=slots:7200 would=0,0,0,0 head=slots:3600 behind=slots:3600" >"$HEAVY_RUN_DIR/waits.log"
  run "$SCRIPT" --load-report
  [ "$status" -eq 0 ]
  [[ "$output" =~ slots\ +0\.50\ +0\.50\ +0\.00 ]]
  [[ "$output" =~ total\ +0\.50\ +0\.50\ +0\.00 ]]
  [[ "$output" == *"with a level and a place: 100% of 3600 waiting seconds"* ]]
}

# A scheduler of the version before writes "behind" and no blocker record.
old_scheduler() {
  OLD_SCRIPT="$BATS_TEST_TMPDIR/old-heavy-run"
  sed '/put("\$dir\/blocker"/d' "$SCRIPT" >"$OLD_SCRIPT" && chmod +x "$OLD_SCRIPT"
}
mixed_versions() {
  export HEAVY_RUN_SLOTS=1 HEAVY_RUN_MIN_FREE_PCT=0 HEAVY_RUN_PROBE=true
  mkdir -p "$HEAVY_RUN_DIR"
  [ -z "$1" ] || echo "$1" >"$HEAVY_RUN_DIR/blocker"
  old_scheduler
  SCRIPT="$OLD_SCRIPT" start_fifo_holder
  wait_held
  "$SCRIPT" true & wait_queued 1 "no free slot (1/1 busy)"
  "$SCRIPT" true & wait_queued 2 "behind queue 1"
  sleep 2
  release_fifo_holder
  wait
  [ "$(grep -c ' behind=slots:[1-9]' "$HEAVY_RUN_DIR/waits.log")" -eq 1 ]
  [ "$(grep -c ' waited=' "$HEAVY_RUN_DIR/waits.log")" -eq 3 ]
}

@test "heavy-run: behind an older scheduler the wait keeps its reason" { mixed_versions ""; }
@test "heavy-run: a record of a scheduler that is gone is not used" { mixed_versions "999999999 exclusive: stale"; }
