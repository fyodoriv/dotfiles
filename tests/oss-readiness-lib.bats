#!/usr/bin/env bats

setup() {
  REPO_ROOT="$BATS_TEST_DIRNAME/.."
  # shellcheck source=../lib/oss-readiness.sh
  source "$REPO_ROOT/lib/oss-readiness.sh"
  TMP_FILE="$(mktemp -t oss-readiness-lib-test.XXXXXX)"
}

teardown() {
  [ -n "${TMP_FILE:-}" ] && rm -f "$TMP_FILE"
}

@test "email_is_safe: rejects configured private email domain" {
  OSS_READINESS_PRIVATE_EMAIL_PATTERN='@company\.example$'
  run oss_readiness_email_is_safe "alice@company.example"
  [ "$status" -ne 0 ]
}

@test "email_is_safe: accepts public domains" {
  OSS_READINESS_PRIVATE_EMAIL_PATTERN='@company\.example$'
  run oss_readiness_email_is_safe "alice@gmail.com"
  [ "$status" -eq 0 ]
  run oss_readiness_email_is_safe "alice@sent.com"
  [ "$status" -eq 0 ]
  run oss_readiness_email_is_safe "alice@users.noreply.github.com"
  [ "$status" -eq 0 ]
}

@test "email_is_safe: no configured private pattern treats email as safe" {
  OSS_READINESS_PRIVATE_EMAIL_PATTERN=''
  run oss_readiness_email_is_safe "alice@company.example"
  [ "$status" -eq 0 ]
}

@test "scan_internal_refs: catches configured private pattern" {
  OSS_READINESS_INTERNAL_PATTERN='company-private|PROJ-'
  printf 'See PROJ-123 for context.\n' > "$TMP_FILE"
  run oss_readiness_scan_internal_refs "$TMP_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$TMP_FILE"* ]]
}

@test "scan_internal_refs: clean file returns no matches" {
  OSS_READINESS_INTERNAL_PATTERN='company-private|PROJ-'
  printf 'This is a generic shell script with no leaks.\n' > "$TMP_FILE"
  run oss_readiness_scan_internal_refs "$TMP_FILE"
  [ "$status" -ne 0 ]
}

@test "scan_internal_refs: no configured pattern is a no-op" {
  OSS_READINESS_INTERNAL_PATTERN=''
  printf 'company-private\n' > "$TMP_FILE"
  run oss_readiness_scan_internal_refs "$TMP_FILE"
  [ "$status" -ne 0 ]
}

@test "load_private_env: reads well-known local file under XDG_CONFIG_HOME" {
  local xdg
  xdg="$(mktemp -d)"
  mkdir -p "$xdg/oss-readiness"
  printf "OSS_READINESS_INTERNAL_PATTERN='xdg-marker'\n" > "$xdg/oss-readiness/oss-readiness.env"
  OSS_READINESS_ENV_FILE='' OSS_READINESS_INTERNAL_PATTERN='' XDG_CONFIG_HOME="$xdg" \
    run bash -c 'source "$1"; oss_readiness_load_private_env dotfiles && printf %s "$OSS_READINESS_INTERNAL_PATTERN"' _ "$REPO_ROOT/lib/oss-readiness.sh"
  rm -rf "$xdg"
  [ "$status" -eq 0 ]
  [ "$output" = "xdg-marker" ]
}

