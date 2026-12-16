#!/usr/bin/env bats
# Stale-symlink-after-relocation check — defends against the
# 2026-05-15 silent breakage when the dotfiles repo moved from
# `~/apps/dotfiles` to `~/apps/tooling/dotfiles`. Every chezmoi-managed
# symlink (~/.zshrc, ~/.gitconfig, ~/.zshenv, …) still pointed at the
# old gone path; doctor had no check that caught it.
#
# Exercise the production helper with a synthetic managed list.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  mkdir -p "$TEST_DIR/files"
  touch "$TEST_DIR/files/realfile"
  MANAGED_LIST="$TEST_DIR/managed.txt"

  # Load the helpers without querying the host's chezmoi configuration.
  chezmoi() { return 1; }
  check() { :; }
  check_advisory() { :; }
  LIST_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/chezmoi/doctor.sh"
}

check_inventory() {
  _chezmoi_managed="$(< "$MANAGED_LIST")"
  _chezmoi_broken_managed_symlinks
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "an empty inventory contains no broken links after profile validation" {
  : > "$MANAGED_LIST"
  check_inventory
}

@test "passes when all managed symlinks resolve to existing targets" {
  ln -s "$TEST_DIR/files/realfile" "$TEST_DIR/files/symlink-good-1"
  ln -s "$TEST_DIR/files/realfile" "$TEST_DIR/files/symlink-good-2"
  cat > "$MANAGED_LIST" <<EOF
$TEST_DIR/files/symlink-good-1
$TEST_DIR/files/symlink-good-2
EOF
  check_inventory
}

@test "fails when a managed symlink points to a non-existent target (relocation scenario)" {
  # Synthesize the exact 2026-05-15 breakage: a symlink at the home dir
  # pointing at an old dotfiles path that no longer exists.
  ln -s "$TEST_DIR/never-was/zshrc" "$TEST_DIR/files/symlink-broken"
  cat > "$MANAGED_LIST" <<EOF
$TEST_DIR/files/symlink-broken
EOF

  run check_inventory
  [ "$status" -ne 0 ]
  [[ "$output" == *"symlink-broken"* ]]
}

@test "fails and lists ALL broken symlinks when multiple are stale" {
  ln -s "$TEST_DIR/gone/a" "$TEST_DIR/files/sl-a"
  ln -s "$TEST_DIR/gone/b" "$TEST_DIR/files/sl-b"
  ln -s "$TEST_DIR/files/realfile" "$TEST_DIR/files/sl-ok"
  cat > "$MANAGED_LIST" <<EOF
$TEST_DIR/files/sl-a
$TEST_DIR/files/sl-b
$TEST_DIR/files/sl-ok
EOF

  run check_inventory
  [ "$status" -ne 0 ]
  # Both broken entries are listed
  [[ "$output" == *"sl-a"* ]]
  [[ "$output" == *"sl-b"* ]]
  # The healthy one is NOT in the broken list
  [[ "$output" != *"sl-ok"* ]]
}

@test "passes when a managed entry is not a symlink at all (regular file or dir)" {
  # chezmoi `managed --include=symlinks` should only emit symlinks, but
  # we defensively gate on `[ -L "$path" ]` in case the filter ever
  # widens or someone runs without --include=symlinks. Make sure a
  # regular file in the list doesn't trip a false positive.
  cat > "$MANAGED_LIST" <<EOF
$TEST_DIR/files/realfile
EOF
  check_inventory
}

@test "passes when chezmoi managed lists a path that doesn't exist on disk at all" {
  # Defensive: if `chezmoi managed` lists something we haven't even
  # touched yet (race condition during sync), [ -L ] returns false and
  # the entry is correctly ignored — not a "broken symlink".
  cat > "$MANAGED_LIST" <<EOF
$TEST_DIR/files/never-created-on-disk
EOF
  check_inventory
}
