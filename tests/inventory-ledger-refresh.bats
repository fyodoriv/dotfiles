#!/usr/bin/env bats
# scripts/inventory-ledger-refresh.sh: commits only the generated ledgers,
# including the review JSON that both TSVs pin in the same pass.

SCRIPT="$BATS_TEST_DIRNAME/../scripts/inventory-ledger-refresh.sh"

setup() {
  REPO="$BATS_TEST_TMPDIR/repo"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  git init -q "$REPO"
  mkdir -p "$REPO/rust/migration-inventory" "$REPO/tests/fixtures/migration-receipts"
  echo old > "$REPO/rust/migration-inventory/inventory.tsv"
  echo old > "$REPO/rust/migration-inventory/observations.tsv"
  echo old > "$REPO/tests/fixtures/migration-receipts/rust-embedded-discovery-review.json"
  git -C "$REPO" add -- rust/migration-inventory/{inventory,observations}.tsv tests/fixtures/migration-receipts/rust-embedded-discovery-review.json
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm init
  git -C "$REPO" config user.name t
  git -C "$REPO" config user.email t@example.com
  GEN="$BATS_TEST_TMPDIR/gen"
  export INVENTORY_LEDGER_CMD="$GEN"
}

fake_generator() {
  printf '#!/bin/bash\n%s\n' "$1" > "$GEN"
  chmod +x "$GEN"
}

@test "current ledgers make no commit" {
  fake_generator 'true'
  cd "$REPO"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"current after 0 commit(s)"* ]]
  [ "$(git rev-list --count HEAD)" -eq 1 ]
}

@test "one generator pass pins the committed review in both ledgers" {
  cd "$REPO"
  local review=tests/fixtures/migration-receipts/rust-embedded-discovery-review.json
  # No shell sources in this fixture. Satisfy the scanner prerequisites.
  mkdir -p scripts rust/migration-inventory/target/release
  cp "$BATS_TEST_DIRNAME/../scripts/inventory-ledger.py" scripts/
  touch rust/migration-inventory/target/release/migration-check scripts/shfmt
  chmod +x scripts/shfmt
  export PATH="$REPO/scripts:$PATH"
  for name in shell-cold-boundary shell-tooling-boundary setup-service-boundary plugin-workspace-boundary safety-boundary; do
    echo '{"entries":[]}' > "tests/fixtures/migration-receipts/rust-$name-review.json"
  done
  git add -- scripts tests/fixtures/migration-receipts rust/migration-inventory/target/release/migration-check
  git commit -qm fixture

  printf '#!/bin/bash\necho "$1" >> "$BATS_TEST_TMPDIR/calls"\nexec python3 scripts/inventory-ledger.py "$@"\n' > "$GEN"
  chmod +x "$GEN"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"current after 1 commit(s)"* ]]
  [ "$(cat "$BATS_TEST_TMPDIR/calls")" = --write ]
  [ "$(git rev-list --count HEAD)" -eq 3 ]
  local oid
  oid=$(git rev-parse "HEAD:$review")
  [ "$(awk -v p="$review" '$2 == p {print $4}' rust/migration-inventory/inventory.tsv)" = "$oid" ]
  [ "$(awk -v p="$review" '$2 == p {print $3}' rust/migration-inventory/observations.tsv)" = "$oid" ]
  python3 scripts/inventory-ledger.py --check
}

@test "a change to any other file is refused and not committed" {
  fake_generator 'echo x > README.md; echo new > rust/migration-inventory/inventory.tsv'
  cd "$REPO"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing to commit"*"README.md"* ]]
  [ "$(git rev-list --count HEAD)" -eq 1 ]
}

@test "a stale review pin stops the commit" {
  fake_generator 'echo new > tests/fixtures/migration-receipts/rust-embedded-discovery-review.json'
  cd "$REPO"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"do not pin the staged review"* ]]
  [ "$(git rev-list --count HEAD)" -eq 1 ]
}

@test "a failed generator leaves the ledgers uncommitted" {
  fake_generator 'echo new > rust/migration-inventory/inventory.tsv; exit 1'
  cd "$REPO"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [ "$(git rev-list --count HEAD)" -eq 1 ]
}

@test "a hand-kept pin moves with an unchanged program and stays for a changed one" {
  cd "$REPO"
  local receipts=tests/fixtures/migration-receipts
  local review=$receipts/rust-safety-boundary-review.json
  mkdir -p scripts lib rust/migration-inventory/target/release
  cp "$BATS_TEST_DIRNAME/../scripts/inventory-ledger.py" scripts/
  printf '#!/bin/sh\necho "{\\"findings\\": []}"\n' > rust/migration-inventory/target/release/migration-check
  touch scripts/shfmt
  chmod +x rust/migration-inventory/target/release/migration-check scripts/shfmt
  export PATH="$REPO/scripts:$PATH"
  for name in shell-cold-boundary shell-tooling-boundary setup-service-boundary plugin-workspace-boundary; do
    echo '{"entries":[]}' > "$receipts/rust-$name-review.json"
  done
  printf "jq '.a' one\n" > lib/x.sh
  printf '{"entries":[{"path":"lib/x.sh","source_object":"%s","language":"jq","start":4,"end":6,"owner":"dotfiles","caller":"cli","state":"exception","reason":"Recorded exception."}]}\n' \
    "$(git hash-object lib/x.sh)" > "$review"
  git add -- scripts lib "$receipts" rust/migration-inventory/target/release/migration-check
  git commit -qm fixture
  printf '#!/bin/bash\nexec python3 scripts/inventory-ledger.py "$@"\n' > "$GEN"
  chmod +x "$GEN"

  printf "# moved down\njq '.a' one\n" > lib/x.sh
  git commit -qm move -- lib/x.sh
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q '"start": 17' "$review"
  grep -q "$(git rev-parse HEAD:lib/x.sh)" "$review"
  python3 scripts/inventory-ledger.py --check

  local pinned
  pinned=$(git rev-parse HEAD:lib/x.sh)
  printf "# moved down\njq '.ab' one\n" > lib/x.sh
  git commit -qm change -- lib/x.sh
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q "$pinned" "$review"
}
