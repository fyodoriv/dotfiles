#!/usr/bin/env bats
# `home/shell-init-cache.zsh`: saved `brew shellenv` and `fnm env` output (#1462).
# brew and fnm are fakes that print what the real programs print.

REPO_ROOT="$BATS_TEST_DIRNAME/.."
CACHE_LIB="$REPO_ROOT/home/shell-init-cache.zsh"
ZSHENV="$REPO_ROOT/home/zshenv"

setup() {
  T="$(cd "$BATS_TEST_TMPDIR" && pwd -P)"
  H="$T/home"
  SAVED="$H/.cache/dotfiles/shell-init"
  CALLS="$T/calls"
  mkdir -p "$H" "$T/bin" "$T/state/fnm_multishells" "$T/fnm/aliases/default/bin"
  : >"$CALLS"

  cat >"$T/bin/fnm" <<FNM
#!/bin/bash
echo "fnm \$*" >>"$CALLS"
link="$T/state/fnm_multishells/\$\$_1\$RANDOM"
dir="\${FNM_DIR:-$T/fnm}"
mkdir -p "$T/state/fnm_multishells"
ln -s "\$dir/aliases/default" "\$link"
echo "export PATH=\"\$link/bin\":\\\$PATH"
echo "export FNM_MULTISHELL_PATH=\"\$link\""
echo "export FNM_DIR=\"\$dir\""
echo "export FNM_ARCH=\"\$3\""
echo "export FNM_FAKE_VERSION=\"1\""
echo "rehash"
FNM
  chmod +x "$T/bin/fnm"
}

# make_brew <prefix> <repository>: Apple has both in one folder. Intel has the
# repository under the prefix and links bin/brew into it.
make_brew() {
  local prefix="$1" repo="$2"
  mkdir -p "$prefix/bin" "$repo/bin" "$repo/Library/Homebrew/cmd"
  echo '# v1' >"$repo/Library/Homebrew/cmd/shellenv.sh"
  cat >"$repo/bin/brew" <<BREW
#!/bin/bash
echo "brew \$*" >>"$CALLS"
[[ "\$PATH:" == "$prefix/bin:$prefix/sbin:"* ]] && exit 0
echo 'export HOMEBREW_PREFIX="$prefix";'
echo "export HOMEBREW_REPOSITORY=\"\$(head -1 "$repo/Library/Homebrew/cmd/shellenv.sh")\";"
echo 'fpath[1,0]="$prefix/share/zsh/site-functions";'
echo 'export FPATH;'
echo 'export PATH="$prefix/bin:$prefix/sbin\${PATH+:\$PATH}";'
echo '[ -z "\${MANPATH-}" ] || export MANPATH=":\${MANPATH#:}";'
echo 'export INFOPATH="$prefix/share/info:\${INFOPATH:-}";'
BREW
  chmod +x "$repo/bin/brew"
  [ "$prefix" = "$repo" ] || ln -sf "$repo/bin/brew" "$prefix/bin/brew"
}

# Exported variables after the brew step, from a clean environment.
brew_env() {
  env -i HOME="$H" PATH="${START_PATH:-/usr/bin:/bin}" MANPATH=/m \
    /bin/zsh -dfc 'source "$1"; _dotfiles_brew_shellenv "$2"; eval "$REPLY"; env' \
    zsh "$CACHE_LIB" "$1/bin/brew" | grep -v '^_=' | sort
}

direct_brew_env() {
  env -i HOME="$H" PATH="${START_PATH:-/usr/bin:/bin}" MANPATH=/m \
    /bin/zsh -dfc 'eval "$("$1" shellenv zsh)"; env' zsh "$1/bin/brew" |
    grep -v '^_=' | sort
}

brew_calls() { grep -c '^brew ' "$CALLS" || true; }
fnm_calls() { grep -c '^fnm ' "$CALLS" || true; }

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# Exported variables after home/zshenv. Link names differ per shell.
fnm_env() {
  env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin" "$@" \
    /bin/zsh -dfc 'CPUTYPE=${FAKE_CPU:-arm64}; source "$1"; env' zsh "$ZSHENV" |
    grep -v '^_=' | sort
}

same_links() { sed "s|$T/state/fnm_multishells/[0-9_]*|LINK|g"; }

link_of() { sed -n 's/^FNM_MULTISHELL_PATH=//p'; }

