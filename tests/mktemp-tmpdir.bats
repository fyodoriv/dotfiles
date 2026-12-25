#!/usr/bin/env bats
# macOS mktemp ignores TMPDIR with `-t` and with no template, so a sandbox
# that allows only TMPDIR denies the call (#1569).

load test_helper

REPO="$BATS_TEST_DIRNAME/.."

@test "gh pr comment --body keeps its temp files under TMPDIR" {
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/allowed" "$BATS_TEST_TMPDIR/config/oss-readiness"
  # A fixture pattern file: a hosted runner has none, and the leak gate then
  # fails closed on every agent write.
  printf '%s\n' "OSS_READINESS_INTERNAL_PATTERN='zzfixture-private-marker'" \
    "OSS_READINESS_PRIVATE_EMAIL_PATTERN='@fixture[.]test$'" \
    "OSS_READINESS_PATTERN_VERSION=$(cat "$REPO/config/oss-readiness-min-version")" \
    > "$BATS_TEST_TMPDIR/config/oss-readiness/oss-readiness.env"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'STUB'
#!/bin/bash
while [ "$#" -gt 0 ]; do
  case "$1" in
    --body) printf '%s' "$2" > "$GH_BODY" ;;
    --body-file) cat "$2" > "$GH_BODY" ;;
  esac
  shift
done
STUB
  # The sandbox stand-in: only a template under TMPDIR works. The template is
  # the last argument (`mktemp -d <template>`).
  cat > "$BATS_TEST_TMPDIR/bin/mktemp" <<'STUB'
#!/bin/bash
printf '%s\n' "${!#:-}" >> "$MKTEMP_LOG"
case "${!#:-}" in "$TMPDIR"/*) exec /usr/bin/mktemp "$@" ;; esac
exit 1
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/gh" "$BATS_TEST_TMPDIR/bin/mktemp"

  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" TMPDIR="$BATS_TEST_TMPDIR/allowed" \
    XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/config" DOTFILES_REAL_GH="$BATS_TEST_TMPDIR/bin/gh" \
    AGENT_PUBLIC_WRITE_GUARD=1 AGENT_FOOTER_NAME=Alex \
    GH_BODY="$BATS_TEST_TMPDIR/body" MKTEMP_LOG="$BATS_TEST_TMPDIR/calls" \
    "$REPO/bin/gh" pr comment 1 --repo your-org/example-cli --body "A short note."

  [ "$status" -eq 0 ]
  grep -q "A short note." "$BATS_TEST_TMPDIR/body"
  grep -q "Written by an agent, not Alex." "$BATS_TEST_TMPDIR/body"
  grep -q "gh-wrapper-body" "$BATS_TEST_TMPDIR/calls"
  run grep -vc "^$BATS_TEST_TMPDIR/allowed/" "$BATS_TEST_TMPDIR/calls"
  [ "$output" = "0" ]
}

@test "no shipped shell script calls mktemp with -t or without a template" {
  # Comment lines and Python's help text may name the bad forms.
  run bash -c 'cd "$1" && grep -rnE "mktemp( +-[a-su-zA-Z]+)*( +-t\b| *\)| *$| *[|;&>])" \
      bin lib modules scripts git-hooks .chezmoiscripts ./*.sh |
    grep -vE "^[^:]+:[0-9]+:[[:space:]]*#|^lib/local-ai-agent\.py:"' _ "$REPO"

  [ "$output" = "" ]
}
