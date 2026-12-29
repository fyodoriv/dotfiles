#!/usr/bin/env bats
# Leak guard in bin/gh (lib/gh-public-leak.sh): text posted to a PUBLIC
# github.com target must not carry private references. Enterprise hosts and
# private repositories are left alone. Every fixture term here is fake.

load test_helper

GH_WRAPPER="${GH_FIFO_FIXTURE_WRAPPER:-$BATS_TEST_DIRNAME/../bin/gh}"
REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  # Keep git from finding a checkout above the temp dir.
  export GIT_CEILING_DIRECTORIES
  GIT_CEILING_DIRECTORIES="$(dirname "$TEST_DIR")"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"

  # Fixture private patterns. Never the real ones.
  export XDG_CONFIG_HOME="$HOME/.config"
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness"
  PATTERN_FILE="$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
  cat > "$PATTERN_FILE" <<'ENV'
OSS_READINESS_INTERNAL_PATTERN='zzwidgetcorp|zz-internal-tool'
OSS_READINESS_PRIVATE_EMAIL_PATTERN='@corp-mail[.]test$'
ENV

  # gh is signed in to github.com and to one enterprise host.
  export GH_CONFIG_DIR="$TEST_DIR/gh-config"
  mkdir -p "$GH_CONFIG_DIR"
  cat > "$GH_CONFIG_DIR/hosts.yml" <<'YML'
github.com:
    user: octo
    git_protocol: ssh
code.widgetco-sso.net:
    user: octo-corp
    git_protocol: https
YML

  GH_STUB="$TEST_DIR/real-gh"
  export GH_POSTED="$TEST_DIR/gh-posted.txt"
  export GH_CALLS="$TEST_DIR/gh-calls.txt"
  export GH_STDIN="$TEST_DIR/gh-stdin.txt"
  export GH_BODY="$TEST_DIR/gh-body.txt"
  cat > "$GH_STUB" <<'STUB'
#!/bin/bash
if [ "$*" = "issue list" ]; then echo fixture; exit 0; fi
printf '%s\n' "$*" >> "$GH_CALLS"
# Visibility lookups answer from the STUB_* variables.
if [ "$1" = "api" ] && [ "$2" = "--hostname" ] && [[ "$*" == *"--jq .visibility"* ]]; then
  if [ -n "${STUB_LOOKUP_FAIL_PRIVATE:-}" ]; then printf 'private\n'; exit 1; fi
  [ -z "${STUB_LOOKUP_FAIL:-}" ] || exit 1
  slug="${4#repos/}"
  case " ${STUB_PRIVATE_SLUGS:-} " in *" $slug "*) echo private; exit 0 ;; esac
  printf '%s\n' "${STUB_VISIBILITY-public}"
  exit 0
fi
printf '%s\n' "$*" > "$GH_POSTED"
if [ -p "$GH_POSTED.ready" ]; then
  hold() {
    printf '%s\n' "$1" > "$GH_POSTED.ready"
    read -r -t 30 _ <> "$GH_POSTED.hold"
    exit 1
  }
  trap 'exit 42' INT
  trap 'hold HUP' HUP
  read -r input || exit 2
  printf '%s\n' "$input"
  hold "$$"
fi
prev=""
for a in "$@"; do
  case "$a" in *=@-|-|--json) [ -t 0 ] || cat > "$GH_STDIN" ;; esac
  case "$prev" in --body-file|--notes-file) cat "$a" > "$GH_BODY" ;; esac
  case "$prev" in --input) [ "$a" = - ] || cat "$a" > "$GH_STDIN" ;; esac
  prev="$a"
done
exit 0
STUB
  chmod +x "$GH_STUB"
  export DOTFILES_REAL_GH="$GH_STUB"
  unset GH_HOST GH_REPO GH_TOKEN GITHUB_TOKEN MINSKY_PIPELINE \
    DOTFILES_ALLOW_GH_PRIVATE_REFS DOTFILES_GH_ALLOW_PRIVATE_REFS \
    DOTFILES_REPOS_DIR \
    STUB_VISIBILITY STUB_PRIVATE_SLUGS STUB_LOOKUP_FAIL STUB_LOOKUP_FAIL_PRIVATE
  # Human context: no footer or PR-create approval rules in the way.
  unset AGENT_PUBLIC_WRITE_GUARD DEVIN_MODEL DEVIN_SESSION_ID \
    CLAUDE_CODE_SSE_PORT CURSOR_AGENT WINDSURF_AGENT CODEX_AGENT
  cd "$TEST_DIR"
  [ -x "$DOTFILES_REAL_GH" ]
  [ "$("$GH_WRAPPER" issue list)" = fixture ]
}

teardown() {
  if [ -n "${waiting_gh:-}" ]; then
    kill "$waiting_gh" 2>/dev/null || :
  fi
  rm -rf "$TEST_DIR"
}

# The call was blocked, named "$1" (field: class), and leaked no fixture term.
assert_blocked() {
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$1"* ]]
  [[ "$output" != *zzwidgetcorp* ]]
  [[ "$output" != *zz-internal-tool* ]]
  [[ "$output" != *corp-mail* ]]
  [ ! -f "$GH_POSTED" ]
}

assert_posted() {
  echo "$output"
  [ "$status" -eq 0 ]
  [ -f "$GH_POSTED" ]
}

no_visibility_lookup() {
  ! grep -q -- '--jq .visibility' "$GH_CALLS" 2>/dev/null
}

make_checkout() {
  local dir="$TEST_DIR/checkout" name url
  git init -q "$dir"
  while [ "$#" -gt 0 ]; do
    name="$1" url="$2"
    shift 2
    git -C "$dir" remote add "$name" "$url"
  done
  printf '%s' "$dir"
}

# ── Text fields ──────────────────────────────────────────────────────

@test "blocks a private term in a PR title" {
  run "$GH_WRAPPER" pr create -R octo/tool --title "Port zzwidgetcorp hooks" --body "Plain body."
  assert_blocked "title: private-pattern match"
  [[ "$output" == *"github.com/octo/tool"* ]]
}

@test "blocks a private term in --body" {
  run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body "Set up the zzwidgetcorp overlay first."
  assert_blocked "body: private-pattern match"
}

@test "blocks a private term in -b and its attached and equals forms" {
  run "$GH_WRAPPER" pr comment 8 -R octo/tool -b "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool "-bzzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool "--body=zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
}

