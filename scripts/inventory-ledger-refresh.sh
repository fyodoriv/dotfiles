#!/bin/bash
# Regenerate the Rust inventory ledgers and commit them. Two callers:
# .github/workflows/inventory-ledger-refresh.yml (daily, pushes the commit) and
# .github/workflows/migration-inventory.yml (in its own checkout, never pushes).
# Pushing is left to the caller.
#
# The generator hashes the new reviews before rendering either ledger. It also
# moves the pins of hand-kept boundary reviews, so it needs full Git history.
# Refuse to commit unrelated changes.
# INVENTORY_LEDGER_CMD overrides the generator (tests).
set -euo pipefail

GENERATOR=${INVENTORY_LEDGER_CMD:-python3 scripts/inventory-ledger.py}
inventory=rust/migration-inventory/inventory.tsv
observations=rust/migration-inventory/observations.tsv
receipts=tests/fixtures/migration-receipts
review=$receipts/rust-embedded-discovery-review.json
pinned="$receipts/rust-shell-cold-boundary-review.json
$receipts/rust-shell-tooling-boundary-review.json
$receipts/rust-setup-service-boundary-review.json
$receipts/rust-plugin-workspace-boundary-review.json
$receipts/rust-safety-boundary-review.json"
ALLOWED="$inventory
$observations
$review
$pinned"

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
# Verify each staged review against both pins without another shell scan.
for file in $(printf '%s\n%s\n' "$review" "$changed" | grep '\.json$' | sort -u); do
  oid=$(git rev-parse ":$file")
  if [ "$(awk -F '\t' -v p="$file" '$1 == "file" && $2 == p {print $4}' "$inventory")" != "$oid" ] ||
    [ "$(awk -F '\t' -v p="$file" '$1 == "review" && $2 == p {print $3}' "$observations")" != "$oid" ]; then
    echo "inventory-ledger-refresh: ledgers do not pin the staged review $file" >&2
    exit 1
  fi
done
git commit -q -m "chore: refresh the Rust inventory ledgers"
echo "inventory-ledger-refresh: current after 1 commit(s)"
