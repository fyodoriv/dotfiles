#!/usr/bin/env bats
# Upgrade fixture (#1424): a Mac that still has the LaunchAgent files an older
# dotfiles wrote (older plists, retired labels, an orphan) reaches the main
# Mac's setup with one run of the real LaunchAgent installer, and the doctor
# finds a plist that an apply did not upgrade. A launchctl stub stands in for
# launchd and a chezmoi stub renders @HOME@, so nothing real is loaded.

REPO="$BATS_TEST_DIRNAME/.."

setup() {
  REAL_CHEZMOI="$(command -v chezmoi)"
  export REAL_CHEZMOI
  TEST_DIR="$(mktemp -d)"
  SRC="$TEST_DIR/source"
  mkdir -p "$SRC/bin" "$SRC/lib" "$SRC/launchagents" "$SRC/.chezmoiscripts" "$TEST_DIR/bin"
  cp "$REPO/bin/dotfiles-background-parity" "$SRC/bin/"
  cp "$REPO/lib/"{background-parity,launchagent-preferences,self-reload,opencode-version}.sh "$SRC/lib/"
  cp "$REPO/.chezmoiscripts/run_onchange_launchagents.sh.tmpl" "$SRC/.chezmoiscripts/"
  # The duplicate pass has its own tests; here it does nothing.
  cat > "$SRC/lib/launchagent-duplicates.sh" <<'MOCK'
launchagent_remove_duplicates() { :; }
launchagent_remove_renamed_debug_chrome() { :; }
MOCK
  cat > "$TEST_DIR/bin/launchctl" <<'STUB'
#!/bin/bash
touch "$HOME/.loaded"
case "$1" in
  print) grep -qx "${2##*/}" "$HOME/.loaded" || exit 113 ;;
  print-disabled)
    if [ "${FIXTURE_DASHBOARD_DISABLED:-}" = true ]; then
      printf '%s\n' '"com.dotfiles.mac-dashboard" => disabled'
    fi ;;
  list) printf 'PID\tStatus\tLabel\n'; awk '{ print "-\t0\t" $0 }' "$HOME/.loaded" ;;
  bootout)
    printf '%s\n' "${2##*/}" >> "$HOME/.bootouts"
    { grep -vx "${2##*/}" "$HOME/.loaded" || true; } > "$HOME/.loaded.new"
    mv "$HOME/.loaded.new" "$HOME/.loaded" ;;
  bootstrap)
    label="$(basename "$3" .plist)"
    if [ "$label" = com.dotfiles.mac-dashboard ]; then
      printf '%s\n' attempt >> "$HOME/.dashboard-loads"
      [ "${FIXTURE_DASHBOARD_DISABLED:-}" != true ] || exit 17
      [ "${FIXTURE_DASHBOARD_FAIL:-}" != true ] || exit 17
      printf '%s\n' 200 > "$HOME/.dashboard-handler"
    fi
    printf '%s\n' "$label" >> "$HOME/.loaded" ;;
  unload) { grep -vx "$(basename "$2" .plist)" "$HOME/.loaded" || true; } > "$HOME/.loaded.new"; mv "$HOME/.loaded.new" "$HOME/.loaded" ;;
esac
exit 0
STUB
  cat > "$TEST_DIR/bin/chezmoi" <<'STUB'
#!/bin/bash
case "$1" in
  source-path) printf '%s\n' "$DOTFILES_DIR" ;;
  execute-template)
    case "$2" in
      --config) exec "$REAL_CHEZMOI" "$@" ;;
      --source|"") sed "s|@HOME@|$HOME|g" ;;
      *git_maintenance*) echo "false false false full true" ;;
    esac ;;
esac
exit 0
STUB
  chmod +x "$TEST_DIR/bin/launchctl" "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH"
  export DOTFILES_LAUNCHCTL="$TEST_DIR/bin/launchctl"
  export DOTFILES_TELEMETRY_STATE="$TEST_DIR/no-telemetry.json"
  export DOTFILES_PARITY_SETTINGS="profile=full
auto_sync=true
dotfiles_dir=apps/dotfiles
capslock_control=true"

  # The two jobs this version ships. gui-path now has a named launcher.
  for short in gui-path dotfiles-sync; do
    cat > "$SRC/launchagents/com.dotfiles.$short.plist.tmpl" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>com.dotfiles.$short</string>