@test "#1695 a replaced body file cannot change the scanned issue comment" {
  export ORIGINAL_BODY="$TEST_DIR/body file.md" TMPDIR="$TEST_DIR"
  mkdir "$TEST_DIR/bin"
  cat > "$TEST_DIR/bin/cat" <<'STUB'
#!/bin/bash
/bin/cat "$@" || exit 1
if [ "${1:-}" = "$ORIGINAL_BODY" ]; then
  printf 'replacement note\n' > "$ORIGINAL_BODY"
fi
STUB
  chmod +x "$TEST_DIR/bin/cat"
  local form
  for form in --body-file --body-file= -F -F=; do
    printf 'checked note\n' > "$ORIGINAL_BODY"
    rm -f "$GH_BODY"
    case "$form" in
      *=) set -- "$form$ORIGINAL_BODY" ;;
      *) set -- "$form" "$ORIGINAL_BODY" ;;
    esac
    PATH="$TEST_DIR/bin:$PATH" run "$GH_WRAPPER" issue comment 3 -R octo/tool "$@"
    [ "$status" -eq 0 ]
    [ "$(cat "$ORIGINAL_BODY")" = "replacement note" ]
    [ "$(cat "$GH_BODY")" = "checked note" ]
    ! compgen -G "$TMPDIR/gh-leak.*"
  done
}

@test "#1710 stopping a pass-through wrapper also stops gh with a checked body" {
  export TMPDIR="$TEST_DIR"
  printf 'Checked note.\n' > body.md
  mkfifo "$GH_POSTED.ready" "$GH_POSTED.hold"
  exec 8<> "$GH_POSTED.ready"
  local wrapper result reply signal expected
  for signal in TERM INT; do
    # Bash ignores INT for background jobs. Start an interruptible wrapper.
    perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or die $!' \
      "$GH_WRAPPER" pr merge 8 -R octo/tool --body-file body.md \
      <<< "input" > output.txt 3>&- 8>&- &
    wrapper=$!
    read -r -t 10 waiting_gh <&8
    [ "$waiting_gh" != "$wrapper" ]
    [ "$(cat output.txt)" = input ]
    if [ "$signal" = TERM ]; then
      # A handled signal must not prevent a later stop.
      kill -HUP "$wrapper"
      read -r -t 10 reply <&8
      [ "$reply" = HUP ]
      expected=143
    else
      expected=42
    fi
    kill -"$signal" "$wrapper"
    result=0
    wait "$wrapper" || result=$?
    if kill -0 "$waiting_gh" 2>/dev/null; then
      echo "gh survived $signal to the wrapper"
      return 1
    fi
    waiting_gh=
    [ "$result" -eq "$expected" ]
    if compgen -G "$TMPDIR/gh-leak.*"; then return 1; fi
  done
  exec 8>&-
}

@test "blocks a private term in a --body-file" {
  printf 'Notes from the zzwidgetcorp rollout.\n' > "$TEST_DIR/body.md"
  run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body-file "$TEST_DIR/body.md"
  assert_blocked "body: private-pattern match"
}

@test "blocks a private term in a short -F body file" {
  printf 'zz-internal-tool notes\n' > "$TEST_DIR/body.md"
  run "$GH_WRAPPER" issue comment 3 -R octo/tool -F "$TEST_DIR/body.md"
  assert_blocked "body: private-pattern match"
}

@test "blocks a private term in a body read from stdin" {
  run bash -c 'printf "zzwidgetcorp notes" | "$0" issue comment 3 -R octo/tool --body-file -' "$GH_WRAPPER"
  assert_blocked "body: private-pattern match"
}

@test "blocks a private term in release -n notes and -F notes file" {
  run "$GH_WRAPPER" release create v1.0.0 -R octo/tool -n "zzwidgetcorp build"
  assert_blocked "notes: private-pattern match"
  printf 'zzwidgetcorp build\n' > "$TEST_DIR/notes.md"
  run "$GH_WRAPPER" release edit v1.0.0 -R octo/tool -F "$TEST_DIR/notes.md"
  assert_blocked "notes: private-pattern match"
}

@test "blocks a private term in a release asset name" {
  printf 'binary\n' > "$TEST_DIR/zzwidgetcorp-build.tar.gz"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/zzwidgetcorp-build.tar.gz"
  assert_blocked "asset name: private-pattern match"
}

@test "blocks a private term in a squash-merge subject and body" {
  run "$GH_WRAPPER" pr merge 8 -R octo/tool --squash --subject "Port zzwidgetcorp hooks"
  assert_blocked "subject: private-pattern match"
  run "$GH_WRAPPER" pr merge 8 -R octo/tool --squash -b "Tested on the zzwidgetcorp laptop."
  assert_blocked "body: private-pattern match"
}

@test "blocks a private term in a close comment" {
  run "$GH_WRAPPER" issue close 3 -R octo/tool -c "Moved to zzwidgetcorp tracker."
  assert_blocked "comment: private-pattern match"
}

@test "blocks a private term in a secret gist file" {
  printf 'zzwidgetcorp runbook\n' > "$TEST_DIR/notes.md"
  run "$GH_WRAPPER" gist create "$TEST_DIR/notes.md"
  assert_blocked "gist file: private-pattern match"
}

@test "blocks a private term in a gist file name" {
  printf 'clean text\n' > "$TEST_DIR/zzwidgetcorp-notes.md"
  run "$GH_WRAPPER" gist create --public "$TEST_DIR/zzwidgetcorp-notes.md"
  assert_blocked "gist file name: private-pattern match"
}

@test "blocks a private term in gist edit --desc" {
  run "$GH_WRAPPER" gist edit abc123 --desc "zzwidgetcorp notes"
  assert_blocked "description: private-pattern match"
}

@test "blocks a private term in repo edit -d" {
  run "$GH_WRAPPER" repo edit octo/tool -d "Mirror of zzwidgetcorp tooling"
  assert_blocked "description: private-pattern match"
}

@test "repo create checks public repos only" {
  run "$GH_WRAPPER" repo create octo/new-tool --public -d "zzwidgetcorp tooling"
  assert_blocked "description: private-pattern match"
  run "$GH_WRAPPER" repo create octo/new-tool --private -d "zzwidgetcorp tooling"
  assert_posted
  no_visibility_lookup
}

@test "blocks a private term in a label description and a label name" {
  run "$GH_WRAPPER" label create bug -R octo/tool -d "zzwidgetcorp triage"
  assert_blocked "description: private-pattern match"
  run "$GH_WRAPPER" label create zzwidgetcorp-bug -R octo/tool
  assert_blocked "label name: private-pattern match"
}

@test "blocks a subcommand after a leading -R flag and the new alias" {
  run "$GH_WRAPPER" pr -R octo/tool comment 8 --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  run "$GH_WRAPPER" pr new -R octo/tool --title "zzwidgetcorp" --body "x"
  assert_blocked "title: private-pattern match"
}

# ── gh api ───────────────────────────────────────────────────────────

@test "blocks a private term in gh api -f body=" {
  run "$GH_WRAPPER" api -X POST repos/octo/tool/issues/3/comments -f "body=See zzwidgetcorp docs"
  assert_blocked "field body: private-pattern match"
}