@test "brew: saved output gives the same exports, on Apple and Intel paths" {
  local layout prefix repo direct first second
  for layout in apple intel; do
    prefix="$T/$layout"
    repo="$prefix"
    [ "$layout" = apple ] || repo="$prefix/Homebrew"
    make_brew "$prefix" "$repo"
    direct="$(direct_brew_env "$prefix")"
    : >"$CALLS"
    first="$(brew_env "$prefix")"
    second="$(brew_env "$prefix")"
    [ "$first" = "$direct" ]
    [ "$second" = "$direct" ]
    [[ "$second" == *"HOMEBREW_PREFIX=$prefix"* ]]
    [ "$(brew_calls)" -eq 1 ]
  done
  local file
  for file in "$SAVED"/brew-*; do
    [ "$(mode_of "$file")" = 600 ]
  done
  [ "$(find "$SAVED" -type f | wc -l | tr -d ' ')" -eq 2 ]
}

@test "brew: an upgrade makes the saved file again" {
  make_brew "$T/p" "$T/p/Homebrew"
  brew_env "$T/p" >/dev/null
  # A Homebrew update changes shellenv.sh and leaves bin/brew as it was.
  echo '# version-two' >"$T/p/Homebrew/Library/Homebrew/cmd/shellenv.sh"
  [[ "$(brew_env "$T/p")" == *"HOMEBREW_REPOSITORY=# version-two"* ]]
  [ "$(brew_calls)" -eq 2 ]
  # A new brew program.
  echo '# changed' >>"$T/p/Homebrew/bin/brew"
  brew_env "$T/p" >/dev/null
  [ "$(brew_calls)" -eq 3 ]
  brew_env "$T/p" >/dev/null
  [ "$(brew_calls)" -eq 3 ]
}

@test "brew: a damaged saved file falls back to the direct call" {
  make_brew "$T/p" "$T/p"
  local direct file damage
  direct="$(direct_brew_env "$T/p")"
  brew_env "$T/p" >/dev/null
  file="$(echo "$SAVED"/brew-*)"
  for damage in empty garbage cut shorter; do
    case "$damage" in
      empty) : >"$file" ;;
      garbage) printf 'export PATH=/broken\n' >"$file" ;;
      cut) head -n 3 "$file" >"$file.new" && mv "$file.new" "$file" ;;
      shorter) grep -v HOMEBREW_PREFIX "$file" >"$file.new" && mv "$file.new" "$file" ;;
    esac
    : >"$CALLS"
    [ "$(brew_env "$T/p")" = "$direct" ]
    [ "$(brew_calls)" -eq 1 ]
    [ "$(brew_env "$T/p")" = "$direct" ]
    [ "$(brew_calls)" -eq 1 ]
  done
}

@test "brew: a folder that cannot be written changes nothing and prints nothing" {
  make_brew "$T/p" "$T/p"
  # A file where the folder should be also stops root.
  : >"$H/.cache"
  local direct
  direct="$(direct_brew_env "$T/p")"
  run brew_env "$T/p"
  [ "$status" -eq 0 ]
  [ "$output" = "$direct" ]
}

@test "brew: a PATH that brew already leads has its own saved result" {
  make_brew "$T/p" "$T/p"
  brew_env "$T/p" >/dev/null
  START_PATH="$T/p/bin:$T/p/sbin:/usr/bin:/bin"
  [ "$(brew_env "$T/p")" = "$(direct_brew_env "$T/p")" ]
  : >"$CALLS"
  [[ "$(brew_env "$T/p")" != *HOMEBREW_PREFIX* ]]
  [ "$(brew_calls)" -eq 0 ]
}

# Exercise the interactive block without loading unrelated prompt plugins.
interactive_fnm() {
  sed -n '/^# ── fnm:/,/^# ── PATH /p' "$REPO_ROOT/home/zshrc" >"$T/zshrc"
  cp "$CACHE_LIB" "$T/shell-init-cache.zsh"
  env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin" "$@" /bin/zsh -dfic '
    [[ -z $WITH_ENV ]] || source "$1"
    source "$2"
    print -r -- "$FNM_MULTISHELL_PATH"
  ' zsh "$ZSHENV" "$T/zshrc"
}

