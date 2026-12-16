#!/usr/bin/env bats
# scripts/lint-pipefail-grep.sh finds `cmd | grep -q` in sourced libs and
# chezmoi templates, where ShellCheck alone misses SC2337 (issue #1047).

SCRIPT="$BATS_TEST_DIRNAME/../scripts/lint-pipefail-grep.sh"
REPO="$BATS_TEST_DIRNAME/.."

setup() {
  FIX="$BATS_TEST_TMPDIR/fix"
  mkdir -p "$FIX/lib" "$FIX/.chezmoiscripts"
  cd "$FIX" || return 1
}

# A ShellCheck without SC2337 (like Ubuntu's 0.11): it reports nothing.
_old_shellcheck() {
  mkdir -p "$BATS_TEST_TMPDIR/old-sc"
  printf '#!/bin/sh\n[ "$1" = --version ] && printf "ShellCheck\\nversion: 0.11.0\\n"\nexit 0\n' \
    > "$BATS_TEST_TMPDIR/old-sc/shellcheck"
  chmod +x "$BATS_TEST_TMPDIR/old-sc/shellcheck"
  PATH="$BATS_TEST_TMPDIR/old-sc:$PATH"
}

_write_bad_fixtures() {
  # No pipefail in the lib itself: its callers set it.
  printf '%s\n' '#!/bin/bash' 'f() {' '  printf "%s\n" "$1" | grep -qxF -- "$2"' '}' \
    'g() {' '  codesign -dvv "$1" 2>&1 |' '    grep -q Team' '}' > lib/bad.sh
  printf '%s\n' '#!/bin/sh' 'h() { head -1 "$1" | grep -m1 -E "^Merge"; }' > lib/posix.sh
  printf '%s\n' '#!/bin/bash' 'set -euo pipefail' '{{ if eq .chezmoi.os "darwin" -}}' \
    'pipx list --short 2>/dev/null | grep -Eq "^{{ .app }}[[:space:]]"' '{{ end -}}' \
    > .chezmoiscripts/run_after_x.sh.tmpl
}

@test "the repo's libs and templates have no grep -q pipe tails" {
  cd "$REPO" || return 1
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"ends a pipe"* ]]
  [[ "$output" != *"SC2337]"* ]]
}

@test "the pattern scan reports lib and template sites without SC2337 support" {
  _old_shellcheck
  _write_bad_fixtures
  run bash "$SCRIPT" lib/bad.sh lib/posix.sh .chezmoiscripts/run_after_x.sh.tmpl
  [ "$status" -eq 1 ]
  [[ "$output" == *"has no SC2337; pattern scan only"* ]]
  [[ "$output" == *"lib/bad.sh:3: grep -qxF ends a pipe"* ]]
  [[ "$output" == *"lib/bad.sh:7: grep -q ends a pipe"* ]]
  [[ "$output" == *"lib/posix.sh:2: grep -m1 ends a pipe"* ]]
  [[ "$output" == *".chezmoiscripts/run_after_x.sh.tmpl:4: grep -Eq ends a pipe"* ]]
  [ "$(grep -c 'ends a pipe' <<<"$output")" -eq 4 ]
}

@test "safe grep forms pass the pattern scan" {
  _old_shellcheck
  printf '%s\n' '#!/bin/bash' \
    'grep -q x < <(cmd)' \
    'grep -qxF -- "$a" <<<"$list"' \
    'n=$(cmd | grep -c x)' \
    'cmd | grep -v x | sort' \
    'false || grep -q x file' \
    'cmd | grep x; other -q' \
    '# cmd | grep -q x is fine in a comment' > lib/ok.sh
  run bash "$SCRIPT" lib/ok.sh
  [ "$status" -eq 0 ]
  [[ "$output" != *"ends a pipe"* ]]
}

@test "ShellCheck SC2337 runs on the lib and template copies when it has the check" {
  command -v shellcheck >/dev/null || skip "shellcheck not installed"
  grep -q SC2337 < <(printf 'set -o pipefail\nf() { a | grep -q x; }\n' |
    shellcheck -s bash -i SC2337 -f gcc - 2>/dev/null) ||
    skip "this ShellCheck has no SC2337 (needs 0.12.0)"
  _write_bad_fixtures
  run bash "$SCRIPT" lib/bad.sh .chezmoiscripts/run_after_x.sh.tmpl
  [ "$status" -eq 1 ]
  [[ "$output" == *"lib/bad.sh:3:"*"[SC2337]"* ]]
  [[ "$output" == *".chezmoiscripts/run_after_x.sh.tmpl:4:"*"[SC2337]"* ]]
}
