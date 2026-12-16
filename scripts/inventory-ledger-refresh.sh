#!/bin/bash
# Regenerate the Rust inventory ledgers and commit them, for the daily
# .github/workflows/inventory-ledger-refresh.yml job. Pushing is left to the
# caller.
#
# The generator hashes the new review before rendering either ledger.
# One scan produces all three files. Refuse to commit unrelated changes.
# INVENTORY_LEDGER_CMD overrides the generator (tests).
set -euo pipefail

GENERATOR=${INVENTORY_LEDGER_CMD:-python3 scripts/inventory-ledger.py}
inventory=rust/migration-inventory/inventory.tsv
observations=rust/migration-inventory/observations.tsv
review=tests/fixtures/migration-receipts/rust-embedded-discovery-review.json
ALLOWED="$inventory
$observations
$review"

$GENERATOR --write
changed=$(git status --porcelain --untracked-files=all | cut -c4-)
if [ -z "$changed" ]; then
  echo "inventory-ledger-refresh: current after 0 commit(s)"
  exit 0
fi
extra=$(printf '%s\n' "$changed" | grep -vxF "$ALLOWED" || true)
if [ -n "$extra" ]; then
  echo "inventory-ledger-refresh: refusing to commit files other than the ledgers:" >&2
  printf '%s\n' "$extra" >&2
  exit 1
fi
printf '%s\n' "$changed" | xargs git add --
# Verify the staged blob against both pins without another shell scan.
oid=$(git rev-parse ":$review")
if [ "$(awk -F '\t' -v p="$review" '$1 == "file" && $2 == p {print $4}' "$inventory")" != "$oid" ] ||
  [ "$(awk -F '\t' -v p="$review" '$1 == "review" && $2 == p {print $3}' "$observations")" != "$oid" ]; then
  echo "inventory-ledger-refresh: ledgers do not pin the staged review" >&2
  exit 1
fi
git commit -q -m "chore: refresh the Rust inventory ledgers"
echo "inventory-ledger-refresh: current after 1 commit(s)"
