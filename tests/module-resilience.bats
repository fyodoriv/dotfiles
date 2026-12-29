#!/usr/bin/env bats
# Tests for modules/resilience/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"
  mkdir -p "$TEST_HOME" "$TEST_DOTFILES/modules/resilience" "$TEST_DOTFILES/bin" "$TEST_DOTFILES/lib"
  cp "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" "$TEST_DOTFILES/modules/resilience/"
  cp "$BATS_TEST_DIRNAME/../lib/run-with-timeout.sh" "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/dotfiles-arch.sh" "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/ac-sleep.sh" "$TEST_DOTFILES/lib/"
  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"

  OVERRIDES_FILE="$TEST_DOTFILES/.overrides"; touch "$OVERRIDES_FILE"
  FIX_MODE=false; LIST_MODE=false
  pass_count=0; fail_count=0; fix_count=0; skip_count=0; warn_count=0
  pass()    { pass_count=$((pass_count + 1)); }
  fail()    { fail_count=$((fail_count + 1)); }
  fixed()   { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  audit_warn() { warn_count=$((warn_count + 1)); }
  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }
  check_advisory() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="${4:-}"
    $LIST_MODE && return; is_overridden "$id" && { skipped "$desc"; return; }
    if eval "$test_cmd" >/dev/null 2>&1; then pass "$desc"
    else audit_warn "$desc"; fi
  }
  check() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="${4:-}"
    $LIST_MODE && return; is_overridden "$id" && { skipped "$desc"; return; }
    if eval "$test_cmd" >/dev/null 2>&1; then pass "$desc"
    elif $FIX_MODE && [ -n "$fix_cmd" ]; then eval "$fix_cmd" >/dev/null 2>&1 && fixed "$desc" || fail "$desc"
    else fail "$desc"; fi
  }
}

teardown() { rm -rf "$TEST_DIR"; }

@test "resilience: module file exists" {
  [ -f "$TEST_DOTFILES/modules/resilience/doctor.sh" ]
}

@test "sleepwatcher missing gives manual install steps" {
  FIX_MODE=true
  KEEP_AWAKE_TOOLS=false
  check() {
    [ "$1" = resilience.sleepwatcher_binary ] || return 0
    local cmd="$3" first='/opt/homebrew/sbin/sleepwatcher' second='/usr/local/sbin/sleepwatcher'
    [[ "$cmd" == *"$first"* && "$cmd" == *"$second"* ]] || return 1
    cmd="${cmd//"$first"/"$TEST_DIR/first-sleepwatcher"}"
    cmd="${cmd//"$second"/"$TEST_DIR/second-sleepwatcher"}"
    if eval "$cmd"; then printf 'pass\n' > "$TEST_DIR/sleepwatcher-result"
    elif [ -n "$4" ]; then printf 'auto %s\n' "$4" > "$TEST_DIR/sleepwatcher-result"
    else printf 'fail %s\n' "${5:-}" > "$TEST_DIR/sleepwatcher-result"; fi
  }
  check_advisory() { :; }
  brew() { touch "$TEST_DIR/sleepwatcher-launched"; }
  open() { touch "$TEST_DIR/sleepwatcher-launched"; }
  dotfiles-resilience-setup() { touch "$TEST_DIR/sleepwatcher-launched"; }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  if ! grep -q '^fail .*You:.*brew install sleepwatcher' "$TEST_DIR/sleepwatcher-result"; then
    echo 'expected manual sleepwatcher guidance' >&2
    return 1
  fi
  [ ! -e "$TEST_DIR/sleepwatcher-launched" ]
}

@test "sleepwatcher present remains passing" {
  FIX_MODE=true
  KEEP_AWAKE_TOOLS=false
  check() {
    [ "$1" = resilience.sleepwatcher_binary ] || return 0
    local cmd="$3" first='/opt/homebrew/sbin/sleepwatcher' second='/usr/local/sbin/sleepwatcher'
    [[ "$cmd" == *"$first"* && "$cmd" == *"$second"* ]] || return 1
    cmd="${cmd//"$first"/"$TEST_DIR/first-sleepwatcher"}"
    cmd="${cmd//"$second"/"$TEST_DIR/second-sleepwatcher"}"
    if eval "$cmd"; then printf 'pass\n' > "$TEST_DIR/sleepwatcher-result"
    else printf 'fail\n' > "$TEST_DIR/sleepwatcher-result"; fi
  }
  check_advisory() { :; }
  brew() { touch "$TEST_DIR/sleepwatcher-launched"; }
  open() { touch "$TEST_DIR/sleepwatcher-launched"; }
  dotfiles-resilience-setup() { touch "$TEST_DIR/sleepwatcher-launched"; }
  printf '#!/bin/sh\nexit 0\n' > "$TEST_DIR/first-sleepwatcher"
  chmod +x "$TEST_DIR/first-sleepwatcher"
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/sleepwatcher-result"
  mv "$TEST_DIR/first-sleepwatcher" "$TEST_DIR/second-sleepwatcher"
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/sleepwatcher-result"
  [ ! -e "$TEST_DIR/sleepwatcher-launched" ]
}

