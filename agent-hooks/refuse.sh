#!/bin/bash
# dotfiles: sourced-library
# Keep descriptor 2 available for hooks that save and restore stderr.
# A runner can start a standalone guard with the descriptor closed.
if [[ ! -e /dev/fd/2 ]]; then exec 2>/dev/null || exit 2; fi

# The decision is final before any diagnostic. Never use a here-document
# here because Bash 3.2 needs temporary storage for it. No arguments means
# the worker already supplied the message on its private diagnostic pipe.
refuse() {
  trap '' PIPE || true
  if [ "${1-}" = --timed ]; then
    # Keep the decision even if Bash exits during process creation.
    trap 'exit 2' EXIT
    # The dispatcher has already stopped its watchdog. Bound this last
    # write to the runner even if its reader stopped draining the pipe.
    # shellcheck disable=SC2016
    /usr/bin/perl -e '
      use POSIX qw(_exit);
      $SIG{ALRM} = sub { _exit(2) };
      alarm 1;
      my $write = "";
      vec($write, fileno(STDOUT), 1) = 1;
      select(undef, $write, undef, 1) > 0 or _exit(2);
      syswrite STDOUT, "BLOCKED: $ARGV[0]\n";
      _exit(2);
    ' "${2-}" >&4 2>/dev/null || true
  elif [ "$#" -gt 0 ]; then
    printf 'BLOCKED: %s\n' "$1" >&2 2>/dev/null || true
  fi
  exit 2
}
