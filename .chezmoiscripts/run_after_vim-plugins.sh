#!/bin/bash
# Install the vim plugins that home/vimrc uses, each at one pinned commit.
# They go to ~/.vim/pack/dotfiles/opt, where ~/.vimrc loads them with vim's own
# packages, so no plugin manager is needed. ~/.vimrc works without them: a failed
# download only warns, and the next `dotfiles apply` tries again.
#
# Update a plugin: read its changes, then replace the commit below.
set -euo pipefail

PLUGINS="
catppuccin/vim              5c988d5acb4759e020eef04b036f6eab8fbb3e3a
itchyny/lightline.vim       255f61db1a4cc36ee11eb479261d6bc471ed0819
dense-analysis/ale          1c91102112ac5addbdbf178268c61a2ead64fb2a
airblade/vim-gitgutter      90b75207bd9b55d8ac4af15f72b4e935462014d0
tpope/vim-commentary        64a654ef4a20db1727938338310209b6a63f60c9
jiangmiao/auto-pairs        39f06b873a8449af8ff6a3eee716d3da14d63a76
"

# Only for people who use this vimrc; someone's own ~/.vimrc stays theirs.
[ "$(readlink "$HOME/.vimrc" 2>/dev/null)" = "${CHEZMOI_SOURCE_DIR:-}/home/vimrc" ] || exit 0

base="${DOTFILES_VIM_PLUGIN_URL:-https://github.com}"
pack="$HOME/.vim/pack/dotfiles/opt"
if ! mkdir -p "$pack" 2>/dev/null; then
  echo "⚠ vim plugins not installed: cannot create $pack. vim still works."
  exit 0
fi
failed=""
while read -r repo commit; do
  [ -n "$repo" ] || continue
  dir="$pack/${repo/\//-}"
  [ "$(cat "$dir/.git/HEAD" 2>/dev/null)" = "$commit" ] && continue
  tmp="$(mktemp -d "$pack/.new.XXXXXX")"
  # GIT_CONFIG_GLOBAL: the user's hooks and URL rewrites do not apply here.
  if GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 git -C "$tmp" init -q &&
    GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 git -C "$tmp" \
      -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 \
      fetch -q --depth 1 "$base/$repo" "$commit" 2>/dev/null &&
    GIT_CONFIG_GLOBAL=/dev/null git -C "$tmp" -c advice.detachedHead=false checkout -q "$commit"; then
    rm -rf "$dir"
    mv "$tmp" "$dir"
    echo "✓ vim plugin $repo"
  else
    rm -rf "$tmp"
    failed="$failed $repo"
  fi
done <<<"$PLUGINS"

if [ -n "$failed" ]; then
  echo "⚠ vim plugins not downloaded:$failed. vim still works; the next dotfiles apply tries again."
fi
