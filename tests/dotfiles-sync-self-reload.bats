#!/usr/bin/env bats
# A running dotfiles-sync must not unload its own LaunchAgent: launchd would
# kill the rest of the run. The reload is deferred and done once, afterwards.
# launchctl is always a stub; nothing here touches the real launchd.
# XPC_SERVICE_NAME (set by launchd) is not faked here: a made-up value makes
# macOS libxpc abort the process. The sync exports DOTFILES_RELOAD_SELF_LABEL
# for the same purpose, and the tests use that.

load test_helper

# These jobs skip while a real-time app runs (lib/realtime-hold.sh); keep
# them running here even when a game is open on this Mac.
export DOTFILES_REALTIME_HOLD=0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)"
SYNC_LABEL="com.dotfiles.dotfiles-sync"
LAUNCHAGENT_TMPL="$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME/Library/LaunchAgents" "$TEST_DIR/stubs"
  export DOTFILES_RELOAD_MARKER_DIR="$TEST_DIR/markers"
  export DOTFILES_LOCK="$TEST_DIR/dotfiles.lock"
  unset XPC_SERVICE_NAME DOTFILES_RELOAD_SELF_LABEL

  cat > "$TEST_DIR/stubs/launchctl" <<STUB
#!/bin/bash
echo "\$*" >> "$TEST_DIR/launchctl.log"
if [ "\${BOOTOUT_RACE:-}" = yes ]; then
  case "\$1" in
    bootout) touch "$TEST_DIR/unloading" ;;
    print)
      [ -e "$TEST_DIR/job-loaded" ] || exit 113
      if [ -e "$TEST_DIR/unloading" ]; then
        if [ -e "$TEST_DIR/first-poll" ]; then
          rm -f "$TEST_DIR/unloading" "$TEST_DIR/job-loaded"
          exit 113
        fi
        touch "$TEST_DIR/first-poll"
      fi
      ;;
    bootstrap)
      if [ -e "$TEST_DIR/unloading" ] || [ ! -e "$TEST_DIR/first-bootstrap" ]; then
        touch "$TEST_DIR/first-bootstrap"
        echo "Bootstrap failed: 5: Input/output error" >&2
        exit 5
      fi
      touch "$TEST_DIR/job-loaded"
      ;;
  esac
fi
if [ "\$1" = bootstrap ] && [ "\${FAIL_BOOTSTRAP:-}" = yes ]; then
  echo "Bootstrap failed: 5: Input/output error" >&2
  exit 5
fi
exit 0
STUB
  chmod +x "$TEST_DIR/stubs/launchctl"
  export PATH="$TEST_DIR/stubs:$PATH"

  # Source plist and the deployed copy that install_plist replaces.
  printf '%s\n' '<plist version="1.0"><dict><key>Label</key><string>com.dotfiles.dotfiles-sync</string></dict></plist>' > "$TEST_DIR/$SYNC_LABEL.plist"
  printf '%s\n' '<plist old/>' > "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist"
}

teardown() { rm -rf "$TEST_DIR"; }

# Script that runs the real install_plist from the lifecycle template.
write_install_script() {
  {
    echo 'set -euo pipefail'
    echo "source '$REPO_ROOT/lib/self-reload.sh'"
    echo "source '$REPO_ROOT/lib/launchagent-preferences.sh'"
    echo 'PROFILE=full; AUTO_UPGRADE=true; AUTO_SYNC=true; IS_ENTERPRISE=false; failed=0'
    sed -n '/^should_skip_agent()/,/^}/p' "$LAUNCHAGENT_TMPL"
    sed -n '/^install_plist()/,/^}/p' "$LAUNCHAGENT_TMPL"
    echo "install_plist '$TEST_DIR/$SYNC_LABEL.plist' '$SYNC_LABEL.plist' '$SYNC_LABEL' dotfiles-sync"
    sed -n '/^if \[ "\$failed" -eq 0 \]; then/,$p' "$LAUNCHAGENT_TMPL"
  } > "$TEST_DIR/install.sh"
}

count_log() {
  [ -f "$TEST_DIR/launchctl.log" ] || { echo 0; return; }
  grep -c -- "$1" "$TEST_DIR/launchctl.log" || true
}

