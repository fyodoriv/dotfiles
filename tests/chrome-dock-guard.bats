#!/usr/bin/env bats
# Tests for the Chrome Dock guard: a hidden agent Chrome must never keep the
# user's Dock click.

load test_helper

GUARD_CMD="$BATS_TEST_DIRNAME/../bin/dotfiles-chrome-dock-guard"
PLIST_TMPL="$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.chrome-dock-guard.plist.tmpl"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

setup() {
  TEST_DIR="$(mktemp -d)"
  export ORIG_HOME="$HOME"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  export DOTFILES_CHROME_DOCK_GUARD_BIN="$TEST_DIR/chrome-dock-guard"
}

teardown() {
  export HOME="$ORIG_HOME"
  rm -rf "$TEST_DIR"
}

need_swiftc() {
  [[ "$OSTYPE" == darwin* ]] || skip "requires the macOS Swift SDK and AppKit"
  xcrun --find swiftc >/dev/null 2>&1 || skip "swiftc not installed"
}

cache_guard() {
  printf '%s\n' '#!/bin/bash' 'echo "cached $*"' > "$DOTFILES_CHROME_DOCK_GUARD_BIN"
  chmod +x "$DOTFILES_CHROME_DOCK_GUARD_BIN"
  echo stale > "$DOTFILES_CHROME_DOCK_GUARD_BIN.sha"
}

@test "LaunchAgent template runs the guard wrapper and restarts it on crash only" {
  [ -f "$PLIST_TMPL" ]
  grep -q '<string>com.dotfiles.chrome-dock-guard</string>' "$PLIST_TMPL"
  grep -q 'bin/dotfiles-chrome-dock-guard</string>' "$PLIST_TMPL"
  grep -q '<key>SuccessfulExit</key>' "$PLIST_TMPL"
  grep -q '<key>RunAtLoad</key>' "$PLIST_TMPL"
}

@test "wrapper skips cleanly with exit 0 when swiftc is missing" {
  DOTFILES_SWIFTC="$TEST_DIR/no-swiftc" run bash "$GUARD_CMD" --classify "$CHROME"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip"*"swiftc"* ]]
}

@test "wrapper ignores the swiftc stub when xcrun cannot find the compiler" {
  export PATH="$TEST_DIR:$PATH"
  unset DOTFILES_SWIFTC
  printf '%s\n' '#!/bin/bash' 'echo "$HOME"' > "$TEST_DIR/xcode-select"
  printf '%s\n' '#!/bin/bash' 'echo "$*" > "$HOME/probe"' 'exit 1' > "$TEST_DIR/xcrun"
  printf '%s\n' '#!/bin/bash' 'touch "$HOME/dialog"' 'exit 1' > "$TEST_DIR/swiftc"
  chmod +x "$TEST_DIR"/{xcode-select,xcrun,swiftc}

  run bash "$GUARD_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip"*"swiftc"* ]]
  [ "$(cat "$HOME/probe")" = "--find swiftc" ]
  [ ! -e "$HOME/dialog" ]

  cache_guard
  run bash "$GUARD_CMD" --classify "$CHROME"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cached --classify $CHROME" ]]
  [ "$(cat "$DOTFILES_CHROME_DOCK_GUARD_BIN.sha")" = stale ]
  [ ! -e "$HOME/dialog" ]
}

@test "wrapper runs the cached guard after a failed rebuild and retries next start" {
  cache_guard
  export DOTFILES_SWIFTC="$TEST_DIR/fail-swiftc"
  printf '%s\n' '#!/bin/bash' 'echo partial > "$3"' 'echo attempt >> "$HOME/builds"' 'exit 1' > "$DOTFILES_SWIFTC"
  chmod +x "$DOTFILES_SWIFTC"

  for attempt in 1 2; do
    run bash "$GUARD_CMD" --classify "$CHROME"
    [ "$status" -eq 0 ]
    [[ "$output" == *"build failed"*"cached --classify $CHROME" ]]
    [ "$(cat "$DOTFILES_CHROME_DOCK_GUARD_BIN.sha")" = stale ]
    [ ! -e "$DOTFILES_CHROME_DOCK_GUARD_BIN.tmp" ]
    [ "$(grep -c attempt "$HOME/builds")" -eq "$attempt" ]
  done
}

