#!/bin/bash
# Judge one perf-gate JSON report for the native hook fixture.
#
# Usage: hook-fixture-verdict.sh <report.json>
# Exit 0: the report passes. Exit 1: it fails; each reason is on stderr.
# Exit 2: wrong usage or an unreadable report.
#
# .github/scripts/hook-status-fixture.sh calls this on hosted macOS. It needs
# only jq, so tests/hook-fixture-verdict.bats pins every verdict on Linux.
set -euo pipefail

row=hook-block-dangerous-git
report="${1:-}"
[ "$#" -eq 1 ] && [ -r "$report" ] || { echo "usage: hook-fixture-verdict.sh <report.json>" >&2; exit 2; }
jq -e 'type == "object"' "$report" >/dev/null || { echo "hook fixture verdict: the report is not a JSON object" >&2; exit 2; }

jq -r '(.commands // [])[] | "\(.name)\t\(.verdict)\tratio \(.ratio)\tpaired \(.paired_delta_ms) ms"' "$report"
jq --arg row "$row" '(.commands // [])[] | select(.name == $row)' "$report"

failed=0
# check <reason> <jq filter>: the filter must give true, or the report fails.
check() {
  jq -e --arg row "$row" "$2" "$report" >/dev/null && return 0
  echo "hook fixture verdict: $1" >&2
  failed=1
}

check "the perf gate skipped its run" '.skipped == false'
# The ratio must be a number. A row with no base has `ratio: null`, and in jq
# `null <= 0.50` is true, so a plain comparison passes with no measurement.
check "$row has no measured ratio of at most 0.50" \
  '[(.commands // [])[] | select(.name == $row)] | length == 1 and (.[0].ratio | type == "number" and . <= 0.50)'
check "a row is over its ceiling" 'all((.commands // [])[]; .verdict != "over-ceiling")'
# Every problem must be a `slower` row; any other kind fails.
check "the gate reported a problem that is not a slower row" \
  '((.problems // []) | length) == ([(.commands // [])[] | select(.verdict == "slower")] | length)'

[ "$failed" -eq 0 ] || exit 1
echo "hook fixture verdict: pass"
