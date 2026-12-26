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

# The supervisor watches this dispatcher, not its possibly short-lived launcher.
# Only a normal worker exit supplies a status on the private pipe.
if [ "${1-}" != --supervised ]; then
  _dotfiles_deadline=45
  exec 3>&1 4>&2
  # shellcheck disable=SC2016 # Perl variables
  if _dotfiles_code="$(exec /usr/bin/perl -e '
    use Fcntl qw(F_SETFL O_NONBLOCK);
    my ($dispatcher, $seconds, $bash, $script) = @ARGV;
    # The backup owns the group. Closing the pipe (including on supervisor
    # death) stops any remaining descendants without signalling a stale PID.
    pipe(my $watch, my $release) or die;
    defined(my $backup = fork) or die;
    if (!$backup) {
      close $release;
      my $unused;
      sysread($watch, $unused, 1);
      kill "KILL", -$$ if getpgrp() == $$;
      exit 1;
    }
    # Establish the group once, before the worker can try to join it.
    setpgrp($backup, $backup) or die;
    close $watch;
    sub stop_group { exit 1 } # Closing the release pipe stops the group.
    pipe(my $reports, my $send) or die;
    # A background helper may still have fd 5. After worker exit drain only
    # buffered reports, without waiting for that helper to close its copy.
    $SIG{CHLD} = sub { fcntl($reports, F_SETFL, O_NONBLOCK) or stop_group() };
    $SIG{ALRM} = sub {
      stop_group() if getppid() != $dispatcher || --$seconds <= 0;
      alarm 1;
    };
    alarm 1;
    defined(my $worker = fork) or die;
    if (!$worker) {
      close $release;
      setpgrp(0, $backup) or exit 2;
      open STDOUT, ">&", $send or exit 2;
      open STDERR, ">&4" or exit 2;
      exec {$bash} $bash, $script, "--supervised";
      exit 2;
    }
    close $send;
    my $data = "";
    while (1) {
      my $n = sysread($reports, $data, 65536, length($data));
      next if !defined($n) && $!{EINTR};
      last if !defined($n) && $!{EAGAIN};
      stop_group() unless defined $n;
      last unless $n;
    }
    while (waitpid($worker, 0) < 0) { stop_group() unless $!{EINTR} }
    my $status = $?;
    $SIG{CHLD} = "DEFAULT";
    close $release;
    waitpid($backup, 0);
    stop_group() if $status & 127;
    # Each EXIT trap must agree with the status Bash actually observed.
    # The updater output starts only after the worker has waited for all.
    my ($header, $output) = split /^output\n/m, $data, 2;
    stop_group() unless defined $output;
    my %done;
    open my $err, ">&4" or die;
    for (split /\n/, $header) {
      if (/^done (\S+) (\d+)$/) {
        stop_group() if exists $done{$1};
        $done{$1} = $2;
      } elsif (/^wait (\S+) (\d+)$/) {
        stop_group() unless exists $done{$1} && delete($done{$1}) == $2;
        print $err "dotfiles hook $1 failed with status $2; not blocking.\n"
          if $1 ne "updater" && $2 != 0 && $2 != 2;
      } else {
        stop_group();
      }
    }
    stop_group() if keys %done;
    close $err or die;
    open my $out, ">&3" or die;
    # Avoid a buffered flush on exit if the reader stalls at the deadline.
    my $offset = 0;
    while ($offset < length $output) {
      my $n = syswrite($out, $output, length($output) - $offset, $offset);
      next if !defined($n) && $!{EINTR};
      stop_group() unless $n;
      $offset += $n;
    }
    close $out or die;
    alarm 0;
    print($status >> 8);
  ' "$$" "$_dotfiles_deadline" "$BASH" "${BASH_SOURCE[0]}" 2>/dev/null)" &&
    [[ "$_dotfiles_code" =~ ^[0-9]+$ ]]; then
    exit "$_dotfiles_code"
  fi
  printf 'BLOCKED: Bash checks stopped before completion (limit %s seconds).\n' "$_dotfiles_deadline" >&2
  exit 2
fi
shift
exec 3>&- 4>&- 5>&1
# shellcheck disable=SC2034 # used by the sourced Git guard
_dotfiles_supervised=1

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
  (
    # The dispatcher owns EXIT here and in the updater. Sourced code must
    # preserve the original status and the single completion on fd 5.
    trap 'printf "done %s %d\n" "$_dotfiles_guard" "$?" >&5' EXIT
    # shellcheck disable=SC1090 # each guard is checked as its own file
    source "$_dotfiles_hook_dir/$_dotfiles_guard"
  ) </dev/null >&2 &
  _dotfiles_guard_pids+=("$!")
done
_dotfiles_output="$(
  trap 'printf "done updater %d\n" "$?" >&5' EXIT
  # shellcheck source=prepend-endpoint-path.sh
  source "$_dotfiles_hook_dir/prepend-endpoint-path.sh" </dev/null
)"
_dotfiles_output_status=$?
printf 'wait updater %d\n' "$_dotfiles_output_status"

# Only the supervisor can tell an explicit exit from a signal. It checks
# each wait against its EXIT record before publishing any PATH output.
_dotfiles_blocked=0
for _dotfiles_i in "${!_dotfiles_guards[@]}"; do
  wait "${_dotfiles_guard_pids[$_dotfiles_i]}" 2>/dev/null
  _dotfiles_status=$?
  printf 'wait %s %d\n' "${_dotfiles_guards[$_dotfiles_i]}" "$_dotfiles_status"
  if [ "$_dotfiles_status" -eq 2 ]; then _dotfiles_blocked=1; fi
done
printf 'output\n'
[ "$_dotfiles_blocked" -eq 0 ] || exit 2
[ -z "$_dotfiles_output" ] || printf '%s\n' "$_dotfiles_output"
exit "$_dotfiles_output_status"
