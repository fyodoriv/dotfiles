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
  export XDG_STATE_HOME="$TEST_DIR/state"
  mkdir -p "$HOME/Library/LaunchAgents" "$TEST_DIR/stubs"
  export DOTFILES_RELOAD_MARKER_DIR="$TEST_DIR/markers"
  export DOTFILES_LOCK="$TEST_DIR/dotfiles.lock"
  unset XPC_SERVICE_NAME DOTFILES_RELOAD_SELF_LABEL

  cat > "$TEST_DIR/stubs/launchctl" <<STUB
#!/bin/bash
echo "\$*" >> "$TEST_DIR/launchctl.log"
case "\$1" in
  bootout)
    case "\${BOOTOUT_MODE:-}" in
      race) touch "$TEST_DIR/unloading" ;;
      stuck) ;;
      *) rm -f "$TEST_DIR/job-loaded" ;;
    esac
    ;;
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
    status="\${BOOTSTRAP_STATUS:-0}"
    if [ "\${BOOTOUT_MODE:-}" = race ] &&
      { [ -e "$TEST_DIR/unloading" ] || [ ! -e "$TEST_DIR/first-bootstrap" ]; }; then
      touch "$TEST_DIR/first-bootstrap"
      status=5
    fi
    if [ "\$status" -ne 0 ]; then
      if [ "\${BOOTSTRAP_LISTS_JOB:-}" = yes ]; then
        touch "$TEST_DIR/job-loaded"
      fi
      echo "Bootstrap failed: \$status" >&2
      exit "\$status"
    fi
    touch "$TEST_DIR/job-loaded"
    ;;
esac
exit 0
STUB
  chmod +x "$TEST_DIR/stubs/launchctl"
  export PATH="$TEST_DIR/stubs:$PATH"

  # Source plist and the deployed copy that install_plist replaces.
  printf '%s\n' '<plist version="1.0"><dict><key>Label</key><string>com.dotfiles.dotfiles-sync</string></dict></plist>' > "$TEST_DIR/$SYNC_LABEL.plist"
  printf '%s\n' '<plist old/>' > "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist"
  touch "$TEST_DIR/job-loaded"
}

teardown() { rm -rf "$TEST_DIR"; }

