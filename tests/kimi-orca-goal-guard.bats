#!/usr/bin/env bats
# PreToolUse Kimi hook + installer: goal mode cannot be steered or cancelled
# over Orca's ACP transport, so starting or resuming a goal inside Orca is
# blocked while terminal/OpenCode goals and terminal UpdateGoal calls stay free.

HOOK="$BATS_TEST_DIRNAME/../agent-hooks/kimi-orca-goal-guard.sh"
INSTALLER="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_kimi-orca-goal-guard.sh"

setup() {
  export TEST_HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$TEST_HOME/.kimi-code" "$TEST_HOME/.config/dotfiles/hooks"
  ln -s "$HOOK" "$TEST_HOME/.config/dotfiles/hooks/kimi-orca-goal-guard.sh"
}

_run_hook() {
  local json="$1"
  shift
  run env -u ORCA_STRUCTURED_SESSION -u ORCA_AGENT_SESSION_ID "$@" \
    bash -c 'printf "%s" "$1" | bash "$2"' _ "$json" "$HOOK"
}

@test "allows CreateGoal outside Orca" {
  _run_hook '{"tool_name":"CreateGoal","tool_input":{"objective":"ship it"}}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "blocks CreateGoal when ORCA_STRUCTURED_SESSION=1" {
  _run_hook '{"tool_name":"CreateGoal","tool_input":{"objective":"weekly plants"}}' ORCA_STRUCTURED_SESSION=1
  [ "$status" -eq 2 ]
  [[ "$output" == *"Kimi goal mode drops follow-ups in Orca chats"* ]]
  [[ "$output" == *"normal turns"* ]]
  [[ "$output" == *"kimi-goal"* ]]
}

@test "blocks CreateGoal when ORCA_AGENT_SESSION_ID is set" {
  _run_hook '{"tool_name":"CreateGoal","tool_input":{"objective":"weekly plants"}}' ORCA_AGENT_SESSION_ID=abc-123
  [ "$status" -eq 2 ]
  [[ "$output" == *"Kimi goal mode drops follow-ups in Orca chats"* ]]
}

@test "blocks UpdateGoal active in Orca but allows complete and blocked" {
  _run_hook '{"tool_name":"UpdateGoal","tool_input":{"status":"active"}}' ORCA_STRUCTURED_SESSION=1
  [ "$status" -eq 2 ]
  [[ "$output" == *"Kimi goal mode drops follow-ups in Orca chats"* ]]

  for state in complete blocked; do
    _run_hook "{\"tool_name\":\"UpdateGoal\",\"tool_input\":{\"status\":\"$state\"}}" ORCA_STRUCTURED_SESSION=1
    [ "$status" -eq 0 ]
  done
}

@test "allows UpdateGoal active outside Orca" {
  _run_hook '{"tool_name":"UpdateGoal","tool_input":{"status":"active"}}'
  [ "$status" -eq 0 ]
}

@test "allows other tools and malformed input in Orca" {
  _run_hook '{"tool_name":"Bash","tool_input":{"command":"echo CreateGoal"}}' ORCA_STRUCTURED_SESSION=1
  [ "$status" -eq 0 ]
  _run_hook 'not json' ORCA_STRUCTURED_SESSION=1
  [ "$status" -eq 0 ]
  _run_hook '{}' ORCA_STRUCTURED_SESSION=1
  [ "$status" -eq 0 ]
}

@test "installer adds one marked block, preserves Orca hooks, and is idempotent" {
  cat > "$TEST_HOME/.kimi-code/config.toml" <<'TOML'
default_model = "kimi-code/k3.1-pro"

# >>> orca-managed-kimi-hooks (managed by Orca; do not edit) >>>
[[hooks]]
event = "PreToolUse"
command = "/bin/sh '/Users/test/.orca/agent-hooks/kimi-hook.sh'"
timeout = 10
# <<< orca-managed-kimi-hooks <<<
TOML

  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER" --check
  [ "$status" -eq 0 ]

  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^# >>> dotfiles-kimi-orca-goal-guard ' "$TEST_HOME/.kimi-code/config.toml")" -eq 1 ]
  [ "$(grep -c '^# >>> orca-managed-kimi-hooks ' "$TEST_HOME/.kimi-code/config.toml")" -eq 1 ]
  grep -q 'default_model = "kimi-code/k3.1-pro"' "$TEST_HOME/.kimi-code/config.toml"
  grep -q 'matcher = "^(CreateGoal|UpdateGoal)$"' "$TEST_HOME/.kimi-code/config.toml"
  grep -qF "command = \"/bin/bash \\\"$TEST_HOME/.config/dotfiles/hooks/kimi-orca-goal-guard.sh\\\"\"" "$TEST_HOME/.kimi-code/config.toml"

  python3 -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb")); assert len(d["hooks"]) == 2' \
    "$TEST_HOME/.kimi-code/config.toml"
}

