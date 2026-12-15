#!/bin/bash
# pre-dotfiles hook (and pre-capture pass for bin/dotfiles-mise): run
# `mise dot track` on every existing declared target so `mise dot undo` can
# restore it (fixture F8b). Agentbrew-owned paths are never tracked here.
set -euo pipefail

MISE_BIN="${DOTFILES_MISE_BIN:-$(command -v mise || true)}"
[ -n "$MISE_BIN" ] || { echo "track-targets: mise not found" >&2; exit 1; }

is_agentbrew_path() {
  case "$1" in
    "~/.claude"|"~/.claude/"*|"~/.codex"|"~/.codex/"*|"~/.kiro"|"~/.kiro/"*|\
    "~/.config/agentbrew"|"~/.config/agentbrew/"*|"~/.config/opencode"|"~/.config/opencode/"*|\
    "~/.mcp.json"|"~/.claude.json"|*/mcp.json|*/.mcp.json|*/claude_desktop_config.json)
      return 0 ;;
  esac
  return 1
}

targets="$("$MISE_BIN" dot status --json | jq -r '.files[] | select(.mode != "track" and .mode != "track-local") | .target')"
[ -n "$targets" ] || exit 0

while IFS= read -r target; do
  [ -n "$target" ] || continue
  if is_agentbrew_path "$target"; then
    echo "track-targets: refusing agentbrew-owned path $target" >&2
    exit 1
  fi
  expanded="${target/#\~/$HOME}"
  [ -e "$expanded" ] || [ -L "$expanded" ] || continue
  # Inside a bare `mise bootstrap` the outer Bootstrap operation holds the
  # history lock; never wait 30 s on it. Inside `mise dot capture` (or before
  # it) `mise dot track` enrolls without taking the operation lock.
  if ! MISE_HISTORY_LOCK_WAIT=0 "$MISE_BIN" dot track "$target" >/dev/null 2>&1; then
    echo "track-targets: could not track $target (already tracked, or run via dotfiles-mise apply)" >&2
  fi
done <<< "$targets"
