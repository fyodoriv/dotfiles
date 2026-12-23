#!/usr/bin/env bats
# home/vimrc: the lessons work with the keys they teach, the Python keys work,
# someone's own ~/.vimrc is kept, and plugins are optional and pinned.
# shellcheck disable=SC2016 # single quotes hold vim expressions, not shell

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"
  export VIM_TEST_OUT="$BATS_TEST_TMPDIR/out"
  mkdir -p "$HOME"
}

need_vim() {
  command -v vim >/dev/null 2>&1 || skip "vim not installed"
}

# Runs vim without a screen; extra arguments go to vim.
run_vim() {
  run vim -es -u "$REPO_ROOT/home/vimrc" "$@" </dev/null
}

@test "vimrc: every lesson is done with the keys its text teaches" {
  need_vim
  run_vim -S "$REPO_ROOT/tests/fixtures/vim-lessons.vim"
  echo "$output"
  cat "$VIM_TEST_OUT"
  [ "$status" -eq 0 ]
  for day in 1 2 3 4 5 6; do
    grep -Eq "^$day\|0 of ([0-9]) done.*\|\1 of \1 done. Day $day finished" "$VIM_TEST_OUT"
  done
  grep -Eq '^7\|0 of 3 done.*\|3 of 3 done. That was the last day' "$VIM_TEST_OUT"
  grep -q '^marker|A line that starts with --- changed' "$VIM_TEST_OUT"
  grep -q '^outside|Open a lesson first' "$VIM_TEST_OUT"
  grep -q '^day9|There is no day 9' "$VIM_TEST_OUT"
  # After the last day, :Practice starts again at day 1.
  grep -q '^next|DAY 1 OF 7' "$VIM_TEST_OUT"
  grep -q '^keys|VIM KEYS' "$VIM_TEST_OUT"
}

@test "vimrc: loads without an error and sets up a Python file" {
  need_vim
  printf 'x = 1\n' > "$BATS_TEST_TMPDIR/a.py"
  run_vim -V1 "$BATS_TEST_TMPDIR/a.py" \
    -c 'call writefile([&filetype, &shiftwidth, &colorcolumn, &modeline, maparg("<F5>", "n") != "", maparg("jk", "i")], $VIM_TEST_OUT)' -c 'qall!'
  echo "$output"
  [ "$status" -eq 0 ]
  if grep -Eq 'E[0-9]+:|Error detected' <<<"$output"; then false; fi
  [ "$(tr '\n' ' ' < "$VIM_TEST_OUT")" = "python 4 89 0 1 <Esc> " ]
}

@test "vimrc: keeps no undo history for secrets, and keeps it for other files" {
  need_vim
  # Bats works in a temporary folder, which never has undo history, so that
  # rule is dropped here to test the rule for names.
  for f in .env prod.env id_rsa credentials.json my-secrets.txt notes.txt; do
    echo one > "$HOME/$f"
    run_vim -c 'autocmd! dotfiles_vim BufReadPre /tmp/*,/private/tmp/*,/var/folders/*,/private/var/folders/*' \
      -c "edit $HOME/$f" -c 'call writefile([&l:undofile . &l:swapfile], $VIM_TEST_OUT, "a")' -c 'qall!'
  done
  [ "$(tr '\n' ' ' < "$VIM_TEST_OUT")" = "00 00 00 00 00 11 " ]
}

@test "vimrc: ~/.vimrc.local wins" {
  need_vim
  echo 'set colorcolumn=100' > "$HOME/.vimrc.local"
  run_vim -c 'call writefile([&colorcolumn], $VIM_TEST_OUT)' -c 'qall!'
  [ "$(cat "$VIM_TEST_OUT")" = "100" ]
}

