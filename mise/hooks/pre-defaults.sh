#!/bin/bash
# pre-defaults hook: snapshot macOS preferences before mise writes any key.
# `mise bootstrap unapply` removes files but never deletes a preference.
set -euo pipefail

DOTFILES_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if [ "${DOTFILES_SKIP_MACOS_DEFAULTS:-}" = "1" ] || [ "${DOTFILES_MACOS_PREFERENCES:-true}" != "true" ]; then
  exit 0
fi

if [ -n "${DOTFILES_MISE_SNAPSHOT_STAMP:-}" ] && [ -f "$DOTFILES_MISE_SNAPSHOT_STAMP" ]; then
  exit 0
fi

bash "$DOTFILES_DIR/snapshot.sh" --macos
if [ -n "${DOTFILES_MISE_SNAPSHOT_STAMP:-}" ]; then
  mkdir -p "$(dirname "$DOTFILES_MISE_SNAPSHOT_STAMP")"
  : > "$DOTFILES_MISE_SNAPSHOT_STAMP"
fi
