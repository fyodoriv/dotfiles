#!/usr/bin/env bats
# Tests for bin/cleanup — is_safe_path logic, dry-run mode, safe path rejection.

load test_helper
load log-trim

SCRIPT="$BATS_TEST_DIRNAME/../bin/cleanup"

# Source lib/colors.sh for color variables used by cleanup
setup() {
  # /tmp is a cleanup target. A Linux fixture HOME there is safe by definition.
  if [[ "$OSTYPE" == linux* ]]; then
    TEST_DIR="$(mktemp -d /var/tmp/cleanup-home.XXXXXX)"
  else
    TEST_DIR="$(mktemp -d)"
  fi
  TEST_HOME="$TEST_DIR/home"
  mkdir -p "$TEST_HOME"
  export HOME="$TEST_HOME"

  # Source colors so SAFE_CLEANUP_PARENTS resolves correctly
  source "$BATS_TEST_DIRNAME/../lib/colors.sh"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# Source the cleanup script so tests exercise the real guard implementation.
_load_is_safe_path() {
  # shellcheck source=../bin/cleanup
  source "$SCRIPT"
}

# ── is_safe_path accepts known safe paths ─────────────────────────

load spaced_home

@test "cleanup removes old node cache and logs in a spaced home" {
  local base="$TEST_DIR/shared accounts" tools="$TEST_DIR/bin" tool
  mkdir -p "$tools" "$base/.cache/node-compile/old" "$base/Library/Logs"
  cp "$SCRIPT" "$tools/cleanup"
  ln -s "$BATS_TEST_DIRNAME/../lib" "$TEST_DIR/lib"
  ln -s /usr/bin/true "$tools/agent-scratch-prune"
  for tool in bash dirname fd du cut rm; do
    ln -s "$(command -v "$tool")" "$tools/$tool"
  done
  touch -t 202001010000 "$base/.cache/node-compile/old" "$base/Library/Logs/old.log"
  touch "$base/Library/Logs/recent.log"
  cd /
  run_in_spaced_home "$TEST_DIR" env PATH="$tools" "$tools/cleanup"
  [ "$status" -eq 0 ]
  [ ! -d "$base/.cache/node-compile/old" ]
  [ ! -f "$base/Library/Logs/old.log" ]
  [ -f "$base/Library/Logs/recent.log" ]
}

@test "cleanup fails when Node cache or user log removal fails (#1756)" {
  local tools="$TEST_DIR/bin" tool
  mkdir -p "$tools" "$HOME/.cache/node-compile" "$HOME/Library/Logs"
  cp "$SCRIPT" "$tools/cleanup"
  ln -s "$BATS_TEST_DIRNAME/../lib" "$TEST_DIR/lib"
  ln -s /usr/bin/true "$tools/agent-scratch-prune"
  for tool in bash dirname du cut; do
    ln -s "$(command -v "$tool")" "$tools/$tool"
  done
  ln -s /usr/bin/false "$tools/fd"
  run env PATH="$tools" DOTFILES_STATS_LOG=0 "$tools/cleanup"
  [[ "$output" == *"Node compile cache"*"permissions"*"User logs"*"retry cleanup"* ]]
  [[ "$output" != *"Cleanup complete"* ]]
  [ "$status" -eq 1 ]
}

@test "cleanup reports failed Gradle removal and keeps cleaning (#1756)" {
  local tools="$TEST_DIR/bin" tool
  mkdir -p "$tools" "$HOME/.gradle/daemon" "$HOME/Library/Developer/Xcode/DerivedData"
  touch "$HOME/.gradle/daemon/log"
  cp "$SCRIPT" "$tools/cleanup"
  ln -s "$BATS_TEST_DIRNAME/../lib" "$TEST_DIR/lib"
  ln -s /usr/bin/true "$tools/agent-scratch-prune"
  for tool in dirname du cut realpath; do
    ln -s "$(command -v "$tool")" "$tools/$tool"
  done
  printf '#!/bin/sh\ncase "$2" in */daemon) exit 1 ;; esac\nexec /bin/rm "$@"\n' > "$tools/rm"
  chmod +x "$tools/rm"
  run env PATH="$tools" DOTFILES_STATS_LOG=0 "$tools/cleanup"
  [ -f "$HOME/.gradle/daemon/log" ]
  [[ "$output" == *"Gradle daemon logs remain"*"permissions"*"retry cleanup"*"Cleaned Xcode derived data"* ]]
  [[ "$output" != *"Cleaned Gradle daemon logs"* && "$output" != *"Cleanup complete"* ]]
  [ "$status" -ne 0 ]
}

@test "is_safe_path accepts path under HOME/.npm" {
  _load_is_safe_path
  mkdir -p "$HOME/.npm/_cacache"
  is_safe_path "$HOME/.npm/_cacache"
}

@test "is_safe_path accepts path under HOME/.cache" {
  _load_is_safe_path
  mkdir -p "$HOME/.cache/something"
  is_safe_path "$HOME/.cache/something"
}

@test "is_safe_path accepts exact safelisted parent" {
  _load_is_safe_path
  mkdir -p "$HOME/.cache"
  is_safe_path "$HOME/.cache"
}

@test "is_safe_path accepts path under HOME/.gradle" {
  _load_is_safe_path
  mkdir -p "$HOME/.gradle/daemon"
  is_safe_path "$HOME/.gradle/daemon"
}

@test "is_safe_path accepts path under /tmp" {
  _load_is_safe_path
  local tmpdir
  tmpdir="$(mktemp -d /tmp/cleanup-test.XXXXXX)"
  is_safe_path "$tmpdir"
  rm -rf "$tmpdir"
}

@test "is_safe_path accepts path under HOME/Library/Caches" {
  _load_is_safe_path
  mkdir -p "$HOME/Library/Caches/JetBrains"
  is_safe_path "$HOME/Library/Caches/JetBrains"
}

# ── is_safe_path rejects unsafe paths ─────────────────────────────

@test "is_safe_path rejects HOME itself" {
  _load_is_safe_path
  ! is_safe_path "$HOME"
}

@test "is_safe_path rejects HOME/Documents" {
  _load_is_safe_path
  mkdir -p "$HOME/Documents"
  ! is_safe_path "$HOME/Documents"
}

@test "is_safe_path rejects root" {
  _load_is_safe_path
  ! is_safe_path "/"
}

@test "is_safe_path rejects empty string" {
  _load_is_safe_path
  ! is_safe_path ""
}

@test "is_safe_path rejects nonexistent path" {
  _load_is_safe_path
  ! is_safe_path "/nonexistent/path/that/does/not/exist"
}

@test "is_safe_path rejects sibling-prefix HOME cache path" {
  _load_is_safe_path
  mkdir -p "$HOME/.cache" "$HOME/.cache-evil"
  ! is_safe_path "$HOME/.cache-evil"
}

@test "is_safe_path rejects tmp-style sibling while accepting real child" {
  _load_is_safe_path
  mkdir -p "$TEST_DIR/tmp" "$TEST_DIR/tmp/child" "$TEST_DIR/tmpfoo"
  SAFE_CLEANUP_PARENTS=("$TEST_DIR/tmp")

  is_safe_path "$TEST_DIR/tmp/child"
  ! is_safe_path "$TEST_DIR/tmpfoo"
}

# ── is_safe_path handles path traversal ───────────────────────────

@test "is_safe_path rejects path traversal via .." {
  _load_is_safe_path
  mkdir -p "$HOME/Documents"
  ! is_safe_path "$HOME/.cache/../../Documents"
}

@test "clean refuses to delete sibling-prefix path" {
  _load_is_safe_path
  mkdir -p "$TEST_DIR/cache" "$TEST_DIR/cache-evil"
  SAFE_CLEANUP_PARENTS=("$TEST_DIR/cache")
  DRY_RUN=false
  cleaned_count=0

  run clean "cache sibling" "$TEST_DIR/cache-evil"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Refused to rm -rf"* ]]
  [ -d "$TEST_DIR/cache-evil" ]
}

# ── dry-run mode ─────────────────────────────────────────────────

@test "cleanup names missing fd and the recovery step for each affected folder" {
  local tools="$TEST_DIR/bin" tool dir
  mkdir -p "$tools"
  cp "$SCRIPT" "$tools/cleanup"
  ln -s "$BATS_TEST_DIRNAME/../lib" "$TEST_DIR/lib"
  ln -s /usr/bin/true "$tools/agent-scratch-prune"
  for tool in bash dirname du cut wc tr; do
    ln -s "$(command -v "$tool")" "$tools/$tool"
  done
  for dir in .cache/node-compile Library/Logs .dotfiles-snapshots; do
    mkdir -p "$HOME/$dir"
    run env PATH="$tools" DOTFILES_STATS_LOG=0 "$tools/cleanup"
    [[ "$output" == *"brew install fd"*"retry cleanup"* ]]
    [[ "$output" != *"Cleanup complete"* ]]
    [ "$status" -eq 1 ]
    rmdir "$HOME/$dir"
  done
}

@test "cleanup --dry-run does not delete anything" {
  mkdir -p "$HOME/.npm/_cacache/content"
  echo "test" > "$HOME/.npm/_cacache/content/file.txt"

  _load_is_safe_path
  DRY_RUN=true

  run clean "npm cache" "$HOME/.npm/_cacache"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]

  # File should still exist
  [ -f "$HOME/.npm/_cacache/content/file.txt" ]
}