@test "private patterns stay out of child environments" {
  printf "%s\n" \
    "OSS_READINESS_INTERNAL_PATTERN='fixture-word'" \
    "OSS_READINESS_PRIVATE_EMAIL_PATTERN='fixture-mail'" \
    "OSS_READINESS_PATTERN_VERSION=1" > "$TMP_FILE"

  run bash -c '
    export OSS_READINESS_INTERNAL_PATTERN=inherited-word
    export OSS_READINESS_PRIVATE_EMAIL_PATTERN=inherited-mail
    source "$1"
    [ "$OSS_READINESS_INTERNAL_PATTERN" = inherited-word ] || exit 3
    [ "$OSS_READINESS_PRIVATE_EMAIL_PATTERN" = inherited-mail ] || exit 3
    check_child() {
      bash -c '\''[ -z "${OSS_READINESS_INTERNAL_PATTERN+x}${OSS_READINESS_PRIVATE_EMAIL_PATTERN+x}" ]'\''
    }
    check_child || { echo "inherited pattern reached child"; exit 4; }
    unset OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN
    oss_readiness_parse_env_file "$2" || exit 5
    [ "$OSS_READINESS_INTERNAL_PATTERN" = fixture-word ] || exit 5
    [ "$OSS_READINESS_PRIVATE_EMAIL_PATTERN" = fixture-mail ] || exit 5
    check_child || { echo "loaded pattern reached child"; exit 6; }
    bash -c '\''[ "$OSS_READINESS_PATTERN_VERSION" = 1 ]'\''
  ' _ "$REPO_ROOT/lib/oss-readiness.sh" "$TMP_FILE"

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

_mk_ghp() { printf '%s_%s' 'ghp' 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef0123'; }
_mk_akia() { printf '%s%s' 'AKIA' 'IOSFODNN7EXAMPLE'; }
_mk_pem_header() { printf -- '-----BEGIN %s-----' 'OPENSSH PRIVATE KEY'; }

@test "scan_secrets: catches GitHub PAT" {
  printf 'TOKEN=%s\n' "$(_mk_ghp)" > "$TMP_FILE"
  run oss_readiness_scan_secrets "$TMP_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghp_"* ]]
}

@test "scan_secrets: catches AWS access key" {
  printf 'AWS_KEY=%s\n' "$(_mk_akia)" > "$TMP_FILE"
  run oss_readiness_scan_secrets "$TMP_FILE"
  [ "$status" -eq 0 ]
}

@test "scan_secrets: catches PEM private key block" {
  printf '%s\n' "$(_mk_pem_header)" > "$TMP_FILE"
  run oss_readiness_scan_secrets "$TMP_FILE"
  [ "$status" -eq 0 ]
}

@test "scan_secrets: respects inline allowlist comment" {
  printf 'TOKEN=%s  # dotfiles-secret-allowlist: test fixture\n' "$(_mk_ghp)" > "$TMP_FILE"
  run oss_readiness_scan_secrets "$TMP_FILE"
  [ "$status" -ne 0 ]
}

@test "scan_secrets: skips *.example files" {
  local example_file="${BATS_TMPDIR}/zshenv.secrets.example"
  printf 'TOKEN=%s\n' "$(_mk_ghp)" > "$example_file"
  run oss_readiness_scan_secrets "$example_file"
  [ "$status" -ne 0 ]
  rm -f "$example_file"
}

@test "scan_secrets: clean file returns no matches" {
  printf 'echo "hello world"\n' > "$TMP_FILE"
  run oss_readiness_scan_secrets "$TMP_FILE"
  [ "$status" -ne 0 ]
}

# Fake tokens of each format, built from pieces so no literal token sits in
# this file.
_rep() { local i out=''; for ((i = 0; i < $1; i++)); do out+="$2"; done; printf '%s' "$out"; }
_mk_github_pat() { printf 'github_pat_%s' "$(_rep 82 A)"; }
_mk_google_key() { printf 'AIza%s' "$(_rep 35 b)"; }
_mk_gitlab_pat() { printf 'glpat-%s' "$(_rep 20 c)"; }
_mk_hf_token() { printf 'hf_%s' "$(_rep 34 d)"; }

@test "scan_secrets: catches fine-grained GitHub, Google, GitLab and Hugging Face tokens" {
  local make
  for make in _mk_github_pat _mk_google_key _mk_gitlab_pat _mk_hf_token; do
    printf 'TOKEN=%s\n' "$("$make")" > "$TMP_FILE"
    run oss_readiness_scan_secrets "$TMP_FILE"
    [ "$status" -eq 0 ] || { echo "no hit for $make"; return 1; }
  done
}

@test "scan_secrets: a short hf_ or glpat- word is not a token" {
  printf 'hf_hub_download glpat-short\n' > "$TMP_FILE"
  run oss_readiness_scan_secrets "$TMP_FILE"
  [ "$status" -ne 0 ]
}

