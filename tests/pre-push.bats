#!/usr/bin/env bats
# Tests for pre-push hook delegation.

load test_helper

HOOK="$BATS_TEST_DIRNAME/../git-hooks/pre-push"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness"
  PATTERN_FILE="$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
  PRIVATE_ENV_FILE="$TEST_DIR/private-email.env"
  EMPTY_ENV_FILE="$TEST_DIR/empty.env"
  MIN_VERSION="$(cat "$BATS_TEST_DIRNAME/../config/oss-readiness-min-version")"
  # Owner-public pushes need both patterns and a current version.
  # Fixture terms are fake.
  EMAIL_PATTERN='@private\.example$'
  INTERNAL_ONLY_ENV="OSS_READINESS_INTERNAL_PATTERN='zz-fixture-never-matches'
OSS_READINESS_PATTERN_VERSION=$MIN_VERSION"
  ARMED_ENV="$INTERNAL_ONLY_ENV
OSS_READINESS_PRIVATE_EMAIL_PATTERN='$EMAIL_PATTERN'"
  printf '%s\n' "$ARMED_ENV" > "$PRIVATE_ENV_FILE"
  : > "$EMPTY_ENV_FILE"
  # Keep the runner's gh hosts out of the marker scan.
  export GH_CONFIG_DIR="$TEST_DIR/gh-config"
  # The hook asks the destination for its heads. No test may reach a network.
  export GIT_ALLOW_PROTOCOL=file
}

teardown() {
  rm -rf "$TEST_DIR"
}

_make_repo() {
  local repo="$1" email="$2"
  mkdir -p "$TEST_DIR/no-hooks"
  git init --quiet "$repo"
  git -C "$repo" config core.hooksPath "$TEST_DIR/no-hooks"
  git -C "$repo" config commit.gpgsign false
  git -C "$repo" config user.name "Privacy Test"
  git -C "$repo" config user.email "$email"
  printf 'fixture\n' > "$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" commit --quiet -m "test: fixture"
}

_run_pre_push() {
  local repo="$1" remote_name="$2" remote_url="$3"
  local sha
  sha="$(git -C "$repo" rev-parse HEAD)"
  cp "$PRIVATE_ENV_FILE" "$PATTERN_FILE"
  bash -c 'cd "$1" && "$2" "$3" "$4" <<EOF
refs/heads/main $5 refs/heads/main 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$remote_name" "$remote_url" "$sha"
}

@test "pre-push delegates to the repo's own .git/hooks/pre-push" {
  local repo="$TEST_DIR/repo"
  git init --quiet "$repo"
  cat > "$repo/.git/hooks/pre-push" <<'SCRIPT'
#!/bin/bash
echo "repo-local pre-push ran remote=$1 url=$2" >&2
exit 44
SCRIPT
  chmod +x "$repo/.git/hooks/pre-push"

  run bash -c 'cd "$1" && "$2" origin git@example.com:repo.git' _ "$repo" "$HOOK"
  [ "$status" -ne 0 ]
  [[ "$output" == *"repo-local pre-push ran remote=origin url=git@example.com:repo.git"* ]]
}

@test "pre-push succeeds when repo has no local hook" {
  local repo="$TEST_DIR/no-hook"
  git init --quiet "$repo"

  run bash -c 'cd "$1" && "$2" origin git@example.com:repo.git' _ "$repo" "$HOOK"
  [ "$status" -eq 0 ]
}

@test "pre-push gate passes a dotfiles-shaped repo with no private env" {
  local repo="$TEST_DIR/dotfiles-shaped"
  _make_repo "$repo" "public@example.test"
  mkdir -p "$repo/lib"
  : > "$repo/lib/oss-readiness.sh"
  local sha
  sha="$(git -C "$repo" rev-parse HEAD)"

  run env -u OSS_READINESS_INTERNAL_PATTERN -u OSS_READINESS_PRIVATE_EMAIL_PATTERN bash -c 'cd "$1" && "$2" origin git@example.com:repo.git <<EOF
refs/heads/main $3 refs/heads/main 0000000000000000000000000000000000000000
EOF' _ "$repo" "$HOOK" "$sha"
  [ "$status" -eq 0 ]
}

@test "pre-push permits a public identity to the GitHub.com origin" {
  local repo="$TEST_DIR/agentbrew"
  _make_repo "$repo" "public@example.test"

  run _run_pre_push "$repo" origin "https://github.com/fyodoriv/agentbrew.git"

  [ "$status" -eq 0 ]
}

