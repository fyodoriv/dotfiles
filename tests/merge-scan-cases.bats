#!/usr/bin/env bats
# What the leak scan reads from a merge commit (#1430), and what it costs
# (#1445). The case tests hold for any way of planning the scan.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
PRE_PUSH="$REPO_ROOT/git-hooks/pre-push"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  export GH_CONFIG_DIR="$TEST_DIR/gh-config" GIT_CONFIG_GLOBAL=/dev/null
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TEST_DIR/no-hooks"
  unset OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN OSS_READINESS_ALLOWED_ROOTS
  unset OSS_READINESS_SCAN_LIST OSS_READINESS_TRUSTED_TIPS OSS_READINESS_PLAN_DIR
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness" "$TEST_DIR/no-hooks" "$TEST_DIR/bin"
  cat > "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env" <<EOF
OSS_READINESS_INTERNAL_PATTERN='zz-fixture-private'
OSS_READINESS_PATTERN_VERSION=$(cat "$REPO_ROOT/config/oss-readiness-min-version")
EOF

  REPO="$TEST_DIR/repo"
  git init --quiet --initial-branch=main "$REPO"
  git -C "$REPO" config user.name "Merge Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  mkdir -p "$REPO/lib" "$REPO/folder"
  : > "$REPO/lib/oss-readiness.sh"
  printf 'a1\n' > "$REPO/a.txt"
  printf 'c1\n' > "$REPO/conflict.txt"
  printf 'd1\n' > "$REPO/folder/inside.txt"
  _commit "chore: base"

  # "side" edits conflict.txt and adds a file that only it has.
  git -C "$REPO" checkout --quiet -b side
  printf 'side\n' > "$REPO/conflict.txt"
  printf 'from side\n' > "$REPO/taken.txt"
  _commit "feat: side"
  git -C "$REPO" checkout --quiet main
  printf 'main\n' > "$REPO/conflict.txt"
  _commit "feat: main"
}

teardown() {
  rm -rf "$TEST_DIR"
}

_commit() {
  git -C "$REPO" add -A
  git -C "$REPO" commit --quiet -m "$1"
}

# Starts the merge of "side", resolves the conflict with a line of its own.
_start_merge() {
  run git -C "$REPO" merge --quiet side
  [ "$status" -ne 0 ]
  printf 'resolved\n' > "$REPO/conflict.txt"
}

# What the merge at HEAD adds, as "lines" (the default) or "names".
_adds() {
  run bash -c 'source "$1/lib/oss-readiness.sh"; oss_readiness_commit_adds "$2" "$3" "$4"' \
    _ "$REPO_ROOT" "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "${1:-lines}"
}

@test "a merge scan reads a line that only the merge adds" {
  _start_merge
  printf 'a1\nmerge only\n' > "$REPO/a.txt"
  printf 'new\n' > "$REPO/fresh.txt"
  _commit "merge: side"

  _adds
  [ "$status" -eq 0 ]
  [[ "$output" == *$'+++ b/a.txt\n+merge only'* ]]
  [[ "$output" != *"+a1"* ]]
  [[ "$output" == *$'+++ b/fresh.txt\n+new'* ]]
  _adds names
  [ "$output" = "fresh.txt" ]
}

@test "a merge scan reads a conflict result that differs from both parents" {
  _start_merge
  _commit "merge: side"

  _adds
  [ "$status" -eq 0 ]
  [ "$output" = $'+++ b/conflict.txt\n+resolved' ]
}

@test "a merge scan skips a file taken unchanged from one parent" {
  _start_merge
  _commit "merge: side"

  _adds
  [[ "$output" != *"taken.txt"* ]]
  _adds names
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a merge scan reads nothing for deleted files, and a folder turned file is not a new name" {
  _start_merge
  git -C "$REPO" rm --quiet a.txt folder/inside.txt
  printf 'now a file\n' > "$REPO/folder"
  _commit "merge: side"

  _adds
  [ "$status" -eq 0 ]
  [[ "$output" != *"a.txt"* && "$output" != *"inside.txt"* ]]
  [[ "$output" == *$'+++ b/folder\n+now a file'* ]]
  _adds names
  [ -z "$output" ]
}

@test "a merge scan reads only what an octopus merge adds" {
  git -C "$REPO" checkout --quiet -b one main
  printf 'one\n' > "$REPO/one.txt"
  _commit "feat: one"
  git -C "$REPO" checkout --quiet -b two main
  printf 'two\n' > "$REPO/two.txt"
  _commit "feat: two"
  git -C "$REPO" checkout --quiet main
  git -C "$REPO" merge --quiet --no-commit one two
  printf 'a1\noctopus only\n' > "$REPO/a.txt"
  _commit "merge: one and two"

  _adds
  [ "$status" -eq 0 ]
  [ "$output" = $'+++ b/a.txt\n+octopus only' ]
}

@test "a merge scan reads a file that only an untrusted parent holds" {
  _start_merge
  _commit "merge: side"
  : > "$TEST_DIR/scan-list"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  export OSS_READINESS_TRUSTED_TIPS="$(git -C "$REPO" rev-parse HEAD^1)"

  _adds
  [ "$status" -eq 0 ]
  [[ "$output" == *$'+++ b/taken.txt\n+from side'* ]]
  _adds names
  [ "$output" = "taken.txt" ]
}

@test "a merge scan fails when a git call fails" {
  _start_merge
  _commit "merge: side"
  printf '#!/bin/bash\n[[ " $* " != *" diff-tree "* ]] || exit 128\nexec "%s" "$@"\n' "$(command -v git)" > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"

  PATH="$TEST_DIR/bin:$PATH" _adds

  [ "$status" -eq 2 ]
}

@test "pre-push starts at most 20 git processes for each merge commit" {
  local dest="$TEST_DIR/dest.git" round n base
  # both.txt is edited on each side, so every merge combines the two.
  seq 1 40 > "$REPO/both.txt"
  _commit "test: both"
  git init --quiet --bare --initial-branch=main "$dest"
  git -C "$REPO" remote add origin "$dest"
  git -C "$REPO" push --quiet origin main
  git -C "$REPO" checkout --quiet -b topic
  sed -i.bak 's/^40$/topic/' "$REPO/both.txt" && rm -f "$REPO/both.txt.bak"
  _commit "feat: topic"
  git -C "$REPO" push --quiet origin topic
  base="$(git -C "$REPO" rev-parse HEAD)"

  # 8 merges of the default branch, 10 changed files each.
  for round in 1 2 3 4 5 6 7 8; do
    git -C "$REPO" checkout --quiet main
    for n in 1 2 3 4 5 6 7 8 9; do printf 'round %s\n' "$round" > "$REPO/file-$round-$n.txt"; done
    sed -i.bak "s/^$((round * 3))\$/main $round/" "$REPO/both.txt" && rm -f "$REPO/both.txt.bak"
    _commit "feat: main round $round"
    git -C "$REPO" push --quiet origin main
    git -C "$REPO" checkout --quiet topic
    git -C "$REPO" merge --quiet --no-ff --no-edit main
  done
  printf '#!/bin/bash\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$TEST_DIR/git-calls" "$(command -v git)" \
    > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"

  run bash -c 'cd "$1" && printf "refs/heads/topic %s refs/heads/topic %s\n" "$2" "$3" |
    PATH="$4:$PATH" "$5" origin "$6"' \
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$base" "$TEST_DIR/bin" "$PRE_PUSH" "$dest" 3>&-

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  calls="$(wc -l < "$TEST_DIR/git-calls")"
  echo "git processes: $calls"
  [ "$calls" -gt 0 ]
  [ "$calls" -le 160 ]
}
