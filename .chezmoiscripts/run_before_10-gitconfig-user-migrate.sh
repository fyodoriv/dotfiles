#!/bin/bash
# Keep identity out of the chezmoi-managed ~/.gitconfig so apply never prompts.
# A [user] section there is drift; chezmoi would ask to overwrite it, and the
# prompt fails without a TTY. Move it to ~/.gitconfig.local first.
# A failed migration must stop even a forced overwrite.
set -uo pipefail

src="${CHEZMOI_SOURCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=../lib/gitconfig-user-migrate.sh
source "$src/lib/gitconfig-user-migrate.sh" || {
  echo "gitconfig: cannot load lib/gitconfig-user-migrate.sh. Restore the library before retrying apply." >&2
  exit 1
}
gitconfig_user_migrate || {
  if [ "$?" -eq 2 ]; then
    echo "gitconfig: cannot save conflicting identity to ~/.gitconfig.user-backup. Check write access and retry." >&2
  else
    echo "gitconfig: cannot migrate [user]. Check ~/.gitconfig and write access to ~/.gitconfig.local, then retry." >&2
  fi
  exit 1
}
exit 0
