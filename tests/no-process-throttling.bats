#!/usr/bin/env bats
# Guard: dotfiles never slows down another app or tool.
#
# Until 2026-12-03, app-priority pushed agents (claude, codex), ollama and
# test tools into the darwin background band (ps PRI 4) unless a known app
# launched them. Orca was not on the list, so every Orca agent ran with
# throttled disk access, and Codex failed with "workspace routing discovery
# timed out". The owner's rule: never punish any app. app-priority may only
# lift processes out of the background band.
#
# Allowed on purpose:
# - A job lowering its own priority (heavy-run's own nice, a LaunchAgent's own
#   ProcessType or LowPriorityIO keys). That yields; it slows no other app.
# - The Rust test module in rust/app-priority, which throttles its own owned
#   child processes to prove that lift undoes it.

REPO="$BATS_TEST_DIRNAME/.."

@test "no tracked code demotes another process" {
  run git -C "$REPO" grep -nE \
    -e 'taskpolicy.*[[:space:]]-b([[:space:]]|$|")' \
    -e 'taskpolicy.*[[:space:]]-c[[:space:]]' \
    -e 'renice[[:space:]]+\+?[1-9]' \
    -e 'renice[[:space:]]+-n[[:space:]]*\+?[1-9]' \
    -e 'PRIO_DARWIN_BG' \
    -- . ':(exclude)rust/vendor' ':(exclude)*.md' \
    ':(exclude)tests/no-process-throttling.bats' \
    ':(exclude)rust/app-priority/src/main.rs'
  [ "$status" -ne 0 ] || { echo "process demotion found: $output"; return 1; }
}

@test "app-priority shipped code has no demote path" {
  # Everything before the test module ships in the binary. Scan each file on
  # its own: awk's exit would stop the whole run, not just the current file.
  local file found=""
  for file in "$REPO"/rust/app-priority/src/*.rs; do
    found+=$(awk '/^#\[cfg\(test\)\]/{exit}
      /PRIO_DARWIN_BG|setpriority|fn nice|background\(|renice|"nice"|nice\(|"-b"|"-c"/{print FILENAME": "$0}' "$file")
  done
  [ -z "$found" ] || { echo "demote path found: $found"; return 1; }
}
