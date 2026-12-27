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

# A train off topic, separate from the destination's newer main. Use one
# process to build the timing fixture instead of hundreds of checkouts.
_merge_train() {
  local count=${1:-0} i base now
  git -C "$REPO" checkout -qb train
  _flagged T > "$REPO/train.txt"
  _commit "test: train"
  if [ "$count" -gt 0 ]; then
    base="$(git -C "$REPO" rev-parse HEAD)"
    now="$(date +%s)"
    {
      for ((i=1; i<=count; i++)); do
        printf 'commit refs/heads/side\nmark :%d\ncommitter Test <public@example.test> %s +0000\ndata 4\n%04d\nfrom %s\n\n' "$i" "$now" "$i" "$TOPIC_ON_ORIGIN"
        printf 'commit refs/heads/train\nmark :%d\ncommitter Test <public@example.test> %s +0000\ndata 5\nmerge\nfrom %s\nmerge :%d\n\n' "$((count+i))" "$now" "$base" "$i"
        base=":$((count+i))"
      done
    } | git -C "$REPO" fast-import --quiet
  fi
  git -C "$REPO" checkout -q topic
  printf 'own\n' > "$REPO/own.txt"
  _commit "test: own"
  git -C "$REPO" merge --quiet --no-edit train
}

@test "existing topic scans just its own commit and merge after a published train" {
  _merge_train 200
  [ "$(git -C "$REPO" rev-list --count --merges train)" -eq 200 ]
  git -C "$REPO" push -q origin train
  # Copy the hook and save the exact list before the hook removes its scratch.
  export SCAN="$TEST_DIR/scan" GIT_CONFIG_VALUE_0="$TEST_DIR/git-hooks"
  mkdir "$GIT_CONFIG_VALUE_0"
  ln -s "$BATS_TEST_DIRNAME/../lib" "$TEST_DIR/lib"
  ln -s "$BATS_TEST_DIRNAME/../config" "$TEST_DIR/config"
  sed '/^  scan_whole_tree=0$/i\
  cp "$marker_dir/commits" "$SCAN"
' "$PRE_PUSH" > "$GIT_CONFIG_VALUE_0/pre-push"
  chmod +x "$GIT_CONFIG_VALUE_0/pre-push"
  local start=$SECONDS
  run git -C "$REPO" push -q origin topic
  [ -s "$SCAN" ] || { echo "$output"; return 1; }
  printf '200 merges: %d commits scanned in %ds\n' "$(wc -l < "$SCAN")" "$((SECONDS-start))" >&3
  git -C "$REPO" rev-parse HEAD HEAD^1 > "$TEST_DIR/expected"
  diff -u "$TEST_DIR/expected" "$SCAN"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "advancing the default branch to an advertised merge checks the whole tree" {
  git -C "$DEST" symbolic-ref HEAD refs/heads/topic
  _merge_train
  git -C "$REPO" push -q origin HEAD:refs/heads/published

  _push_topic
  [ "$status" -eq 1 ]
  [[ "$output" == *"match the private-reference pattern"*"train.txt"* ]]
}

@test "a public mirror scans a train advertised only by the private destination" {
  local mirror="$TEST_DIR/public.git"
  git clone -q --bare "$DEST" "$mirror"
  _merge_train
  git -C "$REPO" push -q origin train
  _push_topic "$DEST"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  git -C "$REPO" push -q origin topic

  _push_topic "$mirror"
  [ "$status" -eq 1 ]
  [[ "$output" == *"train.txt: matches"* ]]
}

@test "existing topic still blocks its own private text after a published train" {
  _merge_train
  git -C "$REPO" push -q origin train
  _foreign_commit
  _push_topic
  [ "$status" -ne 0 ]
  [[ "$output" == *"private-reference pattern"* ]]
  [[ "$output" == *"foreign.txt: matches"* ]]
}

@test "existing topic scans a merged train held only by a local tracking ref" {
  _merge_train
  git -C "$REPO" update-ref refs/remotes/origin/train train
  _push_topic
  [ "$status" -ne 0 ]
  [[ "$output" == *"private-reference pattern"* ]]
  [[ "$output" == *"train.txt: matches"* ]]
}

@test "existing topic rescans a published train if the destination cannot answer" {
  _merge_train
  git -C "$REPO" push -q origin train
  _push_topic "$TEST_DIR/missing.git"
  [ "$status" -ne 0 ]
  [[ "$output" == *"train.txt: matches"*"Run git fetch"* ]]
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

@test "pre-commit refuses a tab-prefixed home path that differs from a public parent line" {
  local path='home/example.sh' home_path
  printf -v home_path '/%s/%s/%s' Users fixture-account work
  git -C "$REPO" checkout --quiet main
  mkdir -p "$REPO/home" "$REPO/bin"
  printf '%s\n' "$home_path" > "$REPO/$path"
  : > "$REPO/bin/dotfiles-doctor"
  _commit "test: public fixture path"
  git -C "$REPO" push --quiet origin main
  git -C "$REPO" checkout --quiet topic
  _merge_and_resolve main
  printf '\t%s\n' "$home_path" > "$REPO/$path"
  git -C "$REPO" add -- "$path"

  _run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *'Staged lines in home/ add a home path'* ]]
}