@test "sleepwatcher real doctor fix shows steps without launches" {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  awk '/^check "resilience\.sleepwatcher_binary"/ { capture=1 } capture { print; if ($0 !~ /\\$/) exit }' \
    "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DIR/original-check"
  [ "$(grep -o '/opt/homebrew/sbin/sleepwatcher' "$TEST_DIR/original-check" | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(grep -o '/usr/local/sbin/sleepwatcher' "$TEST_DIR/original-check" | wc -l | tr -d ' ')" -eq 1 ]
  awk -v first="$TEST_DIR/first-sleepwatcher" -v second="$TEST_DIR/second-sleepwatcher" \
    '{ gsub("/opt/homebrew/sbin/sleepwatcher", first); gsub("/usr/local/sbin/sleepwatcher", second); print }' \
    "$TEST_DIR/original-check" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  ! grep -qE '/opt/homebrew/sbin/sleepwatcher|/usr/local/sbin/sleepwatcher' "$TEST_DOTFILES/modules/resilience/doctor.sh" || false
  grep -Fq "$TEST_DIR/first-sleepwatcher" "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -Fq "$TEST_DIR/second-sleepwatcher" "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ ! -e "$TEST_DIR/first-sleepwatcher" ] && [ ! -e "$TEST_DIR/second-sleepwatcher" ]
  printf 'check "test.fix_mode" "fix mode control" "[ -e %s/fix-ran ]" "touch %s/fix-ran"\n' "$TEST_DIR" "$TEST_DIR" >> "$TEST_DOTFILES/modules/resilience/doctor.sh"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  chmod +x "$TEST_DOTFILES/bin/chezmoi"
  for name in brew open dotfiles-resilience-setup; do
    printf '#!/bin/sh\ntouch "%s/sleepwatcher-launched"\n' "$TEST_DIR" > "$TEST_DOTFILES/bin/$name"
    chmod +x "$TEST_DOTFILES/bin/$name"
  done
  ln -s "$(command -v jq)" "$TEST_DOTFILES/bin/jq"
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  export DOTFILES_BREW_PREFIX="$TEST_DIR/no-brew" DOTFILES_DOCTOR_NOTIFY=0
  export PATH="$TEST_DOTFILES/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  for name in brew open dotfiles-resilience-setup; do
    [ -x "$TEST_DOTFILES/bin/$name" ]
    [ "$(command -v "$name")" = "$TEST_DOTFILES/bin/$name" ]
  done
  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.sleepwatcher_binary")] | length == 1 and .[0].status == "fail" and (.[0].message | contains("You:") and contains("brew install sleepwatcher")) and ((.[0].fix // "") == "")' >/dev/null
  [ -e "$TEST_DIR/fix-ran" ]
  [ ! -e "$TEST_DIR/sleepwatcher-launched" ]
}

@test "AC timer repair runs without a terminal or an interactive sudo attempt" {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  awk '
    /^source .*\/lib\/ac-sleep\.sh/ || /^ac_sleep_resolve$/ { print; next }
    /^_resilience_pmset_custom_value_is\(\) \{/ { helper = 1 }
    /^check "resilience\.ac_idle_timers_normal"/ { check = 1 }
    helper || check { print }
    helper && /^}$/ { helper = 0 }
    check && $0 !~ /\\$/ { exit }
  ' "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  cat > "$TEST_DOTFILES/bin/sudo" <<'SH'
#!/bin/sh
[ ! -t 0 ] || exit 90
printf '%s\n' "$*" >> "$AC_TIMER_FIXTURE/attempts"
[ "$1" = -n ] || exit 91
[ -e "$AC_TIMER_FIXTURE/allow" ] || exit 1
shift
[ "$1" = pmset ] || exit 92
shift
exec "$AC_TIMER_FIXTURE/dotfiles/bin/pmset" "$@"
SH
  cat > "$TEST_DOTFILES/bin/pmset" <<'SH'
#!/bin/sh
case "$*" in
  '-g custom')
    if [ -e "$AC_TIMER_FIXTURE/wrote" ]; then
      printf 'AC Power:\n sleep 1\n disksleep 10\n'
    else
      printf 'AC Power:\n sleep 30\n disksleep 20\n'
    fi
    ;;
  '-c sleep 1 disksleep 10') printf 'write\n' >> "$AC_TIMER_FIXTURE/wrote" ;;
  *) exit 92 ;;
