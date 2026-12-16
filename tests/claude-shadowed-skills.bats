#!/usr/bin/env bats
# Tests for .chezmoiscripts/run_after_claude-shadowed-skills.sh and the
# claude.shadowed_skills doctor check.
# Every test runs in a scratch HOME (test-process scope, removed in teardown).

load test_helper

SCRIPT_REL=".chezmoiscripts/run_after_claude-shadowed-skills.sh"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export DOTFILES_DIR="$TEST_DIR/dotfiles"
  mkdir -p "$HOME/.claude/skills" "$DOTFILES_DIR/.chezmoiscripts" "$TEST_DIR/bin" "$TEST_DIR/src"
  cp "$BATS_TEST_DIRNAME/../$SCRIPT_REL" "$DOTFILES_DIR/$SCRIPT_REL"
  # The doctor sources the whole module; the other run_after scripts it calls
  # are absent here, so their checks fail quietly and are ignored.
  unset DOTFILES_CLAUDE_SHADOWED_SKILLS XDG_STATE_HOME
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/bin/chezmoi"
  chmod +x "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH"
  S="$HOME/.claude/settings.json"
  SYNCED="$HOME/.claude/skills/synced/acct_org"
  RPM="$HOME/Library/Application Support/Claude/local-agent-mode-sessions/acct/org/rpm"
  STATE="$HOME/.local/state/dotfiles/shadowed-skills.keys"

  checks=()
  check() { if eval "$3" >/dev/null 2>&1; then checks+=("pass $1"); else checks+=("fail $1|$2"); fi; }
  check_advisory() { check "$@"; }
}

teardown() { rm -rf "$TEST_DIR"; }

result_for() { local c; for c in "${checks[@]}"; do [[ "$c" == *" $1"* ]] && printf '%s\n' "$c"; done; return 0; }
run_doctor() { checks=(); source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"; }

# An agentbrew skill: a symlink into a source folder.
agentbrew_skill() {
  mkdir -p "$TEST_DIR/src/$1"
  echo "# $1" > "$TEST_DIR/src/$1/SKILL.md"
  ln -s "$TEST_DIR/src/$1" "$HOME/.claude/skills/$1"
}
# An account-synced plain skill listed in the manifest.
synced_skill() {
  mkdir -p "$SYNCED/$1"
  echo "# $1" > "$SYNCED/$1/SKILL.md"
  local cur='{"skills":[]}'
  [ -f "$SYNCED/manifest.json" ] && cur="$(cat "$SYNCED/manifest.json")"
  printf '%s' "$cur" | jq --arg n "$1" '.skills += [{name: $n, source: "plugin"}]' > "$SYNCED/manifest.json"
}
# A Claude Desktop plugin with one skill of the same name.
desktop_plugin() {
  mkdir -p "$RPM/plugin_$1/skills/$1"
  echo "# $1" > "$RPM/plugin_$1/skills/$1/SKILL.md"
  local cur='{"plugins":[]}'
  [ -f "$RPM/manifest.json" ] && cur="$(cat "$RPM/manifest.json")"
  printf '%s' "$cur" | jq --arg n "$1" '.plugins += [{id: ("plugin_" + $n), name: $n}]' > "$RPM/manifest.json"
}

@test "apply turns off the synced and Desktop copies and keeps the agentbrew name on" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  desktop_plugin gift-ideas
  echo '{"model":"m","skillOverrides":{"x":"off"}}' > "$S"
  run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.skillOverrides["anthropic-skills:gift-ideas"]' "$S")" = "off" ]
  [ "$(jq -r '.skillOverrides["gift-ideas:gift-ideas"]' "$S")" = "off" ]
  [ "$(jq -r '.skillOverrides["gift-ideas"]' "$S")" = "null" ]
  [ "$(jq -r '.skillOverrides.x' "$S")" = "off" ]
  [ "$(jq -r '.model' "$S")" = "m" ]
  # Synced files stay: the app owns them.
  [ -f "$SYNCED/gift-ideas/SKILL.md" ]
  [ -f "$RPM/plugin_gift-ideas/skills/gift-ideas/SKILL.md" ]
}

@test "a synced skill with no agentbrew twin is left alone" {
  agentbrew_skill other
  synced_skill docs
  desktop_plugin design
  run bash "$DOTFILES_DIR/$SCRIPT_REL" --print-keys
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ ! -e "$S" ]
}