@test "pre-commit allows an existing public home path in a file name with spaces" {
  local path='home/example shell.sh' home_path
  printf -v home_path '/%s/%s/%s' Users fixture-account work
  git -C "$REPO" checkout --quiet main
  mkdir -p "$REPO/home" "$REPO/bin"
  printf '%s\n' "$home_path" > "$REPO/$path"
  : > "$REPO/bin/dotfiles-doctor"
  _commit "test: public fixture path"
  git -C "$REPO" push --quiet origin main
  git -C "$REPO" checkout --quiet topic
  _merge_and_resolve main

  _run_pre_commit
  [ "$status" -eq 0 ] || { printf '%s\n' "$output"; return 1; }
}

@test "pre-commit refuses a merge of a local branch that is not on the remote" {
  # The same commit as main, but no remote-tracking ref holds it.
  git -C "$REPO" update-ref -d refs/remotes/origin/main
  _merge_and_resolve main

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"public.txt: matches"* ]]
}

# ── Content that is already public (#1435) ─────────────────────────────

# Pushes HEAD to the destination's "$1", which holds commit "$2" there.
_push_branch() {
  run bash -c 'cd "$1" && printf "refs/heads/%s %s refs/heads/%s %s\n" "$2" "$3" "$2" "$4" |
    "$5" origin "$6"' \
    _ "$REPO" "$1" "$(git -C "$REPO" rev-parse HEAD)" "$2" "$PRE_PUSH" "$DEST" 3>&-
}

# Checks out main, which holds public.txt with a flagged line, and adds "$1".
_edit_public_file() {
  git -C "$REPO" checkout --quiet main
  printf '%s\n' "$1" >> "$REPO/public.txt"
  git -C "$REPO" add -- public.txt
}

@test "pre-commit allows an edit of a file whose flagged line is public" {
  _edit_public_file "plain"

  _run_pre_commit

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-commit allows the same edit on top of an unpushed commit" {
  git -C "$REPO" checkout --quiet main
  printf 'own\n' > "$REPO/own.txt"
  _commit "test: not pushed yet"
  _edit_public_file "plain"

  _run_pre_commit

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-commit refuses a new flagged line in a file that already has a public one" {
  _edit_public_file "$(_flagged B)"

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"public.txt: matches"* ]]
}

@test "pre-commit refuses an edit of a file whose flagged line is only in an unpushed commit" {
  git -C "$REPO" checkout --quiet main
  _flagged B > "$REPO/own.txt"
  _commit "test: not pushed yet"
  printf 'plain\n' >> "$REPO/own.txt"
  git -C "$REPO" add -- own.txt

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"own.txt: matches"* ]]
}

@test "pre-push allows an edit of a file whose flagged line is public" {
  local base
  base="$(git -C "$REPO" rev-parse main)"
  _edit_public_file "plain"
  git -C "$REPO" commit --quiet -m "docs: edit"

  _push_branch main "$base"

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-push refuses a new flagged line in a file that already has a public one" {
  local base
  base="$(git -C "$REPO" rev-parse main)"
  _edit_public_file "$(_flagged B)"
  git -C "$REPO" commit --quiet -m "docs: edit"

  _push_branch main "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"public.txt: matches"* ]]
  [[ "$output" == *"match the private-reference pattern"* ]]
}

@test "pre-push refuses a public flagged line copied into another file" {
  local base
  base="$(git -C "$REPO" rev-parse main)"
  git -C "$REPO" checkout --quiet main
  cp "$REPO/public.txt" "$REPO/copy.txt"
  _commit "docs: copy"

  _push_branch main "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"copy.txt: matches"* ]]
}

