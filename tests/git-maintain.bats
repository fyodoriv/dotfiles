#!/usr/bin/env bats
# Tests for bin/git-maintain — unreadable index warning, worktree pruning,
# subshell isolation, and stale branch cleanup.

SCRIPT="$BATS_TEST_DIRNAME/../bin/git-maintain"

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  REPOS_DIR="$TEST_DIR/repos"
  mkdir -p "$TEST_HOME" "$REPOS_DIR"
  export HOME="$TEST_HOME"
  export DOTFILES_REPOS_DIR="$REPOS_DIR"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# Helper: create a minimal git repo
_create_repo() {
  local name="$1"
  local dir="$REPOS_DIR/$name"
  mkdir -p "$dir"
  git -C "$dir" init --quiet
  git -C "$dir" config user.email "test@test.com"
  git -C "$dir" config user.name "Test"
  echo "init" > "$dir/README.md"
  git -C "$dir" add .
  git -C "$dir" commit -m "initial" --quiet
}

# ── Script structure ──────────────────────────────────────────────

@test "git-maintain script exists and is executable" {
  [ -f "$SCRIPT" ]
  [ -x "$SCRIPT" ]
}

@test "git-maintain script uses set -euo pipefail" {
  grep -q "set -euo pipefail" "$SCRIPT"
}

@test "git-maintain loop body runs in subshell" {
  # Verify the pattern: ( cd "$dir" || exit; ... ) || true
  grep -q '(  *$' "$SCRIPT" || grep -q '($' "$SCRIPT" || grep -qP '^\s+\(' "$SCRIPT"
}

@test "maintenance preserves staged content in a small valid index" {
  _create_repo small
  repo="$REPOS_DIR/small"
  echo staged > "$repo/README.md"
  git -C "$repo" add README.md
  echo unstaged > "$repo/README.md"
  [ "$(wc -c < "$repo/.git/index")" -lt 1024 ]
  run "$SCRIPT" --quick
  [ "$status" -eq 0 ]
  [ "$(git -C "$repo" show :README.md)" = staged ]
  [ "$(cat "$repo/README.md")" = unstaged ]
}

@test "warns on an unreadable index and does not rebuild it" {
  _create_repo corrupt
  repo="$REPOS_DIR/corrupt"
  echo x > "$repo/.git/index"
  run "$SCRIPT" --quick
  [ "$status" -eq 0 ]
  [[ "$output" == *"⚠"*"corrupt — index unreadable (fix: cd $repo && mv .git/index .git/index.bad && git reset)"* ]]
  [[ "$output" != *"✓"*"corrupt"* ]]
  [ "$(cat "$repo/.git/index")" = x ]
}

@test "readable index still gets a green check" {
  _create_repo healthy
  run "$SCRIPT" --quick
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓"*"healthy"* ]]
  [[ "$output" != *"index unreadable"* ]]
}

# ── Stale sharedindex cleanup ─────────────────────────────────────