@test "blocks a private term in gh api -F body=@file" {
  printf 'zzwidgetcorp docs\n' > "$TEST_DIR/b.md"
  run "$GH_WRAPPER" api -X POST repos/octo/tool/issues/3/comments -F "body=@$TEST_DIR/b.md"
  assert_blocked "field body: private-pattern match"
}

@test "blocks a private term in gh api -F body=@- from stdin" {
  run bash -c 'echo zzwidgetcorp | "$0" api -X POST repos/o/r/issues/1/comments -F body=@-' "$GH_WRAPPER"
  assert_blocked "field body: private-pattern match"
}

@test "refuses a public typed field that reads a stream by path" {
  run bash -c 'printf "%s\n" zzwidgetcorp | "$1" api -X POST repos/octo/tool/issues/3/comments -F body=@/dev/stdin' _ "$GH_WRAPPER"
  assert_blocked 'could not collect request content'
}

@test "refuses a public write when collecting a typed file fails" {
  export FIXTURE_CAT FIXTURE_FAILED_BODY="$TEST_DIR/fixture-body.txt"
  FIXTURE_CAT="$(command -v cat)"
  printf 'Fixture body\n' > "$FIXTURE_FAILED_BODY"
  cat > "$TEST_DIR/cat" <<'SH'
#!/bin/bash
[ "${1:-}" != "$FIXTURE_FAILED_BODY" ] || exit 1
exec "$FIXTURE_CAT" "$@"
SH
  chmod +x "$TEST_DIR/cat"

  PATH="$TEST_DIR:$PATH" run "$GH_WRAPPER" api -X POST repos/octo/tool/issues/3/comments -F "body=@$FIXTURE_FAILED_BODY"
  assert_blocked 'could not collect request content'
}

@test "blocks a nested private term in gh api --input JSON" {
  printf '{"event":"COMMENT","comments":[{"path":"a.sh","body":"zzwidgetcorp only"}]}\n' > "$TEST_DIR/in.json"
  run "$GH_WRAPPER" api -X POST repos/octo/tool/pulls/3/reviews --input "$TEST_DIR/in.json"
  assert_blocked "input: private-pattern match"
}

api_with_fifo() {
  local fifo="$1"
  shift
  run bash -c '
    (printf "{\"body\":\"Fixture reply.\"}\n" > "$1") &
    writer=$!
    trap '\''kill "$writer" 2>/dev/null || true; wait "$writer" 2>/dev/null || true'\'' EXIT
    shift
    "$@"
  ' _ "$fifo" "$GH_WRAPPER" api -X POST repos/octo/tool/issues/3/comments "$@"
}

@test "refuses nonregular gh api input paths for public writes" {
  local fifo="$TEST_DIR/request.fifo"
  mkfifo "$fifo"

  api_with_fifo "$fifo" --input "$fifo"
  assert_blocked 'use a readable regular file or --input -'

  api_with_fifo "$fifo" "--input=$fifo"
  assert_blocked 'use a readable regular file or --input -'
}

@test "allows a safe gh api input file and replays safe input from stdin" {
  local body='{"body":"Safe fixture reply."}'
  printf '%s\n' "$body" > "$TEST_DIR/in.json"
  run "$GH_WRAPPER" api -X POST repos/octo/tool/issues/3/comments --input "$TEST_DIR/in.json"
  assert_posted

  rm "$GH_POSTED" "$GH_STDIN"
  run bash -c 'printf "%s\n" "$1" | "$2" api -X POST repos/octo/tool/issues/3/comments --input -' _ \
    '{"body":"Safe stdin reply."}' "$GH_WRAPPER"
  assert_posted
  [ "$(jq -r .body "$GH_STDIN")" = 'Safe stdin reply.' ]
}

@test "keeps nonregular gh api input paths for confirmed private writes" {
  local fifo="$TEST_DIR/request.fifo"
  mkfifo "$fifo"
  export STUB_VISIBILITY=private

  api_with_fifo "$fifo" --input "$fifo"
  assert_posted
  [ "$(jq -r .body "$GH_STDIN")" = 'Fixture reply.' ]
}

@test "refuses a nonregular issue body path for a public write" {
  run bash -c '"$1" issue comment 3 -R octo/tool --body-file <(printf "%s\n" zzwidgetcorp)' _ "$GH_WRAPPER"
  assert_blocked 'could not collect request content'
}

@test "refuses a nonregular release notes path for a public write" {
  run bash -c '"$1" release create v1 -R octo/tool --notes-file <(printf "%s\n" zzwidgetcorp)' _ "$GH_WRAPPER"
  assert_blocked 'could not collect request content'
}

@test "refuses a nonregular file path for a public gist" {
  run bash -c '"$1" gist create --public <(printf "%s\n" zzwidgetcorp)' _ "$GH_WRAPPER"
  assert_blocked 'could not collect request content'
}

@test "keeps a nonregular release notes path for a confirmed private write" {
  export STUB_VISIBILITY=private
  run bash -c '"$1" release create v1 -R octo/tool --notes-file <(printf "%s\n" "Fixture notes.")' _ "$GH_WRAPPER"
  assert_posted
  [ "$(cat "$GH_BODY")" = 'Fixture notes.' ]
}

@test "the private FIFO fixture detects an input dropped by the wrapper" {
  local sandbox="$TEST_DIR/wrapper"
  mkdir -p "$sandbox/bin"
  ln -s "$REPO_ROOT/lib" "$REPO_ROOT/config" "$sandbox/"
  awk '
    /^[[:space:]]*new_args\+=\("--input" "\$tmp"\)/ { print "          :"; next }
    { print }
  ' "$GH_WRAPPER" > "$sandbox/bin/gh"
  chmod +x "$sandbox/bin/gh"

  run env GH_FIFO_FIXTURE_WRAPPER="$sandbox/bin/gh" bats --tap \
    --filter '^keeps nonregular gh api input paths for confirmed private writes$' "$BATS_TEST_FILENAME"
  [ "$status" -eq 1 ]
  [[ "$output" == *'not ok 1 keeps nonregular gh api input paths for confirmed private writes'* ]]
  [[ "$output" == *'Fixture reply.'* ]]
  printf '# Private FIFO input-drop mutation detected\n' >&3
}

@test "blocks a private term in base64 content for the contents API" {
  local encoded
  encoded="$(printf 'owner: zzwidgetcorp\n' | base64)"
  run "$GH_WRAPPER" api -X PUT repos/octo/tool/contents/notes.md -f message=add -f "content=$encoded"
  assert_blocked "field content (decoded): private-pattern match"
}

@test "blocks a private term in a graphql mutation" {
  run "$GH_WRAPPER" api graphql -f 'query=mutation { addComment(input: {subjectId: "X", body: "zzwidgetcorp"}) { clientMutationId } }'
  assert_blocked "field query: private-pattern match"
}

