#!/bin/bash
# `git maintenance register` used to write maintenance.repo into ~/.gitconfig,
# which this apply renders whole. Move the lines to ~/.gitconfig.local first.
# Never fails the apply.
set -uo pipefail

src="${CHEZMOI_SOURCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
[ ! -x "$src/bin/dotfiles-git-maintenance" ] ||
  "$src/bin/dotfiles-git-maintenance" --migrate
exit 0
