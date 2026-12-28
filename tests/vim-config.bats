#!/usr/bin/env bats
# lib/vim-config.sh: a person's own vim config wins on `auto`, is saved before
# `dotfiles` replaces it, and comes back on `mine`.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"
  unset XDG_CONFIG_HOME XDG_STATE_HOME
  mkdir -p "$HOME"
  OURS="$REPO_ROOT/home/vimrc"
}

vc() { bash "$REPO_ROOT/lib/vim-config.sh" "$@"; }

@test "mine stays silent with a personal config and an older backup (#1502)" {
  echo 'set number' > "$HOME/.vimrc"
  echo 'set ruler' > "$HOME/.vimrc.before-dotfiles"
  for attempt in 1 2; do
    run vc prepare mine
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
  [ "$(cat "$HOME/.vimrc")" = 'set number' ]
  [ "$(cat "$HOME/.vimrc.before-dotfiles")" = 'set ruler' ]
}

@test "auto links on factory settings: no file, an empty file, only comments" {
  [ "$(vc decide auto)" = link ]
  : > "$HOME/.vimrc"
  vc prepare auto
  [ "$(readlink "$HOME/.vimrc")" = "$OURS" ]
  rm "$HOME/.vimrc" "$HOME/.vimrc.before-dotfiles"
  printf '" my notes\n\n  " more\n' > "$HOME/.vimrc"
  # Even a file with only comments is saved, not lost.
  vc prepare auto
  [ "$(readlink "$HOME/.vimrc")" = "$OURS" ]
  grep -q 'my notes' "$HOME/.vimrc.before-dotfiles"
}

@test "auto keeps every kind of own config" {
  echo 'set number' > "$HOME/.vimrc"
  [ "$(vc decide auto)" = keep ]
  mkdir -p "$HOME/dots/home" "$HOME/.vim" "$HOME/.config/vim"
  mv "$HOME/.vimrc" "$HOME/dots/home/vimrc"
  ln -s "$HOME/dots/home/vimrc" "$HOME/.vimrc"
  [ "$(vc decide auto)" = keep ]
  # A link whose target is away for now, such as an unmounted disk.
  ln -sfn /Volumes/away/vimrc "$HOME/.vimrc"
  [ "$(vc decide auto)" = keep ]
  rm "$HOME/.vimrc"
  echo 'set number' > "$HOME/.vim/vimrc"
  [ "$(vc decide auto)" = keep ]
  rm "$HOME/.vim/vimrc"
  echo 'set number' > "$HOME/.exrc"
  [ "$(vc decide auto)" = keep ]
  rm "$HOME/.exrc"
  echo 'set number' > "$HOME/.config/vim/vimrc"
  [ "$(vc decide auto)" = keep ]
}

@test "decide still answers when ~/.vim or ~/.config/vim is a file" {
  mkdir -p "$HOME/.config"
  : > "$HOME/.vim"
  : > "$HOME/.config/vim"
  run vc decide auto
  [ "$status" -eq 0 ]
  [ "$output" = link ]
}

@test "auto tells a person with their own config about this one, once, and changes nothing" {
  echo 'set number' > "$HOME/.vimrc"
  run vc prepare auto
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept your own config"*"vim_config dotfiles"* ]]
  [ "$(cat "$HOME/.vimrc")" = 'set number' ]
  run vc prepare auto
  [ -z "$output" ]
}

@test "dotfiles saves the person's file, mine brings it back" {
  echo 'set number' > "$HOME/.vimrc"
  run vc prepare dotfiles
  [ "$status" -eq 0 ]
  [[ "$output" == *"saved as ~/.vimrc.before-dotfiles"* ]]
  [ "$(readlink "$HOME/.vimrc")" = "$OURS" ]
  # A second apply changes nothing.
  run vc prepare dotfiles
  [ -z "$output" ]
  run vc prepare mine
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.vimrc" ]
  [ "$(cat "$HOME/.vimrc")" = 'set number' ]
  [ ! -e "$HOME/.vimrc.before-dotfiles" ]
  [ "$(vc decide mine)" = keep ]
}