@test "pre-push blocks a private identity to the GitHub.com origin (HTTPS)" {
  local repo="$TEST_DIR/agentbrew"
  _make_repo "$repo" "author@private.example"

  run _run_pre_push "$repo" origin "https://github.com/fyodoriv/agentbrew.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push blocks a private identity to the GitHub.com origin (SSH)" {
  local repo="$TEST_DIR/dotfiles"
  _make_repo "$repo" "author@private.example"

  run _run_pre_push "$repo" origin "git@github.com:fyodoriv/dotfiles.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push blocks a mixed-case private email" {
  local repo="$TEST_DIR/dotfiles"
  _make_repo "$repo" 'fixture@Private.Example'

  run _run_pre_push "$repo" origin 'git@github.com:fyodoriv/dotfiles.git'
  [ "$status" -eq 1 ]
  [[ "$output" == *'Private author or committer emails'* ]]
}

@test "pre-push does not print the email it blocks" {
  local repo="$TEST_DIR/dotfiles" email='fixture@private.example'
  _make_repo "$repo" "$email"

  run _run_pre_push "$repo" origin 'git@github.com:fyodoriv/dotfiles.git'
  [ "$status" -eq 1 ]
  [[ "$output" == *'Private author or committer emails'* ]]
  [[ "$output" != *"$email"* ]]
}

_one_private_commit_identity() {
  local role="$1" repo="$TEST_DIR/dotfiles" public='public@example.test'
  local private='fixture@private.example' author="$public" committer="$public" short
  _make_repo "$repo" "$public"
  if [ "$role" = author ]; then author="$private"; else committer="$private"; fi
  GIT_AUTHOR_EMAIL="$author" GIT_COMMITTER_EMAIL="$committer" \
    git -C "$repo" commit --quiet --allow-empty -m 'test: identity fixture'
  short="$(git -C "$repo" rev-parse --short HEAD)"

  if [ -n "${FIXTURE_DROP_EMAIL_FIELD:-}" ]; then
    export FIXTURE_REAL_GIT
    FIXTURE_REAL_GIT="$(command -v git)"
    mkdir -p "$TEST_DIR/git-bin"
    cat > "$TEST_DIR/git-bin/git" <<'SH'
#!/bin/bash
args=("$@")
# The hook also reads the stored lines: drop the same field there.
if [[ " $* " == *" cat-file --batch " ]]; then
  "$FIXTURE_REAL_GIT" "$@" | LC_ALL=C sed "/^$FIXTURE_DROP_EMAIL_FIELD /d"
  exit
fi
separator='%n'
for i in "${!args[@]}"; do
  case "${args[$i]}" in
    --format=%ae*%n%ce*)
      format="${args[$i]#--format=}"
      if [ "$FIXTURE_DROP_EMAIL_FIELD" = author ]; then
        args[$i]="--format=${format#*"$separator"}"
      else
        args[$i]="--format=${format%%"$separator"*}"
      fi
      : > "$FIXTURE_MUTATION_HIT"
      ;;
  esac
done
exec "$FIXTURE_REAL_GIT" "${args[@]}"
SH
    chmod +x "$TEST_DIR/git-bin/git"
    export PATH="$TEST_DIR/git-bin:$PATH"
  fi

  run _run_pre_push "$repo" origin 'git@github.com:fyodoriv/dotfiles.git'
  [ "$status" -eq 1 ] || { printf 'Expected exit 1, got %s.\n' "$status"; return 1; }
  [[ "$output" == *"   $short"* ]]
  [[ "$output" != *"$private"* ]]
}

@test "pre-push reports the commit for a private author only" {
  _one_private_commit_identity author
}

@test "pre-push reports the commit for a private committer only" {
  _one_private_commit_identity committer
}

@test "the private identity fixtures catch each removed git log field" {
  local role hit
  for role in author committer; do
    hit="$TEST_DIR/mutated-$role"
    run env FIXTURE_DROP_EMAIL_FIELD="$role" FIXTURE_MUTATION_HIT="$hit" bats --tap \
      --filter "^pre-push reports the commit for a private $role only$" "$BATS_TEST_FILENAME"
    [ "$status" -eq 1 ]
    [ -e "$hit" ]
    [[ "$output" == *"not ok 1 pre-push reports the commit for a private $role only"* ]]
    [[ "$output" == *'Expected exit 1, got 0.'* ]]
    printf '# Removing the %s field made its fixture fail\n' "$role" >&3
  done
}

@test "pre-push gates every remote name that points at the GitHub.com repo" {
  local repo="$TEST_DIR/agentbrew"
  _make_repo "$repo" "author@private.example"

  run _run_pre_push "$repo" upstream "git@github.com:fyodoriv/agentbrew.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push defers for unrelated repositories" {
  local repo="$TEST_DIR/other"
  _make_repo "$repo" "author@private.example"

  run _run_pre_push "$repo" origin "git@github.com:someone/other.git"

  [ "$status" -eq 0 ]
}

@test "pre-push blocks an owner push when the file omits the private email pattern" {
  local repo="$TEST_DIR/agentbrew"
  _make_repo "$repo" "author@private.example"
  local sha
  sha="$(git -C "$repo" rev-parse HEAD)"
  printf '%s\n' "$INTERNAL_ONLY_ENV" > "$PATTERN_FILE"

  run env -u OSS_READINESS_PRIVATE_EMAIL_PATTERN bash -c 'cd "$1" && "$2" "$3" "$4" <<EOF
refs/heads/main $5 refs/heads/main 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" origin "https://github.com/fyodoriv/agentbrew.git" "$sha"

  [ "$status" -eq 1 ]
  [[ "$output" == *"has no OSS_READINESS_PRIVATE_EMAIL_PATTERN"* ]]
  [[ "$output" != *"author@private.example"* ]]
}

# ── Private-reference content gate ─────────────────────────────────────

_pattern_env() {
  printf "OSS_READINESS_INTERNAL_PATTERN='%s'\nOSS_READINESS_PRIVATE_EMAIL_PATTERN='%s'\nOSS_READINESS_PATTERN_VERSION=%s\n" \
    "$1" "$EMAIL_PATTERN" "$MIN_VERSION" > "$PATTERN_FILE"
}

_push_range() {
  # $1 repo, $2 remote name, $3 local sha, $4 remote sha
  run bash -c 'cd "$1" && "$2" "$3" "$4" <<EOF
refs/heads/topic $5 refs/heads/topic $6
EOF
' _ "$1" "$HOOK" "$2" "https://github.com/fyodoriv/dotfiles.git" "$3" "$4"
}

# Makes "$1"'s HEAD the main branch of a local stand-in for the GitHub.com URL
# that _push_range pushes to.
_destination_has() {
  local dest="$TEST_DIR/dest.git"
  git init --quiet --bare --initial-branch=main "$dest"
  git -C "$1" push --quiet "$dest" HEAD:refs/heads/main
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0="url.$dest.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/fyodoriv/dotfiles.git"
}

# Like _destination_has, but "$1"'s HEAD is only a second branch there: the
# default branch stays at the first commit.
_destination_has_side() {
  _destination_has "$1"
  git -C "$TEST_DIR/dest.git" update-ref refs/heads/side refs/heads/main
  git -C "$TEST_DIR/dest.git" update-ref refs/heads/main "$(git -C "$1" rev-list --max-parents=0 HEAD)"
}

_commit_file() {
  # $1 repo, $2 file, $3 content
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit --quiet -m "docs: add $2"
}

_history_pipe_case() {
  local case_id="$1" producer="$2" should_block="$3"
  local repo="$TEST_DIR/history-$case_id" base planted bytes tip_status i name
  local pattern="zz-history-fixture-match" marker="zz-history-fixture-clean"
  [ "$should_block" -eq 0 ] || marker="$pattern"
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  case "$producer" in
    lines)
      awk -v marker="$marker" 'BEGIN { print marker; for (i=0; i<65536; i++) printf "%063d\n", 0 }' > "$repo/stream.txt"
      git -C "$repo" add stream.txt
      git -C "$repo" commit --quiet -m "docs: synthetic stream"
      planted="$(git -C "$repo" rev-parse HEAD)"
      bytes="$(git -C "$repo" show --format= --no-color --no-ext-diff -m "$planted" | wc -c)"
      _commit_file "$repo" stream.txt "clean"
      ;;
    names)
      : > "$repo/0000-$marker"
      for ((i=1; i<4096; i++)); do
        printf -v name '%04d-%0115d' "$i" 0
        : > "$repo/$name"
      done
      git -C "$repo" add --all
      git -C "$repo" commit --quiet -m "docs: synthetic names"
      planted="$(git -C "$repo" rev-parse HEAD)"
      bytes="$(git -C "$repo" show --format= --name-only --diff-filter=ACR -m "$planted" | wc -c)"
      git -C "$repo" rm --quiet -- ':(glob)[0-9][0-9][0-9][0-9]-*'
      git -C "$repo" commit --quiet -m "docs: remove synthetic names"
      ;;
    message)
      printf 'clean first\n' > "$repo/stream.txt"
      git -C "$repo" add stream.txt
      awk -v marker="$marker" 'BEGIN { print "docs: synthetic message\n"; print marker; for (i=0; i<65536; i++) printf "%063d\n", 0 }' > "$TEST_DIR/message"
      git -C "$repo" commit --quiet -F "$TEST_DIR/message"
      planted="$(git -C "$repo" rev-parse HEAD)"
      bytes="$(git -C "$repo" log -1 --format=%B "$planted" | wc -c)"
      _commit_file "$repo" stream.txt "clean final"
      ;;
    *) printf '%s: invalid fixture producer\n' "$case_id"; return 1 ;;
  esac
  [ "$bytes" -gt 262144 ] || {
    printf '%s: fixture producer below registered size\n' "$case_id"
    return 1
  }
  if git -C "$repo" grep -I -F -q -- "$pattern" HEAD --; then
    printf '%s: fixture tip is not clean\n' "$case_id"
    return 1
  else
    tip_status=$?
    [ "$tip_status" -eq 1 ] || {
      printf '%s: fixture tip inspection failed\n' "$case_id"
      return 1
    }
  fi
  _pattern_env "$pattern"
  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"
  if [ "$should_block" -eq 1 ]; then
    [ "$status" -ne 0 ] || {
      printf '%s: expected history refusal; received exit 0\n' "$case_id"
      return 1
    }
    [[ "$output" == *"commit(s) in the push add lines"* ]] || {
      printf '%s: expected history diagnostic absent\n' "$case_id"
      return 1
    }
  else
    [ "$status" -eq 0 ] || {
      printf '%s: clean control refused with exit %s\n' "$case_id" "$status"
      return 1
    }
  fi
  [[ "$output" != *"$pattern"* ]] || {
    printf '%s: synthetic marker disclosure\n' "$case_id"
    return 1
  }
}

@test "pre-push history pipe H01: large added lines refuse" {
  _history_pipe_case H01 lines 1
}

@test "pre-push history pipe H02: large changed-name list refuses" {
  _history_pipe_case H02 names 1
}

@test "pre-push history pipe H03: large commit message refuses" {
  _history_pipe_case H03 message 1
}

@test "pre-push history pipe H04: large clean added lines pass" {
  _history_pipe_case H04 lines 0
}

@test "pre-push history pipe H05: large clean changed-name list passes" {
  _history_pipe_case H05 names 0
}

@test "pre-push history pipe H06: large clean commit message passes" {
  _history_pipe_case H06 message 0
}

@test "pre-push rejects an invalid private pattern without printing it" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "plain text"
  _pattern_env 'zorbcorp|(unclosed'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 1 ]
  [[ "$output" == *"the private pattern does not compile"* ]]
  [[ "$output" != *zorbcorp* && "$output" != *unclosed* ]]
}

@test "pre-push blocks when the generic marker scan fails" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "plain text"
  _pattern_env 'fixture-marker'
  export FIXTURE_AWK
  FIXTURE_AWK="$(command -v awk)"
  cat > "$TEST_DIR/awk" <<'SH'
