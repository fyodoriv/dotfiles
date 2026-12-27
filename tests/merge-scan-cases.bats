#!/usr/bin/env bats
# What the leak scan reads from a merge commit (#1430), and what it costs
# (#1445). The case tests hold for any way of planning the scan.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
PRE_PUSH="$REPO_ROOT/git-hooks/pre-push"
SCAN_LIB="${LEAK_MERGE_FIXTURE_LIB:-$REPO_ROOT/lib/oss-readiness.sh}"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  export GH_CONFIG_DIR="$TEST_DIR/gh-config" GIT_CONFIG_GLOBAL=/dev/null
  export GIT_ALLOW_PROTOCOL=file
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TEST_DIR/no-hooks"
  unset OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN OSS_READINESS_ALLOWED_ROOTS
  unset OSS_READINESS_SCAN_LIST OSS_READINESS_TRUSTED_TIPS OSS_READINESS_PLAN_DIR
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness" "$TEST_DIR/no-hooks" "$TEST_DIR/bin"
  cat > "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env" <<EOF
OSS_READINESS_INTERNAL_PATTERN='zz-fixture-private'
OSS_READINESS_PRIVATE_EMAIL_PATTERN='@private\.example$'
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
  run bash -c 'source "$1"; oss_readiness_commit_adds "$2" "$3" "$4"' \
    _ "$SCAN_LIB" "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "${1:-lines}"
}

@test "a merge scan reads a line that only the merge adds" {
  _start_merge
  printf 'a1\nmerge only\n' > "$REPO/a.txt"
  printf 'new\n' > "$REPO/fresh.txt"
  _commit "merge: side"

  _adds
  [ "$status" -eq 0 ]
  [[ "$output" == *$'+++ b/a.txt\n@@\n+merge only'* ]]
  [[ "$output" != *"+a1"* ]]
  [[ "$output" == *$'+++ b/fresh.txt\n@@\n+new'* ]]
  _adds names
  [ "$output" = "fresh.txt" ]
}

@test "a merge scan reads a conflict result that differs from both parents" {
  _start_merge
  _commit "merge: side"

  _adds
  [ "$status" -eq 0 ]
  [ "$output" = $'diff --git\n+++ b/conflict.txt\n@@\n+resolved' ]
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
  [[ "$output" == *$'+++ b/folder\n@@\n+now a file'* ]]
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
  [ "$output" = $'diff --git\n+++ b/a.txt\n@@\n+octopus only' ]
}

@test "a merge scan reads a file that only an untrusted parent holds" {
  _start_merge
  _commit "merge: side"
  : > "$TEST_DIR/scan-list"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  export OSS_READINESS_TRUSTED_TIPS="$(git -C "$REPO" rev-parse HEAD^1)"

  _adds
  [ "$status" -eq 0 ]
  [[ "$output" == *$'+++ b/taken.txt\n@@\n+from side'* ]]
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

@test "a merge scan reuses an existing plan without reading Git again" {
  _start_merge
  _commit "merge: side"
  run bash -c 'source "$1"
    oss_readiness_merge_plan "$2" "$3" "$4" || exit 2
    git() { return 128; }
    oss_readiness_merge_plan "$2" "$3" "$4"
  ' _ "$SCAN_LIB" "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$TEST_DIR/plan"
  [ "$status" -eq 0 ]
}

@test "a merge scan fails when its scan list cannot be read" {
  _start_merge
  _commit "merge: side"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/missing-list"
  _adds
  [ "$status" -eq 2 ]
}

@test "a merge scan fails when a claimed destination tip is unreadable" {
  _start_merge
  _commit "merge: side"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  : > "$OSS_READINESS_SCAN_LIST"
  export OSS_READINESS_TRUSTED_TIPS=1111111111111111111111111111111111111111
  _adds
  [ "$status" -eq 2 ]
}

@test "a merge scan reads all changed paths when no parent is known" {
  _start_merge
  printf 'merge only\n' > "$REPO/fresh.txt"
  _commit "merge: side"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  : > "$OSS_READINESS_SCAN_LIST"
  _adds
  [ "$status" -eq 0 ]
  [[ "$output" == *$'+++ b/fresh.txt\n@@\n+merge only'* ]]
  [[ "$output" == *$'+++ b/taken.txt\n@@\n+from side'* ]]
}

@test "a merge scan reports a matcher error" {
  _start_merge
  _commit "merge: side"
  printf '#!/bin/bash\n[ "$1" != -a ] || exit 2\nexec "%s" "$@"\n' "$(command -v grep)" > "$TEST_DIR/bin/grep"
  chmod +x "$TEST_DIR/bin/grep"
  PATH="$TEST_DIR/bin:$PATH" _adds
  [ "$status" -eq 2 ]
}

# Delete one selected statement from a scratch copy. Never patch the gate
# in the checkout. Every mutant must still parse before its fixture runs.
_write_mutation_fixture() {
  awk -v function_name="$1" -v occurrence="$2" -v target="$3" '
    index($0, function_name "() {") == 1 { inside = 1 }
    /^}/ && inside { inside = 0 }
    {
      statement = $0
      sub(/^[[:space:]]+/, "", statement)
      if (inside && statement == target && ++matched == occurrence) {
        removed = 1
        next
      }
      print
    }
    END { if (!removed) exit 2 }
  ' "$SCAN_LIB"
}

