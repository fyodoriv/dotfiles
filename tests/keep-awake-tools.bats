#!/usr/bin/env bats
# keep_awake_tools decides whether apply loads sleepwatcher and whether the
# doctor checks it and Amphetamine. Default: full profile only.
# The agent-keepawake manager was removed in #1389.

load test_helper

TMPL="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_onchange_launchagents.sh.tmpl"

setup() {
  source "$BATS_TEST_DIRNAME/../lib/launchagent-preferences.sh"
  eval "$(sed -n '/^should_skip_agent() {/,/^}/p' "$TMPL")"
}

@test "keep_awake_tools=true loads sleepwatcher on any profile" {
  PROFILE=core KEEP_AWAKE_TOOLS=true
  command() { [ "$2" = "sleepwatcher" ] && return 0; builtin command "$@"; }
  run should_skip_agent sleepwatcher
  [ "$status" -eq 1 ]
}

# The background sync runs apply with the launchd PATH. On an Intel Mac that
# PATH has no /usr/local/sbin, where Homebrew puts sleepwatcher.
@test "an Intel Mac keeps sleepwatcher when sbin is not on PATH (#1697)" {
  local sbin="$BATS_TEST_TMPDIR/usr-local-sbin"
  mkdir -p "$sbin"
  printf '#!/bin/sh\n' > "$sbin/sleepwatcher"
  chmod +x "$sbin/sleepwatcher"
  eval "$(sed -n '/^should_skip_agent() {/,/^}/p' "$TMPL" | sed "s|/usr/local/sbin|$sbin|g")"
  PROFILE=full KEEP_AWAKE_TOOLS=true
  command() { [ "$2" = "sleepwatcher" ] && return 1; builtin command "$@"; }
  run should_skip_agent sleepwatcher
  [ "$status" -eq 1 ]
}

@test "keep_awake_tools=false skips sleepwatcher, even on full" {
  PROFILE=full KEEP_AWAKE_TOOLS=false
  run should_skip_agent sleepwatcher
  [ "$status" -eq 0 ]
}

@test "launchagents template defaults keep_awake_tools to the full profile" {
  grep -q 'KEEP_AWAKE_TOOLS="{{ dig "keep_awake_tools" (eq .profile "full") . }}"' "$TMPL"
  grep -q 'KEEP_AWAKE_TOOLS="${DOTFILES_KEEP_AWAKE_TOOLS:-$(chezmoi execute-template '"'"'{{ dig "keep_awake_tools" (eq .profile "full") . }}'"'"'' "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor"
}

@test "chezmoi config keeps keep_awake_tools across chezmoi init" {
  grep -q 'hasKey . "keep_awake_tools"' "$BATS_TEST_DIRNAME/../.chezmoi.yaml.tmpl"
  grep -q '^  keep_awake_tools: {{ \$keepAwakeTools }}' "$BATS_TEST_DIRNAME/../.chezmoi.yaml.tmpl"
}

@test "doctor checks sleepwatcher and Amphetamine only when keep_awake_tools is on" {
  DOCTOR="$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh"
  [ "$(grep -c 'if \[ "${KEEP_AWAKE_TOOLS:-true}" = "true" \]; then' "$DOCTOR")" -eq 2 ]
  grep -B12 'resilience.sleepwatcher_loaded' "$DOCTOR" | grep -q KEEP_AWAKE_TOOLS
  grep -B2 'resilience.amphetamine_installed' "$DOCTOR" | grep -q KEEP_AWAKE_TOOLS
}

# Run only the sleepwatcher LaunchAgent block of the wizard, with stubs, so
# the test never installs anything or opens the App Store.
_setup_sleepwatcher_block() {
  local block
  block="$(sed -n '/^# keep_awake_tools: same default as bin\/dotfiles-doctor/,/^fi$/p' "$BATS_TEST_DIRNAME/../bin/dotfiles-resilience-setup")"
  ( DOTFILES_KEEP_AWAKE_TOOLS="$1"
    ok() { echo "ok: $*"; }; warn() { echo "warn: $*"; }; hint() { echo "hint: $*"; }
    launchctl() { echo "PID Status Label"; }
    eval "$block" )
}

@test "resilience setup does not warn about sleepwatcher when keep_awake_tools is off" {
  run _setup_sleepwatcher_block false
  [[ "$output" != *"not loaded"* ]]
  [[ "$output" == *"keep_awake_tools is false"* ]]
  run _setup_sleepwatcher_block true
  [[ "$output" == *"warn: sleepwatcher LaunchAgent not loaded"* ]]
}

@test "keep_awake_tools still gates sleepwatcher, while retired agent-keepawake is always skipped (#1389)" {
  PROFILE=full KEEP_AWAKE_TOOLS=true
  run should_skip_agent agent-keepawake
  [ "$status" -eq 0 ]
  run grep -q 'agent-keepawake)' "$TMPL"
  [ "$status" -eq 1 ]
}