@test "replays a streamed read-only GraphQL query" {
  run bash -c '"$1" api graphql --input <(printf "%s\n" "${2}")' _ "$GH_WRAPPER" \
    '{"query":"query { viewer { login } }"}'
  assert_posted
  [ "$(jq -r .query "$GH_STDIN")" = 'query { viewer { login } }' ]

  rm "$GH_POSTED" "$GH_STDIN"
  run bash -c '"$1" api graphql --input=<(printf "%s\n" "${2}")' _ "$GH_WRAPPER" \
    '{"query":"query { viewer { id } }"}'
  assert_posted
  [ "$(jq -r .query "$GH_STDIN")" = 'query { viewer { id } }' ]
}

@test "refuses an unchecked GraphQL mutation stream" {
  run bash -c '"$1" api graphql --input <(printf "%s\n" "${2}")' _ "$GH_WRAPPER" \
    '{"query":"mutation { fixture }"}'
  assert_blocked 'GraphQL writes require a readable regular file or --input -'
}

@test "does not trust a private answer from a failed visibility probe" {
  export STUB_LOOKUP_FAIL_PRIVATE=1
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body 'Review the zzwidgetcorp fixture.'
  assert_blocked 'body: private-pattern match'
}

@test "a failed probe blocks a file-backed public GraphQL mutation" {
  export FIXTURE_GREP
  FIXTURE_GREP="$(command -v grep)"
  cat > "$TEST_DIR/grep" <<'SH'
#!/bin/bash
if [[ "$*" == *'mutation('* && "$*" == *gh-leak.* ]]; then exit 2; fi
exec "$FIXTURE_GREP" "$@"
SH
  chmod +x "$TEST_DIR/grep"
  printf 'mutation { addComment(input: {subjectId: "X", body: "plain"}) { clientMutationId } }\n' > "$TEST_DIR/query.txt"

  PATH="$TEST_DIR:$PATH" run "$GH_WRAPPER" api graphql -F "query=@$TEST_DIR/query.txt"
  assert_blocked "private pattern scan failed"
}

@test "an unusable selected pattern file blocks a public write without an overlay" {
  rm -- "$PATTERN_FILE"
  ln -s "$TEST_DIR/missing.env" "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "plain text"
  assert_blocked "private pattern file"
}

# ── Generic markers (no private pattern needed) ──────────────────────

@test "blocks another user's home path" {
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "Logs live in /Users/jdoe-corp/src/app"
  assert_blocked "body: user home path"
}

@test "blocks this machine's home path" {
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "Indexing $HOME/.config/tool/skills"
  assert_blocked "body: home path"
}

@test "blocks an enterprise-style host gh is not signed in to" {
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "Mirror: https://github.widgetco.net/team/app."
  assert_blocked "body: enterprise-style host"
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "Cloud tenant: octo-corp.ghe.com"
  assert_blocked "body: enterprise-style host"
}

@test "blocks a git@ remote on a non-github.com host" {
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "team set git@git.widgetco.net:team/app.git"
  assert_blocked "body: ssh host"
}

@test "allows plain and regex-escaped dots in public ssh hosts" {
  local scheme=ssh:// host
  for host in github.com gitlab.com bitbucket.org codeberg.org; do
    run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "${scheme}git@$host/group/tool.git"
    assert_posted
    run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "${scheme}git@${host//./\\.}/group/tool.git"
    assert_posted
  done
}

@test "still blocks a private ssh host with regex-escaped dots" {
  local scheme=ssh:// host=git.widgetco.net
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "${scheme}git@${host//./\\.}/group/tool.git"
  assert_blocked "body: ssh host"
}

@test "blocks an enterprise host gh is signed in to" {
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "Docs at code.widgetco-sso.net/team"
  assert_blocked "body: enterprise host"
}

@test "blocks a private email" {
  run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "Ping jdoe@corp-mail.test"
  assert_blocked "body: private email"
}

@test "blocks a mixed-case private email in public GitHub text" {
  local email='fixture@Corp-Mail.Test'
  run "$GH_WRAPPER" issue comment 3 --repo octo/tool --body "Contact $email"
  [ "$status" -eq 1 ]
  [[ "$output" == *'body: private email'* ]]
  [[ "$output" != *"$email"* ]]
  [ ! -f "$GH_POSTED" ]
}

@test "blocks a token-shaped secret" {
  local fake_token
  fake_token="ghp_$(printf 'x%.0s' {1..36})"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "token $fake_token"
  assert_blocked "body: secret"
  [[ "$output" != *"$fake_token"* ]]
}

@test "generic markers block without the private pattern file" {
  rm -f "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "Indexing $HOME/.config/tool"
  assert_blocked "body: home path"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "zzwidgetcorp is just a word here"
  assert_posted
}

# ── Owner's public repos: the pattern file must be armed ──────────────

_sign_in_as_owner() {
  cat > "$GH_CONFIG_DIR/hosts.yml" <<'YML'
github.com:
    user: fyodoriv
    git_protocol: ssh
YML
}

@test "owner post to an owner public repo is blocked when the pattern file is missing" {
  _sign_in_as_owner
  rm -f "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R fyodoriv/dotfiles --body "plain text"
  assert_blocked "pattern file"
  [[ "$output" == *"github.com/fyodoriv/dotfiles"* ]]
}

@test "owner post to an owner public repo is blocked when the pattern file is outdated" {
  _sign_in_as_owner
  local min
  min="$(cat "$REPO_ROOT/config/oss-readiness-min-version")"
  printf 'OSS_READINESS_PATTERN_VERSION=%s\n' "$((min - 1))" >> "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R fyodoriv/dotfiles --body "plain text"
  assert_blocked "version $((min - 1))"
}

@test "owner post is blocked when the file omits the private email pattern" {
  _sign_in_as_owner
  printf "OSS_READINESS_INTERNAL_PATTERN='zzwidgetcorp'\nOSS_READINESS_PATTERN_VERSION=%s\n" \
    "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" > "$PATTERN_FILE"

  run env -u OSS_READINESS_PRIVATE_EMAIL_PATTERN "$GH_WRAPPER" \
    pr comment 8 -R fyodoriv/dotfiles --body "Contact service@corp-mail.test"

  assert_blocked "has no OSS_READINESS_PRIVATE_EMAIL_PATTERN"
}

@test "owner post rejects an invalid private pattern without printing it" {
  _sign_in_as_owner
  printf "OSS_READINESS_INTERNAL_PATTERN='zorbcorp|(unclosed'\nOSS_READINESS_PRIVATE_EMAIL_PATTERN='@corp-mail[.]test$'\nOSS_READINESS_PATTERN_VERSION=%s\n" \
    "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" > "$PATTERN_FILE"

  run "$GH_WRAPPER" pr comment 8 -R fyodoriv/dotfiles --body "plain text"
  [ "$status" -eq 1 ]
  assert_blocked "the private pattern does not compile"
  [[ "$output" != *zorbcorp* && "$output" != *unclosed* ]]
}

