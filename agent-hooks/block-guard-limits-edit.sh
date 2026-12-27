#!/bin/bash
# Blocks agent writes to the agent-usage-guard limits file and its log:
# ~/.config/dotfiles/guard-limits.env and ~/.local/state/dotfiles/guard-limits.log.
# Only the owner approves a limit, through `dotfiles guard-limits set`
# (bin/dotfiles-guard-limits). A hand edit by an agent would skip that
# approval and leave no log line (dotfiles#905).
# Receives Claude Code or Codex PreToolUse tool input as JSON on stdin.
# Edit, Write, MultiEdit: blocks a file_path whose name is one of the two.
# Bash: blocks a command that names one of them and also writes: an output
# redirect to any file but /dev/null, or a write tool (cp, mv, tee, sed -i, an
# interpreter, apply_patch, ...). Reading it (cat, rg, jq, stat) passes, and
# so does `dotfiles guard-limits ...`, which never names the file.
# A path this hook cannot read (built from parts) is the doctor's job:
# `claude.guard_limits_approved` warns on a change without an approved line.
# There is no opt-out variable: the owner edits the file in their own shell.
# It needs no bootstrap-endpoint-path.sh: it runs only macOS system tools
# (plutil, perl, readlink by absolute path; cat). Tool names below are
# patterns it matches, not programs it runs.

set -euo pipefail

# bash-hooks.sh has read the input already.
input="${_dotfiles_hook_input-$(cat)}"

# Fast exit: most shell commands do not name either file. A file edit always
# goes on: its path may be a symlink with another name.
case "$input" in
  *[Gg][Uu][Aa][Rr][Dd]-[Ll][Ii][Mm][Ii][Tt][Ss]* | *'"file_path"'*) ;;
  *) exit 0 ;;
esac

case "${BASH_SOURCE[0]}" in
  */*) _hook_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _hook_dir=. ;;
esac
# shellcheck source=refuse.sh
source "$_hook_dir/refuse.sh" || exit 2

_json_field() {
  printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - -- - 2>/dev/null || true
}

_block() {
  refuse 'agents may not edit ~/.config/dotfiles/guard-limits.env or its log.
Those hold the agent-usage-guard limits the owner approved.
  See them:        dotfiles guard-limits
  Propose a change: dotfiles guard-limits set <KEY> <value>   (the owner approves it)
  Check the file:  dotfiles guard-limits check'
}

# Case-insensitive, like the default macOS file system. Bash matching, not a
# grep pipe: no race on grep -q, and no extra process.
shopt -s nocasematch
names_re='guard-limits\.(env|log)'

file="$(_json_field tool_input.file_path)"
if [ -n "$file" ]; then
  [[ "${file##*/}" =~ ^${names_re}$ ]] && _block
  # A symlink with another name that points at one of the files: follow up
  # to 8 links, each relative to the folder of the link.
  case "$file" in
    /*) ;;
    *) cwd="$(_json_field cwd)"; file="${cwd:-$PWD}/$file" ;;
  esac
  hops=0
  while [ -L "$file" ] && [ "$hops" -lt 8 ]; do
    target="$(/usr/bin/readlink "$file" 2>/dev/null || true)"
    [ -n "$target" ] || break
    case "$target" in /*) file="$target" ;; *) file="${file%/*}/$target" ;; esac
    [[ "${file##*/}" =~ ^${names_re}$ ]] && _block
    hops=$((hops + 1))
  done
  exit 0
fi

command="$(_json_field tool_input.command)"
[ -n "$command" ] || exit 0
[[ "$command" =~ $names_re ]] || exit 0

# Any output redirect (> >> >| &>) in the same command, unless its target
# is /dev/null, /dev/stdout, /dev/stderr or a file descriptor. This also
# covers a variable that holds the path: f=...guard-limits.env; echo > "$f".
while IFS= read -r t; do
  case "$t" in
    "" | /dev/null | /dev/stdout | /dev/stderr) ;;
    *) _block ;;
  esac
done < <(printf '%s\n' "$command" | /usr/bin/perl -ne '
  while (/(?<![<0-9])[0-9]*&?>>?\|?\s*([^\s;&|<>()]+)/g) {
    my $t = $1; $t =~ s/^["\x27]+|["\x27]+$//g; print "$t\n";
  }')

# A tool that can write, named as a word in the same command.
writers='tee|cp|mv|ln|install|rm|unlink|truncate|dd|touch|chmod|chown|rsync|ditto|sd|ed|ex|vi|vim|nvim|nano|emacs|python[0-9.]*|perl|ruby|node|deno|bun|osascript|apply_patch|chezmoi'
writer_re="(^|[^[:alnum:]_.-])(${writers})([[:space:];&|)]|\$)"
[[ "$command" =~ $writer_re ]] && _block
# sed -i, sed -Ei, sed -E -i, sed --in-place.
shopt -u nocasematch
sed_re='(^|[^[:alnum:]_-])sed([[:space:]]+-[^[:space:]]+)*[[:space:]]+(-[a-zA-Z]*i|--in-place)'
[[ "$command" =~ $sed_re ]] && _block
exit 0