@test "interactive fnm: ignore the old shared link and reuse only the script" {
  mkdir -p "$H/.cache/zsh"
  echo 'export FNM_MULTISHELL_PATH=shared' >"$H/.cache/zsh/fnm.zsh"
  local one two
  one="$(interactive_fnm)"
  two="$(interactive_fnm)"
  [ "$one" != "$two" ]
  [ "$(readlink "$one")" = "$T/fnm/aliases/default" ]
  [ "$(readlink "$two")" = "$T/fnm/aliases/default" ]
  [ "$(fnm_calls)" -eq 1 ]
  grep -q -- '--use-on-cd --corepack-enabled --version-file-strategy=recursive --shell zsh' "$CALLS"

  echo '# upgraded' >>"$T/bin/fnm"
  interactive_fnm >/dev/null
  [ "$(fnm_calls)" -eq 2 ]
  rm "$T/bin/fnm"
  [ -z "$(interactive_fnm PATH=/usr/bin:/bin)" ]
}

@test "interactive fnm: nested zshenv and zshrc keep separate warm entries" {
  local parent child sibling
  parent="$(interactive_fnm)"
  local inherited=(WITH_ENV=1 FNM_DIR="$T/fnm" FNM_ARCH=arm64 FNM_MULTISHELL_PATH="$parent" FAKE_CPU=arm64)
  child="$(interactive_fnm "${inherited[@]}")"
  : >"$CALLS"
  sibling="$(interactive_fnm "${inherited[@]}")"
  [ "$parent" != "$child" ]
  [ "$child" != "$sibling" ]
  [ -L "$parent" ] && [ -L "$child" ] && [ -L "$sibling" ]
  [ "$(fnm_calls)" -eq 0 ]
}

@test "fnm: saved output gives the same exports and one link per shell" {
  local direct first second
  direct="$(env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin" /bin/zsh -dfc \
    'eval "$(fnm env --arch arm64)"; print -r -- "$PATH"')"
  : >"$CALLS"
  first="$(fnm_env)"
  second="$(fnm_env)"
  [ "$(fnm_calls)" -eq 1 ]
  [ "$(same_links <<<"$first")" = "$(same_links <<<"$second")" ]
  [ "$(same_links <<<"$second" | sed -n 's/^PATH=//p')" = "$(same_links <<<"$direct")" ]
  local one two
  one="$(link_of <<<"$first")"
  two="$(link_of <<<"$second")"
  [ "$one" != "$two" ]
  [ "$(readlink "$one")" = "$T/fnm/aliases/default" ]
  [ "$(readlink "$two")" = "$T/fnm/aliases/default" ]
  [ "$(mode_of "$SAVED"/fnm-*)" = 600 ]
}

@test "fnm: an upgrade, another FNM_DIR or a lost link folder calls fnm again" {
  fnm_env >/dev/null
  echo '# upgraded' >>"$T/bin/fnm"
  fnm_env >/dev/null
  [ "$(fnm_calls)" -eq 2 ]

  [[ "$(fnm_env FNM_DIR="$T/other")" == *"FNM_DIR=$T/other"* ]]
  [ "$(fnm_calls)" -eq 3 ]
  # A child shell's variables do not replace the login shell's saved file.
  fnm_env >/dev/null
  [ "$(fnm_calls)" -eq 3 ]

  rm -rf "$T/state/fnm_multishells"
  local link
  link="$(fnm_env | link_of)"
  [ "$(fnm_calls)" -eq 4 ]
  [ -L "$link" ]
}

@test "fnm: Apple and Intel arch each get their own saved value" {
  [[ "$(fnm_env FAKE_CPU=arm64)" == *"FNM_ARCH=arm64"* ]]
  [[ "$(fnm_env FAKE_CPU=x86_64)" == *"FNM_ARCH=x64"* ]]
}

@test "fnm: a damaged file or an unwritable folder falls back to fnm" {
  fnm_env >/dev/null
  echo junk >"$(echo "$SAVED"/fnm-*)"
  [[ "$(fnm_env)" == *"FNM_FAKE_VERSION=1"* ]]
  [ "$(fnm_calls)" -eq 2 ]

  rm -rf "$H/.cache"
  : >"$H/.cache"
  run fnm_env
  [ "$status" -eq 0 ]
  [[ "$output" == *"FNM_FAKE_VERSION=1"* ]]
  [[ "$output" != *"zf_"* ]]
  [[ "$output" != *"no such file"* ]]
}

