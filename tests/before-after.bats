#!/usr/bin/env bats
# docs/before-after.md shows every picture that scripts/before-after.py draws.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  scenes="$(sed -nE 's/^    "([a-z]+)": \(.*/\1/p' "$REPO_ROOT/scripts/before-after.py")"
}

@test "before-after: every scene has a picture that the page shows" {
  [ "$(wc -w <<<"$scenes")" -ge 6 ]
  for scene in $scenes; do
    [ -s "$REPO_ROOT/docs/images/$scene-before-after.svg" ]
    grep -qF "(images/$scene-before-after.svg)" "$REPO_ROOT/docs/before-after.md"
  done
}

@test "before-after: every picture belongs to a scene" {
  for picture in "$REPO_ROOT"/docs/images/*-before-after.svg; do
    scene="$(basename "$picture" -before-after.svg)"
    grep -qx "$scene" <<<"$scenes"
  done
}

@test "before-after: no picture shows a home folder path" {
  run grep -lE '/(Users|home)/' "$REPO_ROOT"/docs/images/*-before-after.svg
  [ "$status" -eq 1 ]
}

@test "before-after: an unknown scene is refused by name" {
  run python3 "$REPO_ROOT/scripts/before-after.py" nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown scene nope; choose from prompt"* ]]
}
