#!/bin/bash
# The one dotfiles PreToolUse:Bash hook (#921). An agent starts every
# registered hook as its own program on every Bash call. Under load, program
# start-up, not the checks, took 4 to 24 s per hook, and five hooks ran.
# This hook starts once: it reads the input once with bash builtins, reads the
# command once, and runs each guard in a forked subshell (no new
# program, no second PATH bootstrap). Each guard keeps its own fast exit.
# The queue guard can supply the command to the PATH updater. Its JSON is this hook's
# output, unless a guard blocks (exit 2) with its message on stderr.
# Each guard still works as a standalone hook with the same verdicts.

set -euo pipefail
unset BASH_ENV ENV
case "${BASH_SOURCE[0]}" in
  */*) _dotfiles_hook_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _dotfiles_hook_dir=. ;;
esac
# shellcheck source=refuse.sh
source "$_dotfiles_hook_dir/refuse.sh" || exit 2

# The supervisor watches this dispatcher, not its possibly short-lived launcher.
# Only a normal worker exit supplies a status on the private pipe.
if [ "${1-}" != --supervised ]; then
  _dotfiles_deadline=45
  # Only timed writers may use the original stderr. Bash itself can report
  # a child killed by a signal even when that child redirects its own stderr.
  exec 3>&1 4>&2 2>/dev/null || refuse
  # shellcheck disable=SC2016 # Perl variables
  if _dotfiles_code="$(exec /usr/bin/perl -e '
    use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
    my ($dispatcher, $seconds, $bash, $script) = @ARGV;
    my $deadline = clock_gettime(CLOCK_MONOTONIC) + $seconds;
    # The backup owns the group. Closing the pipe (including on supervisor
    # death) stops any remaining descendants without signalling a stale PID.
    pipe(my $watch, my $release) or die;
    pipe(my $reply, my $ack) or die;
    defined(my $backup = fork) or die;
    if (!$backup) {
      close $release;
      close $reply;
      my $byte;
      if (sysread($watch, $byte, 1) && $byte eq "R") {
        # Remain the group leader until killed. EOF still means cleanup
        # if the supervisor dies between the handshake and the group kill.
        $SIG{PIPE} = "IGNORE";
        syswrite($ack, "A");
        sysread($watch, $byte, 1);
      }
      kill "KILL", -$$ if getpgrp() == $$;
      exit 1;
    }
    # Establish the group once, before the worker can try to join it.
    setpgrp($backup, $backup) or die;
    close $watch;
    close $ack;
    # Until waitpid reaps the leader its PID cannot be reused.
    sub stop_group {
      kill "KILL", -$backup if defined $backup;
      require POSIX;
      POSIX::_exit(1);
    }
    pipe(my $reports, my $send) or die;
    # Guard scripts use errexit. An EAGAIN on runner stderr must never
    # replace a refusal with the status of the diagnostic command.
    pipe(my $errors, my $diagnostic) or die;
    my $child_exit = 0;
    $SIG{CHLD} = sub { $child_exit = 1 };
    $SIG{ALRM} = sub {
      stop_group() if getppid() != $dispatcher || clock_gettime(CLOCK_MONOTONIC) >= $deadline;
      alarm 1;
    };
    alarm 1;
    defined(my $worker = fork) or die;
    if (!$worker) {
      close $release;
      setpgrp(0, $backup) or exit 2;
      open STDOUT, ">&", $send or exit 2;
      open STDERR, ">&", $diagnostic or exit 2;
      exec {$bash} $bash, $script, "--supervised";
      exit 2;
    }
    close $send;
    close $diagnostic;
    $SIG{PIPE} = "IGNORE";
    # Drain both pipes together so a long diagnostic cannot fill its pipe.
    # After SIGCHLD take only buffered bytes. A helper may still hold a copy.
    my ($data, $messages, $mask, $flags) = ("", "", "", 0);
    my @streams = ([$reports, \$data], [$errors, \$messages]);
    vec($mask, fileno($_->[0]), 1) = 1 for @streams;
    while ($mask =~ /[^\0]/) {
      my $ready = $mask;
      my $draining = $child_exit;
      my $count = select($ready, undef, undef, $draining ? 0 : 1);
      next if $count < 0 && $!{EINTR};
      stop_group() if $count < 0;
      next if !$count && !$draining;
      if (!$count) {
        # Only a child exit with pipes still open needs a nonblocking
        # wait. The backup may have died while the worker is still live.
        require POSIX;
        $flags = POSIX::WNOHANG();
        last;
      }
      for my $stream (@streams) {
        my ($fh, $buffer) = @$stream;
        next unless vec($ready, fileno($fh), 1);
        my $n = sysread($fh, $$buffer, 65536, length($$buffer));
        next if !defined($n) && $!{EINTR};
        stop_group() unless defined $n;
        vec($mask, fileno($fh), 1) = 0 unless $n;
      }
    }
    my $finished;
    while (($finished = waitpid($worker, $flags)) < 0) { stop_group() unless $!{EINTR} }
    my $status = $?;
    stop_group() unless $finished == $worker;
    $SIG{CHLD} = "DEFAULT";
    stop_group() if $status & 127;
    my $byte;
    syswrite($release, "R") == 1 or stop_group();
    sysread($reply, $byte, 1) == 1 && $byte eq "A" or stop_group();
    kill "KILL", -$backup or stop_group();
    my $leader = $backup;
    undef $backup;
    waitpid($leader, 0) == $leader && ($? & 127) == 9 or stop_group();
    close $release;
    # Each EXIT trap must agree with the status Bash actually observed.
    # The updater output starts only after the worker has waited for all.
    my ($header, $output) = split /^output\n/m, $data, 2;
    stop_group() unless defined $output;
    my %done;
    open my $err, ">&4" or die;
    # Forward only after cleanup. A closed or full pipe can drop the
    # message but cannot change the verdict or leave a helper running.
    if (length $messages) {
      my $write = "";
      vec($write, fileno($err), 1) = 1;
      syswrite($err, $messages) if select(undef, $write, undef, 0) > 0;
    }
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
    stop_group() if clock_gettime(CLOCK_MONOTONIC) >= $deadline;
    alarm 0;
    print($status >> 8);
  ' "$$" "$_dotfiles_deadline" "$BASH" "${BASH_SOURCE[0]}" 2>/dev/null)" &&
    [[ "$_dotfiles_code" =~ ^[0-9]+$ ]]; then
    [ "$_dotfiles_code" != 2 ] || refuse
    exit "$_dotfiles_code"
  fi
  refuse --timed "Bash checks stopped before completion (limit $_dotfiles_deadline seconds). No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>."
fi
shift
exec 3>&- 4>&- 5>&1
# shellcheck disable=SC2034 # used by the sourced Git guard
_dotfiles_supervised=1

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

_dotfiles_guards=(block-guard-limits-edit.sh block-local-tests.sh block-dangerous-git.sh require-heavy-run.sh)
_dotfiles_guard_pids=()
set +e
# Each guard runs in a forked subshell, side by side, like separate hooks did.
# Capture the last guard's proposal separately from diagnostics and fd 5.
for _dotfiles_guard in "${_dotfiles_guards[@]}"; do
  if [ "$_dotfiles_guard" = require-heavy-run.sh ]; then break; fi
  (
    # The dispatcher owns EXIT here and in the updater. Sourced code must
    # preserve the original status and the single completion on fd 5.
    trap 'printf "done %s %d\n" "$_dotfiles_guard" "$?" >&5' EXIT
    # shellcheck disable=SC1090 # each guard is checked as its own file
    source "$_dotfiles_hook_dir/$_dotfiles_guard"
  ) </dev/null >&2 &
  _dotfiles_guard_pids+=("$!")
done
_dotfiles_queue="$(
  trap 'printf "done require-heavy-run.sh %d\n" "$?" >&5' EXIT
  # shellcheck source=require-heavy-run.sh
  source "$_dotfiles_hook_dir/require-heavy-run.sh" </dev/null
)"
_dotfiles_status=$?
printf 'wait require-heavy-run.sh %d\n' "$_dotfiles_status"
_dotfiles_blocked=0
if [ "$_dotfiles_status" -ne 0 ]; then
  [ -z "$_dotfiles_queue" ] || printf '%s\n' "$_dotfiles_queue" >&2
  _dotfiles_queue=
  if [ "$_dotfiles_status" -eq 2 ]; then _dotfiles_blocked=1; fi
fi
_dotfiles_output="$(
  trap 'printf "done updater %d\n" "$?" >&5' EXIT
  if [ -n "$_dotfiles_queue" ]; then
    printf '%s\n' "$_dotfiles_queue"
    exit 0
  fi
  # shellcheck source=prepend-endpoint-path.sh
  source "$_dotfiles_hook_dir/prepend-endpoint-path.sh" </dev/null
)"
_dotfiles_output_status=$?
printf 'wait updater %d\n' "$_dotfiles_output_status"

# Only the supervisor can tell an explicit exit from a signal. It checks
# each wait against its EXIT record before publishing any PATH output.
for _dotfiles_i in "${!_dotfiles_guard_pids[@]}"; do
  wait "${_dotfiles_guard_pids[$_dotfiles_i]}" 2>/dev/null
  _dotfiles_status=$?
  printf 'wait %s %d\n' "${_dotfiles_guards[$_dotfiles_i]}" "$_dotfiles_status"
  if [ "$_dotfiles_status" -eq 2 ]; then _dotfiles_blocked=1; fi
done
printf 'output\n'
[ "$_dotfiles_blocked" -eq 0 ] || refuse
[ -z "$_dotfiles_output" ] || printf '%s\n' "$_dotfiles_output"
exit "$_dotfiles_output_status"
