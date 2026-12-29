#!/usr/bin/env bats
# The install checklist (#1208): data/install-choices.json is checked against
# data/macos-defaults.json and launchagents/, the checklist keeps its promises
# (a "you lose" line for every item, shared targets move together), and each
# permission prompt is explained before it appears. Every command that could
# touch the Mac (sudo, osascript, defaults, pmset) is a stub.

load test_helper

REPO="$BATS_TEST_DIRNAME/.."
CHOICES="$BATS_TEST_DIRNAME/../data/install-choices.json"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" XDG_STATE_HOME="$TEST_DIR/home/.local/state"
  STUBS="$TEST_DIR/stubs"
  mkdir -p "$HOME" "$STUBS"
}

teardown() { rm -rf "$TEST_DIR"; }

stub() { printf '#!/bin/bash\n%s\n' "$2" > "$STUBS/$1"; chmod +x "$STUBS/$1"; }

# Run the checklist with the given stdin; print the outputs after it.
checklist() {
  local input="$1" prefs="${2:-}" agents="${3:-0}"
  printf '%b' "$input" | bash -c "
    source '$REPO/lib/install-choices.sh'
    choices_checklist '$prefs' '$agents' > '$TEST_DIR/screen.txt'
    echo \"prefs=\$CHOICES_MACOS_PREFERENCES\"
    echo \"groups_off=\$CHOICES_GROUPS_OFF\"
    echo \"agents_off=\$CHOICES_LAUNCHAGENTS_OFF\"
    printf '%s' \"\$CHOICES_BOOLS\"
  "
}