<key>Program</key><string>@HOME@/apps/dotfiles/launchagents/bin/dotfiles-$short</string>
<key>ProgramArguments</key><array><string>@HOME@/apps/dotfiles/launchagents/bin/dotfiles-$short</string><string>/bin/bash</string><string>@HOME@/apps/dotfiles/bin/$short</string></array>
</dict></plist>
PLIST
  done
  # The apply script, cut from the real template, is the unit under test.
  sed -n '/^should_skip_agent()/,$p' "$SRC/.chezmoiscripts/run_onchange_launchagents.sh.tmpl" > "$TEST_DIR/installer.sh"
  [ -s "$TEST_DIR/installer.sh" ] || return 2
}

teardown() { rm -rf "$TEST_DIR"; }

# mac <name>: switch to a fixture Mac with no LaunchAgents.
mac() {
  export HOME="$TEST_DIR/$1"
  mkdir -p "$HOME/Library/LaunchAgents"
  : > "$HOME/.loaded"
}

# apply: one run of the installer, as `dotfiles apply` runs it.
apply() {
  run env SOURCE_DIR="$SRC" PROFILE=full AUTO_SYNC=true AUTO_UPGRADE=false MORNING_SCHEDULE=false DASHBOARDS=true \
    GIT_MAINTENANCE=false CAPSLOCK_CONTROL=true ENDPOINT_HARDENING=true IS_ENTERPRISE=false \
    KEEP_AWAKE_TOOLS=false LOCAL_AI_AGENTS=false PODMAN_IDLE_ENABLED=false CHROME_DOCK_GUARD=true \
    LAUNCHAGENT_OPTOUT= bash -euo pipefail -c 'source "$1"' _ "$TEST_DIR/installer.sh"
}

# old_plist <label>: a loaded job with the plist body an older version wrote.
old_plist() {
  cat > "$HOME/Library/LaunchAgents/$1.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$1</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$HOME/apps/dotfiles/bin/${1#com.dotfiles.}</string></array>
</dict></plist>
PLIST
  printf '%s\n' "$1" >> "$HOME/.loaded"
}

@test "upgrade: one apply takes an older installed state to the main Mac's setup" {
  # The main Mac: a fresh install by this version.
  mac main
  apply
  [ "$status" -eq 0 ]
  "$SRC/bin/dotfiles-background-parity" > "$TEST_DIR/main.snap"
  grep -q '^job com.dotfiles.gui-path want=on state=loaded name=dotfiles-gui-path ' "$TEST_DIR/main.snap"

  # The second Mac: files that older versions wrote.
  mac second
  old_plist com.dotfiles.gui-path
  old_plist com.dotfiles.dotfiles-sync
  old_plist com.dotfiles.heal-stuck-agents
  old_plist com.dotfiles.mcp-memory
  old_plist dev.mise.morning
  old_plist com.dotfiles.old-orphan

  run "$SRC/bin/dotfiles-background-parity" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 1 ]
  before="$(printf '%s\n' "$output" | grep -c '^drift ')"
  [ "$before" -ge 6 ]
  printf '%s\n' "$output" | grep -q '^drift job com.dotfiles.gui-path: the plist differs from the snapshot\.'
  printf '%s\n' "$output" | grep -q '^drift retired com.dotfiles.heal-stuck-agents: '
  printf '%s\n' "$output" | grep -q '^drift unexpected com.dotfiles.old-orphan: '
  run "$SRC/bin/dotfiles-background-parity" --stale
  [ "$status" -eq 1 ]

  apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"All LaunchAgents active"* ]]

  # One apply converges it: no drift, no stale plist, no retired file left.
  run "$SRC/bin/dotfiles-background-parity" --compare "$TEST_DIR/main.snap"
  [ "$status" -eq 0 ]
  [ "$output" = "summary: 0 drift, 0 intended" ]
  run "$SRC/bin/dotfiles-background-parity" --stale
  [ "$status" -eq 0 ]
  for label in com.dotfiles.heal-stuck-agents com.dotfiles.mcp-memory dev.mise.morning com.dotfiles.old-orphan; do
    [ ! -e "$HOME/Library/LaunchAgents/$label.plist" ]
  done
  # A retired plist is saved before it is removed.
  compgen -G "$HOME/.local/share/dotfiles/retired-launchagents/com.dotfiles.heal-stuck-agents.*" >/dev/null
}

