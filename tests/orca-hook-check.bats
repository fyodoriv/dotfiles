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

# orca_cmd FIXTURE: a hook command that names Orca's script path, as Orca's
# own command does, and runs the fixture in its place. Tests leave out
# --codex or --claude to skip a file: HOME is empty, so the default is missing.
orca_cmd() { printf ": ~/.orca/agent-hooks/claude-hook.sh; /bin/sh '%s'" "$FIX/$1"; }

# write_one EVENT FIXTURE: a settings file with one Orca hook on one event.
write_one() {
  jq -n --arg e "$1" --arg c "$(orca_cmd "$2")" '{hooks: {($e): [{hooks: [{type: "command", command: $c}]}]}}' > "$TEST_DIR/settings.json"
}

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
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 3 Orca hooks on 3 events, one per event; 2 other hooks kept"* ]]
  [[ "$output" == *"ok claude: 1 Orca hook command(s) fail open on 3 event(s) within 3s"* ]]
  [[ "$output" == *"skip codex"* ]]
}

@test "shared event: a second Orca hook on Stop is a duplicate" {
  write_settings "$TEST_DIR/settings.json" fail-open.sh fail-open.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: duplicate Orca hooks on Stop (2)"* ]]
}

@test "resumed session: an Orca hook that blocks a resumed session fails the check" {
  write_settings "$TEST_DIR/settings.json" blocks-on-resume.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/SessionStart: exit 2 (must fail open with exit 0)"* ]]
  [[ "$output" == *"orca-quit/SessionStart: exit 2"* ]]
  [[ "$output" != *"/Stop:"* ]]
}

@test "missing socket: an Orca hook that waits for a quit Orca is stopped at the budget" {
  write_settings "$TEST_DIR/settings.json" hangs-without-socket.sh
  start=$SECONDS
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 1
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"orca-quit/Stop: still running after 1s"* ]]
  [[ "$output" != *"outside-orca/"* ]]
  # 3 events hit the 1s budget; the 30s sleep never runs out.
  [ $((SECONDS - start)) -lt 20 ]
}

@test "missing socket: an Orca hook that blocks the tool call instead of failing open fails" {
  write_settings "$TEST_DIR/settings.json" decides-without-socket.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"orca-quit/PreToolUse: printed '{\"decision\":\"block\""*"(must print nothing or {})"* ]]
}

@test "codex hooks.json: one Orca hook per event passes" {
  jq -n --arg orca "$(orca_cmd fail-open.sh)" '{hooks: {
    PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "bash guard.sh"}]}, {hooks: [{type: "command", command: $orca}]}],
    Stop: [{hooks: [{type: "command", command: $orca}]}]
  }}' > "$TEST_DIR/hooks.json"
  run "$CLI" --codex "$TEST_DIR/hooks.json" --budget 3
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
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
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

@test "--no-probe checks ownership only" {
  write_settings "$TEST_DIR/settings.json" blocks-on-resume.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 3 Orca hooks on 3 events"* ]]
  [[ "$output" != *"FAIL"* ]]
  [[ "$output" != *"fail open"* ]]
}

@test "a command that only names an Orca variable is not an Orca hook" {
  jq -n '{hooks: {Stop: [{hooks: [
    {type: "command", command: "echo ORCA_AGENT_HOOK >/dev/null"},
    {type: "command", command: "test -n \"${ORCA_AGENT_HOOKS_X:-}\" || true"}]}]}}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: no Orca hooks (2 other hooks)"* ]]
}

@test "every wired event is probed: a hook that blocks UserPromptSubmit fails" {
  jq -n --arg c "$(orca_cmd blocks-on-prompt.sh)" '{hooks: {
    UserPromptSubmit: [{hooks: [{type: "command", command: $c}]}],
    Stop: [{hooks: [{type: "command", command: $c}]}]
  }}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/UserPromptSubmit: exit 2 (must fail open with exit 0)"* ]]
  [[ "$output" == *"orca-quit/UserPromptSubmit: exit 2"* ]]
  [[ "$output" != *"/Stop:"* ]]
}

@test "printed text outside Orca and exit 1 with Orca quit both fail" {
  write_one Stop noisy.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/Stop: printed 'hello' (must print nothing or {})"* ]]
  [[ "$output" == *"orca-quit/Stop: exit 1 (must fail open with exit 0)"* ]]
}

