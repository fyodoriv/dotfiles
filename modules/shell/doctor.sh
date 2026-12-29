#!/bin/bash
# Doctor checks for shell module
check_symlink "symlink.zshenv"  "$DOTFILES_DIR/home/zshenv"   "$HOME/.zshenv"
check_symlink "symlink.zshrc"   "$DOTFILES_DIR/home/zshrc"    "$HOME/.zshrc"
check_managed "managed.hushlogin" "$DOTFILES_DIR/dot_hushlogin" "$HOME/.hushlogin"

# An empty init cache loads nothing, so it is not healthy. The repair writes a
# temp file first: a failed or silent command leaves no empty cache behind.
_shell_cache_fix() {
  local cache="$HOME/.cache/zsh/$1.zsh"
  printf '%s' "mkdir -p \"$HOME/.cache/zsh\" && t=\$(mktemp \"$cache.XXXXXX\") && if $2 > \"\$t\" 2>/dev/null && [ -s \"\$t\" ]; then chmod 644 \"\$t\" && mv -f \"\$t\" \"$cache\"; else rm -f \"\$t\"; false; fi"
}
check "shell.fzf_cached"     "fzf init cached"     "[ -s \"$HOME/.cache/zsh/fzf.zsh\" ]" \
  "$(_shell_cache_fix fzf 'fzf --zsh')" "fzf initialization cache is empty or missing"
check "shell.zoxide_cached"  "zoxide init cached"  "[ -s \"$HOME/.cache/zsh/zoxide.zsh\" ]" \
  "$(_shell_cache_fix zoxide 'zoxide init zsh --cmd cd')" "zoxide initialization cache is empty or missing"
_shell_completion_paths_safe() {
  /bin/zsh -df "$DOTFILES_DIR/lib/zsh-completion-audit.zsh" >/dev/null
}
check_advisory "shell.completion_permissions" "default zsh completion paths have safe permissions" \
  "_shell_completion_paths_safe" \
  'run /bin/zsh -df "$(chezmoi source-path)/lib/zsh-completion-audit.zsh" and review the listed ownership and permissions; audit custom paths in your interactive shell'
# ~/.zshrc links to home/zshrc, so installer appends land in the repo.
_zshrc_repo="${DOTFILES_LINK_DIR:-$DOTFILES_DIR}"
check "shell.zshrc_no_appends" "no installer lines appended to home/zshrc (fix: move them to ~/.zshrc.local)" "! { source \"$DOTFILES_DIR/lib/zshrc-appends.sh\" && zshrc_appended_text \"$_zshrc_repo\"; }" "source \"$DOTFILES_DIR/lib/zshrc-appends.sh\" && zshrc_move_appends \"$_zshrc_repo\""