@test "a public write stops on a private matcher error after validation" {
  _sign_in_as_owner
  printf 'OSS_READINESS_PATTERN_VERSION=%s\n' "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" >> "$PATTERN_FILE"
  export FIXTURE_GREP
  FIXTURE_GREP="$(command -v grep)"
  cat > "$TEST_DIR/grep" <<'SH'
#!/bin/bash
if [[ "$1" == -laiE && "$3" == /dev/fd/3 ]]; then cat <&3 >&2; exit 2; fi
exec "$FIXTURE_GREP" "$@"
SH
  chmod +x "$TEST_DIR/grep"
  PATH="$TEST_DIR:$PATH" run "$GH_WRAPPER" pr comment 8 -R fyodoriv/dotfiles --body "plain text"
  assert_blocked "private pattern scan failed"
}

@test "a public write stops when the generic marker matcher fails" {
  export FIXTURE_AWK
  FIXTURE_AWK="$(command -v awk)"
  cat > "$TEST_DIR/awk" <<'SH'
#!/bin/bash
for arg in "$@"; do
  case "$arg" in */private-ref-markers.awk) exit 2 ;; esac
done
exec "$FIXTURE_AWK" "$@"
SH
  chmod +x "$TEST_DIR/awk"

  PATH="$TEST_DIR:$PATH" run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "plain text"
  assert_blocked "pattern scan failed"
}

@test "a public write stops when the generic secret matcher fails" {
  export FIXTURE_GREP
  FIXTURE_GREP="$(command -v grep)"
  cat > "$TEST_DIR/grep" <<'SH'
#!/bin/bash
if [[ "$1" == -laE && "$2" = -e ]]; then exit 2; fi
exec "$FIXTURE_GREP" "$@"
SH
  chmod +x "$TEST_DIR/grep"

  PATH="$TEST_DIR:$PATH" run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "plain text"
  assert_blocked "pattern scan failed"
}

@test "owner post to an owner public repo goes through with a current pattern file" {
  _sign_in_as_owner
  printf 'OSS_READINESS_PATTERN_VERSION=%s\n' "$(cat "$REPO_ROOT/config/oss-readiness-min-version")" >> "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R fyodoriv/dotfiles --body "plain text"
  assert_posted
}

@test "an overlay with no pattern file blocks a public write (issue #145 S1)" {
  mkdir -p "$HOME/apps/tooling/dotfiles-acme"
  printf 'schema: 1\nname: acme\nversion: 1.0.0\n' > "$HOME/apps/tooling/dotfiles-acme/dotfiles-plugin.yaml"
  XDG_CONFIG_HOME="$HOME/.config" bash "$REPO_ROOT/bin/dotfiles-plugin" add --dev "$HOME/apps/tooling/dotfiles-acme" --yes >/dev/null
  rm -f "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "plain text"
  assert_blocked "overlay is installed"
  STUB_PRIVATE_SLUGS="octo/tool" run "$GH_WRAPPER" pr comment 8 -R octo/tool --body "plain text"
  assert_posted
}

@test "another user's post to an owner public repo does not need the pattern file" {
  rm -f "$PATTERN_FILE"
  run "$GH_WRAPPER" pr comment 8 -R fyodoriv/dotfiles --body "plain text"
  assert_posted
}

# ── Bypass paths that must stay closed ───────────────────────────────

@test "MINSKY_PIPELINE=1 does not skip the guard" {
  MINSKY_PIPELINE=1 run "$GH_WRAPPER" issue comment 3 -R octo/tool --body "see zzwidgetcorp docs"
  assert_blocked "body: private-pattern match"
}

@test "DOTFILES_ALLOW_GH_PRIVATE_REFS=1 no longer bypasses the guard (issue #145 step 9)" {
  DOTFILES_ALLOW_GH_PRIVATE_REFS=1 run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" == *"dotfiles leak allow --once"* ]]
}

@test "a one-time grant from a person lets exactly one blocked post through" {
  mkdir -p "$HOME/.local/state/dotfiles"
  printf 'any %s\n' "$(( $(date +%s) + 600 ))" > "$HOME/.local/state/dotfiles/leak-allow-once"
  run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "zzwidgetcorp notes"
  assert_posted
  rm -f "$GH_POSTED"
  run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
}

@test "an expired grant does not bypass" {
  mkdir -p "$HOME/.local/state/dotfiles"
  printf 'any %s\n' "$(( $(date +%s) - 1 ))" > "$HOME/.local/state/dotfiles/leak-allow-once"
  run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
}

@test "a failed visibility lookup counts as public" {
  STUB_LOOKUP_FAIL=1 run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" == *"could not confirm"* ]]
  STUB_VISIBILITY="" run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
}

@test "a missing guard lib blocks writes but passes reads" {
  mkdir -p "$TEST_DIR/copy/bin" "$TEST_DIR/copy/lib"
  cp "$GH_WRAPPER" "$TEST_DIR/copy/bin/gh"
  cp "$REPO_ROOT/lib/strip-agent-attribution.sh" "$TEST_DIR/copy/lib/"
  run "$TEST_DIR/copy/bin/gh" issue comment 3 -R octo/tool --body "clean text"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh-public-leak.sh"* ]]
  [ ! -f "$GH_POSTED" ]
  run "$TEST_DIR/copy/bin/gh" pr view 8 -R octo/tool
  assert_posted
}

@test "a fork checkout is guarded when upstream is public and origin is private" {
  cd "$(make_checkout origin git@github.com:me/tool-fork.git upstream https://github.com/octo/tool.git)"
  STUB_PRIVATE_SLUGS="me/tool-fork" run "$GH_WRAPPER" pr comment 8 --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" == *"github.com/octo/tool"* ]]
}

@test "the gh-resolved base remote decides the target" {
  local dir
  dir="$(make_checkout origin git@github.com:me/tool-fork.git upstream https://github.com/octo/tool.git)"
  git -C "$dir" config remote.origin.gh-resolved base
  cd "$dir"
  STUB_PRIVATE_SLUGS="me/tool-fork" run "$GH_WRAPPER" pr comment 8 --body "zzwidgetcorp notes"
  assert_posted
}

@test "a github.com PR URL is guarded from an enterprise checkout" {
  cd "$(make_checkout origin git@code.widgetco-sso.net:team/app.git)"
  run "$GH_WRAPPER" pr comment https://github.com/octo/tool/pull/8 --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" != *"different origin host"* ]]
}

