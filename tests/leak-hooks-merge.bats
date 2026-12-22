#!/usr/bin/env bats
# The leak hooks and merges of the default branch (#1430): text that is already
# public on the remote does not block, and text that is new still does.

load test_helper

PRE_PUSH="$BATS_TEST_DIRNAME/../git-hooks/pre-push"
PRE_COMMIT="$BATS_TEST_DIRNAME/../git-hooks/pre-commit"
ZERO_SHA=0000000000000000000000000000000000000000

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
  # The push destination is a local bare repo, so no test needs a network.
  DEST="$TEST_DIR/dest.git"
  git init --quiet --bare --initial-branch=main "$DEST"
  git -C "$REPO" remote add origin "$DEST"
  git -C "$REPO" push --quiet origin main

  # "topic" is on origin. Its edit conflicts with the one "main" gets next.
  git -C "$REPO" checkout --quiet -b topic
  printf 'top\nbranch\nbottom\n' > "$REPO/shared.txt"
  _commit "feat: branch edit"
  TOPIC_ON_ORIGIN="$(git -C "$REPO" rev-parse HEAD)"
  git -C "$REPO" push --quiet origin topic

  # "main" gets flagged lines that are public once they are on origin.
  git -C "$REPO" checkout --quiet main
  printf 'top\nmain\nbottom\n%s\n' "$(_flagged A)" > "$REPO/shared.txt"
  _flagged A > "$REPO/public.txt"
  _commit "test: public fixture"
  git -C "$REPO" push --quiet origin main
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

# Pushes HEAD to "$1" (the push URL). "$2" is what the remote reports for the
# branch: the topic tip on origin, or zeros for a new branch.
_push_topic() {
  run bash -c 'cd "$1" && printf "refs/heads/topic %s refs/heads/topic %s\n" "$2" "$3" |
    "$4" origin "$5"' \
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "${2:-$TOPIC_ON_ORIGIN}" "$PRE_PUSH" \
    "${1:-$DEST}" 3>&-
}

# A commit with flagged text that only a stray tracking ref holds.
_foreign_commit() {
  _flagged A > "$REPO/foreign.txt"
  _commit "test: never pushed"
  git -C "$REPO" update-ref refs/remotes/origin/other HEAD
}

# Merges the public default branch, then adds that unpushed commit.
_merge_then_foreign_commit() {
  _merge_and_resolve main
  _commit_merge
  _foreign_commit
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

@test "pre-push refuses an unpushed commit that only a stray tracking ref holds" {
  _foreign_commit
  printf 'more\n' > "$REPO/more.txt"
  _commit "test: later"

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"foreign.txt: matches"* ]]
}

@test "pre-push refuses a new branch that merges a commit only a stray tracking ref holds" {
  git -C "$REPO" checkout --quiet -b side
  _foreign_commit
  git -C "$REPO" checkout --quiet topic
  git -C "$REPO" merge --quiet --no-ff --no-edit side

  _push_topic "" "$ZERO_SHA"

  [ "$status" -ne 0 ]
  [[ "$output" == *"foreign.txt: matches"* ]]
}

@test "pre-push trusts only the default branch of the URL it pushes to" {
  _merge_and_resolve main
  _commit_merge
  git init --quiet --bare --initial-branch=main "$TEST_DIR/other.git"

  _push_topic "$TEST_DIR/other.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"public.txt: matches"* ]]
}

@test "pre-push ignores an origin/HEAD that points at a stray ref" {
  _merge_then_foreign_commit
  git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/other

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"foreign.txt: matches"* ]]
}

@test "pre-push ignores an origin/HEAD set directly to a stray commit" {
  _merge_then_foreign_commit
  git -C "$REPO" update-ref --no-deref refs/remotes/origin/HEAD HEAD

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"foreign.txt: matches"* ]]
}

@test "pre-push scans everything when the destination cannot be asked" {
  _merge_and_resolve main
  _commit_merge

  _push_topic "$TEST_DIR/missing.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"public.txt: matches"* ]]
  [[ "$output" == *"Run git fetch, then push again"* ]]
}

@test "pre-push gives up on a destination that does not answer" {
  _merge_and_resolve main
  _commit_merge
  # A stand-in for ssh that never answers. Nothing reaches a network.
  export GIT_SSH_COMMAND='sleep 30 #' GIT_SSH_VARIANT=simple
  local start=$SECONDS

  _push_topic "ssh://git@example.invalid/repo.git"

  [ $((SECONDS - start)) -lt 25 ]
  [ "$status" -ne 0 ]
  [[ "$output" == *"Run git fetch, then push again"* ]]
}

@test "pre-push asks for a fetch when the default branch tip is not here" {
  local clone="$TEST_DIR/clone"
  git clone --quiet "$DEST" "$clone"
  git -C "$clone" -c user.name=Other -c user.email=other@example.test \
    -c commit.gpgsign=false commit --quiet --allow-empty -m "chore: newer main"
  git -C "$clone" push --quiet origin main
  _merge_and_resolve main
  _commit_merge

  _push_topic

  [ "$status" -ne 0 ]
  [[ "$output" == *"Run git fetch, then push again"* ]]
}

@test "pre-push allows a new branch that merges the public default branch" {
  _merge_and_resolve main
  _commit_merge

  _push_topic "" "$ZERO_SHA"

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-push refuses a new branch on top of a stray tracking ref" {
  _foreign_commit
  printf 'more\n' > "$REPO/more.txt"
  _commit "test: later"

  _push_topic "" "$ZERO_SHA"

  [ "$status" -ne 0 ]
  [[ "$output" == *"foreign.txt: matches"* ]]
}

@test "pre-push allows a normal new branch from the public default branch" {
  git -C "$REPO" checkout --quiet -b fresh main
  printf 'clean\n' > "$REPO/clean.txt"
  _commit "feat: clean"

  _push_topic "" "$ZERO_SHA"

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-push scans a whole new branch when the destination cannot be asked" {
  git -C "$REPO" checkout --quiet -b fresh main
  printf 'clean\n' > "$REPO/clean.txt"
  _commit "feat: clean"

  _push_topic "$TEST_DIR/missing.git" "$ZERO_SHA"

  [ "$status" -ne 0 ]
  [[ "$output" == *"public.txt: matches"* ]]
  [[ "$output" == *"Run git fetch, then push again"* ]]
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
