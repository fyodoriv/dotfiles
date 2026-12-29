#!/usr/bin/env bats
# Tests for .chezmoiscripts/run_after_claude-settings-env.sh — pins
# AGENT_GUARD_DEPTH_MAX=2 and CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000 in
# ~/.claude/settings.json env.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME/.claude" "$HOME/.local/bin"
  touch "$HOME/.local/bin/claude"
  SCRIPT="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-settings-env.sh"
}

teardown() { rm -rf "$TEST_DIR"; }

@test "writes AGENT_GUARD_DEPTH_MAX=2 when settings.json is missing" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_DEPTH_MAX' "$HOME/.claude/settings.json")" = "2" ]
}

@test "keeps other keys and other env values" {
  echo '{"model":"m","env":{"FOO":"bar","AGENT_GUARD_DEPTH_MAX":"1"}}' > "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_DEPTH_MAX' "$HOME/.claude/settings.json")" = "2" ]
  [ "$(jq -r '.env.FOO' "$HOME/.claude/settings.json")" = "bar" ]
  [ "$(jq -r '.model' "$HOME/.claude/settings.json")" = "m" ]
}

@test "is a no-op when the value is already set" {
  echo '{"env":{"AGENT_GUARD_AGENT_MAX":"10","AGENT_GUARD_AGENT_TOKENS_MAX":"25000000","AGENT_GUARD_DEPTH_MAX":"2","AGENT_GUARD_LIMIT_ASK_PERCENT":"95","AGENT_GUARD_LIMIT_DENY_PERCENT":"98","AGENT_GUARD_ROLLING_MAX":"40","CLAUDE_CODE_AUTO_COMPACT_WINDOW":"200000","CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS":"1"}}' > "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "skips when Claude Code is not installed" {
  rm "$HOME/.local/bin/claude"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -f "$HOME/.claude/settings.json" ]
}

@test "invalid settings warn and leave the file unchanged without stopping apply" {
  local S="$HOME/.claude/settings.json"
  for bad in '{"model":"x",}' '[1]' '{} {}'; do
    printf '%s' "$bad" > "$S"
    cp "$S" "$TEST_DIR/before"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"⚠"*"settings.json"*"refusing to overwrite"* ]]
    cmp "$TEST_DIR/before" "$S"
  done
}

@test "an empty file gets the pin" {
  : > "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_DEPTH_MAX' "$HOME/.claude/settings.json")" = "2" ]
}

@test "file mode survives a rewrite" {
  echo '{}' > "$HOME/.claude/settings.json"
  chmod 640 "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(stat -f '%Lp' "$HOME/.claude/settings.json" 2>/dev/null || stat -c '%a' "$HOME/.claude/settings.json")" = "640" ]
}

@test "a symlink survives and its target gets the pin" {
  mkdir -p "$TEST_DIR/real"
  echo '{"a":1}' > "$TEST_DIR/real/settings.json"
  ln -s "$TEST_DIR/real/settings.json" "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$HOME/.claude/settings.json" ]
  [ "$(jq -r '.env.AGENT_GUARD_DEPTH_MAX' "$TEST_DIR/real/settings.json")" = "2" ]
  [ "$(jq -r '.a' "$TEST_DIR/real/settings.json")" = "1" ]
}

@test "running twice gives no change the second time" {
  echo '{"model":"m"}' > "$HOME/.claude/settings.json"
  bash "$SCRIPT"
  cp "$HOME/.claude/settings.json" "$TEST_DIR/once"
  run bash "$SCRIPT"
  [ -z "$output" ]
  cmp "$TEST_DIR/once" "$HOME/.claude/settings.json"
}

@test "non-string env values and other keys are kept" {
  echo '{"env":{"N":3,"B":true,"O":{"x":1}},"hooks":{"k":[1]}}' > "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.env.N, .env.B, .env.O, .hooks' "$HOME/.claude/settings.json" | tr '\n' ' ')" = '3 true {"x":1} {"k":[1]} ' ]
}

@test "--print-desired prints the pinned env" {
  run bash "$SCRIPT" --print-desired
  [ "$output" = '{"AGENT_GUARD_AGENT_MAX":"10","AGENT_GUARD_AGENT_TOKENS_MAX":"25000000","AGENT_GUARD_DEPTH_MAX":"2","AGENT_GUARD_LIMIT_ASK_PERCENT":"95","AGENT_GUARD_LIMIT_DENY_PERCENT":"98","AGENT_GUARD_ROLLING_MAX":"40","CLAUDE_CODE_AUTO_COMPACT_WINDOW":"200000","CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS":"1"}' ]
}

@test "writes the auto-compact window" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW' "$HOME/.claude/settings.json")" = "200000" ]
}

@test "turns on agent teams (owner 2026-12-03)" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS' "$HOME/.claude/settings.json")" = "1" ]
}

@test "an apply moves an installed 350000 window to 200000" {
  echo '{"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"350000"}}' > "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW' "$HOME/.claude/settings.json")" = "200000" ]
}

@test "an apply replaces a window a person set in settings.json env, not autoCompactWindow" {
  echo '{"autoCompactWindow":600000,"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"500000"}}' > "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW' "$HOME/.claude/settings.json")" = "200000" ]
  [ "$(jq -r '.autoCompactWindow' "$HOME/.claude/settings.json")" = "600000" ]
}

@test "auto-compact runs at least 30k below the guard's first warning line" {
  # agent-usage-guard warns at AGENT_GUARD_CONTEXT_WARN (default 300000),
  # limits tool calls at AGENT_GUARD_TOOL_CONTEXT (400000) and asks at
  # AGENT_GUARD_CONTEXT_HARD (500000). Compaction must come before all three.
  want="$(bash "$SCRIPT" --print-desired)"
  window="$(printf '%s' "$want" | jq -r '.CLAUDE_CODE_AUTO_COMPACT_WINDOW | tonumber')"
  warn="$(printf '%s' "$want" | jq -r '.AGENT_GUARD_CONTEXT_WARN // "300000" | tonumber')"
  [ "$window" -ge 100000 ]
  [ $((warn - window)) -ge 30000 ]
}

@test "pins AGENT_GUARD_AGENT_MAX=10 so 10 agents can run at once (owner 2026-11-06)" {
  rm -f "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_MAX' "$HOME/.claude/settings.json")" = "10" ]
}

@test "success message lists every pinned key" {
  rm -f "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [[ "$output" == *"AGENT_GUARD_AGENT_MAX=10"* ]]
}

@test "pins AGENT_GUARD_AGENT_TOKENS_MAX=25000000 for the larger agent limit (owner 2026-11-06)" {
  rm -f "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_AGENT_TOKENS_MAX' "$HOME/.claude/settings.json")" = "25000000" ]
}

@test "pins the guard limit cutoffs at 95/98 so only Claude's own limit stops agents (2026-11-08)" {
  rm -f "$HOME/.claude/settings.json"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_LIMIT_ASK_PERCENT' "$HOME/.claude/settings.json")" = "95" ]
  [ "$(jq -r '.env.AGENT_GUARD_LIMIT_DENY_PERCENT' "$HOME/.claude/settings.json")" = "98" ]
  [ "$(jq -r '.env.AGENT_GUARD_ROLLING_MAX' "$HOME/.claude/settings.json")" = "40" ]
}
