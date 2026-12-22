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

  local rel scan_status hits=()
  while IFS= read -r -d '' rel; do
    [ -z "$rel" ] && continue
    scan_status=0
    oss_readiness_scan_internal_refs "$rel" >/dev/null || scan_status=$?
    case "$scan_status" in
      0) hits+=("$rel") ;;
      1) ;;
      *) printf 'Private-reference scan failed for %s.\n' "$rel" >&2; return 1 ;;
    esac
  done < <(git ls-files -z)

  if [ ${#hits[@]} -gt 0 ]; then
    echo "Files mentioning configured private identifiers:"
    printf '  %s\n' "${hits[@]}"
    echo "Move those references to the private overlay or generalize the base repo."
    return 1
  fi
}