@test "secret_path_skipped: skips listed fixtures, relative or absolute" {
  oss_readiness_secret_path_skipped "tests/audit.bats"
  oss_readiness_secret_path_skipped "/repo/tests/audit.bats"
  oss_readiness_secret_path_skipped "tests/data-fixture.txt"
  oss_readiness_secret_path_skipped "src/core/secret-detector.test.ts"
  oss_readiness_secret_path_skipped "home/zshenv.secrets.example"
}

@test "secret_path_skipped: other test files are scanned" {
  run oss_readiness_secret_path_skipped "src/client.test.ts"
  [ "$status" -ne 0 ]
  run oss_readiness_secret_path_skipped "pkg/client_test.go"
  [ "$status" -ne 0 ]
  run oss_readiness_secret_path_skipped "web/app.test.js"
  [ "$status" -ne 0 ]
}

@test "scan_secrets: a token in an unlisted *.test.ts file hits" {
  local dir="$BATS_TEST_TMPDIR/src"
  mkdir -p "$dir"
  printf 'const t = "%s";\n' "$(_mk_ghp)" > "$dir/client.test.ts"
  run oss_readiness_scan_secrets "$dir/client.test.ts"
  [ "$status" -eq 0 ]
}

_secret_repo() {
  REPO="$BATS_TEST_TMPDIR/repo"
  git init --quiet "$REPO"
  git -C "$REPO" config user.name "Secret Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  git -C "$REPO" config core.hooksPath "$BATS_TEST_TMPDIR/no-hooks"
}

@test "secret matcher errors reach the file, index and commit scanners" {
  _secret_repo
  cd "$REPO"
  printf 'ordinary text\n' > safe.txt
  git add -- safe.txt
  git commit --quiet -m 'test: plain content'
  git rev-list HEAD > "$BATS_TEST_TMPDIR/commits"

  # -aE is the one-stream pass of the commit scanner; -nIE reads one file.
  grep() {
    if [ "$1" = -nIE ] || [ "$1" = -aE ]; then
      echo "synthetic matcher diagnostic" >&2
      return 2
    fi
    command grep "$@"
  }

  local failed=0
  run oss_readiness_scan_secrets safe.txt
  if [ "$status" -ne 2 ] || [ -n "$output" ]; then
    printf 'file scanner: expected status 2 with no diagnostic, got %s\n' "$status"
    failed=1
  fi
  run oss_readiness_scan_secrets_index safe.txt
  if [ "$status" -ne 2 ] || [ -n "$output" ]; then
    printf 'index scanner: expected status 2 with no diagnostic, got %s\n' "$status"
    failed=1
  fi
  run oss_readiness_scan_secrets_commits "$REPO" "$BATS_TEST_TMPDIR/commits"
  if [ "$status" -ne 2 ] || [ -n "$output" ]; then
    printf 'commit scanner: expected status 2 with no diagnostic, got %s\n' "$status"
    failed=1
  fi
  [ "$failed" -eq 0 ]
}

@test "scan_secrets_commits: a matcher error after a hit in the stream stops the scan" {
  _secret_repo
  cd "$REPO"
  printf 'TOKEN=%s\n' "$(_mk_github_pat)" > s.sh
  git add -- s.sh
  git commit --quiet -m 'test: a token'
  git rev-list HEAD > "$BATS_TEST_TMPDIR/commits"

  grep() {
    if [ "$1" = -nIE ]; then
      echo "synthetic matcher diagnostic" >&2
      return 2
    fi
    command grep "$@"
  }

  run oss_readiness_scan_secrets_commits "$REPO" "$BATS_TEST_TMPDIR/commits"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "scan_secrets_index: reads the staged copy, not the working tree" {
  _secret_repo
  printf 'TOKEN=%s\n' "$(_mk_github_pat)" > "$REPO/s.sh"
  git -C "$REPO" add -- s.sh
  printf 'TOKEN=removed\n' > "$REPO/s.sh"
  cd "$REPO"
  run oss_readiness_scan_secrets_index s.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *"s.sh: matches"* ]]
  [[ "$output" != *"github_pat_AAAA"* ]]
  # The same file as it sits on disk is clean.
  run oss_readiness_scan_secrets s.sh
  [ "$status" -ne 0 ]
}