@test "vimrc: F5 runs with the nearest .venv, also in a folder with a space and a comma" {
  need_vim
  local dir="$BATS_TEST_TMPDIR/My Projects, new/app"
  mkdir -p "$dir/.venv/bin" "$dir/src"
  printf '#!/bin/bash\necho "venv $1" > "$VIM_TEST_OUT"\n' > "$dir/.venv/bin/python"
  chmod +x "$dir/.venv/bin/python"
  echo 'x = 1' > "$dir/src/a.py"
  run_vim "$dir/src/a.py" -c 'call feedkeys("\<F5>", "xt")' -c 'qall!'
  grep -q "^venv .*My Projects, new/app/src/a.py$" "$VIM_TEST_OUT"
}

@test "vimrc: the lint key lists what ruff finds" {
  need_vim
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf 'import os\n' > "$BATS_TEST_TMPDIR/a.py"
  printf '#!/bin/bash\necho "%s:1:8: F401 unused import"\nexit 1\n' "$BATS_TEST_TMPDIR/a.py" > "$BATS_TEST_TMPDIR/bin/ruff"
  chmod +x "$BATS_TEST_TMPDIR/bin/ruff"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_vim "$BATS_TEST_TMPDIR/a.py" -c "call feedkeys(' ce', 'xt')" \
    -c 'call writefile(map(getqflist(), "v:val.lnum . \" \" . v:val.text"), $VIM_TEST_OUT)' -c 'qall!'
  grep -q '^1 F401 unused import' "$VIM_TEST_OUT"
}

# A stand-in for github.com that has one of the plugins.
fake_plugin_host() {
  local repo="$BATS_TEST_TMPDIR/host/tpope/vim-commentary"
  mkdir -p "$repo"
  export GIT_CONFIG_GLOBAL=/dev/null
  git -C "$repo" init -q
  git -C "$repo" config uploadpack.allowAnySHA1InWant true
  echo '" plugin' > "$repo/plugin.vim"
  git -C "$repo" add plugin.vim
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -qm one
  PIN="$(git -C "$repo" rev-parse HEAD)"
  sed -E "s#^(tpope/vim-commentary +)[0-9a-f]{40}#\\1$PIN#" \
    "$REPO_ROOT/.chezmoiscripts/run_after_vim-plugins.sh" > "$BATS_TEST_TMPDIR/install.sh"
}

@test "vim plugins: installs the pinned commit, warns on a failed download, does not download twice" {
  fake_plugin_host
  ln -s "$REPO_ROOT/home/vimrc" "$HOME/.vimrc"
  export CHEZMOI_SOURCE_DIR="$REPO_ROOT" DOTFILES_VIM_PLUGIN_URL="file://$BATS_TEST_TMPDIR/host"
  run bash "$BATS_TEST_TMPDIR/install.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ vim plugin tpope/vim-commentary"* ]]
  [[ "$output" == *"not downloaded:"*"dense-analysis/ale"* ]]
  [ "$(git -C "$HOME/.vim/pack/dotfiles/opt/tpope-vim-commentary" rev-parse HEAD)" = "$PIN" ]
  # No half-made folder is left for vim to load.
  [ "$(ls -A "$HOME/.vim/pack/dotfiles/opt")" = "tpope-vim-commentary" ]
  run bash "$BATS_TEST_TMPDIR/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" != *"✓ vim plugin"* ]]
}

@test "vim plugins: nothing is installed for someone with their own vimrc" {
  echo 'set number' > "$HOME/.vimrc"
  export CHEZMOI_SOURCE_DIR="$REPO_ROOT" DOTFILES_VIM_PLUGIN_URL="file:///nowhere"
  run bash "$REPO_ROOT/.chezmoiscripts/run_after_vim-plugins.sh"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$HOME/.vim" ]
}

@test "vim plugins: every plugin has a full commit and a row in docs/vim.md" {
  local repo commit rows=0
  while read -r repo commit; do
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]]
    grep -qF "| ${repo#*/} |" "$REPO_ROOT/docs/vim.md" || grep -qF "| $repo |" "$REPO_ROOT/docs/vim.md"
    rows=$((rows + 1))
  done < <(sed -n '/^PLUGINS="$/,/^"$/p' "$REPO_ROOT/.chezmoiscripts/run_after_vim-plugins.sh" | grep /)
  [ "$rows" -eq 6 ]
}
