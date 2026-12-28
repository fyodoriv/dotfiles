#!/usr/bin/env bats
# The fast pass of the push scans (#1596) must refuse what the commit-by-commit
# scans refuse, with the same text. "Slow" is a copy of the hook with the fast
# pass turned off, so it reads every commit one by one.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
ZERO=0000000000000000000000000000000000000000

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_CONFIG_HOME="$TEST_DIR/home/.config"
  export GH_CONFIG_DIR="$TEST_DIR/gh-config" GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$TEST_DIR/no-hooks"
  unset OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN OSS_READINESS_ALLOWED_ROOTS
  unset OSS_READINESS_SCAN_LIST OSS_READINESS_TRUSTED_TIPS OSS_READINESS_PLAN_DIR
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness" "$TEST_DIR/no-hooks" "$TEST_DIR/bin"
  ENV_FILE="$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
  cat > "$ENV_FILE" <<EOF
OSS_READINESS_INTERNAL_PATTERN='zz-fixture-private'
OSS_READINESS_PRIVATE_EMAIL_PATTERN='@private\.example$'
OSS_READINESS_PATTERN_VERSION=$(cat "$REPO_ROOT/config/oss-readiness-min-version")
EOF

  # The slow copy: the two lists of the hook and the secret list stay whole.
  SLOW="$TEST_DIR/slow"
  mkdir -p "$SLOW"
  cp -R "$REPO_ROOT/git-hooks" "$REPO_ROOT/lib" "$REPO_ROOT/config" "$SLOW/"
  sed -i.bak 's|_list="$marker_dir/merges"|_list="$marker_dir/commits"|' "$SLOW/git-hooks/pre-push"
  sed -i.bak "s|printf '%s\\\\n' \"\$dir/merges\"|printf '%s\\\\n' \"\$commits\"|" "$SLOW/lib/oss-readiness.sh"
  [ "$(grep -c '_list="$marker_dir/merges"' "$SLOW/git-hooks/pre-push")" -eq 0 ]
  # The file scan reads every file one by one.
  sed -i.bak 's/|| files=()$/|| :/' "$SLOW/git-hooks/pre-push"
  [ "$(grep -c '|| files=()$' "$SLOW/git-hooks/pre-push")" -eq 0 ]
  [ "$(grep -c '|| files=()$' "$REPO_ROOT/git-hooks/pre-push")" -eq 1 ]
  [ "$(grep -cF '"$dir/merges"' "$REPO_ROOT/lib/oss-readiness.sh")" -gt \
    "$(grep -cF '"$dir/merges"' "$SLOW/lib/oss-readiness.sh")" ]

  REPO="$TEST_DIR/repo"
  git init --quiet --initial-branch=main "$REPO"
  git -C "$REPO" config user.name "Stream Test"
  git -C "$REPO" config user.email "public@example.test"
  git -C "$REPO" config commit.gpgsign false
  mkdir -p "$REPO/lib"
  : > "$REPO/lib/oss-readiness.sh"
  printf 'base\n' > "$REPO/a.txt"
  _commit "chore: base"
  BASE="$(git -C "$REPO" rev-parse HEAD)"
  # The destination holds the base.
  git init --quiet --bare --initial-branch=main "$TEST_DIR/dest.git"
  git -C "$REPO" push --quiet "$TEST_DIR/dest.git" main
}

teardown() {
  rm -rf "$TEST_DIR"
}

_commit() {
  git -C "$REPO" add -A
  git -C "$REPO" commit --quiet --allow-empty -m "$@"
}

# A file that one commit adds and the next removes: only the history shows it.
# $1 is the name, $2 the content as a printf format.
_added_then_removed() {
  # shellcheck disable=SC2059
  printf "$2" > "$REPO/$1"
  _commit "test: add"
  git -C "$REPO" rm --quiet -- "$1"
  _commit "test: remove"
}

# Runs the hook under "$1" for the commits after the base.
_hook() {
  run bash -c 'cd "$1" && printf "refs/heads/main %s refs/heads/main %s\n" "$2" "$3" |
    "$4" origin "$5"' _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$BASE" "$1/git-hooks/pre-push" \
    "$TEST_DIR/dest.git"
}

