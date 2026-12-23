#!/usr/bin/env bats
# The command shims record arguments and private pattern variables (#1438).

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
# Made-up patterns. Real ones live only in the owner's local file.
WORD='zzfixtureword'
MAIL='zzfixturemail'

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  export GH_CONFIG_DIR="$TEST_DIR/gh-config" GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TEST_DIR/no-hooks"
  unset OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN OSS_READINESS_ALLOWED_ROOTS
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness" "$TEST_DIR/no-hooks" "$TEST_DIR/bin"
  cat > "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env" <<EOF
OSS_READINESS_INTERNAL_PATTERN='$WORD'
OSS_READINESS_PRIVATE_EMAIL_PATTERN='$MAIL'
OSS_READINESS_PATTERN_VERSION=$(cat "$REPO_ROOT/config/oss-readiness-min-version")
EOF

  REPO="$TEST_DIR/repo"
  git init --quiet "$REPO"
  git -C "$REPO" config user.name "Argv Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  mkdir -p "$REPO/lib"
  : > "$REPO/lib/oss-readiness.sh"
  git -C "$REPO" add -A
  git -C "$REPO" commit --quiet -m "chore: base"
  BASE="$(git -C "$REPO" rev-parse HEAD)"

  export PROCESS_LOG="$TEST_DIR/process.log" REAL_GIT REAL_GREP REAL_DIRNAME
  REAL_GIT="$(command -v git)"
  REAL_GREP="$(command -v grep)"
  REAL_DIRNAME="$(command -v dirname)"
  local tool
  for tool in git grep dirname; do
    printf '#!/bin/bash\nprintf "%%s\\n" "%s $*" "${OSS_READINESS_INTERNAL_PATTERN:-}" "${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}" "${OSS_READINESS_PLAN_DIR:-}" "${OSS_READINESS_TRUSTED_TIPS:-}" "${OSS_READINESS_SCAN_LIST:-}" >> "$PROCESS_LOG"\nexec "$REAL_%s" "$@"\n' \
      "$tool" "$(printf '%s' "$tool" | tr '[:lower:]' '[:upper:]')" > "$TEST_DIR/bin/$tool"
    chmod +x "$TEST_DIR/bin/$tool"
  done
  : > "$PROCESS_LOG"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# The fakes ran without a pattern in their arguments or environment.
_assert_no_pattern_in_process_log() {
  [ -s "$PROCESS_LOG" ]
  run "$REAL_GREP" -cE "$WORD|$MAIL" "$PROCESS_LOG"
  [ "$output" = "0" ]
}

_run_with_inherited_patterns() {
  run env PATH="$TEST_DIR/bin:$PATH" OSS_READINESS_INTERNAL_PATTERN="$WORD" \
    OSS_READINESS_PRIVATE_EMAIL_PATTERN="$MAIL" bash "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  "$REAL_GREP" -q '^dirname ' "$PROCESS_LOG"
  _assert_no_pattern_in_process_log
}

@test "pre-commit removes inherited patterns before resolving its path" {
  _run_with_inherited_patterns "$REPO_ROOT/git-hooks/pre-commit" --self-test
}

@test "pre-push removes inherited patterns before resolving its path" {
  _run_with_inherited_patterns "$REPO_ROOT/git-hooks/pre-push" --self-test
}

@test "commit-msg removes inherited patterns before resolving its path" {
  printf 'Merge branch fixture\n' > "$TEST_DIR/commit-message"
  _run_with_inherited_patterns "$REPO_ROOT/git-hooks/commit-msg" "$TEST_DIR/commit-message"
  "$REAL_GREP" -q '^git rev-parse ' "$PROCESS_LOG"
}

@test "gh removes inherited patterns before resolving the write guard path" {
  export DOTFILES_REAL_GH="$TEST_DIR/gh-stub"
  printf '#!/bin/bash\nexit 0\n' > "$DOTFILES_REAL_GH"
  chmod +x "$DOTFILES_REAL_GH"
  _run_with_inherited_patterns "$REPO_ROOT/bin/gh" pr edit 1 -R github.com/fyodoriv/dotfiles --body 'Safe fixture body'
}