@test "classify: launchd agent Chromes are automation" {
  need_swiftc
  run bash "$GUARD_CMD" --classify "$CHROME" --remote-debugging-port=9223 --headless=new
  [ "$status" -eq 0 ]
  [ "$output" = "automation" ]
  run bash "$GUARD_CMD" --classify "$CHROME" --remote-debugging-pipe --user-data-dir=/tmp/x
  [ "$output" = "automation" ]
}

@test "classify: the user's own Chrome is user" {
  need_swiftc
  run bash "$GUARD_CMD" --classify "$CHROME"
  [ "$status" -eq 0 ]
  [ "$output" = "user" ]
  run bash "$GUARD_CMD" --classify "$CHROME" --profile-directory=Default
  [ "$output" = "user" ]
}

@test "wrapper caches the compiled binary and rebuilds when the source changes" {
  need_swiftc
  bash "$GUARD_CMD" --classify "$CHROME" >/dev/null
  [ -x "$DOTFILES_CHROME_DOCK_GUARD_BIN" ]
  first="$(stat -f %m "$DOTFILES_CHROME_DOCK_GUARD_BIN")"
  bash "$GUARD_CMD" --classify "$CHROME" >/dev/null
  [ "$(stat -f %m "$DOTFILES_CHROME_DOCK_GUARD_BIN")" = "$first" ]
  [ -f "$DOTFILES_CHROME_DOCK_GUARD_BIN.sha" ]
  echo stale > "$DOTFILES_CHROME_DOCK_GUARD_BIN.sha"
  bash "$GUARD_CMD" --classify "$CHROME" >/dev/null
  [ "$(cat "$DOTFILES_CHROME_DOCK_GUARD_BIN.sha")" != "stale" ]
}

@test "decide: a headless agent Chrome with no on-screen window hands focus off" {
  need_swiftc
  run bash "$GUARD_CMD" --decide 0 "$CHROME" --remote-debugging-port=9223 --headless=new
  [ "$status" -eq 0 ]
  [ "$output" = "hand-off" ]
}

@test "decide: a headed agent Chrome with a visible window keeps focus (#197)" {
  need_swiftc
  run bash "$GUARD_CMD" --decide 1 "$CHROME" --remote-debugging-port=9224
  [ "$status" -eq 0 ]
  [ "$output" = "keep" ]
}

@test "decide: the user's own Chrome always keeps focus" {
  need_swiftc
  run bash "$GUARD_CMD" --decide 0 "$CHROME"
  [ "$output" = "keep" ]
}

# --- #237: core option chrome.dock_guard ---

@test "chrome.dock_guard is a core boolean option that defaults to true" {
  run yq -r '.options["chrome.dock_guard"] | .type + " " + (.default | tostring)' \
    "$BATS_TEST_DIRNAME/../config/plugin-options.yaml"
  [ "$output" = "boolean true" ]
}

@test "chrome.dock_guard=false turns the guard off only with a headed purpose Chrome" {
  lib="$BATS_TEST_DIRNAME/../lib/chrome-purpose-options.sh"
  run bash -c "source '$lib'; chrome_dock_guard_enabled false true"
  [ "$status" -eq 1 ]
  run bash -c "source '$lib'; chrome_dock_guard_enabled false false"
  [ "$status" -eq 0 ]
  run bash -c "source '$lib'; chrome_dock_guard_enabled true true"
  [ "$status" -eq 0 ]
}

@test "apply skips (and removes) the guard LaunchAgent when the guard is off" {
  src="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  run bash -c "eval \"\$(sed -n '/^should_skip_agent() {/,/^}/p' '$src')\"; CHROME_DOCK_GUARD=false should_skip_agent chrome-dock-guard"
  [ "$status" -eq 0 ]
  run bash -c "eval \"\$(sed -n '/^should_skip_agent() {/,/^}/p' '$src')\"; CHROME_DOCK_GUARD=true should_skip_agent chrome-dock-guard"
  [ "$status" -eq 1 ]
  grep -q 'CHROME_DOCK_GUARD=' "$src"
}