# main becomes a dotfiles repo with 60 files under lib/, pushed. "work" branches
# from it and gets its own commit. Then main deletes them and adds a home path.
_dotfiles_merge() {
  local n
  git -C "$REPO" checkout --quiet main
  mkdir -p "$REPO/bin" "$REPO/home" "$REPO/lib"
  : > "$REPO/bin/dotfiles-doctor"
  printf 'plain\n' > "$REPO/home/zshrc"
  for n in $(seq 1 60); do printf '%s\n' "$n" > "$REPO/lib/old-$n.sh"; done
  printf 'keep\n' > "$REPO/lib/mine.sh"
  _commit "test: dotfiles layout"
  git -C "$REPO" push --quiet origin main
  git -C "$REPO" checkout --quiet -b work
  printf 'own\n' > "$REPO/own.txt"
  _commit "test: own work"
  git -C "$REPO" checkout --quiet main
  git -C "$REPO" rm --quiet 'lib/old-*.sh'
  printf 'export P=%s\n' "$(_home_path public)" >> "$REPO/home/zshrc"
  _commit "test: main deletes and adds a home path"
  git -C "$REPO" push --quiet origin main
  git -C "$REPO" checkout --quiet work
  git -C "$REPO" merge --quiet --no-ff --no-commit main
}

# Built from parts, so this file holds no home path.
_home_path() {
  printf '/%s/fixture/%s' Users "$1"
}

@test "pre-commit allows a merge that brings public deletions and home paths" {
  _dotfiles_merge

  _run_pre_commit

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-commit refuses a protected deletion that the merge itself adds" {
  _dotfiles_merge
  git -C "$REPO" rm --quiet lib/mine.sh

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"1 protected file(s)"* ]]
  [[ "$output" == *"lib/mine.sh"* ]]
}

@test "pre-commit refuses a home path that the merge itself adds" {
  _dotfiles_merge
  printf 'export Q=%s\n' "$(_home_path new)" >> "$REPO/home/zshrc"
  git -C "$REPO" add -- home/zshrc

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"add a home path"* ]]
  [[ "$output" != *"export P="* ]]
}

@test "pre-commit refuses those merge changes when no remote holds the other side" {
  _dotfiles_merge
  git -C "$REPO" update-ref -d refs/remotes/origin/main

  _run_pre_commit

  [ "$status" -eq 1 ]
  [[ "$output" == *"file deletions staged"* ]]
}

# A push sends the stored objects, so the scans read those.

@test "pre-push scans the stored commit, not its replacement" {
  local clean
  printf 'zz-fixture-private\n' > "$REPO/own.txt"
  _commit "test: own line"
  clean="$(git -C "$REPO" commit-tree -p HEAD~1 -m "test: clean" 'HEAD~1^{tree}')"
  git -C "$REPO" replace HEAD "$clean"

  _push_topic

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"match the private-reference pattern"* ]]
}

@test "pre-push scans the stored history when a graft file names other parents" {
  printf 'zz-fixture-private\n' > "$REPO/own.txt"
  _commit "test: own line"
  git -C "$REPO" rm --quiet own.txt
  _commit "test: remove it"
  mkdir -p "$REPO/.git/info"
  printf '%s %s\n' "$(git -C "$REPO" rev-parse HEAD)" "$TOPIC_ON_ORIGIN" > "$REPO/.git/info/grafts"

  _push_topic

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"match the private-reference pattern"* ]]
}

@test "pre-commit scans the stored blob, not its replacement" {
  local stored clean
  _flagged B > "$REPO/own.txt"
  git -C "$REPO" add -- own.txt
  stored="$(git -C "$REPO" rev-parse :own.txt)"
  clean="$(printf 'clean\n' | git -C "$REPO" hash-object -w --stdin)"
  git -C "$REPO" replace "$stored" "$clean"

  _run_pre_commit

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"own.txt"* ]]
}