@test "an unqualified public repo from an enterprise checkout gets a host hint" {
  cd "$(make_checkout origin git@code.widgetco-sso.net:team/app.git)"
  run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" == *"public github.com/octo/tool"* ]]
  [[ "$output" == *"different origin host"* && "$output" == *"--repo HOST/OWNER/REPO"* ]]
  [[ "$output" != *"code.widgetco-sso.net"* ]]
}

@test "an explicit public repo from an enterprise checkout gets no host hint" {
  cd "$(make_checkout origin git@code.widgetco-sso.net:team/app.git)"
  run "$GH_WRAPPER" pr edit 8 --repo github.com/octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" != *"different origin host"* ]]
  GH_HOST=github.com run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" != *"different origin host"* ]]
}

@test "an unqualified public repo from a public checkout gets no host hint" {
  cd "$(make_checkout origin git@github.com:octo/tool.git)"
  run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" != *"different origin host"* ]]
}

@test "a local origin or an unknown SSH alias gets no origin host hint" {
  cd "$(make_checkout origin relative/path/tool.git)"
  run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" != *"different origin host"* ]]

  mkdir "$TEST_DIR/bin"
  printf '#!/bin/bash\ntouch "$SSH_CALLED"\n' > "$TEST_DIR/bin/ssh"
  chmod +x "$TEST_DIR/bin/ssh"
  export PATH="$TEST_DIR/bin:$PATH" SSH_CALLED="$TEST_DIR/ssh-called"
  git remote set-url origin git@unknown-test-alias:team/app.git
  run "$GH_WRAPPER" pr edit 8 --repo octo/tool --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  [[ "$output" != *"different origin host"* ]]
  [ ! -f "$SSH_CALLED" ]
}

# ── Enterprise and private targets stay untouched ────────────────────

@test "an enterprise target via -R HOST/OWNER/REPO is not scanned" {
  run "$GH_WRAPPER" pr edit 8 -R code.widgetco-sso.net/team/app --body "Set up zzwidgetcorp in $HOME/apps."
  assert_posted
  no_visibility_lookup
}

@test "an enterprise target via GH_HOST or GH_REPO is not scanned" {
  GH_HOST=code.widgetco-sso.net run "$GH_WRAPPER" issue comment 3 -R team/app --body "zzwidgetcorp notes"
  assert_posted
  rm -f "$GH_POSTED"
  GH_REPO=code.widgetco-sso.net/team/app run "$GH_WRAPPER" issue comment 3 --body "zzwidgetcorp notes"
  assert_posted
  no_visibility_lookup
}

@test "an enterprise checkout remote is not scanned" {
  cd "$(make_checkout origin git@code.widgetco-sso.net:team/app.git)"
  run "$GH_WRAPPER" issue comment 3 --body "zzwidgetcorp notes from $HOME/apps"
  assert_posted
  no_visibility_lookup
}

@test "an enterprise PR URL is not scanned from a public checkout" {
  cd "$(make_checkout origin git@github.com:fyodoriv/agentbrew.git)"
  run "$GH_WRAPPER" pr comment https://code.widgetco-sso.net/team/app/pull/8 --body "zzwidgetcorp notes"
  assert_posted
  no_visibility_lookup
}

@test "gh api without --hostname goes to the only signed-in enterprise host" {
  cat > "$GH_CONFIG_DIR/hosts.yml" <<'YML'
code.widgetco-sso.net:
    user: octo-corp
YML
  run "$GH_WRAPPER" api -X POST repos/team/app/issues/1/comments -f "body=zzwidgetcorp notes"
  assert_posted
  no_visibility_lookup
  rm -f "$GH_POSTED"
  run "$GH_WRAPPER" api --hostname code.widgetco-sso.net -X POST repos/team/app/issues/1/comments -f "body=zzwidgetcorp"
  assert_posted
}

@test "a private github.com repo is not blocked" {
  STUB_VISIBILITY=private run "$GH_WRAPPER" pr edit 8 -R octo/private-notes --body "zzwidgetcorp notes"
  assert_posted
}

@test "a listed public repo is guarded with no lookup, even if the API says private" {
  STUB_VISIBILITY=private run "$GH_WRAPPER" pr edit 8 -R fyodoriv/agentbrew --body "zzwidgetcorp notes"
  assert_blocked "body: private-pattern match"
  no_visibility_lookup
}

# ── Clean and read-only calls ────────────────────────────────────────

@test "a clean write to a public repo goes through with no lookup" {
  run "$GH_WRAPPER" pr edit 8 -R octo/tool --body "Plain text."
  assert_posted
  no_visibility_lookup
}

@test "placeholders and public hosts are not private references" {
  # shellcheck disable=SC2016
  run "$GH_WRAPPER" pr comment 8 -R octo/tool --body 'Paths: /Users/<you>/src, ~/apps, /Users/$USER/x, /home/runner/work, /Users/Shared/x.
Hosts: github.example.com, raw.githubusercontent.com, docs.github.com, https://github.com/octo/tool.
Remote: git@github.com:octo/tool.git and ssh://git@github.example.com/team/app.
Actions: ${{ github.event.pull_request.number }} and github.event.repository.name.'
  assert_posted
}

@test "read-only commands make no lookup and post" {
  run "$GH_WRAPPER" pr view 8 -R octo/tool
  assert_posted
  run "$GH_WRAPPER" api repos/octo/tool/pulls/1
  assert_posted
  run "$GH_WRAPPER" api -X GET search/issues -f "q=zzwidgetcorp"
  assert_posted
  run "$GH_WRAPPER" api graphql -f 'query=query { viewer { login } }' -f "note=zzwidgetcorp"
  assert_posted
  no_visibility_lookup
}

@test "stdin still reaches gh after the guard reads it" {
  run bash -c 'printf "clean comment" | "$0" api -X POST repos/octo/tool/issues/1/comments -F body=@-' "$GH_WRAPPER"
  assert_posted
  [ "$(cat "$GH_STDIN")" = "clean comment" ]
  run bash -c 'printf "clean body" | "$0" issue comment 3 -R octo/tool --body-file -' "$GH_WRAPPER"
  assert_posted
  [ "$(cat "$GH_BODY")" = "clean body" ]
}

@test "owner writes still need a pattern file with a substitute public list" {
  _sign_in_as_owner
  rm -f "$PATTERN_FILE"
  run env -u BATS_TEST_FILENAME DOTFILES_PUBLIC_PUSH_ALLOWLIST=/dev/null \
    "$GH_WRAPPER" pr comment 8 -R fyodoriv/careerbrew --body "plain text"
  assert_blocked "pattern file"
}

# ── Release asset contents (issue #1154) ─────────────────────────────

@test "blocks a private term inside a release asset" {
  printf 'host list: zzwidgetcorp\n' > "$TEST_DIR/notes.txt"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/notes.txt"
  assert_blocked "asset contents: private-pattern match"
  run "$GH_WRAPPER" release create v1.0.0 -R octo/tool "$TEST_DIR/notes.txt#Build log"
  assert_blocked "asset contents: private-pattern match"
}