@test "doctor skips the guard check when the guard is off" {
  # Core omits the entire module on a runner without agent-browser.
  export XDG_CONFIG_HOME="$HOME/.config"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  printf 'data:\n  profile: full\n' > "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  run env DOTFILES_CHROME_DOCK_GUARD=false DOTFILES_CHROME_PURPOSE_HEADED=true \
    "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module agent-browser --list
  [[ "$output" != *agent-browser.chrome_dock_guard* ]]
  run env DOTFILES_CHROME_DOCK_GUARD=false DOTFILES_CHROME_PURPOSE_HEADED=false \
    "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module agent-browser --list
  [[ "$output" == *agent-browser.chrome_dock_guard* ]]
}

# --- deaf watcher: started during login, it got no activation events for 2 days ---
# #1389: 11 false exit-75 restarts on 2026-12-20 crossed PR #320's >10/day pivot.
# Window-owner-only changes (Spaces, Cmd-`, minimize) never restart the guard;
# a windowless agent Chrome heals in place; a frontmost PID change with zero
# events (or a lost NSWorkspace frontmost app) restarts on the second sample.

@test "selfcheck: a windowless automation Chrome in front heals without a restart" {
  need_swiftc
  run bash "$GUARD_CMD" --selfcheck 1 0 895 895 895 0 0
  [ "$status" -eq 0 ]
  [ "$output" = "heal 0" ]
}

@test "selfcheck: window-owner-only changes (Spaces, Cmd-backtick, minimize) never restart" {
  need_swiftc
  run bash "$GUARD_CMD" --selfcheck 0 3 200 200 999 0 0
  [ "$status" -eq 0 ]
  [ "$output" = "ok 0" ]
  run bash "$GUARD_CMD" --selfcheck 0 3 200 200 999 0 1
  [ "$output" = "ok 0" ]
  run bash "$GUARD_CMD" --selfcheck 0 1 200 200 0 0 0
  [ "$output" = "ok 0" ]
  run bash "$GUARD_CMD" --selfcheck 0 1 0 0 0 0 0
  [ "$output" = "ok 0" ]
}

@test "selfcheck: a frontmost PID change with zero events restarts on the second sample" {
  need_swiftc
  run bash "$GUARD_CMD" --selfcheck 0 3 200 300 300 0 0
  [ "$status" -eq 0 ]
  [ "$output" = "ok 1" ]
  run bash "$GUARD_CMD" --selfcheck 0 3 200 300 300 0 1
  [ "$output" = "restart 2" ]
  run bash "$GUARD_CMD" --selfcheck 0 3 200 300 300 1 0
  [ "$output" = "ok 0" ]
}

@test "selfcheck: a lost NSWorkspace frontmost app with a real window owner restarts on the second sample" {
  need_swiftc
  run bash "$GUARD_CMD" --selfcheck 0 3 200 0 200 0 0
  [ "$status" -eq 0 ]
  [ "$output" = "ok 1" ]
  run bash "$GUARD_CMD" --selfcheck 0 3 200 0 200 0 1
  [ "$output" = "restart 2" ]
}

@test "selfcheck rejects bad arguments with exit 2" {
  need_swiftc
  run bash "$GUARD_CMD" --selfcheck maybe 0 200 300 300 0 0
  [ "$status" -eq 2 ]
  run bash "$GUARD_CMD" --selfcheck 1 0 895 895 895 0
  [ "$status" -eq 2 ]
}

@test "guard hands focus off without terminating or hiding any Chrome" {
  run grep -qE '\.terminate\(|\.forceTerminate\(|SIGKILL|pkill|kill\(' "$BATS_TEST_DIRNAME/../lib/chrome-dock-guard.swift"
  [ "$status" -eq 1 ]
}