#!/bin/bash
for arg in "$@"; do
  case "$arg" in */private-ref-markers.awk) echo "synthetic matcher diagnostic" >&2; exit 2 ;; esac
done
exec "$FIXTURE_AWK" "$@"
SH
  chmod +x "$TEST_DIR/awk"
  PATH="$TEST_DIR:$PATH" _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* && "$output" != *"synthetic matcher diagnostic"* ]]
}

@test "pre-push stops on file read and grep errors after validation" {
  local repo="$TEST_DIR/repo" base tip
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "plain text"
  tip="$(git -C "$repo" rev-parse HEAD)"
  _pattern_env 'zz-scan-fixture'
  mkdir "$TEST_DIR/bin"
  export FIXTURE_GIT FIXTURE_GREP
  FIXTURE_GIT="$(command -v git)"
  FIXTURE_GREP="$(command -v grep)"
  export PATH="$TEST_DIR/bin:$PATH"
  local call
  for call in diff-tree ls-tree 'cat-file --batch=%(objectname)'; do
    printf '#!/bin/bash\nif [[ " $* " == *" %s "* ]]; then echo zz-scan-fixture >&2; exit 2; fi\nexec "$FIXTURE_GIT" "$@"\n' \
      "$call" > "$TEST_DIR/bin/git"
    chmod +x "$TEST_DIR/bin/git"
    _push_range "$repo" origin "$tip" "$base"
    [ "$status" -eq 1 ] || { echo "$call: $status $output"; return 1; }
    [[ "$output" == *"private pattern scan failed"* && "$output" != *zz-scan-fixture* ]]
  done
  rm "$TEST_DIR/bin/git"

  # Every match reads the file that private_pattern_match writes.
  cat > "$TEST_DIR/bin/grep" <<'SH'
#!/bin/bash
if [ "$1" = -aiE ] && [[ "${@: -1}" == */match ]] &&
  "$FIXTURE_GREP" -a "${FIXTURE_FAIL_ON:-}" "${@: -1}" >/dev/null; then
  echo "zz-scan-fixture" >&2
  exit 2
fi
exec "$FIXTURE_GREP" "$@"
SH
  chmod +x "$TEST_DIR/bin/grep"
  _push_range "$repo" origin "$tip" "$base"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* && "$output" != *zz-scan-fixture* ]]

  # Only the history holds the word now: the file scan passes, then 1b fails.
  _commit_file "$repo" notes.md "zz-scan-fixture"
  _commit_file "$repo" notes.md "plain text again"
  tip="$(git -C "$repo" rev-parse HEAD)"
  FIXTURE_FAIL_ON=zz-scan-fixture _push_range "$repo" origin "$tip" "$base"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* && "$output" != *zz-scan-fixture* ]]

  # A matching file that cannot be read after the first pass stops the push.
  rm "$TEST_DIR/bin/grep"
  _commit_file "$repo" notes.md "zz-scan-fixture"
  printf '#!/bin/bash\n[[ " $* " != *" cat-file blob "* ]] || exit 2\nexec "$FIXTURE_GIT" "$@"\n' > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"
  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* && "$output" != *zz-scan-fixture* ]]
}

@test "pre-push blocks when a pushed file matches the private pattern" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "see company-private wiki"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"notes.md"* ]]
  [[ "$output" != *"company-private"* ]]
}

# A "git" that refuses "grep": the scans must read files with grep (#1594).
_refuse_git_grep() {
  mkdir -p "$TEST_DIR/no-git-grep"
  printf '#!/bin/bash\nfor arg; do [ "$arg" != grep ] || exit 2; done\nexec "%s" "$@"\n' \
    "$(command -v git)" > "$TEST_DIR/no-git-grep/git"
  chmod +x "$TEST_DIR/no-git-grep/git"
  export PATH="$TEST_DIR/no-git-grep:$PATH"
}

@test "pre-push names changed files with unusual names and binary files that match" {
  local repo="$TEST_DIR/repo" base name
  local -a names=('with space.md' $'r\xc3\xa9sum\xc3\xa9.md' 'say "hi".md' binary.bin)
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  for name in "${names[@]}"; do
    printf 'data\0company-private\n' > "$repo/$name"
    git -C "$repo" add -- "$name"
  done
  git -C "$repo" commit --quiet -m "test: add fixtures"
  _pattern_env 'company-private'
  _refuse_git_grep

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 1 ]
  [[ "$output" == *"4 file(s) in the push match"* ]]
  for name in "${names[@]}"; do
    [[ "$output" == *"$name"* ]] || { echo "not named: $name"; return 1; }
  done
  [[ "$output" != *company-private* ]]
}

@test "pre-push whole-tree scan reads pattern signs as grep -aiE does" {
  local repo line expected n=0 pattern='\bzzfix\b|\<zzword\>|zz[[:digit:]]{2}'
  local zero=0000000000000000000000000000000000000000
  _pattern_env "$pattern"
  _refuse_git_grep
  for line in 'a zzfix here' 'ZZFIX' 'azzfixb' 'one zzword.' 'zzwords' 'zz42' 'zz4'; do
    n=$((n + 1))
    repo="$TEST_DIR/signs-$n"
    _make_repo "$repo" "public@example.test"
    _commit_file "$repo" 'notes file.md' "$line"
    rm -rf "$TEST_DIR/dest.git"
    _destination_has_side "$repo"
    expected=0
    ! grep -aiE -- "$pattern" "$repo/notes file.md" >/dev/null || expected=1

    _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$zero"

    [ "$status" -eq "$expected" ] || { echo "line $n: $status, grep says $expected: $output"; return 1; }
    [ "$expected" -eq 0 ] || [[ "$output" == *"notes file.md"* ]]
  done
}

@test "pre-push allows a clean push when a pattern is configured" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "nothing to see"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 0 ]
}

@test "pre-push ignores matches in files outside the pushed range" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" old.md "company-private old"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" new.md "clean"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 0 ]
}

@test "pre-push scans new commits over an unfetched remote tip" {
  local repo="$TEST_DIR/repo" unknown=1111111111111111111111111111111111111111
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" old.md "company-private old"
  _destination_has "$repo"
  _pattern_env 'company-private'

  _commit_file "$repo" notes.md "clean"
  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$unknown"
  [ "$status" -eq 0 ]

  _commit_file "$repo" notes.md "company-private new"
  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$unknown"
  [ "$status" -eq 1 ]
  [[ "$output" == *"notes.md"* && "$output" != *"old.md"* ]]
  [[ "$output" == *"commit(s) in the push"* && "$output" != *"company-private"* ]]
}

@test "pre-push checks markers and emails over an unfetched tip without tracking refs" {
  local repo="$TEST_DIR/repo" user="zz""corpuser"
  _make_repo "$repo" "author@private.example"
  cp "$PRIVATE_ENV_FILE" "$PATTERN_FILE"
  _commit_file "$repo" notes.md "cache at /Users/$user/Library/x"
  _commit_file "$repo" notes.md "clean"

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 1111111111111111111111111111111111111111
  [ "$status" -eq 1 ]
  [[ "$output" == *"user home path"* ]]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push blocks an unreadable revision range" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _pattern_env 'company-private'

  _push_range "$repo" origin 1111111111111111111111111111111111111111 "$(git -C "$repo" rev-parse HEAD)"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* ]]
}

@test "pre-push new-branch push scans only commits the destination lacks" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" old.md "company-private old"
  _destination_has "$repo"
  _commit_file "$repo" bad.md "bad company-private"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 0000000000000000000000000000000000000000

  [ "$status" -ne 0 ]
  [[ "$output" == *"bad.md"* ]]
  [[ "$output" != *"old.md"* ]]
}

@test "pre-push new-branch push with no new commits scans files the default branch lacks" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" tracked.md "company-private here"
  # Only a second branch of the destination holds the commit.
  _destination_has_side "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 0000000000000000000000000000000000000000

  [ "$status" -ne 0 ]
  [[ "$output" == *"tracked.md"* ]]
}

# A picture whose PNG text block matches the pattern.
_commit_picture() {
  # $1 repo, $2 name
  printf '\211PNG\r\n\032\n\000\000\000\025tEXtComment\000company-private\000' > "$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit --quiet -m "docs: add $2"
}