# Script that runs the real install_plist from the lifecycle template.
write_install_script() {
  local short="${1:-dotfiles-sync}"
  local label="com.dotfiles.$short"
  local skip install summary
  skip="$(sed -n '/^should_skip_agent()/,/^}/p' "$LAUNCHAGENT_TMPL")"
  install="$(sed -n '/^install_plist()/,/^}/p' "$LAUNCHAGENT_TMPL")"
  summary="$(sed -n '/^if \[ "\$failed" -ne 0 \]; then/,$p' "$LAUNCHAGENT_TMPL")"
  if [ -z "$skip" ] || [ -z "$install" ] || [ -z "$summary" ]; then
    echo "Missing should_skip_agent, install_plist or final status in $LAUNCHAGENT_TMPL" >&2
    return 1
  fi
  {
    echo 'set -euo pipefail'
    echo "sleep() { printf '%s\\n' \"\$1\" >> '$TEST_DIR/sleep.log'; }"
    echo 'if [ "${FAIL_REPLACE:-}" = yes ]; then mv() { return 1; }; fi'
    echo "source '$REPO_ROOT/lib/self-reload.sh'"
    echo "source '$REPO_ROOT/lib/launchagent-preferences.sh'"
    echo "SOURCE_DIR='$TEST_DIR/source'"
    echo 'PROFILE=full; AUTO_UPGRADE=true; AUTO_SYNC=true; IS_ENTERPRISE=false; failed=0; plugin_failed=false'
    printf '%s\n' "$skip" "$install"
    echo "install_plist '$TEST_DIR/$label.plist' '$label.plist' '$label' '$short'"
    printf '%s\n' "$summary"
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
  [ "$(cat "$TEST_DIR/launchctl.log")" = "print gui/$UID/$SYNC_LABEL
bootout gui/$UID/$SYNC_LABEL
print gui/$UID/$SYNC_LABEL
bootstrap gui/$UID $HOME/Library/LaunchAgents/$SYNC_LABEL.plist" ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "install_plist bounds bootstrap retries and prints a recovery command" {
  write_install_script
  BOOTSTRAP_STATUS=5 run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Bootstrap failed: 5"* ]]
  [[ "$output" == *"⚠ Could not load: $SYNC_LABEL (job is off)"* ]]
  [[ "$output" == *"launchctl bootstrap gui/$UID $HOME/Library/LaunchAgents/$SYNC_LABEL.plist"* ]]
  [[ "$output" == *"⚠ 1 LaunchAgent(s) need manual follow-up"* ]]
  [[ "$output" != *"✓"* ]]
  [ "$(count_log '^bootstrap')" -eq 4 ]
  [ "$(awk '{total += $1} END {print total}' "$TEST_DIR/sleep.log")" = 10 ]
}

@test "install_plist reports other bootstrap errors after one attempt" {
  write_install_script
  BOOTSTRAP_STATUS=22 run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Bootstrap failed: 22"* ]]
  [ "$(count_log '^bootstrap')" -eq 1 ]
}

@test "install_plist waits for bootout to settle and retries bootstrap error 5" {
  write_install_script
  BOOTOUT_MODE=race run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ ! -e "$TEST_DIR/unloading" ]
  [ "$(cut -d ' ' -f 1 "$TEST_DIR/launchctl.log")" = "print
bootout
print
print
bootstrap
bootstrap" ]
  [[ "$output" != *"Could not load"* ]]
}

@test "consenting telemetry recovers from a bootout race and stays loaded on the next apply" {
  local label=com.dotfiles.telemetry
  mkdir -p "$TEST_DIR/source/bin"
  printf '#!/bin/bash\n[ "$1" = agent-wanted ] && echo yes\n' > "$TEST_DIR/source/bin/dotfiles-telemetry"
  sed "s/$SYNC_LABEL/$label/g" "$TEST_DIR/$SYNC_LABEL.plist" > "$TEST_DIR/$label.plist"
  cp "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist" "$HOME/Library/LaunchAgents/$label.plist"
  write_install_script telemetry

  BOOTOUT_MODE=race run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ ! -e "$TEST_DIR/unloading" ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ "$(count_log '^bootstrap')" -eq 2 ]

  : > "$TEST_DIR/launchctl.log"
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/launchctl.log")" = "print gui/$UID/$label" ]
}

@test "install_plist preserves the old plist when bootout does not finish" {
  write_install_script
  BOOTOUT_MODE=stuck run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not unload: $SYNC_LABEL"* ]]
  [[ "$output" == *"launchctl bootstrap gui/$UID $HOME/Library/LaunchAgents/$SYNC_LABEL.plist"* ]]
  [ "$(cat "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist")" = '<plist old/>' ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ "$(count_log '^bootstrap')" -eq 0 ]
  [ "$(awk '{total += $1} END {print total}' "$TEST_DIR/sleep.log")" -eq 20 ]
}

@test "install_plist retries an unconfirmed load when the label still exists" {
  write_install_script
  BOOTSTRAP_STATUS=22 BOOTSTRAP_LISTS_JOB=yes run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [ -e "$TEST_DIR/job-loaded" ]

  : > "$TEST_DIR/launchctl.log"
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ "$(count_log '^bootstrap')" -eq 1 ]

  : > "$TEST_DIR/launchctl.log"
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/launchctl.log")" = "print gui/$UID/$SYNC_LABEL" ]
}

@test "install_plist reloads the old plist if it cannot replace it" {
  write_install_script
  FAIL_REPLACE=yes run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not install the new plist: $SYNC_LABEL"* ]]
  [ "$(cat "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist")" = '<plist old/>' ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ "$(count_log '^bootstrap')" -eq 1 ]
}

