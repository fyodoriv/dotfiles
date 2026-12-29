#!/usr/bin/env bats
# Tests for status — system health dashboard
# Note: does NOT load test_helper — these tests run against the real system

STATUS_CMD="$BATS_TEST_DIRNAME/../bin/status"
DOTFILES_DIR="$BATS_TEST_DIRNAME/.."

# ── Script basics ────────────────────────────────────────────────

load spaced_home

status_without_fd() {
  local tools="$BATS_TEST_TMPDIR/tools" tool
  mkdir -p "$tools"
  for tool in dirname basename git wc tr id awk grep sort head date sed cut; do
    ln -s "$(command -v "$tool")" "$tools/$tool"
  done
  ln -s /usr/bin/true "$tools/fastfetch"
  case "$1" in
    with-lsof)
      # Ubuntu 26.04 prints a diagnostic when false runs under another name.
      printf '#!/bin/sh\nexit 1\n' > "$tools/lsof"
      chmod +x "$tools/lsof" ;;
    failed-lsof)
      printf '#!/bin/sh\necho "lsof: permission denied" >&2\nexit 1\n' > "$tools/lsof"
      chmod +x "$tools/lsof" ;;
  esac
  run_in_spaced_home "$BATS_TEST_TMPDIR" env PATH="$tools" DOTFILES_STATS_LOG=0 "$STATUS_CMD"
}

@test "status distinguishes a missing lsof from an empty port list (#1756)" {
  status_without_fd without-lsof
  [[ "$output" == *"Agents"*"Ports in use"*"Listening ports unknown"*"lsof"*"retry"* ]]
  [[ "$output" != *"No listening ports"* ]]
  [ "$status" -ne 0 ]
}

@test "status treats a diagnostic from lsof as failure even with exit 1 (#1756)" {
  status_without_fd failed-lsof
  [ "$status" -eq 1 ]
  [[ "$output" == *"Listening ports unknown"* && "$output" != *"No listening ports"* ]]
}

@test "status accepts lsof exit 1 without matches when fd is missing (#1756)" {
  status_without_fd with-lsof
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"No listening ports"* ]]
  [[ "$output" =~ Modules:[[:space:]]+[1-9][0-9]*[[:space:]]available ]]
  [[ "$output" == *"Git (current dir)"*"Agents"*"Ports in use"* ]]
}

@test "status script exists and is executable" {
  [ -f "$STATUS_CMD" ]
  [ -x "$STATUS_CMD" ]
}

@test "status has correct shebang" {
  head -1 "$STATUS_CMD" | grep -q '#!/bin/bash'
}

@test "status uses strict mode" {
  grep -q 'set -euo pipefail' "$STATUS_CMD"
}

@test "status sources stats.sh" {
  grep -q 'source.*lib/stats.sh' "$STATUS_CMD"
}

# ── Section headers ──────────────────────────────────────────────

@test "status has Dotfiles section" {
  grep -q 'section "Dotfiles"' "$STATUS_CMD"
}

@test "status has Git section" {
  grep -q 'section "Git (current dir)"' "$STATUS_CMD"
}

@test "status has Agents section" {
  grep -q 'section "Agents"' "$STATUS_CMD"
}

@test "status has Ports section" {
  grep -q 'section "Ports in use"' "$STATUS_CMD"
}

# ── Dotfiles section ─────────────────────────────────────────────

@test "status shows dotfiles git version" {
  grep -q 'git rev-parse --short HEAD' "$STATUS_CMD"
}

@test "status shows dotfiles branch" {
  grep -q 'git rev-parse --abbrev-ref HEAD' "$STATUS_CMD"
}

@test "status shows last sync time" {
  grep -q 'git log -1 --format' "$STATUS_CMD"
}

@test "status shows module count" {
  grep -q 'fd -t d -d 1.*modules' "$STATUS_CMD"
}

@test "status shows time saved summary" {
  grep -q 'get_time_saved_summary' "$STATUS_CMD"
}

@test "status detects uncommitted dotfiles changes" {
  grep -q 'git status --porcelain' "$STATUS_CMD"
}

# ── Git section ──────────────────────────────────────────────────

@test "status checks if inside a git repo" {
  grep -q 'git rev-parse --is-inside-work-tree' "$STATUS_CMD"
}

@test "status shows message when not in a git repo" {
  grep -q 'Not in a git repo' "$STATUS_CMD"
}

@test "status shows ahead/behind counts" {
  grep -q 'rev-list --count' "$STATUS_CMD"
}

@test "status handles missing upstream gracefully" {
  # ahead/behind commands use || echo "?" fallback
  grep -q '|| echo "?"' "$STATUS_CMD"
}

# ── Fastfetch handling ───────────────────────────────────────────

@test "status checks for fastfetch availability" {
  grep -q 'command -v fastfetch' "$STATUS_CMD"
}

@test "status shows install hint when fastfetch is missing" {
  grep -q 'brew install fastfetch' "$STATUS_CMD"
}

@test "status falls back to sw_vers when fastfetch is missing" {
  grep -q 'sw_vers -productVersion' "$STATUS_CMD"
}

# ── LaunchAgents section ─────────────────────────────────────────

