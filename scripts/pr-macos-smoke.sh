#!/bin/bash
# Run the native parts of affected workflows in CI's one ready-PR macOS job.
set -euo pipefail
git cat-file -e "${BASE_SHA}^{commit}"
changed() {
  local result=0
  git diff --quiet "$BASE_SHA" HEAD -- scripts/pr-macos-smoke.sh "$@" || result=$?
  case "$result" in 0) return 1 ;; 1) return 0 ;; *) exit "$result" ;; esac
}
if changed scripts/app-priority-native-probe .github/workflows/app-priority-native-probe.yml; then
  ./bin/heavy-run cargo build --locked --release --manifest-path scripts/app-priority-native-probe/Cargo.toml
  ./bin/heavy-run scripts/app-priority-native-probe/target/release/app-priority-native-probe
fi
if changed bin/app-priority bin/heavy-run lib/stats.sh lib/colors.sh 'scripts/app-priority-*' tests/app_priority_synthetic_benchmark_test.py rust/app-priority rust/vendor '.github/workflows/app-priority-*.yml'; then
  (cd rust && ../bin/heavy-run cargo build --locked --offline --release --manifest-path app-priority/Cargo.toml)
  baseline="$RUNNER_TEMP/app-priority-reviewed-shell"
  mkdir -p "$baseline"
  git archive e438e7c45825ee9d70ce7609a19f374478d11966 | tar -x -C "$baseline"
  PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run --exclusive python3 scripts/app-priority-synthetic-benchmark.py --base "$baseline" --candidate "$baseline" --pairs 1
fi
if changed rust/hook-status rust/vendor scripts/hook-status-owned-benchmark.py .github/scripts/hook-status-fixture.sh .github/scripts/hook-fixture-verdict.sh '.github/workflows/hook-*.yml'; then
  (cd rust && ../bin/heavy-run cargo test --locked --offline --manifest-path hook-status/Cargo.toml)
  # The installed entry point and its timing row, before merge (issue #1020).
  bash .github/scripts/hook-status-fixture.sh
fi
if changed agent-hooks tests/agent-hooks-block-dangerous-git.bats 'tests/fixtures/guard-*' tests/fixtures/plutil-extract-json.sh .github/workflows/guard-standalone.yml; then
  # Exercise the real Apple JSON parser as well as the full Linux guard suite.
  printf '%s\n' '{"tool_input":{"command":"git status"}}' | ./agent-hooks/block-dangerous-git.sh
  status=0
  printf '%s\n' '{"tool_input":{"command":"git reset --hard"}}' | ./agent-hooks/block-dangerous-git.sh || status=$?
  test "$status" -eq 2
fi
if changed scripts/ci-opencode-managed-trial.sh tests/fixtures/opencode-managed-service-trial.sh tests/fixtures/opencode-error-category.sh tests/test_opencode_error_category.py launchagents/com.dotfiles.opencode-serve.plist.tmpl .github/workflows/opencode-managed-trial.yml; then
  bash scripts/ci-opencode-managed-trial.sh
fi