@test "public write entry points clear inherited scan planning values before starting a process" {
  export DOTFILES_REAL_GH="$TEST_DIR/gh-stub"
  printf '#!/bin/bash\nexit 0\n' > "$DOTFILES_REAL_GH"
  chmod +x "$DOTFILES_REAL_GH"
  local entry
  local -a args
  for entry in git-hooks/pre-commit git-hooks/pre-push bin/gh; do
    : > "$PROCESS_LOG"
    args=(--self-test)
    if [ "$entry" = bin/gh ]; then
      args=(pr edit 1 -R github.com/fyodoriv/dotfiles --body 'Safe fixture body')
    fi
    run env PATH="$TEST_DIR/bin:$PATH" OSS_READINESS_PLAN_DIR=fixture-scan-plan \
      OSS_READINESS_TRUSTED_TIPS=fixture-scan-plan OSS_READINESS_SCAN_LIST=fixture-scan-plan \
      bash "$REPO_ROOT/$entry" "${args[@]}"
    [ "$status" -eq 0 ]
    "$REAL_GREP" -q '^dirname ' "$PROCESS_LOG"
    if "$REAL_GREP" -qF fixture-scan-plan "$PROCESS_LOG"; then
      printf '%s passed an inherited scan setting to a child process\n' "$entry"
      return 1
    fi
  done
}

@test "pre-push keeps both patterns off command lines and still refuses" {
  printf '%s\n' "$WORD" > "$REPO/notes.txt"
  git -C "$REPO" add -- notes.txt
  git -C "$REPO" commit --quiet -m "docs: notes"

  run bash -c 'cd "$1" && printf "refs/heads/main %s refs/heads/main %s\n" "$2" "$3" |
    PATH="$4:$PATH" "$5" origin https://example.com/repo.git' \
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$BASE" "$TEST_DIR/bin" "$REPO_ROOT/git-hooks/pre-push"

  [ "$status" -eq 1 ]
  [[ "$output" == *"notes.txt"* ]]
  [[ "$output" == *"commit(s) in the push add lines"* ]]
  _assert_no_pattern_in_process_log
}

@test "pre-commit keeps both patterns off command lines and still notes the file" {
  printf '%s\n' "$WORD" > "$REPO/notes.txt"
  git -C "$REPO" add -- notes.txt

  run bash -c 'cd "$1" && PATH="$2:$PATH" "$3"' _ "$REPO" "$TEST_DIR/bin" "$REPO_ROOT/git-hooks/pre-commit"

  [ "$status" -eq 0 ]
  [[ "$output" == *"mention private identifiers"* ]]
  _assert_no_pattern_in_process_log
}

_precommit_with_email() {
  git -C "$REPO" config user.email "$1"
  printf 'fixture change\n' > "$REPO/notes.txt"
  git -C "$REPO" add -- notes.txt
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$REPO_ROOT/git-hooks/pre-commit"
}

@test "pre-commit blocks a mixed-case private email" {
  _precommit_with_email 'ZZFixtureMail@example.test'
  [ "$status" -eq 1 ]
  [[ "$output" == *'Committer email'* ]]
}

@test "pre-commit does not print the email it blocks" {
  local email='zzfixturemail@example.test'
  _precommit_with_email "$email"
  [ "$status" -eq 1 ]
  [[ "$output" == *'Committer email'* ]]
  [[ "$output" != *"$email"* ]]
}

@test "the library and the gh matcher keep the patterns off command lines" {
  printf '%s\n' "$WORD" > "$TEST_DIR/p1"
  printf 'x@%s.example.com\n' "$MAIL" > "$TEST_DIR/p2"

  run env PATH="$TEST_DIR/bin:$PATH" bash -c '
    source "$1/lib/oss-readiness.sh"
    source "$1/lib/gh-public-leak.sh"
    oss_readiness_load_private_env dotfiles
    oss_readiness_check_private_patterns || exit 3
    oss_readiness_scan_internal_refs "$2/p1" || exit 4
    ! oss_readiness_email_is_safe "x@$3.example.com" || exit 5
    _ghpl_tmp="$2" _ghpl_auth=""
    _ghpl_scan
  ' _ "$REPO_ROOT" "$TEST_DIR" "$MAIL"

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"private-pattern match"* ]]
  [[ "$output" == *"private email"* ]]
  _assert_no_pattern_in_process_log
}