@test "pre-push allows a clean push from a shallow clone" {
  git clone --quiet --depth=1 --branch topic "file://$DEST" "$TEST_DIR/shallow"
  REPO="$TEST_DIR/shallow"
  git -C "$REPO" config user.name "Merge Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  printf 'clean\n' > "$REPO/more.txt"
  _commit "test: clean line"
  [ "$(git -C "$REPO" rev-parse --is-shallow-repository)" = true ]

  _push_topic

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# The scans read the stored text, whatever the Git config asks to print.

# A converter that prints the same clean line for every file.
_converter() {
  mkdir -p "$TEST_DIR/bin"
  printf '#!/bin/bash\necho clean\n' > "$TEST_DIR/bin/convert"
  chmod +x "$TEST_DIR/bin/convert"
  printf '%s\n' "$TEST_DIR/bin/convert"
}

_attribute() {
  mkdir -p "$REPO/.git/info"
  printf '%s\n' "$1" >> "$REPO/.git/info/attributes"
}

# A committed dotfiles layout, then a staged home path.
_staged_home_path() {
  mkdir -p "$REPO/bin" "$REPO/home"
  : > "$REPO/bin/dotfiles-doctor"
  printf 'plain\n' > "$REPO/home/zshrc"
  _commit "test: dotfiles layout"
  printf 'export P=%s\n' "$(_home_path new)" >> "$REPO/home/zshrc"
  git -C "$REPO" add -- home/zshrc
}

_assert_history_refusal() {
  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add lines, file names, or messages that match"* ]]
}

@test "pre-push reads the stored text of a file with a text converter" {
  printf 'zz-fixture-private\n' > "$REPO/own.txt"
  _commit "test: own line"
  git -C "$REPO" rm --quiet own.txt
  _commit "test: remove it"
  git -C "$REPO" config diff.convert.textconv "$(_converter)"
  _attribute '*.txt diff=convert'

  _push_topic

  _assert_history_refusal
}

@test "pre-push reads a commit message in its stored encoding" {
  git -C "$REPO" commit --quiet --allow-empty -m "test: zz-fixture-private"
  git -C "$REPO" config i18n.logOutputEncoding UTF-16

  _push_topic

  _assert_history_refusal
}

@test "pre-commit reads a home path through a text converter" {
  _staged_home_path
  git -C "$REPO" config diff.convert.textconv "$(_converter)"
  _attribute 'home/* diff=convert'

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add a home path"* ]]
}

@test "pre-commit reads a home path when an external diff is configured" {
  _staged_home_path
  git -C "$REPO" config diff.external "$(_converter)"

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add a home path"* ]]
}

@test "pre-commit reads a home path in a file marked as binary" {
  _staged_home_path
  _attribute 'home/* -diff'

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add a home path"* ]]
}

@test "pre-commit reads a home path when diff prefixes are configured" {
  _staged_home_path
  git -C "$REPO" config diff.mnemonicPrefix true

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add a home path"* ]]
}

@test "the hooks still allow a clean binary file and an LFS pointer" {
  mkdir -p "$REPO/bin" "$REPO/home"
  : > "$REPO/bin/dotfiles-doctor"
  printf 'data\0more\0\n' > "$REPO/home/icon.bin"
  printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%064d\nsize 12\n' 0 > "$REPO/home/large.lfs"
  git -C "$REPO" config diff.lfs.textconv "$(_converter)"
  _attribute '*.lfs diff=lfs'
  git -C "$REPO" add -- bin home

  _run_pre_commit
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  git -C "$REPO" commit --quiet -m "test: clean binary and pointer"
  _push_topic
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "pre-push reads the lines of a root commit when the config hides root diffs" {
  git -C "$REPO" checkout --quiet --orphan solo
  printf 'zz-fixture-private\n' > "$REPO/own.txt"
  _commit "test: root line"
  git -C "$REPO" rm --quiet own.txt
  _commit "test: remove it"
  git -C "$REPO" config log.showRoot false

  _push_topic "" "$ZERO_SHA"

  _assert_history_refusal
}

@test "pre-push reads header paths with its own prefixes" {
  mkdir -p "$REPO/tests"
  printf 'tests/*.txt\n' > "$REPO/.oss-readiness-allow"
  _commit "test: allow list"
  git -C "$REPO" push --quiet origin topic
  TOPIC_ON_ORIGIN="$(git -C "$REPO" rev-parse HEAD)"
  printf 'export P=%s/x\n' "$(_home_path new)" > "$REPO/own.txt"
  _commit "test: own line"
  git -C "$REPO" config diff.dstPrefix tests/

  _push_topic

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"private reference(s)"* ]]
}

@test "pre-push reads a file with a non-ASCII name at the pushed tip" {
  local name
  name="$(printf 'caf\303\251.txt')"
  printf 'zz-fixture-private\n' > "$REPO/$name"
  _commit "test: own line"

  _push_topic

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"file(s) in the push match"* ]]
  [[ "$output" == *"$name"* ]]
}

@test "pre-push reads a non-ASCII file name as it is stored" {
  local word
  word="$(printf 'zz-caf\303\251')"
  sed -i.bak "s/zz-fixture-private/zz-fixture-private|$word/" "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
  rm -f "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env.bak"
  printf 'clean\n' > "$REPO/$word.txt"
  _commit "test: own name"

  _push_topic

  _assert_history_refusal
}

