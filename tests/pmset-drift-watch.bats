#!/usr/bin/env bats
# Tests for the read-only pmset drift recorder.

load test_helper

WATCH_CMD="$BATS_TEST_DIRNAME/../bin/dotfiles-pmset-drift-watch"

setup() {
  TEST_DIR="$(mktemp -d)"
  export ORIG_HOME="$HOME"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  export DOTFILES_PMSET_BIN="$TEST_DIR/pmset"
  LOG="$HOME/.local/share/dotfiles/logs/pmset-drift.log"
}

teardown() {
  export HOME="$ORIG_HOME"
  rm -rf "$TEST_DIR"
}

stub_pmset() {
  local disksleep="$1"
  cat > "$DOTFILES_PMSET_BIN" << STUB
#!/bin/bash
case "\$2" in
  custom) printf 'AC Power:\n disksleep            %s\n' "$disksleep" ;;
  batt) echo "Now drawing from 'Battery Power'" ;;
esac
STUB
  chmod +x "$DOTFILES_PMSET_BIN"
}

@test "first run stores a baseline and logs nothing" {
  stub_pmset 10
  run bash "$WATCH_CMD"
  [ "$status" -eq 0 ]
  [ -f "$HOME/.local/state/dotfiles/pmset-custom.last" ]
  [ ! -f "$LOG" ]
}

@test "unchanged settings log nothing" {
  stub_pmset 10
  bash "$WATCH_CMD"
  run bash "$WATCH_CMD"
  [ "$status" -eq 0 ]
  [ ! -f "$LOG" ]
}

@test "a change logs the diff, power source, and process snapshot" {
  stub_pmset 10
  bash "$WATCH_CMD"
  stub_pmset 0
  run bash "$WATCH_CMD"
  [ "$status" -eq 0 ]
  grep -q 'pmset settings changed' "$LOG"
  grep -q "power source: Now drawing from 'Battery Power'" "$LOG"
  grep -q '< *disksleep *10' "$LOG"
  grep -q '> *disksleep *0' "$LOG"
  grep -q 'processes started in the last 3 minutes' "$LOG"
  grep -q 'third-party root processes running now' "$LOG"
  grep -q 'disksleep *0' "$HOME/.local/state/dotfiles/pmset-custom.last"
}

@test "script never writes power settings" {
  ! grep -Eq 'pmset" +-[abcu] |sudo' "$WATCH_CMD"
}

@test "LaunchAgent watches the power-management plist" {
  local plist="$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.pmset-drift-watch.plist.tmpl"
  grep -q '<string>/Library/Preferences/com.apple.PowerManagement.plist</string>' "$plist"
  grep -q 'bin/dotfiles-pmset-drift-watch' "$plist"
}

# ps and pgrep that print a secret argument whenever they are asked for one.
stub_processes() {
  mkdir -p "$TEST_DIR/bin"
  cat > "$TEST_DIR/bin/ps" << 'STUB'
#!/bin/bash
case "$2" in
  pid=,ppid=,user=,etime=,command=) echo "42 1 root 00:05 /opt/vendor/My Agent --token=SECRET-VALUE" ;;
  pid=,ppid=,user=,etime=,comm=) echo "42 1 root 00:05 /opt/vendor/My Agent" ;;
  pid=,user=,command=) echo "43 root /opt/vendor/Root Agent --token=SECRET-VALUE" ;;
  pid=,user=,comm=) echo "43 root /opt/vendor/Root Agent" ;;
esac
STUB
  cat > "$TEST_DIR/bin/pgrep" << 'STUB'
#!/bin/bash
case "$1" in
  -lf) echo "7 /usr/bin/pmset --token=SECRET-VALUE" ;;
  -l) echo "7 pmset" ;;
esac
STUB
  chmod +x "$TEST_DIR/bin/ps" "$TEST_DIR/bin/pgrep"
  export PATH="$TEST_DIR/bin:$PATH"
}

@test "the log holds program names only, and only the owner can read it (#1676)" {
  stub_processes
  mkdir -p "$(dirname "$LOG")"
  : > "$LOG"
  chmod 644 "$LOG"
  stub_pmset 10
  bash "$WATCH_CMD"
  stub_pmset 0
  run bash "$WATCH_CMD"
  [ "$status" -eq 0 ]
  ! grep -qE 'SECRET-VALUE|/opt/vendor' "$LOG" || { cat "$LOG"; return 1; }
  grep -qx '42 1 root 00:05 My Agent' "$LOG" || { cat "$LOG"; return 1; }
  grep -qx '43 root Root Agent' "$LOG" || { cat "$LOG"; return 1; }
  grep -qx '7 pmset' "$LOG" || { cat "$LOG"; return 1; }
  [ -n "$(find "$LOG" -perm 600)" ] || { ls -l "$LOG"; return 1; }
}

@test "the log stays below its size limit and keeps the newest records whole (#1777)" {
  mkdir -p "$(dirname "$LOG")"
  awk 'BEGIN { pad = sprintf("%500s", ""); gsub(/ /, "x", pad)
               for (i = 1; i <= 3000; i++) printf "=== old record %d\n%s\nend %d\n", i, pad, i }' > "$LOG"
  stub_pmset 10
  bash "$WATCH_CMD"
  stub_pmset 0
  run bash "$WATCH_CMD"
  [ "$status" -eq 0 ]
  [ "$(wc -c < "$LOG")" -le 1048576 ] || { wc -c "$LOG"; return 1; }
  head -n 1 "$LOG" | grep -q '^=== ' || { head -n 1 "$LOG"; return 1; }
  ! grep -qx '=== old record 1' "$LOG" || return 1
  grep -qx '=== old record 3000' "$LOG"
  grep -q 'pmset settings changed' "$LOG"
  grep -q '> *disksleep *0' "$LOG"
  [ -n "$(find "$LOG" -perm 600)" ] || { ls -l "$LOG"; return 1; }
}