@test "after mine, auto links again on factory settings" {
  vc prepare auto
  [ "$(readlink "$HOME/.vimrc")" = "$OURS" ]
  vc prepare mine
  [ ! -L "$HOME/.vimrc" ]
  run vc prepare auto
  [ "$status" -eq 0 ]
  [ "$(readlink "$HOME/.vimrc")" = "$OURS" ]
}

@test "an older saved file is never written over" {
  echo old > "$HOME/.vimrc.before-dotfiles"
  echo new > "$HOME/.vimrc"
  vc prepare dotfiles
  [ "$(cat "$HOME/.vimrc.before-dotfiles")" = old ]
  [ "$(cat "$HOME"/.vimrc.before-dotfiles-*)" = new ]
}

@test "mine removes only the dotfiles link, and never the person's own file or link" {
  ln -s "$OURS" "$HOME/.vimrc"
  vc prepare mine
  [ ! -e "$HOME/.vimrc" ]
  mkdir "$HOME/dots"
  echo 'set number' > "$HOME/dots/vimrc"
  ln -s "$HOME/dots/vimrc" "$HOME/.vimrc"
  vc prepare mine
  [ "$(readlink "$HOME/.vimrc")" = "$HOME/dots/vimrc" ]
}

@test "a link that only looks like the dotfiles one stays the person's" {
  local setting target
  mkdir -p "$HOME/mine"
  cp "$OURS" "$HOME/mine/vimrc"
  # Their edited copy of this vimrc, and their own dotfiles on a disk that is away.
  for target in "$HOME/mine/vimrc" /Volumes/away/dotfiles/home/vimrc; do
    ln -sfn "$target" "$HOME/.vimrc"
    for setting in auto mine; do
      vc prepare "$setting"
      [ "$(readlink "$HOME/.vimrc")" = "$target" ]
    done
  done
}

@test "a link that dotfiles made is renewed after the checkout moves" {
  mkdir -p "$HOME/.local/state/dotfiles"
  echo /old/place/home/vimrc > "$HOME/.local/state/dotfiles/vim-link"
  ln -s /old/place/home/vimrc "$HOME/.vimrc"
  vc prepare auto
  [ "$(readlink "$HOME/.vimrc")" = "$OURS" ]
  [ ! -e "$HOME/.vimrc.before-dotfiles" ]
}

@test "auto steps aside when the person adds their own config later" {
  vc prepare auto
  [ -L "$HOME/.vimrc" ]
  mkdir -p "$HOME/.vim"
  echo 'set number' > "$HOME/.vim/vimrc"
  vc prepare auto
  [ ! -L "$HOME/.vimrc" ]
}

@test "mine brings back the file saved last" {
  echo '" only a comment' > "$HOME/.vimrc"
  vc prepare auto
  rm "$HOME/.vimrc"
  echo 'set number' > "$HOME/.vimrc"
  vc prepare dotfiles
  vc prepare mine
  [ "$(cat "$HOME/.vimrc")" = 'set number' ]
}

@test "chezmoi may never write over a person's file, also when the scripts are skipped" {
  echo '" my notes' > "$HOME/.vimrc"
  [ "$(vc decide auto)" = keep ]
  [ "$(vc decide dotfiles)" = keep ]
  vc prepare dotfiles
  [ "$(vc decide auto)" = link ]
  [ "$(vc decide dotfiles)" = link ]
}

@test "mine does not bring back a file with only comments over another config" {
  echo '" old comment' > "$HOME/.vimrc"
  vc prepare auto
  mkdir -p "$HOME/.vim"
  echo 'set number' > "$HOME/.vim/vimrc"
  vc prepare mine
  [ ! -e "$HOME/.vimrc" ]
  grep -q 'old comment' "$HOME/.vimrc.before-dotfiles"
}

@test "the ignore rule and the before script both use the setting" {
  grep -q 'vim-config.sh' "$REPO_ROOT/.chezmoiignore"
  grep -q 'dig "vim_config" "auto"' "$REPO_ROOT/.chezmoiignore"
  grep -q 'prepare {{ dig "vim_config" "auto"' "$REPO_ROOT/.chezmoiscripts/run_before_30-vim-config.sh.tmpl"
}
