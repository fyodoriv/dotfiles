#!/usr/bin/env bats

setup() {
  cd "$BATS_TEST_DIRNAME/../docs/upstream-consolidation" || return 1
}

@test "osquery pilot accounts for every sampled predicate and evaluates synthetic SQL" {
  run python3 osquery-coverage.py --verify
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"total: 92/326 (28.2%)" ]]
}

@test "osquery coverage rejects a missing row instead of shrinking the denominator" {
  tail -n +2 osquery.tsv > "$BATS_TEST_TMPDIR/partial.tsv"
  run python3 osquery-coverage.py "$BATS_TEST_TMPDIR/partial.tsv"
  [ "$status" -ne 0 ]
  [[ "$output" == *"inventory mismatch"* ]]
}
