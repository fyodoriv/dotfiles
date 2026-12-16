#!/bin/bash
# Keep account-synced and Claude Desktop copies of agentbrew skills turned off.
#
# agentbrew installs each skill as a symlink ~/.claude/skills/<name>. The
# claude.ai account can also sync a skill with the same name. It loads beside
# the agentbrew copy through two channels:
#   - ~/.claude/skills/synced/<acct>/manifest.json (CLI name anthropic-skills:<name>)
#   - Claude Desktop's plugin store, local-agent-mode-sessions/*/*/rpm
#     (Desktop name <plugin>:<name>)
# The app rewrites both on every sync, so this script never deletes them.
# It uses Claude Code's supported switch instead: skillOverrides[<key>] = "off"
# in ~/.claude/settings.json, for each shadowing copy. The plain <name> key is
# never touched, so the agentbrew copy stays on. Idempotent.
#
# It records the keys it keeps off in the state file below. A recorded key
# that no longer shadows an agentbrew skill is removed again while it is still
# "off"; keep mode removes every recorded key. Keys it never recorded stay.
#
# Setting: claude_shadowed_skills (config/settings.yaml), manage | keep.
#   env:          DOTFILES_CLAUDE_SHADOWED_SKILLS
#   chezmoi data: claude_shadowed_skills
# --print-keys prints the override keys that must be "off" (doctor uses it).
# --print-stale prints recorded keys still "off" that shadow nothing (doctor).
set -euo pipefail

SETTINGS="$HOME/.claude/settings.json"
SKILLS_DIR="$HOME/.claude/skills"
DESKTOP_DIR="$HOME/Library/Application Support/Claude/local-agent-mode-sessions"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/shadowed-skills.keys"

mode="${DOTFILES_CLAUDE_SHADOWED_SKILLS:-}"
if [ -z "$mode" ] && command -v chezmoi >/dev/null 2>&1; then
  mode="$(chezmoi execute-template '{{ dig "claude_shadowed_skills" "" . }}' 2>/dev/null || true)"
fi
mode="${mode:-manage}"
# keep mode with nothing recorded: nothing to undo.
[ "$mode" = "keep" ] && [ ! -s "$STATE" ] && exit 0

command -v jq >/dev/null 2>&1 || {
  case "${1:-}" in --print-keys | --print-stale) exit 0 ;; esac
  echo "✗ jq missing — cannot check shadowed Claude skills (install jq via Brewfile)"
  exit 0
}

