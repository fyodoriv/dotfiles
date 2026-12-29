#!/bin/bash
# Build and test Rust when its source differs from the current base.
set -euo pipefail
base="$(git merge-base HEAD "${BATS_AFFECTED_BASE:-origin/feat/chezmoi}" 2>/dev/null || true)"
route_paths=(tests/fixtures/migration-receipts/heavy-run-managed-routes.tsv scripts/rust-affected.sh tests/fixtures/queue-privacy-cutover)
if [ -z "$base" ] || [ -n "$(git diff --name-only "$base" -- "${route_paths[@]}"; git ls-files --others --exclude-standard -- "${route_paths[@]}")" ]; then
  # Keep build output out of the fixture tree. The ledger refresh rejects unrelated files.
  ./bin/heavy-run cargo test --locked --offline --manifest-path tests/fixtures/queue-privacy-cutover/Cargo.toml \
    --target-dir rust/queue-privacy-cutover/target \
    --test route_inventory --test route_staging
fi
changed=""
if [ -n "$base" ]; then
  changed="$(git diff --name-only "$base" -- rust/; git ls-files --others --exclude-standard -- rust/)"
  if [ -z "$changed" ]; then exit 0; fi
fi
cd rust
../bin/heavy-run cargo test --locked --offline --manifest-path app-priority/Cargo.toml
../bin/heavy-run cargo build --locked --offline --release --manifest-path app-priority/Cargo.toml
../bin/heavy-run cargo test --locked --offline --manifest-path hook-status/Cargo.toml
../bin/heavy-run cargo build --locked --offline --release --manifest-path hook-status/Cargo.toml

if [ -z "$base" ] || [[ "$changed" == *rust/migration-inventory/* ]]; then
  (cd migration-inventory && ../../bin/heavy-run cargo build --locked --offline --release)
  # The ledger tests compare against HEAD. Refresh only in the disposable
  # Linux checkout, as in migration-inventory.yml. The refresh commits locally.
  if [ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_OS:-}" = Linux ]; then
    (cd .. && bash scripts/inventory-ledger-refresh.sh)
  fi
  (cd migration-inventory && ../../bin/heavy-run cargo test --locked --offline)
fi
