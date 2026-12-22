#!/usr/bin/env bats
# One owner for the sleep time on the power adapter (#1433): lib/ac-sleep.sh.
# What macos.sh writes must be what every doctor check expects and repairs.

load test_helper

REPO="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  [ -n "$TEST_DIR" ] || return 1
  export HOME="$TEST_DIR/home"
  unset XDG_CONFIG_HOME DOTFILES_AC_SLEEP_SETTING DOTFILES_HOME_THEATER HOME_THEATER_ENABLED SAMSUNG_TV_HOST
  export SUDO_LOG="$TEST_DIR/sudo.log" PMSET_AC="$TEST_DIR/ac"
  local stubs="$TEST_DIR/bin" tool
  mkdir -p "$HOME" "$stubs"
  for tool in defaults killall fd mdutil chezmoi curl duti; do
    printf '#!/bin/bash\nexit 0\n' > "$stubs/$tool"
  done
  # sudo "applies" the AC sleep value, unless SUDO_REFUSES_SLEEP is set.
  cat > "$stubs/sudo" <<'STUB'
#!/bin/bash
echo "$*" >> "$SUDO_LOG"
if [ "$1 $2 $3" = "pmset -c sleep" ]; then
  [ -z "${SUDO_REFUSES_SLEEP:-}" ] || exit 1
  echo "$4" > "$PMSET_AC"
fi
STUB
  printf '#!/bin/bash\n[ "$1" = "-Gn" ] && { echo "staff admin"; exit 0; }\nexec /usr/bin/id "$@"\n' > "$stubs/id"
  # AC sleep comes from $PMSET_AC; the battery value never matches on purpose.
  cat > "$stubs/pmset" <<'STUB'