esac
SH
  chmod +x "$TEST_DOTFILES/bin/"{chezmoi,sudo,pmset}
  ln -s "$(command -v jq)" "$TEST_DOTFILES/bin/jq"
  export AC_TIMER_FIXTURE="$TEST_DIR"
  export DOTFILES_MACOS_PREFERENCES=true DOTFILES_MACOS_GROUPS_OFF=""
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  export DOTFILES_BREW_PREFIX="$TEST_DIR/no-brew" DOTFILES_DOCTOR_NOTIFY=0
  export PATH="$TEST_DOTFILES/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  [ "$(command -v sudo)" = "$TEST_DOTFILES/bin/sudo" ]
  [ "$(command -v pmset)" = "$TEST_DOTFILES/bin/pmset" ]

  local started=$SECONDS
  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience </dev/null
  [ "$status" -eq 1 ]
  [ "$((SECONDS - started))" -lt 5 ]
  [ ! -e "$TEST_DIR/wrote" ]
  if [ "$(cat "$TEST_DIR/attempts")" != '-n pmset -c sleep 1 disksleep 10' ]; then
    printf 'Expected one non-interactive sudo attempt, got: %s\n' "$(cat "$TEST_DIR/attempts")" >&2
    return 1
  fi
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.ac_idle_timers_normal")] | length == 1 and .[0].status == "fail" and (.[0].message | contains("need sudo"))' >/dev/null

  : > "$TEST_DIR/attempts"
  touch "$TEST_DIR/allow"
  # An excluded power group must prevent even a passwordless repair (#1724).
  DOTFILES_MACOS_GROUPS_OFF=power run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience </dev/null
  [ "$status" -eq 0 ]
  jq -e 'any(.[]; .id == "resilience.ac_idle_timers_normal" and .status == "skip")' <<< "$output"
  [ ! -s "$TEST_DIR/attempts" ]
  [ ! -e "$TEST_DIR/wrote" ]

  DOTFILES_MACOS_PREFERENCES=false run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience </dev/null
  [ "$status" -eq 0 ]
  jq -e 'any(.[]; .id == "resilience.ac_idle_timers_normal" and .status == "skip")' <<< "$output"
  [ ! -s "$TEST_DIR/attempts" ]
  [ ! -e "$TEST_DIR/wrote" ]

  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience </dev/null
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/attempts")" = '-n pmset -c sleep 1 disksleep 10' ]
  [ "$(cat "$TEST_DIR/wrote")" = write ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.ac_idle_timers_normal")] | length == 1 and .[0].status == "fixed"' >/dev/null
}