@test "merge scan cases detect at least nine of ten removed safety statements" {
  local func occurrence statement fixture detected=0 total=0 mutant="$TEST_DIR/mutant.sh"
  while IFS=$'\t' read -r func occurrence statement fixture; do
    total=$((total + 1))
    _write_mutation_fixture "$func" "$occurrence" "$statement" > "$mutant"
    bash -n "$mutant"
    run env LEAK_MERGE_FIXTURE_LIB="$mutant" bats --tap --filter "^$fixture$" "$BATS_TEST_FILENAME"
    case "$status" in
      0) printf 'survived: %s/%s (%s)\n' "$func" "$occurrence" "$fixture" ;;
      1)
        [[ "$output" == *"not ok 1 $fixture"* ]] || { echo "$output"; return 1; }
        detected=$((detected + 1))
        ;;
      *) echo "$output"; return 1 ;;
    esac
  done <<'MUTATIONS'
oss_readiness_merge_plan	1	[ ! -f "$out" ] || return 0	a merge scan reuses an existing plan without reading Git again
oss_readiness_merge_plan	1	[ "$status" -le 1 ] || return 2	a merge scan fails when its scan list cannot be read
oss_readiness_merge_plan	1	[ "$status" -eq 0 ] || return 2	a merge scan fails when a claimed destination tip is unreadable
oss_readiness_merge_plan	1	[ "$status" -eq 0 ] || known=0	a merge scan reads a file that only an untrusted parent holds
oss_readiness_merge_plan	1	[ "${#refs[@]}" -gt 0 ] || refs=("${parents[@]}")	a merge scan reads all changed paths when no parent is known
oss_readiness_merge_plan	1	[ "${#known_parents[@]}" -eq 0 ] || [ "${hits[$path]}" = "$every" ] || continue	a merge scan skips a file taken unchanged from one parent
oss_readiness_merge_plan	1	[ "$kind" = A ] || held[$path]=1	a merge scan reads a line that only the merge adds
oss_readiness_merge_plan	1	case "$old_mode" in 100* | 120000) bases[$path]+=" $old_sha" ;; esac	a merge scan reads a line that only the merge adds
oss_readiness_merge_plan	1	[ "${#known_parents[@]}" -eq 0 ] || held[$dir]=1	a merge scan reads nothing for deleted files, and a folder turned file is not a new name
oss_readiness_lines_not_in	1	[ "$status" -le 1 ] || return 2	a merge scan reports a matcher error
MUTATIONS
  printf '# Mutation checks: %d of %d detected\n' "$detected" "$total" >&3
  [ "$total" -eq 10 ]
  [ "$detected" -ge 9 ]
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

@test "a merge scan trusts a parent that only the last of many tips reaches" {
  _start_merge
  _commit "merge: side"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  : > "$OSS_READINESS_SCAN_LIST"
  export OSS_READINESS_TRUSTED_TIPS="$(git -C "$REPO" rev-parse HEAD^1~1) $(git -C "$REPO" rev-parse side)"

  _adds names
  [ "$status" -eq 0 ]
  # "side" is trusted, so its own file is public. main's commit is not.
  [[ "$output" != *"taken.txt"* ]]
}

@test "a merge scan fails when one tip is unreadable among tips that reach the parent" {
  _start_merge
  _commit "merge: side"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  : > "$OSS_READINESS_SCAN_LIST"
  export OSS_READINESS_TRUSTED_TIPS="$(git -C "$REPO" rev-parse HEAD) 1111111111111111111111111111111111111111"

  _adds
  [ "$status" -eq 2 ]
}

