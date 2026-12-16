#!/usr/bin/env bats
# bin/orca-hook-check (#926): agentbrew and the Orca app both write hooks into
# ~/.claude/settings.json and ~/.codex/hooks.json. Orca's entries must stay one
# per event and fail open: exit 0, print nothing or {}, finish in time. The
# fixtures in tests/fixtures/orca-hooks stand in for Orca's hook scripts.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  unset CLAUDE_CONFIG_DIR CODEX_HOME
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

@test "CODEX_HOME selects the Codex hooks file" {
  export CODEX_HOME="$HOME/alt codex"
  mkdir -p "$CODEX_HOME"
  write_one Stop decides-without-socket.sh
  mv "$TEST_DIR/settings.json" "$CODEX_HOME/hooks.json"
  run "$CLI" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL codex hook 1 orca-quit/Stop: printed"* ]]
}

@test "CLAUDE_CONFIG_DIR selects the Claude settings file" {
  export CLAUDE_CONFIG_DIR="$TEST_DIR"
  write_one Stop decides-without-socket.sh
  run "$CLI" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude hook 1 orca-quit/Stop: printed"* ]]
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

@test "a statusMessage that repeats the Orca path counts once and still allows the probe" {
  jq -n --arg c "$(orca_cmd fail-open.sh)" '{hooks: {Stop: [{hooks: [
    {type: "command", command: $c, statusMessage: "Orca: ~/.orca/agent-hooks/claude-hook.sh"}
  ]}]}}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 1 Orca hooks on 1 events"* ]]
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 Orca hook command(s) fail open on 1 event(s)"* ]]
}

@test "a repeated Orca path in a hook leaves one misplaced path to report" {
  jq -n --arg c "$(orca_cmd fail-open.sh)" '{hooks: {Stop: [
    {hooks: [{type: "command", command: $c, statusMessage: $c}]},
    {type: "command", command: $c}
  ]}}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: 1 Orca hook(s) in an unexpected shape were not checked"* ]]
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

# fake_jq CALL: put a jq first on PATH that runs the real one but prints
# nothing for the call whose first argument is CALL (-r: the hook counts,
# -j: the hooks to probe), as a failed temp-file write once did.
fake_jq() {
  local real
  real="$(command -v jq)"
  mkdir -p "$TEST_DIR/bin"
  printf '#!/bin/bash\n[ "$1" = "%s" ] && exit 0\nexec "%s" "$@"\n' "$1" "$real" > "$TEST_DIR/bin/jq"
  chmod +x "$TEST_DIR/bin/jq"
  PATH="$TEST_DIR/bin:$PATH"
}

@test "blank hook counts fail the file instead of passing it" {
  write_one Stop fail-open.sh
  fake_jq -r
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: could not count the hooks in $TEST_DIR/settings.json"* ]]
}

@test "Orca hooks that cannot be listed for the probe fail the file" {
  write_one Stop fail-open.sh
  fake_jq -j
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: could not probe its Orca hooks"* ]]
}

@test "a missing jq exits 2" {
  mkdir -p "$TEST_DIR/empty-path"
  run env PATH="$TEST_DIR/empty-path" "$CLI"
  echo "$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"orca-hook-check: jq is required"* ]]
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
  [[ "$output" == *"fail open on 1 event(s) within 3s (outside Orca, with Orca quit and after a crash; the quit and crash runs again with its root set)"* ]]
}

@test "a command that reads ORCA_AGENT_HOOK_ROOT is probed after a crash with the root set (#1043)" {
  # The rooted branch blocks only on a stale endpoint file. Neither the
  # crash run (no root) nor the quit-root run (no file) reaches it.
  mkdir -p "$HOME/.orca/agent-hooks"
  cp "$FIX/stale-endpoint.sh" "$HOME/.orca/agent-hooks/codex-hook.sh"
  jq -n --arg c "$(codex_root_cmd)" '{hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' > "$TEST_DIR/hooks.json"
  run "$CLI" --codex "$TEST_DIR/hooks.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL codex hook 1 orca-crashed-root/Stop: exit 2 (must fail open with exit 0)"* ]]
  [[ "$output" != *"orca-crashed/Stop"* ]]
  [[ "$output" != *"orca-quit-root/Stop"* ]]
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
  [[ "$output" == *"fail open on 1 event(s) within 3s (outside Orca, with Orca quit and after a crash)"* ]]
  [[ "$output" != *"SessionStart"* ]]
}

@test "stale endpoint: a hook that blocks when a crashed Orca left endpoint.env fails" {
  write_one Stop stale-endpoint.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude hook 1 orca-crashed/Stop: exit 2 (must fail open with exit 0)"* ]]
  [[ "$output" != *"outside-orca/Stop"* ]]
  [[ "$output" != *"orca-quit/Stop"* ]]
}

