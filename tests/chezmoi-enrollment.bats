#!/usr/bin/env bats

@test "US03: chezmoi add and forget leave an independent regular file" {
  local scratch target source
  scratch="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
  export HOME="$scratch/home"
  mkdir -p "$HOME" "$scratch/src"
  : > "$scratch/chezmoi.toml"
  local -a cmd=(chezmoi --config "$scratch/chezmoi.toml" --no-tty
    --persistent-state "$scratch/state.boltdb" --source "$scratch/src" --destination "$HOME")
  target="$HOME/.toolrc"
  source="$scratch/src/dot_toolrc"
  printf 'original\n' > "$target"
  "${cmd[@]}" add "$target"
  [ -f "$source" ]
  [ ! -L "$source" ]
  [ ! -L "$target" ]
  printf 'edited\n' > "$target"
  [ "$(cat "$source")" = original ]
  "${cmd[@]}" forget --force "$target"
  [ ! -e "$source" ]
  [ -f "$target" ]
  [ ! -L "$target" ]
  [ "$(cat "$target")" = edited ]
}