@test "a merge scan fails when the ancestry call fails" {
  _start_merge
  _commit "merge: side"
  export OSS_READINESS_SCAN_LIST="$TEST_DIR/scan-list"
  : > "$OSS_READINESS_SCAN_LIST"
  export OSS_READINESS_TRUSTED_TIPS="$(git -C "$REPO" rev-parse HEAD^1)"
  printf '#!/bin/bash\n[[ " $* " != *" --stdin "* && " $* " != *" merge-base "* ]] || exit 128\nexec "%s" "$@"\n' \
    "$(command -v git)" > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"

  PATH="$TEST_DIR/bin:$PATH" _adds

  [ "$status" -eq 2 ]
}

# A repository with many remote branches must not cost one call for each (#1584).
@test "pre-push asks about ancestry once for each merge parent with 300 remote branches" {
  local dest="$TEST_DIR/dest.git" round base n calls
  git init --quiet --bare --initial-branch=main "$dest"
  git -C "$REPO" remote add origin "$dest"
  git -C "$REPO" push --quiet origin main
  base="$(git -C "$REPO" rev-parse HEAD)"
  # The names sort before "main", and HEAD, which the destination lists first,
  # is one of them: the only head that reaches a merged commit is the last one.
  for ((n = 1; n <= 300; n++)); do
    printf 'create refs/heads/a-%s %s\n' "$n" "$base"
  done | git -C "$dest" update-ref --stdin
  git -C "$dest" symbolic-ref HEAD refs/heads/a-1

  git -C "$REPO" checkout --quiet -b topic
  printf 'topic\n' > "$REPO/topic.txt"
  _commit "feat: topic"
  for round in 1 2 3; do
    git -C "$REPO" checkout --quiet main
    printf 'round %s\n' "$round" > "$REPO/round-$round.txt"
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
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" 0000000000000000000000000000000000000000 \
    "$TEST_DIR/bin" "$PRE_PUSH" "$dest" 3>&-

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  calls="$(grep -cE -- ' merge-base | rev-list --max-count=1 .*--stdin' "$TEST_DIR/git-calls")"
  echo "ancestry calls: $calls"
  [ "$calls" -ge 1 ]
  [ "$calls" -le 3 ]
}

# Each destination head must not cost a Git call for each matching file (#1586).
@test "pre-push reads a matching public file with at most 5 git calls and 300 remote branches" {
  local dest="$TEST_DIR/dest.git" base n file calls plain=0 matching=0
  git init --quiet --bare --initial-branch=main "$dest"
  git -C "$REPO" remote add origin "$dest"
  printf 'zz-fixture-private\n' > "$REPO/public.txt"
  _commit "test: a matching line that is public already"
  git -C "$REPO" push --quiet origin main
  base="$(git -C "$REPO" rev-parse HEAD)"
  for ((n = 1; n <= 300; n++)); do
    printf 'create refs/heads/a-%s %s\n' "$n" "$base"
  done | git -C "$dest" update-ref --stdin
  printf '#!/bin/bash\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$TEST_DIR/git-calls" "$(command -v git)" \
    > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"

  # The same push for a file without a match and for one with a match: the
  # difference is what the match costs.
  for file in a.txt public.txt; do
    git -C "$REPO" checkout --quiet main
    git -C "$REPO" checkout --quiet -b "topic-$file"
    printf 'clean addition\n' >> "$REPO/$file"
    _commit "feat: add a clean line"
    : > "$TEST_DIR/git-calls"
    run bash -c 'cd "$1" && printf "refs/heads/topic %s refs/heads/topic %s\n" "$2" "$3" |
      PATH="$4:$PATH" "$5" origin "$6"' \
      _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" 0000000000000000000000000000000000000000 \
      "$TEST_DIR/bin" "$PRE_PUSH" "$dest" 3>&-
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    calls="$(wc -l < "$TEST_DIR/git-calls")"
    if [ "$file" = a.txt ]; then plain=$((calls)); else matching=$((calls)); fi
  done

  echo "git calls for the match: $((matching - plain))"
  [ "$plain" -gt 0 ]
  [ "$((matching - plain))" -ge 1 ]
  [ "$((matching - plain))" -le 5 ]
}

# Runs oss_readiness_new_lines for path "$1" with the revisions that follow.
_new_lines() {
  run bash -c 'source "$1"; shift; oss_readiness_new_lines "$@"' \
    _ "$SCAN_LIB" "$REPO" "$1" "$TEST_DIR/content" "${@:2}"
}