@test "refuses a release asset that is not text" {
  printf 'abc\000def\n' > "$TEST_DIR/tool.bin"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/tool.bin"
  assert_blocked "not readable as text"
  [[ "$output" == *"dotfiles leak allow --once"* ]]
  printf 'caf\351\n' > "$TEST_DIR/latin.txt"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/latin.txt"
  assert_blocked "not readable as text"
}

@test "refuses a release asset over the size limit or not a regular file" {
  head -c 10485761 /dev/zero | tr '\0' 'a' > "$TEST_DIR/big.log"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/big.log"
  assert_blocked "larger than 10 MiB"
  mkdir "$TEST_DIR/dist"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/dist"
  assert_blocked "not a regular file"
}

@test "a person's one-time grant lets a binary release asset through" {
  mkdir -p "$HOME/.local/state/dotfiles"
  printf 'any %s\n' "$(( $(date +%s) + 600 ))" > "$HOME/.local/state/dotfiles/leak-allow-once"
  printf 'abc\000def\n' > "$TEST_DIR/tool.bin"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/tool.bin"
  assert_posted
}

@test "clean release assets and private targets still post" {
  printf 'Fixture build log.\n' > "$TEST_DIR/build.log"
  : > "$TEST_DIR/empty.txt"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/build.log" "$TEST_DIR/empty.txt"
  assert_posted
  rm -f "$GH_POSTED"
  printf 'abc\000zzwidgetcorp\n' > "$TEST_DIR/tool.bin"
  STUB_VISIBILITY=private run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/tool.bin"
  assert_posted
}

# ── gh aliases (issue #1154) ─────────────────────────────────────────

# Make the stub answer "gh alias list" in gh's own output format.
_with_aliases() {
  export GH_ALIASES="$TEST_DIR/aliases.yml"
  cat > "$GH_ALIASES"
  mv "$GH_STUB" "$GH_STUB.base"
  cat > "$GH_STUB" <<'STUB'
#!/bin/bash
if [ "$1 $2" = "alias list" ]; then
  [ -z "${STUB_ALIAS_FAIL:-}" ] || exit 1
  cat "$GH_ALIASES"
  exit 0
fi
exec "$0.base" "$@"
STUB
  chmod +x "$GH_STUB"
}

@test "a gh alias for a read-only command runs as typed" {
  _with_aliases <<'YML'
co: pr checkout
pv: pr view
pr mine: pr list --author octo
get: api repos/octo/tool
YML
  local call
  for call in "co 8" "pv 8 -R octo/tool" "pr mine" "get" "-R octo/tool pv 8"; do
    rm -f "$GH_POSTED"
    # shellcheck disable=SC2086
    run "$GH_WRAPPER" $call
    assert_posted
    [ "$(cat "$GH_POSTED")" = "$call" ]
  done
  no_visibility_lookup
}

@test "every other gh alias asks for the full command" {
  _with_aliases <<'YML'
ic: issue create
say: issue comment 3 -R octo/tool --body "$1"
pr mine: pr comment 8 -R octo/tool
chain: ic --repo octo/tool
quoted: pr list --search 'is:open'
boom: '!gh issue create --title "$1"'
look: '!gh pr list'
two: |
    !gh pr list
    gh issue close 1
get: api repos/octo/tool/issues
YML
  local name
  for name in ic say "pr mine" chain quoted boom look two; do
    # shellcheck disable=SC2086
    run "$GH_WRAPPER" $name hello
    assert_blocked "write the full gh command"
  done
  run "$GH_WRAPPER" -R octo/tool ic --title "Fixture title"
  assert_blocked "write the full gh command"
  run "$GH_WRAPPER" get -f "title=Fixture"
  assert_blocked "write the full gh command"
}

@test "a word that is no alias runs as typed" {
  _with_aliases <<'YML'
ic: issue create
YML
  run "$GH_WRAPPER" my-extension --flag value
  assert_posted
  [ "$(cat "$GH_POSTED")" = "my-extension --flag value" ]
}

@test "an alias list that cannot be read or parsed refuses an unknown command" {
  _with_aliases <<'YML'
ic: issue create
YML
  STUB_ALIAS_FAIL=1 run "$GH_WRAPPER" ic --title "Fixture title"
  assert_blocked "write the full gh command"
  printf 'not an alias line\n' > "$GH_ALIASES"
  run "$GH_WRAPPER" ic --title "Fixture title"
  assert_blocked "write the full gh command"
}

@test "built-in read commands do not ask for the alias list" {
  run "$GH_WRAPPER" pr view 8 -R octo/tool
  assert_posted
  run "$GH_WRAPPER" run list
  assert_posted
  ! grep -q '^alias list' "$GH_CALLS"
}

# ── Projects and workflow inputs (issue #1154) ───────────────────────

@test "blocks a private term in any value of a project write" {
  local call
  for call in "item-create 1 --owner octo --title" "item-edit --id PVTI_abc --body" \
    "create --owner octo --title" "edit 1 --readme" "item-edit --id PVTI_abc --text" \
    "item-edit --id PVTI_abc --value" "field-create 1 --data-type TEXT --name" \
    "item-create 1 --a-new-flag"; do
    # shellcheck disable=SC2086
    run "$GH_WRAPPER" project $call "zzwidgetcorp rollout"
    assert_blocked "private-pattern match"
  done
  run "$GH_WRAPPER" project item-edit --id PVTI_abc "--value=zzwidgetcorp"
  assert_blocked "private-pattern match"
  run "$GH_WRAPPER" project item-create 1 --body "- zzwidgetcorp"
  assert_blocked "private-pattern match"
}

@test "clean project writes and project reads still run" {
  run "$GH_WRAPPER" project item-create 1 --owner octo --title "Fixture task" -t "{{.id}}"
  assert_posted
  rm -f "$GH_POSTED"
  run "$GH_WRAPPER" project item-edit --id PVTI_abc --field-id PVTF_abc --number 3 --value true
  assert_posted
  rm -f "$GH_POSTED"
  run "$GH_WRAPPER" project item-list 1 --owner zzwidgetcorp
  assert_posted
}

