#!/usr/bin/env bats

setup() {
  root="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"
  unset XDG_CONFIG_HOME XDG_STATE_HOME
  mkdir -p "$HOME/.config/ghostty"
}

config() { bash "$root/lib/vim-config.sh" "$1" "$2" "$tool"; }

exercise() {
  tool="$1"
  file="$HOME/$2"
  source_file="$root/$3"
  echo 'personal setting' > "$file"
  [ "$(config decide auto)" = keep ]
  [ "$(config decide dotfiles)" = keep ]
  run config prepare auto
  [ "$status" -eq 0 ]
  [[ "$output" == *"${tool}_config dotfiles"* ]]
  run config prepare auto
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$file")" = 'personal setting' ]
  config prepare dotfiles
  cmp "$file" "$source_file"
  [ "$(cat "$file.before-dotfiles")" = 'personal setting' ]
  config prepare mine
  [ "$(cat "$file")" = 'personal setting' ]

  echo '# unreadable' > "$file"
  chmod 000 "$file"
  config prepare auto
  [ ! -L "$file" ]
  chmod 600 "$file"
  [ "$(cat "$file")" = '# unreadable' ]
  echo 'personal setting' > "$file"
  mv "$file" "$HOME/other"
  ln -s "$HOME/other" "$file"
  config prepare auto
  config prepare mine
  [ "$(readlink "$file")" = "$HOME/other" ]
  config prepare dotfiles
  config prepare mine
  [ "$(readlink "$file")" = "$HOME/other" ]
  [ "$(cat "$HOME/other")" = 'personal setting' ]

  rm "$file"
  config prepare auto
  cmp "$file" "$source_file"
  if [ "$tool" != ghostty ]; then
    echo "$HOME/previous/$3" > "$HOME/.local/state/dotfiles/$tool-link"
    ln -sfn "$HOME/previous/$3" "$file"
    config prepare auto
    [ "$(readlink "$file")" = "$source_file" ]
  fi
}

@test "tmux keeps and restores personal settings" {
  exercise tmux .tmux.conf home/tmux.conf
}

@test "IdeaVim keeps and restores personal settings" {
  exercise ideavim .ideavimrc home/ideavimrc
}

@test "Ghostty keeps and restores personal settings" {
  exercise ghostty .config/ghostty/config dot_config/ghostty/config
}

@test "vim keeps and restores personal settings" {
  exercise vim .vimrc home/vimrc
}

@test "auto leaves a full installation unchanged, including the copied Ghostty file" {
  ln -s "$root/home/vimrc" "$HOME/.vimrc"
  ln -s "$root/home/tmux.conf" "$HOME/.tmux.conf"
  ln -s "$root/home/ideavimrc" "$HOME/.ideavimrc"
  cp "$root/dot_config/ghostty/config" "$HOME/.config/ghostty/config"
  before="$(ls -iA "$HOME" "$HOME/.config/ghostty")"
  for tool in vim tmux ideavim ghostty; do
    run config prepare auto
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
  [ "$before" = "$(ls -iA "$HOME" "$HOME/.config/ghostty")" ]
  cmp "$root/dot_config/ghostty/config" "$HOME/.config/ghostty/config"
}

@test "auto upgrades the earlier shipped Ghostty copy and preserves the original" {
  tool=ghostty
  file="$HOME/.config/ghostty/config"
  git -C "$root" show 53630a18:dot_config/ghostty/config > "$file"
  cp "$file" "$HOME/previous"
  echo 'personal' > "$file.before-dotfiles"
  config prepare auto
  cmp "$file" "$root/dot_config/ghostty/config"
  cmp "$file".dotfiles.* "$HOME/previous"
  config prepare mine
  [ "$(cat "$file")" = personal ]
}