@test "a plain folder in ~/.claude/skills is not treated as an agentbrew skill" {
  mkdir -p "$HOME/.claude/skills/gift-ideas"
  echo x > "$HOME/.claude/skills/gift-ideas/SKILL.md"
  synced_skill gift-ideas
  run bash "$DOTFILES_DIR/$SCRIPT_REL" --print-keys
  [ -z "$output" ]
}

@test "apply is idempotent: a second run leaves the file untouched" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  before="$(cat "$S")"
  run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$S")" = "$before" ]
}

@test "keep mode changes nothing" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  DOTFILES_CLAUDE_SHADOWED_SKILLS=keep run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$status" -eq 0 ]
  [ ! -e "$S" ]
}

@test "an override is removed once agentbrew drops the skill (#1059)" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  echo '{"skillOverrides":{"x":"off"}}' > "$S"
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$(cat "$STATE")" = "anthropic-skills:gift-ideas" ]
  rm "$HOME/.claude/skills/gift-ideas"
  run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed: anthropic-skills:gift-ideas"* ]]
  [ "$(jq -c '.skillOverrides' "$S")" = '{"x":"off"}' ]
  [ ! -e "$STATE" ]
}

@test "the last removed override drops the empty skillOverrides object" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  echo '{"model":"m"}' > "$S"
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  rm "$HOME/.claude/skills/gift-ideas"
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$(jq -c . "$S")" = '{"model":"m"}' ]
}

@test "keep mode removes the overrides apply set, then changes nothing" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  DOTFILES_CLAUDE_SHADOWED_SKILLS=keep run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.skillOverrides["anthropic-skills:gift-ideas"]' "$S")" = "null" ]
  [ ! -e "$STATE" ]
  before="$(cat "$S")"
  DOTFILES_CLAUDE_SHADOWED_SKILLS=keep run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ -z "$output" ]
  [ "$(cat "$S")" = "$before" ]
}

@test "overrides the owner set are never removed" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  # Not recorded by apply: the owner's own key.
  echo '{"skillOverrides":{"anthropic-skills:docs":"off"}}' > "$S"
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  # Recorded, but the owner switched it on again.
  jq '.skillOverrides["anthropic-skills:gift-ideas"] = "on"' "$S" > "$S.new"
  mv "$S.new" "$S"
  rm "$HOME/.claude/skills/gift-ideas"
  run bash "$DOTFILES_DIR/$SCRIPT_REL"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.skillOverrides["anthropic-skills:docs"]' "$S")" = "off" ]
  [ "$(jq -r '.skillOverrides["anthropic-skills:gift-ideas"]' "$S")" = "on" ]
  [ ! -e "$STATE" ]
}

@test "invalid settings warn and leave the file unchanged without stopping apply" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  for bad in '{"model":"x",}' '[1]' '{} {}'; do
    printf '%s' "$bad" > "$S"
    cp "$S" "$TEST_DIR/before"
    run bash "$DOTFILES_DIR/$SCRIPT_REL"
    [ "$status" -eq 0 ]
    [[ "$output" == *"⚠"*"settings.json"*"refusing to overwrite"* ]]
    cmp "$TEST_DIR/before" "$S"
  done
}

@test "doctor fails while a shadowing copy is on and passes after apply" {
  agentbrew_skill gift-suggestions
  desktop_plugin gift-suggestions
  echo '{}' > "$S"
  run_doctor
  [[ "$(result_for claude.shadowed_skills)" == fail* ]]
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  run_doctor
  [[ "$(result_for claude.shadowed_skills)" == pass* ]]
}

@test "doctor passes when nothing shadows an agentbrew skill" {
  agentbrew_skill gift-ideas
  run_doctor
  [[ "$(result_for claude.shadowed_skills)" == pass* ]]
}

@test "doctor fails while a stale override stays off and passes after apply" {
  agentbrew_skill gift-ideas
  synced_skill gift-ideas
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  rm "$HOME/.claude/skills/gift-ideas"
  run bash "$DOTFILES_DIR/$SCRIPT_REL" --print-stale
  [ "$output" = "anthropic-skills:gift-ideas" ]
  run_doctor
  [[ "$(result_for claude.shadowed_skills)" == fail* ]]
  bash "$DOTFILES_DIR/$SCRIPT_REL"
  run_doctor
  [[ "$(result_for claude.shadowed_skills)" == pass* ]]
}