# A fake app, and a `defaults` that reports one trigger of your own.
_own_amphetamine_setup() {
  REPO="$BATS_TEST_DIRNAME/.."
  export DOTFILES_DIR="$REPO" HOME="$BATS_TEST_TMPDIR/home" XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  export AMPHETAMINE_APP_PATH="$BATS_TEST_TMPDIR/Amphetamine.app"
  export AMPHETAMINE_CONTAINER_DIR="$BATS_TEST_TMPDIR/no-container"
  export WRITES="$BATS_TEST_TMPDIR/writes" MARK="$BATS_TEST_TMPDIR/mark"
  SAVED="$XDG_STATE_HOME/dotfiles/backups/amphetamine-prefs.before-dotfiles.plist"
  export SAVED
  mkdir -p "$HOME" "$AMPHETAMINE_APP_PATH" "$BATS_TEST_TMPDIR/stubs"
  echo my-trigger > "$MARK"
  cat > "$BATS_TEST_TMPDIR/stubs/defaults" <<'STUB'
#!/bin/bash
case "$1" in
  read) printf '{\n    "Enable Triggers" = 1;\n    "Trigger Data" = ({});\n}\n' ;;
  export)
    out="$3"
    [ "$out" != - ] || out=/dev/stdout
    printf '<plist><dict><key>%s</key></dict></plist>\n' "$(cat "$MARK")" > "$out" ;;
  write)
    [ -s "$SAVED" ] && saved=saved || saved=unsaved
    printf '%s %s\n' "$saved" "$3" >> "$WRITES" ;;
esac
STUB
  # Read stdin only when plutil gets `-` as input, so no writer sees a closed pipe.
  printf '#!/bin/bash\ncase "$*" in *" -") cat >/dev/null ;; esac\n' > "$BATS_TEST_TMPDIR/stubs/plutil"
  chmod +x "$BATS_TEST_TMPDIR/stubs/"*
  export PATH="$BATS_TEST_TMPDIR/stubs:$PATH"
}

# Run the module. Like dotfiles-doctor, run a repair in a new bash.
_run_policy_check() {
  export KEEP_AWAKE_TOOLS="$1"
  check() {
    case "$1" in
      resilience.amphetamine_managed_session_policy)
        printf '%s\n' "$2" > "$BATS_TEST_TMPDIR/desc"
        bash -c "$4" ;;
      resilience.amphetamine_sync_in_sync) touch "$BATS_TEST_TMPDIR/sync-checked" ;;
    esac
  }
  check_advisory() { :; }
  check_not_checked() { :; }
  audit_warn() { :; }
  is_overridden() { return 1; }
  source "$BATS_TEST_DIRNAME/../modules/resilience/doctor.sh"
}

@test "doctor leaves your Amphetamine preferences alone when keep_awake_tools is off" {
  _own_amphetamine_setup
  _run_policy_check false
  [ ! -e "$WRITES" ]
  [ ! -e "$BATS_TEST_TMPDIR/desc" ]
  [ ! -e "$BATS_TEST_TMPDIR/sync-checked" ]
}

@test "doctor saves your Amphetamine preferences once, before the first change" {
  _own_amphetamine_setup
  _run_policy_check true
  grep -Fq my-trigger "$SAVED"
  grep -q '^saved Trigger Data$' "$WRITES"
  ! grep -q '^unsaved' "$WRITES" || false
  grep -Fq "$SAVED" "$BATS_TEST_TMPDIR/desc"

  echo later > "$MARK"
  _run_policy_check true
  grep -Fq my-trigger "$SAVED"
}

@test "amphetamine sync apply saves your preferences before the first write" {
  command -v jq >/dev/null || skip "jq not installed"
  _own_amphetamine_setup
  run "$REPO/bin/dotfiles-amphetamine-sync" apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"$SAVED"* ]]
  grep -Fq my-trigger "$SAVED"
  ! grep -q '^unsaved' "$WRITES"
}

@test "apply does not touch Amphetamine when keep_awake_tools is off" {
  local tmpl="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_onchange_after_amphetamine-prefs.sh.tmpl"
  sed -e 's/{{ dig "keep_awake_tools" (eq .profile "full") . }}/false/' \
    -e 's/{{[^}]*}}/x/g' "$tmpl" > "$BATS_TEST_TMPDIR/prefs.sh"
  run bash "$BATS_TEST_TMPDIR/prefs.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"keep_awake_tools is false"* ]]
}

@test "amphetamine save-once keeps a copy that appears before it publishes" {
  _own_amphetamine_setup
  cat > "$BATS_TEST_TMPDIR/stubs/defaults" <<'STUB'
#!/bin/bash
# Another run publishes its copy between the check and the publish.
[ "$1" = export ] || exit 0
printf 'first-copy\n' > "$SAVED"
printf '<plist><dict><key>later</key></dict></plist>\n'
STUB
  run bash "$REPO/bin/dotfiles-amphetamine-sync" save-once
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$SAVED")" = first-copy ]
  [ "$(ls -A "${SAVED%/*}")" = "${SAVED##*/}" ]
}
