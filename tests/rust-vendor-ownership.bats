#!/usr/bin/env bats

@test "vendored registry sources match the reviewed ownership and identities" {
  run python3 "$BATS_TEST_DIRNAME/../tests/fixtures/migration-receipts/rust-vendor-ownership-review.py" --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