# Both hooks exit with "$1" and print the same text.
_same_as_slow() {
  local slow_output slow_status
  _hook "$SLOW"
  slow_output="$output" slow_status="$status"
  _hook "$REPO_ROOT"
  [ "$slow_status" -eq "$1" ] || { echo "slow: $slow_status $slow_output"; return 1; }
  [ "$status" -eq "$slow_status" ] || { echo "fast: $status $output"; return 1; }
  [ "$output" = "$slow_output" ] || { printf 'slow:\n%s\nfast:\n%s\n' "$slow_output" "$output"; return 1; }
}

@test "fast pass: a clean push passes" {
  printf 'clean\n' > "$REPO/b.txt"
  _commit "feat: clean"
  _commit "chore: empty"
  _same_as_slow 0
}

@test "fast pass: a private added line" {
  _added_then_removed f.txt 'see zz-fixture-private\n'
  _same_as_slow 1
  [[ "$output" == *"1 commit(s) in the push add lines"* ]]
}

@test "fast pass: a private commit message" {
  _commit "docs: zz-fixture-private"
  _same_as_slow 1
  [[ "$output" == *"1 commit(s) in the push add lines"* ]]
}

@test "fast pass: a private message in a stored encoding" {
  local tree commit term
  # Only the text that Git converts to UTF-8 holds this term.
  term="zz-caf$(printf '\303\251')"
  sed -i.bak "s/^OSS_READINESS_INTERNAL_PATTERN=.*/OSS_READINESS_INTERNAL_PATTERN='$term'/" "$ENV_FILE"
  tree="$(git -C "$REPO" rev-parse 'HEAD^{tree}')"
  commit="$(printf 'tree %s\nparent %s\nauthor a <a@example.test> 1 +0000\ncommitter a <a@example.test> 1 +0000\nencoding ISO-8859-1\n\nzz-caf\351\n' \
    "$tree" "$BASE" | git -C "$REPO" hash-object -t commit -w --stdin)"
  git -C "$REPO" update-ref HEAD "$commit"
  _same_as_slow 1
}

@test "fast pass: a term at the start of a line in an extra header of a commit" {
  local tree commit
  sed -i.bak "s/^OSS_READINESS_INTERNAL_PATTERN=.*/OSS_READINESS_INTERNAL_PATTERN='^zz-fixture-private'/" "$ENV_FILE"
  tree="$(git -C "$REPO" rev-parse 'HEAD^{tree}')"
  commit="$(printf 'tree %s\nparent %s\nauthor a <a@example.test> 1 +0000\ncommitter a <a@example.test> 1 +0000\nmergetag object %s\n type commit\n tag v1\n tagger a <a@example.test> 1 +0000\n \n zz-fixture-private note\n\ntest: clean\n' \
    "$tree" "$BASE" "$BASE" | git -C "$REPO" hash-object -t commit -w --stdin)"
  git -C "$REPO" update-ref HEAD "$commit"
  _same_as_slow 1
  [[ "$output" == *"1 commit(s) in the push add lines"* ]]
}

@test "fast pass: a file and a message that quote a missing object pass" {
  local line
  line="$(printf 'a%.0s' {1..40}) missing"
  printf '%s\n' "$line" > "$REPO/log.txt"
  _commit "test: add" -m "$line"
  _same_as_slow 0
}

