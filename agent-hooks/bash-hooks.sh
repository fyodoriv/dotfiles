#!/bin/bash
# The one dotfiles PreToolUse:Bash hook (#921). An agent starts every
# registered hook as its own program on every Bash call. Under load, program
# start-up, not the checks, took 4 to 24 s per hook, and five hooks ran.
# This hook starts once: it reads the input once with bash builtins, reads the
# command once, and runs each guard in a forked subshell (no new
# program, no second PATH bootstrap). Each guard keeps its own fast exit.
# The endpoint PATH update runs at the same time; its JSON is this hook's
# output, unless a guard blocks (exit 2) with its message on stderr.
# Each guard still works as a standalone hook with the same verdicts.

set -euo pipefail
unset BASH_ENV ENV

# Keep the dispatcher alive as the runner's child. The supervisor owns the
# group until cleanup and watches this shell, not its possibly short-lived
# launcher. Only a normal worker exit supplies a status on the private pipe.
if [ "${1-}" != --supervised ]; then
  _dotfiles_deadline=45
  exec 3>&1 4>&2
  # shellcheck disable=SC2016 # Perl variables
  if _dotfiles_code="$(exec /usr/bin/perl -e '
    my ($dispatcher, $seconds, $bash, $script) = @ARGV;
    setpgrp(0, 0) or die;
    die unless getpgrp() == $$;
    sub stop_group { kill "KILL", -$$; exit 1 }
    $SIG{ALRM} = sub {
      stop_group() if getppid() != $dispatcher || --$seconds <= 0;
      alarm 1;
    };
    alarm 1;
    defined(my $worker = fork) or die;
    if (!$worker) {
      open STDOUT, ">&3" or exit 2;
      open STDERR, ">&4" or exit 2;
      exec {$bash} $bash, $script, "--supervised";
      exit 2;
    }
    while (waitpid($worker, 0) < 0) { stop_group() unless $!{EINTR} }
    my $status = $?;
    alarm 0;
    stop_group() if $status & 127;
    print($status >> 8);
  ' "$$" "$_dotfiles_deadline" "$BASH" "${BASH_SOURCE[0]}" 2>/dev/null)" &&
    [[ "$_dotfiles_code" =~ ^[0-9]+$ ]]; then
    exit "$_dotfiles_code"
  fi
  printf 'BLOCKED: Bash checks stopped before completion (limit %s seconds).\n' "$_dotfiles_deadline" >&2
  exit 2
fi
shift
exec 3>&- 4>&-

case "${BASH_SOURCE[0]}" in
  */*) _dotfiles_hook_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _dotfiles_hook_dir=. ;;
esac
_dotfiles_hook_dir="$(cd "$_dotfiles_hook_dir" && pwd -P)"
# The guards use PATH and need no individual tool exports.
# shellcheck disable=SC2034 # read by bootstrap-endpoint-path.sh
_dotfiles_guard_path_only=1
# shellcheck source=bootstrap-endpoint-path.sh
source "$_dotfiles_hook_dir/bootstrap-endpoint-path.sh"
unset _dotfiles_guard_path_only

_dotfiles_hook_input=
IFS= read -r -d '' _dotfiles_hook_input || true
_dotfiles_hook_command="$(printf '%s' "$_dotfiles_hook_input" \
  | /usr/bin/plutil -extract tool_input.command raw -o - -- - 2>/dev/null || true)"
# Let guards read cwd from the shared input in parallel, after fast exits.
unset _dotfiles_hook_cwd
# The shell guard decides here. The native git status shortcut would start a
# second program, and its fallback reads stdin, which this hook already read.
# shellcheck disable=SC2034 # read by native-dispatch.sh in the Git guard
DOTFILES_NATIVE_GUARD_BYPASS=1

_dotfiles_guards=(block-guard-limits-edit.sh block-local-tests.sh require-heavy-run.sh block-dangerous-git.sh)
_dotfiles_guard_pids=()
set +e
# Each guard runs in a forked subshell, side by side, like separate hooks did.
# A guard writes only to stderr; its own stdout goes there too.
for _dotfiles_guard in "${_dotfiles_guards[@]}"; do
  # shellcheck disable=SC1090 # each guard is checked as its own file
  (source "$_dotfiles_hook_dir/$_dotfiles_guard") </dev/null >&2 &
  _dotfiles_guard_pids+=("$!")
done
# shellcheck source=prepend-endpoint-path.sh
_dotfiles_output="$(source "$_dotfiles_hook_dir/prepend-endpoint-path.sh" </dev/null)"
_dotfiles_output_status=$?

# Exit 2 blocks the call. Any other failure keeps the old meaning of a
# non-blocking hook error: report it and go on.
_dotfiles_blocked=0
for _dotfiles_i in "${!_dotfiles_guards[@]}"; do
  wait "${_dotfiles_guard_pids[$_dotfiles_i]}"
  _dotfiles_status=$?
  case "$_dotfiles_status" in
    0) ;;
    2) _dotfiles_blocked=1 ;;
    *) printf 'dotfiles hook %s failed with status %s; not blocking.\n' \
         "${_dotfiles_guards[$_dotfiles_i]}" "$_dotfiles_status" >&2 ;;
  esac
done
[ "$_dotfiles_blocked" -eq 0 ] || exit 2
[ -z "$_dotfiles_output" ] || printf '%s\n' "$_dotfiles_output"
exit "$_dotfiles_output_status"
