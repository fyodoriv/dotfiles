#!/usr/bin/env bats

@test "app-priority tests read private config and leave inherited config untouched" {
  local scratch="$BATS_TEST_TMPDIR/isolation"
  local bats_bin="$BATS_ROOT/bin/bats"
  local native_case="app-priority passes the config environment to the verified executable"
  [[ "$bats_bin" = /* ]]
  [ -x "$bats_bin" ]
  local child_path="$(dirname "$bats_bin"):/usr/bin:/bin:/usr/sbin:/sbin"
  mkdir -p "$scratch/home" "$scratch/xdg/dotfiles" "$scratch/tmp"
  printf 'fixture-canary\n' > "$scratch/expected"
  cp "$scratch/expected" "$scratch/xdg/dotfiles/priority-apps.txt"

  run env -i HOME="$scratch/home" XDG_CONFIG_HOME="$scratch/xdg" TMPDIR="$scratch/tmp" PATH="$child_path" \
    "$bats_bin" -f '^no such app-priority test$' "$BATS_TEST_DIRNAME/app-priority.bats"
  [ "$status" -ne 0 ]
  [[ "$output" != *"ok 1 $native_case"* ]]

  run env -i HOME="$scratch/home" XDG_CONFIG_HOME="$scratch/xdg" TMPDIR="$scratch/tmp" PATH="$child_path" \
    "$bats_bin" -f "^$native_case$" "$BATS_TEST_DIRNAME/app-priority.bats"
  # The native fixture must read XDGApp, never fixture-canary.
  printf '%s\n' "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == $'1..1\nok 1 '"$native_case" ]]
  cmp "$scratch/expected" "$scratch/xdg/dotfiles/priority-apps.txt"
}