_ZERO=0000000000000000000000000000000000000000

@test "pre-push: a second branch name for a public commit skips pictures the default branch holds" {
  local repo="$TEST_DIR/repo" older
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" old.png
  _commit_file "$repo" notes.md "clean"
  older="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "clean, later"
  _destination_has "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"
  [ "$status" -eq 0 ] || { echo "tip: $output"; return 1; }

  _push_range "$repo" origin "$older" "$_ZERO"
  [ "$status" -eq 0 ] || { echo "older: $output"; return 1; }
}

@test "pre-push: a second branch name still scans text the default branch removed" {
  local repo="$TEST_DIR/repo" older
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" old.png
  _commit_file "$repo" notes.md "company-private"
  older="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "clean"
  _destination_has "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$older" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"notes.md"* && "$output" != *"old.png"* ]]
}

@test "pre-push: a picture the default branch lacks is scanned in full" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" new.png
  _destination_has_side "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"new.png"* ]]
}

@test "pre-push: a new commit with a picture is scanned in full" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _destination_has "$repo"
  _commit_picture "$repo" new.png
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"new.png"* ]]
}

@test "pre-push: a first push to an empty destination is scanned in full" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" new.png
  git init --quiet --bare --initial-branch=main "$TEST_DIR/dest.git"
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$TEST_DIR/dest.git.insteadOf"
  export GIT_CONFIG_VALUE_0="https://github.com/fyodoriv/dotfiles.git"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"new.png"* ]]
}

@test "pre-push: a default branch this clone lacks leaves the whole tree scanned" {
  local repo="$TEST_DIR/repo" other="$TEST_DIR/other"
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" old.png
  _destination_has_side "$repo"
  git clone --quiet "$TEST_DIR/dest.git" "$other"
  git -C "$other" -c core.hooksPath="$TEST_DIR/no-hooks" -c commit.gpgsign=false -c user.name=Other \
    -c user.email=public@example.test commit --quiet --allow-empty -m "test: elsewhere"
  git -C "$other" push --quiet --no-verify origin HEAD:main
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"old.png"* ]]
}

# Adds the commits of "$1" to the destination as branch "side". The default
# branch there stays where it is.
_publish_side() {
  git -C "$1" push --quiet "$TEST_DIR/dest.git" HEAD:refs/heads/side
}

@test "pre-push: a detached destination HEAD leaves the whole tree scanned" {
  local repo="$TEST_DIR/repo" tip
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" tracked.md "company-private here"
  _destination_has_side "$repo"
  tip="$(git -C "$repo" rev-parse HEAD)"
  git -C "$TEST_DIR/dest.git" update-ref --no-deref HEAD "$tip"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$tip" "$_ZERO"

  [ "$status" -ne 0 ]
  [[ "$output" == *"tracked.md"* ]]
}

# A git whose listing of commit "$FIXTURE_CUT" loses its last byte, as a
# listing that was not written or read to its end does.
_cut_listing_git() {
  local real
  real="$(command -v git)"
  mkdir -p "$TEST_DIR/cut"
  cat > "$TEST_DIR/cut/git" <<EOF
#!/bin/bash
if [ "\$3" = ls-tree ] && [ "\${!#}" = "\$FIXTURE_CUT" ]; then
  "$real" "\$@" > "$TEST_DIR/cut/listing" || exit
  head -c "\$((\$(wc -c < "$TEST_DIR/cut/listing") - 1))" "$TEST_DIR/cut/listing"
  exit
fi
exec "$real" "\$@"
EOF
  chmod +x "$TEST_DIR/cut/git"
}

@test "pre-push: a listing of the pushed tree that stops early refuses the push" {
  local repo="$TEST_DIR/repo" tip
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" zz-last.md "company-private here"
  _destination_has_side "$repo"
  tip="$(git -C "$repo" rev-parse HEAD)"
  _pattern_env 'company-private'
  _cut_listing_git

  FIXTURE_CUT="$tip" PATH="$TEST_DIR/cut:$PATH" _push_range "$repo" origin "$tip" "$_ZERO"

  [ "$status" -ne 0 ]
  [[ "$output" == *"private pattern scan failed"* ]]
}

@test "pre-push: a listing of the default branch that stops early refuses the push" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" notes.md "clean"
  base="$(git -C "$repo" rev-parse HEAD)"
  _destination_has "$repo"
  _commit_file "$repo" notes.md "clean, later"
  _publish_side "$repo"
  _pattern_env 'company-private'
  _cut_listing_git

  FIXTURE_CUT="$base" PATH="$TEST_DIR/cut:$PATH" \
    _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -ne 0 ]
  [[ "$output" == *"private pattern scan failed"* ]]
}

@test "pre-push: a renamed picture is scanned in full" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" old.png
  _destination_has "$repo"
  git -C "$repo" mv old.png new.png
  git -C "$repo" commit --quiet -m "docs: rename a picture"
  _publish_side "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"new.png"* ]]
}

@test "pre-push: a file that became a symlink to the same bytes is scanned" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  printf 'company-private' > "$repo/pointer"
  git -C "$repo" add pointer
  git -C "$repo" commit --quiet -m "docs: add pointer"
  _destination_has "$repo"
  rm "$repo/pointer"
  ln -s company-private "$repo/pointer"
  git -C "$repo" add pointer
  git -C "$repo" commit --quiet -m "docs: make pointer a link"
  _publish_side "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"pointer"* ]]
}

@test "pre-push: odd file names are compared whole" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_picture "$repo" $'held \tone\nx.png'
  _destination_has "$repo"
  _commit_picture "$repo" $'added \ttwo\ny.png'
  _publish_side "$repo"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$_ZERO"

  [ "$status" -eq 1 ]
  [[ "$output" == *"two"* && "$output" != *"held"* ]]
}

_public_history_repo() {
  # Public history: one commit adds a private reference and another
  # user's home path, a later commit removes them. origin has both.
  local repo="$1" user="zz""corpuser"
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" notes.md "see company-private wiki at /Users/$user/x"
  _commit_file "$repo" notes.md "nothing to see"
  _destination_has "$repo"
  _pattern_env 'company-private'
}

@test "pre-push: a new tag on an already-public commit skips the history scans" {
  local repo="$TEST_DIR/repo" sha
  _public_history_repo "$repo"
  git -C "$repo" tag undo-point
  sha="$(git -C "$repo" rev-parse undo-point)"

  run bash -c 'cd "$1" && "$2" origin "https://github.com/fyodoriv/dotfiles.git" <<EOF
refs/tags/undo-point $3 refs/tags/undo-point 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$sha"

  [ "$status" -eq 0 ]
}

@test "pre-push: a new branch over public history still scans its new commits" {
  local repo="$TEST_DIR/repo" public_planted planted user="zz""corpuser"
  _public_history_repo "$repo"
  public_planted="$(git -C "$repo" rev-parse --short HEAD~1)"
  _commit_file "$repo" new.md "company-private again at /Users/$user/y"
  planted="$(git -C "$repo" rev-parse --short HEAD)"
  _commit_file "$repo" new.md "clean"

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 0000000000000000000000000000000000000000

  [ "$status" -ne 0 ]
  [[ "$output" == *"commit(s) in the push add lines"* ]]
  [[ "$output" == *"user home path"* ]]
  [[ "$output" == *"$planted"* ]]
  [[ "$output" != *"$public_planted"* ]]
  [[ "$output" != *"company-private"* ]]
  [[ "$output" != *"corpuser"* ]]
}

@test "pre-push blocks an owner push when no pattern is configured" {
  local repo="$TEST_DIR/repo" sha
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" notes.md "company-private"
  sha="$(git -C "$repo" rev-parse HEAD)"

  run env -u OSS_READINESS_INTERNAL_PATTERN bash -c 'cd "$1" && "$2" origin "https://github.com/fyodoriv/dotfiles.git" <<EOF
refs/heads/topic $3 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$sha"

  [ "$status" -ne 0 ]
  [[ "$output" == *"pattern file"*"missing"* ]]
}

