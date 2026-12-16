#!/bin/bash
set -euo pipefail

# DOTFILES_ORCA_CLI overrides the bundled CLI path (tests).
orca_cli="${DOTFILES_ORCA_CLI:-/Applications/Orca.app/Contents/Resources/bin/orca}"
local_bin="$HOME/.local/bin"

if [ ! -f "$orca_cli" ] || [ ! -x "$orca_cli" ]; then
  exit 0
fi

if [ -e "$local_bin/orca" ] || [ -L "$local_bin/orca" ]; then
  exit 0
fi

mkdir -p "$local_bin"
ln -s "$orca_cli" "$local_bin/"
