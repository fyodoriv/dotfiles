#!/bin/bash
# Pin Claude Code env values in ~/.claude/settings.json (the "env" object).
#
# AGENT_GUARD_DEPTH_MAX=2 lets the agent-usage-guard plugin (installed by
# agentbrew) allow nested subagents up to depth 2 instead of its default
# depth 1. Owner choice 2026-10-25.
#
# AGENT_GUARD_AGENT_MAX=10 lets the guard run 10 agents at once on this
# machine instead of its default 4. Owner choice 2026-11-06.
# AGENT_GUARD_AGENT_TOKENS_MAX=25000000 raises the subagent token budget per
# 10-minute window from 10M, in step with the agent limit. Owner 2026-11-06.
#
# AGENT_GUARD_LIMIT_ASK_PERCENT=95 and AGENT_GUARD_LIMIT_DENY_PERCENT=98 let
# subagents run until a Claude plan window is 95% used, not 80%. In a /goal
# run nobody can answer "ask", so the default 80% refused every review agent
# for 8 hours at 84% weekly use (2026-11-08). The owner expects only Claude's
# own limit. 98% still keeps the last 2% for the main session; the guard's
# wind-down notice moves to 98% too. The burn rule still applies.
# AGENT_GUARD_ROLLING_MAX=40 allows 40 agent starts per 10 minutes, not 12.
# One review fan-out (8 reviewers + 3 fixers) used all 12 (2026-11-08).
# The values above are defaults. The owner can approve other values for the
# AGENT_MAX, AGENT_TOKENS_MAX, DEPTH_MAX and ROLLING_MAX limits with
# `dotfiles guard-limits set` (2026-11-29); see GUARD_LIMITS_TABLE below.
#
# CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000 makes Claude Code compact a
# conversation before it reaches 200k tokens. Every turn reads the whole
# context again, and a trial at 200000 read 37% fewer tokens per turn
# (2026-12-29, dotfiles#1728). Compacting also keeps a /goal run below the
# guard's 400k tool-budget line, where nobody can answer (2026-10-25).
# Keep it at least 30k below the guard's 300k warning line
# (tests/claude-settings-env.bats).
#
# CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 turns on Claude Code agent teams
# (https://code.claude.com/docs/en/agent-teams): a lead session can start
# teammates that share a task list and message each other. Owner choice
# 2026-12-03. Side effect: a named subagent starts as a teammate in an
# interactive session. Set it to "0" here to turn teams off.
#
# Claude Code owns settings.json and writes other keys into it, so this script
# merges only the keys below with jq and keeps every other field. It writes
# through a symlink to its real target and keeps the file mode. Runs after
# every chezmoi apply. Idempotent. modules/claude/doctor.sh reads
# --print-desired to warn on drift.
set -euo pipefail

SETTINGS="$HOME/.claude/settings.json"

# Guard limits the owner approves with `dotfiles guard-limits set`
# (bin/dotfiles-guard-limits). One row per limit: key, default, hard ceiling.
# The ceiling is 4x the default; no approved value may pass it. Approved
# values live in ~/.config/dotfiles/guard-limits.env as KEY=VALUE lines. A
# missing file, an unknown key, or a value that is not a whole number from 1
# to the ceiling means the default. Only HOME locates the file: no env var
# can point this script at another file.
GUARD_LIMITS_TABLE='AGENT_GUARD_AGENT_MAX 10 40
AGENT_GUARD_AGENT_TOKENS_MAX 25000000 100000000
AGENT_GUARD_DEPTH_MAX 2 8
AGENT_GUARD_ROLLING_MAX 40 160'
GUARD_LIMITS_FILE="$HOME/.config/dotfiles/guard-limits.env"

# _guard_limit <key>: prints "<value> <default> <ceiling> <source>", where
# source is default, approved, or ignored (the file has a bad value).
_guard_limit() {
  local want="$1" key def ceil line val source
  while read -r key def ceil; do
    [ "$key" = "$want" ] || continue
    val="$def" source=default
    if [ -f "$GUARD_LIMITS_FILE" ]; then
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in "$key="*) ;; *) continue ;; esac
        line="${line#"$key="}"
        if [[ "$line" =~ ^[1-9][0-9]{0,11}$ ]] && [ "$line" -le "$ceil" ]; then
          val="$line" source=approved
        else
          val="$def" source=ignored
        fi
      done < "$GUARD_LIMITS_FILE"
    fi
    printf '%s %s %s %s\n' "$val" "$def" "$ceil" "$source"
    return 0
  done <<< "$GUARD_LIMITS_TABLE"
  return 1
}

