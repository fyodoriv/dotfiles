#!/bin/bash
# Usage: vim-config.sh decide|prepare auto|dotfiles|mine [vim|tmux|ideavim|ghostty]
# Keep the original entry point and state names for existing vim installs.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"
xdg="${XDG_CONFIG_HOME:-$HOME/.config}"
tool="${3:-vim}"
comment='"'
alternates=()
case "$tool" in
  vim)
    path="$HOME/.vimrc"
    src="$repo/home/vimrc"
    alternates=("$HOME/.vim/vimrc" "$xdg/vim/vimrc" "$HOME/.exrc")
    ;;
  tmux)
    path="$HOME/.tmux.conf"
    src="$repo/home/tmux.conf"
    comment='#'
    alternates=("$xdg/tmux/tmux.conf")
    ;;
  ideavim)
    path="$HOME/.ideavimrc"
    src="$repo/home/ideavimrc"
    alternates=("$xdg/ideavim/ideavimrc")
    ;;
  ghostty)
    path="$HOME/.config/ghostty/config"
    src="$repo/dot_config/ghostty/config"
    comment='#'
    mac="$HOME/Library/Application Support/com.mitchellh.ghostty"
    alternates=("$xdg/ghostty/config.ghostty" "$mac/config" "$mac/config.ghostty")
    if [ "$xdg/ghostty/config" != "$path" ]; then alternates+=("$xdg/ghostty/config"); fi
    ;;
  *) exit 2 ;;
esac
saved="$path.before-dotfiles"
record="$state/$tool-link"

exists() { [ -e "$1" ] || [ -L "$1" ]; }

# A similar-looking link in another checkout is personal unless recorded.
is_link() {
  local target
  [ "$tool" != ghostty ] && [ -L "$path" ] || return 1
  target="$(readlink "$path")" || return 1
  [ "$target" = "$src" ] || [ "$target" = "$(cat "$record" 2>/dev/null)" ]
}

# Ghostty has always been a copy. Accept only exact shipped bytes, including
# the previous public version (53630a18) and the last copy we installed.
copy=none
if [ "$tool" = ghostty ] && [ ! -L "$path" ] && [ -f "$path" ] && [ -r "$path" ]; then
  if cmp -s "$path" "$src"; then
    copy=current
  elif digest="$(shasum -a 256 < "$path")"; then
    case "${digest%% *}" in
      5aade76ca82f457e4210d5fb443d0f5eced5da58941514cb8428a55e22aa80b0|"$(cat "$state/$tool-copy" 2>/dev/null)") copy=previous ;;
    esac
  fi
fi

# Adopt existing installs before returning, so the next move or update
# still recognizes them. Leave both the target and a correct record alone.
install_config() {
  local value="$src" digest
  mkdir -p "$state" "${path%/*}" || return 1
  if [ "$tool" = ghostty ]; then
    digest="$(shasum -a 256 < "$src")" || return 1
    record="$state/$tool-copy"
    value="${digest%% *}"
  fi
  if [ "$(cat "$record" 2>/dev/null)" != "$value" ]; then
    printf '%s\n' "$value" > "$record" || return 1
  fi
  if [ "$tool" = ghostty ]; then
    if [ "$copy" = current ]; then return 0; fi
    if [ "$copy" = previous ]; then rm -f "$path" || return 1; fi
    cp -n "$src" "$path"
  else
    if [ -L "$path" ] && [ "$(readlink "$path")" = "$src" ]; then return 0; fi
    ln -sfn "$src" "$path"
  fi
}

last_saved() {
  local file last=""
  for file in "$saved" "$saved"-*; do
    if exists "$file"; then last="$file"; fi
  done
  echo "$last"
}

# Only a successful scan with no settings (grep exit 1) means factory.
has_settings() {
  exists "$1" || return 1
  [ ! -L "$1" ] && [ -f "$1" ] && [ -r "$1" ] || return 0
  local result=0
  grep -Eqv "^[[:space:]]*($comment|$)" "$1" || result=$?
  [ "$result" -ne 1 ]
}

own_config() {
  local other
  if ! is_link && [ "$copy" = none ] && has_settings "$path"; then
    echo "$path"
    return
  fi
  for other in "${alternates[@]}"; do
    if has_settings "$other"; then echo "$other"; return; fi
  done
}

wanted() {
  case "$1" in
    mine) echo keep ;;
    dotfiles) echo link ;;
    *) if [ -n "$(own_config)" ]; then echo keep; else echo link; fi ;;
  esac
}

# A script-free or targeted apply must never bypass the backup.
decide() {
  if [ "$(wanted "$1")" = link ] && { is_link || ! exists "$path" || [ "$copy" != none ]; }; then
    echo link
  else
    echo keep
  fi
}

suggest() {
  local note="$state/$tool-suggested"
  [ -e "$note" ] && return 0
  echo "○ $tool: kept your own config ($(own_config))."
  if [ "$tool" = vim ]; then
    echo "  Try the beginner setup without changing your config: vim -u $src"
  fi
  echo "  Switch: dotfiles config set ${tool}_config dotfiles, then dotfiles apply. Yours is saved."
  mkdir -p "$state" 2>/dev/null && : > "$note"
  return 0
}

prepare() {
  local back to
  if [ "$(wanted "$1")" = keep ]; then
    if is_link || [ "$copy" != none ]; then rm -f "$path" || return 1; fi
    if [ "$1" != mine ]; then
      suggest
      return 0
    fi
    back="$(last_saved)"
    # Restoring only comments could mask settings in another file.
    if [ -n "$back" ] && ! exists "$path"; then
      if ! has_settings "$back" && [ -n "$(own_config)" ]; then return 0; fi
      mv -n "$back" "$path" || return 1
      echo "✓ $tool: your own ~${path#"$HOME"} is back"
    fi
    return 0
  fi
  if is_link || [ "$copy" != none ] || ! exists "$path"; then
    install_config
    return $?
  fi
  # Save even comments. Never overwrite an older backup.
  to="$saved"
  if [ -n "$(last_saved)" ]; then to="$saved-$(date +%Y%m%d%H%M%S)"; fi
  if [ -d "$path" ] && [ ! -L "$path" ]; then return 1; fi
  if exists "$to" || ! mv -n "$path" "$to" || exists "$path"; then
    echo "✗ $tool: could not save your config" >&2
    return 1
  fi
  install_config || return 1
  echo "✓ $tool: using the dotfiles config. Yours is saved as ~${to#"$HOME"}"
  echo "  Go back: dotfiles config set ${tool}_config mine, then dotfiles apply"
}

case "${1:-}" in
  decide) decide "${2:-auto}" ;;
  prepare) prepare "${2:-auto}" ;;
  *) head -2 "$0" | tail -1 >&2; exit 2 ;;
esac