@test "pre-commit reads a home path in a file with a non-ASCII name" {
  local name
  name="home/$(printf 'caf\303\251')"
  _staged_home_path
  git -C "$REPO" reset --quiet -- home/zshrc
  git -C "$REPO" checkout --quiet -- home/zshrc
  printf 'export P=%s\n' "$(_home_path new)" > "$REPO/$name"
  git -C "$REPO" add -- "$name"

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add a home path"* ]]
  [[ "$output" == *"$name"* ]]
}

@test "pre-commit reads a home path in a file whose name has a tab" {
  local name
  name="home/$(printf 'a\tb')"
  _staged_home_path
  git -C "$REPO" reset --quiet -- home/zshrc
  git -C "$REPO" checkout --quiet -- home/zshrc
  printf 'export P=%s\n' "$(_home_path new)" > "$REPO/$name"
  git -C "$REPO" add -- "$name"

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"add a home path"* ]]
}

@test "pre-commit names only the file for a home path in a binary file" {
  _staged_home_path
  git -C "$REPO" reset --quiet -- home/zshrc
  git -C "$REPO" checkout --quiet -- home/zshrc
  printf 'data\0\nexport P=%s\n' "$(_home_path new)" > "$REPO/home/blob.bin"
  git -C "$REPO" add -- home/blob.bin

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"home/blob.bin"* ]]
  [[ "$output" != *"$(_home_path new)"* ]]
}

# Puts an empty commit on HEAD whose header names encoding "$1", with message
# "$2" stored as given. The dates have no "+", which UTF-7 cannot convert.
_commit_with_encoding() {
  local commit
  commit="$(GIT_AUTHOR_DATE='1700000000 -0500' GIT_COMMITTER_DATE='1700000000 -0500' \
    git -C "$REPO" -c "i18n.commitEncoding=$1" commit-tree -p HEAD -m "$2" 'HEAD^{tree}')"
  git -C "$REPO" reset --quiet --soft "$commit"
}

@test "pre-push reads a commit message in the encoding its header names" {
  # "+AHo-" is the letter z in UTF-7.
  _commit_with_encoding UTF-7 'test: +AHo-z-fixture-private'

  _push_topic

  _assert_history_refusal
}

@test "pre-push reads a commit message as it is stored" {
  # IBM037 turns these ASCII bytes into other characters.
  _commit_with_encoding IBM037 'test: zz-fixture-private'

  _push_topic

  _assert_history_refusal
}

@test "pre-push reads the author email as it is stored" {
  GIT_AUTHOR_EMAIL=author@private.example _commit_with_encoding IBM037 'test: clean'

  _push_topic

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push reads author emails when the config sets an output encoding" {
  git -C "$REPO" commit --quiet --allow-empty -m "test: clean"
  git -C "$REPO" config i18n.logOutputEncoding UTF-16

  _push_topic

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# Merges, into topic, an annotated tag with message "$1" and tagger email "$2".
# The merge commit of a signed tag stores the tag in a "mergetag" header; the
# signature here is a made-up block.
_merge_signed_tag() {
  git -C "$REPO" checkout --quiet -b side
  git -C "$REPO" commit --quiet --allow-empty -m "test: side"
  printf '%s\n-----BEGIN PGP SIGNATURE-----\n\nbm90IGEgc2lnbmF0dXJl\n-----END PGP SIGNATURE-----\n' "$1" \
    > "$TEST_DIR/tag-message"
  GIT_COMMITTER_EMAIL="${2:-public@example.test}" \
    git -C "$REPO" tag -a --cleanup=verbatim -F "$TEST_DIR/tag-message" v1
  git -C "$REPO" checkout --quiet topic
  git -C "$REPO" merge --quiet --no-ff -m "merge: clean" v1
  [[ "$(git -C "$REPO" cat-file commit HEAD)" == *$'\nmergetag '* ]]
}

@test "pre-push reads the tag text that a merge commit stores" {
  _merge_signed_tag 'zz-fixture-private'

  _push_topic

  _assert_history_refusal
}

@test "pre-push reads the tagger email that a merge commit stores" {
  _merge_signed_tag 'clean' author@private.example

  _push_topic

  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-commit names only the file for a binary file whose name stays quoted" {
  local name
  name="home/$(printf 'a\tb').bin"
  _staged_home_path
  git -C "$REPO" reset --quiet -- home/zshrc
  git -C "$REPO" checkout --quiet -- home/zshrc
  printf 'data\0\nexport P=%s\n' "$(_home_path new)" > "$REPO/$name"
  git -C "$REPO" add -- "$name"

  _run_pre_commit

  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"(binary file)"* ]]
  [[ "$output" != *"$(_home_path new)"* ]]
}
