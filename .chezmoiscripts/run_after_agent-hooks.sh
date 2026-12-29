#!/bin/bash
# Symlink dotfiles agent-hooks into ~/.config/dotfiles/hooks/ so the Agentfile
# hooks can reference stable paths regardless of dotfiles_dir layout.
set -euo pipefail

_resolve_dotfiles_dir() {
  local candidate
  if [ -n "${CHEZMOI_SOURCE_DIR:-}" ]; then
    [ -d "$CHEZMOI_SOURCE_DIR/agent-hooks" ] || return 1
    printf '%s' "$CHEZMOI_SOURCE_DIR"
    return 0
  fi
  candidate="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd || true)"
  [ -n "$candidate" ] && [ -d "$candidate/agent-hooks" ] && { printf '%s' "$candidate"; return 0; }
  for candidate in \
    "${DOTFILES_DIR:-}" \
    "${DOTFILES_REPOS_DIR:-$HOME/apps}/tooling/dotfiles" \
    "${DOTFILES_REPOS_DIR:-$HOME/apps}/dotfiles" \
    "$HOME/apps/tooling/dotfiles" \
    "$HOME/apps/dotfiles"; do
    [ -n "$candidate" ] && [ -d "$candidate/agent-hooks" ] && { printf '%s' "$candidate"; return 0; }
  done
  return 1
}

DOTFILES_DIR="$(_resolve_dotfiles_dir || true)"
if [ -z "$DOTFILES_DIR" ]; then
  echo "○ Could not resolve dotfiles repo — skipping agent-hooks install" >&2
  exit 0
fi

HOOKS_DIR="${HOME}/.config/dotfiles/hooks"
mkdir -p "$HOOKS_DIR"

for hook in refuse.sh bash-hooks.sh block-dangerous-git.sh block-local-tests.sh block-tasks-md-edit.sh block-guard-limits-edit.sh kimi-orca-goal-guard.sh task-backend.sh native-dispatch.sh plain-document-write.jq python-document-boundaries.py require-heavy-run.sh test-command.sh bootstrap-endpoint-path.sh prepend-endpoint-path.sh session-endpoint-path.sh with-endpoint-path.sh; do
  src="$DOTFILES_DIR/agent-hooks/$hook"
  dest="$HOOKS_DIR/$hook"
  if [ ! -f "$src" ]; then
    echo "⚠ Missing agent hook source: $src" >&2
    continue
  fi
  # A file or folder here that is not a link is the user's own: save it (#1762).
  if [ -e "$dest" ] && [ ! -L "$dest" ]; then
    saved="$(mktemp -d "$HOOKS_DIR/saved.XXXXXX")"
    mv "$dest" "$saved/$hook"
    echo "! Existing $hook saved before linking: $saved/$hook. Compare it with $src."
  fi
  ln -sf "$src" "$dest"
  case "$hook" in *.sh) chmod +x "$src" 2>/dev/null || true ;; esac
done

echo "✓ agent-hooks linked in $HOOKS_DIR"

