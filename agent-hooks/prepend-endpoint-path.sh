#!/bin/bash
# Prepend dotfiles/bin before agent Shell/Bash/Task tool commands.
#
# Agent Shell subshells can run in a sandbox with
# PATH=/opt/homebrew/bin:/usr/bin:/bin (no dotfiles/bin). preToolUse
# The input update runs after the agent's PATH snapshot restore.

set -euo pipefail

unset BASH_ENV ENV

_hook_dir="${_dotfiles_hook_dir:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
# shellcheck source=bootstrap-endpoint-path.sh
source "$_hook_dir/bootstrap-endpoint-path.sh"

_resolve_dotfiles_dir() {
  local candidate home="${HOME:-}"
  for candidate in \
    "${home}/apps/tooling/dotfiles" \
    "${home}/apps/dotfiles" \
    "${home}/dotfiles"; do
    if [ -d "${candidate}/bin" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# bash-hooks.sh has read the input already.
input="${_dotfiles_hook_input-$(cat)}"
# One plutil call reads every top-level field below (#921). XML escapes <, >
# and &, so no value can fake a key line. Input with a JSON null does not
# convert; then each field costs its own plutil call.
_input_xml="$(printf '%s' "$input" \
  | /usr/bin/plutil -convert xml1 -o - -- - 2>/dev/null || true)"
_field() {
  local re value
  if [ -z "$_input_xml" ]; then
    printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - -- - 2>/dev/null || true
    return 0
  fi
  re=$'\n\t<key>'"$1"$'</key>\n\t<string>([^<]*)</string>\n'
  [[ "$_input_xml" =~ $re ]] || return 0
  value="${BASH_REMATCH[1]//&lt;/<}"
  value="${value//&gt;/>}"
  printf '%s' "${value//&amp;/&}"
}
_is_codex=false
_turn_id="$(_field turn_id)"
[ -z "$_turn_id" ] || _is_codex=true
_is_claude=false
if ! $_is_codex; then
  _permission_mode="$(_field permission_mode)"
  if [ -n "$_permission_mode" ]; then
    _event="$(_field hook_event_name)"
    _transcript="$(_field transcript_path)"
    [ "$_event" != "PreToolUse" ] || [ -z "$_transcript" ] || _is_claude=true
  fi
fi

_emit_no_update() {
  if $_is_codex; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}'
  elif $_is_claude; then
    printf '%s\n' '{}'
  else
    printf '%s\n' '{"permission": "allow"}'
  fi
}

if $_is_claude && [ "$_permission_mode" = "auto" ]; then
  _emit_no_update
  exit 0
fi

# plutil encodes the new command (one or two calls, no temp file: #921).
_emit_updated_input() {
  local command="$1" updated slash="/"
  if $_is_claude; then
    # Claude replaces the whole tool input: keep its other fields.
    updated="$(printf '%s' "$input" \
      | /usr/bin/plutil -replace tool_input.command -string "$command" -o - -- - \
      | /usr/bin/plutil -extract tool_input json -o - -- -)"
  else
    updated="$(printf '%s' '{"command":""}' \
      | /usr/bin/plutil -replace command -string "$command" -o - -- -)"
  fi
  # Foundation escapes "/" as "\/"; normalize it for stable hook output and
  # readable policy-guard classification without changing JSON semantics.
  # Match ASCII escapes byte by byte, even on a long UTF-8 PATH.
  local LC_ALL=C
  if [ "${#updated}" -gt 2048 ]; then
    updated="$(printf '%s' "$updated" | /usr/bin/perl -pe 's{\\/}{/}g')"
  else
    updated="${updated//\\\//$slash}"
  fi
  if $_is_claude; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":%s}}\n' "$updated"
  elif $_is_codex; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":%s}}\n' "$updated"
  else
    printf '{"permission":"allow","updated_input":%s}\n' "$updated"
  fi
}

tool="$(_field tool_name)"
case "$tool" in
  Shell|Bash|Task) ;;
  *)
    _emit_no_update
    exit 0
    ;;
esac

cmd="${_dotfiles_hook_command-$(printf '%s' "$input" \
  | /usr/bin/plutil -extract tool_input.command raw -o - -- - 2>/dev/null || true)}"
# Look for the first non-space. Removing every space recopies the suffix
# for each match on long commands in Bash.
if [[ ! "$cmd" =~ [^[:space:]] ]]; then
  _emit_no_update
  exit 0
fi

_dotfiles_dir="${DOTFILES_DIR:-$(_resolve_dotfiles_dir || true)}"
if [ -z "$_dotfiles_dir" ]; then
  _emit_no_update
  exit 0
fi

# Some explicit tool paths still need managed shims after PATH is set.
# Keep explicit Apple Python paths so the hook preserves the interpreter choice.
_original_cmd="$cmd"
_shim="${_dotfiles_dir}/bin"
if [ "${#cmd}" -gt 2048 ]; then
  # Bash 3.2 tries a pattern against every suffix even on a miss.
  cmd="$(printf '%s' "$cmd" | SHIM_DIR="$_shim" /usr/bin/perl -pe '
    s{/usr/bin/(curl|jq|perl|grep|sed|awk|find|otool)}{$ENV{SHIM_DIR}/$1}g')"
else
while IFS='|' read -r old new; do
  cmd="${cmd//$old/$new}"
done <<EOF
/usr/bin/curl|$_shim/curl
/usr/bin/jq|$_shim/jq
/usr/bin/perl|$_shim/perl
/usr/bin/grep|$_shim/grep
/usr/bin/sed|$_shim/sed
/usr/bin/awk|$_shim/awk
/usr/bin/find|$_shim/find
/usr/bin/otool|$_shim/otool
EOF
fi

if $_is_claude && [ "$tool" = "Bash" ]; then
  case "$_permission_mode" in
    acceptEdits|dontAsk|bypassPermissions)
      if [ "$cmd" = "$_original_cmd" ]; then
        _emit_no_update
      else
        _emit_updated_input "$cmd"
      fi
      exit 0
      ;;
  esac
fi

if [[ "$cmd" == *dotfiles/bin* ]] \
    && { [[ "$cmd" == *"export PATH="* ]] || [[ "${cmd#"${cmd%%[![:space:]]*}"}" == PATH=* ]]; }; then
  if [ "$cmd" != "$_original_cmd" ]; then
    _emit_updated_input "$cmd"
  else
    _emit_no_update
  fi
  exit 0
fi

_home="${HOME:-}"
_path_prefix="$(dotfiles_agent_path_prefix "$_dotfiles_dir" "$_home")"

[ -n "$_path_prefix" ] \
  || _path_prefix="${_dotfiles_dir}/bin:${_home}/.local/bin"

_new_path="$_path_prefix"
[ -z "${PATH:-}" ] || _new_path="${_new_path}:${PATH}"
printf -v _quoted_path '%q' "$_new_path"
_emit_updated_input "PATH=${_quoted_path}; ${cmd}"