@test "upgrade: a second apply changes nothing" {
  mac second
  old_plist com.dotfiles.gui-path
  apply
  [ "$status" -eq 0 ]
  "$SRC/bin/dotfiles-background-parity" > "$TEST_DIR/after-first.snap"
  apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ com.dotfiles.gui-path (loaded and unchanged)"* ]]
  run "$SRC/bin/dotfiles-background-parity" --compare "$TEST_DIR/after-first.snap"
  [ "$output" = "summary: 0 drift, 0 intended" ]
}

@test "upgrade: an already loaded Mac dashboard takes the applied config and state folder" {
  mac second
  local label=com.dotfiles.mac-dashboard template installed config
  template="$REPO/launchagents/$label.plist.tmpl"
  installed="$HOME/Library/LaunchAgents/$label.plist"
  config="$TEST_DIR/applied & config.yaml"
  printf 'data:\n  dotfiles_dir: apps/dotfiles\n  profile: full\n  is_enterprise: false\n' > "$config"
  export XDG_STATE_HOME="$HOME/synthetic & state"
  export CHEZMOI_CONFIG_FILE="$config"
  mkdir -p "$SRC/.chezmoitemplates" "$HOME/.config/chezmoi"
  cp "$REPO/.chezmoitemplates/launchagent-path" "$SRC/.chezmoitemplates/"
  cp "$template" "$SRC/launchagents/"
  printf 'data:\n  dotfiles_dir: apps/dotfiles\n  profile: full\n  is_enterprise: false\n' \
    > "$HOME/.config/chezmoi/chezmoi.yaml"
  old_plist "$label"

  apply
  [ "$status" -eq 0 ]
  [ -f "$HOME/.bootouts" ]
  [ "$(grep -cx "$label" "$HOME/.bootouts")" -eq 1 ]
  grep -qx "$label" "$HOME/.loaded"
  python3 -B - "$installed" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], "rb") as plist:
    env = plistlib.load(plist)["EnvironmentVariables"]
assert env["XDG_STATE_HOME"] == os.environ["XDG_STATE_HOME"]
assert env["CHEZMOI_CONFIG_FILE"] == os.environ["CHEZMOI_CONFIG_FILE"]
PY

  apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"✓ $label (loaded and unchanged)"* ]]
  [ "$(grep -cx "$label" "$HOME/.bootouts")" -eq 1 ]

  # A dashboard can still be running with a launchd disable override.
  # Applying another profile must update its binding without a reload.
  export FIXTURE_DASHBOARD_DISABLED=true
  export CHEZMOI_CONFIG_FILE="$TEST_DIR/enterprise.yaml"
  printf 'data:\n  dotfiles_dir: apps/dotfiles\n  profile: full\n  is_enterprise: true\n' \
    > "$CHEZMOI_CONFIG_FILE"
  apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"⊘ Skipping mac-dashboard (disabled in launchd)"* ]]
  [ "$(grep -cx "$label" "$HOME/.bootouts")" -eq 1 ]
  [ "$(grep -cx "$label" "$HOME/.loaded")" -eq 1 ]
  python3 -B - "$installed" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], "rb") as plist:
    env = plistlib.load(plist)["EnvironmentVariables"]
assert env["CHEZMOI_CONFIG_FILE"] == os.environ["CHEZMOI_CONFIG_FILE"]
PY
}

