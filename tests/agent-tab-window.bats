#!/usr/bin/env bats
# bin/agent-tab-window waits for a purpose Chrome's CDP port, then runs
# `agent-tab window` so the Chrome has one background window (#911).
# A fake curl and a fake agent-tab stand in for Chrome.

SCRIPT="$BATS_TEST_DIRNAME/../bin/agent-tab-window"

setup() {
  TEST_DIR="$(mktemp -d)"
  mkdir -p "$TEST_DIR/bin"
  export CURL_LOG="$TEST_DIR/curl.log" TAB_LOG="$TEST_DIR/agent-tab.log"
  # CURL_FAILS: how many calls fail before CDP answers (default: never answers).
  cat > "$TEST_DIR/bin/curl" <<'STUB'
#!/bin/bash
echo "${*: -1}" >> "$CURL_LOG"
[ "$(wc -l < "$CURL_LOG")" -gt "${CURL_FAILS:-999}" ] || exit 7
echo '{"webSocketDebuggerUrl":"ws://b/browser"}'
STUB
  cat > "$TEST_DIR/bin/agent-tab" <<'STUB'
#!/bin/bash
echo "port=$AGENT_TAB_PORT $*" >> "$TAB_LOG"
echo "agent-tab: opened background window W1"
STUB
  chmod +x "$TEST_DIR/bin/curl" "$TEST_DIR/bin/agent-tab"
  export PATH="$TEST_DIR/bin:$PATH" AGENT_TAB_BIN="$TEST_DIR/bin/agent-tab"
}

teardown() { rm -rf "$TEST_DIR"; }

@test "runs agent-tab window on the given port once CDP answers" {
  export CURL_FAILS=0
  run "$SCRIPT" 9333
  [ "$status" -eq 0 ]
  [[ "$output" == *"opened background window W1"* ]]
  [ "$(cat "$CURL_LOG")" = "http://127.0.0.1:9333/json/version" ]
  [ "$(cat "$TAB_LOG")" = "port=9333 window" ]
}

@test "keeps polling until CDP answers within the wait" {
  export CURL_FAILS=2 AGENT_TAB_WINDOW_WAIT=10
  run "$SCRIPT" 9333
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$CURL_LOG" | tr -d ' ')" -eq 3 ]
  [ "$(cat "$TAB_LOG")" = "port=9333 window" ]
}

@test "exits non-zero after the wait when CDP never answers, and opens no window" {
  export AGENT_TAB_WINDOW_WAIT=1
  run "$SCRIPT" 9333
  [ "$status" -eq 1 ]
  [[ "$output" == *"port 9333 did not answer in 1 s"* ]]
  [ ! -e "$TAB_LOG" ]
}

@test "passes on agent-tab's failure" {
  export CURL_FAILS=0
  printf '#!/bin/bash\necho "agent-tab: could not open a window" >&2\nexit 1\n' > "$TEST_DIR/bin/agent-tab"
  run "$SCRIPT" 9333
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not open a window"* ]]
}

@test "a missing or bad port is a usage error" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  run "$SCRIPT" abc
  [ "$status" -eq 2 ]
  [ ! -e "$CURL_LOG" ]
}