@test "pre-push blocks an owner push when the pattern file is older than the minimum" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "clean"
  printf "OSS_READINESS_INTERNAL_PATTERN='zz-fixture'\nOSS_READINESS_PATTERN_VERSION=%s\n" "$((MIN_VERSION - 1))" > "$PATTERN_FILE"

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"version $((MIN_VERSION - 1))"*"version $MIN_VERSION or later"* ]]
}

@test "pre-push does not require the pattern file for a non-owner push" {
  local repo="$TEST_DIR/dotfiles-fork" sha
  _make_repo "$repo" "public@example.test"
  mkdir -p "$repo/lib"
  : > "$repo/lib/oss-readiness.sh"
  sha="$(git -C "$repo" rev-parse HEAD)"

  run env -u OSS_READINESS_INTERNAL_PATTERN bash -c 'cd "$1" && "$2" origin "https://github.com/someone/dotfiles.git" <<EOF
refs/heads/topic $3 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$sha"

  [ "$status" -eq 0 ]
}

# ── Generic markers (no private pattern needed) ────────────────────────
# Fixture names are fake and built at run time.

@test "pre-push blocks another user's home path in an added line" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  local user="zz""corpuser"
  _commit_file "$repo" notes.md "cache at /Users/$user/Library/x"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"user home path"* ]]
  [[ "$output" != *"corpuser"* ]]
}

@test "pre-push blocks an enterprise-style host in a commit message" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  printf 'clean\n' > "$repo/notes.md"
  git -C "$repo" add notes.md
  git -C "$repo" commit --quiet -m "docs: mirror of github.zz""widget.net/team/repo"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"enterprise-style host"* ]]
}

@test "pre-push blocks a host gh is signed in to" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  mkdir -p "$GH_CONFIG_DIR"
  printf 'github.com:\n    user: octo\ncode.zz''widget-sso.net:\n    user: octo\n' > "$GH_CONFIG_DIR/hosts.yml"
  _commit_file "$repo" notes.md "see https://code.zz""widget-sso.net/a"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"enterprise host"* ]]
}

@test "pre-push allows placeholders and skips allow-listed fixture paths" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" .oss-readiness-allow 'tests/*leak*.bats'
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "clone git@github.example.com:org/repo into /Users/alice/src; bundle com.github.facebook.watchman"
  mkdir -p "$repo/tests"
  local user="zz""corpuser"
  _commit_file "$repo" tests/fake-leak.bats "/Users/$user/x"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 0 ]
}

@test "pre-push ignores a fixture allowlist entry introduced by the push" {
  local repo="$TEST_DIR/repo" base home_path
  _make_repo "$repo" 'public@example.test'
  base="$(git -C "$repo" rev-parse HEAD)"
  mkdir -p "$repo/tests"
  printf -v home_path '/%s/%s/x' Users zzfixtureaccount
  _commit_file "$repo" .oss-readiness-allow 'tests/*leak*.bats'
  _commit_file "$repo" tests/fake-leak.bats "$home_path"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 1 ]
  [[ "$output" == *'user home path'* ]]
  [[ "$output" != *"$home_path"* ]]
}

@test "pre-push ignores allowlist entries outside tests" {
  local repo="$TEST_DIR/repo" base home_path
  _make_repo "$repo" 'public@example.test'
  _commit_file "$repo" .oss-readiness-allow $'**\nnotes.md'
  base="$(git -C "$repo" rev-parse HEAD)"
  printf -v home_path '/%s/%s/x' Users zzfixtureaccount
  _commit_file "$repo" notes.md "$home_path"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 1 ]
  [[ "$output" == *'user home path'* ]]
  [[ "$output" != *"$home_path"* ]]
}

@test "pre-push ignores double-star allowlist globs under tests" {
  local repo="$TEST_DIR/repo" base home_path
  _make_repo "$repo" 'public@example.test'
  _commit_file "$repo" .oss-readiness-allow 'tests/**'
  base="$(git -C "$repo" rev-parse HEAD)"
  mkdir -p "$repo/tests"
  printf -v home_path '/%s/%s/x' Users zzfixtureaccount
  _commit_file "$repo" tests/fake-leak.bats "$home_path"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -eq 1 ] || { printf 'Expected exit 1, got %s.\n' "$status"; return 1; }
  [[ "$output" == *'user home path'* ]]
  [[ "$output" != *"$home_path"* ]]
}

@test "the double-star fixture catches removal of the double-star guard" {
  local fake_bin="$TEST_DIR/fake-bin" real_awk
  real_awk="$(command -v awk)"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/awk" <<'SH'
#!/bin/bash
args=("$@")
guard=' && !/\*\*/'
for i in "${!args[@]}"; do
  if [[ "${args[$i]}" == *"$guard"* ]]; then
    args[$i]="${args[$i]/"$guard"/}"
    : > "$FIXTURE_MUTATION_HIT"
  fi
done
exec "$FIXTURE_REAL_AWK" "${args[@]}"
SH
  chmod +x "$fake_bin/awk"

  run env PATH="$fake_bin:$PATH" FIXTURE_REAL_AWK="$real_awk" FIXTURE_MUTATION_HIT="$TEST_DIR/mutated" \
    bats --tap --filter '^pre-push ignores double-star allowlist globs under tests$' "$BATS_TEST_FILENAME"
  [ "$status" -eq 1 ]
  [ -e "$TEST_DIR/mutated" ]
  [[ "$output" == *'not ok 1 pre-push ignores double-star allowlist globs under tests'* ]]
  [[ "$output" == *'Expected exit 1, got 0.'* ]]
  printf '# Removing only the double-star guard made its fixture fail\n' >&3
}

@test "pre-push uses the advertised default branch allowlist for a new branch" {
  local repo="$TEST_DIR/repo" home_path
  _make_repo "$repo" 'public@example.test'
  _commit_file "$repo" .oss-readiness-allow 'tests/*leak*.bats'
  _destination_has "$repo"

  git -C "$repo" switch --quiet -c topic
  git -C "$repo" rm --quiet .oss-readiness-allow
  git -C "$repo" commit --quiet -m 'test: remove fixture allowlist'
  mkdir -p "$repo/tests"
  printf -v home_path '/%s/%s/x' Users zzfixtureaccount
  _commit_file "$repo" tests/fake-leak.bats "$home_path"
  _pattern_env 'zz-fixture'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 0000000000000000000000000000000000000000

  [ "$status" -eq 0 ]
}

_marker_destination() {
  repo="$TEST_DIR/repo"
  dest="$TEST_DIR/dest.git"
  zero=0000000000000000000000000000000000000000
  _make_repo "$repo" public@example.test
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" .oss-readiness-allow 'tests/*leak*.bats'
  allowed="$(git -C "$repo" rev-parse HEAD)"
  _destination_has "$repo"
  _pattern_env 'zz-fixture-never-matches'
}

_add_fixture_marker() {
  mkdir -p "$repo/tests"
  local marker
  printf -v marker 'git@%s:repo.git' synthetic-host
  _commit_file "$repo" tests/fake-leak.bats "$marker"
  tip="$(git -C "$repo" rev-parse HEAD)"
}

_expect_marker_block() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"ssh host"* ]]
}

@test "pre-push does not borrow default exemptions for an unfetched branch tip" {
  local missing
  _marker_destination
  missing="$(git -C "$dest" -c user.name=Test -c user.email=public@example.test commit-tree "$base^{tree}" -p "$base" -m topic)"
  git -C "$dest" update-ref refs/heads/topic "$missing"
  _add_fixture_marker
  _push_range "$repo" origin "$tip" "$missing"
  _expect_marker_block
}

@test "pre-push does not borrow exemptions from a remote named like a relative URL" {
  _marker_destination
  git init --quiet --bare --initial-branch=main "$repo/target"
  git -C "$repo" push --quiet ./target "$base:refs/heads/main"
  git -C "$repo" remote add origin target
  git -C "$repo" remote add target "$dest"
  mkdir -p "$repo/lib"
  touch "$repo/lib/oss-readiness.sh"
  _add_fixture_marker
  run bash -c 'cd "$1" && "$2" origin target <<< "refs/heads/topic $3 refs/heads/topic $4"' _ "$repo" "$HOOK" "$tip" "$zero"
  _expect_marker_block
}