# Stand-ins for macOS "tr", "awk" and "sed", which stop on bytes that are not
# UTF-8 outside the C locale. CI runs on Linux, where they read any byte.
@test "push scan: bytes that are not UTF-8 pass, and are read in the C locale" {
  local tool
  git -C "$REPO" checkout --quiet -b side
  printf 'caf\351 side\n' > "$REPO/side.txt"
  _commit "feat: side"
  git -C "$REPO" checkout --quiet main
  printf 'caf\351\n' > "$REPO/latin1.txt"
  printf '\211PNG\r\n\032\n\0\0\377' > "$REPO/picture.png"
  _commit "test: bytes"
  git -C "$REPO" merge --quiet --no-ff --no-commit side
  printf 'caf\351 merge\n' > "$REPO/merged.txt"
  _commit "merge: side"
  git -C "$REPO" tag -a v1 -m "$(printf 'caf\351')"
  for tool in tr awk sed; do
    cat > "$TEST_DIR/bin/$tool" <<EOF
#!/bin/bash
# The calls that read pushed bytes.
case "\$*" in
  *'\\00'* | *'diff --git'* | *private-ref-markers* | *dotfiles-secret-allowlist* | \\
    *'s/^/+/'* | *'1,2d'* | *'^tagger '* | *'s/^tag '* | *'s/^object '*)
    [ "\${LC_ALL:-}" = C ] || { echo "$tool: illegal byte sequence" >&2; exit 1; } ;;
esac
exec "$(command -v "$tool")" "\$@"
EOF
    chmod +x "$TEST_DIR/bin/$tool"
  done
  export PATH="$TEST_DIR/bin:$PATH"
  unset LC_ALL

  _hook "$REPO_ROOT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  run bash -c 'cd "$1" && printf "refs/tags/v1 %s refs/tags/v1 %s\n" "$2" "$3" | "$4" origin "$5"' \
    _ "$REPO" "$(git -C "$REPO" rev-parse v1)" "$ZERO" "$REPO_ROOT/git-hooks/pre-push" "$TEST_DIR/dest.git"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "fast pass: a private author email" {
  GIT_AUTHOR_EMAIL=someone@private.example git -C "$REPO" commit --quiet --allow-empty -m 'test: identity'
  _same_as_slow 1
  [[ "$output" == *"Private author or committer emails"* ]]
}

@test "fast pass: a private file name" {
  _added_then_removed zz-fixture-private.txt 'clean\n'
  _same_as_slow 1
}

@test "fast pass: a private name with quotes and a line break" {
  _added_then_removed $'say "zz-fixture-private"\nmore.txt' 'clean\n'
  _same_as_slow 1
}

@test "fast pass: a root commit that is not approved" {
  printf "OSS_READINESS_ALLOWED_ROOTS='1111111111111111111111111111111111111111'\n" >> "$ENV_FILE"
  _commit "chore: empty"
  _same_as_slow 1
  [[ "$output" == *"unapproved root commit"* ]]
}

@test "fast pass: a private line that only a merge adds" {
  git -C "$REPO" checkout --quiet -b side
  printf 'side\n' > "$REPO/side.txt"
  _commit "feat: side"
  git -C "$REPO" checkout --quiet main
  printf 'main\n' > "$REPO/main.txt"
  _commit "feat: main"
  git -C "$REPO" merge --quiet --no-ff --no-commit side
  printf 'zz-fixture-private\n' > "$REPO/evil.txt"
  _commit "merge: side"
  git -C "$REPO" rm --quiet evil.txt
  _commit "test: remove"
  _same_as_slow 1
}

@test "fast pass: a binary file with a NUL byte" {
  _added_then_removed f.bin 'data\0zz-fixture-private\n'
  _same_as_slow 1
}

@test "fast pass: a line with a carriage return" {
  _added_then_removed f.txt 'zz-fixture-private\r\n'
  _same_as_slow 1
}

@test "fast pass: a line and a message with no final newline" {
  _added_then_removed f.txt 'zz-fixture-private'
  git -C "$REPO" commit --quiet --allow-empty --cleanup=verbatim -m 'test: zz-fixture-private'
  _same_as_slow 1
  [[ "$output" == *"2 commit(s) in the push add lines"* ]]
}

@test "fast pass: a very long line" {
  { head -c 2000000 /dev/zero | tr '\0' x; printf 'zz-fixture-private\n'; } > "$REPO/long.txt"
  _commit "test: add"
  git -C "$REPO" rm --quiet long.txt
  _commit "test: remove"
  _same_as_slow 1
}