_guard_value() { local v _; read -r v _ < <(_guard_limit "$1"); printf '%s' "$v"; }

if [ "${1:-}" = "--print-limits" ]; then
  # key, value, default, ceiling, source; tab-separated, for the CLI.
  while read -r key _ _; do
    read -r v d c s < <(_guard_limit "$key")
    printf '%s\t%s\t%s\t%s\t%s\n' "$key" "$v" "$d" "$c" "$s"
  done <<< "$GUARD_LIMITS_TABLE"
  exit 0
fi

DESIRED_ENV="{\"AGENT_GUARD_AGENT_MAX\":\"$(_guard_value AGENT_GUARD_AGENT_MAX)\",\"AGENT_GUARD_AGENT_TOKENS_MAX\":\"$(_guard_value AGENT_GUARD_AGENT_TOKENS_MAX)\",\"AGENT_GUARD_DEPTH_MAX\":\"$(_guard_value AGENT_GUARD_DEPTH_MAX)\",\"AGENT_GUARD_LIMIT_ASK_PERCENT\":\"95\",\"AGENT_GUARD_LIMIT_DENY_PERCENT\":\"98\",\"AGENT_GUARD_ROLLING_MAX\":\"$(_guard_value AGENT_GUARD_ROLLING_MAX)\",\"CLAUDE_CODE_AUTO_COMPACT_WINDOW\":\"200000\",\"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS\":\"1\"}"

if [ "${1:-}" = "--print-desired" ]; then
  printf '%s\n' "$DESIRED_ENV"
  exit 0
fi

# Skip if Claude Code isn't installed.
[ -e "$HOME/.local/bin/claude" ] || exit 0
command -v jq >/dev/null 2>&1 || {
  echo "✗ jq missing — cannot safely merge ~/.claude/settings.json env"
  exit 0
}

mkdir -p "$HOME/.claude"
# Write through a symlink: edit its real target, not the link.
TARGET="$SETTINGS"
if [ -L "$SETTINGS" ]; then
  TARGET="$(cd "$(dirname "$SETTINGS")" && cd "$(dirname "$(readlink "$SETTINGS")")" && pwd)/$(basename "$(readlink "$SETTINGS")")"
fi

if [ -s "$TARGET" ]; then
  jq -se 'length == 1 and (.[0] | type == "object")' "$TARGET" >/dev/null 2>&1 || {
    echo "⚠ $TARGET is not a single JSON object — refusing to overwrite it" >&2
    exit 0
  }
  CURRENT="$(cat "$TARGET")"
else
  CURRENT="{}"
fi

if printf '%s' "$CURRENT" | jq -e --argjson want "$DESIRED_ENV" \
  '(.env // {}) as $e | all($want | to_entries[]; $e[.key] == .value)' >/dev/null 2>&1; then
  exit 0
fi

# Temp file in the same folder, so mv is an atomic rename on one filesystem.
TMP="$(mktemp "$(dirname "$TARGET")/.settings.json.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
printf '%s' "$CURRENT" | jq --argjson want "$DESIRED_ENV" '.env = ((.env // {}) + $want)' > "$TMP"
jq -e . "$TMP" >/dev/null 2>&1 || {
  echo "✗ jq produced invalid JSON — refusing to overwrite $TARGET" >&2
  exit 1
}
if [ -e "$TARGET" ]; then
  chmod "$(stat -c '%a' "$TARGET" 2>/dev/null || stat -f '%Lp' "$TARGET")" "$TMP"
else
  chmod 600 "$TMP"
fi
mv "$TMP" "$TARGET"
echo "✓ Claude Code settings.json env pinned: $(printf '%s' "$DESIRED_ENV" | jq -r 'to_entries | map("\(.key)=\(.value)") | join(", ")')"
