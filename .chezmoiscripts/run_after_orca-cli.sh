#!/bin/bash
set -euo pipefail

orca_cli=/Applications/Orca.app/Contents/Resources/bin/orca
local_bin="$HOME/.local/bin"

if [ ! -f "$orca_cli" ] || [ ! -x "$orca_cli" ]; then
  exit 0
fi

if [ -e "$local_bin/orca" ] || [ -L "$local_bin/orca" ]; then
  exit 0
fi

mkdir -p "$local_bin"
ln -s "$orca_cli" "$local_bin/"
