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

# A repo with one hand-pinned program: the word '.a' on the only line of lib/x.sh.
# The stub scanner reports each quoted jq word outside comments and heredocs.
pin_fixture() {
  cd "$REPO" || return 1
  receipts=tests/fixtures/migration-receipts
  review=$receipts/rust-safety-boundary-review.json
  mkdir -p scripts lib rust/migration-inventory/target/release
  cp "$BATS_TEST_DIRNAME/../scripts/inventory-ledger.py" scripts/
  cat > scripts/stub-scan.py <<'PY'
import json, re, sys
found, at, heredoc = [], 0, False
for line in open(sys.argv[1], "rb").read().splitlines(True):
    if heredoc:
        heredoc = line != b"EOF\n"
    elif line.startswith(b"cat <<EOF"):
        heredoc = True
    elif not line.startswith(b"#"):
        found += [{"kind": "embedded", "start": at + m.start(1), "end": at + m.end(1), "category": "jq"}
                  for m in re.finditer(rb"jq ('[^'\n]*')", line)]
    at += len(line)
print(json.dumps({"findings": found}))
PY
  printf '#!/bin/sh\nexec python3 scripts/stub-scan.py "$3"\n' > rust/migration-inventory/target/release/migration-check
  touch scripts/shfmt
  chmod +x rust/migration-inventory/target/release/migration-check scripts/shfmt
  export PATH="$REPO/scripts:$PATH"
  for name in shell-cold-boundary shell-tooling-boundary setup-service-boundary plugin-workspace-boundary; do
    echo '{"entries":[]}' > "$receipts/rust-$name-review.json"
  done
  printf "jq '.a' one\n" > lib/x.sh
  printf '{"entries":[{"path":"lib/x.sh","source_object":"%s","language":"jq","start":3,"end":7,"owner":"dotfiles","caller":"cli","state":"exception","reason":"Recorded exception."}]}\n' \
    "$(git hash-object -w lib/x.sh)" > "$review"
  git add -- scripts lib "$receipts" rust/migration-inventory/target/release/migration-check
  git commit -qm fixture
  printf '#!/bin/bash\nexec python3 scripts/inventory-ledger.py "$@"\n' > "$GEN"
  chmod +x "$GEN"
}

# $1: the new content of lib/x.sh. The refresh must leave the reviewed pin alone.
assert_pin_stays() {
  pin_fixture
  local pinned
  pinned=$(git rev-parse HEAD:lib/x.sh)
  printf '%s' "$1" > lib/x.sh
  git commit -qm change -- lib/x.sh
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q "$pinned" "$review" || { echo "the pin moved:"; cat "$review"; return 1; }
  [[ "$output" == *"kept the old pin: lib/x.sh"* ]] || { echo "$output"; return 1; }
}

@test "a hand-kept pin moves with an unchanged program" {
  pin_fixture
  printf "# moved down\njq '.a' one\n" > lib/x.sh
  git commit -qm move -- lib/x.sh
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q '"start": 16' "$review"
  grep -q "$(git rev-parse HEAD:lib/x.sh)" "$review"
  python3 scripts/inventory-ledger.py --check
}

@test "a hand-kept pin stays for a changed program" {
  assert_pin_stays $'jq \'.ab\' one\n'
}

@test "a hand-kept pin stays out of a commented-out old line" {
  assert_pin_stays $'# jq \'.a\' one\njq \'.changed\' one\n'
}

@test "a hand-kept pin stays when a command is added in front on its line" {
  assert_pin_stays $'other-command | jq \'.a\' one\n'
}

@test "a hand-kept pin stays when text is added behind the program" {
  assert_pin_stays $'jq \'.a\' one | tee out\n'
}

@test "a hand-kept pin stays when the previous line now continues into it" {
  assert_pin_stays $'other-command |\njq \'.a\' one\n'
}

@test "a hand-kept pin stays when the scanner no longer reports the program" {
  assert_pin_stays $'cat <<EOF\njq \'.a\' one\nEOF\n'
}

@test "a pinned object that is not in history keeps its pin and does not stop the refresh" {
  pin_fixture
  local missing=0123456789012345678901234567890123456789
  sed -i.bak "s/$(git rev-parse HEAD:lib/x.sh)/$missing/" "$review" && rm -f "$review.bak"
  git commit -qm missing -- "$review"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q "$missing" "$review"
  [[ "$output" == *"kept the old pin: lib/x.sh"* ]]
}
