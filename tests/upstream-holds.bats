#!/usr/bin/env bats
# lib/upstream-holds.sh: the upgrade holds a formula while the weekly upstream
# check has an open failure issue for it (#958). brew and curl are stubs.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  export HOME="$BATS_TEST_TMPDIR/home" XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  export DOTFILES_UPSTREAM_HOLDS=1
  STUB="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$HOME" "$STUB"
  export PINS="$BATS_TEST_TMPDIR/pins" CALLS="$BATS_TEST_TMPDIR/calls" ISSUES="$BATS_TEST_TMPDIR/issues.json"
  : > "$PINS"
  : > "$CALLS"
  echo '[]' > "$ISSUES"
  cat > "$STUB/brew" <<'BREW'
#!/bin/bash
echo "$*" >> "$CALLS"
case "$1 $2" in
  "list --pinned") cat "$PINS" ;;
  "list --versions") [ "$3" != mise ] && echo "$3 1.0.0" ;;
  "pin "*)
    # The record must exist before the pin: a stop in between stays releasable.
    grep -qx "$2" "$XDG_STATE_HOME/dotfiles/upstream-holds" || exit 98
    [ -z "${PIN_FAIL:-}" ] || exit 1
    echo "$2" >> "$PINS" ;;
  "unpin "*) grep -vx "$2" "$PINS" > "$PINS.new"; mv "$PINS.new" "$PINS" ;;
  *) echo "unexpected brew $*" >&2; exit 99 ;;
esac
BREW
  cat > "$STUB/curl" <<'CURL'
#!/bin/bash
[ -z "${CURL_FAIL:-}" ] || exit 6
cat "$ISSUES"
CURL
  chmod +x "$STUB/brew" "$STUB/curl"
  PATH="$STUB:$PATH"
}

teardown() { :; }

sync_holds() {
  run bash -euo pipefail -c 'source "$1/lib/upstream-holds.sh"; upstream_holds_sync' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
}

# issue <author> <formula line>...
issue() {
  local author="$1"
  shift
  printf '%s\n' "$@" | jq -Rs --arg author "$author" \
    '[{title: "Weekly upstream compatibility failure", user: {login: $author}, body: .}]' > "$ISSUES"
}

@test "an open failure issue holds its formula once and closing it frees the formula" {
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  sync_holds
  [ "$(cat "$PINS")" = chezmoi ]
  [[ "$output" == *"Held chezmoi"*"2.75.0"* ]]
  sync_holds
  [ "$(grep -c '^pin ' "$CALLS")" -eq 1 ]
  echo '[]' > "$ISSUES"
  sync_holds
  [ ! -s "$PINS" ]
  [[ "$output" == *"Freed chezmoi"* ]]
}

@test "without network nothing is held or freed" {
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  sync_holds
  : > "$CALLS"
  export CURL_FAIL=1
  sync_holds
  [ "$(cat "$PINS")" = chezmoi ]
  [ ! -s "$CALLS" ]
}

@test "an unreadable answer frees nothing" {
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  sync_holds
  for answer in '' 'not json' '{"message": "rate limit"}'; do
    printf '%s' "$answer" > "$ISSUES"
    sync_holds
    [ "$(cat "$PINS")" = chezmoi ]
  done
}

@test "a pin the person made stays after the issue closes" {
  echo topgrade > "$PINS"
  issue 'github-actions[bot]' 'Failed formula: topgrade 18.0.0'
  sync_holds
  echo '[]' > "$ISSUES"
  sync_holds
  [ "$(cat "$PINS")" = topgrade ]
  ! grep -q '^unpin ' "$CALLS"
}

@test "only the bot's report and the three checked formulas can hold anything" {
  issue someone 'Failed formula: chezmoi 2.75.0'
  sync_holds
  [ ! -s "$PINS" ]
  issue 'github-actions[bot]' 'Failed formula: openssl 3.0.0' 'Failed formula: mise 2026.1.0'
  sync_holds
  # mise is not a brew formula on this stub Mac, so there is nothing to pin.
  [ ! -s "$PINS" ]
}

@test "a state that cannot be written makes no pin" {
  mkdir -p "$XDG_STATE_HOME"
  : > "$XDG_STATE_HOME/dotfiles"
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  sync_holds
  [ ! -s "$PINS" ]
  ! grep -q '^pin ' "$CALLS"
}

@test "a pin that fails leaves no record" {
  export PIN_FAIL=1
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  sync_holds
  grep -q '^pin chezmoi' "$CALLS"
  ! grep -qx chezmoi "$XDG_STATE_HOME/dotfiles/upstream-holds"
}

@test "a failed check without a version still holds" {
  issue 'github-actions[bot]' 'Failed formula: chezmoi unknown'
  sync_holds
  [ "$(cat "$PINS")" = chezmoi ]
}

@test "a full page without the report frees nothing" {
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  sync_holds
  jq -n '[range(100) | {title: "other", user: {login: "github-actions[bot]"}, body: ""}]' > "$ISSUES"
  sync_holds
  [ "$(cat "$PINS")" = chezmoi ]
}

@test "the upgrade holds before Topgrade runs and a dry run holds nothing" {
  issue 'github-actions[bot]' 'Failed formula: chezmoi 2.75.0'
  cat > "$STUB/topgrade" <<'TOPGRADE'
#!/bin/bash
[ "${1:-}" != --help ] || exit 0
echo "topgrade ran with pins: $(cat "$PINS")"
TOPGRADE
  printf '#!/bin/bash\nexit 0\n' > "$STUB/osascript"
  cp "$STUB/osascript" "$STUB/sudo"
  chmod +x "$STUB/topgrade" "$STUB/osascript" "$STUB/sudo"
  # A copy without the post-upgrade steps, which would reach the host.
  local repo="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$repo/bin"
  cp "$REPO_ROOT/bin/dotfiles-upgrade" "$repo/bin/"
  cp -R "$REPO_ROOT/lib" "$repo/"
  PATH="$STUB:/usr/bin:/bin"

  run "$repo/bin/dotfiles-upgrade" --dry-run
  [ "$status" -eq 0 ]
  [ ! -s "$PINS" ]

  run "$repo/bin/dotfiles-upgrade" --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"topgrade ran with pins: chezmoi"* ]]
}