@test "pre-push ignores a local replacement that adds fixture exemptions" {
  _marker_destination
  git -C "$dest" update-ref refs/heads/topic "$base"
  git -C "$repo" switch --quiet -c topic "$base"
  _add_fixture_marker
  local replacement
  replacement="$(git -C "$repo" commit-tree "$allowed^{tree}" -m replacement)"
  git -C "$repo" replace "$base" "$replacement"
  _push_range "$repo" origin "$tip" "$base"
  _expect_marker_block
}

@test "pre-push ignores exemptions from a moved annotated tag" {
  local old new
  _marker_destination
  git -C "$repo" tag -a release -m original
  old="$(git -C "$repo" rev-parse refs/tags/release)"
  git -C "$repo" push --quiet "$dest" refs/tags/release
  _add_fixture_marker
  git -C "$repo" tag -fa release -m moved
  new="$(git -C "$repo" rev-parse refs/tags/release)"
  run bash -c 'cd "$1" && "$2" origin "$3" <<< "refs/tags/release $4 refs/tags/release $5"' _ "$repo" "$HOOK" "$GIT_CONFIG_VALUE_0" "$new" "$old"
  _expect_marker_block
}

@test "pre-push grants no fixture exemption when the destination is unreachable" {
  _marker_destination
  git -C "$repo" update-ref refs/remotes/origin/main "$allowed"
  mv "$dest" "$TEST_DIR/offline.git"
  _add_fixture_marker
  _push_range "$repo" origin "$tip" "$zero"
  _expect_marker_block
}

@test "pre-push blocks a commit that adds a private reference a later commit removed" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" notes.md "see company-private wiki"
  _commit_file "$repo" notes.md "nothing to see"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" == *"commit(s) in the push add lines"* ]]
  [[ "$output" != *"company-private"* ]]
}

_roots_env() {
  printf "OSS_READINESS_ALLOWED_ROOTS='%s'\n%s\n" "$1" "$ARMED_ENV" > "$PATTERN_FILE"
}

@test "pre-push allows history that starts at an approved root" {
  local repo="$TEST_DIR/repo" root
  _make_repo "$repo" "public@example.test"
  root="$(git -C "$repo" rev-list --max-parents=0 HEAD)"
  _commit_file "$repo" notes.md "clean"
  _roots_env "deadbeef $root"

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 0000000000000000000000000000000000000000

  [ "$status" -eq 0 ]
}

@test "pre-push blocks history from an unapproved root" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" notes.md "clean"
  _roots_env "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" 0000000000000000000000000000000000000000

  [ "$status" -ne 0 ]
  [[ "$output" == *"unapproved root commit"* ]]
}

# ── Every listed public repo, file names, and commit messages ──────────

@test "pre-push gates every public repo in the push allowlist" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "dev@private.example"

  run _run_pre_push "$repo" origin "https://github.com/fyodoriv/minsky.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push blocks a pushed file whose name matches the private pattern" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" company-private-ignore.yaml "clean content"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" != *"company-private"* ]]
}

@test "pre-push blocks a file name that a later commit removed" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  _commit_file "$repo" company-private.md "clean content"
  git -C "$repo" rm --quiet company-private.md
  git -C "$repo" commit --quiet -m "docs: remove file"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
}

@test "pre-push blocks a commit message that matches the private pattern" {
  local repo="$TEST_DIR/repo" base
  _make_repo "$repo" "public@example.test"
  base="$(git -C "$repo" rev-parse HEAD)"
  printf 'clean\n' > "$repo/notes.md"
  git -C "$repo" add notes.md
  git -C "$repo" commit --quiet -m "docs: notes from the company-private wiki"
  _pattern_env 'company-private'

  _push_range "$repo" origin "$(git -C "$repo" rev-parse HEAD)" "$base"

  [ "$status" -ne 0 ]
  [[ "$output" != *"company-private"* ]]
}

# ── Ref names, tag messages and tagger emails (#1149) ──────────────────
# Ref names show on the branches page; a tag's message and tagger show on
# the releases page. The commit scans never read them. Fixture terms are fake.

_push_ref() {
  # $1 repo, $2 local ref, $3 local sha, $4 remote ref (a new ref on the remote)
  run bash -c 'cd "$1" && "$2" origin "$3" <<EOF
$4 $5 $6 0000000000000000000000000000000000000000
EOF
' _ "$1" "$HOOK" "https://github.com/fyodoriv/dotfiles.git" "$2" "$3" "$4"
}

@test "#1149 pre-push blocks a branch whose name matches the private pattern" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _pattern_env 'zz-tagfix-term'

  _push_ref "$repo" refs/heads/zz-tagfix-term-migration "$(git -C "$repo" rev-parse HEAD)" refs/heads/zz-tagfix-term-migration

  [ "$status" -eq 1 ]
  [[ "$output" == *"name of a pushed branch"* ]]
  [[ "$output" != *"zz-tagfix-term"* ]]
}

@test "#1149 pre-push blocks a remote ref name that matches the private pattern" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _pattern_env 'zz-tagfix-term'

  _push_ref "$repo" refs/heads/topic "$(git -C "$repo" rev-parse HEAD)" refs/heads/zz-tagfix-term-topic

  [ "$status" -eq 1 ]
  [[ "$output" != *"zz-tagfix-term"* ]]
}

@test "#1149 pre-push blocks a lightweight tag whose name matches the private pattern" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  git -C "$repo" tag zz-tagfix-term-v1
  _pattern_env 'zz-tagfix-term'

  _push_ref "$repo" refs/tags/zz-tagfix-term-v1 "$(git -C "$repo" rev-parse HEAD)" refs/tags/zz-tagfix-term-v1

  [ "$status" -eq 1 ]
  [[ "$output" == *"name of a pushed tag"* ]]
  [[ "$output" != *"zz-tagfix-term"* ]]
}

@test "#1149 pre-push blocks an annotated tag whose message matches the private pattern" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  git -C "$repo" tag -a -m "release for zz-tagfix-term" v1
  _pattern_env 'zz-tagfix-term'

  _push_ref "$repo" refs/tags/v1 "$(git -C "$repo" rev-parse v1)" refs/tags/v1

  [ "$status" -eq 1 ]
  [[ "$output" == *"annotated tag"* ]]
  [[ "$output" != *"zz-tagfix-term"* ]]
}

@test "#1149 pre-push blocks a tag of a tag whose inner message matches" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  git -C "$repo" tag -a -m "release for zz-tagfix-term" inner
  git -C "$repo" tag -a -m "clean outer" outer "$(git -C "$repo" rev-parse inner)"
  [ "$(git -C "$repo" cat-file -t outer)" = "tag" ]
  _pattern_env 'zz-tagfix-term'

  _push_ref "$repo" refs/tags/outer "$(git -C "$repo" rev-parse outer)" refs/tags/outer

  [ "$status" -eq 1 ]
  [[ "$output" != *"zz-tagfix-term"* ]]
}

@test "#1149 pre-push blocks an annotated tag with a private tagger email" {
  local repo="$TEST_DIR/repo" email='fixture-tagger@private.example'
  _make_repo "$repo" "public@example.test"
  GIT_COMMITTER_EMAIL="$email" git -C "$repo" tag -a -m "clean release" v1
  cp "$PRIVATE_ENV_FILE" "$PATTERN_FILE"

  _push_ref "$repo" refs/tags/v1 "$(git -C "$repo" rev-parse v1)" refs/tags/v1

  [ "$status" -eq 1 ]
  [[ "$output" == *'tag v1'*'(tagger)'* ]]
  [[ "$output" == *'create it again with a public identity'* ]]
  [[ "$output" != *"$email"* ]]
}

@test "#1149 pre-push allows a clean branch and a clean annotated tag" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  git -C "$repo" tag -a -m "clean release" v1
  _pattern_env 'zz-tagfix-term'

  _push_ref "$repo" refs/heads/topic "$(git -C "$repo" rev-parse HEAD)" refs/heads/topic
  [ "$status" -eq 0 ]

  _push_ref "$repo" refs/tags/v1 "$(git -C "$repo" rev-parse v1)" refs/tags/v1
  [ "$status" -eq 0 ]
}

# ── Private-repo approvals vs public-repo gates ────────────────────────
# A private repo approved through the private allowlist skips only the
# public-history root check. Every other gate still runs. Fixture names are
# fake placeholders.

