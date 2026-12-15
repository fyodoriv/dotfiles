#!/usr/bin/env bats
# The global git hooks chain only to hooks a clone cannot plant (#1136).
#
# Each case commits or pushes through the real git-hooks/ folder, as the
# global `core.hooksPath` does. A tracked hooks/<name> came with the clone,
# so it must not run. The repo's own .git/hooks/<name> must run again.

load test_helper

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  export DOTFILES_REPOS_DIR="$HOME/apps"
  export GH_CONFIG_DIR="$TEST_DIR/gh"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS MINSKY_PIPELINE \
    OSS_READINESS_ENV_FILE OSS_READINESS_INTERNAL_PATTERN \
    OSS_READINESS_PRIVATE_EMAIL_PATTERN
  export MARKER="$TEST_DIR/marker"
  mkdir -p "$HOME/apps/tooling" "$XDG_CONFIG_HOME" "$TEST_DIR/stub"
  # No chezmoi data: no overlay and no enterprise mode.
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/stub/chezmoi"
  chmod +x "$TEST_DIR/stub/chezmoi"
  export PATH="$TEST_DIR/stub:$PATH"

  REPO="$TEST_DIR/clone"
  git init -q "$REPO"
  git init -q --bare "$TEST_DIR/remote.git"
  git -C "$REPO" remote add origin "$TEST_DIR/remote.git"
  git -C "$REPO" config user.name Fixture
  git -C "$REPO" config user.email fixture@example.com
  git -C "$REPO" config commit.gpgsign false
  printf 'fixture\n' > "$REPO/README.md"
  git -C "$REPO" add README.md
  git -C "$REPO" commit -q --no-verify -m "chore: init"
}

teardown() { rm -rf "$TEST_DIR"; }

# tracked_hook <name>: a hooks/<name> that came with the clone.
tracked_hook() {
  mkdir -p "$REPO/hooks"
  printf '#!/bin/sh\ntouch "%s.%s"\n' "$MARKER" "$1" > "$REPO/hooks/$1"
  chmod +x "$REPO/hooks/$1"
  git -C "$REPO" add "hooks/$1"
  git -C "$REPO" commit -q --no-verify -m "chore: add hook"
}

# git_hook <name> <exit>: a hook in .git/hooks, where git keeps repo hooks.
git_hook() {
  printf '#!/bin/sh\necho "git-dir %s ran" >&2\nexit %s\n' "$1" "$2" > "$REPO/.git/hooks/$1"
  chmod +x "$REPO/.git/hooks/$1"
}

core_commit() {
  printf 'change\n' >> "$REPO/README.md"
  git -C "$REPO" add README.md
  git -C "$REPO" -c core.hooksPath="$REPO_ROOT/git-hooks" commit -q -m "feat: fixture change"
}

core_push() {
  git -C "$REPO" -c core.hooksPath="$REPO_ROOT/git-hooks" push -q origin HEAD:refs/heads/main
}

# ── a tracked hooks/<name> from the clone never runs ─────────────────

@test "pre-commit does not run a tracked hooks/pre-commit" {
  tracked_hook pre-commit
  run core_commit
  [ "$status" -eq 0 ]
  [ ! -e "$MARKER.pre-commit" ]
}

@test "commit-msg does not run a tracked hooks/commit-msg" {
  tracked_hook commit-msg
  run core_commit
  [ "$status" -eq 0 ]
  [ ! -e "$MARKER.commit-msg" ]
}

@test "pre-push does not run a tracked hooks/pre-push" {
  tracked_hook pre-push
  run core_push
  [ "$status" -eq 0 ]
  [ ! -e "$MARKER.pre-push" ]
}

# ── the repo's own .git/hooks/<name> runs again ──────────────────────

@test "pre-commit runs .git/hooks/pre-commit and stops on its failure" {
  git_hook pre-commit 42
  run core_commit
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-dir pre-commit ran"* ]]
}

@test "commit-msg runs .git/hooks/commit-msg and stops on its failure" {
  git_hook commit-msg 43
  run core_commit
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-dir commit-msg ran"* ]]
}

@test "pre-push runs .git/hooks/pre-push and stops on its failure" {
  git_hook pre-push 44
  run core_push
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-dir pre-push ran"* ]]
}

@test "pre-push gives each chained hook the same ref payload" {
  git -C "$REPO" config --local dotfiles.chainTrackedHooks true
  printf '#!/bin/sh\ncat > "%s.git-dir"\n' "$MARKER" > "$REPO/.git/hooks/pre-push"
  chmod +x "$REPO/.git/hooks/pre-push"
  mkdir -p "$REPO/hooks"
  printf '#!/bin/sh\ncat > "%s.tracked"\n' "$MARKER" > "$REPO/hooks/pre-push"
  chmod +x "$REPO/hooks/pre-push"
  run core_push
  [ "$status" -eq 0 ]
  grep -q ' refs/heads/main ' "$MARKER.git-dir"
  cmp "$MARKER.git-dir" "$MARKER.tracked"
}

@test "a linked worktree chains to the common .git/hooks" {
  git_hook pre-commit 45
  git -C "$REPO" worktree add -q -b wt "$TEST_DIR/wt"
  printf 'change\n' >> "$TEST_DIR/wt/README.md"
  git -C "$TEST_DIR/wt" add README.md
  run git -C "$TEST_DIR/wt" -c core.hooksPath="$REPO_ROOT/git-hooks" commit -q -m "feat: wt change"
  [ "$status" -ne 0 ]
  [[ "$output" == *"git-dir pre-commit ran"* ]]
}

# ── a local opt-in chains the tracked hooks ──────────────────────────

@test "dotfiles.chainTrackedHooks=true runs every tracked hook" {
  tracked_hook pre-commit
  tracked_hook commit-msg
  tracked_hook pre-push
  git -C "$REPO" config --local dotfiles.chainTrackedHooks true
  run core_commit
  [ "$status" -eq 0 ]
  run core_push
  [ "$status" -eq 0 ]
  [ -e "$MARKER.pre-commit" ]
  [ -e "$MARKER.commit-msg" ]
  [ -e "$MARKER.pre-push" ]
}

# ── lib/git-hook-chain.sh ────────────────────────────────────────────

@test "git_hook_chain_targets skips the running hook itself" {
  source "$REPO_ROOT/lib/git-hook-chain.sh"
  git_hook pre-commit 0
  cd "$REPO"
  run git_hook_chain_targets pre-commit "$REPO/.git/hooks"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run git_hook_chain_targets pre-commit "$REPO_ROOT/git-hooks"
  [ "$output" = "$(cd "$REPO/.git/hooks" && pwd -P)/pre-commit" ] ||
    [ "$output" = "$REPO/.git/hooks/pre-commit" ]
}

@test "git_hook_chain_targets ignores a non-executable hook and works outside a repo" {
  source "$REPO_ROOT/lib/git-hook-chain.sh"
  printf '#!/bin/sh\n' > "$REPO/.git/hooks/pre-commit"
  cd "$REPO"
  run git_hook_chain_targets pre-commit "$REPO_ROOT/git-hooks"
  [ -z "$output" ]
  cd "$TEST_DIR"
  run git_hook_chain_targets pre-commit "$REPO_ROOT/git-hooks"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