@test "installer replaces duplicate or stale guard blocks with one current block" {
  cat > "$TEST_HOME/.kimi-code/config.toml" <<'TOML'
# >>> dotfiles-kimi-orca-goal-guard (managed by dotfiles; do not edit) >>>
[[hooks]]
event = "PreToolUse"
matcher = "^CreateGoal$"
command = "/old/path.sh"
# <<< dotfiles-kimi-orca-goal-guard <<<

[thinking]
enabled = true

# >>> dotfiles-kimi-orca-goal-guard (managed by dotfiles; do not edit) >>>
[[hooks]]
event = "PreToolUse"
command = "/old/path.sh"
# <<< dotfiles-kimi-orca-goal-guard <<<
TOML

  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^# >>> dotfiles-kimi-orca-goal-guard ' "$TEST_HOME/.kimi-code/config.toml")" -eq 1 ]
  grep -q 'enabled = true' "$TEST_HOME/.kimi-code/config.toml"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER" --check
  [ "$status" -eq 0 ]
}

@test "installer refuses invalid TOML without modifying it and skips missing config" {
  printf 'model = [\n' > "$TEST_HOME/.kimi-code/config.toml"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -ne 0 ]
  [ "$(cat "$TEST_HOME/.kimi-code/config.toml")" = 'model = [' ]

  rm "$TEST_HOME/.kimi-code/config.toml"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_HOME/.kimi-code/config.toml" ]
}

@test "doctor check runs the installer in check mode" {
  printf 'default_model = "kimi-code/k3.1-pro"\n' > "$TEST_HOME/.kimi-code/config.toml"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER" --check
  [ "$status" -eq 1 ]
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  rm "$TEST_HOME/.config/dotfiles/hooks/kimi-orca-goal-guard.sh"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER" --check
  [ "$status" -eq 1 ]
}

@test "hook is linked by run_after_agent-hooks.sh and budgeted" {
  local root="$BATS_TEST_DIRNAME/.."
  grep -q 'kimi-orca-goal-guard.sh' "$root/.chezmoiscripts/run_after_agent-hooks.sh"
  grep -q '^hook-kimi-orca-goal-guard' "$root/config/perf-budget.tsv"
  grep -q 'local-ai.kimi_orca_goal_guard' "$root/modules/local-ai/doctor.sh"
}

@test "installer writes through a linked config.toml and keeps the link" {
  mkdir -p "$TEST_HOME/own"
  printf 'default_model = "a"\n' > "$TEST_HOME/own/kimi.toml"
  ln -s "$TEST_HOME/own/kimi.toml" "$TEST_HOME/.kimi-code/config.toml"

  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  [ -L "$TEST_HOME/.kimi-code/config.toml" ]
  grep -q '^# >>> dotfiles-kimi-orca-goal-guard ' "$TEST_HOME/own/kimi.toml"
}

@test "installer handles an inline hooks list and never stops the apply" {
  local config="$TEST_HOME/.kimi-code/config.toml"
  printf 'default_model = "a"\nhooks = []  # none yet\n\n[thinking]\nenabled = true\n' > "$config"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  python3 -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb")); assert len(d["hooks"]) == 1 and d["thinking"]["enabled"] and d["default_model"] == "a"' "$config"

  printf 'hooks = [{ event = "Stop", command = "true" }]\n' > "$config"
  cp "$config" "$TEST_HOME/before"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  [[ "$output" == *"goal guard was not added"* ]]
  [[ "$output" != *"goal guard wired"* ]]
  cmp "$TEST_HOME/before" "$config"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER" --check
  [ "$status" -eq 1 ]
}

@test "installer without tomllib leaves an inline hooks list untouched" {
  local config="$TEST_HOME/.kimi-code/config.toml"
  mkdir -p "$TEST_HOME/notoml"
  printf 'raise ImportError("no tomllib")\n' > "$TEST_HOME/notoml/tomllib.py"
  printf 'matrix = [\n  [1],\n]\nhooks = [{ event = "Stop", command = "true" }]\n' > "$config"
  cp "$config" "$TEST_HOME/before"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" PYTHONPATH="$TEST_HOME/notoml" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  [[ "$output" == *"goal guard was not added"* ]]
  cmp "$TEST_HOME/before" "$config"

  printf 'hooks = []\n' > "$config"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" PYTHONPATH="$TEST_HOME/notoml" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  grep -q '^\[\[hooks\]\]' "$config"
  [ "$(grep -c '^hooks = ' "$config")" -eq 0 ]
}

@test "installer keeps a hooks line inside a multi-line string" {
  local config="$TEST_HOME/.kimi-code/config.toml"
  printf 'note = """\nhooks = []\n"""\n' > "$config"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  grep -qx 'hooks = \[\]' "$config"
  grep -q '^\[\[hooks\]\]' "$config"
}

@test "installer keeps a hooks line under a table name with brackets" {
  local config="$TEST_HOME/.kimi-code/config.toml"
  printf '["a[b]"]\nhooks = []\n' > "$config"
  run env -u KIMI_CODE_HOME HOME="$TEST_HOME" bash "$INSTALLER"
  [ "$status" -eq 0 ]
  grep -qx 'hooks = \[\]' "$config"
  grep -q '^\[\[hooks\]\]' "$config"
}