PRIVATE_URL="https://github.com/fyodoriv/private-corp-example.git"
OTHER_ROOT="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"

_private_allowlist() {
  printf '# fixture\ngithub.com/fyodoriv/private-corp-example\n' > "$TEST_DIR/private-allow.txt"
}

_push_with_lists() {
  # $1 repo, $2 url; env: PRIVATE_LIST
  local sha
  sha="$(git -C "$1" rev-parse HEAD)"
  run env DOTFILES_PRIVATE_PUSH_ALLOWLIST="${PRIVATE_LIST:-$TEST_DIR/none.txt}" \
    bash -c 'cd "$1" && "$2" origin "$3" <<EOF
refs/heads/topic $4 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$1" "$HOOK" "$2" "$sha"
}

@test "pre-push: approved private repo with an unlisted root passes the root check" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _private_allowlist
  _roots_env "$OTHER_ROOT"

  PRIVATE_LIST="$TEST_DIR/private-allow.txt" _push_with_lists "$repo" "$PRIVATE_URL"

  [ "$status" -eq 0 ]
}

@test "pre-push: a repo approved only through the public allowlist still fails the root check" {
  local repo="$TEST_DIR/repo" sha
  _make_repo "$repo" "public@example.test"
  printf 'github.com/fyodoriv/private-corp-example\n' > "$TEST_DIR/public-allow.txt"
  _roots_env "$OTHER_ROOT"
  sha="$(git -C "$repo" rev-parse HEAD)"

  run env DOTFILES_PUBLIC_PUSH_ALLOWLIST="$TEST_DIR/public-allow.txt" \
    bash -c 'cd "$1" && "$2" origin "$3" <<EOF
refs/heads/topic $4 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$PRIVATE_URL" "$sha"

  [ "$status" -ne 0 ]
  [[ "$output" == *"unapproved root commit"* ]]
}

@test "pre-push: approved private repo still gets the content scan" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" notes.md "see company-private wiki"
  _private_allowlist
  printf "OSS_READINESS_INTERNAL_PATTERN='company-private'\nOSS_READINESS_PATTERN_VERSION=%s\n" "$MIN_VERSION" > "$PATTERN_FILE"

  PRIVATE_LIST="$TEST_DIR/private-allow.txt" _push_with_lists "$repo" "$PRIVATE_URL"

  [ "$status" -ne 0 ]
  [[ "$output" == *"notes.md"* ]]
}

@test "pre-push: a private allowlist entry cannot weaken a public repo root check" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  printf 'github.com/fyodoriv/dotfiles\n' > "$TEST_DIR/private-allow.txt"
  _roots_env "$OTHER_ROOT"

  PRIVATE_LIST="$TEST_DIR/private-allow.txt" _push_with_lists "$repo" "https://github.com/fyodoriv/dotfiles.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"unapproved root commit"* ]]
}

@test "pre-push: a private allowlist entry cannot weaken the private email gate on a public repo" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "author@private.example"
  printf 'github.com/fyodoriv/dotfiles\n' > "$TEST_DIR/private-allow.txt"

  cp "$PRIVATE_ENV_FILE" "$PATTERN_FILE"
  PRIVATE_LIST="$TEST_DIR/private-allow.txt" _push_with_lists "$repo" "https://github.com/fyodoriv/dotfiles.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "pre-push: a missing pattern file still blocks a public push when a private allowlist is set" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" "public@example.test"
  printf 'github.com/fyodoriv/dotfiles\n' > "$TEST_DIR/private-allow.txt"

  PRIVATE_LIST="$TEST_DIR/private-allow.txt" _push_with_lists "$repo" "https://github.com/fyodoriv/dotfiles.git"

  [ "$status" -ne 0 ]
  [[ "$output" == *"pattern file"*"missing"* ]]
}

@test "pre-push: a process-substitution allowlist gates the same remotes for every reader" {
  local repo="$TEST_DIR/repo" sha
  _make_repo "$repo" "public@example.test"
  sha="$(git -C "$repo" rev-parse HEAD)"

  # The remote is listed only through the pipe. The owner-public pattern
  # check is the second reader, so it must still see the list.
  # A bin/git wrapper on the host PATH would read the pipe first (it makes
  # its own copy), so the hook runs with a system-only PATH.
  run env -u OSS_READINESS_INTERNAL_PATTERN \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    bash -c 'cd "$1" && DOTFILES_PUBLIC_PUSH_ALLOWLIST=<(echo github.com/fyodoriv/zz-pipe-example) "$2" origin "$3" <<EOF
refs/heads/topic $4 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "https://github.com/fyodoriv/zz-pipe-example.git" "$sha"

  [ "$status" -ne 0 ]
  [[ "$output" == *"pattern file"*"missing"* ]]
}

@test "git wrapper: a process-substitution allowlist reaches the real git as a readable file" {
  local gitwrap="$BATS_TEST_DIRNAME/../bin/git" stub="$TEST_DIR/real-git"
  # Stub for the real git: proves the wrapper let the push through and that
  # the allowlist path it exports is a plain file that still lists the remote.
  printf '#!/bin/bash\n[ -f "$DOTFILES_PUBLIC_PUSH_ALLOWLIST" ] && grep -q zz-pipe-example "$DOTFILES_PUBLIC_PUSH_ALLOWLIST" && echo stub-git-saw-list\n' > "$stub"
  chmod +x "$stub"

  run env AGENT_PUBLIC_WRITE_GUARD=1 DOTFILES_REAL_GIT="$stub" \
    bash -c 'DOTFILES_PUBLIC_PUSH_ALLOWLIST=<(echo github.com/fyodoriv/zz-pipe-example) "$1" push "$2"' _ "$gitwrap" "https://github.com/fyodoriv/zz-pipe-example.git"

  [ "$status" -eq 0 ]
  [[ "$output" == *"stub-git-saw-list"* ]]
}

@test "git wrapper: a repo in the private allowlist is an approved push target" {
  local gitwrap="$BATS_TEST_DIRNAME/../bin/git" stub="$TEST_DIR/real-git"
  printf '#!/bin/bash\necho stub-git-ran\n' > "$stub"
  chmod +x "$stub"
  _private_allowlist

  run env AGENT_PUBLIC_WRITE_GUARD=1 DOTFILES_REAL_GIT="$stub" DOTFILES_PRIVATE_PUSH_ALLOWLIST="$TEST_DIR/private-allow.txt" \
    "$gitwrap" push "$PRIVATE_URL"
  [ "$status" -eq 0 ]

  run env AGENT_PUBLIC_WRITE_GUARD=1 DOTFILES_REAL_GIT="$stub" DOTFILES_PRIVATE_PUSH_ALLOWLIST="$TEST_DIR/private-allow.txt" \
    "$gitwrap" push "https://github.com/fyodoriv/zz-unlisted-example.git"
  [ "$status" -ne 0 ]
}

# Exercise a listed remote without a special hook rule or a repo-local gate.
_retry_fixture_push() {
  local repo="$TEST_DIR/repo" sha
  _make_repo "$repo" "public@example.test"
  _commit_file "$repo" notes.md "zz-retry-fixture"
  sha="$(git -C "$repo" rev-parse HEAD)"
  _pattern_env 'zz-retry-fixture'
  if [ "$1" = XDG_STATE_HOME ]; then
    mkdir -p "$TEST_DIR/state/dotfiles"
    printf '%s %s\n' "$sha" "$(( $(date +%s) + 600 ))" > "$TEST_DIR/state/dotfiles/leak-allow-once"
  fi
  run env -u BATS_TEST_FILENAME -u OSS_READINESS_ENV_FILE -u DOTFILES_PUBLIC_PUSH_ALLOWLIST \
    "$1=$2" bash -c 'cd "$1" && "$2" origin https://github.com/fyodoriv/careerbrew.git <<EOF
refs/heads/topic $3 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$sha"
  [ "$status" -eq 1 ]
  [[ "$output" == *"notes.md"* ]]
}

@test "#1146 pre-push keeps a listed remote gated with an empty substitute list" {
  _retry_fixture_push DOTFILES_PUBLIC_PUSH_ALLOWLIST "$TEST_DIR/empty.env"
}

@test "#1146 pre-push scans with the installed pattern despite a substitute file" {
  _retry_fixture_push OSS_READINESS_ENV_FILE "$PRIVATE_ENV_FILE"
}