@test "install_plist inside its own job (self label) defers instead of unloading" {
  write_install_script
  DOTFILES_RELOAD_SELF_LABEL="$SYNC_LABEL" run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ ! -s "$TEST_DIR/launchctl.log" ]
  [ -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "install_plist from another job replaces the job in the user GUI domain" {
  write_install_script
  DOTFILES_RELOAD_SELF_LABEL="com.dotfiles.dotfiles-doctor" run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ $SYNC_LABEL"* ]]
  [ "$(cat "$TEST_DIR/launchctl.log")" = "bootout gui/$UID/$SYNC_LABEL
bootstrap gui/$UID $HOME/Library/LaunchAgents/$SYNC_LABEL.plist" ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "install_plist counts bootstrap exit 5 and shows the error" {
  write_install_script
  FAIL_BOOTSTRAP=yes run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Bootstrap failed: 5"* ]]
  [[ "$output" == *"⚠ Could not load: $SYNC_LABEL"* ]]
  [[ "$output" == *"⚠ 1 LaunchAgent(s) need manual follow-up"* ]]
  [[ "$output" != *"✓"* ]]
}

@test "install_plist waits for bootout to settle and retries bootstrap error 5" {
  write_install_script
  touch "$TEST_DIR/job-loaded"
  BOOTOUT_RACE=yes run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ ! -e "$TEST_DIR/unloading" ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ "$(count_log '^bootstrap')" -eq 2 ]
}

@test "install_plist rejects invalid XML before replacing or stopping the job" {
  local dst="$HOME/Library/LaunchAgents/$SYNC_LABEL.plist"
  echo '<plist><dict>' > "$TEST_DIR/$SYNC_LABEL.plist"
  write_install_script
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"⚠ 1 LaunchAgent(s) need manual follow-up"* ]]
  [ "$(cat "$dst")" = '<plist old/>' ]
  [ ! -e "$dst.tmp" ]
  [ ! -s "$TEST_DIR/launchctl.log" ]
}

@test "install_plist from a manual apply defers while a sync run holds the lock" {
  write_install_script
  sleep 30 & sync_pid=$!
  printf '%s\n%s\n' "$sync_pid" sync > "$DOTFILES_LOCK"
  run bash "$TEST_DIR/install.sh"
  kill "$sync_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [ ! -s "$TEST_DIR/launchctl.log" ]
  [ -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
  cmp "$TEST_DIR/$SYNC_LABEL.plist" "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist"
}

@test "install_plist reloads at once when the sync lock owner is dead" {
  write_install_script
  bash -c 'exit 0' & dead_pid=$!
  wait "$dead_pid"
  printf '%s\n%s\n' "$dead_pid" sync > "$DOTFILES_LOCK"
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ "$(count_log '^bootstrap')" -eq 1 ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "install_plist reloads at once while a manual apply holds the lock" {
  write_install_script
  sleep 30 & apply_pid=$!
  printf '%s\n%s\n' "$apply_pid" apply > "$DOTFILES_LOCK"
  run bash "$TEST_DIR/install.sh"
  kill "$apply_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "reload --deferred reloads a marked job once, then does nothing" {
  mkdir -p "$DOTFILES_RELOAD_MARKER_DIR"
  : > "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL"
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) printf '%s\n' "$REPO_ROOT" ;;
  execute-template) echo "true false false full" ;;
esac
STUB
  chmod +x "$TEST_DIR/stubs/chezmoi"

  run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ "$(count_log '^bootstrap')" -eq 1 ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "two concurrent reload --deferred runs reload once" {
  mkdir -p "$DOTFILES_RELOAD_MARKER_DIR"
  : > "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL"
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) printf '%s\n' "$REPO_ROOT" ;;
  execute-template) echo "true false false full" ;;
esac
STUB
  chmod +x "$TEST_DIR/stubs/chezmoi"

  "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred >/dev/null 2>&1 &
  "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred >/dev/null 2>&1 &
  wait
  [ "$(count_log '^bootstrap')" -eq 1 ]
}

