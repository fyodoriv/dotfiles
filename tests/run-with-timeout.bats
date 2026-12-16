#!/usr/bin/env bats

load test_helper

setup() {
  source "$BATS_TEST_DIRNAME/../lib/run-with-timeout.sh"
}

@test "run_with_timeout stops a child that ignores TERM and discards partial output" {
  SECONDS=0
  run run_with_timeout 1 bash -c 'trap "" TERM; echo $$ > "$1"; echo partial; exec sleep 6' _ "$BATS_TEST_TMPDIR/pid"
  [ "$SECONDS" -le 3 ]
  [ "$status" -eq 124 ]
  [ -z "$output" ]
  [ -s "$BATS_TEST_TMPDIR/pid" ]
  ! kill -0 "$(cat "$BATS_TEST_TMPDIR/pid")" 2>/dev/null
}

@test "run_with_timeout returns 124 without running the command if mktemp fails" {
  mktemp() { return 1; }
  run run_with_timeout 1 touch "$BATS_TEST_TMPDIR/ran"
  [ "$status" -eq 124 ]
  [ ! -e "$BATS_TEST_TMPDIR/ran" ]
}

@test "run_with_timeout preserves stdout and status on ordinary failure" {
  run run_with_timeout 1 bash -c 'echo result; exit 42'
  [ "$status" -eq 42 ]
  [ "$output" = result ]
}
