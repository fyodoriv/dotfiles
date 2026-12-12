#!/usr/bin/env bats
# .github/scripts/hook-fixture-verdict.sh: the pass or fail verdict of the
# native hook fixture, pinned on sample perf-gate reports (issue #1030).
# The fixture itself needs hosted macOS; the verdict needs only jq, so this
# file runs in the Linux PR job of hook-status-fixture.yml.

REPO_ROOT="$BATS_TEST_DIRNAME/.."
JUDGE="$REPO_ROOT/.github/scripts/hook-fixture-verdict.sh"
FIXTURE="$REPO_ROOT/.github/scripts/hook-status-fixture.sh"

setup() {
  TEST_DIR="$(mktemp -d)"
  REPORT="$TEST_DIR/report.json"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# row <name> <ratio> <verdict>: one command item, in the shape scripts/perf-gate.pl prints.
row() {
  printf '{"name":"%s","base_min":40.000,"head_min":20.000,"ratio":%s,"paired_delta_ms":1.000,"ceiling_ms":100,"runs":5,"verdict":"%s","over_ceiling_at_base":false}' "$1" "$2" "$3"
}

# report <problems-json> <row>...: write a full gate report to $REPORT.
report() {
  local problems="$1" rows
  shift
  rows="$(IFS=,; printf '%s' "$*")"
  printf '{"skipped":false,"ok":false,"base":"abc","base_ref":"origin/feat/chezmoi","base_ref_date":"2026-12-12","limit_ratio":1.10,"limit_ms":5,"estimator":"min-and-paired-median","over_ceiling_at_base":0,"problems":%s,"commands":[%s]}\n' \
    "$problems" "$rows" > "$REPORT"
}

judge() {
  run bash "$JUDGE" "$REPORT"
}

@test "hook fixture verdict: repo-query slower, native ratio 0.30 passes" {
  report '["hook-block-dangerous-git-repo-query got slower: 40.0 ms -> 50.3 ms"]' \
    "$(row hook-block-dangerous-git 0.300 ok)" \
    "$(row hook-block-dangerous-git-repo-query 1.257 slower)"
  judge
  [ "$status" -eq 0 ]
  [[ "$output" == *"hook fixture verdict: pass"* ]]
}

@test "hook fixture verdict: native ratio 0.70 fails" {
  report '[]' "$(row hook-block-dangerous-git 0.700 ok)"
  judge
  [ "$status" -eq 1 ]
  [[ "$output" == *"no measured ratio of at most 0.50"* ]]
}

@test "hook fixture verdict: a row over its ceiling fails" {
  report '["other-row is over its ceiling: 150.0 ms > 100 ms"]' \
    "$(row hook-block-dangerous-git 0.300 ok)" \
    "$(row other-row 1.000 over-ceiling)"
  judge
  [ "$status" -eq 1 ]
  [[ "$output" == *"a row is over its ceiling"* ]]
}

@test "hook fixture verdict: an extra non-row problem fails" {
  report '["repo-query got slower","gone-row is in the base budget file but not in this one"]' \
    "$(row hook-block-dangerous-git 0.300 ok)" \
    "$(row hook-block-dangerous-git-repo-query 1.257 slower)"
  judge
  [ "$status" -eq 1 ]
  [[ "$output" == *"a problem that is not a slower row"* ]]
}

@test "hook fixture verdict: a skipped gate run fails" {
  printf '{"skipped":true}\n' > "$REPORT"
  judge
  [ "$status" -eq 1 ]
  [[ "$output" == *"the perf gate skipped its run"* ]]
}

@test "hook fixture verdict: a null ratio (row with no base) fails" {
  report '[]' "$(row hook-block-dangerous-git null new)"
  judge
  [ "$status" -eq 1 ]
  [[ "$output" == *"no measured ratio of at most 0.50"* ]]
}

@test "hook fixture verdict: a report without the fixture row fails" {
  printf '{"skipped":false,"ok":false,"problems":["stale allow line: remove this line"]}\n' > "$REPORT"
  judge
  [ "$status" -eq 1 ]
  [[ "$output" == *"no measured ratio of at most 0.50"* ]]
}

@test "hook fixture verdict: the limit 0.50 itself passes" {
  report '[]' "$(row hook-block-dangerous-git 0.500 ok)"
  judge
  [ "$status" -eq 0 ]
}

@test "hook fixture verdict: a missing or broken report is a usage error" {
  run bash "$JUDGE" "$TEST_DIR/absent.json"
  [ "$status" -eq 2 ]
  printf 'not json\n' > "$REPORT"
  judge
  [ "$status" -ne 0 ]
  run bash "$JUDGE"
  [ "$status" -eq 2 ]
}

@test "hook fixture verdict: the fixture calls the judge and keeps no inline jq verdict" {
  grep -Fq 'bash .github/scripts/hook-fixture-verdict.sh "$report"' "$FIXTURE"
  ! grep -q 'jq -e' "$FIXTURE" || false
}

@test "hook fixture verdict: the fixture workflow runs this file on every runner" {
  workflow="$REPO_ROOT/.github/workflows/hook-status-fixture.yml"
  grep -Fq 'bats --print-output-on-failure --tap tests/hook-fixture-verdict.bats' "$workflow"
  grep -Fq -- '- tests/hook-fixture-verdict.bats' "$workflow"
}
