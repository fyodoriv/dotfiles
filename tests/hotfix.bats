#!/usr/bin/env bats
# Tests for hotfix — quick hotfix branch workflow

load test_helper

HOTFIX_CMD="$BATS_TEST_DIRNAME/../bin/hotfix"

setup() {
  TEST_DIR="$(mktemp -d)"

  # The tests expect "main". A clean machine has no init.defaultBranch.
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=init.defaultBranch GIT_CONFIG_VALUE_0=main

  # Create a bare remote repo
  REMOTE_REPO="$TEST_DIR/remote.git"
  git init --bare --quiet "$REMOTE_REPO"

  # Create a working repo cloned from the remote
  TEST_REPO="$TEST_DIR/repo"
  git clone --quiet "$REMOTE_REPO" "$TEST_REPO"
  git -C "$TEST_REPO" commit --no-verify --allow-empty -m "chore: initial" --quiet
  git -C "$TEST_REPO" push --quiet 2>/dev/null
}

teardown() {
  rm -rf "$TEST_DIR"
}

# ── Script basics ────────────────────────────────────────────────

@test "hotfix script exists and is executable" {
  [ -f "$HOTFIX_CMD" ]
  [ -x "$HOTFIX_CMD" ]
}

@test "hotfix uses set -euo pipefail" {
  grep -q 'set -euo pipefail' "$HOTFIX_CMD"
}

# ── Argument validation ─────────────────────────────────────────

@test "hotfix with no args exits 1 and shows usage" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Usage: hotfix"* ]]
}

# ── Branch creation ──────────────────────────────────────────────

