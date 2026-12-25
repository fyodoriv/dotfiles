#!/bin/bash
# run_with_timeout <seconds> <command> [args...]
#
# Runs a command with a time limit. macOS has no GNU `timeout` by default.
# Prints the command's stdout. Returns the command's exit code, 124 on
# timeout, or 125 if the temporary output file cannot be created (the command
# did not run). A caller that fails safe on 124 must also handle 125.
#
# Why: some reads block forever without an error. Example: `defaults read`
# on a sandboxed app's domain waits on the macOS "access data from other
# apps" privacy prompt, which an agent shell or LaunchAgent cannot answer.
run_with_timeout() {
  local limit="$1"
  shift
  local out pid rc ticks=0 max_ticks grace
  max_ticks=$((limit * 10))
  # Not `mktemp -t`: macOS ignores TMPDIR there, so a sandbox denies it.
  out="$(mktemp "${TMPDIR:-/tmp}/run-with-timeout.XXXXXX")" || return 125
  "$@" >"$out" 2>/dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$ticks" -ge "$max_ticks" ]; then
      # Give the child one second to handle TERM before waiting for it.
      kill -TERM "$pid" 2>/dev/null || true
      for ((grace = 0; grace < 10; grace++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
      done
      kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      rm -f "$out"
      return 124
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  rc=0
  wait "$pid" || rc=$?
  cat "$out"
  rm -f "$out"
  return "$rc"
}
