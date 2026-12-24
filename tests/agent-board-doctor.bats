#!/usr/bin/env bats
# The doctor check for the agent message board (#1512), on synthetic boards.

REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" TEST_BIN="$TEST_DIR/bin"
  mkdir -p "$HOME/.config/agentbrew/agent-board" "$HOME/.local/bin" "$HOME/.agent-board" "$TEST_BIN"
  REAL_PYTHON="$(command -v python3)"
  ln -s "$REAL_PYTHON" "$TEST_BIN/python3"
  printf '#!/bin/bash\n' > "$HOME/.local/bin/agent-board"
  chmod +x "$HOME/.local/bin/agent-board"
}

teardown() {
  rm -rf "$TEST_DIR"
}

turn_on() {
  printf '{"startedAt": "2026-12-24T10:00:00+00:00"}\n' > "$HOME/.config/agentbrew/agent-board/state.json"
}

make_board() {
  "$REAL_PYTHON" - "$HOME/.agent-board/board.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("PRAGMA journal_mode=WAL")
db.execute("CREATE TABLE threads (id INTEGER PRIMARY KEY, topic TEXT)")
db.execute("CREATE TABLE entries (id INTEGER PRIMARY KEY, body TEXT)")
db.execute("INSERT INTO threads (topic) VALUES ('questions')")
db.executemany("INSERT INTO entries (body) VALUES (?)", [("PRIVATE-POST",), ("PRIVATE-POST",)])
db.commit()
db.close()
PY
}

# Runs only the board check of the module and prints what doctor would report.
board_check() {
  PATH="$TEST_BIN:/usr/bin:/bin" bash -c '
    DOTFILES_DIR="$1" LIST_MODE=false
    source "$1/lib/agent-board-doctor.sh"
    check_not_checked() { echo "SKIP $2"; }
    check() { if eval "$3"; then echo "PASS $2"; else echo "FAIL ${5:-$2}"; fi; }
    _agentbrew_board_check' _ "$REPO_ROOT"
}

@test "a working board passes with counts and no post text" {
  turn_on
  make_board
  run board_check
  [ "$output" = "PASS agent message board works (threads: 1, posts: 2)" ]
}

@test "a board that was never turned on is off, not a failure" {
  rm "$HOME/.local/bin/agent-board"
  run board_check
  [ "$output" = "SKIP agent message board: off" ]
}

@test "a stopped board is off, not a failure" {
  printf '{"startedAt": "x", "stoppedAt": "y"}\n' > "$HOME/.config/agentbrew/agent-board/state.json"
  run board_check
  [ "$output" = "SKIP agent message board: off" ]
}

@test "a missing command fails" {
  turn_on
  rm "$HOME/.local/bin/agent-board"
  run board_check
  [[ "$output" == "FAIL agent message board: the agent-board command is not installed"* ]]
}

@test "an old Python fails and names both versions" {
  turn_on
  rm "$TEST_BIN/python3"
  cat > "$TEST_BIN/python3" <<EOF
#!/bin/bash
exec "$REAL_PYTHON" -c 'import runpy, sys
sys.version_info = (3, 9, 6)
runpy.run_path(sys.argv[1], run_name="__main__")' "\$@"
EOF
  chmod +x "$TEST_BIN/python3"
  run board_check
  [[ "$output" == "FAIL agent message board: python3 is 3.9, the board needs 3.10 or newer"* ]]
}

@test "a broken database fails" {
  turn_on
  printf 'this is not a database, and it is long enough to have a bad header\n' > "$HOME/.agent-board/board.db"
  run board_check
  [[ "$output" == "FAIL agent message board: the board database cannot be read"* ]]
}

@test "a board with no database yet passes" {
  turn_on
  run board_check
  [ "$output" = "PASS agent message board works (no posts yet)" ]
}

@test "the check takes under one second" {
  turn_on
  make_board
  start="$("$REAL_PYTHON" -c 'import time; print(time.time())')"
  board_check
  "$REAL_PYTHON" -c 'import sys, time; sys.exit(time.time() - float(sys.argv[1]) >= 1)' "$start"
}

@test "git and chezmoi leave the board folder on this machine" {
  grep -qx '.agent-board/' "$REPO_ROOT/home/gitignore_global"
  grep -qx '.agent-board' "$REPO_ROOT/.chezmoiignore"
  grep -qx '.agent-board/\*\*' "$REPO_ROOT/.chezmoiignore"
}
