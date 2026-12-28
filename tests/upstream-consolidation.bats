#!/usr/bin/env bats

@test "consolidation reports keep the research totals with no files checked out" {
  local root="$BATS_TEST_DIRNAME/.."
  git clone --quiet --shared --no-checkout "$root" "$BATS_TEST_TMPDIR/research"
  cd "$BATS_TEST_TMPDIR/research"

  run python3 "$root/docs/upstream-consolidation/retire_map.py"
  [ "$status" -eq 0 ]
  [[ "$output" == *"plan B: removed 3929 (7.4%), net 3384 lines = 6.3% of 53377"* ]]
  [[ "$output" == *"plan A: removed 6420 (12.0%), net 5575 lines = 10.4% of 53377"* ]]

  run python3 "$root/docs/upstream-consolidation/churn.py"
  [ "$status" -eq 0 ]
  [[ "$output" == *"plan B     files= 29 lines=  3929 ( 7.4%) commits=  60 "* ]]
  [[ "$output" == *"plan A     files= 46 lines=  6420 (12.0%) commits= 110 "* ]]
  [[ "$output" == *"scope cut  files= 30 lines=  6602 (12.4%) commits=  44 "* ]]
}
