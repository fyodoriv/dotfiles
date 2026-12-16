#!/usr/bin/env bats

@test "consolidation reports keep the research totals with no files checked out" {
  local root="$BATS_TEST_DIRNAME/.."
  git clone --quiet --shared --no-checkout "$root" "$BATS_TEST_TMPDIR/research"
  cd "$BATS_TEST_TMPDIR/research"

  run python3 "$root/docs/upstream-consolidation/retire_map.py"
  [ "$status" -eq 0 ]
  [[ "$output" == *"plan B: removed 5792 (10.9%), net 4817 lines = 9.0% of 53377"* ]]
  [[ "$output" == *"plan A: removed 8283 (15.5%), net 7008 lines = 13.1% of 53377"* ]]

  run python3 "$root/docs/upstream-consolidation/churn.py"
  [ "$status" -eq 0 ]
  [[ "$output" == *"scope cut  files= 30 lines=  6602 (12.4%) commits=  44 "* ]]
}
