#!/usr/bin/env bats

REPO="$BATS_TEST_DIRNAME/.."

@test "tracked production code does not throttle another process" {
  # Test fixtures can lower the priority of their own child processes.
  run git -C "$REPO" grep -nE \
    -e 'taskpolicy([[:space:]]|")([^#]*[[:space:]"])?-[bc]([[:space:]"]|$)' \
    -e 'renice[[:space:]]+(-n[[:space:]]*)?\+?[1-9][0-9]*' \
    -e 'PRIO_DARWIN_BG' \
    -- . ':(exclude)rust/vendor/**' ':(exclude)*.md' ':(exclude)tests/**' \
    ':(exclude)rust/app-priority/src/*.rs'
  if [ "$status" -ne 1 ]; then
    printf '%s\n' "$output"
    return 1
  fi
}

@test "shipped App Priority code can only lift processes" {
  # main.rs ends with a test module that throttles its own children.
  # Scan the complete contents of the other source files.
  run awk '
    FNR == 1 { test_module = 0 }
    FILENAME ~ /\/main\.rs$/ && /^#\[cfg\(test\)\]$/ { test_module = 1 }
    !test_module && /PRIO_DARWIN_BG|setpriority|background\(|renice|nice\(|"nice"|"-b"|"-c"/ {
      print FILENAME ":" FNR ": " $0
      found = 1
    }
    END { if (found) exit 1 }
  ' "$REPO"/rust/app-priority/src/*.rs
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    return 1
  fi
}