@test "a slow hook passes inside the budget and fails past it" {
  write_one Stop slow.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 5
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 1 Orca hook command(s) fail open on 1 event(s) within 5s"* ]]
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 0.5
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/Stop: still running after 0.5s"* ]]
}

@test "codex hooks.json: a second Orca hook on Stop is a duplicate" {
  jq -n --arg orca "$(orca_cmd fail-open.sh)" '{hooks: {
    Stop: [{hooks: [{type: "command", command: $orca}]}, {hooks: [{type: "command", command: $orca}]}]
  }}' > "$TEST_DIR/hooks.json"
  run "$CLI" --codex "$TEST_DIR/hooks.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL codex: duplicate Orca hooks on Stop (2)"* ]]
}

@test "a missing --claude file fails; missing default files are skipped" {
  run "$CLI" --claude "$TEST_DIR/typo.json"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: $TEST_DIR/typo.json not found"* ]]
  [[ "$output" == *"skip codex"* ]]
  run "$CLI"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip claude"* ]]
}

@test "an Orca hook in an unexpected shape fails instead of being skipped" {
  jq -n --arg c "$(orca_cmd fail-open.sh)" '{hooks: {Stop: [{type: "command", command: $c}]}}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: 1 Orca hook(s) in an unexpected shape were not checked"* ]]
}

@test "an unknown argument exits 2" {
  run "$CLI" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown argument: --bogus"* ]]
}

@test "a flag with no value exits 2" {
  for flag in --claude --codex --budget; do
    run "$CLI" "$flag"
    echo "$flag: $output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"orca-hook-check: $flag needs a value (see --help)"* ]]
  done
}

@test "the hook counts are read without a here-string" {
  # A here-string needs a temp file; when bash could not write one, the
  # counts came back blank and the file passed as ok.
  run grep -c '<<<' "$CLI"
  [ "$output" = 0 ]
}

@test "--help prints usage" {
  run "$CLI" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: orca-hook-check"* ]]
}

# codex_root_cmd: Orca's Codex command form, reduced: it runs
# $ORCA_AGENT_HOOK_ROOT/agent-hooks/codex-hook.sh only when the root is set.
# shellcheck disable=SC2016 # expanded by the hook's shell, not here
codex_root_cmd() { printf '%s' ': ~/.orca/agent-hooks/codex-hook.sh; if [ -n "${ORCA_AGENT_HOOK_ROOT-}" ]; then /bin/sh "${ORCA_AGENT_HOOK_ROOT}/agent-hooks/codex-hook.sh"; fi'; }

@test "a command that reads ORCA_AGENT_HOOK_ROOT is probed with Orca quit and the root set" {
  mkdir -p "$HOME/.orca/agent-hooks"
  cp "$FIX/decides-without-socket.sh" "$HOME/.orca/agent-hooks/codex-hook.sh"
  jq -n --arg c "$(codex_root_cmd)" '{hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' > "$TEST_DIR/hooks.json"
  run "$CLI" --codex "$TEST_DIR/hooks.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL codex hook 1 orca-quit-root/Stop: printed '{\"decision\":\"block\""* ]]
  cp "$FIX/fail-open.sh" "$HOME/.orca/agent-hooks/codex-hook.sh"
  run "$CLI" --codex "$TEST_DIR/hooks.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"fail open on 1 event(s) within 3s (outside Orca and with Orca quit, also with its root set)"* ]]
}

@test "each event's payload carries the field that event sends" {
  jq -n --arg c "$(orca_cmd needs-event-fields.sh)" '{hooks: {
    UserPromptSubmit: [{hooks: [{type: "command", command: $c}]}],
    PostToolUse: [{hooks: [{type: "command", command: $c}]}],
    Notification: [{hooks: [{type: "command", command: $c}]}]
  }}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 1 Orca hook command(s) fail open on 3 event(s)"* ]]
}

@test "a permission rule that names Orca's path is not a hook" {
  jq -n --arg c "$(orca_cmd fail-open.sh)" '{permissions: {allow: ["Read(~/.orca/agent-hooks/**)"]},
    hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 1 Orca hooks on 1 events, one per event; 0 other hooks kept"* ]]
}

@test "the ok line names the resume probe only when SessionStart was probed" {
  write_one Stop fail-open.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"fail open on 1 event(s) within 3s (outside Orca and with Orca quit)"* ]]
  [[ "$output" != *"SessionStart"* ]]
}

@test "--help works after other arguments" {
  run "$CLI" --no-probe --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: orca-hook-check"* ]]
}