@test "scan_secrets_index: clean staged copy and a path not in the index return 1" {
  _secret_repo
  printf 'echo ok\n' > "$REPO/ok.sh"
  git -C "$REPO" add -- ok.sh
  cd "$REPO"
  run oss_readiness_scan_secrets_index ok.sh
  [ "$status" -eq 1 ]
  run oss_readiness_scan_secrets_index not-in-index.sh
  [ "$status" -eq 1 ]
}

@test "scan_secrets_commits: finds a token that a later commit removed" {
  _secret_repo
  printf 'base\n' > "$REPO/README.md"
  git -C "$REPO" add -- README.md
  git -C "$REPO" commit --quiet -m "test: base"
  printf 'TOKEN=%s\n' "$(_mk_hf_token)" > "$REPO/cfg.txt"
  git -C "$REPO" add -- cfg.txt
  git -C "$REPO" commit --quiet -m "test: add"
  printf 'TOKEN=removed\n' > "$REPO/cfg.txt"
  git -C "$REPO" add -- cfg.txt
  git -C "$REPO" commit --quiet -m "test: remove"
  git -C "$REPO" rev-list HEAD~2..HEAD > "$BATS_TEST_TMPDIR/commits"
  run oss_readiness_scan_secrets_commits "$REPO" "$BATS_TEST_TMPDIR/commits"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cfg.txt: matches"* ]]
  [[ "$output" != *"hf_dddd"* ]]
}

@test "scan_secrets_commits: clean commits and allowlisted lines return 1" {
  _secret_repo
  printf 'TOKEN=%s  # dotfiles-secret-allowlist: fixture\n' "$(_mk_gitlab_pat)" > "$REPO/cfg.txt"
  git -C "$REPO" add -- cfg.txt
  git -C "$REPO" commit --quiet -m "test: add"
  git -C "$REPO" rev-list HEAD > "$BATS_TEST_TMPDIR/commits"
  run oss_readiness_scan_secrets_commits "$REPO" "$BATS_TEST_TMPDIR/commits"
  [ "$status" -eq 1 ]
}

@test "parse_env_file: reads values as data and supports the append idiom" {
  local marker="$TMP_FILE.ran"
  cat > "$TMP_FILE" <<EOF
# comment
OSS_READINESS_INTERNAL_PATTERN='a|b c'
export OSS_READINESS_PATTERN_VERSION=3
OSS_READINESS_ALLOWED_ROOTS='r1 r2'
OSS_READINESS_ALLOWED_ROOTS="\${OSS_READINESS_ALLOWED_ROOTS:-} r3"
UNRELATED_KEY=nope
touch "$marker"
OSS_READINESS_PRIVATE_EMAIL_PATTERN=\$(touch "$marker")
EOF
  unset OSS_READINESS_ALLOWED_ROOTS UNRELATED_KEY
  oss_readiness_parse_env_file "$TMP_FILE"
  [ "$OSS_READINESS_INTERNAL_PATTERN" = 'a|b c' ]
  [ "$OSS_READINESS_PATTERN_VERSION" = 3 ]
  [ "$OSS_READINESS_ALLOWED_ROOTS" = 'r1 r2 r3' ]
  [ -z "${UNRELATED_KEY:-}" ]
  [ ! -f "$marker" ]
  rm -f "$marker"
}

@test "a Bats public list can add a fixture but cannot remove a committed repo" {
  export DOTFILES_PUBLIC_PUSH_ALLOWLIST="$TMP_FILE"
  printf 'github.com/example/fixture\n' > "$TMP_FILE"
  oss_readiness_is_owner_public github.com/example/fixture
  oss_readiness_is_owner_public github.com/fyodoriv/careerbrew
}

# ── remote key (#1148) ────────────────────────────────────────────────