@test "raw-json-v1: only the crash probe triggers a transport-specific failure" {
  write_one PreToolUse blocks-on-raw-json.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude hook 1 orca-crashed/PreToolUse: exit 2"* ]]
  [[ "$output" != *"outside-orca/PreToolUse"* ]]
  [[ "$output" != *"orca-quit/PreToolUse"* ]]
}

@test "background child: a hook that exits but keeps stdout open fails at the budget" {
  write_one Stop background-child.sh
  start=$SECONDS
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 1
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/Stop: exited, but a background child kept stdout open after 1s"* ]]
  [[ "$output" == *"orca-crashed/Stop: exited, but a background child kept stdout open after 1s"* ]]
  # 3 runs hit the 1s budget; the 20s child never runs out.
  [ $((SECONDS - start)) -lt 15 ]
}

@test "stdout: nothing and { } pass; {}{} fails" {
  jq -n --arg silent "$(orca_cmd silent.sh)" --arg spaced "$(orca_cmd spaced-object.sh)" '{hooks: {
    Stop: [{hooks: [{type: "command", command: $silent}]}],
    SessionStart: [{hooks: [{type: "command", command: $spaced}]}]
  }}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok claude: 2 Orca hook command(s) fail open on 2 event(s)"* ]]
  write_one Stop two-objects.sh
  run "$CLI" --claude "$TEST_DIR/settings.json" --budget 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"outside-orca/Stop: printed '{}{}' (must print nothing or {})"* ]]
}

@test "a missing --codex file fails" {
  run "$CLI" --codex "$TEST_DIR/typo.json"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL codex: $TEST_DIR/typo.json not found"* ]]
  [[ "$output" == *"skip claude"* ]]
}

@test "two different Orca commands on one event are a duplicate" {
  jq -n --arg a "$(orca_cmd fail-open.sh)" --arg b "$(orca_cmd silent.sh)" '{hooks: {
    Stop: [{hooks: [{type: "command", command: $a}]}, {hooks: [{type: "command", command: $b}]}]
  }}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude: duplicate Orca hooks on Stop (2)"* ]]
}

@test "a top-level note that names Orca's path is not a hook" {
  jq -n --arg c "$(orca_cmd fail-open.sh)" '{note: "Orca writes ~/.orca/agent-hooks/claude-hook.sh",
    hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' > "$TEST_DIR/settings.json"
  run "$CLI" --claude "$TEST_DIR/settings.json" --no-probe
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" != *"unexpected shape"* ]]
}

@test "--help works after other arguments" {
  run "$CLI" --no-probe --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: orca-hook-check"* ]]
}

@test "a hanging probe still has a deadline when Bash cannot create its job group" {
  # A missing group makes the old Bash watchdog's negative-PID kill fail.
  cat > "$TEST_DIR/missing-group" <<'SH'
kill() {
  if [ "$1" = -KILL ] && [ "$2" = -- ]; then return 1; fi
  builtin kill "$@"
}
SH
  # Record the sleeper PID so returning early alone cannot pass the test.
  mkdir -p "$TEST_DIR/fixtures"
  FIX="$TEST_DIR/fixtures"
  cat > "$FIX/hangs-without-socket.sh" <<'SH'
if [ -n "${ORCA_AGENT_HOOK_PORT:-}" ] && [ ! -r "$ORCA_AGENT_HOOK_ENDPOINT" ]; then
  echo $$ > "$HOME/sleeper"
  exec sleep 30
fi
if [ -r "${ORCA_AGENT_HOOK_ENDPOINT:-}" ]; then
  : > "$HOME/end"
fi
SH
  write_one Stop hangs-without-socket.sh
  run env BASH_ENV="$TEST_DIR/missing-group" "$CLI" --claude "$TEST_DIR/settings.json" --budget 1
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"orca-quit/Stop: still running after 1s"* ]]
  [ -s "$HOME/sleeper" ]
  python3 - "$HOME/sleeper" "$HOME/end" <<'PYTHON'
import os
import sys

elapsed = os.stat(sys.argv[2]).st_mtime_ns - os.stat(sys.argv[1]).st_mtime_ns
print(f"Hanging scenario took {elapsed / 1e9:.3f}s")
sys.exit(not 0 <= elapsed <= 2_000_000_000)
PYTHON
  state="$(ps -o stat= -p "$(cat "$HOME/sleeper")")" || state=""
  [[ -z "$state" || "$state" == *Z* ]]
}