@test "home/zshrc and home/zshenv start no uname, sed, grep or readlink" {
  local code
  code="$(sed -n '1,/^# ── Shell history/p' "$REPO_ROOT/home/zshrc" | grep -v '^ *#'
    grep -v '^ *#' "$ZSHENV")"
  [[ "$code" != *'uname -m'* ]]
  [[ "$code" != *'| sed '* ]]
  [[ "$code" != *'| grep '* ]]
  [[ "$code" != *'readlink '* ]]
  [[ "$code" != *'$(dirname'* ]]
  # The zshrc fnm fallback runs only without ~/.cache/zsh/fnm.zsh (#1626).
  [[ "$(grep -v '^ *#' "$ZSHENV")" != *'$(fnm env'* ]]
  [[ "$code" != *'brew shellenv)'* ]]
}

# Run the brew step from folder $1 with the given variables.
brew_in() {
  local dir="$1"
  shift
  (cd "$dir" && env -i PATH=/usr/bin:/bin "$@" /bin/zsh -dfc \
    'source "$1"; _dotfiles_brew_shellenv "$2"; eval "$REPLY"; print -r -- "$HOMEBREW_PREFIX"' \
    zsh "$CACHE_LIB" "$T/p/bin/brew")
}

@test "a relative XDG_CACHE_HOME or HOME never names a folder under the current one" {
  make_brew "$T/p" "$T/p"
  local work="$T/work" home
  mkdir -p "$work"
  [ "$(brew_in "$work" HOME="$H" XDG_CACHE_HOME=rel)" = "$T/p" ]
  [ ! -e "$work/rel" ]
  [ -d "$SAVED" ]
  : >"$CALLS"
  for home in relhome ""; do
    [ "$(brew_in "$work" HOME="$home")" = "$T/p" ]
    [ "$(brew_in "$work" HOME="$home" XDG_CACHE_HOME=rel)" = "$T/p" ]
  done
  [ "$(brew_calls)" -eq 4 ]
  [ -z "$(ls -A "$work")" ]
}

@test "a saved file that others can change, or a link, is not run" {
  make_brew "$T/p" "$T/p"
  brew_env "$T/p" >/dev/null
  local file
  file="$(echo "$SAVED"/brew-*)"
  local kind
  for kind in folder file link; do
    : >"$CALLS"
    case "$kind" in
      folder) chmod 777 "$SAVED" ;;
      file) chmod 666 "$file" ;;
      link) mv "$file" "$T/elsewhere" && ln -s "$T/elsewhere" "$file" ;;
    esac
    [[ "$(brew_env "$T/p" 2>"$T/err")" == *"HOMEBREW_PREFIX=$T/p"* ]]
    [ "$(cat "$T/err")" = "" ]
    [ "$(brew_calls)" -eq 1 ]
    chmod 700 "$SAVED"
    # The next shell makes a good file again.
    rm -f "$file"
    brew_env "$T/p" >/dev/null
  done
}

@test "shells with another language setting share the saved file" {
  make_brew "$T/pré" "$T/pré"
  local lang
  for lang in C.UTF-8 C C.UTF-8; do
    (cd "$T" && env -i PATH=/usr/bin:/bin HOME="$H" LC_ALL="$lang" /bin/zsh -dfc \
      'source "$1"; _dotfiles_brew_shellenv "$2"' zsh "$CACHE_LIB" "$T/pré/bin/brew")
  done
  [ "$(brew_calls)" -eq 1 ]
}