@test "every checklist item has a label, a kind, a save target, and a you-lose line" {
  run jq -e '[.items[] | select((.label // "") == "" or (.you_lose // "") == "" or
    ((.kind // "") | IN("preference", "launchagent", "permission") | not) or (.save | not))] | length == 0' "$CHOICES"
  [ "$status" -eq 0 ] || { jq '[.items[] | select((.you_lose // "") == "")]' "$CHOICES"; return 1; }
  # Item ids are unique.
  [ "$(jq -r '[.items[].id] | length - (unique | length)' "$CHOICES")" = 0 ]
}

@test "every script group in data/macos-defaults.json is a checklist item" {
  local script
  while IFS= read -r script; do
    jq -e --arg s "$script" '[.items[] | select(.kind == "preference" and .script == $s)] | length == 1' "$CHOICES" >/dev/null ||
      { echo "no checklist item for the macos-defaults.json script group: $script"; return 1; }
  done < <(jq -r '[.[].script] | unique | .[]' "$REPO/data/macos-defaults.json")
}

@test "every com.dotfiles LaunchAgent is an optional item or listed as not optional, exactly once" {
  local plist short count
  for plist in "$REPO"/launchagents/com.dotfiles.*.plist*; do
    short="$(basename "$plist")"; short="${short#com.dotfiles.}"; short="${short%%.plist*}"
    count="$(jq -r --arg a "$short" '([.items[].agents // [] | .[] | select(. == $a)] | length) + ([.not_optional[].agent | select(. == $a)] | length)' "$CHOICES")"
    [ "$count" = 1 ] || { echo "$short is listed $count times (want 1)"; return 1; }
  done
  # No item names an agent that has no plist.
  while IFS= read -r short; do
    ls "$REPO"/launchagents/com.dotfiles."$short".plist* >/dev/null 2>&1 || { echo "no plist for $short"; return 1; }
  done < <(jq -r '(.items[].agents // [] | .[]), .not_optional[].agent' "$CHOICES")
  # Every optional agent has a non-empty reason or a you-lose line.
  [ "$(jq -r '[.not_optional[] | select((.reason // "") == "")] | length' "$CHOICES")" = 0 ]
}

@test "every save target is a setting in config/settings.yaml, and every group token has an apply script that reads it" {
  local key token
  while IFS= read -r key; do
    yq -e ".settings | has(\"$key\")" "$REPO/config/settings.yaml" >/dev/null || { echo "not a setting: $key"; return 1; }
  done < <(jq -r '.items[].save | (.list // .bool)' "$CHOICES")
  while IFS= read -r token; do
    grep -qE "choices_group_off $token|has \"$token\"" "$REPO/macos.sh" "$REPO/macos-apps.sh" "$REPO/.chezmoiscripts/run_onchange_macos.sh.tmpl" ||
      { echo "no apply script reads the group token: $token"; return 1; }
  done < <(jq -r '.items[] | select(.save.list == "macos_groups_off") | .save.token' "$CHOICES")
  while IFS= read -r token; do
    grep -qE "launchagents_off" "$REPO/lib/launchagent-preferences.sh" || return 1
    [ -n "$token" ]
  done < <(jq -r '.items[] | select(.save.list == "launchagents_off") | .save.token' "$CHOICES")
}

@test "every permission has a why, and the script that triggers the prompt explains it first" {
  local id
  while IFS= read -r id; do
    [ -n "$(jq -r --arg i "$id" '.items[] | select(.id == $i) | .why // ""' "$CHOICES")" ] || { echo "no why for $id"; return 1; }
    grep -rqE "choices_explain $id" "$REPO/macos.sh" "$REPO/macos-apps.sh" "$REPO/bin/dotfiles-amphetamine-sync" ||
      { echo "no script explains $id"; return 1; }
  done < <(jq -r '.items[] | select(.kind == "permission") | .id' "$CHOICES")
}

@test "checklist: nothing is on by default, and every unchecked item shows a you-lose line" {
  run checklist '\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"prefs=false"* ]]
  local items arrows
  items="$(jq '.items | length' "$CHOICES")"
  arrows="$(grep -c '^        → ' "$TEST_DIR/screen.txt")"
  [ "$arrows" = "$items" ] || { echo "items=$items you-lose lines=$arrows"; return 1; }
  [ "$(grep -c '\[x\]' "$TEST_DIR/screen.txt")" = 0 ]
}

@test "checklist: unchecking an item prints its you-lose line at once" {
  run checklist '1\n1\n\n'
  [ "$status" -eq 0 ]
  grep -q '^  - Unchecked "Core macOS defaults' "$TEST_DIR/screen.txt"
  grep -A0 '^  - Unchecked "Core macOS defaults' "$TEST_DIR/screen.txt" | grep -q 'You lose faster key repeat'
}

@test "checklist: a permission and the group it gates move together" {
  # 2 is Power; checking it also checks the sudo permission, and unchecking the permission unchecks Power.
  run checklist '2\n\n'
  [[ "$output" == *"prefs=true"* ]]
  [[ "$output" != *"groups_off="*"power"* ]]
  [[ "$output" == *"groups_off=defaults-core,defaults-visual,defaults-apps,login-items,trackpad"* ]]
  run checklist '2\n7\n\n'
  [[ "$output" == *"prefs=false"* ]]
  [[ "$output" == *"groups_off=defaults-core,power,"* ]]
}

@test "checklist: --with-preferences starts with every preference group on; a bool item saves true or false" {
  run checklist '\n' true
  [[ "$output" == *"prefs=true"* ]]
  [[ "$output" == *"groups_off="$'\n'* ]]
  run checklist '11\n\n' true
  [[ "$output" == *"auto_sync=true"* ]]
  [[ "$output" == *"auto_upgrade=false"* ]]
}

@test "checklist: --with-launchagents starts with every optional list-based job on" {
  run checklist '\n' "" 1
  [[ "$output" == *"agents_off="$'\n'* ]]
  run checklist '\n' "" 0
  [[ "$output" == *"agents_off=load-sampler,agent-scratch-prune,"* ]]
}

@test "checklist: a bad answer is skipped with a message, not a crash" {
  run checklist '99 x\n\n'
  [ "$status" -eq 0 ]
  grep -q 'Skipped "99"' "$TEST_DIR/screen.txt"
  grep -q 'Skipped "x"' "$TEST_DIR/screen.txt"
}

@test "a saved config starts the checklist from the saved choices" {
  mkdir -p "$HOME/.config/chezmoi"
  printf 'data:\n  macos_preferences: true\n  macos_groups_off:\n    - power\n  auto_sync: true\n  launchagents_off:\n    - load-sampler\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  run checklist '\n'
  [ "$status" -eq 0 ]
  [[ "$output" == *"groups_off=power"$'\n'* ]]
  [[ "$output" == *"agents_off=load-sampler"$'\n'* ]]
  [[ "$output" == *"auto_sync=true"* ]]
}

@test "choices_save writes each choice as one settings key" {
  stub config 'echo "config $*" >> "'"$TEST_DIR"'/calls.log"'
  run bash -c "
    source '$REPO/lib/install-choices.sh'
    CHOICES_GROUPS_OFF='power,trackpad' CHOICES_LAUNCHAGENTS_OFF='load-sampler' CHOICES_BOOLS=\$'auto_sync=true\nkeep_awake_tools=false\n'
    choices_save '$STUBS/config'
  "
  [ "$status" -eq 0 ]
  grep -qx 'config set macos_groups_off power,trackpad' "$TEST_DIR/calls.log"
  grep -qx 'config set launchagents_off load-sampler' "$TEST_DIR/calls.log"
  grep -qx 'config set auto_sync true' "$TEST_DIR/calls.log"
  grep -qx 'config set keep_awake_tools false' "$TEST_DIR/calls.log"
}

# ── Explanation before the prompt ────────────────────────────────────

# Run a script with its output and every stub's PROMPT line in one file, in
# the order they happened. A stub's own output is hidden by the script (2>/dev/null),
# so each stub appends to the file itself.
prompt_stub() { stub "$1" 'echo "PROMPT '"$1"' $*" >> "'"$TEST_DIR"'/timeline.log"; '"${2:-exit 0}"; }
run_timeline() {
  : > "$TEST_DIR/timeline.log"
  status=0
  env PATH="$STUBS:$PATH" "$@" >> "$TEST_DIR/timeline.log" 2>&1 || status=$?
  output="$(cat "$TEST_DIR/timeline.log")"
}

# First line number of a pattern in the output, or 0.
line_of() { printf '%s\n' "$output" | grep -n -m1 -- "$1" | cut -d: -f1 | grep . || echo 0; }

@test "macos.sh explains the password prompt before sudo asks, and counts 0 prompts before their explanation" {
  prompt_stub sudo 'exit 1'
  stub id '[ "$1" = -Gn ] && echo "staff admin" || echo 501'
  for tool in defaults pmset killall osascript profiles fd; do stub "$tool" 'exit 0'; done
  run_timeline DOTFILES_SNAPSHOT_DONE=1 DOTFILES_MACOS_GROUPS_OFF=defaults-core bash "$REPO/macos.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local why prompt
  why="$(line_of 'Why macOS asks next: Power settings')"
  prompt="$(line_of 'PROMPT sudo')"
  [ "$why" -gt 0 ] && [ "$prompt" -gt 0 ] && [ "$why" -lt "$prompt" ] || { echo "why=$why prompt=$prompt"; echo "$output"; return 1; }
}

@test "macos.sh with power unchecked never asks for a password" {
  prompt_stub sudo 'exit 1'
  stub id 'echo "staff admin"'
  for tool in defaults pmset killall osascript profiles fd; do stub "$tool" 'exit 0'; done
  run_timeline DOTFILES_SNAPSHOT_DONE=1 DOTFILES_MACOS_GROUPS_OFF=defaults-core,power bash "$REPO/macos.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Skipping power management (unchecked in the install checklist)"* ]]
  [[ "$output" != *"PROMPT sudo"* ]]
  [[ "$output" == *"Skipping core macOS defaults"* ]]
}