@test "cleanup script exists and is executable" {
  [ -f "$SCRIPT" ]
  [ -x "$SCRIPT" ]
}

@test "cleanup script uses set -euo pipefail" {
  grep -q "set -euo pipefail" "$SCRIPT"
}

@test "cleanup script has is_safe_path function" {
  grep -q "is_safe_path()" "$SCRIPT"
}

@test "cleanup script supports --dry-run flag" {
  grep -q '\-\-dry-run' "$SCRIPT"
}

@test "cleanup --help shows usage and exits 0" {
  run bash "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"cleanup"* ]]
}

@test "cleanup sources lib/stats.sh for log_run" {
  grep -q 'lib/stats.sh' "$SCRIPT"
}

# ── Log rotation ─────────────────────────────────────────────────

@test "cleanup truncates logs over 1MB to last 1000 lines" {
  LOG_DIR="$HOME/.local/share/dotfiles/logs"
  mkdir -p "$LOG_DIR"

  # Create a log file > 1MB (~1.1MB)
  dd if=/dev/zero bs=1024 count=1100 2>/dev/null | tr '\0' 'a' | fold -w 99 | head -n 11000 | awk '{printf "line %05d: %s\n", NR, $0}' > "$LOG_DIR/big.log"

  local_size=$(wc -c < "$LOG_DIR/big.log" | tr -d ' ')
  [ "$local_size" -gt 1048576 ]

  # Run the log rotation logic inline (can't run full cleanup — needs brew etc.)
  DOTFILES_LOG_DIR="$LOG_DIR"
  MAX_LOG_BYTES=1048576
  KEEP_LINES=1000
  DRY_RUN=false
  cleaned_count=0

  for logfile in "$DOTFILES_LOG_DIR"/*.log; do
    [ -f "$logfile" ] || continue
    local_size=$(wc -c < "$logfile" | tr -d ' ')
    [ "$local_size" -le "$MAX_LOG_BYTES" ] && continue
    tail -n "$KEEP_LINES" "$logfile" > "$logfile.tmp" && mv "$logfile.tmp" "$logfile"
    cleaned_count=$((cleaned_count + 1))
  done

  # Should have exactly 1000 lines now
  [ "$(wc -l < "$LOG_DIR/big.log" | tr -d ' ')" -eq 1000 ]
  # Last line should be line 11000
  grep -q "line 11000" "$LOG_DIR/big.log"
  [ "$cleaned_count" -eq 1 ]
}

@test "cleanup log rotation skips logs under 1MB" {
  LOG_DIR="$HOME/.local/share/dotfiles/logs"
  mkdir -p "$LOG_DIR"

  echo "small log" > "$LOG_DIR/small.log"

  DOTFILES_LOG_DIR="$LOG_DIR"
  MAX_LOG_BYTES=1048576
  KEEP_LINES=1000
  cleaned_count=0

  for logfile in "$DOTFILES_LOG_DIR"/*.log; do
    [ -f "$logfile" ] || continue
    local_size=$(wc -c < "$logfile" | tr -d ' ')
    [ "$local_size" -le "$MAX_LOG_BYTES" ] && continue
    cleaned_count=$((cleaned_count + 1))
  done

  [ "$cleaned_count" -eq 0 ]
  [ "$(cat "$LOG_DIR/small.log")" = "small log" ]
}

@test "cleanup log rotation dry-run does not modify files" {
  LOG_DIR="$HOME/.local/share/dotfiles/logs"
  mkdir -p "$LOG_DIR"

  # Create a log > 1MB
  dd if=/dev/zero bs=1024 count=1100 2>/dev/null | tr '\0' 'a' > "$LOG_DIR/huge.log"
  original_size=$(wc -c < "$LOG_DIR/huge.log" | tr -d ' ')
  [ "$original_size" -gt 1048576 ]

  DRY_RUN=true
  DOTFILES_LOG_DIR="$LOG_DIR"
  MAX_LOG_BYTES=1048576
  KEEP_LINES=1000

  for logfile in "$DOTFILES_LOG_DIR"/*.log; do
    [ -f "$logfile" ] || continue
    local_size=$(wc -c < "$logfile" | tr -d ' ')
    [ "$local_size" -le "$MAX_LOG_BYTES" ] && continue
    if $DRY_RUN; then
      echo "[dry-run] Would truncate $(basename "$logfile")"
    fi
  done

  # File should be unchanged
  after_size=$(wc -c < "$LOG_DIR/huge.log" | tr -d ' ')
  [ "$after_size" -eq "$original_size" ]
}

@test "prune_old_dirs returns 0 when no candidate is old enough" {
  _load_is_safe_path
  DRY_RUN=false
  MIN_AGE_DAYS=30
  local snapshots="$HOME/.dotfiles-snapshots"
  for n in 01 02 03; do mkdir -p "$snapshots/2026101${n}_000000"; done

  run prune_old_dirs "snapshot(s)" "$snapshots" 1

  [ "$status" -eq 0 ]
  [ "$(ls "$snapshots" | wc -l | tr -d ' ')" -eq 3 ]
}

@test "cleanup output reaches the log after trimming" {
  mkdir -p "$TEST_DIR/bin"
  for tool in brew docker; do
    printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/bin/$tool"
    chmod +x "$TEST_DIR/bin/$tool"
  done
  export PATH="$TEST_DIR/bin:$PATH"
  check_log_trim cleanup "Cleaning dev environment" "$SCRIPT" --dry-run
}

# ── --caches: package managers only ───────────────────────────────

@test "--caches runs the package managers' own clean commands and nothing else" {
  mkdir -p "$TEST_DIR/stub" "$HOME/Library/Developer/Xcode/DerivedData" "$HOME/.gradle/daemon"
  local tool
  for tool in brew npm pnpm yarn uv; do
    printf '#!/bin/bash\necho "%s $*" >> "%s/calls"\n' "$tool" "$TEST_DIR" > "$TEST_DIR/stub/$tool"
  done
  chmod +x "$TEST_DIR/stub/"*
  PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT" --caches
  [ "$status" -eq 0 ]
  grep -Fx "brew cleanup --prune=all" "$TEST_DIR/calls"
  grep -Fx "npm cache clean --force" "$TEST_DIR/calls"
  grep -Fx "pnpm store prune" "$TEST_DIR/calls"
  grep -Fx "uv cache clean" "$TEST_DIR/calls"
  [ -d "$HOME/Library/Developer/Xcode/DerivedData" ]
  [ -d "$HOME/.gradle/daemon" ]
}

# Stubs for every package manager, each running the body in $1.
_stub_package_managers() {
  mkdir -p "$TEST_DIR/stub"
  local tool
  for tool in brew npm pnpm yarn uv; do
    printf '#!/bin/bash\n%s\n' "$1" > "$TEST_DIR/stub/$tool"
  done
  chmod +x "$TEST_DIR/stub/"*
}

@test "--caches reports a uv cache that a running uvx keeps locked" {
  _stub_package_managers "exit 0"
  printf '#!/bin/bash\necho "uv $*" >> "%s/calls"\nexit 2\n' "$TEST_DIR" > "$TEST_DIR/stub/uv"
  PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT" --caches
  [ "$status" -eq 0 ]
  grep -Fq "Skipped uv cache" <<< "$output"
  if grep -Fq "Cleaned uv cache" <<< "$output"; then false; fi
  # One attempt, and never a forced one.
  [ "$(cat "$TEST_DIR/calls")" = "uv cache clean" ]
}

@test "--caches leaves out a package manager that is not installed" {
  _stub_package_managers "exit 0"
  rm "$TEST_DIR/stub/yarn"
  PATH="$TEST_DIR/stub:/usr/bin:/bin" run "$SCRIPT" --caches
  [ "$status" -eq 0 ]
  if grep -Fq "Skipped Yarn cache" <<< "$output"; then false; fi
}

@test "--caches fails when no cache command worked" {
  _stub_package_managers "exit 1"
  PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT" --caches
  [ "$status" -ne 0 ]
}

@test "--caches stops a package manager that hangs" {
  _stub_package_managers "exit 0"
  printf '#!/bin/bash\nexec sleep 30\n' > "$TEST_DIR/stub/npm"
  local start=$SECONDS
  CLEANUP_CACHE_TIMEOUT=1 PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT" --caches
  [ "$status" -eq 0 ]
  [ $((SECONDS - start)) -lt 20 ]
}

@test "--caches goes on when a cache size cannot be read" {
  _stub_package_managers "exit 0"
  printf '#!/bin/bash\necho "$*" >> "%s/npm.log"\n' "$TEST_DIR" > "$TEST_DIR/stub/npm"
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/stub/du"
  chmod +x "$TEST_DIR/stub/du"
  mkdir -p "$HOME/.npm/_cacache"
  PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT" --caches
  [ "$status" -eq 0 ]
  grep -Fx "cache clean --force" "$TEST_DIR/npm.log"
}

@test "a Gradle cache with a file used this month stays, an idle one goes" {
  _load_is_safe_path
  local caches="$HOME/.gradle/caches"
  mkdir -p "$caches/modules-2/files/deep" "$caches/8.1/scripts"
  touch "$caches/modules-2/files/deep/dep.jar" "$caches/8.1/scripts/old.bin"
  find "$caches" -exec touch -t 202001010000 {} +
  # Only a file deep inside is new: the top folder keeps its old time.
  touch "$caches/modules-2/files/deep/dep.jar"
  DRY_RUN=false
  _stub_process_list 'echo idle'

  run clean_gradle_caches

  [ "$status" -eq 0 ]
  [ -f "$caches/modules-2/files/deep/dep.jar" ]
  [ ! -e "$caches/8.1" ]
}

_stub_process_list() {
  mkdir -p "$TEST_DIR/stub"
  printf '#!/bin/bash\n%s\n' "$1" > "$TEST_DIR/stub/ps"
  chmod +x "$TEST_DIR/stub/ps"
  export PATH="$TEST_DIR/stub:$PATH"
}

_idle_gradle_caches() {
  _load_is_safe_path
  caches="$HOME/.gradle/caches"
  local name
  for name in "$@"; do
    mkdir -p "$caches/$name"
    touch "$caches/$name/old.jar"
  done
  find "$caches" -exec touch -t 202001010000 {} +
  DRY_RUN=false
}

@test "Gradle caches stay while a Gradle daemon or build runs" {
  _idle_gradle_caches 8.1
  local command
  for command in 'java -cp x.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.1' \
    'java -Dorg.gradle.appname=gradlew -classpath w.jar org.gradle.wrapper.GradleWrapperMain build'; do
    _stub_process_list "echo '$command'"
    run clean_gradle_caches
    [ "$status" -eq 0 ]
    [ -f "$caches/8.1/old.jar" ]
  done
}

@test "Gradle caches stay when the process check fails" {
  _idle_gradle_caches 8.1
  _stub_process_list 'exit 1'
  run clean_gradle_caches
  [ "$status" -eq 0 ]
  [ -f "$caches/8.1/old.jar" ]
}

@test "the Gradle cache count holds only folders that are gone" {
  _idle_gradle_caches 8.1 8.2
  _stub_process_list 'echo idle'
  rm() { case "$*" in *caches/8.1) return 1 ;; *) command rm "$@" ;; esac; }
  run clean_gradle_caches
  unset -f rm
  [ "$status" -eq 0 ]
  [ -d "$caches/8.1" ]
  [ ! -e "$caches/8.2" ]
  [[ "$output" == *"Gradle caches remain"*"permissions"*"retry cleanup"* ]]
  [[ "$output" == *"Cleaned 1 Gradle cache"* ]]
}

# A full disk can fail a here-string. The check must not need one.
@test "the Gradle build check does not depend on grep" {
  _idle_gradle_caches 8.1
  _stub_process_list "echo 'java org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.1'"
  grep() { return 2; }
  run clean_gradle_caches
  unset -f grep
  [ "$status" -eq 0 ]
  [ -f "$caches/8.1/old.jar" ]
}

# ── Docker: nothing a person made is removed ──────────────────────

@test "cleanup removes only dangling images and old build cache from Docker" {
  _stub_package_managers "exit 0"
  printf '#!/bin/bash\n[ "$1" = info ] && exit 0\necho "$*" >> "%s/docker-calls"\n' "$TEST_DIR" > "$TEST_DIR/stub/docker"
  chmod +x "$TEST_DIR/stub/docker"
  PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT"
  [ "$status" -eq 0 ]
  # The exact calls: no system, container, network or volume command.
  diff <(printf '%s\n' "image prune -f" "builder prune -f --filter until=168h") "$TEST_DIR/docker-calls"
  grep -Fq "Cleaned Docker dangling images" <<< "$output"
  grep -Fq "Cleaned Docker build cache older than 7 days" <<< "$output"
}