# Helper: stage new content in a split index and age the live shared index,
# so only the "is it live?" check (not the age guard) can protect it.
_stage_split() {
  local wt="$1"
  git -C "$wt" config core.splitIndex true
  echo staged > "$wt/README.md"
  git -C "$wt" add README.md
  git -C "$wt" update-index --split-index
  local live
  live="$(git -C "$wt" rev-parse --shared-index-path)"
  [ -n "$live" ]
  case "$live" in /*) ;; *) live="$wt/$live" ;; esac
  touch -t 202001010000 "$live"
}

@test "keeps the live sharedindex and staged changes in a split-index repo" {
  _create_repo split
  repo="$REPOS_DIR/split"
  _stage_split "$repo"
  touch -t 202001010000 "$repo/.git/sharedindex.0000000000000000000000000000000000000000"
  run "$SCRIPT" --quick
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed 1 stale sharedindex files"* ]]
  [ ! -e "$repo/.git/sharedindex.0000000000000000000000000000000000000000" ]
  run git -C "$repo" status --porcelain
  [ "$status" -eq 0 ]
  [ "$(git -C "$repo" show :README.md)" = staged ]
}

@test "keeps the live sharedindex of a linked worktree" {
  _create_repo split-wt
  repo="$REPOS_DIR/split-wt"
  wt="$TEST_DIR/wt"
  git -C "$repo" worktree add --quiet "$wt"
  _stage_split "$wt"
  wt_gitdir="$(git -C "$wt" rev-parse --absolute-git-dir)"
  touch -t 202001010000 "$wt_gitdir/sharedindex.0000000000000000000000000000000000000000"
  run "$SCRIPT" --quick
  [ "$status" -eq 0 ]
  [ ! -e "$wt_gitdir/sharedindex.0000000000000000000000000000000000000000" ]
  run git -C "$wt" status --porcelain
  [ "$status" -eq 0 ]
  [ "$(git -C "$wt" show :README.md)" = staged ]
}

@test "keeps a recent unreferenced sharedindex" {
  _create_repo recent
  repo="$REPOS_DIR/recent"
  touch "$repo/.git/sharedindex.1111111111111111111111111111111111111111"
  run "$SCRIPT" --quick
  [ "$status" -eq 0 ]
  [ -f "$repo/.git/sharedindex.1111111111111111111111111111111111111111" ]
}

# ── Stale branch cleanup ─────────────────────────────────────────

@test "cleans merged branches" {
  _create_repo "branch-repo"
  local repo="$REPOS_DIR/branch-repo"

  # Create and merge a feature branch
  git -C "$repo" checkout -b feature-done --quiet
  echo "feature" > "$repo/feature.txt"
  git -C "$repo" add .
  git -C "$repo" commit -m "feature done" --quiet
  git -C "$repo" checkout main --quiet 2>/dev/null || git -C "$repo" checkout master --quiet
  git -C "$repo" merge feature-done --quiet

  # Verify the branch exists before cleanup
  local branches_before
  branches_before=$(git -C "$repo" branch | wc -l | tr -d ' ')
  [ "$branches_before" -ge 2 ]

  # Run the stale branch cleanup logic
  run bash -c "
    cd '$repo'
    default_branch=\$(git branch --show-current)
    stale=\$(git branch --merged \"\$default_branch\" 2>/dev/null | grep -v '\*\|\$default_branch\|master' | wc -l | tr -d ' ')
    if [ \"\$stale\" -gt 0 ]; then
      git branch --merged \"\$default_branch\" 2>/dev/null | grep -v '\*\|\$default_branch\|master' | xargs -n 1 git branch -d 2>/dev/null
      echo \"cleaned \$stale\"
    else
      echo 'none'
    fi
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"cleaned"* ]]

  # Branch should be gone
  run git -C "$repo" branch --list "feature-done"
  [ -z "$output" ]
}

@test "does not delete unmerged branches" {
  _create_repo "unmerged-repo"
  local repo="$REPOS_DIR/unmerged-repo"

  # Create an unmerged branch
  git -C "$repo" checkout -b feature-wip --quiet
  echo "wip" > "$repo/wip.txt"
  git -C "$repo" add .
  git -C "$repo" commit -m "wip" --quiet
  git -C "$repo" checkout main --quiet 2>/dev/null || git -C "$repo" checkout master --quiet

  run bash -c "
    cd '$repo'
    default_branch=\$(git branch --show-current)
    stale=\$(git branch --merged \"\$default_branch\" 2>/dev/null | grep -v '\*\|\$default_branch\|master' | wc -l | tr -d ' ')
    echo \"stale=\$stale\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale=0"* ]]

  # Unmerged branch should still exist
  run git -C "$repo" branch --list "feature-wip"
  [[ "$output" == *"feature-wip"* ]]
}

# ── Subshell isolation ────────────────────────────────────────────

@test "subshell prevents directory leak on failure" {
  _create_repo "repo-a"
  _create_repo "repo-b"

  local start_dir
  start_dir="$(pwd)"

  # Simulate the subshell pattern from git-maintain
  for dir in "$REPOS_DIR"/*/; do
    (
      cd "$dir" || exit
      # Even if something fails, we're in a subshell
      true
    ) || true
  done

  # Should still be in original directory
  [ "$(pwd)" = "$start_dir" ]
}

# ── Quick mode ────────────────────────────────────────────────────

@test "git-maintain script supports --quick flag" {
  grep -q '\-\-quick' "$SCRIPT"
}

# ── Skips non-git directories ─────────────────────────────────────

@test "skips directories without .git" {
  mkdir -p "$REPOS_DIR/not-a-repo"
  _create_repo "real-repo"

  # Run maintain with --quick to skip fetch
  run bash -c "
    export DOTFILES_REPOS_DIR='$REPOS_DIR'
    source '$BATS_TEST_DIRNAME/../lib/colors.sh'
    log_run() { true; }
    bash '$SCRIPT' --quick 2>&1
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"real-repo"* ]]
  [[ "$output" != *"not-a-repo"* ]]
}