# Skills agentbrew installs: symlinked folders in ~/.claude/skills.
agentbrew_skills() {
  local d
  [ -d "$SKILLS_DIR" ] || return 0
  for d in "$SKILLS_DIR"/*; do
    [ -L "$d" ] && [ -e "$d/SKILL.md" ] && basename "$d"
  done
  return 0
}

# Override keys for every shadowing copy, one per line, sorted.
# Name matching runs in jq, so no grep -q can cut a pipe short.
shadow_keys() {
  local names m pid plugin skill
  names="$(agentbrew_skills | jq -R . | jq -sc .)"
  [ "$names" != "[]" ] || return 0
  {
    for m in "$SKILLS_DIR"/synced/*/manifest.json; do
      [ -f "$m" ] || continue
      jq -r --argjson n "$names" '.skills[]?.name // empty | select(IN($n[])) | "anthropic-skills:" + .' "$m" 2>/dev/null || true
    done
    for m in "$DESKTOP_DIR"/*/*/rpm/manifest.json; do
      [ -f "$m" ] || continue
      while IFS=$'\t' read -r pid plugin; do
        [ -d "$(dirname "$m")/$pid/skills" ] || continue
        for skill in "$(dirname "$m")/$pid/skills"/*/SKILL.md; do
          [ -f "$skill" ] || continue
          basename "$(dirname "$skill")"
        done | jq -R . | jq -r --argjson n "$names" --arg p "$plugin" 'select(IN($n[])) | $p + ":" + .'
      done < <(jq -r '.plugins[]? | [.id, .name] | @tsv' "$m" 2>/dev/null || true)
    done
  } | sort -u
}

KEYS=""
[ "$mode" = "keep" ] || KEYS="$(shadow_keys)"

if [ "${1:-}" = "--print-keys" ]; then
  [ -z "$KEYS" ] || printf '%s\n' "$KEYS"
  exit 0
fi

# One key per line to a JSON array; blank lines are dropped.
lines_json() { printf '%s\n' "$1" | jq -R 'select(length > 0)' | jq -sc .; }
keys_json="$(lines_json "$KEYS")"
recorded_json="[]"
[ ! -f "$STATE" ] || recorded_json="$(lines_json "$(cat "$STATE")")"

# Follow a symlinked settings.json, so the write lands in the real file.
TARGET="$SETTINGS"
if [ -L "$SETTINGS" ]; then
  TARGET="$(cd "$(dirname "$SETTINGS")" && cd "$(dirname "$(readlink "$SETTINGS")")" && pwd)/$(basename "$(readlink "$SETTINGS")")"
fi
CURRENT="{}"
if [ -s "$TARGET" ]; then
  if jq -se 'length == 1 and (.[0] | type == "object")' "$TARGET" >/dev/null 2>&1; then
    CURRENT="$(cat "$TARGET")"
  elif [ "${1:-}" != "--print-stale" ]; then
    echo "⚠ $TARGET is not a single JSON object — refusing to overwrite it" >&2
    exit 0
  fi
fi

# Recorded keys that shadow nothing now and are still "off". A key the owner
# switched to another value is theirs again and stays.
stale_json="$(printf '%s' "$CURRENT" | jq -c --argjson r "$recorded_json" --argjson k "$keys_json" \
  '. as $s | [($r - $k)[] | select(($s.skillOverrides? // {})[.]? == "off")]')"

if [ "${1:-}" = "--print-stale" ]; then
  printf '%s' "$stale_json" | jq -r '.[]'
  exit 0
fi

# Record the keys this run keeps off; no keys, no file.
save_state() {
  if [ -z "$KEYS" ]; then
    rm -f "$STATE"
  elif [ "$(cat "$STATE" 2>/dev/null)" != "$KEYS" ]; then
    mkdir -p "$(dirname "$STATE")"
    printf '%s\n' "$KEYS" > "$STATE"
  fi
}

if printf '%s' "$CURRENT" | jq -e --argjson k "$keys_json" --argjson st "$stale_json" \
  '$st == [] and ([$k[] as $x | .skillOverrides[$x]] | all(. == "off"))' >/dev/null 2>&1; then
  save_state
  exit 0
fi

mkdir -p "$HOME/.claude"
TMP="$(mktemp "$(dirname "$TARGET")/.settings.json.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
printf '%s' "$CURRENT" | jq --argjson k "$keys_json" --argjson st "$stale_json" '
  reduce $st[] as $x (.; del(.skillOverrides[$x]))
  | if $st != [] and .skillOverrides == {} then del(.skillOverrides) else . end
  | reduce $k[] as $x (.; .skillOverrides[$x] = "off")' > "$TMP"
jq -e 'type == "object"' "$TMP" >/dev/null 2>&1 || {
  echo "✗ jq produced invalid JSON — refusing to overwrite $TARGET" >&2
  exit 1
}
if [ -e "$TARGET" ]; then
  chmod "$(stat -f '%Lp' "$TARGET" 2>/dev/null || stat -c '%a' "$TARGET")" "$TMP"
else
  chmod 600 "$TMP"
fi
mv "$TMP" "$TARGET"
save_state
[ "$stale_json" = "[]" ] || echo "✓ Skill overrides with no agentbrew twin removed: $(printf '%s' "$stale_json" | jq -r 'join(",")')"
[ -z "$KEYS" ] || echo "✓ Synced copies of agentbrew skills kept off: $(printf '%s' "$KEYS" | paste -sd, -)"
