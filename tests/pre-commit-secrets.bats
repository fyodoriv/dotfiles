#!/usr/bin/env bats
# Tests for the pre-commit secret scan (#1152): it reads the staged copy,
# scans unlisted test files, knows the newer token formats, and also runs in
# a repo that pushes to one of the owner's public repos.

load test_helper

HOOK="$BATS_TEST_DIRNAME/../git-hooks/pre-commit"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness"
  # The installed global hook path would run another copy of the hook.
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TEST_DIR/no-hooks"
  export GIT_CONFIG_GLOBAL=/dev/null
  mkdir -p "$TEST_DIR/no-hooks"
  REPO="$TEST_DIR/repo"
  git init --quiet "$REPO"
  git -C "$REPO" config user.name "Secret Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  # The repo carries lib/oss-readiness.sh, so the leak gates apply to it.
  mkdir -p "$REPO/lib" "$REPO/src"
  : > "$REPO/lib/oss-readiness.sh"
  printf 'readme\n' > "$REPO/README.md"
  git -C "$REPO" add -- lib/oss-readiness.sh README.md
  git -C "$REPO" commit --quiet -m "chore: base"
}

teardown() {
  rm -rf "$TEST_DIR"
}

_rep() { local i out=''; for ((i = 0; i < $1; i++)); do out+="$2"; done; printf '%s' "$out"; }
_pat() { printf 'github_pat_%s' "$(_rep 82 A)"; }

# Runs the hook from the repo root, the way git does.
_run_hook() { run bash -c 'cd "$1" && "$2"' _ "${1:-$REPO}" "$HOOK"; }

@test "pre-commit blocks a token that was staged and then removed from the file" {
  printf 'TOKEN=%s\n' "$(_pat)" > "$REPO/s.sh"
  git -C "$REPO" add -- s.sh
  printf 'TOKEN=removed\n' > "$REPO/s.sh"

  _run_hook

  [ "$status" -eq 1 ]
  [[ "$output" == *"s.sh: matches"* ]]
  [[ "$output" != *"github_pat_AAAA"* ]]
}

@test "pre-commit blocks a token in a *.test.ts file" {
  printf 'const t = "%s";\n' "$(_pat)" > "$REPO/src/client.test.ts"
  git -C "$REPO" add -- src/client.test.ts

  _run_hook

  [ "$status" -eq 1 ]
  [[ "$output" == *"src/client.test.ts: matches"* ]]
}

@test "pre-commit blocks Google, GitLab and Hugging Face tokens" {
  local tok
  for tok in "AIza$(_rep 35 b)" "glpat-$(_rep 20 c)" "hf_$(_rep 34 d)"; do
    printf 'K=%s\n' "$tok" > "$REPO/f.txt"
    git -C "$REPO" add -- f.txt
    _run_hook
    [ "$status" -eq 1 ] || { echo "no block for ${tok:0:4}"; return 1; }
    git -C "$REPO" reset --quiet -- f.txt
  done
}

@test "pre-commit allows an allowlisted line and a listed fixture path" {
  printf 'K=%s  # dotfiles-secret-allowlist: fixture\n' "$(_pat)" > "$REPO/src/ok.test.ts"
  mkdir -p "$REPO/tests"
  printf 'K=%s\n' "$(_pat)" > "$REPO/tests/data-fixture.txt"
  git -C "$REPO" add -- src/ok.test.ts tests/data-fixture.txt

  _run_hook

  [ "$status" -eq 0 ]
}

@test "pre-commit scans staged secrets in a repo that pushes to an owner public repo" {
  local other="$TEST_DIR/other"
  git init --quiet "$other"
  git -C "$other" config user.name "Secret Test"
  git -C "$other" config user.email "public@example.test"
  git -C "$other" remote add origin https://github.com/fyodoriv/minsky.git
  printf 'K=%s\n' "$(_pat)" > "$other/cfg.txt"
  git -C "$other" add -- cfg.txt

  _run_hook "$other"

  [ "$status" -eq 1 ]
  [[ "$output" == *"cfg.txt: matches"* ]]
}

@test "pre-commit ignores secrets in an unrelated repo with no public remote" {
  local other="$TEST_DIR/other"
  git init --quiet "$other"
  git -C "$other" config user.name "Secret Test"
  git -C "$other" config user.email "public@example.test"
  git -C "$other" remote add origin https://github.com/someone/else.git
  printf 'K=%s\n' "$(_pat)" > "$other/cfg.txt"
  git -C "$other" add -- cfg.txt

  _run_hook "$other"

  [ "$status" -eq 0 ]
}