@test "new lines skip what any revision holds in the path, also without a final newline" {
  local first
  printf 'first' > "$REPO/spaced name.txt"
  _commit "test: first version"
  first="$(git -C "$REPO" rev-parse HEAD)"
  printf 'second\n' > "$REPO/spaced name.txt"
  _commit "test: second version"
  printf 'first\nsecond\nthird\n' > "$TEST_DIR/content"

  _new_lines "spaced name.txt" "$first" HEAD HEAD "$first~1"

  [ "$status" -eq 0 ]
  [ "$output" = third ]
}

@test "new lines are all lines when no revision has a file in the path" {
  # The content holds the bytes of the folder's own tree.
  { git -C "$REPO" cat-file tree HEAD:folder; printf '\nfresh\n'; } > "$TEST_DIR/content"

  run bash -c 'source "$1"; oss_readiness_new_lines "$2" folder "$3" HEAD > "$4"' \
    _ "$SCAN_LIB" "$REPO" "$TEST_DIR/content" "$TEST_DIR/new"

  [ "$status" -eq 0 ]
  cmp "$TEST_DIR/content" "$TEST_DIR/new"
}

@test "new lines treat unusual path names as new lines" {
  local name
  local -a names=($'two\nparts' $'ends\r' notes-gabcdef12)
  for name in "${names[@]}" ends; do printf 'a1\n' > "$REPO/$name"; done
  _commit "test: unusual names"
  printf 'a1\n' > "$TEST_DIR/content"

  for name in "${names[@]}"; do
    _new_lines "$name" HEAD

    [ "$status" -eq 0 ]
    [ "$output" = a1 ] || { printf 'skipped lines for %q\n' "$name"; return 1; }
  done
}

@test "new lines fail when a revision cannot be read" {
  printf 'a1\n' > "$TEST_DIR/content"

  _new_lines a.txt HEAD 1111111111111111111111111111111111111111

  [ "$status" -eq 2 ]
}

@test "new lines fail when a git call fails" {
  local option
  printf 'a1\n' > "$TEST_DIR/content"
  for option in --batch-check '--batch=%(rest)'; do
    printf '#!/bin/bash\nfor arg; do [ "$arg" != "%s" ] || exit 128; done\nexec "%s" "$@"\n' \
      "$option" "$(command -v git)" > "$TEST_DIR/bin/git"
    chmod +x "$TEST_DIR/bin/git"

    PATH="$TEST_DIR/bin:$PATH" _new_lines a.txt HEAD

    [ "$status" -eq 2 ] || { echo "$option: $status $output"; return 1; }
  done
}

@test "new lines fail when a blob cannot be read" {
  printf 'a1\n' > "$TEST_DIR/content"

  run bash -c 'source "$1"; oss_readiness_lines_not_in "$2" "$3" 1111111111111111111111111111111111111111' \
    _ "$SCAN_LIB" "$REPO" "$TEST_DIR/content"

  [ "$status" -eq 2 ]
}

_push_fixture() {
  local remote="$1" old="${2:-0000000000000000000000000000000000000000}"
  run bash -c 'cd "$1" && printf "refs/heads/main %s refs/heads/topic %s\n" "$2" "$3" |
    "$4" public "$5"' _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$old" "$PRE_PUSH" "$remote"
}

_private_commit() {
  printf 'zz-fixture-private\n' > "$REPO/fixture.txt"
  _commit "test: add private fixture"
}

_assert_private_refusal() {
  [ "$status" -eq 1 ]
  [[ "$output" == *'match the private-reference pattern'* || "$output" == *'match the private pattern'* ]]
  [[ "$output" != *zz-fixture-private* ]]
}

@test "pre-push scans private text when the destination query fails or returns no heads" {
  _private_commit
  _push_fixture "$TEST_DIR/missing.git"
  _assert_private_refusal

  git init --quiet --bare "$TEST_DIR/empty.git"
  _push_fixture "$TEST_DIR/empty.git"
  _assert_private_refusal
}

@test "pre-push scans private text when the destination names an unfetched commit" {
  local other="$TEST_DIR/other" dest="$TEST_DIR/other.git"
  _private_commit
  git init --quiet --initial-branch=main "$other"
  git -C "$other" -c user.name=Fixture -c user.email=fixture@example.test \
    commit -q --allow-empty -m 'test: other fixture root'
  git init --quiet --bare --initial-branch=main "$dest"
  git -C "$other" push --quiet "$dest" main

  _push_fixture "$dest" "$(git -C "$other" rev-parse HEAD)"
  _assert_private_refusal
}

