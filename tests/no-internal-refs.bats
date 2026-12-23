#!/usr/bin/env bats

REPO_ROOT="$BATS_TEST_DIRNAME/.."
# shellcheck source=../lib/oss-readiness.sh
source "$REPO_ROOT/lib/oss-readiness.sh"

@test "no configured private references in tracked text files" {
  cd "$REPO_ROOT"
  local load_status=0
  oss_readiness_load_private_env dotfiles || load_status=$?
  if [ "$load_status" -ne 0 ]; then
    if [ "$load_status" -eq 1 ] && [ "${GITHUB_ACTIONS:-}" = true ] &&
       [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ]; then
      skip "no private pattern file on this hosted runner"
    fi
    echo "The private pattern file is missing, empty, or unreadable." >&2
    return 1
  fi

  local rel scan_status hits=() tracked="$BATS_TEST_TMPDIR/tracked-files"
  if ! git ls-files -z > "$tracked" 2>/dev/null; then
    echo "Cannot list tracked files for the private-reference scan." >&2
    return 1
  fi
  while IFS= read -r -d '' rel; do
    [ -z "$rel" ] && continue
    scan_status=0
    oss_readiness_scan_internal_refs "$rel" >/dev/null || scan_status=$?
    case "$scan_status" in
      0) hits+=("$rel") ;;
      1) ;;
      *) printf 'Private-reference scan failed for %s.\n' "$rel" >&2; return 1 ;;
    esac
  done < "$tracked"

  if [ ${#hits[@]} -gt 0 ]; then
    echo "Files mentioning configured private identifiers:"
    printf '  %s\n' "${hits[@]}"
    echo "Move those references to the private overlay or generalize the base repo."
    return 1
  fi
}

@test "the tracked text scan refuses a failed file listing" {
  local mock="$BATS_TEST_TMPDIR/bin" config="$BATS_TEST_TMPDIR/config"
  mkdir -p "$mock" "$config/oss-readiness"
  printf 'OSS_READINESS_INTERNAL_PATTERN=fixture-unmatched-marker\n' > "$config/oss-readiness/oss-readiness.env"
  export FIXTURE_GIT
  FIXTURE_GIT="$(command -v git)"
  cat > "$mock/git" <<'SH'
#!/bin/bash
if [ "$1" = ls-files ]; then echo "synthetic listing error" >&2; exit 2; fi
exec "$FIXTURE_GIT" "$@"
SH
  chmod +x "$mock/git"
  run env PATH="$mock:$PATH" XDG_CONFIG_HOME="$config" bats \
    --filter '^no configured private references in tracked text files$' "$BATS_TEST_FILENAME"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Cannot list tracked files"* ]]
}