@test "a pattern with a newline fails closed" {
  run bash -c 'source "$1/lib/oss-readiness.sh"
    OSS_READINESS_INTERNAL_PATTERN=$'"'"'zzone\nzztwo'"'"'
    ! oss_readiness_check_private_patterns || exit 3
    oss_readiness_scan_internal_refs "$1/README.md"' _ "$REPO_ROOT"

  [ "$status" -eq 2 ]
  [[ "$output" == *"does not compile"* ]]
}

# Replaces the pattern in the private env file with "$1".
_set_internal_pattern() {
  printf "OSS_READINESS_INTERNAL_PATTERN='%s'\nOSS_READINESS_PRIVATE_EMAIL_PATTERN='%s'\nOSS_READINESS_PATTERN_VERSION=%s\n" \
    "$1" "$MAIL" "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" \
    > "$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
}

# Commits a file, then runs pre-push for the remote URL "$1".
_push_notes() {
  printf 'plain text\n' > "$REPO/notes.txt"
  git -C "$REPO" add -- notes.txt
  git -C "$REPO" commit --quiet -m "docs: notes"
  run bash -c 'cd "$1" && printf "refs/heads/main %s refs/heads/main %s\n" "$2" "$3" |
    PATH="$4:$PATH" "$5" origin "$6"' \
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$BASE" "$TEST_DIR/bin" "$REPO_ROOT/git-hooks/pre-push" "$1"
}

_stage_and_run_pre_commit() {
  printf 'plain text\n' > "$REPO/staged.txt"
  git -C "$REPO" add -- staged.txt
  run bash -c 'cd "$1" && PATH="$2:$PATH" "$3"' _ "$REPO" "$TEST_DIR/bin" "$REPO_ROOT/git-hooks/pre-commit"
}

@test "an empty pattern blocks a public push and never reaches grep" {
  _set_internal_pattern ''

  _push_notes https://github.com/fyodoriv/dotfiles.git

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked"* ]]
  run bash -c 'source "$1/lib/oss-readiness.sh"; oss_readiness_with_pattern "" grep -f /dev/fd/3 </dev/null' _ "$REPO_ROOT"
  [ "$status" -eq 2 ]
}

@test "a broken regular expression blocks the push and the commit" {
  _set_internal_pattern 'zz(unclosed'

  _push_notes https://github.com/fyodoriv/dotfiles.git
  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked"* ]]
  [[ "$output" != *"zz(unclosed"* ]]

  _stage_and_run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked"* ]]
  [[ "$output" != *"zz(unclosed"* ]]
}

@test "an unreadable descriptor 3 blocks the push, the commit, and the gh matcher" {
  # This grep closes descriptor 3 before it can read the pattern from it.
  printf '#!/bin/bash\n[[ " $* " != *" /dev/fd/3 "* ]] || exec 3<&-\nexec "$REAL_GREP" "$@"\n' > "$TEST_DIR/bin/grep"

  _push_notes https://example.com/repo.git
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* ]]

  _stage_and_run_pre_commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern scan failed"* ]]

  printf 'plain text\n' > "$TEST_DIR/p1"
  run env PATH="$TEST_DIR/bin:$PATH" bash -c '
    source "$1/lib/oss-readiness.sh"
    source "$1/lib/gh-public-leak.sh"
    oss_readiness_load_private_env dotfiles
    _ghpl_tmp="$2" _ghpl_auth=""
    _ghpl_scan
  ' _ "$REPO_ROOT" "$TEST_DIR"
  [ "$status" -eq 2 ]
}