@test "install_plist keeps an unchanged registered job loaded" {
  cp "$TEST_DIR/$SYNC_LABEL.plist" "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist"
  write_install_script
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/launchctl.log")" = "print gui/$UID/$SYNC_LABEL" ]
}

@test "install_plist bootstraps an unchanged missing job directly" {
  cp "$TEST_DIR/$SYNC_LABEL.plist" "$HOME/Library/LaunchAgents/$SYNC_LABEL.plist"
  rm "$TEST_DIR/job-loaded"
  write_install_script
  run bash "$TEST_DIR/install.sh"
  [ "$status" -eq 0 ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ "$(count_log '^bootout')" -eq 0 ]
  [ "$(count_log '^bootstrap')" -eq 1 ]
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

prepare_deferred_reload() {
  mkdir -p "$DOTFILES_RELOAD_MARKER_DIR"
  : > "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL"
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) printf '%s\n' "$REPO_ROOT" ;;
  execute-template) echo "true false false full true" ;;
esac
STUB
  chmod +x "$TEST_DIR/stubs/chezmoi"
}

@test "deferred reload keeps the marker on a permanent bootstrap error" {
  prepare_deferred_reload
  BOOTSTRAP_STATUS=64 run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -ne 0 ]
  [ "$(count_log '^bootstrap')" -eq 1 ]
  [ -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "reload --deferred reloads a marked job once, then does nothing" {
  prepare_deferred_reload
  BOOTOUT_MODE=race run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 1 ]
  [ "$(count_log '^bootstrap')" -eq 2 ]
  [ ! -e "$TEST_DIR/unloading" ]
  [ -e "$TEST_DIR/job-loaded" ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
}

@test "two concurrent reload --deferred runs reload once" {
  mkdir -p "$DOTFILES_RELOAD_MARKER_DIR"
  : > "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL"
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) printf '%s\n' "$REPO_ROOT" ;;
  execute-template) echo "true false false full true" ;;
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
  printf '#!/bin/bash\nif [ "$1" = source-path ]; then echo /nowhere; else echo "false false false full true"; fi\n' > "$TEST_DIR/stubs/chezmoi"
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
  for label in "$SYNC_LABEL" dev.mise.dotfiles-sync; do
    : > "$DOTFILES_RELOAD_MARKER_DIR/$label"
    : > "$HOME/Library/LaunchAgents/$label.plist"
  done
  cat > "$TEST_DIR/stubs/chezmoi" <<STUB
#!/bin/bash
case "\${1:-}" in
  source-path) echo "$REPO_ROOT" ;;
  execute-template) echo "false false false full false" ;;
esac
STUB
  chmod +x "$TEST_DIR/stubs/chezmoi"
  cat > "$TEST_DIR/stubs/launchctl" <<STUB
#!/bin/bash
echo "\$*" >> "$TEST_DIR/launchctl.log"
label="\${2##*/}"
case "\$1" in
  print)
    if [ -e "$TEST_DIR/\$label.stopped" ]; then
      [ ! -e "$TEST_DIR/\$label.poll" ] || exit 113
      [ -e "$HOME/Library/LaunchAgents/\$label.plist" ] && touch "$TEST_DIR/\$label.poll"
    fi
    ;;
  bootout) touch "$TEST_DIR/\$label.stopped" ;;
esac
STUB
  run "$REPO_ROOT/bin/dotfiles-reload-launchagents" --deferred
  [ "$status" -eq 0 ]
  [ "$(count_log '^bootstrap')" -eq 0 ]
  [ "$(count_log '^bootout')" -eq 2 ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/$SYNC_LABEL" ]
  [ ! -e "$DOTFILES_RELOAD_MARKER_DIR/dev.mise.dotfiles-sync" ]
  [ -e "$TEST_DIR/dev.mise.dotfiles-sync.poll" ]
  [ ! -e "$HOME/Library/LaunchAgents/dev.mise.dotfiles-sync.plist" ]
  [ -f "$HOME"/.local/share/dotfiles/retired-launchagents/dev.mise.dotfiles-sync.*/dev.mise.dotfiles-sync.plist ]
}