@test "doctor: a plist that an apply did not upgrade fails launchagents.no_stale_plists, and --fix upgrades it" {
  local dotfiles="$TEST_DIR/dotfiles" fake="$TEST_DIR/fakebin"
  mac second
  mkdir -p "$dotfiles/bin" "$dotfiles/lib" "$dotfiles/modules/workflow" "$dotfiles/launchagents" "$dotfiles/.chezmoiscripts" "$fake"
  cp "$REPO/bin/dotfiles-doctor" "$REPO/bin/dotfiles-background-parity" "$dotfiles/bin/"
  cp "$REPO/modules/workflow/doctor.sh" "$dotfiles/modules/workflow/"
  cp -R "$REPO/lib/." "$dotfiles/lib/"
  cp "$SRC/launchagents/com.dotfiles.gui-path.plist.tmpl" "$dotfiles/launchagents/"
  # The installer in this fixture only writes the plist this test checks. The
  # chezmoi stub renders @HOME@ in the installer too, so the token is split.
  cat > "$dotfiles/.chezmoiscripts/run_onchange_launchagents.sh.tmpl" <<'INSTALLER'
#!/bin/bash
sed "s|@H""OME@|$HOME|g" "$DOTFILES_DIR/launchagents/com.dotfiles.gui-path.plist.tmpl" > "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"
INSTALLER
  cp "$TEST_DIR/bin/chezmoi" "$TEST_DIR/bin/launchctl" "$fake/"
  old_plist com.dotfiles.gui-path
  export DOTFILES_DIR="$dotfiles" DOTFILES_LOCAL_OVERRIDES="$TEST_DIR/overrides" DOTFILES_DOCTOR_NOTIFY=0
  export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache" XDG_STATE_HOME="$HOME/.local/state"

  PATH="$fake:$PATH" run bash "$dotfiles/bin/dotfiles-doctor" --json --module workflow
  printf '%s\n' "$output" | jq -e '.[] | select(.id == "launchagents.no_stale_plists" and .status == "fail")' >/dev/null

  PATH="$fake:$PATH" run bash "$dotfiles/bin/dotfiles-doctor" --fix --json --module workflow
  printf '%s\n' "$output" | jq -e '.[] | select(.id == "launchagents.no_stale_plists" and .status == "fixed")' >/dev/null
  grep -q "$HOME/apps/dotfiles/launchagents/bin/dotfiles-gui-path" "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"

  PATH="$fake:$PATH" run bash "$dotfiles/bin/dotfiles-doctor" --json --module workflow
  printf '%s\n' "$output" | jq -e '.[] | select(.id == "launchagents.no_stale_plists" and .status == "pass")' >/dev/null
}

# Supply every input the real onchange template includes, with only the two
# fixture LaunchAgents and no executable maintenance or telemetry helpers.
dashboard_source() {
  mkdir -p "$SRC/.chezmoitemplates" "$SRC/config"
  cp "$REPO/.chezmoitemplates/launchagent-path" "$SRC/.chezmoitemplates/"
  cp "$REPO/config/settings.yaml" "$SRC/config/"
  cp "$REPO/lib/chrome-purpose-options.sh" "$SRC/lib/"
  cp "$REPO/launchagents/com.dotfiles.mac-dashboard.plist.tmpl" "$SRC/launchagents/"
  : > "$SRC/bin/dotfiles-git-maintenance"
}

dashboard_config() {
  printf 'data:\n  dotfiles_dir: apps/dotfiles\n  profile: full\n  dashboards: true\n  is_enterprise: %s\n' "$2" > "$1"
}

dashboard_binding() {
  python3 -B - "$HOME/Library/LaunchAgents/com.dotfiles.mac-dashboard.plist" <<'PYCODE'
import plistlib
import sys

with open(sys.argv[1], "rb") as plist:
    print(plistlib.load(plist)["EnvironmentVariables"]["CHEZMOI_CONFIG_FILE"])
PYCODE
}

@test "upgrade: re-enabling a dashboard replaces the old handler and retries a failed reload" {
  mac migration
  dashboard_source
  export XDG_STATE_HOME="$HOME/.local/state"
  local config="$TEST_DIR/migration.yaml" label=com.dotfiles.mac-dashboard
  local marker="$XDG_STATE_HOME/dotfiles/launchagent-reload-pending/$label"
  local args=(--config "$config" --source "$SRC" --persistent-state "$TEST_DIR/migration.boltdb" apply --include scripts)
  dashboard_config "$config" false
  old_plist "$label"
  printf '%s\n' 404 > "$HOME/.dashboard-handler"

  export FIXTURE_DASHBOARD_DISABLED=true
  run "$REAL_CHEZMOI" "${args[@]}"
  [ "$status" -eq 0 ]
  [ "$(dashboard_binding)" = "$config" ]
  [ "$(cat "$HOME/.dashboard-handler")" = 404 ]
  [ ! -e "$HOME/.bootouts" ]
  [ ! -e "$HOME/.dashboard-loads" ]
  run "$REAL_CHEZMOI" "${args[@]}"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.dashboard-loads" ]

  unset FIXTURE_DASHBOARD_DISABLED
  export FIXTURE_DASHBOARD_FAIL=true
  run "$REAL_CHEZMOI" "${args[@]}"
  if [ "$status" -eq 0 ]; then
    echo "Enabled apply skipped the pending reload. Dashboard handler: $(cat "$HOME/.dashboard-handler")"
    return 1
  fi
  [ -f "$marker" ]
  [ "$(wc -l < "$HOME/.dashboard-loads")" -eq 1 ]

  unset FIXTURE_DASHBOARD_FAIL
  run "$REAL_CHEZMOI" "${args[@]}"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.dashboard-handler")" = 200 ]
  [ ! -e "$marker" ]
  [ "$(wc -l < "$HOME/.dashboard-loads")" -eq 2 ]
  run "$REAL_CHEZMOI" "${args[@]}"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$HOME/.dashboard-loads")" -eq 2 ]
}

