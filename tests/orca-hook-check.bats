#!/usr/bin/env bats
# bin/orca-hook-check (#926): agentbrew and the Orca app both write hooks into
# ~/.claude/settings.json and ~/.codex/hooks.json. Orca's entries must stay one
# per event and fail open: exit 0, print nothing or {}, finish in time. The
# fixtures in tests/fixtures/orca-hooks stand in for Orca's hook scripts.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  CLI="$BATS_TEST_DIRNAME/../bin/orca-hook-check"
  FIX="$BATS_TEST_DIRNAME/fixtures/orca-hooks"
  AGENTBREW_HOOK="bash $HOME/.claude/hooks/agentbrew-guard.sh"
  # Port 9 (discard) is closed on CI runners and Macs: "Orca quit".
  export ORCA_HOOK_CHECK_PORT=9
}
teardown() { rm -rf "$TEST_DIR"; }

# orca_cmd FIXTURE: the hook command line, marked the way Orca marks its own.
orca_cmd() { printf ": ORCA_AGENT_HOOK; /bin/sh '%s'" "$FIX/$1"; }

# write_settings FILE ORCA_FIXTURE [EXTRA_ORCA_STOP_FIXTURE]
# agentbrew and Orca hooks share PreToolUse (same "*" group) and Stop.
write_settings() {
  local extra=null
  [ -z "${3:-}" ] || extra="$(jq -n --arg c "$(orca_cmd "$3")" '{type: "command", command: $c, timeout: 10}')"
  jq -n --arg ab "$AGENTBREW_HOOK" --arg orca "$(orca_cmd "$2")" --argjson extra "$extra" '{hooks: {
    PreToolUse: [{matcher: "*", hooks: [{type: "command", command: $ab}, {type: "command", command: $orca, timeout: 30}]}],
    Stop: ([{hooks: [{type: "command", command: $ab}]}, {hooks: [{type: "command", command: $orca, timeout: 10}]}]
      + (if $extra == null then [] else [{hooks: [$extra]}] end)),
    SessionStart: [{hooks: [{type: "command", command: $orca, timeout: 10}]}]
  }}' > "$1"
}

@test "shared event: agentbrew and Orca hooks on one event pass, one Orca hook per event" {
  write_settings "$TEST_DIR/settings.json" fail-open.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/none.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 3 Orca hooks on 3 events, one per event; 2 other hooks kept"* ]]
  [[ "$output" == *"ok claude: 1 Orca hook command(s) fail open within 3s"* ]]
  [[ "$output" == *"skip codex"* ]]
}

@test "shared event: a second Orca hook on Stop is a duplicate" {
  write_settings "$TEST_DIR/settings.json" fail-open.sh fail-open.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/none.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: duplicate Orca hooks on Stop (2)"* ]]
}

@test "resumed session: an Orca hook that blocks a resumed session fails the check" {
  write_settings "$TEST_DIR/settings.json" blocks-on-resume.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/none.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/session-start-resume: exit 2 (must fail open with exit 0)"* ]]
  [[ "$output" == *"orca-quit/session-start-resume: exit 2"* ]]
  [[ "$output" != *"/stop:"* ]]
}

@test "missing socket: an Orca hook that waits for a quit Orca is stopped at the budget" {
  write_settings "$TEST_DIR/settings.json" hangs-without-socket.sh
  start=$SECONDS
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/none.json" --budget 1
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"orca-quit/stop: still running after 1s"* ]]
  [[ "$output" != *"outside-orca/"* ]]
  # 3 payloads hit the 1s budget; the 30s sleep never runs out.
  [ $((SECONDS - start)) -lt 20 ]
}

@test "missing socket: an Orca hook that blocks the tool call instead of failing open fails" {
  write_settings "$TEST_DIR/settings.json" decides-without-socket.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/none.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"orca-quit/pre-tool-use: printed '{\"decision\":\"block\""*"(must print nothing or {})"* ]]
}

@test "codex hooks.json: one Orca hook per event passes" {
  jq -n --arg orca "$(orca_cmd fail-open.sh)" '{hooks: {
    PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "bash guard.sh"}]}, {hooks: [{type: "command", command: $orca}]}],
    Stop: [{hooks: [{type: "command", command: $orca}]}]
  }}' > "$TEST_DIR/hooks.json"
  run "$CLI" --claude "$TEST_DIR/none.json" --codex "$TEST_DIR/hooks.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok codex: 2 Orca hooks on 2 events, one per event; 1 other hooks kept"* ]]
}

@test "no Orca hooks and invalid JSON are reported" {
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}}' > "$TEST_DIR/settings.json"
  printf '{not json' > "$TEST_DIR/hooks.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/hooks.json"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ok claude: no Orca hooks (1 other hooks)"* ]]
  [[ "$output" == *"FAIL codex: $TEST_DIR/hooks.json is not valid JSON"* ]]
}

@test "hook entries of an unexpected shape are skipped, not called invalid JSON" {
  jq -n --arg orca "$(orca_cmd fail-open.sh)" '{hooks: {
    Stop: [{hooks: ["not an object", {type: "command", command: $orca}]}, "not a group"],
    Notification: "not an array",
    SessionStart: [{hooks: [{type: "prompt", prompt: "summarize"}]}]
  }}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/none.json" --no-probe
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 1 Orca hooks on 1 events, one per event; 1 other hooks kept"* ]]
}

@test "a top-level array or an empty file is not a JSON object" {
  printf '[]' > "$TEST_DIR/settings.json"
  : > "$TEST_DIR/hooks.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --codex "$TEST_DIR/hooks.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: $TEST_DIR/settings.json is not a JSON object"* ]]
  [[ "$output" == *"FAIL codex: $TEST_DIR/hooks.json is not a JSON object"* ]]
}

@test "--budget must be a number above 0" {
  run "$CLI" --budget abc
  [ "$status" -eq 2 ]
  [[ "$output" == *"--budget must be a number of seconds, got: abc"* ]]
  run "$CLI" --budget 0.0
  [ "$status" -eq 2 ]
  [[ "$output" == *"--budget must be more than 0 seconds"* ]]
}

@test "--help prints usage" {
  run "$CLI" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: orca-hook-check"* ]]
}
