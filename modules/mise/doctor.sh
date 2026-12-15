#!/bin/bash
# Doctor checks for the mise bootstrap pilot (issue #977).
# chezmoi stays authoritative until each area's cutover PR, so the drift
# check only runs once the preset is adopted (~/.config/mise/config.toml).

check "mise.preset_ownership" "mise preset declares no agentbrew-owned paths" \
  "bash '$DOTFILES_DIR/scripts/lint-mise-preset.sh'" ""

if [ "${LIST_MODE:-false}" = "true" ]; then
  check "mise.bootstrap_status" "mise bootstrap status --missing (pilot)" "true" ""
elif [ ! -f "$HOME/.config/mise/config.toml" ] && [ -z "${DOTFILES_MISE_FORCE_CHECK:-}" ]; then
  ${JSON_MODE:-false} && _json_add "mise.bootstrap_status" "skip" "mise bootstrap pilot not adopted (fix: dotfiles-mise adopt)"
  skipped "mise bootstrap pilot not adopted (fix: dotfiles-mise adopt)"
elif [ ! -x "$HOME/.local/bin/mise" ] && ! command -v mise >/dev/null 2>&1; then
  check "mise.bootstrap_status" "mise installed for the bootstrap pilot" \
    "! command -v mise >/dev/null && [ ! -x '$HOME/.local/bin/mise' ]" \
    "bash '$DOTFILES_DIR/bin/dotfiles-mise' ensure"
else
  check "mise.bootstrap_status" "mise bootstrap status --missing (pilot)" \
    "bash '$DOTFILES_DIR/bin/dotfiles-mise' status" \
    "bash '$DOTFILES_DIR/bin/dotfiles-mise' apply"
fi
