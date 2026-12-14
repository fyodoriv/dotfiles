#!/bin/bash
# Hosted fixture checks shared by Linux CI and native macOS runs.
set -euo pipefail
python3 -m unittest discover -s tests -p app_priority_synthetic_benchmark_test.py
PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run rustc --edition=2021 -O scripts/app-priority-rust-fixture.rs -o "$RUNNER_TEMP/app-priority-rust-fixture"
APP_PRIORITY_RUST_FIXTURE_BINARY="$RUNNER_TEMP/app-priority-rust-fixture" python3 -m unittest discover -s tests -p app_priority_synthetic_benchmark_test.py
if [[ "$RUNNER_OS" == macOS ]]; then
  baseline="$RUNNER_TEMP/app-priority-reviewed-shell"
  mkdir -p "$baseline"
  git archive e438e7c45825ee9d70ce7609a19f374478d11966 | tar -x -C "$baseline"
  PATH="$GITHUB_WORKSPACE/bin:$PATH" heavy-run --exclusive python3 scripts/app-priority-synthetic-benchmark.py --base "$baseline" --candidate "$baseline" --pairs 1
fi