#!/bin/bash
printf 'Battery Power:\n sleep                15\nAC Power:\n sleep                %s\n disksleep            10\n' "$(cat "$PMSET_AC")"
STUB
  chmod +x "$stubs"/*
  echo 10 > "$PMSET_AC"
  export PATH="$stubs:$PATH"
}

teardown() { rm -rf "$TEST_DIR"; }

# The value macos.sh writes for the power adapter.
applied_minutes() {
  : > "$SUDO_LOG"
  DOTFILES_SNAPSHOT_DONE=1 bash "$REPO/macos.sh" > "$TEST_DIR/macos.out" 2>&1 || return 1
  awk '$1 == "pmset" && $2 == "-c" && $3 == "sleep" { print $4 }' "$SUDO_LOG"
}

# Source a doctor module and keep one check's test and fix commands.
load_check() {
  local module="$1" wanted="$2"
  T_CMD="" F_CMD="" DESC=""
  DOTFILES_DIR="$REPO"
  check() { if [ "$1" = "$wanted" ]; then DESC="$2" T_CMD="$3" F_CMD="${4:-}"; fi; }
  check_advisory() { :; }
  check_defaults() { :; }
  check_symlink() { :; }
  check_managed() { :; }
  # shellcheck source=/dev/null
  source "$REPO/modules/$module/doctor.sh"
  [ -n "$T_CMD" ]
}

# Every check passes at <minutes>, fails at another value, and repairs to it.
assert_checks_agree() {
  local want="$1" pair module id
  for pair in resilience:resilience.ac_idle_timers_normal macos:macos.pmset_ac_sleep_1 \
    home-theater:home_theater.no_sleep_on_ac; do
    module="${pair%%:*}" id="${pair#*:}"
    # The home-theater check exists only on a full Mac with the module on.
    if [ "$module" = home-theater ] && [ "${HOME_THEATER_ENABLED:-}" != true ]; then continue; fi
    load_check "$module" "$id" || { echo "missing check: $id"; return 1; }
    echo "$want" > "$PMSET_AC"
    eval "$T_CMD" >/dev/null || { echo "$id fails at $want"; return 1; }
    echo 7 > "$PMSET_AC"
    if eval "$T_CMD" >/dev/null; then echo "$id passes at 7"; return 1; fi
    if [ -n "$F_CMD" ] && [[ "$F_CMD" != *"-c sleep $want"* ]]; then
      echo "$id repairs with: $F_CMD"
      return 1
    fi
  done
}

@test "ac sleep: core profile applies and checks 1 minute" {
  export DOTFILES_PROFILE=core DOTFILES_HOME_THEATER=false
  [ "$(applied_minutes)" = 1 ]
  assert_checks_agree 1
}

@test "ac sleep: home theater applies and checks never" {
  export DOTFILES_PROFILE=full DOTFILES_HOME_THEATER=true HOME_THEATER_ENABLED=true
  [ "$(applied_minutes)" = 0 ]
  assert_checks_agree 0
  grep -q 'Sleep on power adapter: 0 min (home theater is on' "$TEST_DIR/macos.out"
}

@test "ac sleep: a refused value is not reported as set" {
  export DOTFILES_PROFILE=full DOTFILES_HOME_THEATER=true SUDO_REFUSES_SLEEP=1
  applied_minutes >/dev/null
  if grep -q '→ Sleep on power adapter' "$TEST_DIR/macos.out"; then return 1; fi
  grep -q 'Could not set sleep on power adapter to 0 min; still active: 10 min' "$TEST_DIR/macos.out"
}

@test "ac sleep: the home theater check names the real value" {
  export DOTFILES_PROFILE=full HOME_THEATER_ENABLED=true DOTFILES_AC_SLEEP_SETTING=30
  load_check home-theater home_theater.no_sleep_on_ac
  [[ "$DESC" == "Mac sleeps after 30 min on power adapter: "* ]]
  DOTFILES_AC_SLEEP_SETTING=""
  load_check home-theater home_theater.no_sleep_on_ac
  [[ "$DESC" == "Mac never sleeps on power adapter: "* ]]
}

@test "ac sleep: the home theater setting does nothing on the core profile" {
  export DOTFILES_PROFILE=core DOTFILES_HOME_THEATER=true
  [ "$(applied_minutes)" = 1 ]
}

@test "ac sleep: a saved value wins everywhere" {
  export DOTFILES_PROFILE=full DOTFILES_HOME_THEATER=true HOME_THEATER_ENABLED=true DOTFILES_AC_SLEEP_SETTING=30
  [ "$(applied_minutes)" = 30 ]
  assert_checks_agree 30
}

@test "ac sleep: a saved value that is not a number never reaches pmset or eval" {
  export DOTFILES_PROFILE=core DOTFILES_HOME_THEATER=false DOTFILES_AC_SLEEP_SETTING='1; touch pwned'
  [ "$(applied_minutes)" = 1 ]
}

@test "ac sleep: battery timers are the same on both profiles" {
  local core theater
  DOTFILES_PROFILE=core DOTFILES_HOME_THEATER=false applied_minutes >/dev/null
  core="$(grep -E '^pmset -b ' "$SUDO_LOG")"
  DOTFILES_PROFILE=full DOTFILES_HOME_THEATER=true applied_minutes >/dev/null
  theater="$(grep -E '^pmset -b ' "$SUDO_LOG")"
  [ -n "$core" ]
  [ "$core" = "$theater" ]
}

@test "ac sleep: the rendered apply script passes its data and re-runs when it changes" {
  local real tmpl="$REPO/.chezmoiscripts/run_onchange_macos.sh.tmpl" off on
  rm "$TEST_DIR/bin/chezmoi"
  real="$(command -v chezmoi)" || skip "chezmoi not installed"
  off="$("$real" execute-template --source "$REPO" \
    --override-data '{"macos_preferences":true,"profile":"full","home_theater":false}' < "$tmpl")"
  on="$("$real" execute-template --source "$REPO" \
    --override-data '{"macos_preferences":true,"profile":"full","home_theater":true}' < "$tmpl")"
  [[ "$on" == *'export DOTFILES_HOME_THEATER="true"'* ]]
  [[ "$on" == *'# ac sleep inputs: full true'* ]]
  [[ "$off" == *'# ac sleep inputs: full false'* ]]
}

@test "ac sleep: config shows the value and its reason, and re-init keeps a saved one" {
  local cfg="$HOME/.config/chezmoi/chezmoi.yaml"
  mkdir -p "$(dirname "$cfg")"
  printf 'data:\n  profile: "full"\n  home_theater: true\n' > "$cfg"
  export DOTFILES_LOCK="$TEST_DIR/dotfiles.lock"
  run bash "$REPO/bin/dotfiles-config" ac_sleep_minutes
  [ "$status" -eq 0 ]
  [[ "$output" == *"Value:     0"* ]]
  [[ "$output" == *"Why:       home theater is on"* ]]
  run bash "$REPO/bin/dotfiles-config" set ac_sleep_minutes 20
  [ "$status" -eq 0 ]
  run bash "$REPO/bin/dotfiles-config" ac_sleep_minutes
  [[ "$output" == *"Value:     20"* ]]
  [[ "$output" == *"Why:       you set ac_sleep_minutes"* ]]
  grep -q 'hasKey . "ac_sleep_minutes"' "$REPO/.chezmoi.yaml.tmpl"
}