@test "fast pass: a home path in a line and a host in a message" {
  local user="zz""corpuser"
  _added_then_removed f.txt "cache at /Users/$user/x\\n"
  _commit "docs: mirror of github.zz""widget.net/team/repo"
  _same_as_slow 1
  [[ "$output" == *"2 private reference(s)"* ]]
}

# The token is built at run time, so this file holds none.
@test "fast pass: a token in a text file, also next to a binary file" {
  local token
  token="ghp_$(printf 'a%.0s' {1..36})"
  printf 'data\0\n' > "$REPO/f.bin"
  _added_then_removed f.txt "$token\\n"
  _same_as_slow 1
  [[ "$output" == *"hardcoded secrets"*"f.txt"* ]]
}

@test "fast pass: a Git stream that is short or fails stops the push" {
  local call action
  printf 'clean\n' > "$REPO/b.txt"
  _commit "feat: clean"
  export PATH="$TEST_DIR/bin:$PATH"
  # Each pattern names one stream of the fast pass.
  for call in '--parents --stdin' '--unified=0' '--name-status' 'cat-file --batch ' \
    '--format=%H%n%B' '--always' '--batch=%(objectname)' '--batch-check=%(objectname) %(objecttype)'; do
    for action in 'exit 0' 'exit 128'; do
      printf '#!/bin/bash\n[[ " $* " != *%q* ]] || %s\nexec "%s" "$@"\n' \
        "$call" "$action" "$(PATH="${PATH#*:}" command -v git)" > "$TEST_DIR/bin/git"
      chmod +x "$TEST_DIR/bin/git"

      _hook "$REPO_ROOT"

      [ "$status" -ne 0 ] || { echo "$call, $action: passed"; return 1; }
      [[ "$output" == *"scan failed"* ]] || { echo "$call, $action: $output"; return 1; }
    done
  done
}

@test "push scan: a symlink that becomes a file is a changed file" {
  ln -s a.txt "$REPO/link"
  _commit "test: add link"
  git -C "$REPO" push --quiet "$TEST_DIR/dest.git" main
  BASE="$(git -C "$REPO" rev-parse HEAD)"
  rm "$REPO/link"
  printf 'zz-fixture-private\n' > "$REPO/link"
  _commit "test: link to file"
  [[ "$(git -C "$REPO" diff-tree --no-commit-id -r --name-status HEAD)" == T$'\t'link ]]
  _same_as_slow 1
  [[ "$output" == *"1 file(s) in the push match"*"link"* ]]
}

@test "push scan: a symlink target that matches" {
  ln -s zz-fixture-private "$REPO/link"
  _commit "test: add link"
  _same_as_slow 1
  [[ "$output" == *"1 file(s) in the push match"*"link"* ]]
}

@test "push scan: a name with a line break and a tab is printed quoted" {
  local name=$'bad\tname\nhere.txt' quoted
  printf 'zz-fixture-private\n' > "$REPO/$name"
  _commit "test: add"
  printf -v quoted '%q' "$name"
  _same_as_slow 1
  [[ "$output" == *"$quoted"* ]]
  [[ "$output" != *"$name"* ]]
}

@test "push scan: every ref of one push is scanned" {
  git -C "$REPO" checkout --quiet -b one
  printf 'clean\n' > "$REPO/one.txt"
  _commit "feat: one"
  git -C "$REPO" checkout --quiet -b two main
  printf 'zz-fixture-private\n' > "$REPO/two.txt"
  _commit "feat: two"

  run bash -c 'cd "$1" && printf "refs/heads/one %s refs/heads/one %s\nrefs/heads/two %s refs/heads/two %s\n" "$2" "$4" "$3" "$4" |
    "$5" origin "$6"' _ "$REPO" "$(git -C "$REPO" rev-parse one)" "$(git -C "$REPO" rev-parse two)" "$BASE" \
    "$REPO_ROOT/git-hooks/pre-push" "$TEST_DIR/dest.git"

  [ "$status" -eq 1 ]
  [[ "$output" == *"two.txt"* && "$output" != *"one.txt"* ]]
}

@test "push scan: NUL ends a line, in a file and in the history" {
  sed -i.bak "s/^OSS_READINESS_INTERNAL_PATTERN=.*/OSS_READINESS_INTERNAL_PATTERN='zz-fixture-private\$'/" "$ENV_FILE"
  printf 'zz-fixture-private\0tail\n' > "$REPO/f.bin"
  _commit "test: add"
  # No public tip: the destination does not answer for this new branch.
  run bash -c 'cd "$1" && printf "refs/heads/main %s refs/heads/topic %s\n" "$2" "$3" | "$4" origin "$5"' \
    _ "$REPO" "$(git -C "$REPO" rev-parse HEAD)" "$ZERO" "$REPO_ROOT/git-hooks/pre-push" "$TEST_DIR/missing.git"
  [ "$status" -eq 1 ]
  [[ "$output" == *"file(s) in the push match"*"f.bin"* ]]
  [[ "$output" == *"commit(s) in the push add lines"* ]]

  git -C "$REPO" rm --quiet f.bin
  _commit "test: remove"
  _same_as_slow 1
  [[ "$output" == *"1 commit(s) in the push add lines"* ]]
}

@test "tree count: a signal leaves no work folder" {
  export TMPDIR="$TEST_DIR/tmp"
  mkdir -p "$TMPDIR"
  printf '#!/bin/bash\n[ "$1 $2" != "cat-file blob" ] || { kill -TERM "$PPID"; exit 0; }\nexec "%s" "$@"\n' \
    "$(command -v git)" > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"

  run bash -c 'cd "$1" && PATH="$2:$PATH" && source "$3" && OSS_READINESS_INTERNAL_PATTERN=zz oss_readiness_count_tree_refs HEAD' \
    _ "$REPO" "$TEST_DIR/bin" "$REPO_ROOT/lib/oss-readiness.sh"

  [ "$status" -eq 143 ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "fast pass: a clean push reads no commit one by one" {
  local n
  for n in 1 2 3 4 5 6; do
    printf '%s\n' "$n" > "$REPO/file-$n.txt"
    _commit "feat: $n"
  done
  printf '#!/bin/bash\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$TEST_DIR/git-calls" "$(command -v git)" \
    > "$TEST_DIR/bin/git"
  chmod +x "$TEST_DIR/bin/git"
  export PATH="$TEST_DIR/bin:$PATH"

  _hook "$REPO_ROOT"

  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run grep -cE ' show --root|rev-list --parents -n 1|cat-file commit ' "$TEST_DIR/git-calls"
  [ "$output" = 0 ]
}

_picture() {
  python3 - "$REPO/image" "$1" <<'PY'
import struct, sys, zlib

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

marker = b"zz-fixture-private"
mode = sys.argv[2]
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", len(marker), 1, 8, 0, 0, 0, 0))
if mode == "text":
    png += chunk(b"tEXt", b"Title\0" + marker)
if mode == "compressed":
    png += chunk(b"zTXt", b"Title\0\0" + zlib.compress(marker))
if mode == "corrupt":
    png += chunk(b"zTXt", b"Title\0\0bad stream" + marker)
if mode == "large":
    png += chunk(b"raNd", bytes(20_000_000))
pixels = marker if mode in ("pixels", "broken", "large") else bytes(len(marker))
png += chunk(b"IDAT", zlib.compress(b"\0" + pixels, 0))
if mode != "broken":
    png += chunk(b"IEND", b"")
if mode == "tail":
    png += marker
open(sys.argv[1], "wb").write(png)
PY
  _commit "test: picture"
}

@test "picture pixels do not stop a push" {
  _picture pixels
  _same_as_slow 0
}

@test "picture text stops a push and identifies the picture" {
  _picture text
  _hook "$REPO_ROOT"
  [ "$status" -ne 0 ]
  [[ "$output" == *picture*image* ]]
  [[ "$output" != *zz-fixture-private* ]]
}

@test "a picture over 20 MB keeps the full scan" {
  _picture large
  _hook "$REPO_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *picture*image* ]]
}

@test "text behind a picture blocks the push" {
  _picture tail
  _same_as_slow 1
  [[ "$output" == *picture*image* ]]
}

@test "unreadable compressed picture text blocks the push" {
  _picture corrupt
  local oid
  oid="$(git -C "$REPO" rev-parse HEAD:image)"
  _hook "$REPO_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unreadable picture text"*"$oid"* ]]
  [[ "$output" != *"bad stream"* && "$output" != *zz-fixture-private* ]]
  git -C "$REPO" rm -q image
  _commit "test: remove damaged image"
  _hook "$REPO_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unreadable picture text"*"$oid"* ]]
  [[ "$output" != *"bad stream"* && "$output" != *zz-fixture-private* ]]
}