@test "status auto-discovers agents from launchagents directory" {
  grep -q 'launchagents/\*\.plist' "$STATUS_CMD"
}

@test "status strips com.dotfiles. prefix from agent names" {
  grep -q 'label#com.dotfiles.' "$STATUS_CMD"
}

@test "status uses launchctl to check agent status" {
  grep -q 'launchctl print' "$STATUS_CMD"
}

@test "status shows loaded vs not-loaded state for agents" {
  grep -q 'not loaded' "$STATUS_CMD"
}

# ── Ports section ────────────────────────────────────────────────

@test "status handles lsof warnings and reads ports without here-strings" {
  local tools="$BATS_TEST_TMPDIR/tools"
  mkdir -p "$tools"
  ln -s /usr/bin/true "$tools/fastfetch"
  cat > "$tools/lsof" <<'SH'
#!/bin/sh
case " $* " in
  *" -w "*)
    case "$PORT_CASE" in
      unsupported) echo "lsof: unsupported option -w" >&2; exit 1 ;;
      illegal) echo "lsof: illegal option -- w" >&2; exit 1 ;;
      other) echo "lsof: unsupported option -i" >&2; exit 1 ;;
    esac
    echo quiet > "$PORT_LOG" ;;
  *) echo "lsof: WARNING: cannot stat mount" >&2 ;;
esac
if [ "$PORT_CASE" != empty ]; then
  echo "demo 1 user 3u IPv4 0 0t0 TCP *:8080 (LISTEN)"
  exit 0
fi
exit 1
SH
  chmod +x "$tools/lsof"
  export PORT_LOG="$BATS_TEST_TMPDIR/calls"
  PATH="$tools:$PATH" PORT_CASE=empty DOTFILES_STATS_LOG=0 run bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
  [ -s "$PORT_LOG" ]
  [[ "$output" == *"No listening ports"* ]]
  PATH="$tools:$PATH" PORT_CASE=unsupported DOTFILES_STATS_LOG=0 run bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"*:8080"* ]]
  PATH="$tools:$PATH" PORT_CASE=illegal DOTFILES_STATS_LOG=0 run bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"*:8080"* ]]
  PATH="$tools:$PATH" PORT_CASE=other DOTFILES_STATS_LOG=0 run bash "$STATUS_CMD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Listening ports unknown"* && "$output" != *"*:8080"* ]]
  if grep -Fq '<<<' "$STATUS_CMD"; then return 1; fi
}

@test "status uses lsof to detect listening ports" {
  grep -q 'lsof -i -P -n' "$STATUS_CMD"
}

@test "status limits port output to 8 entries" {
  grep -q 'head -8' "$STATUS_CMD"
}

@test "status shows message when no ports are listening" {
  grep -q 'No listening ports' "$STATUS_CMD"
}

# ── Live output (hide fastfetch to avoid terminal control codes) ──

@test "status runs and exits 0" {
  cd "$DOTFILES_DIR"
  PATH=$(echo "$PATH" | tr ':' '\n' | grep -v fastfetch | tr '\n' ':') \
    run bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
}

@test "status output contains Dotfiles section" {
  cd "$DOTFILES_DIR"
  PATH=$(echo "$PATH" | tr ':' '\n' | grep -v fastfetch | tr '\n' ':') \
    run bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Dotfiles"* ]]
}

@test "status output contains module count" {
  cd "$DOTFILES_DIR"
  PATH=$(echo "$PATH" | tr ':' '\n' | grep -v fastfetch | tr '\n' ':') \
    run bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Modules:"* ]]
  [[ "$output" == *"available"* ]]
}

@test "status outside git repo shows 'Not in a git repo'" {
  PATH=$(echo "$PATH" | tr ':' '\n' | grep -v fastfetch | tr '\n' ':') \
    run bash -c "cd /tmp && '$STATUS_CMD'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Not in a git repo"* ]]
}

@test "status inside git repo shows branch info" {
  local tmpout
  tmpout=$(mktemp)
  bash -c "cd '$DOTFILES_DIR' && '$STATUS_CMD'" > "$tmpout" 2>&1
  grep -q 'Branch:' "$tmpout"
  rm -f "$tmpout"
}

@test "status hides a dashboards job that is not installed" {
  local stub="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$stub" "$BATS_TEST_TMPDIR/home/Library/LaunchAgents"
  printf '#!/bin/sh\nexit 1\n' > "$stub/launchctl"
  printf '#!/bin/sh\nexit 0\n' > "$stub/fastfetch"
  printf '#!/bin/sh\nexit 1\n' > "$stub/lsof"
  chmod +x "$stub"/*
  touch "$BATS_TEST_TMPDIR/home/Library/LaunchAgents/com.dotfiles.agentsview.plist"
  HOME="$BATS_TEST_TMPDIR/home" PATH="$stub:$PATH" run /bin/bash "$STATUS_CMD"
  [ "$status" -eq 0 ]
  [[ "$output" != *"mac-dashboard"* ]]
  [[ "$output" != *"agent-board-web"* ]]
  [[ "$output" == *"agentsview"*"(not loaded)"* ]]
  [[ "$output" == *"dotfiles-sync"* ]]
}