@test "macos-apps.sh explains Automation before the first System Events call, and skips it when login items are unchecked" {
  prompt_stub osascript
  stub defaults 'exit 0'
  run_timeline DOTFILES_MACOS_GROUPS_OFF=defaults-apps DOTFILES_LOGIN_APPS= bash "$REPO/macos-apps.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local why prompt
  why="$(line_of 'Why macOS asks next: Login items')"
  prompt="$(line_of 'PROMPT osascript')"
  [ "$why" -gt 0 ] && [ "$prompt" -gt 0 ] && [ "$why" -lt "$prompt" ] || { echo "why=$why prompt=$prompt"; echo "$output"; return 1; }

  run_timeline DOTFILES_MACOS_GROUPS_OFF=defaults-apps,login-items DOTFILES_LOGIN_APPS= bash "$REPO/macos-apps.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Skipping login items (unchecked in the install checklist)"* ]]
  # The System Events call (the one that raises the Automation prompt) never runs.
  [[ "$output" != *"System Events"* ]]
}

@test "a privacy explanation shows once per Mac, the password explanation every run" {
  run bash -c "source '$REPO/lib/install-choices.sh'; choices_explain tcc-automation; choices_explain tcc-automation" 2>&1
  [ "$(printf '%s\n' "$output" | grep -c 'Why macOS asks next')" = 1 ]
  run bash -c "source '$REPO/lib/install-choices.sh'; choices_explain tcc-automation" 2>&1
  [ -z "$output" ]
  run bash -c "source '$REPO/lib/install-choices.sh'; choices_explain sudo-power" 2>&1
  [[ "$output" == *"Why macOS asks next"* ]]
  run bash -c "source '$REPO/lib/install-choices.sh'; choices_explain sudo-power" 2>&1
  [[ "$output" == *"Why macOS asks next"* ]]
}