@test "#1146 pre-push ignores a grant under an alternate state directory" {
  _retry_fixture_push XDG_STATE_HOME "$TEST_DIR/state"
  [ -f "$TEST_DIR/state/dotfiles/leak-allow-once" ]
}

@test "git wrapper ignores substitute public destinations outside Bats" {
  local gitwrap="$BATS_TEST_DIRNAME/../bin/git" stub="$TEST_DIR/real-git"
  printf '#!/bin/bash\necho stub-git-ran\n' > "$stub"
  chmod +x "$stub"
  printf 'github.com/fyodoriv/zz-unlisted-example\n' > "$TEST_DIR/public.txt"
  export AGENT_PUBLIC_WRITE_GUARD=1 DOTFILES_REAL_GIT="$stub"
  export DOTFILES_PUBLIC_PUSH_ALLOWLIST="$TEST_DIR/public.txt"
  run env -u BATS_TEST_FILENAME "$gitwrap" push https://github.com/fyodoriv/zz-unlisted-example.git
  [ "$status" -ne 0 ]
  [[ "$output" == *"unapproved public repository"* ]]
  run env -u BATS_TEST_FILENAME "$gitwrap" push https://github.com/fyodoriv/careerbrew.git
  [ "$status" -eq 0 ]
  [[ "$output" == *"stub-git-ran"* ]]
}

# ── URL forms of one listed repo (#1148) ───────────────────────────────

@test "#1148 pre-push gates every URL form of a listed public repo" {
  local url repo sha
  _pattern_env 'zz-urlform-fixture'
  for url in \
    "ssh://git@github.com:22/fyodoriv/careerbrew.git" \
    "ssh://git@ssh.github.com:443/fyodoriv/careerbrew.git" \
    "https://github.com:443/fyodoriv/careerbrew" \
    "https://github.com//fyodoriv/careerbrew" \
    "git@github.com:/fyodoriv/careerbrew.git" \
    "https://GitHub.com/FyodorIV/CareerBrew.git"; do
    repo="$TEST_DIR/repo-$RANDOM"
    _make_repo "$repo" "public@example.test"
    _commit_file "$repo" notes.md "zz-urlform-fixture"
    sha="$(git -C "$repo" rev-parse HEAD)"
    run env -u BATS_TEST_FILENAME -u OSS_READINESS_ENV_FILE -u DOTFILES_PUBLIC_PUSH_ALLOWLIST \
      bash -c 'cd "$1" && "$2" origin "$4" <<EOF
refs/heads/topic $3 refs/heads/topic 0000000000000000000000000000000000000000
EOF
' _ "$repo" "$HOOK" "$sha" "$url"
    [ "$status" -eq 1 ] || { echo "not blocked: $url" >&2; return 1; }
    [[ "$output" == *"notes.md"* ]] || { echo "no scan: $url" >&2; return 1; }
  done
}

@test "#1148 git wrapper maps ssh.github.com and a port to the listed repo" {
  local gitwrap="$BATS_TEST_DIRNAME/../bin/git" stub="$TEST_DIR/real-git" url
  printf '#!/bin/bash\necho stub-git-ran\n' > "$stub"
  chmod +x "$stub"
  export AGENT_PUBLIC_WRITE_GUARD=1 DOTFILES_REAL_GIT="$stub"
  for url in \
    "ssh://git@ssh.github.com:443/fyodoriv/careerbrew.git" \
    "ssh://git@github.com:22/fyodoriv/careerbrew.git"; do
    run env -u BATS_TEST_FILENAME "$gitwrap" push "$url"
    [ "$status" -eq 0 ] || { echo "blocked listed repo: $url" >&2; return 1; }
  done
  for url in \
    "ssh://git@ssh.github.com:443/fyodoriv/zz-unlisted-example.git" \
    "ssh://git@github.com:22/fyodoriv/zz-unlisted-example.git"; do
    run env -u BATS_TEST_FILENAME "$gitwrap" push "$url"
    [ "$status" -ne 0 ] || { echo "not blocked: $url" >&2; return 1; }
    [[ "$output" == *"unapproved public repository"* ]]
  done
}

# ── Secret scan (#1152) ───────────────────────────────────────────────

_secret_token() { printf 'github_pat_%s' "$(printf 'A%.0s' $(seq 1 82))"; }

@test "pre-push blocks a token that a later pushed commit removed" {
  local repo="$TEST_DIR/secret-history"
  _make_repo "$repo" "public@example.test"
  printf 'TOKEN=%s\n' "$(_secret_token)" > "$repo/cfg.txt"
  git -C "$repo" add -- cfg.txt
  git -C "$repo" commit --quiet -m "test: add"
  printf 'TOKEN=removed\n' > "$repo/cfg.txt"
  git -C "$repo" add -- cfg.txt
  git -C "$repo" commit --quiet -m "test: remove"

  run _run_pre_push "$repo" origin "https://github.com/fyodoriv/agentbrew.git"

  [ "$status" -eq 1 ]
  [[ "$output" == *"hardcoded secrets"* ]]
  [[ "$output" == *"cfg.txt: matches"* ]]
  [[ "$output" != *"github_pat_AAAA"* ]]
}

@test "pre-push blocks a token in a *.test.ts file" {
  local repo="$TEST_DIR/secret-test-ts"
  _make_repo "$repo" "public@example.test"
  mkdir -p "$repo/src"
  printf 'const t = "%s";\n' "$(_secret_token)" > "$repo/src/client.test.ts"
  git -C "$repo" add -- src/client.test.ts
  git -C "$repo" commit --quiet -m "test: add"

  run _run_pre_push "$repo" origin "git@github.com:fyodoriv/dotfiles.git"

  [ "$status" -eq 1 ]
  [[ "$output" == *"src/client.test.ts: matches"* ]]
}

@test "pre-push allows an allowlisted fixture line and a clean push" {
  local repo="$TEST_DIR/secret-allowed"
  _make_repo "$repo" "public@example.test"
  printf 'TOKEN=%s  # dotfiles-secret-allowlist: fixture\n' "$(_secret_token)" > "$repo/cfg.txt"
  git -C "$repo" add -- cfg.txt
  git -C "$repo" commit --quiet -m "test: add"

  run _run_pre_push "$repo" origin "https://github.com/fyodoriv/agentbrew.git"

  [ "$status" -eq 0 ]
}

@test "pre-push scans an owner public repo that is not dotfiles or agentbrew" {
  local repo="$TEST_DIR/secret-minsky"
  _make_repo "$repo" "public@example.test"
  printf 'TOKEN=%s\n' "$(_secret_token)" > "$repo/cfg.txt"
  git -C "$repo" add -- cfg.txt
  git -C "$repo" commit --quiet -m "test: add"

  run _run_pre_push "$repo" origin "https://github.com/fyodoriv/minsky.git"

  [ "$status" -eq 1 ]
  [[ "$output" == *"cfg.txt: matches"* ]]
}

@test "pre-push checks earlier mailmap versions only for public destinations" {
  local repo="$TEST_DIR/repo"
  _make_repo "$repo" safe@private.example
  printf "%s\n" "$INTERNAL_ONLY_ENV" "OSS_READINESS_PRIVATE_EMAIL_PATTERN='^hidden@private[.]example$'" > "$PRIVATE_ENV_FILE"
  echo 'Fixture <hidden@private.example> <safe@private.example>' > "$repo/.mailmap"
  git -C "$repo" add -- .mailmap
  git -C "$repo" commit --quiet -m "test: add mapping"
  git -C "$repo" rm --quiet .mailmap
  git -C "$repo" commit --quiet -m "test: remove mapping"
  run _run_pre_push "$repo" origin https://github.com/fyodoriv/dotfiles.git
  [ "$status" -eq 1 ]
  [[ "$output" == *mailmap* && "$output" != *hidden@private.example* ]]
  export DOTFILES_PRIVATE_PUSH_ALLOWLIST="$TEST_DIR/private-list"
  echo github.com/octo/tool > "$DOTFILES_PRIVATE_PUSH_ALLOWLIST"
  run _run_pre_push "$repo" origin https://github.com/octo/tool.git
  [ "$status" -eq 0 ]
}
