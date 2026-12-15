#!/usr/bin/env bats

@test "host-load source declarations match pinned sources" {
  run python3 "$BATS_TEST_DIRNAME/host-load-relationships-test.py"
  [ "$status" -eq 0 ]
  run python3 "$BATS_TEST_DIRNAME/../tests/fixtures/migration-receipts/host-load-relationships.py" --check
  [ "$status" -eq 0 ]
}