assert_dashboard_repair() {
  local selected_source="$1"
  mac repair
  dashboard_source
  mkdir -p "$SRC/modules/workflow"
  cp -R "$REPO/lib/." "$SRC/lib/"
  cp "$REPO/modules/workflow/doctor.sh" "$SRC/modules/workflow/"
  cp "$REPO/bin/dotfiles" "$SRC/bin/"
  cp "$REPO/bin/dotfiles-doctor" "$SRC/bin/dotfiles-doctor-fixture"
  cat > "$SRC/bin/dotfiles-doctor" <<'DOCTOR'
#!/bin/bash
exec bash "${0%/*}/dotfiles-doctor-fixture" "$@" --module workflow
DOCTOR
  chmod +x "$SRC/bin/dotfiles-doctor"
  export DOTFILES_DIR="$SRC" DOTFILES_LOCAL_OVERRIDES="$TEST_DIR/overrides" DOTFILES_DOCTOR_NOTIFY=0
  export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache" XDG_STATE_HOME="$HOME/.local/state"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  local selected="$TEST_DIR/selected & config.yaml"
  dashboard_config "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml" false
  printf 'sourceDir: "%s"\n' "$SRC" >> "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  dashboard_config "$selected" true
  if [ -n "$selected_source" ]; then
    mkdir -p "$selected_source"
    printf 'sourceDir: "%s"\n' "$selected_source" >> "$selected"
  fi
  unset DOTFILES_PARITY_SETTINGS

  cat > "$TEST_DIR/bin/chezmoi" <<'CHEZMOI'
#!/bin/bash
if [ "$1" = apply ]; then
  # Model a partial apply: it installs the right dashboard and leaves a stale
  # gui-path plist so the real workflow check has an independent reason to fix.
  shift
  "$REAL_CHEZMOI" execute-template "$@" \
    < "$DOTFILES_DIR/launchagents/com.dotfiles.mac-dashboard.plist.tmpl" \
    > "$HOME/Library/LaunchAgents/com.dotfiles.mac-dashboard.plist"
else
  exec "$REAL_CHEZMOI" "$@"
fi
CHEZMOI
  old_plist com.dotfiles.gui-path
  old_plist com.dotfiles.mac-dashboard
  printf '/synthetic/bin/gui-path\n' > "$SRC/config/gui-path"
  cat > "$SRC/launchagents/com.dotfiles.gui-path.plist.tmpl" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>com.dotfiles.gui-path</string>
<key>Program</key><string>{{ .chezmoi.homeDir }}{{ include "config/gui-path" | trim }}</string>
</dict></plist>
PLIST
  run bash "$SRC/bin/dotfiles" apply --config "$selected"
  if ! grep -Fq "$HOME/synthetic/bin/gui-path" "$HOME/Library/LaunchAgents/com.dotfiles.gui-path.plist"; then
    printf 'Automatic repair did not replace the stale fixture plist. Apply status %s\n%s\n' "$status" "$output"
    return 1
  fi
  if [ "$(dashboard_binding)" != "$selected" ]; then
    echo "Automatic repair changed the dashboard from the explicitly selected profile"
    return 1
  fi
  [ "$(grep -cx com.dotfiles.gui-path "$HOME/.bootouts")" -eq 1 ]
  run ! grep -qx com.dotfiles.mac-dashboard "$HOME/.bootouts"

  local probe="$TEST_DIR/bin/dashboard-probe"
  printf '#!/bin/bash\ntouch "$HOME/.dashboard-probed"\nexit 1\n' > "$probe"
  chmod +x "$probe"
  DOTFILES_LAUNCHCTL="$probe" run "$REPO/bin/dotfiles-mac-dashboard" json --background-services
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '.status == "off" and .services == []'
  [ ! -e "$HOME/.dashboard-probed" ]
}

@test "doctor: automatic repair after apply preserves the selected dashboard config" {
  assert_dashboard_repair "$SRC"
}

@test "doctor: automatic repair uses the applied checkout despite another configured source" {
  assert_dashboard_repair "$TEST_DIR/other-source"
}

@test "doctor: automatic repair uses the applied checkout when the selected config omits the source" {
  assert_dashboard_repair ""
}
