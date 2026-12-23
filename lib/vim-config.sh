#!/bin/bash
# Decides who owns the vim config on this Mac: dotfiles or the person.
# Usage: vim-config.sh decide <auto|dotfiles|mine>    print "link" or "keep"
#        vim-config.sh prepare <auto|dotfiles|mine>   save or restore ~/.vimrc
#
#   auto      a person's own vim config wins; dotfiles links ~/.vimrc only on
#             factory settings (no config, or one with only comments)
#   dotfiles  dotfiles links ~/.vimrc; the person's own is saved first
#   mine      dotfiles stays out; a saved ~/.vimrc comes back
#
# .chezmoiignore calls decide; run_before_30-vim-config.sh.tmpl calls prepare.
# Bash 3.2 safe.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vimrc="$HOME/.vimrc"
saved="$HOME/.vimrc.before-dotfiles"

# A link to this vimrc, also from another or an old checkout of dotfiles.
is_dotfiles_link() {
  [ -L "$vimrc" ] || return 1
  if [ -e "$vimrc" ]; then
    grep -q '^augroup dotfiles_vim$' "$vimrc" 2>/dev/null
  else
    case "$(readlink "$vimrc")" in */dotfiles*/home/vimrc) return 0 ;; *) return 1 ;; esac
  fi
}

# True when the file has a line that is not blank and not a vim comment. A file
# that cannot be read counts, so it is never mistaken for factory settings.
has_settings() {
  [ -e "$1" ] || return 1
  [ -r "$1" ] || return 0
  grep -Eqv '^[[:space:]]*("|$)' "$1"
}

# Print the person's own vim config, or nothing on factory settings.
own_config() {
  if [ -L "$vimrc" ] && ! is_dotfiles_link; then
    echo "$vimrc"
  elif [ ! -L "$vimrc" ] && has_settings "$vimrc"; then
    echo "$vimrc"
  elif has_settings "$HOME/.vim/vimrc"; then
    echo "$HOME/.vim/vimrc"
  elif has_settings "${XDG_CONFIG_HOME:-$HOME/.config}/vim/vimrc"; then
    echo "${XDG_CONFIG_HOME:-$HOME/.config}/vim/vimrc"
  fi
}

decide() {
  case "$1" in
    mine) echo keep ;;
    dotfiles) echo link ;;
    *) if [ -n "$(own_config)" ]; then echo keep; else echo link; fi ;;
  esac
}

# Tell a person with their own config about this one, once.
suggest() {
  local note="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/vim-suggested"
  [ -e "$note" ] && return 0
  echo "○ vim: kept your own config ($(own_config))."
  echo "  dotfiles also has one for learning vim. Try it, nothing changes: vim -u $repo/home/vimrc"
  echo "  Switch: dotfiles config set vim_config dotfiles, then dotfiles apply. Yours is saved."
  mkdir -p "$(dirname "$note")" 2>/dev/null && : >"$note"
  return 0
}

prepare() {
  if [ "$(decide "$1")" = keep ]; then
    if [ "$1" != mine ]; then
      suggest
      return 0
    fi
    is_dotfiles_link && rm -f "$vimrc"
    if [ ! -e "$vimrc" ] && [ ! -L "$vimrc" ] && { [ -e "$saved" ] || [ -L "$saved" ]; }; then
      mv "$saved" "$vimrc" && echo "✓ vim: your own ~/.vimrc is back"
    fi
    return 0
  fi
  # Link here, so chezmoi finds what it wants and does not stop to ask.
  if is_dotfiles_link || { [ ! -e "$vimrc" ] && [ ! -L "$vimrc" ]; }; then
    ln -sfn "$repo/home/vimrc" "$vimrc"
    return 0
  fi
  # Never write over an older saved file.
  local to="$saved"
  if [ -e "$to" ] || [ -L "$to" ]; then to="$saved-$(date +%Y%m%d%H%M%S)"; fi
  if ! mv "$vimrc" "$to"; then
    echo "✗ vim: could not save your ~/.vimrc, so nothing was changed" >&2
    return 1
  fi
  ln -s "$repo/home/vimrc" "$vimrc"
  echo "✓ vim: using the dotfiles config. Yours is saved as ~${to#"$HOME"}"
  echo "  Go back: dotfiles config set vim_config mine, then dotfiles apply"
}

case "${1:-}" in
  decide) decide "${2:-auto}" ;;
  prepare) prepare "${2:-auto}" ;;
  *) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//' ;;
esac