@test "hotfix creates branch from main" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: resolve crash"
  [ "$status" -eq 0 ]

  branch=$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)
  [[ "$branch" == hotfix/* ]]
}

@test "hotfix asks origin for its master default when origin HEAD is missing" {
  cd "$TEST_REPO"
  git -C "$REMOTE_REPO" symbolic-ref HEAD refs/heads/master
  git branch -m master
  git push --quiet --set-upstream origin master
  git push --quiet origin --delete main
  git symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null || true
  git checkout --quiet -b feature
  git commit --no-verify --quiet --allow-empty -m "chore: diverge feature"

  run "$HOTFIX_CMD" "fix: resolve crash"
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = "hotfix/fix-resolve-crash" ]
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/master)" ]
}

@test "hotfix uses the remote default even when origin/HEAD points to a feature" {
  git -C "$TEST_REPO" checkout --quiet -b feature
  git -C "$TEST_REPO" commit --quiet --allow-empty -m "chore: diverge feature"
  git -C "$TEST_REPO" push --quiet origin feature
  git -C "$TEST_REPO" remote set-head origin feature

  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: resolve crash"
  [ "$status" -eq 0 ]
  [ "$(git rev-parse HEAD)" = "$(git -C "$REMOTE_REPO" rev-parse HEAD)" ]
}

@test "hotfix ignores the only local origin ref in a narrowed clone" {
  cd "$TEST_REPO"
  git checkout --quiet -b release
  git commit --no-verify --quiet --allow-empty -m "chore: diverge release"
  git push --quiet origin release
  git clone --quiet --no-local --single-branch --branch release "$REMOTE_REPO" "$TEST_DIR/narrow"
  cd "$TEST_DIR/narrow"
  git symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null || true
  [ "$(git for-each-ref --format='%(refname:short)' refs/remotes/origin)" = "origin/release" ]
  git fetch --quiet origin release
  local previous_fetch
  previous_fetch=$(git rev-parse FETCH_HEAD)

  run "$HOTFIX_CMD" "fix: resolve crash"
  [ "$status" -eq 0 ]
  [ "$(git rev-parse HEAD)" = "$(git -C "$REMOTE_REPO" rev-parse refs/heads/main)" ]
  [ "$(git rev-parse FETCH_HEAD)" = "$previous_fetch" ]
  [ -z "$(git for-each-ref --format='%(refname)' refs/dotfiles/hotfix)" ]
}

@test "hotfix refuses an origin with no default before changing branches" {
  cd "$TEST_REPO"
  git checkout --quiet -b feature
  git push --quiet origin feature
  git symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null || true
  git -C "$REMOTE_REPO" symbolic-ref HEAD refs/heads/missing

  run "$HOTFIX_CMD" "fix: resolve crash"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot determine the default branch from origin"* ]]
  [ "$(git branch --show-current)" = "feature" ]
}

@test "hotfix branch name is sanitized from message" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: resolve crash on startup"
  [ "$status" -eq 0 ]

  branch=$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)
  # Runs of non-alphanumeric chars (e.g. ": ") collapse into a single
  # dash; lowercased. Exact form is pinned by docs/user-stories/07.
  [[ "$branch" == "hotfix/fix-resolve-crash-on-startup" ]]
}

@test "hotfix branch name matches story 07's documented example" {
  # Story 07 advertises that `hotfix "fix: resolve crash on startup"`
  # produces `hotfix/fix-resolve-crash-on-startup`. Pin the exact form
  # so any future regression in the sed slug logic fails CI.
  cd "$TEST_REPO"
  local doc_example_branch
  doc_example_branch=$(grep -oE 'hotfix/fix-resolve-crash-on-startup' \
    "$BATS_TEST_DIRNAME/../docs/user-stories/07-git-workflow-helpers.md" | head -1)
  [ -n "$doc_example_branch" ] || {
    echo "story 07 must document 'hotfix/fix-resolve-crash-on-startup' as the example branch"
    return 1
  }

  run "$HOTFIX_CMD" "fix: resolve crash on startup"
  [ "$status" -eq 0 ]
  branch=$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)
  [ "$branch" = "$doc_example_branch" ] || {
    echo "drift: story 07 says branch is '$doc_example_branch' but hotfix produced '$branch'"
    echo "fix: align bin/hotfix sanitizer with the documented example"
    return 1
  }
}

@test "hotfix shows confirmation message" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: quick patch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"On branch:"* ]]
  [[ "$output" == *"hotfix/"* ]]
}

@test "hotfix shows pr command hint" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: quick patch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pr"* ]]
}

# ── Stash behavior ───────────────────────────────────────────────

edit_tracked_file() {
  echo base > tracked.txt
  git add tracked.txt
  git commit --quiet -m "chore: track file"
  git push --quiet origin main
  echo local > tracked.txt
}

@test "hotfix stops before the pr hint and keeps both sides of a restore conflict" {
  cd "$TEST_REPO"
  edit_tracked_file
  git clone --quiet "$REMOTE_REPO" "$TEST_DIR/upstream"
  echo remote > "$TEST_DIR/upstream/tracked.txt"
  git -C "$TEST_DIR/upstream" commit --quiet -am "fix: change same line"
  git -C "$TEST_DIR/upstream" push --quiet origin main

  run "$HOTFIX_CMD" "fix: crash"
  [ "$status" -eq 1 ]
  grep -Fxq 'Restore conflict. Resolve the files before running pr.' <<< "$output"
  [[ "$output" != *"✓ On branch:"* ]]
  [[ "$output" != *"Make your fix, then run:"* ]]
  [ "$(git branch --show-current)" = "hotfix/fix-crash" ]
  [ "$(git status --porcelain -- tracked.txt)" = "UU tracked.txt" ]
  grep -qx remote tracked.txt
  grep -qx local tracked.txt
  [ "$(git show stash@{0}:tracked.txt)" = local ]
}

@test "hotfix restores a tracked edit and prints the pr hint" {
  cd "$TEST_REPO"
  edit_tracked_file

  run "$HOTFIX_CMD" "fix: crash"
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = "hotfix/fix-crash" ]
  [ "$(cat tracked.txt)" = local ]
  [ -z "$(git stash list)" ]
  [[ "$output" == *"✓ On branch: hotfix/fix-crash"* ]]
  [[ "$output" == *'Make your fix, then run: pr "fix: crash"'* ]]
}

@test "hotfix returns tracked edits to the original branch when checkout fails" {
  cd "$TEST_REPO"
  edit_tracked_file
  git checkout --quiet -b feature
  git branch hotfix/fix-crash

  run "$HOTFIX_CMD" "fix: crash"
  [ "$status" -ne 0 ]
  [ "$(git branch --show-current)" = feature ]
  [ "$(cat tracked.txt)" = local ]
  [ -z "$(git stash list)" ]
  [[ "$output" != *"Restore conflict."* ]]
  [[ "$output" != *"Make your fix, then run:"* ]]
}

@test "hotfix preserves uncommitted changes via stash" {
  cd "$TEST_REPO"
  echo "work in progress" > wip.txt

  run "$HOTFIX_CMD" "fix: urgent bug"
  [ "$status" -eq 0 ]

  # The WIP file should still be present after stash pop
  [ -f "$TEST_REPO/wip.txt" ]
  [[ "$(cat "$TEST_REPO/wip.txt")" == "work in progress" ]]
}

@test "hotfix works with no uncommitted changes" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: clean state"
  [ "$status" -eq 0 ]
  [[ "$output" == *"On branch:"* ]]
}

# ── Branch starts from main ─────────────────────────────────────

@test "hotfix switches to main before branching" {
  cd "$TEST_REPO"
  git -C "$TEST_REPO" checkout -b feature --quiet 2>/dev/null

  run "$HOTFIX_CMD" "fix: from feature branch"
  [ "$status" -eq 0 ]

  # Should be on hotfix branch, not feature
  branch=$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)
  [[ "$branch" == hotfix/* ]]

  # Parent should be main
  main_sha=$(git -C "$TEST_REPO" rev-parse main)
  parent_sha=$(git -C "$TEST_REPO" rev-parse HEAD)
  [ "$main_sha" = "$parent_sha" ]
}

# ── Branch name length limit ────────────────────────────────────

@test "hotfix truncates long branch names to 50 chars" {
  cd "$TEST_REPO"
  run "$HOTFIX_CMD" "fix: this is a very long description that should be truncated to keep branch names reasonable"
  [ "$status" -eq 0 ]

  branch=$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)
  # "hotfix/" prefix (7 chars) + up to 50 chars from message
  suffix="${branch#hotfix/}"
  [ "${#suffix}" -le 50 ]
}