@test "mas missing is advisory with owner guidance" {
  FIX_MODE=true
  KEEP_AWAKE_TOOLS=false
  check() { [ "$1" != resilience.mas_installed ] || printf 'wrong-kind\n' > "$TEST_DIR/mas-result"; return 0; }
  check_advisory() {
    [ "$1" = resilience.mas_installed ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/mas-result"
    else printf 'warn %s\n' "$4" > "$TEST_DIR/mas-result"; fi
  }
  command() {
    if [ "${1:-}" = -v ] && [ "${2:-}" = mas ]; then return 1; fi
    builtin command "$@"
  }
  brew() { touch "$TEST_DIR/mas-launched"; }
  open() { touch "$TEST_DIR/mas-launched"; }
  dotfiles-resilience-setup() { touch "$TEST_DIR/mas-launched"; }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  if ! grep -q '^warn .*optional.*You:.*brew install mas.*App Store' "$TEST_DIR/mas-result"; then
    echo 'expected advisory for missing mas' >&2
    return 1
  fi
  [ ! -e "$TEST_DIR/mas-launched" ]
}

@test "mas installed remains passing" {
  FIX_MODE=true
  KEEP_AWAKE_TOOLS=false
  check() { [ "$1" != resilience.mas_installed ] || printf 'wrong-kind\n' > "$TEST_DIR/mas-result"; return 0; }
  check_advisory() {
    [ "$1" = resilience.mas_installed ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/mas-result"
    else printf 'warn\n' > "$TEST_DIR/mas-result"; fi
  }
  mas() { :; }
  brew() { touch "$TEST_DIR/mas-launched"; }
  open() { touch "$TEST_DIR/mas-launched"; }
  dotfiles-resilience-setup() { touch "$TEST_DIR/mas-launched"; }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/mas-result"
  [ ! -e "$TEST_DIR/mas-launched" ]
}

@test "mas real doctor fix is advisory without launches" {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  awk '/^check(_advisory)? "resilience\.mas_installed"/ { print; getline; print; getline; print; exit }' \
    "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ "$(grep -c 'resilience.mas_installed' "$TEST_DOTFILES/modules/resilience/doctor.sh")" -eq 1 ]
  printf 'check "test.fix_mode" "fix mode control" "[ -e %s/fix-ran ]" "touch %s/fix-ran"\n' "$TEST_DIR" "$TEST_DIR" >> "$TEST_DOTFILES/modules/resilience/doctor.sh"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  chmod +x "$TEST_DOTFILES/bin/chezmoi"
  for name in brew open dotfiles-resilience-setup; do
    printf '#!/bin/sh\ntouch "%s/mas-launched"\n' "$TEST_DIR" > "$TEST_DOTFILES/bin/$name"
    chmod +x "$TEST_DOTFILES/bin/$name"
  done
  ln -s "$(command -v jq)" "$TEST_DOTFILES/bin/jq"
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  export DOTFILES_BREW_PREFIX="$TEST_DIR/no-brew"
  export PATH="$TEST_DOTFILES/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  ! command -v mas >/dev/null || false
  for name in brew open dotfiles-resilience-setup; do
    [ -x "$TEST_DOTFILES/bin/$name" ]
    [ "$(command -v "$name")" = "$TEST_DOTFILES/bin/$name" ]
  done
  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.mas_installed")] | length == 1 and .[0].status == "warn" and (.[0].fix | contains("optional") and contains("You:") and contains("brew install mas") and contains("App Store"))' >/dev/null
  [ -e "$TEST_DIR/fix-ran" ]
  [ ! -e "$TEST_DIR/mas-launched" ]
}

@test "missing App Store app is an advisory with a person-owned step and no UI launch" {
  export AMPHETAMINE_APP_PATH="$TEST_DIR/missing.app" KEEP_AWAKE_TOOLS=true
  FIX_MODE=true
  check() { [ "$1" != resilience.amphetamine_installed ] || printf 'fail\n' >> "$TEST_DIR/result"; }
  check_advisory() {
    [ "$1" = resilience.amphetamine_installed ] || return 0
    if eval "$3"; then printf 'pass\n' >> "$TEST_DIR/result"
    else printf 'warn %s\n' "$4" >> "$TEST_DIR/result"; fi
  }
  open() { touch "$TEST_DIR/opened"; }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -q '^warn .*You:.*App Store' "$TEST_DIR/result"
  [ ! -e "$TEST_DIR/opened" ]
}

@test "installed App Store app keeps a passing advisory" {
  export AMPHETAMINE_APP_PATH="$TEST_DIR/installed.app" KEEP_AWAKE_TOOLS=true
  mkdir -p "$AMPHETAMINE_APP_PATH"
  check() { [ "$1" != resilience.amphetamine_installed ] || printf 'wrong-kind\n' >> "$TEST_DIR/result"; }
  check_advisory() {
    [ "$1" = resilience.amphetamine_installed ] || return 0
    if eval "$3"; then printf 'pass\n' >> "$TEST_DIR/result"
    else printf 'warn\n' >> "$TEST_DIR/result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/result"
}

@test "doctor --fix reports the App Store advisory without opening UI" {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  # Run the production check through the real doctor without running other fixes.
  awk '/resilience\.amphetamine_installed/ { print previous; print; remaining=3; next }
       remaining > 0 { print; remaining--; next }
       { previous=$0 }' "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ "$(grep -c 'resilience.amphetamine_installed' "$TEST_DOTFILES/modules/resilience/doctor.sh")" -eq 1 ]
  printf 'check "test.fix_mode" "fix mode control" "[ -e %s/fix-ran ]" "touch %s/fix-ran"\n' "$TEST_DIR" "$TEST_DIR" >> "$TEST_DOTFILES/modules/resilience/doctor.sh"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  chmod +x "$TEST_DOTFILES/bin/chezmoi"
  for command in open dotfiles-resilience-setup; do
    printf '#!/bin/sh\ntouch "%s/launched"\n' "$TEST_DIR" > "$TEST_DOTFILES/bin/$command"
    chmod +x "$TEST_DOTFILES/bin/$command"
  done
  export DOTFILES_KEEP_AWAKE_TOOLS=true AMPHETAMINE_APP_PATH="$TEST_DIR/missing.app"
  export DOTFILES_LOCAL_OVERRIDES="$TEST_DIR/overrides" DOTFILES_DOCTOR_NOTIFY=0
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  export PATH="$TEST_DOTFILES/bin:$PATH"
  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.amphetamine_installed")] | length == 1 and .[0].status == "warn" and (.[0].fix | contains("You:") and contains("App Store"))' >/dev/null
  [ -e "$TEST_DIR/fix-ran" ]
  [ ! -e "$TEST_DIR/launched" ]
}

@test "preference failures retain failure and give conditional privacy and drift steps" {
  export AMPHETAMINE_APP_PATH="$TEST_DIR/installed.app"
  mkdir -p "$AMPHETAMINE_APP_PATH" "$TEST_DOTFILES/data"
  printf '{"setting":true}\n' > "$TEST_DOTFILES/data/amphetamine-prefs.json"
  printf '#!/bin/sh\necho "$DIFF_REASON"\nexit 1\n' > "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync"
  check() {
    [ "$1" = resilience.amphetamine_sync_in_sync ] || return 0
    if eval "$3"; then printf 'pass\n' >> "$TEST_DIR/result"
    else printf 'fail %s\n' "$5" >> "$TEST_DIR/result"; fi
  }
  check_advisory() { :; }
  for DIFF_REASON in blocked drift; do
    export DIFF_REASON
    source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  done
  [ "$(grep -c '^fail ' "$TEST_DIR/result")" -eq 2 ]
  [ "$(grep -c 'dotfiles-amphetamine-sync diff' "$TEST_DIR/result")" -eq 2 ]
  [ "$(grep -c 'If.*blocked.*Full Disk Access' "$TEST_DIR/result")" -eq 2 ]
  [ "$(grep -c 'dotfiles-amphetamine-sync export' "$TEST_DIR/result")" -eq 2 ]
  [ "$(grep -c 'dotfiles-amphetamine-sync apply' "$TEST_DIR/result")" -eq 2 ]
}

@test "real doctor shows preference guidance for blocked access and drift" {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  sed -n '/^# Soft drift check/,/^# .. Wake recovery/p' "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ "$(grep -c '^check "resilience\.amphetamine_sync_in_sync"' "$TEST_DOTFILES/modules/resilience/doctor.sh")" -eq 1 ]
  mkdir -p "$TEST_DOTFILES/data" "$TEST_DIR/installed.app"
  printf '{"setting":true}\n' > "$TEST_DOTFILES/data/amphetamine-prefs.json"
  printf '#!/bin/sh\necho "$DIFF_REASON"\n[ "$DIFF_REASON" = clean ]\n' > "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync" "$TEST_DOTFILES/bin/chezmoi"
  export AMPHETAMINE_APP_PATH="$TEST_DIR/installed.app" DOTFILES_LOCAL_OVERRIDES="$TEST_DIR/overrides"
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  export DOTFILES_DOCTOR_NOTIFY=0 PATH="$TEST_DOTFILES/bin:$PATH"
  for DIFF_REASON in blocked drift clean; do
    export DIFF_REASON
    for mode in audit fix text; do
      if [ "$mode" = fix ]; then
        run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience
      elif [ "$mode" = audit ]; then
        run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --json --module resilience
      else
        run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --module resilience
      fi
      if [ "$DIFF_REASON" = clean ]; then
        [ "$status" -eq 0 ]
        [[ "$output" != *"Full Disk Access"* ]]
        if [ "$mode" != text ]; then
          printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.amphetamine_sync_in_sync")] | length == 1 and .[0].status == "pass"' >/dev/null
        fi
      else
        [ "$status" -eq 1 ]
        if [ "$mode" = text ]; then
          [[ "$output" == *"If access is blocked"* && "$output" == *"Full Disk Access"* ]]
        else
          printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.amphetamine_sync_in_sync")] | length == 1 and .[0].status == "fail" and (.[0].message | contains("dotfiles-amphetamine-sync diff") and contains("If access is blocked") and contains("Full Disk Access") and contains("dotfiles-amphetamine-sync export") and contains("dotfiles-amphetamine-sync apply"))' >/dev/null
        fi
      fi
    done
  done
  printf 'check "test.failure_hint" "short success" "[ -e %s/fixed ]" "touch %s/fixed" "failure-only guidance"\n' "$TEST_DIR" "$TEST_DIR" >> "$TEST_DOTFILES/modules/resilience/doctor.sh"
  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "test.failure_hint")] | length == 1 and .[0].status == "fixed" and .[0].message == "short success"' >/dev/null
}

@test "resilience: fails when tmux is not installed" {
  mkdir -p "$TEST_DIR/empty_bin"
  export PATH="$TEST_DIR/empty_bin:/usr/bin:/bin:/usr/sbin:/sbin"
  touch "$TEST_DOTFILES/bin/agent-tmux"
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "resilience: passes tmux check when tmux exists" {
  mkdir -p "$TEST_DIR/mock_bin"
  cat > "$TEST_DIR/mock_bin/tmux" << 'EOF'
#!/bin/sh
exit 0
EOF
  chmod +x "$TEST_DIR/mock_bin/tmux"
  export PATH="$TEST_DIR/mock_bin:$PATH"
  touch "$TEST_DOTFILES/bin/agent-tmux"
  chmod +x "$TEST_DOTFILES/bin/agent-tmux"
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ "$pass_count" -ge 2 ]
}

@test "resilience: doctor declares the headless Chrome lock check" {
  grep -q 'resilience.headless_chrome_under_heavy_run' "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh"
  [ -x "$BATS_TEST_DIRNAME/../bin/headless-chrome-unlocked" ]
}

@test "tmux missing shows manual guidance" {
  KEEP_AWAKE_TOOLS=false
  command() {
    if [ "${1:-}" = -v ] && [ "${2:-}" = tmux ]; then return 1; fi
    builtin command "$@"
  }
  check() {
    [ "$1" = resilience.tmux_installed ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/guidance-result"
    else printf 'fail|%s|%s\n' "$4" "${5:-}" > "$TEST_DIR/guidance-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  if ! grep -q '^fail||You:.*brew install tmux' "$TEST_DIR/guidance-result"; then
    echo 'expected manual tmux guidance' >&2
    return 1
  fi
}

@test "wakeup missing shows manual guidance" {
  KEEP_AWAKE_TOOLS=false
  [ ! -e "$HOME/.wakeup" ]
  check() {
    [ "$1" = resilience.wakeup_hook_exists ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/guidance-result"
    else printf 'fail|%s|%s\n' "$4" "${5:-}" > "$TEST_DIR/guidance-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  if ! grep -q '^fail||You:.*dotfiles apply' "$TEST_DIR/guidance-result"; then
    echo 'expected manual wakeup guidance' >&2
    return 1
  fi
}

@test "tmux present remains passing" {
  KEEP_AWAKE_TOOLS=false
  tmux() { :; }
  check() {
    [ "$1" = resilience.tmux_installed ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/guidance-result"; else printf 'fail\n' > "$TEST_DIR/guidance-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/guidance-result"
}

@test "wakeup present remains passing" {
  KEEP_AWAKE_TOOLS=false
  printf '%s\n' network-watchdog > "$HOME/.wakeup"
  check() {
    [ "$1" = resilience.wakeup_hook_exists ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/guidance-result"; else printf 'fail\n' > "$TEST_DIR/guidance-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/guidance-result"
}

@test "resilience real doctor fix shows both steps without launches" {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  awk '/^check "resilience\.(tmux_installed|wakeup_hook_exists)"/ { print; getline; print; getline; print }' \
    "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ "$(grep -c '^check "resilience\.' "$TEST_DOTFILES/modules/resilience/doctor.sh")" -eq 2 ]
  printf 'check "test.fix_mode" "fix mode control" "[ -e %s/fix-ran ]" "touch %s/fix-ran"\n' "$TEST_DIR" "$TEST_DIR" >> "$TEST_DOTFILES/modules/resilience/doctor.sh"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  chmod +x "$TEST_DOTFILES/bin/chezmoi"
  for name in brew dotfiles; do
    printf '#!/bin/sh\ntouch "%s/guidance-launched"\n' "$TEST_DIR" > "$TEST_DOTFILES/bin/$name"
    chmod +x "$TEST_DOTFILES/bin/$name"
  done
  ln -s "$(command -v jq)" "$TEST_DOTFILES/bin/jq"
  export XDG_CONFIG_HOME="$TEST_HOME/.config" XDG_CACHE_HOME="$TEST_HOME/.cache" XDG_STATE_HOME="$TEST_HOME/.local/state"
  export DOTFILES_BREW_PREFIX="$TEST_DIR/no-brew" DOTFILES_DOCTOR_NOTIFY=0
  export PATH="$TEST_DOTFILES/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  ! command -v tmux >/dev/null || false
  for name in brew dotfiles; do [ "$(command -v "$name")" = "$TEST_DOTFILES/bin/$name" ]; done
  run bash "$TEST_DOTFILES/bin/dotfiles-doctor" --fix --json --module resilience
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.tmux_installed")] | length == 1 and .[0].status == "fail" and (.[0].message | contains("You:") and contains("brew install tmux")) and ((.[0].fix // "") == "")' >/dev/null
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.wakeup_hook_exists")] | length == 1 and .[0].status == "fail" and (.[0].message | contains("You:") and contains("dotfiles apply")) and ((.[0].fix // "") == "")' >/dev/null
  [ -e "$TEST_DIR/fix-ran" ]
  [ ! -e "$TEST_DIR/guidance-launched" ]
}

@test "wake-only network check fails when the periodic network job is still loaded (#1389)" {
  KEEP_AWAKE_TOOLS=true
  printf '#!/bin/bash\nnetwork-watchdog --quiet &\n' > "$HOME/.wakeup"
  printf '#!/bin/bash\n:\n' > "$TEST_DOTFILES/bin/dotfiles-agent-wake-recover"
  launchctl() { [ "${1:-}" != list ] || printf '123 0 com.dotfiles.network-resilience\n'; }
  check() {
    [ "$1" = resilience.network_watchdog_wake_only ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/network-result"
    else printf 'fail|%s|%s\n' "$4" "$5" > "$TEST_DIR/network-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx 'fail||You: run dotfiles apply to repair the wake hook and retire the old network job.' "$TEST_DIR/network-result"
}

@test "wake-only network check passes with sleepwatcher loaded and no periodic job" {
  KEEP_AWAKE_TOOLS=true
  printf '#!/bin/bash\nnetwork-watchdog --quiet &\n' > "$HOME/.wakeup"
  printf '#!/bin/bash\n:\n' > "$TEST_DOTFILES/bin/dotfiles-agent-wake-recover"
  launchctl() { [ "${1:-}" != list ] || printf '123 0 com.dotfiles.sleepwatcher\n'; }
  check() {
    [ "$1" = resilience.network_watchdog_wake_only ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/network-result"; else printf 'fail\n' > "$TEST_DIR/network-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx pass "$TEST_DIR/network-result"
}

@test "wake-only doctor skips recovery when the owner opts out of sleepwatcher" {
  KEEP_AWAKE_TOOLS=false
  printf '#!/bin/bash\nnetwork-watchdog --quiet &\n' > "$HOME/.wakeup"
  printf '#!/bin/bash\n:\n' > "$TEST_DOTFILES/bin/dotfiles-agent-wake-recover"
  launchctl() { [ "${1:-}" != list ] || printf '123 0 com.dotfiles.gui-path\n'; }
  check() {
    [ "$1" = resilience.network_watchdog_wake_only ] || return 0
    printf '%s\n' "$4" > "$TEST_DIR/network-result"
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  [ ! -e "$TEST_DIR/network-result" ]
}

@test "retired keep-awake, netdata config, and netdata loopback checks delegate to their CLIs" {
  KEEP_AWAKE_TOOLS=false
  for name in dotfiles-retire-keepawake dotfiles-netdata-setup; do
    printf '#!/bin/bash\necho "$*" >> "%s/%s.calls"\nexit 0\n' "$TEST_DIR" "$name" > "$TEST_DOTFILES/bin/$name"
    chmod +x "$TEST_DOTFILES/bin/$name"
  done
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -qx -- '--check' "$TEST_DIR/dotfiles-retire-keepawake.calls"
  grep -qx -- '--check' "$TEST_DIR/dotfiles-netdata-setup.calls"
}

@test "netdata loopback check fails when netdata runs as root" {
  KEEP_AWAKE_TOOLS=false
  ps() {
    if [ "$1" = -A ]; then
      printf 'root /opt/homebrew/sbin/netdata\n'
    else
      command ps "$@"
    fi
  }
  check() {
    [ "$1" = resilience.netdata_loopback_api ] || return 0
    if eval "$3"; then printf 'pass\n' > "$TEST_DIR/netdata-result"
    else printf 'fail|%s\n' "${5:-}" > "$TEST_DIR/netdata-result"; fi
  }
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
  grep -q '^fail|You:.*dotfiles-netdata-setup --boot-steps' "$TEST_DIR/netdata-result"
}

# A launchd job starts with 256 open files. The check must judge the limit a
# person's shell gets, not the limit of the doctor process (#1458).
_fd_check_with_shell_limit() {
  printf '#!/bin/sh\necho "%s"\n' "$1" > "$TEST_DOTFILES/bin/zsh"
  chmod +x "$TEST_DOTFILES/bin/zsh"
  export PATH="$TEST_DOTFILES/bin:$PATH" KEEP_AWAKE_TOOLS=false
  check() {
    [ "$1" = resilience.ulimit_sufficient ] || return 0
    if eval "$3"; then echo pass > "$TEST_DIR/fd"; else echo fail > "$TEST_DIR/fd"; fi
  }
  check_advisory() { :; }
  ulimit -S -n 256
  source "$TEST_DOTFILES/modules/resilience/doctor.sh"
}

@test "open files: a scheduled run passes when the shell raises the limit" {
  _fd_check_with_shell_limit 65535
  [ "$(cat "$TEST_DIR/fd")" = pass ]
}

@test "open files: a shell that keeps a low limit still fails" {
  _fd_check_with_shell_limit 256
  [ "$(cat "$TEST_DIR/fd")" = fail ]
}

# Exit 3 from the sync tool means the app container cannot be read (#1459).
_amphetamine_doctor() {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$TEST_DOTFILES/bin/"
  cp -R "$BATS_TEST_DIRNAME/../lib/." "$TEST_DOTFILES/lib/"
  sed -n '/^# Soft drift check/,/^# .. Wake recovery/p' "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh" > "$TEST_DOTFILES/modules/resilience/doctor.sh"
  mkdir -p "$TEST_DOTFILES/data" "$TEST_DIR/installed.app"
  printf '{"setting":true}\n' > "$TEST_DOTFILES/data/amphetamine-prefs.json"
  printf '#!/bin/sh\nexit %s\n' "$1" > "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync"
  printf '#!/bin/sh\n[ "$1" = source-path ] && printf "%%s\\n" "%s"\nexit 0\n' "$TEST_DOTFILES" > "$TEST_DOTFILES/bin/chezmoi"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync" "$TEST_DOTFILES/bin/chezmoi"
  _run_amphetamine_doctor
}

_run_amphetamine_doctor() {
  run env AMPHETAMINE_APP_PATH="$TEST_DIR/installed.app" DOTFILES_LOCAL_OVERRIDES="$TEST_DIR/overrides" \
    XDG_STATE_HOME="$TEST_HOME/.local/state" DOTFILES_DOCTOR_NOTIFY=0 PATH="$TEST_DOTFILES/bin:$PATH" \
    bash "$TEST_DOTFILES/bin/dotfiles-doctor" --json --module resilience
}

@test "amphetamine: an unreadable container is not checked, never drift" {
  _amphetamine_doctor 3
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.amphetamine_sync_in_sync")]
    | length == 1 and .[0].status == "skip" and (.[0].message | contains("not checked"))' >/dev/null
}

@test "amphetamine: real drift still fails" {
  _amphetamine_doctor 1
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.amphetamine_sync_in_sync")]
    | length == 1 and .[0].status == "fail"' >/dev/null
}

@test "amphetamine: a failed read by the real script still counts as a failure" {
  _amphetamine_doctor 0
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-amphetamine-sync" "$TEST_DOTFILES/bin/"
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DOTFILES/bin/defaults"
  chmod +x "$TEST_DOTFILES/bin/defaults"
  export AMPHETAMINE_CONTAINER_DIR="$TEST_DIR/no-container"
  _run_amphetamine_doctor
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | jq -e '[.[] | select(.id == "resilience.amphetamine_sync_in_sync")]
    | length == 1 and .[0].status == "fail"' >/dev/null
  run env AMPHETAMINE_APP_PATH="$TEST_DIR/installed.app" PATH="$TEST_DOTFILES/bin:$PATH" \
    "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync" diff
  [ "$status" -eq 1 ]
  [[ "$output" == *"defaults export failed (exit 1)"* ]]
}

@test "amphetamine: a healthy run reads the preferences once" {
  _amphetamine_doctor 0
  printf '#!/bin/sh\necho run >> "%s/calls"\n' "$TEST_DIR" > "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync"
  _run_amphetamine_doctor
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_DIR/calls" | tr -d ' ')" = 1 ]
}

@test "amphetamine: an overridden check never runs the sync tool" {
  _amphetamine_doctor 0
  printf '#!/bin/sh\ntouch "%s/called"\n' "$TEST_DIR" > "$TEST_DOTFILES/bin/dotfiles-amphetamine-sync"
  echo resilience.amphetamine_sync_in_sync > "$TEST_DIR/overrides"
  _run_amphetamine_doctor
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/called" ]
}
