#!/usr/bin/env bats
# Exercise the real entry point with a private HOME and recording OS commands.

unset BASH_ENV ENV

setup() {
  export HOME="$BATS_TEST_TMPDIR/home" LOG="$BATS_TEST_TMPDIR/calls"
  export PATH="$BATS_TEST_TMPDIR:$PATH"
  export DOTFILES_MACOS_DEFAULTS_SKIP="$HOME/skip"
  unset DOTFILES_SKIP_MACOS_DEFAULTS DOTFILES_REPOS_DIR DOTFILES_TRACKPAD_SWIPE_FINGERS
  mkdir -p "$HOME"
  cmd="$BATS_TEST_DIRNAME/../bin/dotfiles-defaults-reapply"
  data="$BATS_TEST_DIRNAME/../data/macos-defaults.json"
  cat > "$BATS_TEST_TMPDIR/sw_vers" <<'SH'
#!/bin/bash
[ "$1" = -productVersion ] && echo "$VERSION"
SH
  cat > "$BATS_TEST_TMPDIR/defaults" <<'SH'
#!/bin/bash
host=any
if [ "$1" = -currentHost ]; then host=current; shift; fi
{ printf '%s' "$host"; printf '\t%s' "$@"; echo; } >> "$LOG"
case "$1" in
  read)
    if [ "$3" = KeyRepeat ] && [ -n "${DENY:-}" ]; then echo denied >&2; exit 1; fi
    if [ "$3" = KeyRepeat ]; then echo 9; exit 0; fi
    if [ "$3" = persistent-others ]; then
      echo '( { "_CFURLString" = "file:///Applications/"; } )'
      exit 0
    fi
    echo "The domain/default pair of ($2, $3) does not exist" >&2
    exit 1 ;;
  read-type)
    if [ "$3" = persistent-others ]; then echo 'Type is array'
    else echo "Type is ${TYPE:-integer}"; fi ;;
  write) [ "${FAIL:-}" != "$3" ] ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR"/{defaults,sw_vers}
}

version() {
  : > "$LOG"
  VERSION="$1" "$cmd" "${@:2}"
}

@test "major upgrade writes every eligible typed row once and preserves existing Dock tiles" {
  printf 'com.apple.assistant.support Assistant Enabled\r\n' > "$HOME/skip"
  version 15.6
  [ ! -s "$LOG" ]
  version 15.7
  [ ! -s "$LOG" ]
  version 26.1
  jq -r --arg home "$HOME" '.[] | select(.domain != "com.apple.assistant.support" or .key != "Assistant Enabled") |
    [(if .currenthost then "current" else "any" end), "write", .domain, .key, ("-" + .type),
     (if .expand_vars then (.value | sub("\\$HOME"; $home)) else (.value | tostring) end)] | @tsv' "$data" > "$HOME/want"
  awk -F'\t' '$2=="write" && $4!="persistent-others"' "$LOG" > "$HOME/got"
  # jq versions differ on whether they print a trailing .0.
  diff -u <(sed -E '/-float/s/\.0$//' "$HOME/want") <(sed -E '/-float/s/\.0$//' "$HOME/got")
  [ "$(grep -c -- '-array-add' "$LOG")" -eq 2 ]
  grep -Fq "$HOME/apps" "$LOG"
  grep -Fq "$HOME/Downloads" "$LOG"
  ! grep -q 'persistent-apps' "$LOG" || false
  version 26.1
  [ ! -s "$LOG" ]
}

@test "failed reads prevent writes and failed writes leave the upgrade retryable" {
  version 15.6
  run env VERSION=26 DENY=1 "$cmd"
  [ "$status" -ne 0 ]
  [[ "$output" == *KeyRepeat* ]]
  ! grep -q write "$LOG" || false
  run env VERSION=26 FAIL=KeyRepeat "$cmd"
  [ "$status" -ne 0 ]
  [[ "$output" == *KeyRepeat* ]]
  version 26 --profile core
  grep -q KeyRepeat "$LOG"
  ! grep -q AppleShowScrollBars "$LOG" || false
  ! grep -q persistent-others "$LOG"
}

@test "undo restores old types and deletes only recorded missing keys" {
  version 15
  version 26
  : > "$LOG"
  "$cmd" --undo
  grep -Fq $'write\tNSGlobalDomain\tKeyRepeat\t-int\t9' "$LOG"
  grep -Fq $'write\tcom.apple.dock\tpersistent-others\t(' "$LOG"
  grep -q $'delete\t' "$LOG"
  run env FAIL=KeyRepeat "$cmd" --undo
  [ "$status" -ne 0 ]
  [[ "$output" == *KeyRepeat* ]]
  run env TYPE=string "$cmd" --undo
  [ "$status" -ne 0 ]
  [[ "$output" == *KeyRepeat* ]]
}

@test "chezmoi upgrade check respects opt-in, install skip and core profile" {
  command -v chezmoi >/dev/null || skip "chezmoi not installed"
  root="$BATS_TEST_DIRNAME/.."
  template="$root/.chezmoiscripts/run_after_macos-upgrade.sh.tmpl"
  chezmoi execute-template --source "$root" --override-data '{"profile":"full","macos_preferences":false}' < "$template" > "$HOME/check"
  VERSION=15 bash "$HOME/check"
  chezmoi execute-template --source "$root" --override-data '{"profile":"core","macos_preferences":true}' < "$template" > "$HOME/check"
  DOTFILES_SKIP_MACOS_DEFAULTS=1 VERSION=16 bash "$HOME/check"
  VERSION=17 bash "$HOME/check"
  [ ! -s "$LOG" ]
  VERSION=26 bash "$HOME/check"
  grep -q KeyRepeat "$LOG"
  ! grep -q AppleShowScrollBars "$LOG"
}

@test "upgrade skips disabled defaults groups and Dock tiles (#1724)" {
  local root="$BATS_TEST_DIRNAME/.." profile
  version 15 --profile core
  for profile in core full; do
    chezmoi execute-template --source "$root" --override-data \
      "{\"profile\":\"$profile\",\"macos_preferences\":true,\"macos_groups_off\":[\"defaults-core\",\"defaults-visual\"]}" \
      < "$root/.chezmoiscripts/run_after_macos-upgrade.sh.tmpl" > "$HOME/check"
    : > "$LOG"
    if [ "$profile" = core ]; then
      VERSION=26 bash "$HOME/check"
      [ ! -s "$LOG" ]
    else
      VERSION=27 bash "$HOME/check"
      grep -q write "$LOG"
      if grep -Eq 'KeyRepeat|persistent-others|AppleShowScrollBars' "$LOG"; then return 1; fi
    fi
  done
}

# No program without Full Disk Access can write com.apple.universalaccess, so a
# retry would fail each later apply.
@test "a refused protected row does not stop or repeat the major upgrade (#1697)" {
  version 15
  run env VERSION=26 FAIL=reduceTransparency "$cmd"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"com.apple.universalaccess reduceTransparency"* ]]
  version 26
  [ ! -s "$LOG" ]
}