@test "reload --deferred is report-only outside the applied checkout" {
  mkdir -p "$DOTFILES_RELOAD_MARKER_DIR"
  : > "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL"
  printf '#!/bin/bash\necho /nowhere\n' > "$TEST_DIR/stubs/chezmoi"
  chmod +x "$TEST_DIR/stubs/chezmoi"
  run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  [ ! -s "$TEST_DIR/launchctl.log" ]
  [ -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

# End to end: a sync whose chezmoi apply asks to reload this same job.
@test "sync finishes its run, then starts exactly one follow-up reload" {
  local fx="$TEST_DIR/fx"
  git init --bare --quiet "$fx/remote.git"
  git init --quiet "$fx/dotfiles"
  mkdir -p "$fx/dotfiles/bin" "$fx/dotfiles/lib"
  for f in bin/dotfiles-sync; do cp "$REPO_ROOT/$f" "$fx/dotfiles/$f"; done
  for f in colors stats errors-log lock push-error-classify agentbrew-locate self-reload zshrc-appends apply-state realtime-hold default-branch; do
    cp "$REPO_ROOT/lib/$f.sh" "$fx/dotfiles/lib/$f.sh"
  done
  # Stub follow-up helper: records each call.
  cat > "$fx/dotfiles/bin/dotfiles-reload-launchagents" <<STUB
#!/bin/bash
echo "followup \$*" >> "$TEST_DIR/followup.log"
STUB
  chmod +x "$fx/dotfiles/bin/dotfiles-sync" "$fx/dotfiles/bin/dotfiles-reload-launchagents"
  git -C "$fx/dotfiles" add -A
  git -C "$fx/dotfiles" commit --no-verify -qm "chore: initial"
  git -C "$fx/dotfiles" remote add origin "$fx/remote.git"
  git -C "$fx/dotfiles" push -q -u origin "$(git -C "$fx/dotfiles" branch --show-current)" 2>/dev/null
  git -C "$fx/dotfiles" remote set-head origin "$(git -C "$fx/dotfiles" branch --show-current)"

  # Fake chezmoi: apply runs the real install_plist (twice) as the job itself.
  write_install_script
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
if [ "\${1:-}" = "apply" ]; then
  bash "$TEST_DIR/install.sh"
  bash "$TEST_DIR/install.sh"
  echo applied >> "$TEST_DIR/apply.log"
fi
STUB
  chmod +x "$TEST_DIR/stubs/chezmoi"

  run "$fx/dotfiles/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  # The current run finished: apply completed and the run was logged.
  [ "$(wc -l < "$TEST_DIR/apply.log" | tr -d ' ')" -eq 1 ]
  [[ "$output" == *"No changes"* ]]
  [ ! -s "$TEST_DIR/launchctl.log" ]

  for _ in $(seq 1 50); do [ -s "$TEST_DIR/followup.log" ] && break; sleep 0.1; done
  sleep 0.3
  [ "$(wc -l < "$TEST_DIR/followup.log" | tr -d ' ')" -eq 1 ]
  grep -q -- '--deferred' "$TEST_DIR/followup.log"
}

@test "sync without a reload request starts no follow-up" {
  local fx="$TEST_DIR/fx"
  git init --bare --quiet "$fx/remote.git"
  git init --quiet "$fx/dotfiles"
  mkdir -p "$fx/dotfiles/bin" "$fx/dotfiles/lib"
  cp "$REPO_ROOT/bin/dotfiles-sync" "$fx/dotfiles/bin/"
  for f in colors stats errors-log lock push-error-classify agentbrew-locate self-reload zshrc-appends apply-state realtime-hold default-branch; do
    cp "$REPO_ROOT/lib/$f.sh" "$fx/dotfiles/lib/$f.sh"
  done
  printf '#!/bin/bash\necho followup >> "%s/followup.log"\n' "$TEST_DIR" > "$fx/dotfiles/bin/dotfiles-reload-launchagents"
  chmod +x "$fx/dotfiles/bin/"*
  git -C "$fx/dotfiles" add -A
  git -C "$fx/dotfiles" commit --no-verify -qm "chore: initial"
  git -C "$fx/dotfiles" remote add origin "$fx/remote.git"
  git -C "$fx/dotfiles" push -q -u origin "$(git -C "$fx/dotfiles" branch --show-current)" 2>/dev/null
  git -C "$fx/dotfiles" remote set-head origin "$(git -C "$fx/dotfiles" branch --show-current)"
  run "$fx/dotfiles/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  sleep 0.5
  [ ! -e "$TEST_DIR/followup.log" ]
}

@test "deferred reload consumes retired and opted-out markers without bootstrapping" {
  mkdir -p "$DOTFILES_RELOAD_MARKER_DIR"
  local label
  for label in "$SYNC_LABEL" com.dotfiles.claude-remote-control; do
    : > "$DOTFILES_RELOAD_MARKER_DIR/$label"
    : > "$HOME/Library/LaunchAgents/$label.plist"
  done
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) echo "$REPO_ROOT" ;;
  execute-template) echo "false false false full" ;;
esac
STUB
  chmod +x "$TEST_DIR/stubs/chezmoi"
  run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootstrap')" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 2 ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}
