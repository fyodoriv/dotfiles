#!/usr/bin/env bats
# bin/headless-chrome-unlocked — counts headless Chrome runs that sit outside the heavy-run lock.

SCRIPT="$BATS_TEST_DIRNAME/../bin/headless-chrome-unlocked"

setup() {
  mkdir -p "$BATS_TEST_TMPDIR/stub"
  export PATH="$BATS_TEST_TMPDIR/stub:$PATH"
  # ps stub: prints the table in $PS_TABLE (pid ppid command).
  printf '#!/bin/bash\ncat "$PS_TABLE"\n' > "$BATS_TEST_TMPDIR/stub/ps"
  chmod +x "$BATS_TEST_TMPDIR/stub/ps"
  export PS_TABLE="$BATS_TEST_TMPDIR/ps.txt"
}

shell='/x/chrome-headless-shell --headless --remote-debugging-pipe'

@test "headless-chrome-unlocked: counts a run with no heavy-run parent" {
  cat > "$PS_TABLE" <<T
100 1 node /usr/bin/playwright test
101 100 $shell
102 100 $shell
T
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "2" ]
}

@test "headless-chrome-unlocked: ignores runs under a heavy-run ancestor" {
  cat > "$PS_TABLE" <<T
50 1 perl -e lock /h/heavy-run/lock /h/heavy-run/owner 15 npm run ui
100 50 node /usr/bin/playwright test
101 100 $shell
102 100 $shell
T
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "headless-chrome-unlocked: ignores Chrome child processes (--type=)" {
  cat > "$PS_TABLE" <<T
100 1 node pw
101 100 $shell
102 101 /x/chrome-headless-shell --type=renderer --headless
T
  run "$SCRIPT"
  [ "$output" = "1" ]
}

@test "headless-chrome-unlocked: counts only Chrome binaries, not wrappers or search tools" {
  cat > "$PS_TABLE" <<T
43399 1 /bin/bash /d/bin/dotfiles-quit-relay /Applications/Google Chrome.app/Contents/MacOS/Google Chrome --headless=new --remote-debugging-port=9223
43414 43399 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome --headless=new --remote-debugging-port=9223
500 1 rg --headless src
501 1 grep -r --headless-shell docs
T
  run "$SCRIPT"
  [ "$output" = "1" ]
}

@test "headless-chrome-unlocked: a parent that only mentions heavy-run is not the lock" {
  cat > "$PS_TABLE" <<T
50 1 zsh -c grep heavy-run notes; npx playwright test
100 50 node /usr/bin/playwright test
101 100 $shell
102 100 $shell
103 100 $shell
T
  run "$SCRIPT"
  [ "$output" = "3" ]
}

@test "headless-chrome-unlocked: the bin/heavy-run script itself counts as the lock" {
  cat > "$PS_TABLE" <<T
50 1 /bin/bash /d/bin/heavy-run npm run ui
100 50 node /usr/bin/playwright test
101 100 $shell
T
  run "$SCRIPT"
  [ "$output" = "0" ]
}

@test "headless-chrome-unlocked: --check fails above HEADLESS_UNLOCKED_MAX" {
  cat > "$PS_TABLE" <<T
100 1 node pw
101 100 $shell
102 100 $shell
103 100 $shell
T
  HEADLESS_UNLOCKED_MAX=2 run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"heavy-run"* ]]
  HEADLESS_UNLOCKED_MAX=3 run "$SCRIPT" --check
  [ "$status" -eq 0 ]
}

# The doctor names who started each unqueued browser (#887).
fake_lsof() {
  # lsof stub: prints the working directory in $FAKE_CWD for any pid.
  printf '#!/bin/bash\necho "p$3"\necho "n$FAKE_CWD"\n' > "$BATS_TEST_TMPDIR/stub/lsof"
  chmod +x "$BATS_TEST_TMPDIR/stub/lsof"
  mkdir -p "$BATS_TEST_TMPDIR/proj/app"
  git init -q "$BATS_TEST_TMPDIR/proj/app"
  export FAKE_CWD="$BATS_TEST_TMPDIR/proj/app"
}

@test "headless-chrome-unlocked --check: names the command and project of an unqueued browser" {
  fake_lsof
  cat > "$PS_TABLE" <<T
100 1 node /usr/bin/playwright test
101 100 $shell
102 100 $shell
T
  HEADLESS_UNLOCKED_MAX=1 run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"2 headless Chrome runs are outside the heavy-run lock"* ]]
  [[ "$output" == *"heavy-run --browser <command>"* ]]
  [[ "$output" == *"  - node /usr/bin/playwright test (pid 100, project app)"* ]]
  [ "$(grep -c '^  - ' <<<"$output")" -eq 1 ]
}

@test "headless-chrome-unlocked --check: names the git hook that started the browser" {
  fake_lsof
  cat > "$PS_TABLE" <<T
10 1 git push origin main
11 10 sh /r/.git/hooks/pre-push origin url
12 11 node /usr/bin/playwright test
13 12 $shell
T
  HEADLESS_UNLOCKED_MAX=0 run "$SCRIPT" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"(pid 12, project app, started by git hook pre-push)"* ]]
}

@test "headless-chrome-unlocked --check: lists each starter once, and a queued one not at all" {
  fake_lsof
  cat > "$PS_TABLE" <<T
50 1 perl -e lock /h/heavy-run/lock /h/heavy-run/owner 15 npm run ui
60 50 node queued
61 60 $shell
100 1 node first
101 100 $shell
200 1 node second
201 200 $shell
T
  HEADLESS_UNLOCKED_MAX=0 run "$SCRIPT" --check
  [ "$(grep -c '^  - ' <<<"$output")" -eq 2 ]
  [[ "$output" != *"node queued"* ]]
}

@test "headless-chrome-unlocked: the plain count has no detail lines" {
  fake_lsof
  printf '100 1 node pw\n101 100 %s\n' "$shell" > "$PS_TABLE"
  run "$SCRIPT"
  [ "$output" = "1" ]
}
