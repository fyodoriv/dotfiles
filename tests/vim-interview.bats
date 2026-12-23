#!/usr/bin/env bats
# home/vimrc-interview: plain vim for interview practice, with no helper left on.
# shellcheck disable=SC2016 # single quotes hold vim expressions, not shell

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"
  export VIM_TEST_OUT="$BATS_TEST_TMPDIR/out"
  mkdir -p "$HOME"
  command -v vim >/dev/null 2>&1 || skip "vim not installed"
}

run_vim() {
  local rc="$1"
  shift
  run vim -es -u "$REPO_ROOT/home/$rc" "$@" </dev/null
}

@test "interview vim: every helper of the full vim is off, and nothing leaks in" {
  mkdir -p "$HOME/.vim/plugin" "$HOME/.vim/pack/dotfiles/opt/ale/plugin"
  echo 'let g:helper = 1' | tee "$HOME/.vim/plugin/mine.vim" "$HOME/.vim/pack/dotfiles/opt/ale/plugin/ale.vim" "$HOME/.vimrc" "$HOME/.vimrc.local" >/dev/null
  echo 'x = 1' > "$HOME/a.py"
  local check='call writefile([exists("g:helper") . " " . (maparg("jk", "i") != "") . (maparg("<F6>", "n") != "") . (maparg("<Space>rr", "n") != "") . (&colorcolumn != "") . &undofile . &swapfile . " " . &number . (maparg("<F5>", "n") != "") . exists("g:loaded_matchparen") . " " . &filetype], $VIM_TEST_OUT, "a")'
  # The full vim first: it proves that this test can see each helper.
  run_vim vimrc "$HOME/a.py" -c "$check" -c 'qall!'
  run_vim vimrc-interview "$HOME/a.py" -c "$check" -c 'qall!'
  [ "$status" -eq 0 ]
  cat "$VIM_TEST_OUT"
  grep -q '^1 1111' "$VIM_TEST_OUT"
  [ "$(tail -1 "$VIM_TEST_OUT")" = "0 000000 111 python" ]
}

@test "interview vim: loads without an error" {
  echo 'x = 1' > "$HOME/a.py"
  run_vim vimrc-interview -V1 "$HOME/a.py" -c 'qall!'
  [ "$status" -eq 0 ]
  if grep -Eq 'E[0-9]+:|Error detected' <<<"$output"; then echo "$output"; false; fi
}

@test "interview vim: with no file it starts a Python answer that is kept" {
  run_vim vimrc-interview -c 'doautocmd VimEnter' -c 'call setline(1, "print(1)")' -c 'call writefile([&filetype], $VIM_TEST_OUT)' -c 'wqall'
  echo "$output"
  [ "$(cat "$VIM_TEST_OUT")" = python ]
  [ "$(cat "$HOME"/interview-practice/*.py)" = "print(1)" ]
}

@test "interview vim: F5 saves and runs the file, also in a folder with a space" {
  mkdir -p "$HOME/my files"
  echo 'open("ran", "w").write("yes")' > "$HOME/my files/a.py"
  cd "$HOME"
  run_vim vimrc-interview "$HOME/my files/a.py" -c 'execute "normal \<F5>"' -c 'qall!'
  [ "$(cat "$HOME/ran")" = yes ]
}

@test "interview vim: F5 also works while you type, in both vims" {
  cd "$HOME"
  for rc in vimrc vimrc-interview; do
    rm -f ran
    echo 'open("ran", "w").write("yes")' > a.py
    run_vim "$rc" a.py -c 'execute "normal A\<F5>"' -c 'qall!'
    [ "$(cat ran)" = yes ]
    [ "$(cat a.py)" = 'open("ran", "w").write("yes")' ]
  done
}

@test "interview vim: :Interview on a new file shows your answer when you come back" {
  real="$(command -v vim)"
  mkdir -p "$HOME/bin"
  # A stand-in for the interview vim: it saves an answer in the last file named.
  printf '#!/bin/sh\nfor f in "$@"; do :; done\necho "my answer" > "$f"\n' > "$HOME/bin/vim"
  chmod +x "$HOME/bin/vim"
  PATH="$HOME/bin:$PATH" run "$real" -es -u "$REPO_ROOT/home/vimrc" "$HOME/new.py" -c 'Interview %' -c 'call writefile([getline(1)], $VIM_TEST_OUT)' -c 'qall!' </dev/null
  [ "$(cat "$VIM_TEST_OUT")" = "my answer" ]
}

@test "interview vim: :Interview refuses a file with unsaved changes" {
  echo 'x = 1' > "$HOME/a.py"
  run_vim vimrc "$HOME/a.py" -c 'call setline(1, "x = 2")' -c 'redir! > $VIM_TEST_OUT' -c 'Interview %' -c 'redir END' -c 'qall!'
  grep -q 'Save the file first: :w' "$VIM_TEST_OUT"
  [ "$(cat "$HOME/a.py")" = "x = 1" ]
}

@test "interview vim: the shell has the vim-interview command" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  line="$(grep '^alias vim-interview=' "$REPO_ROOT/home/zshrc")"
  mkdir -p "$BATS_TEST_TMPDIR/re po/home"
  echo "$line" > "$BATS_TEST_TMPDIR/re po/home/zshrc"
  ln -s "$BATS_TEST_TMPDIR/re po/home/zshrc" "$HOME/.zshrc"
  run zsh -fc 'source ~/.zshrc; print -r -- ${(Q)${(z)aliases[vim-interview]}[3]}'
  [ "$output" = "$(cd "$BATS_TEST_TMPDIR/re po/home" && pwd -P)/vimrc-interview" ]
}