@test "compressed picture text stops a push even after removal" {
  _picture compressed
  git -C "$REPO" rm -q image
  _commit "test: remove"
  _hook "$REPO_ROOT"
  [ "$status" -ne 0 ]
  [[ "$output" == *picture* ]]
}

@test "a truncated picture still gets a full scan" {
  _picture broken
  _same_as_slow 1
}

@test "one NUL in a log does not hide text even under a picture suffix" {
  printf 'log\0zz-fixture-private' > "$REPO/log.png"
  _commit "test: binary log"
  _same_as_slow 1
}

@test "UTF-16 with either BOM is checked at the tip and after deletion" {
  for endian in LE BE; do
    printf '\357\273\277zz-fixture-private' | iconv -f UTF-8 -t "UTF-16$endian" > "$REPO/log"
    _commit "test: encoded log"
    _same_as_slow 1
    git -C "$REPO" rm -q log
    _commit "test: remove"
    _same_as_slow 1
    BASE="$(git -C "$REPO" rev-parse HEAD)"
  done
}

@test "picture path is checked without printing the match" {
  _picture pixels
  git -C "$REPO" mv image zz-fixture-private.png
  _commit "test: rename"
  _hook "$REPO_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" != *zz-fixture-private* ]]
}

@test "missing picture interpreter keeps full pixel scan" {
  _picture pixels
  printf '#!/bin/sh\nexit 127\n' > "$TEST_DIR/bin/python3"
  chmod +x "$TEST_DIR/bin/python3"
  PATH="$TEST_DIR/bin:$PATH" _hook "$REPO_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *private-reference* ]]
}