@test "remote_key: eight URL forms of one repo give one key" {
  local url key
  for url in \
    "https://github.com/fyodoriv/careerbrew.git" \
    "https://github.com:443/fyodoriv/careerbrew" \
    "ssh://git@github.com:22/fyodoriv/careerbrew.git" \
    "ssh://git@ssh.github.com:443/fyodoriv/careerbrew.git" \
    "git@github.com:fyodoriv/careerbrew.git" \
    "git@github.com:/fyodoriv/careerbrew.git" \
    "https://github.com//fyodoriv//careerbrew/" \
    "HTTPS://GitHub.com/FyodorIV/CareerBrew.GIT"; do
    key="$(oss_readiness_remote_key "$url")"
    [ "$key" = "github.com/fyodoriv/careerbrew" ] || {
      echo "wrong key for $url: $key" >&2
      return 1
    }
    oss_readiness_is_owner_public "$key"
  done
}

@test "remote_key: another repo keeps its own key" {
  [ "$(oss_readiness_remote_key "ssh://git@ssh.github.com:443/someone/else.git")" = "github.com/someone/else" ]
  [ "$(oss_readiness_remote_key "git@git.example.corp:team/repo.git")" = "git.example.corp/team/repo" ]
  run oss_readiness_is_owner_public "$(oss_readiness_remote_key "https://github.com:443/someone/else")"
  [ "$status" -ne 0 ]
}

@test "remote_key: a local path keeps its leading slash" {
  [ "$(oss_readiness_remote_key "/tmp/fixture/remote.git")" = "/tmp/fixture/remote" ]
  [ "$(oss_readiness_remote_key "file:///tmp/fixture/remote.git")" = "/tmp/fixture/remote" ]
  [ "$(oss_readiness_remote_key "../sibling/repo.git")" = "../sibling/repo" ]
}

_private_file_fixture() {
  export HOME="$BATS_TEST_TMPDIR/home" XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/home/.config"
  export DOTFILES_REPOS_DIR="$HOME/apps" GIT_CONFIG_GLOBAL=/dev/null
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness"
  PATTERN_FILE="$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
}

_assert_inherited_patterns_cannot_arm_gate() {
  run env OSS_READINESS_INTERNAL_PATTERN=fixture-inherited \
    OSS_READINESS_PRIVATE_EMAIL_PATTERN=fixture-mail \
    OSS_READINESS_PATTERN_VERSION="$(cat "$REPO_ROOT/config/oss-readiness-min-version")" \
    bash -c '
      source "$1"
      oss_readiness_load_private_env dotfiles >/dev/null 2>&1 || :
      oss_readiness_check_private_env
    ' _ "$REPO_ROOT/lib/oss-readiness.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern file"* ]]
}

@test "missing pattern file cannot arm the gate with inherited values" {
  _private_file_fixture
  _assert_inherited_patterns_cannot_arm_gate
}

@test "empty pattern file cannot arm the gate with inherited values" {
  _private_file_fixture
  : > "$PATTERN_FILE"
  _assert_inherited_patterns_cannot_arm_gate
}

@test "an optional email fallback cannot arm the owner-public write gate" {
  _private_file_fixture
  OSS_READINESS_PRIVATE_EMAIL_PATTERN='@fixture[.]test$'
  printf 'OSS_READINESS_INTERNAL_PATTERN=fixture-file\nOSS_READINESS_PATTERN_VERSION=%s\n' \
    "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" > "$PATTERN_FILE"
  oss_readiness_load_private_env dotfiles
  run oss_readiness_email_is_safe 'reader@fixture.test'
  [ "$status" -eq 1 ]

  run oss_readiness_check_private_env --require-email
  [ "$status" -eq 1 ]
  [[ "$output" == *"has no OSS_READINESS_PRIVATE_EMAIL_PATTERN"* ]]
}

@test "unreadable pattern file cannot arm the gate with inherited values" {
  _private_file_fixture
  printf 'OSS_READINESS_INTERNAL_PATTERN=fixture-file\n' > "$PATTERN_FILE"
  chmod 000 "$PATTERN_FILE"
  [ ! -r "$PATTERN_FILE" ] || skip "runner can read a mode 000 file"
  _assert_inherited_patterns_cannot_arm_gate
}

@test "pattern file reader accepts whitespace and CRLF outside quoted values" {
  _private_file_fixture
  printf '  export\tOSS_READINESS_INTERNAL_PATTERN =  " fixture word " \t\r\n OSS_READINESS_PRIVATE_EMAIL_PATTERN=\047@fixture[.]test$\047\r\n' \
    > "$PATTERN_FILE"
  oss_readiness_load_private_env dotfiles
  [ "$OSS_READINESS_INTERNAL_PATTERN" = ' fixture word ' ]
  [ "$OSS_READINESS_PRIVATE_EMAIL_PATTERN" = '@fixture[.]test$' ]
}

@test "an unclosed quote rejects the pattern file and leaves the gate unarmed" {
  _private_file_fixture
  local opening
  for opening in "'" '"'; do
    printf 'OSS_READINESS_PATTERN_VERSION=%s\nOSS_READINESS_INTERNAL_PATTERN=fixture-file\nOSS_READINESS_PRIVATE_EMAIL_PATTERN=%sfixture-mail' \
      "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" "$opening" > "$PATTERN_FILE"
    run oss_readiness_parse_env_file "$PATTERN_FILE"
    [ "$status" -eq 1 ]
    run oss_readiness_load_private_env dotfiles
    [ "$status" -eq 2 ]
    oss_readiness_load_private_env dotfiles || :
    run oss_readiness_check_private_env
    [ "$status" -eq 1 ]
  done
}

@test "an append to an empty pattern drops the leading alternation separator" {
  _private_file_fixture
  local append
  for append in '${OSS_READINESS_INTERNAL_PATTERN:-}' '${OSS_READINESS_INTERNAL_PATTERN}' '$OSS_READINESS_INTERNAL_PATTERN'; do
    printf 'OSS_READINESS_INTERNAL_PATTERN="%s|fixture-extra"\n' "$append" > "$PATTERN_FILE"
    oss_readiness_load_private_env dotfiles
    [ "$OSS_READINESS_INTERNAL_PATTERN" = fixture-extra ]
  done
}

_tracked_refs_fixture() {
  _private_file_fixture
  REF_REPO="$BATS_TEST_TMPDIR/checkout"
  git init --quiet "$REF_REPO"
  mkdir -p "$REF_REPO/tests"
  cp "$REPO_ROOT/tests/no-internal-refs.bats" "$REF_REPO/tests/"
  ln -s "$REPO_ROOT/lib" "$REF_REPO/lib"
  printf 'ordinary fixture text\n' > "$REF_REPO/notes.txt"
  git -C "$REF_REPO" add -- notes.txt
}

@test "tracked reference check fails when the local pattern file is missing" {
  _tracked_refs_fixture
  run env GITHUB_ACTIONS=false bats --tap "$REF_REPO/tests/no-internal-refs.bats"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern file"* ]]
}

@test "tracked reference check explains why a hosted scan skips a missing file" {
  _tracked_refs_fixture
  run env GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted bats --tap "$REF_REPO/tests/no-internal-refs.bats"
  [ "$status" -eq 0 ]
  [[ "$output" == *"# skip no private pattern file on this hosted runner"* ]]

  run env GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=self-hosted bats --tap "$REF_REPO/tests/no-internal-refs.bats"
  [ "$status" -eq 1 ]
  [[ "$output" == *"private pattern file"* ]]
}

@test "tracked reference check fails when grep cannot scan a file" {
  _tracked_refs_fixture
  printf 'OSS_READINESS_INTERNAL_PATTERN=fixture-marker\n' > "$PATTERN_FILE"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  export FIXTURE_GREP
  FIXTURE_GREP="$(command -v grep)"
  cat > "$BATS_TEST_TMPDIR/bin/grep" <<'SH'
#!/bin/bash
case "$1" in -qiE|-lIiE) exit 2 ;; esac
exec "$FIXTURE_GREP" "$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/grep"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" bats --tap "$REF_REPO/tests/no-internal-refs.bats"
  [ "$status" -eq 1 ]
  [[ "$output" == *"scan failed for notes.txt"* ]]
}
