#!/usr/bin/env bats
# `dotfiles apply` rebuilds the opt-in native app-priority when its source changes.
# shellcheck disable=SC2016  # fake installers expand $1 when they run

ROOT="$BATS_TEST_DIRNAME/.."
SCRIPT="$ROOT/.chezmoiscripts/run_after_app-priority-native.sh.tmpl"

setup() {
  SRC="$BATS_TEST_TMPDIR/src"
  DATA="$BATS_TEST_TMPDIR/data"
  NATIVE="$DATA/dotfiles/native/app-priority"
  mkdir -p "$SRC/bin" "$SRC/lib" "$NATIVE"
  cp "$ROOT/lib/app-priority-build.sh" "$SRC/lib/"
  sed -e "s|{{ .chezmoi.sourceDir }}|$SRC|g" -e 's/{{[^}]*}}/H/g' "$SCRIPT" > "$BATS_TEST_TMPDIR/refresh.sh"
}

fake_installer() {
  printf '#!/bin/bash\n%s\n' "$1" > "$SRC/bin/app-priority-native"
}

refresh() {
  XDG_DATA_HOME="$DATA" DOTFILES_NATIVE_BUILD_MAX_WAIT="${1:-30}" run bash "$BATS_TEST_TMPDIR/refresh.sh"
}

priority_doctor() {
  printf '#!/bin/bash\necho com.dotfiles.app-priority\n' > "$SRC/bin/launchctl"
  chmod +x "$SRC/bin/launchctl"
  run env -u DOTFILES_REPOS_DIR PATH="$SRC/bin:$PATH" \
    HOME="$BATS_TEST_TMPDIR/home" XDG_DATA_HOME="$DATA" DOTFILES_CI=false \
    DOTFILES_LOCK="$BATS_TEST_TMPDIR/doctor.lock" bash "$ROOT/bin/dotfiles-doctor" --module workflow --json
  # Other workflow checks can fail in the empty home.
  [[ "$status" -eq 0 || "$status" -eq 1 ]]
  jq -e 'type == "array"' <<< "$output" >/dev/null
}

@test "workflow doctor reports failed first setup without another build on apply" {
  mkdir -p "$BATS_TEST_TMPDIR/home/Library/LaunchAgents"
  touch "$BATS_TEST_TMPDIR/home/Library/LaunchAgents/com.dotfiles.app-priority.plist"
  fake_installer 'echo "$1" >> "$XDG_DATA_HOME/attempts"; exit 1'
  XDG_DATA_HOME="$DATA" run bash "$SRC/bin/app-priority-native" ensure
  [ "$status" -eq 1 ]
  refresh
  [ "$status" -eq 0 ]
  refresh
  [ "$status" -eq 0 ]
  priority_doctor
  [ "$(cat "$DATA/attempts")" = ensure ]
  jq -e '[.[] | select(.id == "workflow.app_priority_native")] |
    length == 1 and .[0].status == "warn" and .[0].fix == "dotfiles priority-native install"' <<< "$output"
}

@test "workflow doctor respects undeployed, disabled and installed App Priority" {
  local agents="$BATS_TEST_TMPDIR/home/Library/LaunchAgents"
  mkdir -p "$agents"
  priority_doctor
  jq -e 'all(.[]; .id != "workflow.app_priority_native")' <<< "$output"
  touch "$agents/com.dotfiles.app-priority.plist" "$NATIVE/disabled"
  priority_doctor
  jq -e '.[] | select(.id == "workflow.app_priority_native" and .status == "pass")' <<< "$output"
  mv "$NATIVE/disabled" "$NATIVE/app-priority-x"
  chmod +x "$NATIVE/app-priority-x"
  ln -s app-priority-x "$NATIVE/current"
  priority_doctor
  jq -e '.[] | select(.id == "workflow.app_priority_native" and .status == "pass")' <<< "$output"
}

@test "the apply script hashes every app-priority crate file" {
  local f rel
  while IFS= read -r f; do
    rel="${f#"$ROOT"/}"
    grep -qF "include \"$rel\" | sha256sum" "$ROOT/.chezmoitemplates/app-priority-source-hash" || { echo "not hashed: $rel"; return 1; }
  done < <(git -C "$ROOT" ls-files --full-name rust/.cargo rust/app-priority \
    | grep -v '/\.gitignore$' | sed "s|^|$ROOT/|")
}

@test "the apply script does nothing on a Mac without the native install" {
  fake_installer 'echo "ran $1"'
  refresh
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a good rebuild records the source hash and the next apply skips it" {
  fake_installer 'echo "ran $1"; printf "%s\n" "$2" > "$XDG_DATA_HOME/dotfiles/native/app-priority/source-hash"'
  ln -s app-priority-x "$NATIVE/current"
  refresh
  [ "$status" -eq 0 ]
  [[ "$output" == *"ran refresh"* ]]
  [ -f "$NATIVE/source-hash" ]
  refresh
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a failed rebuild keeps apply going and is retried on the next apply" {
  fake_installer 'echo "ran $1"; exit 1'
  ln -s app-priority-x "$NATIVE/current"
  refresh
  [ "$status" -eq 0 ]
  [[ "$output" == *"rebuild failed; the previous build stays active"* ]]
  [[ "$output" == *"dotfiles priority-native install"* ]]
  [ ! -f "$NATIVE/source-hash" ]
  refresh
  [[ "$output" == *"ran refresh"* ]]
}

@test "a build stuck waiting for a slot stops after the time limit" {
  # The child sleep keeps the output pipe open, so a fast return proves the
  # whole process group stopped.
  fake_installer 'sleep 30 & wait'
  ln -s app-priority-x "$NATIVE/current"
  local start=$SECONDS
  refresh 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"timed out after 1s"* ]]
  [ ! -f "$NATIVE/source-hash" ]
  [ $((SECONDS - start)) -lt 15 ]
}

@test "a build that ignores TERM is forced to stop" {
  fake_installer 'trap "" TERM; sleep 30 & wait'
  ln -s app-priority-x "$NATIVE/current"
  local start=$SECONDS
  refresh 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"timed out after 1s"* ]]
  [ $((SECONDS - start)) -lt 15 ]
}