@test "the Amphetamine sync explains Full Disk Access before it reads the app container" {
  mkdir -p "$TEST_DIR/Amphetamine.app" "$TEST_DIR/container/Data/Library/Preferences"
  prompt_stub ls
  stub defaults 'exit 1'
  run_timeline AMPHETAMINE_APP_PATH="$TEST_DIR/Amphetamine.app" AMPHETAMINE_CONTAINER_DIR="$TEST_DIR/container" \
    bash "$REPO/bin/dotfiles-amphetamine-sync" status
  local why prompt
  why="$(line_of 'Why macOS asks next: Amphetamine keeps')"
  [ "$why" -gt 0 ] || { echo "$output"; return 1; }
  # Any read of the app container (a stubbed ls or defaults) comes after the why.
  prompt="$(line_of 'PROMPT ls')"
  [ "$prompt" = 0 ] || [ "$why" -lt "$prompt" ]
}

# ── Per-key diff ─────────────────────────────────────────────────────

@test "defaults-preview --diff prints current → new for changing keys and skips matching ones" {
  # NSAutomaticWindowAnimationsEnabled already matches (bool false = 0); the float key is not set.
  stub defaults 'case "$*" in
  *NSAutomaticWindowAnimationsEnabled*) echo 0 ;;
  *) echo "does not exist" >&2; exit 1 ;;
esac'
  stub chezmoi 'echo 4'
  run env PATH="$STUBS:$PATH" bash "$REPO/bin/dotfiles-defaults-preview" --diff --scripts core
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"NSWindowResizeTime: (not set) → 0.001"* ]]
  [[ "$output" != *"NSAutomaticWindowAnimationsEnabled"* ]]
  [[ "$output" == *"would change; the rest already match."* ]]
  # --scripts core leaves the visual and app groups out.
  local apps_key
  apps_key="$(jq -r '[.[] | select(.script == "core") | .key] as $core | [.[] | select(.script == "apps" and (.key | IN($core[]) | not)) | .key][0]' "$REPO/data/macos-defaults.json")"
  [ -n "$apps_key" ] && [ "$apps_key" != null ]
  [[ "$output" != *"$apps_key"* ]]
  run env PATH="$STUBS:$PATH" bash "$REPO/bin/dotfiles-defaults-preview" --diff --scripts apps
  [[ "$output" == *"$apps_key"* ]]
}