@test "pre-push scans private text held only by a local tracking ref" {
  _private_commit
  git -C "$REPO" update-ref refs/remotes/public/stale HEAD
  git init --quiet --bare "$TEST_DIR/public.git"

  _push_fixture "$TEST_DIR/public.git"
  _assert_private_refusal
}

@test "pre-push does not trust a private remote when the public remote lacks the commit" {
  local public="$TEST_DIR/public.git" private="$TEST_DIR/private.git"
  local public_url="https://github.com/fyodoriv/dotfiles.git"
  git init --quiet --bare "$public"
  git init --quiet --bare "$private"
  git -C "$REPO" config "url.file://$public.insteadOf" "$public_url"
  git -C "$REPO" remote add public "$public_url"
  git -C "$REPO" remote add private "$private"
  _private_commit
  git -C "$REPO" push --quiet private main

  _push_fixture "$public_url"
  _assert_private_refusal
}

@test "pre-push scans private text added with a rename or a mode change" {
  local base
  seq 1 25 > "$REPO/a.txt"
  _commit "test: expand rename fixture"
  base="$(git -C "$REPO" rev-parse HEAD)"
  git -C "$REPO" mv a.txt renamed.txt
  printf 'zz-fixture-private\n' >> "$REPO/renamed.txt"
  _commit "test: rename fixture"
  [[ "$(git -C "$REPO" diff-tree --no-commit-id -r -M --name-status HEAD)" == R*$'\ta.txt\trenamed.txt' ]]
  _push_fixture "$TEST_DIR/unused.git" "$base"
  _assert_private_refusal

  base="$(git -C "$REPO" rev-parse HEAD)"
  chmod +x "$REPO/conflict.txt"
  printf 'zz-fixture-private\n' >> "$REPO/conflict.txt"
  _commit "test: change fixture mode"
  [[ "$(git -C "$REPO" ls-tree HEAD conflict.txt)" == '100755 '* ]]
  _push_fixture "$TEST_DIR/unused.git" "$base"
  _assert_private_refusal
}

@test "pre-push scans a private line that starts with a tab" {
  local base
  base="$(git -C "$REPO" rev-parse HEAD)"
  printf '\tzz-fixture-private\n' > "$REPO/tab.txt"
  _commit "test: add tab-prefixed fixture"

  _push_fixture "$TEST_DIR/unused.git" "$base"
  _assert_private_refusal
}

@test "pre-push scans private text in a shallow clone" {
  _private_commit
  git clone --quiet --depth=1 "file://$REPO" "$TEST_DIR/shallow"
  REPO="$TEST_DIR/shallow"
  [ "$(git -C "$REPO" rev-parse --is-shallow-repository)" = true ]

  _push_fixture "$TEST_DIR/missing.git"
  _assert_private_refusal
}

@test "pre-push scans binary files at the tip and in removed history" {
  local base
  base="$(git -C "$REPO" rev-parse HEAD)"
  printf 'data\0zz-fixture-private\n' > "$REPO/fixture.bin"
  _commit "test: add binary fixture"
  _push_fixture "$TEST_DIR/unused.git" "$base"
  _assert_private_refusal

  git -C "$REPO" rm --quiet fixture.bin
  _commit "test: remove binary fixture"
  _push_fixture "$TEST_DIR/unused.git" "$base"
  _assert_private_refusal
}

@test "pre-push scans binary files when there are no new commits to scan" {
  local dest="$TEST_DIR/known.git"
  printf 'data\0zz-fixture-private\n' > "$REPO/fixture.bin"
  _commit "test: add binary fixture"
  git init --quiet --bare --initial-branch=main "$dest"
  # Only a second branch holds the file; the default branch does not.
  git -C "$REPO" push --quiet "$dest" HEAD~1:refs/heads/main HEAD:refs/heads/side

  _push_fixture "$dest"
  _assert_private_refusal
  [[ "$output" == *'file(s) in the push match the private-reference pattern'* ]]
  [[ "$output" != *'commit(s) in the push'* ]]
}

@test "pre-push checks removed history when a line starts with two plus signs and a space" {
  local base
  base="$(git -C "$REPO" rev-parse HEAD)"
  printf '++ zz-fixture-private\n' > "$REPO/fixture.txt"
  _commit "test: add fixture line"
  git -C "$REPO" rm --quiet fixture.txt
  _commit "test: remove fixture line"

  _push_fixture "$TEST_DIR/unused.git" "$base"
  _assert_private_refusal
  [[ "$output" == *'commit(s) in the push add lines'* ]]
}