@test "time a push of twenty synthetic screenshots" {
  python3 - "$REPO" <<'PY'
import random, struct, sys, zlib
from pathlib import Path

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

rng = random.Random(1599)
for i in range(20):
    rows = [b"\0" + (rng.randbytes(3840) if y % 6 == 0 else bytes(3840)) for y in range(720)]
    header = struct.pack(">IIBBBBB", 1280, 720, 8, 2, 0, 0, 0)
    Path(sys.argv[1], f"{i}.png").write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b""))
PY
  _commit "test: screenshots"
  # Time identical local pushes on the same runner while the PR base
  # still has the old hook. Keep the destinations independent.
  if [[ "${BATS_AFFECTED_BASE:-}" =~ ^[0-9a-f]{40}$ ]] &&
    ! git -C "$REPO_ROOT" cat-file -e "$BATS_AFFECTED_BASE:lib/picture_scan.py" 2>/dev/null; then
    mkdir "$TEST_DIR/before"
    git -C "$REPO_ROOT" archive "$BATS_AFFECTED_BASE" git-hooks lib config | tar -x -C "$TEST_DIR/before"
    cp -R "$TEST_DIR/dest.git" "$TEST_DIR/before.git"
    start="$(python3 -c 'import time; print(time.monotonic_ns())')"
    GIT_CONFIG_VALUE_0="$TEST_DIR/before/git-hooks" git -C "$REPO" push --quiet "$TEST_DIR/before.git" main
    echo "# base twenty screenshots $(( ($(python3 -c 'import time; print(time.monotonic_ns())') - start) / 1000000 )) ms" >&3
  fi
  start="$(python3 -c 'import time; print(time.monotonic_ns())')"
  GIT_CONFIG_VALUE_0="$REPO_ROOT/git-hooks" git -C "$REPO" push --quiet "$TEST_DIR/dest.git" main
  echo "# twenty screenshots $(( ($(python3 -c 'import time; print(time.monotonic_ns())') - start) / 1000000 )) ms" >&3
}

