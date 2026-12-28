# Saved output of `brew shellenv` and `fnm env`, so a shell start runs neither
# program (#1462). zsh only: zshenv and zshrc source it; bash and sh do not.
#
# Each function puts the script in REPLY, and the caller runs `eval "$REPLY"`
# at top level. A saved script is used only while the program's path, size and
# time are the same. A missing or damaged file means a direct call. So does a
# folder or a file that another user can change, and a linked file.

zmodload -F zsh/stat b:zstat 2>/dev/null || :
zmodload -F zsh/files b:zf_ln b:zf_mkdir b:zf_mv b:zf_rm 2>/dev/null || :
zmodload zsh/datetime 2>/dev/null || :

# Only an absolute path: a relative one would run a file from the current
# folder. Empty means that nothing is saved.
typeset -g _dotfiles_init_dir=""
if [[ ${XDG_CACHE_HOME-} == /* ]]; then
  _dotfiles_init_dir="$XDG_CACHE_HOME/dotfiles/shell-init"
elif [[ ${HOME-} == /* ]]; then
  _dotfiles_init_dir="$HOME/.cache/dotfiles/shell-init"
fi

# True for a path that you own and that no one else can write.
_dotfiles_init_private() {
  emulate -L zsh
  local -A st
  [[ -O $1 ]] && zstat -H st -- "$1" 2>/dev/null && (( ! (st[mode] & 8#22) ))
}

# REPLY = path, size and time of each file that exists.
_dotfiles_init_stamp() {
  emulate -L zsh
  local file
  local -A st
  REPLY=""
  for file in "$@"; do
    [[ -e $file ]] || continue
    zstat -H st -- "$file" 2>/dev/null || return 1
    REPLY+="${file:A}|${st[size]}|${st[mtime]};"
  done
  [[ -n $REPLY ]]
}

# _dotfiles_init_read FILE KEY: REPLY = the saved text.
# Fails when the file is missing, has another key, or is damaged.
_dotfiles_init_read() {
  emulate -L zsh
  setopt no_multibyte # the length is in bytes, in every language setting
  local all head body
  [[ -f $1 && ! -L $1 && -r $1 ]] || return 1
  _dotfiles_init_private "${1:h}" && _dotfiles_init_private "$1" || return 1
  all="$(<$1)"
  head="${all%%$'\n'*}"
  [[ $head == 'v1 '<-> && $all == *$'\n#end' ]] || return 1
  body="${all#*$'\n'}"
  [[ ${body%%$'\n'*} == "${2//$'\n'/ }" ]] || return 1
  body="${body#*$'\n'}"
  body="${body%$'\n#end'}"
  (( ${#body} == ${head#v1 } )) || return 1
  REPLY=$body
}

# _dotfiles_init_write FILE KEY TEXT: one rename, mode 600. A folder that
# cannot be written is not an error.
_dotfiles_init_write() {
  emulate -L zsh
  setopt no_multibyte
  local tmp="$1.$$.$RANDOM"
  [[ -d ${1:h} ]] || zf_mkdir -p -m 700 -- ${1:h} 2>/dev/null || return 0
  _dotfiles_init_private "${1:h}" || return 0
  {
    (umask 077 && print -rn -- "v1 ${#3}"$'\n'"${2//$'\n'/ }"$'\n'"$3"$'\n#end\n' >| "$tmp") &&
      zf_mv -f -- "$tmp" "$1"
  } 2>/dev/null || zf_rm -f -- "$tmp" 2>/dev/null
  return 0
}

# _dotfiles_brew_shellenv /path/to/brew
_dotfiles_brew_shellenv() {
  emulate -L zsh
  local brew=$1 prefix=${1:h:h} first=0 key="" file
  # brew prints nothing when its folders already lead PATH.
  [[ "$PATH:" == "$prefix/bin:$prefix/sbin:"* ]] && first=1
  file="$_dotfiles_init_dir/brew-${${prefix#/}//\//-}-$first"
  # Homebrew updates change shellenv.sh and can leave bin/brew as it was.
  if [[ -n $_dotfiles_init_dir ]] && _dotfiles_init_stamp "$brew" "${brew:A:h:h}/Library/Homebrew/cmd/shellenv.sh"; then
    key="$brew $first $REPLY"
    _dotfiles_init_read "$file" "$key" && return 0
  fi
  REPLY="$("$brew" shellenv zsh)" && [[ -n $key ]] &&
    _dotfiles_init_write "$file" "$key" "$REPLY"
  return 0
}

# _dotfiles_fnm_env ARGS: the arguments of `fnm env`.
# fnm gives each shell its own "multishell" link, so the saved script holds a
# placeholder and each shell makes its own link, as `fnm env` does.
_dotfiles_fnm_env() {
  emulate -L zsh
  local key="" file="" mask="" name saved dir target link out
  local -a st
  local -i now
  if [[ -n $_dotfiles_init_dir ]] && _dotfiles_init_stamp "${commands[fnm]}"; then
    key="$* $REPLY HOME=${HOME-}"
    [[ -d ${HOME-}/.fnm ]] && key+=" legacy"
    # Variables that change what `fnm env` prints. The mask is in the file
    # name, so a login shell and its child shells do not replace each other.
    for name in FNM_DIR FNM_NODE_DIST_MIRROR FNM_LOGLEVEL FNM_COREPACK_ENABLED \
      FNM_RESOLVE_ENGINES FNM_ARCH FNM_VERSION_FILE_STRATEGY \
      XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR; do
      if (( ${(P)+name} )); then
        mask+=1
        key+=" $name=${(P)name}"
      else
        mask+=0
      fi
    done
    # In a nested shell both startup files inherit the same variables.
    # Keep the chpwd script separate from the plain zshenv script.
    [[ " $* " == *' --use-on-cd '* ]] && mask+="-cd"
    file="$_dotfiles_init_dir/fnm-$mask"
  fi

  if [[ -n $key ]] && _dotfiles_init_read "$file" "$key"; then
    saved=$REPLY
    dir="${saved%%$'\n'*}"; saved="${saved#*$'\n'}"
    target="${saved%%$'\n'*}"; saved="${saved#*$'\n'}"
    if [[ -d $dir && -n $target ]]; then
      (( now = EPOCHREALTIME * 1000 ))
      link="$dir/${$}_$now"
      while [[ -e $link || -L $link ]]; do
        (( now++ ))
        link="$dir/${$}_$now"
      done
      if zf_ln -s -- "$target" "$link" 2>/dev/null; then
        REPLY="${saved//__DOTFILES_FNM_LINK__/$link}"
        return 0
      fi
    fi
  fi

  REPLY="$(fnm env "$@" 2>/dev/null)" || return 0
  # Save only the form this file knows. Else each shell calls fnm.
  [[ -n $key && $REPLY == *'export FNM_MULTISHELL_PATH="'* ]] || return 0
  out=$REPLY
  link="${out#*export FNM_MULTISHELL_PATH=\"}"
  link="${link%%\"*}"
  if [[ -L $link ]] && zstat -L -A st +link -- "$link" 2>/dev/null; then
    _dotfiles_init_write "$file" "$key" \
      "${link:h}"$'\n'"${st[1]}"$'\n'"${out//"$link"/__DOTFILES_FNM_LINK__}"
  fi
  REPLY=$out
}
