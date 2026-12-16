#!/bin/bash
# lint-pipefail-grep.sh — find pipes that end in `grep -q` where pipefail may be on.
#
# Under pipefail, `cmd | grep -q pat` can fail on a match: grep exits at the
# first match, cmd gets SIGPIPE, and the pipe returns 141 (issue #1005).
# ShellCheck 0.12 reports this as SC2337, but only in a file that sets
# pipefail itself, and it cannot parse chezmoi templates (issue #1047).
# This script checks copies that close both gaps:
#   - lib/*.sh: `set -o pipefail` is appended, because callers set it.
#     Appending keeps the line numbers.
#   - .chezmoiscripts/*.tmpl: each {{ … }} tag becomes a stub word.
# Then it runs two checks on the copies:
#   1. A pattern scan for grep -q/-m/-L (and long forms) that ends a pipe.
#      It needs no ShellCheck, so Linux CI (ShellCheck 0.11) runs it too.
#   2. ShellCheck SC2337, when the installed ShellCheck has it.
#
# Usage: scripts/lint-pipefail-grep.sh [file ...]
#   With no files it checks lib/*.sh and .chezmoiscripts/*.tmpl.
#   Run it from the repo root. Silent with exit 0 when clean; exit 1 when
#   a site is found.
set -euo pipefail

if [ "$#" -eq 0 ]; then
  set -- lib/*.sh .chezmoiscripts/*.tmpl
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/lint-pipefail-grep.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

for f in "$@"; do
  mkdir -p "$tmp/$(dirname "$f")"
  case "$f" in
    *.tmpl) sed -E 's/\{\{[^}]*\}\}/__tmpl__/g' "$f" > "$tmp/$f" ;;
    *) { cat "$f"; printf '\nset -o pipefail\n'; } > "$tmp/$f" ;;
  esac
done

cd "$tmp"
found=0

# 1. Pattern scan. A grep is a pipe tail when `|` (not `||`) comes before it
# on the same line, or ends the previous line.
if ! awk '
  function report(why) {
    printf "%s:%d: %s ends a pipe that may run under pipefail (SC2337). Use: grep -q pat < <(cmd), or grep -q pat <<<\"$var\"\n", FILENAME, FNR, why
    bad = 1
  }
  function scan(seg,    n, i, t, w) {
    n = split(seg, w, /[[:space:]]+/)
    for (i = 1; i <= n; i++) {
      t = w[i]
      if (t == "--" || t ~ /[|;&)<>]/) return
      if (t ~ /^--(quiet|silent|max-count|files-without-match)/) { report("grep " t); return }
      if (t ~ /^-[[:alpha:]]*[qmL]/) { report("grep " t); return }
    }
  }
  FNR == 1 { prev = 0 }
  {
    line = $0
    if (line ~ /^[[:space:]]*#/) { prev = 0; next }
    rest = line
    if (prev && rest ~ /^[[:space:]]*(![[:space:]]*)?grep[[:space:]]/) {
      sub(/^[[:space:]]*(![[:space:]]*)?grep[[:space:]]+/, "", rest)
      scan(rest)
    }
    rest = line
    while (match(rest, /(^|[^|])\|[[:space:]]*(![[:space:]]*)?grep[[:space:]]/)) {
      rest = substr(rest, RSTART + RLENGTH)
      scan(rest)
    }
    prev = (line ~ /(^|[^|])\|[[:space:]]*(\\)?[[:space:]]*$/)
  }
  END { exit bad }
' "$@"; then
  found=1
fi

# 2. ShellCheck SC2337, when this ShellCheck knows it (0.12.0 and later).
canary="$(printf 'set -o pipefail\nf() { a | grep -q x; }\n' |
  shellcheck -s bash -i SC2337 -f gcc - 2>/dev/null || true)"
case "$canary" in
  *SC2337*)
    jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
    printf '%s\0' "$@" |
      xargs -0 -n 4 -P "$jobs" shellcheck -s bash -S warning -i SC2337 -f gcc || found=1
    ;;
  *)
    echo "note: $(shellcheck --version 2>/dev/null | sed -n 2p || echo 'no ShellCheck') has no SC2337; pattern scan only" >&2
    ;;
esac

exit "$found"
