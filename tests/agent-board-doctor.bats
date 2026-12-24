#!/usr/bin/env bats
# The doctor check for the agent message board (#1512), with a fake
# agent-board and agentbrew on PATH.

REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" TEST_BIN="$TEST_DIR/bin"
  export BOARD_JSON="$TEST_DIR/status.json" BOARD_CALLS="$TEST_DIR/calls"
  mkdir -p "$HOME" "$TEST_BIN"
  ln -s "$(command -v jq)" "$TEST_BIN/jq"
  cat > "$TEST_BIN/agent-board" <<'STUB'
#!/bin/bash
echo "$*" >> "$BOARD_CALLS"
cat "$BOARD_JSON"
! grep -q '"broken"' "$BOARD_JSON"
STUB
  chmod +x "$TEST_BIN/agent-board"
  agentbrew_setting on
}

teardown() {
  rm -rf "$TEST_DIR"
}

# The line `agentbrew config` prints for the board; empty means no such setting.
agentbrew_setting() {
  printf '#!/bin/bash\n[ "$*" = config ] || exit 1\necho "  hookDispatcher  on (default)  on | off"\n' > "$TEST_BIN/agentbrew"
  [ -z "$1" ] || printf 'echo "  agentBoard  %s (default)  on | off"\n' "$1" >> "$TEST_BIN/agentbrew"
  chmod +x "$TEST_BIN/agentbrew"
}

board_status() {
  local state="$1" reason="$2" database="$3" python="${4:-3.13}"
  printf '{"status":"%s","reason":%s,"database":"%s","python":"%s","threads":4,"posts":7,"postsLastDay":2,"reads":1}\n' \
    "$state" "$reason" "$database" "$python" > "$BOARD_JSON"
}

# Runs only the board check and prints what doctor would report.
board_check() {
  PATH="$TEST_BIN:/usr/bin:/bin" bash -c '
    LIST_MODE=false
    source "$1/lib/agent-board-doctor.sh"
    check_not_checked() { echo "SKIP $2"; }
    check() { if eval "$3"; then echo "PASS $2"; else echo "FAIL ${5:-$2}"; fi; }
    _agentbrew_board_check' _ "$REPO_ROOT"
}

@test "a working board passes with counts, from status alone" {
  board_status on null ok
  run board_check
  [ "$output" = "PASS agent message board works (threads: 4, posts: 7)" ]
  [ "$(cat "$BOARD_CALLS")" = "status --json" ]
}

@test "a board that was turned off is off, not a failure" {
  board_status off '"turned off"' broken
  run board_check
  [ "$output" = "SKIP agent message board: off" ]
}

@test "a board that did not install fails while the setting is on" {
  board_status off '"not installed"' missing
  run board_check
  [ "$output" = "FAIL agent message board: the board is not installed; run: agentbrew sync" ]
}

@test "a board that is not installed is off while the setting is off" {
  board_status off '"not installed"' missing
  agentbrew_setting off
  run board_check
  [ "$output" = "SKIP agent message board: off" ]
}

@test "a status without on or off fails" {
  echo '{}' > "$BOARD_JSON"
  run board_check
  [ "$output" = "FAIL agent message board: agent-board status gave no on or off; run: agentbrew sync" ]
}

@test "a command that gives no answer on a good Python fails as such" {
  : > "$BOARD_JSON"
  printf '#!/bin/bash\nexit 0\n' > "$TEST_BIN/python3"
  chmod +x "$TEST_BIN/python3"
  run board_check
  [ "$output" = "FAIL agent message board: agent-board status gave no answer; run: agentbrew sync" ]
}

@test "doctor runs the board check in its agentbrew module" {
  run env DOTFILES_DIR="$REPO_ROOT" bash "$REPO_ROOT/bin/dotfiles-doctor" --list --module agentbrew
  [ "$status" -eq 0 ]
  [[ "$output" == *agentbrew.board* ]]
}

@test "a missing command fails while the setting is on" {
  rm "$TEST_BIN/agent-board"
  run board_check
  [ "$output" = "FAIL agent message board: the agent-board command is not installed; run: agentbrew sync" ]
}

@test "a missing command is off while the setting is off" {
  rm "$TEST_BIN/agent-board"
  agentbrew_setting off
  run board_check
  [ "$output" = "SKIP agent message board: off" ]
}

@test "an agentbrew without a board is not a failure" {
  rm "$TEST_BIN/agent-board"
  agentbrew_setting ""
  run board_check
  [ "$output" = "SKIP agent message board: this agentbrew has no board yet" ]
}

@test "an old Python that the command reports fails" {
  board_status off '"Python 3.10 or newer is needed"' ok 3.9
  run board_check
  [ "$output" = "FAIL agent message board: Python 3.10 or newer is needed (python3 is 3.9); run: agentbrew sync" ]
}

@test "an old Python that stops the command fails" {
  : > "$BOARD_JSON"
  printf '#!/bin/bash\nexit 1\n' > "$TEST_BIN/python3"
  chmod +x "$TEST_BIN/python3"
  run board_check
  [ "$output" = "FAIL agent message board: Python 3.10 or newer is needed; run: dotfiles apply" ]
}

@test "a broken database fails" {
  board_status on null broken
  run board_check
  [[ "$output" == "FAIL agent message board: the database ~/.agent-board/board.db is broken"* ]]
}

@test "git, chezmoi and cleanup leave the board folder on this machine" {
  grep -qx '.agent-board/' "$REPO_ROOT/home/gitignore_global"
  grep -qx '.agent-board' "$REPO_ROOT/.chezmoiignore"
  grep -qx '.agent-board/\*\*' "$REPO_ROOT/.chezmoiignore"
  run grep -l 'agent-board' "$REPO_ROOT/bin/cleanup" "$REPO_ROOT/bin/agent-scratch-prune"
  [ "$status" -eq 1 ]
}