@test "defaults-preview treats 0 and 0.0 as the same number" {
  stub defaults 'echo 0'
  stub chezmoi 'echo 4'
  run env PATH="$STUBS:$PATH" bash "$REPO/bin/dotfiles-defaults-preview" --diff --scripts core
  [[ "$output" != *"autohide-delay"* ]]
}

# ── Opt-out of LaunchAgents ──────────────────────────────────────────

@test "launchagents_off turns a job off in the preference rules; other jobs keep running" {
  stub chezmoi 'case "$*" in
  *launchagents_off*) echo "load-sampler,agent-scratch-prune" ;;
  *) echo "false false false core true" ;;
esac'
  run env PATH="$STUBS:$PATH" bash -c "
    source '$REPO/lib/launchagent-preferences.sh'
    launchagent_read_preferences || exit 9
    launchagent_preference_off com.dotfiles.load-sampler && echo off-load-sampler
    launchagent_preference_off com.dotfiles.agent-scratch-prune && echo off-scratch
    launchagent_preference_off com.dotfiles.gui-path || echo on-gui-path
  "
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"off-load-sampler"* ]]
  [[ "$output" == *"off-scratch"* ]]
  [[ "$output" == *"on-gui-path"* ]]
}

@test "an unreadable launchagents_off is no opt-out, never a guess" {
  stub chezmoi 'case "$*" in
  *launchagents_off*) echo "not a list; at all" ;;
  *) echo "false false false core true" ;;
esac'
  run env PATH="$STUBS:$PATH" bash -c "
    source '$REPO/lib/launchagent-preferences.sh'
    launchagent_read_preferences || exit 9
    launchagent_preference_off com.dotfiles.load-sampler || echo still-on
  "
  [[ "$output" == *"still-on"* ]]
}

@test "the apply template renders the checklist keys and the macOS script honors unchecked groups" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run env HOME="$TEST_DIR/home" chezmoi execute-template --source "$REPO" \
    --override-data '{"profile":"full","macos_preferences":true,"macos_groups_off":["defaults-visual","trackpad"]}' \
    < "$REPO/.chezmoiscripts/run_onchange_macos.sh.tmpl"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *'export DOTFILES_MACOS_GROUPS_OFF="defaults-visual,trackpad"'* ]]
  [[ "$output" == *"Skipping visual preferences"* ]]
  [[ "$output" == *"Skipping trackpad gestures"* ]]
  [[ "$output" == *"Applying app preferences"* ]]
  run env HOME="$TEST_DIR/home" chezmoi execute-template --source "$REPO" \
    --override-data '{"profile":"full","macos_preferences":true}' < "$REPO/.chezmoiscripts/run_onchange_macos.sh.tmpl"
  [[ "$output" == *"Applying visual preferences"* ]]
  [[ "$output" == *"macos-trackpad.sh"* ]]
}

@test "the weekly upgrade choice names its real hour and its Topgrade need (#1766)" {
  local label
  label="$(jq -r '.items[] | select(.id == "auto-upgrade") | .label' "$CHOICES")"
  grep -A1 '<key>Hour</key>' "$REPO/launchagents/com.dotfiles.dotfiles-upgrade.plist.tmpl" | grep -q '<integer>9</integer>'
  [[ "$label" == *"Sunday 9 AM"* ]] || { echo "$label"; return 1; }
  [[ "$label" == *"brew install topgrade"* ]] || { echo "$label"; return 1; }
}