@test "blocks a private term in workflow run inputs" {
  local call
  for call in "-f note=zzwidgetcorp" "--raw-field=title=zzwidgetcorp" \
    "-fnote=zzwidgetcorp" "--ref zzwidgetcorp" "--a-new-flag zzwidgetcorp"; do
    # shellcheck disable=SC2086
    run "$GH_WRAPPER" workflow run ci.yml -R octo/tool $call
    assert_blocked "private-pattern match"
  done
  printf 'zzwidgetcorp\n' > "$TEST_DIR/input.txt"
  run "$GH_WRAPPER" workflow run ci.yml -R octo/tool -F "note=@$TEST_DIR/input.txt"
  assert_blocked "private-pattern match"
  local json
  for json in '{"note":"zzwidgetcorp"}' '{"zzwidgetcorp":"x"}' '{"note":"zz\u0077idgetcorp"}'; do
    run bash -c 'printf "%s" "$1" | "$0" workflow run ci.yml -R octo/tool --json' "$GH_WRAPPER" "$json"
    assert_blocked "input: private-pattern match"
  done
}

@test "clean workflow run inputs still reach gh" {
  run "$GH_WRAPPER" workflow run ci.yml -R octo/tool --ref main -f "name=fixture" -f "who=@octocat" -f "count=3"
  assert_posted
  run bash -c 'printf "{\"name\":\"fixture\"}" | "$0" workflow run ci.yml -R octo/tool --json' "$GH_WRAPPER"
  assert_posted
  [ "$(cat "$GH_STDIN")" = '{"name":"fixture"}' ]
}

# ── Flags before the command word (issue #1154) ──────────────────────

@test "blocks a private title when a flag comes before the command" {
  local call flags
  for flags in "-R octo/tool" "-Rocto/tool" "-R=octo/tool" "--repo octo/tool" \
    "--repo=octo/tool" "--hostname github.com -R octo/tool"; do
    for call in "pr create" "pr comment 8" "issue create" "release create v1"; do
      # shellcheck disable=SC2086
      run "$GH_WRAPPER" $flags $call --title "zzwidgetcorp rollout"
      assert_blocked "title: private-pattern match"
    done
    # shellcheck disable=SC2086
    run "$GH_WRAPPER" pr $flags edit 8 --title "zzwidgetcorp rollout"
    assert_blocked "title: private-pattern match"
  done
}

@test "a clean write with a flag first posts, and a read runs as typed" {
  run "$GH_WRAPPER" -R octo/tool issue create --title "Fixture title" --body "Plain."
  assert_posted
  [[ "$(cat "$GH_POSTED")" == "issue create -R octo/tool --title Fixture title"* ]]
  run "$GH_WRAPPER" -R octo/tool pr view 1
  assert_posted
  [ "$(cat "$GH_POSTED")" = "-R octo/tool pr view 1" ]
}

# ── Release asset names and folders (issue #1154) ────────────────────

@test "refuses a release asset pattern and a folder it cannot list" {
  printf 'Fixture notes.\n' > "$TEST_DIR/notes.txt"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/*.txt"
  assert_blocked "name the files one by one"
  mkdir "$TEST_DIR/locked"
  chmod 000 "$TEST_DIR/locked"
  run "$GH_WRAPPER" release upload v1.0.0 -R octo/tool "$TEST_DIR/locked/notes.txt"
  chmod 700 "$TEST_DIR/locked"
  assert_blocked "cannot be listed or read"
}

@test "public request rejects a quoted private mailbox" {
  echo "OSS_READINESS_PRIVATE_EMAIL_PATTERN='@private[.]example$'" >> "$PATTERN_FILE"
  run "$GH_WRAPPER" issue comment 3 --repo octo/tool --body 'Contact "hidden user"@private.example.'
  assert_blocked "body: private email"
  [[ "$output" != *private.example* ]]
}

@test "private request accepts a quoted private mailbox" {
  echo "OSS_READINESS_PRIVATE_EMAIL_PATTERN='@private[.]example$'" >> "$PATTERN_FILE"
  export STUB_VISIBILITY=private
  run "$GH_WRAPPER" issue comment 3 --repo octo/tool --body 'Contact "hidden user"@private.example.'
  assert_posted
}

@test "typed agent body retains its stdin reference and bytes" {
  export CODEX_AGENT=1
  printf 'hello\n\n' > expected
  run "$GH_WRAPPER" api repos/octo/tool/issues -F body=@- < expected
  assert_posted
  grep -q 'body=@-$' "$GH_POSTED"
  cmp expected "$GH_STDIN"
}

@test "repository creation follows the JSON body" {
  printf '{"private":false,"description":"zzwidgetcorp"}' > data
  run "$GH_WRAPPER" api user/repos -F private=true --input data
  assert_blocked 'private-pattern match'
  printf '{"private":true,"description":"zzwidgetcorp"}' > data
  run "$GH_WRAPPER" api user/repos --input data
  assert_posted
}

@test "owner expansion preserves the selected repository" {
  export GH_REPO=octo/base STUB_PRIVATE_SLUGS=octo/base
  run "$GH_WRAPPER" api 'repos/{owner}/tool/issues' -f title=zzwidgetcorp
  assert_blocked 'private-pattern match'
}

@test "repository publication checks the new visibility" {
  export STUB_VISIBILITY=private
  run "$GH_WRAPPER" api -X PATCH repos/octo/tool -F private=false -f description=zzwidgetcorp
  assert_blocked 'private-pattern match'
  printf '{"visibility":"public","description":"zzwidgetcorp"}' > data
  run "$GH_WRAPPER" api -X PATCH repos/octo/tool --input data
  assert_blocked 'private-pattern match'
}

@test "typed fields require explicit values when expansion is unknown" {
  run "$GH_WRAPPER" api repos/octo/tool/issues -F 'title={branch}'
  assert_blocked 'literal'
  run "$GH_WRAPPER" api -X GET repos/octo/tool/issues -F 'title={branch}'
  assert_posted
}

@test "redirected input retains its bytes" {
  printf '{"body":"hello"}\n\n' > expected
  run "$GH_WRAPPER" api repos/octo/tool/issues --input /dev/stdin < expected
  assert_posted
  cmp expected "$GH_STDIN"
}

@test "GraphQL reads retain typed stdin and accept field aliases" {
  printf '{ viewer { login } }\n' > expected
  run "$GH_WRAPPER" api graphql -F query=@- -f note=zzwidgetcorp < expected
  assert_posted
  cmp expected "$GH_STDIN"
  run "$GH_WRAPPER" api graphql -f 'query={ mutation: viewer { login } }' -f note=zzwidgetcorp
  assert_posted
}

@test "only the final input is read and a leading dash is literal" {
  printf '{"title":"hello"}\n' > ./-data
  run "$GH_WRAPPER" api repos/octo/tool/issues --input missing --input=-data
  assert_posted
  [[ "$(cat "$GH_POSTED")" != *missing* ]]
  cmp ./-data "$GH_STDIN"
}

@test "inline filtering cleans up temporary payloads" {
  export TMPDIR="$TEST_DIR/tmp"
  mkdir "$TMPDIR"
  run "$GH_WRAPPER" issue comment 1 -R octo/tool --body hello
  assert_posted
  ! compgen -G "$TMPDIR/gh-wrapper-*"
}