@test "home/zshrc brew block: PATH and HOMEBREW_PREFIX on Apple and Intel" {
  local cpu prefix
  make_brew "$T/apple" "$T/apple"
  make_brew "$T/intel" "$T/intel/Homebrew"
  mkdir -p "$T/rc"
  cp "$CACHE_LIB" "$T/rc/"
  sed -n '/^# ── Homebrew (arm64/,/^# ── fnm/p' "$REPO_ROOT/home/zshrc" |
    sed "s|/opt/homebrew|$T/apple|g; s|/usr/local|$T/intel|g" >"$T/rc/block.zsh"
  for cpu in arm64 x86_64; do
    prefix="$T/apple"
    [ "$cpu" = arm64 ] || prefix="$T/intel"
    run env -i HOME="$H" PATH="$T/apple/bin:/usr/bin::/bin" /bin/zsh -dfc \
      'CPUTYPE=$2; DOTFILES_JETBRAINS_FAST_SHELL=0; source "$1"; print -r -- "$HOMEBREW_PREFIX"; print -r -- "$PATH"' \
      zsh "$T/rc/block.zsh" "$cpu"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$prefix" ]
    [[ "${lines[1]}" == "$prefix/bin:$prefix/sbin:"* ]]
    if [ "$cpu" = x86_64 ]; then
      # The arm64 folders are gone, and an empty entry stays.
      [ "${lines[1]}" = "$prefix/bin:$prefix/sbin:/usr/bin::/bin" ]
    fi
  done

  # An empty last entry (the current folder) goes away on x86_64.
  run env -i HOME="$H" PATH="/usr/bin:/bin:" /bin/zsh -dfc \
    'CPUTYPE=x86_64; DOTFILES_JETBRAINS_FAST_SHELL=0; source "$1"; print -r -- "$PATH"' \
    zsh "$T/rc/block.zsh"
  [ "$status" -eq 0 ]
  [ "$output" = "$T/intel/bin:$T/intel/sbin:/usr/bin:/bin" ]
}

@test "a HOME with spaces works" {
  H="$T/a home"
  SAVED="$H/.cache/dotfiles/shell-init"
  mkdir -p "$H"
  fnm_env >/dev/null
  [[ "$(fnm_env)" == *"FNM_FAKE_VERSION=1"* ]]
  [ "$(fnm_calls)" -eq 1 ]
}

@test "nounset, errexit and noclobber in the caller do not break a start" {
  local i
  for i in first saved damaged; do
    [ "$i" != damaged ] || echo junk >"$(echo "$SAVED"/fnm-*)"
    run env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin" /bin/zsh -dfc \
      'setopt nounset errexit noclobber; source "$1"; print -r -- "$FNM_FAKE_VERSION"' zsh "$ZSHENV"
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
  done
}

@test "20 shells at once get 20 different fnm links" {
  fnm_env >/dev/null
  local i
  for i in $(seq 1 20); do
    fnm_env 2>"$T/err-$i" | link_of >"$T/link-$i" &
  done
  wait
  [ "$(cat "$T"/link-* | sort -u | wc -l | tr -d ' ')" -eq 20 ]
  [ -z "$(cat "$T"/err-*)" ]
}

@test "a relative link and a link to a link for ~/.zshenv find the saved files" {
  mkdir -p "$T/repo/home"
  cp "$ZSHENV" "$CACHE_LIB" "$T/repo/home/"
  ln -s ../repo/home/zshenv "$H/.zshenv"
  ln -s .zshenv "$H/chain"
  local start
  for start in "$H/.zshenv" "$H/chain"; do
    run env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin" /bin/zsh -dfc \
      'source "$1"; print -r -- "$FNM_FAKE_VERSION"' zsh "$start"
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
  done
  [ "$(fnm_calls)" -eq 1 ]
}

@test "a relative link and a link to a link for ~/.zshrc put the repo bin on PATH" {
  mkdir -p "$T/repo/home" "$T/repo/bin" "$T/work"
  : >"$T/repo/home/zshrc"
  sed -n '/^# Derive dotfiles dir/,/^unset _dotfiles_bin/p' "$REPO_ROOT/home/zshrc" >"$T/lookup.zsh"
  path_after() {
    (cd "$T/work" && env -i HOME="$H" PATH=/usr/bin:/bin /bin/zsh -dfc \
      'source "$1"; print -r -- "$PATH"' zsh "$T/lookup.zsh")
  }

  ln -s ../repo/home/zshrc "$H/.zshrc"
  [ "$(path_after)" = "$T/repo/bin:$H/bin:/usr/bin:/bin" ]

  mv "$H/.zshrc" "$H/.zshrc-next"
  ln -s .zshrc-next "$H/.zshrc"
  [ "$(path_after)" = "$T/repo/bin:$H/bin:/usr/bin:/bin" ]

  # A plain file names no dotfiles folder.
  rm "$H/.zshrc"
  : >"$H/.zshrc"
  [ "$(path_after)" = "$H/bin:/usr/bin:/bin" ]
}