@test "all picture containers preserve metadata, unknown blocks and trailing bytes" {
  python3 - "$REPO_ROOT/lib" <<'PY'
import struct, sys, zlib
sys.path.insert(0, sys.argv[1])
from picture_scan import metadata

word = b"zz-fixture-private"
def le(n):
    return struct.pack("<I", n)
def be(n):
    return struct.pack(">I", n)
def chunk(tag, data):
    return be(len(data)) + tag + data + be(zlib.crc32(tag + data))
def png(extra):
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", be(len(word))+be(1)+bytes([8,0,0,0,0]))
            + extra + chunk(b"IDAT", zlib.compress(b"\0"+word, 0)) + chunk(b"IEND", b""))
def jpeg(extra):
    return (b"\xff\xd8" + extra + b"\xff\xc0\0\x0b\x08\0\1\0\1\1\1\x11\0"
            + b"\xff\xda\0\x08\1\1\0\0\x3f\0" + word + b"\xff\xd9")
def gif(extra):
    return (b"GIF89a" + b"\1\0"*2 + bytes(3) + extra + b"," + bytes(4)
            + b"\1\0"*2 + b"\0\2" + bytes([len(word)]) + word + b"\0;")
def webp(extra):
    frame = b"/" + bytes(4) + word
    body = b"WEBPVP8L" + le(len(frame)) + frame + b"\0" + extra
    return b"RIFF" + le(len(body)) + body

for make in (png, jpeg, gif, webp):
    clean = make(b"")
    assert word not in metadata(clean), make
    assert word in metadata(clean + word)
    assert word in (metadata(clean[:-1]) or clean[:-1])
    assert word in (metadata(clean + bytes(21 << 20)) or clean)
for tag in (b"eXIf", b"tEXt", b"raNd"):
    assert word in metadata(png(chunk(tag, b"Title\0"+word)))
for tag in (b"EXIF", b"XMP ", b"TEST"):
    assert word in metadata(webp(tag + le(len(word)) + word))
for tag in [*range(224,240), 254, 242]:
    assert word in metadata(jpeg(bytes([255,tag,0,len(word)+2])+word))
for ext in (b"!\xfe", b"!\xff\x0b"+bytes(11), b"!\xf0"):
    assert word in metadata(gif(ext + bytes([len(word)]) + word + b"\0"))
for flag in (0,1):
    payload = bytes([flag,0])+b"en\0\0"+(zlib.compress(word) if flag else word)
    assert word in metadata(png(chunk(b"iTXt", b"Title\0"+payload)))
split = chunk(b"tEXt", b"A\0"+word[:5])+chunk(b"tEXt", b"B\0"+word[5:])
assert word not in metadata(png(split))
hidden = chunk(b"zTXt", b"Title\0\0"+zlib.compress(b"hidden-text"))
assert b"hidden-text" in metadata(png(hidden)[:-1])
assert word in metadata(png(chunk(b"PLTE", word)))
for header in (b"\xff\xc0\0\x0b", b"\xff\xda\0\x08"):
    damaged = jpeg(b"").replace(header, header[:-1] + bytes([header[-1]+1]))
    assert word in metadata(damaged)
PY
}

# A gitlink names a commit from a different repository. Its object is absent.
_gitlink() {
  git -C "$REPO" update-index --add --cacheinfo "160000,$1,dependency"
  git -C "$REPO" commit --quiet -m "test: record dependency"
}

