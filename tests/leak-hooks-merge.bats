#!/usr/bin/env bats
# The leak hooks and merges of the default branch (#1430): text that is already
# public on the remote does not block, and text that is new still does.

load test_helper

PRE_PUSH="$BATS_TEST_DIRNAME/../git-hooks/pre-push"
PRE_COMMIT="$BATS_TEST_DIRNAME/../git-hooks/pre-commit"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  export GH_CONFIG_DIR="$TEST_DIR/gh-config" GIT_CONFIG_GLOBAL=/dev/null
  # The installed global hook path would run another copy of the hooks.
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TEST_DIR/no-hooks"
  unset OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN OSS_READINESS_ALLOWED_ROOTS
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness" "$TEST_DIR/no-hooks"
  cat > "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env" <<EOF
OSS_READINESS_INTERNAL_PATTERN='zz-fixture-private'
OSS_READINESS_PRIVATE_EMAIL_PATTERN='@private\.example$'
OSS_READINESS_PATTERN_VERSION=$(cat "$BATS_TEST_DIRNAME/../config/oss-readiness-min-version")
EOF

  REPO="$TEST_DIR/repo"
  git init --quiet --initial-branch=main "$REPO"
  git -C "$REPO" config user.name "Merge Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  # The repo carries lib/oss-readiness.sh, so the leak gates apply to it.
  mkdir -p "$REPO/lib"
  : > "$REPO/lib/oss-readiness.sh"
  printf 'top\nmiddle\nbottom\n' > "$REPO/shared.txt"
  _commit "chore: base"

  # "topic" is on origin. Its edit conflicts with the one "main" gets next.
  git -C "$REPO" checkout --quiet -b topic
  printf 'top\nbranch\nbottom\n' > "$REPO/shared.txt"
  _commit "feat: branch edit"
  TOPIC_ON_ORIGIN="$(git -C "$REPO" rev-parse HEAD)"
  git -C "$REPO" update-ref refs/remotes/origin/topic "$TOPIC_ON_ORIGIN"

  # "main" gets flagged lines that are public once they are on origin.
  git -C "$REPO" checkout --quiet main
  printf 'top\nmain\nbottom\n%s\n' "$(_flagged A)" > "$REPO/shared.txt"
  _flagged A > "$REPO/public.txt"
  _commit "test: public fixture"
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" checkout --quiet topic
}

teardown() {
  rm -rf "$TEST_DIR"
}

# A line that both the secret scan and the private-identifier scan flag.
_flagged() {
  local i token='github_pat_'
  for ((i = 0; i < 82; i++)); do token+="$1"; done
  printf 'K=%s zz-fixture-private\n' "$token"
}

_commit() {
  git -C "$REPO" add -A
  git -C "$REPO" commit --quiet -m "$1"
}

# Merges "$1" into topic, resolves the conflict, and leaves the merge staged.
# Each further argument is a line that the resolution adds.
_merge_and_resolve() {
  local from="$1"
  shift
  run git -C "$REPO" merge --quiet "$from"
  [ "$status" -ne 0 ]
  {
    printf 'top\nbranch and main\nbottom\n'
    git -C "$REPO" show "$from:shared.txt" | sed -n '4,$p'
    [ "$#" -eq 0 ] || printf '%s\n' "$@"
  } > "$REPO/shared.txt"
  git -C "$REPO" add -- shared.txt
}

_commit_merge() {
  git -C "$REPO" commit --quiet --no-edit
}

_push_topic() {
  run bash -c 'cd "$1" && printf "refs/heads/topic %s refs/heads/topic %s\n" "$2" "$3" |
    "$4" origin https://example.com/repo.git' \
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$TOPIC_ON_ORIGIN" "$PRE_PUSH"
}

_run_pre_commit() {
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$PRE_COMMIT"
}

@test "pre-push allows a merge of flagged text that is public on the default branch" {
  _merge_and_resolve main
  _commit_merge

  _push_topic

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-push refuses the same flagged line when the branch itself adds it" {
  _flagged A > "$REPO/own.txt"
  _commit "test: own line"

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"own.txt: matches"* ]]
  [[ "$output" == *"match the private-reference pattern"* ]]
}

@test "pre-push refuses a flagged line that only the conflict resolution adds" {
  _merge_and_resolve main "$(_flagged B)"
  _commit_merge

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"shared.txt: matches"* ]]
  [[ "$output" == *"add lines, file names, or messages that match"* ]]
}

@test "pre-push refuses a private author email in a new commit" {
  _merge_and_resolve main
  _commit_merge
  printf 'new\n' > "$REPO/new.txt"
  git -C "$REPO" add -- new.txt
  GIT_AUTHOR_EMAIL=author@private.example git -C "$REPO" commit --quiet -m "test: private author"

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-commit allows a conflicted merge of flagged text that is public" {
  _merge_and_resolve main

  _run_pre_commit

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-commit refuses a new flagged line in a conflict resolution" {
  _merge_and_resolve main "$(_flagged B)"

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"shared.txt: matches"* ]]
}

@test "pre-commit refuses a merge of a local branch that is not on the remote" {
  # The same commit as main, but no remote-tracking ref holds it.
  git -C "$REPO" update-ref -d refs/remotes/origin/main
  _merge_and_resolve main

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"public.txt: matches"* ]]
}
