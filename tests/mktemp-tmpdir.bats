#!/usr/bin/env bats
# macOS mktemp ignores TMPDIR with `-t` and with no template, so a sandbox
# that allows only TMPDIR denies the call (#1569).

load test_helper

REPO="$BATS_TEST_DIRNAME/.."

# mktemp in command position with `-t`, or with options and redirects but no
# template. `command -v mktemp` is not in command position.
BAD_MKTEMP='(\$\(|`|^|[;&|({]|then|do)[[:space:]]*(command +|/usr/bin/)?mktemp([[:space:]]+(-[a-su-zA-Z]+|[0-9]?>[^ )]*))*([[:space:]]*($|[])`;&|#<>])|[[:space:]]+-[a-zA-Z]*t[a-zA-Z]*[[:space:]])'

# Print the bad calls in one file as `line:text`. Comments are cut first: a
# full comment line, or a trailing comment that holds no quote.
bad_mktemp_calls() {
  sed -e 's/^[[:space:]]*#.*//' -e "s/[[:space:]]#[[:space:]][^\"']*\$//" "$1" |
    grep -nE "$BAD_MKTEMP"
}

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

@test "the mktemp search catches each bad shape and no good one" {
  local file="$BATS_TEST_TMPDIR/shapes" line
  for line in 'x=$(mktemp)' 'x="$(mktemp -d)"' 'x=$(mktemp 2>/dev/null)' \
    'x=$(mktemp -d 2>/dev/null) || exit' 'x=$(mktemp -t name)' 'x=$(mktemp -dt name)' \
    'x=$(mktemp -td name)' 'x=`mktemp`' 'mktemp -d' 'if a; then mktemp; fi' \
    'x=$(command mktemp)' 'x=$(/usr/bin/mktemp -d)  # scratch'; do
    printf '%s\n' "$line" > "$file"
    bad_mktemp_calls "$file" || { echo "missed: $line"; return 1; }
  done
  for line in 'command -v mktemp >/dev/null' 'x=$(mktemp "${TMPDIR:-/tmp}/a.XXXXXX")' \
    'x=$(mktemp -d "$dir/.a.XXXXXX") || exit' 'required=(dirname mktemp rm)' \
    'true  # a plain `mktemp` ignores TMPDIR' '  # x=$(mktemp)'; do
    printf '%s\n' "$line" > "$file"
    if bad_mktemp_calls "$file"; then echo "false alarm: $line"; return 1; fi
  done
}

@test "no shipped shell script calls mktemp with -t or without a template" {
  local file found=""
  cd "$REPO"
  while IFS= read -r file; do
    found+="$(bad_mktemp_calls "$file" | sed "s|^|$file:|")"$'\n'
  done < <(grep -rlI mktemp agent-hooks bin lib modules scripts git-hooks \
    .chezmoiscripts private_dot_agent-browser launchagents home ./*.sh)
  # The one exception is help text that a Python program prints.
  found="$(printf '%s' "$found" | grep -v '^lib/local-ai-agent\.py:.*Use `HOME=' | sed '/^$/d')"

  echo "$found"
  [ -z "$found" ]
}