@test "adding a submodule skips the new file mode 160000 section" {
  _gitlink 1111111111111111111111111111111111111111
  # On the review branch, reproduce the refusal before checking the fix.
  # The old head is absent after squash merge and in shallow checkouts.
  local before=6d6f606e3a28c132b2714bb9e5de6cec7f14d259
  if [[ -n "${BATS_AFFECTED_BASE:-}" ]] && git -C "$REPO_ROOT" merge-base --is-ancestor "$before" HEAD 2>/dev/null; then
    mkdir "$TEST_DIR/review"
    git -C "$REPO_ROOT" archive "$before" git-hooks lib config | tar -x -C "$TEST_DIR/review"
    _hook "$TEST_DIR/review"
    [ "$status" -eq 1 ]
    [[ "$output" == *"picture or encoded text scan failed"* ]]
    echo "# adding submodule before fix: expected 0, got $status (picture reader failed)" >&3
  fi
  _same_as_slow 0
}

@test "changing a submodule skips the index mode 160000" {
  _gitlink 1111111111111111111111111111111111111111
  git -C "$REPO" push --quiet "$TEST_DIR/dest.git" main
  BASE="$(git -C "$REPO" rev-parse HEAD)"
  _gitlink 2222222222222222222222222222222222222222
  _same_as_slow 0
}

@test "invalid UTF-16 with a BOM keeps the normal byte scan" {
  printf '\377\376abc' > "$REPO/data"
  _commit "test: five bytes"
  _same_as_slow 0
  printf 'zz-fixture-private' >> "$REPO/data"
  _commit "test: append marker"
  _same_as_slow 1
  [[ "$output" == *"file(s) in the push match"*"data"* ]]
  [[ "$output" != *zz-fixture-private* ]]
}

@test "an odd final UTF-16 byte cannot hide earlier text at the tip or in history" {
  printf '\357\273\277zz-fixture-private' | iconv -f UTF-8 -t UTF-16LE > "$REPO/log"
  printf '\377' >> "$REPO/log"
  _commit "test: incomplete final character"
  local before=c0bfffccced74033ca7fee6987e788b0e6d6ea30
  if [[ -n "${BATS_AFFECTED_BASE:-}" ]] && git -C "$REPO_ROOT" merge-base --is-ancestor "$before" HEAD 2>/dev/null; then
    mkdir "$TEST_DIR/review"
    git -C "$REPO_ROOT" archive "$before" git-hooks lib config | tar -x -C "$TEST_DIR/review"
    _hook "$TEST_DIR/review"
    [ "$status" -eq 0 ]
    echo "# damaged UTF-16 before fix: expected 1, got $status" >&3
  fi
  _same_as_slow 1
  [[ "$output" == *"file(s) in the push match"*"log"* ]]
  git -C "$REPO" rm -q log
  _commit "test: remove encoded log"
  _same_as_slow 1
  [[ "$output" == *"1 commit(s) in the push add lines"* ]]
}

@test "odd-length UTF-16 over 64 KiB retains a word across decoder reads" {
  # The reader consumes a 12-byte prefix and then 64 KiB at a time.
  # Start the word at byte 65536 so the next read splits it.
  printf '\357\273\277%32767szz-fixture-private' '' | iconv -f UTF-8 -t UTF-16BE > "$REPO/log"
  printf '\001' >> "$REPO/log"
  _commit "test: incomplete large log"
  _same_as_slow 1
  [[ "$output" == *"file(s) in the push match"*"log"* ]]
  [[ "$output" != *zz-fixture-private* ]]
}

@test "mailmap email check adds no picture reader start" {
  _added_then_removed .mailmap 'Fixture <hidden@private.example> <safe@example.test>\n'
  # Count history reads only. The tip reader also receives two batch files.
  printf '#!/bin/bash\nif [[ "$3" == */push-pictures.py && $# == 4 ]]; then echo read >> "%s"; fi\nexec "%s" "$@"\n' \
    "$TEST_DIR/reads" "$(command -v python3)" > "$TEST_DIR/bin/python3"
  chmod +x "$TEST_DIR/bin/python3"
  PATH="$TEST_DIR/bin:$PATH" _hook "$REPO_ROOT"
  [ "$status" -eq 1 ]
  [[ "$output" == *mailmap* && "$output" != *hidden@private.example* ]]
  [ "$(cat "$TEST_DIR/reads")" = read ]
}
