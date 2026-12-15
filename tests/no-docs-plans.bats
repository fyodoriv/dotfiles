#!/usr/bin/env bats
# Guard: plans and predictions live in the issue or PR body, not in files
# (#987). Old plans stay in git history; the migration receipts moved to
# tests/fixtures/migration-receipts/.

REPO="$BATS_TEST_DIRNAME/.."

@test "dotfiles tracks no files in docs/plans" {
  run git -C "$REPO" ls-files -- docs/plans
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "plan files are back; put them in the issue or PR body:"; echo "$output"; return 1; }
}
