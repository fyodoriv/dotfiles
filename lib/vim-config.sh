#!/bin/bash
# Decides who owns the vim config on this Mac: dotfiles or the person.
# Usage: vim-config.sh decide <auto|dotfiles|mine>    may chezmoi write ~/.vimrc? "link" or "keep"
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
state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"

# The link that dotfiles made, also when this checkout has moved since: only a
# path that link_ours wrote down counts, so a look-alike stays the person's.
is_dotfiles_link() {
  local target
  [ -L "$vimrc" ] || return 1
  target="$(readlink "$vimrc")"
  [ "$target" = "$repo/home/vimrc" ] || [ "$target" = "$(cat "$state/vim-link" 2>/dev/null)" ]
}

link_ours() {
  mkdir -p "$state" 2>/dev/null && echo "$repo/home/vimrc" >"$state/vim-link"
  ln -sfn "$repo/home/vimrc" "$vimrc"
}

# The file saved last: names with a date come after the plain name.
last_saved() {
  local file last=""
  for file in "$saved" "$saved"-*; do
    if [ -e "$file" ] || [ -L "$file" ]; then last="$file"; fi
  done
  echo "$last"
}

# True when the file has a line that is not blank and not a vim comment. A file
# that cannot be read counts, and so does a folder: neither is factory settings.
has_settings() {
  [ -e "$1" ] || return 1
  [ -f "$1" ] && [ -r "$1" ] || return 0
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
  elif has_settings "$HOME/.exrc"; then
    echo "$HOME/.exrc"
  fi
}

# Whose config should vim read: "link" for dotfiles, "keep" for the person.
wanted() {
  case "$1" in
    mine) echo keep ;;
    dotfiles) echo link ;;
    *) if [ -n "$(own_config)" ]; then echo keep; else echo link; fi ;;
  esac
}

# chezmoi may write ~/.vimrc only when no file of the person is there. prepare
# saves such a file and links by itself, so an apply that skips the scripts, or
# names only ~/.vimrc, never overwrites it.
decide() {
  if [ "$(wanted "$1")" = link ] && { is_dotfiles_link || { [ ! -e "$vimrc" ] && [ ! -L "$vimrc" ]; }; }; then
    echo link
  else
    echo keep
  fi
}

# Tell a person with their own config about this one, once.
suggest() {
  local note="$state/vim-suggested"
  [ -e "$note" ] && return 0
  echo "○ vim: kept your own config ($(own_config))."
  echo "  dotfiles also has one for learning vim. Try it, nothing changes: vim -u $repo/home/vimrc"
  echo "  Switch: dotfiles config set vim_config dotfiles, then dotfiles apply. Yours is saved."
  mkdir -p "$state" 2>/dev/null && : >"$note"
  return 0
}

prepare() {
  local back to
  if [ "$(wanted "$1")" = keep ]; then
    # Our link would hide a config the person added later, so it goes first.
    if is_dotfiles_link; then rm -f "$vimrc"; fi
    if [ "$1" != mine ]; then
      suggest
      return 0
    fi
    back="$(last_saved)"
    # A saved file with only comments would hide another config of the person.
    if [ -n "$back" ] && [ ! -L "$back" ] && ! has_settings "$back" && [ -n "$(own_config)" ]; then return 0; fi
    if [ ! -e "$vimrc" ] && [ ! -L "$vimrc" ] && [ -n "$back" ]; then
      mv "$back" "$vimrc" && echo "✓ vim: your own ~/.vimrc is back"
    fi
    return 0
  fi
  # Link here, so chezmoi finds what it wants and does not stop to ask.
  if is_dotfiles_link || { [ ! -e "$vimrc" ] && [ ! -L "$vimrc" ]; }; then
    link_ours
    return 0
  fi
  # Never write over an older saved file.
  to="$saved"
  if [ -n "$(last_saved)" ]; then to="$saved-$(date +%Y%m%d%H%M%S)"; fi
  if [ -e "$to" ] || [ -L "$to" ] || ! mv "$vimrc" "$to"; then
    echo "✗ vim: could not save your ~/.vimrc, so nothing was changed" >&2
    return 1
  fi
  link_ours
  echo "✓ vim: using the dotfiles config. Yours is saved as ~${to#"$HOME"}"
  echo "  Go back: dotfiles config set vim_config mine, then dotfiles apply"
}

case "${1:-}" in
  decide) decide "${2:-auto}" ;;
  prepare) prepare "${2:-auto}" ;;
  *) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//' ;;
esac
