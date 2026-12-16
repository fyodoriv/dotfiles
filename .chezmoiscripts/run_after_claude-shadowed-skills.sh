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
# Setting: claude_shadowed_skills (config/settings.yaml), manage | keep.
#   env:          DOTFILES_CLAUDE_SHADOWED_SKILLS
#   chezmoi data: claude_shadowed_skills
# --print-keys prints the override keys that must be "off" (doctor uses it).
set -euo pipefail

SETTINGS="$HOME/.claude/settings.json"
SKILLS_DIR="$HOME/.claude/skills"
DESKTOP_DIR="$HOME/Library/Application Support/Claude/local-agent-mode-sessions"

mode="${DOTFILES_CLAUDE_SHADOWED_SKILLS:-}"
if [ -z "$mode" ] && command -v chezmoi >/dev/null 2>&1; then
  mode="$(chezmoi execute-template '{{ dig "claude_shadowed_skills" "" . }}' 2>/dev/null || true)"
fi
mode="${mode:-manage}"
[ "$mode" = "keep" ] && exit 0

command -v jq >/dev/null 2>&1 || {
  [ "${1:-}" = "--print-keys" ] && exit 0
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

KEYS="$(shadow_keys)"

if [ "${1:-}" = "--print-keys" ]; then
  [ -z "$KEYS" ] || printf '%s\n' "$KEYS"
  exit 0
fi

[ -n "$KEYS" ] || exit 0

mkdir -p "$HOME/.claude"
# Follow a symlinked settings.json, so the write lands in the real file.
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

keys_json="$(printf '%s\n' "$KEYS" | jq -R . | jq -sc .)"
if printf '%s' "$CURRENT" | jq -e --argjson k "$keys_json" '[$k[] as $x | .skillOverrides[$x]] | all(. == "off")' >/dev/null 2>&1; then
  exit 0
fi

TMP="$(mktemp "$(dirname "$TARGET")/.settings.json.XXXXXX")"
trap 'rm -f "$TMP"' EXIT
printf '%s' "$CURRENT" | jq --argjson k "$keys_json" 'reduce $k[] as $x (.; .skillOverrides[$x] = "off")' > "$TMP"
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
echo "✓ Synced copies of agentbrew skills kept off: $(printf '%s' "$KEYS" | paste -sd, -)"
