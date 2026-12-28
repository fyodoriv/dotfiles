#!/usr/bin/env bats
# `dotfiles config` shows and changes settings against one table,
# config/settings.yaml. Values live under `data:` in
# ~/.config/chezmoi/chezmoi.yaml. `config set` validates, never applies.

load test_helper

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
TABLE="$REPO_ROOT/config/settings.yaml"
# The real chezmoi, found before setup puts a logging fake first on PATH.
REAL_CHEZMOI="$(command -v chezmoi || true)"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  unset XDG_CONFIG_HOME
  export DOTFILES_LOCK="$TEST_DIR/dotfiles.lock"
  CFG="$HOME/.config/chezmoi/chezmoi.yaml"
  mkdir -p "$HOME/.config/chezmoi" "$TEST_DIR/bin"
  cat > "$CFG" <<'EOF'
sourceDir: "/tmp/dotfiles-source"
data:
  profile: "core"
  is_enterprise: false
  brew_skip:
    []
  owner_machine: false
  morning_hour: 8
  git_work_name: "Alex Example"
  git_work_email: "alex@example.com"
EOF
  chmod 600 "$CFG"
  # Any chezmoi or sudo call is logged: config must call neither.
  for tool in chezmoi sudo; do
    printf '#!/bin/bash\necho "%s $*" >> "%s/calls.log"\n' "$tool" "$TEST_DIR" > "$TEST_DIR/bin/$tool"
    chmod +x "$TEST_DIR/bin/$tool"
  done
  export PATH="$TEST_DIR/bin:$PATH"
}

teardown() { rm -rf "$TEST_DIR"; }

cfg() { run bash "$REPO_ROOT/bin/dotfiles" config "$@"; }
table_keys() { yq -r '.settings | keys | .[]' "$TABLE"; }
cfg_hash() { shasum -a 256 "$CFG" | awk '{ print $1 }'; }

@test "history defaults to seven only on owner Macs and accepts zero to disable" {
  cfg get agent_history_days
  [ "$output" = 0 ]
  sed -i.bak 's/^  owner_machine: false$/  owner_machine: true/' "$CFG" && rm -f "$CFG.bak"
  cfg get agent_history_days
  [ "$output" = 7 ]
  cfg set agent_history_days 6
  [ "$status" -eq 2 ]
  cfg set agent_history_days 0
  [ "$status" -eq 0 ]
  cfg get agent_history_days
  [ "$output" = 0 ]
}

@test "owner upgrade offers seven for legacy zero and remembers an explicit off" {
  [ -n "$REAL_CHEZMOI" ] || skip "chezmoi is unavailable"
  sed -i.bak 's/^  owner_machine: false$/  owner_machine: true/' "$CFG" && rm -f "$CFG.bak"
  echo '  agent_history_days: 0' >> "$CFG"
  cp "$CFG" "$TEST_DIR/legacy"
  "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config "$CFG" --config-path "$CFG" --promptDefaults >/dev/null 2>&1
  cfg get agent_history_days
  [ "$output" = 7 ]
  cp "$TEST_DIR/legacy" "$CFG"
  cfg set agent_history_days 0
  [ "$status" -eq 0 ]
  [ "$(yq -r '.data.agent_history_configured' "$CFG")" = true ]
  "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config "$CFG" --config-path "$CFG" --promptDefaults >/dev/null 2>&1
  "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config "$CFG" --config-path "$CFG" --promptDefaults >/dev/null 2>&1
  cfg get agent_history_days
  [ "$output" = 0 ]
}

@test "owner-machine scope default is off and explicit choices survive init" {
  [ -n "$REAL_CHEZMOI" ] || skip "chezmoi is unavailable"
  local choice dir config actual
  for choice in absent true false; do
    dir="$TEST_DIR/owner-$choice"
    config="$dir/chezmoi.yaml"
    mkdir -p "$dir/home"
    printf 'sourceDir: "%s"\ndata:\n  owner_machine: true\n' "$REPO_ROOT" > "$config"
    [ "$choice" = absent ] || printf '  gh_admin_scopes: %s\n' "$choice" >> "$config"
    HOME="$dir/home" "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config "$config" --config-path "$config" --promptDefaults >/dev/null 2>&1
    actual="$(yq -r '.data.gh_admin_scopes' "$config")"
    echo "choice=$choice actual=$actual"
    if [ "$choice" = absent ]; then [ "$actual" = false ]; else [ "$actual" = "$choice" ]; fi
  done
}

@test "config lists every setting in the table with its value, source, and allowed values" {
  cfg
  [ "$status" -eq 0 ]
  local key
  while IFS= read -r key; do
    printf '%s\n' "$output" | grep -qE "^$key +" || { echo "missing row: $key"; return 1; }
  done < <(table_keys)
  printf '%s\n' "$output" | grep -qE '^profile +core +default +core\|full$'
  printf '%s\n' "$output" | grep -qE '^git_work_name +Alex Example +chezmoi\.yaml '
  # A key that is not in the file shows its default.
  printf '%s\n' "$output" | grep -qE '^weekly_metrics +false +default +true\|false$'
  [[ "$output" == *"dotfiles config set <key> <value>"* ]]
}

@test "config get prints only the value; auto sync stays off on the owner machine" {
  cfg get morning_hour
  [ "$status" -eq 0 ] && [ "$output" = "8" ]
  cfg get weekly_metrics
  [ "$output" = "false" ]
  cfg get auto_sync
  [ "$output" = "false" ]
  sed -i.bak 's/^  owner_machine: false$/  owner_machine: true/' "$CFG" && rm -f "$CFG.bak"
  cfg get auto_sync
  [ "$output" = "false" ]
  cfg
  printf '%s\n' "$output" | grep -qE '^auto_sync +false +default '
}

@test "config <key> explains one setting" {
  cfg weekly_metrics
  [ "$status" -eq 0 ]
  [[ "$output" == *"Value:     false"* ]]
  [[ "$output" == *"Source:    default"* ]]
  [[ "$output" == *"Default:   false"* ]]
  [[ "$output" == *"Allowed:   true|false"* ]]
  [[ "$output" == *"What:      "*"metrics"* ]]
}

@test "config set saves a bool that config get reads back, and keeps the file private" {
  cfg set weekly_metrics true
  [ "$status" -eq 0 ]
  [[ "$output" == *"weekly_metrics: false → true"* ]]
  [[ "$output" == *"Next: dotfiles apply"* ]]
  [ "$(yq '.data.weekly_metrics | tag' "$CFG")" = '!!bool' ]
  cfg get weekly_metrics
  [ "$output" = "true" ]
  [ "$(stat -f %Lp "$CFG")" = "600" ]
  # Other values and the rest of the file are kept.
  [ "$(yq '.data.git_work_name' "$CFG")" = "Alex Example" ]
  [ "$(yq '.sourceDir' "$CFG")" = "/tmp/dotfiles-source" ]
}

@test "config set normalizes yes and writes whole numbers as numbers" {
  cfg set home_theater yes
  [ "$status" -eq 0 ]
  [ "$(yq '.data.home_theater' "$CFG")" = "true" ]
  cfg set morning_hour 07
  [ "$status" -eq 0 ]
  [ "$(yq '.data.morning_hour' "$CFG")" = "7" ]
  [ "$(yq '.data.morning_hour | tag' "$CFG")" = '!!int' ]
  cfg set profile full
  [ "$(yq '.data.profile' "$CFG")" = "full" ]
  cfg set profile full
  [[ "$output" == *"already full. Nothing changed."* ]]
}

@test "config set takes auto or a whole number for heavy_run_max_load" {
  cfg set heavy_run_max_load auto
  [ "$status" -eq 0 ]
  [ "$(yq '.data.heavy_run_max_load' "$CFG")" = "auto" ]
  cfg set heavy_run_max_load 70
  [ "$status" -eq 0 ]
  [ "$(yq '.data.heavy_run_max_load | tag' "$CFG")" = '!!int' ]
  cfg set heavy_run_max_load xyz
  [ "$status" -ne 0 ]
  [[ "$output" == *"or auto"* ]]
}

@test "config set refuses a bad value with the reason and leaves the file unchanged" {
  local before key value
  before="$(cfg_hash)"
  while IFS='|' read -r key value; do
    cfg set "$key" "$value"
    [ "$status" -eq 2 ] || { echo "$key=$value: status $status: $output"; return 1; }
    [[ "$output" == *"is not allowed"* ]] || { echo "$key=$value: $output"; return 1; }
  done <<'EOF'
weekly_metrics|maybe
profile|medium
morning_hour|24
morning_minute|-1
dotfiles_dir|/etc
dotfiles_dir|apps/../..
git_work_email|not-an-email
github_enterprise_host|bad host
claude_effort|max
brew_skip|bad name
EOF
  [ "$(cfg_hash)" = "$before" ]
}

@test "config set refuses an unknown key and a missing value" {
  cfg set no_such_setting 1
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown setting: no_such_setting"* ]]
  cfg set profile
  [ "$status" -eq 2 ]
  [[ "$output" == *"core|full"* ]]
}

@test "config set stores text literally: no shell or YAML injection" {
  local value='A "q"; $(touch '"$TEST_DIR"'/pwned) `id` #x'
  cfg set git_work_name "$value"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/pwned" ]
  cfg get git_work_name
  [ "$output" = "$value" ]
  [ "$(yq '.data.git_work_name' "$CFG")" = "$value" ]
}

@test "config set writes a list and clears it" {
  cfg set brew_skip ' watchman, rancher '
  [ "$status" -eq 0 ]
  [ "$(yq '.data.brew_skip | length' "$CFG")" = "2" ]
  [ "$(yq '.data.brew_skip[1]' "$CFG")" = "rancher" ]
  cfg get brew_skip
  [ "$output" = "watchman,rancher" ]
  cfg set brew_skip ''
  [ "$status" -eq 0 ]
  [ "$(yq '.data.brew_skip | length' "$CFG")" = "0" ]
}

@test "config set accepts a leading-dash value for login_apps and reads it back" {
  cfg set login_apps -Ghostty
  [ "$status" -eq 0 ]
  cfg get login_apps
  [ "$status" -eq 0 ]
  [ "$output" = "-Ghostty" ]
  [ "$(yq '.data.login_apps | tag' "$CFG")" = '!!seq' ]
  [ "$(yq '.data.login_apps | length' "$CFG")" = "1" ]
  [ "$(yq '.data.login_apps[0]' "$CFG")" = "-Ghostty" ]
}

@test "config set accepts a mixed list value with a leading-dash entry" {
  cfg set login_apps Maccy,-Ghostty
  [ "$status" -eq 0 ]
  cfg get login_apps
  [ "$status" -eq 0 ]
  [ "$output" = "Maccy,-Ghostty" ]
  [ "$(yq '.data.login_apps | length' "$CFG")" = "2" ]
  [ "$(yq '.data.login_apps[0]' "$CFG")" = "Maccy" ]
  [ "$(yq '.data.login_apps[1]' "$CFG")" = "-Ghostty" ]
}

@test "config set accepts -- as the end of options and never treats it as a value" {
  local before
  cfg set login_apps -- -Ghostty
  [ "$status" -eq 0 ]
  cfg get -- login_apps
  [ "$status" -eq 0 ]
  [ "$output" = "-Ghostty" ]
  cfg set -- login_apps Maccy,-Ghostty
  [ "$status" -eq 0 ]
  cfg get login_apps
  [ "$output" = "Maccy,-Ghostty" ]
  cfg -- login_apps
  [ "$status" -eq 0 ]
  [[ "$output" == *"Value:     Maccy,-Ghostty"* ]]
  before="$(cfg_hash)"
  cfg set login_apps --
  [ "$status" -eq 2 ]
  [[ "$output" == *"give a value"* ]]
  [ "$(cfg_hash)" = "$before" ]
}

@test "config set validates a leading-dash value and still rejects unknown options" {
  local before
  before="$(cfg_hash)"
  cfg set morning_hour -1
  [ "$status" -eq 2 ]
  [[ "$output" == *"morning_hour: '-1' is not allowed"* ]]
  cfg set login_apps --unknown-option value
  [ "$status" -eq 2 ]
  [[ "$output" == *"is not allowed"* ]]
  cfg set --unknown-option value
  [ "$status" -eq 2 ]
  [[ "$output" == *"Unknown option for dotfiles config: --unknown-option"* ]]
  cfg set login_apps -Ghostty --unknown-option
  [ "$status" -eq 2 ]
  [[ "$output" == *"Unknown option for dotfiles config: --unknown-option"* ]]
  [ "$(cfg_hash)" = "$before" ]
  cfg set git_work_name -h
  [ "$status" -eq 0 ]
  cfg get git_work_name
  [ "$output" = "-h" ]
  cfg set --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "a list setting with a scalar default shows it, and set writes a list" {
  cfg get claude_disabled_plugins
  [ "$status" -eq 0 ]
  [ "$output" = "prisma@synced" ]
  cfg set claude_disabled_plugins 'prisma@synced,other@synced'
  [ "$status" -eq 0 ]
  [ "$(yq '.data.claude_disabled_plugins | length' "$CFG")" = "2" ]
  cfg set claude_disabled_plugins ''
  [ "$status" -eq 0 ]
  [ "$(yq '.data.claude_disabled_plugins | length' "$CFG")" = "0" ]
}

@test "an optional setting set to empty is removed, so the built-in default applies" {
  cfg set claude_effort high
  [ "$(yq '.data.claude_effort' "$CFG")" = "high" ]
  cfg set claude_effort ''
  [ "$status" -eq 0 ]
  [ "$(yq '.data | has("claude_effort")' "$CFG")" = "false" ]
}

@test "config set never applies and never uses sudo" {
  cfg set weekly_metrics true
  [ "$status" -eq 0 ]
  [ ! -s "$TEST_DIR/calls.log" ]
  # No sudo or apply command in the code (comments may name them).
  ! grep -v '^[[:space:]]*#' "$REPO_ROOT/bin/dotfiles-config" | grep -qwE 'sudo|chezmoi apply'

}

@test "config set without a chezmoi config names the install step" {
  rm -f "$CFG"
  cfg set profile full
  [ "$status" -eq 1 ]
  [[ "$output" == *"dotfiles install plan"* ]]
  cfg
  [ "$status" -eq 0 ]
  [[ "$output" == *"does not exist yet"* ]]
}

@test "Podman idle settings validate and survive init until cleared" {
  [ -n "$REAL_CHEZMOI" ] || skip "chezmoi not installed"
  cfg get podman_idle_minutes
  [ "$status" -eq 0 ] && [ "$output" = 30 ]
  cfg set podman_idle_machine 'ssh://remote'
  [ "$status" -ne 0 ]
  cfg set podman_idle_minutes 1441
  [ "$status" -ne 0 ]
  cfg set podman_idle_machine local-fixture
  [ "$status" -eq 0 ]
  cfg set podman_idle_minutes 45
  [ "$status" -eq 0 ]
  "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config "$CFG" --config-path "$CFG" --promptDefaults >/dev/null 2>&1
  [ "$(yq -r '.data.podman_idle_machine' "$CFG")" = local-fixture ]
  [ "$(yq -r '.data.podman_idle_minutes' "$CFG")" = 45 ]
  cfg set podman_idle_machine ""
  [ "$status" -eq 0 ]
  [ "$(yq -r '.data | has("podman_idle_machine")' "$CFG")" = false ]
}

@test "browser connection settings survive init" {
  [ -n "$REAL_CHEZMOI" ] || skip "chezmoi not installed"
  cfg set browser_connect_port 9333
  [ "$status" -eq 0 ]
  cfg set browser_connect_attempts 4
  [ "$status" -eq 0 ]
  "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config "$CFG" --config-path "$CFG" --promptDefaults >/dev/null 2>&1
  [ "$(yq -r '.data.browser_connect_port' "$CFG")" = 9333 ]
  [ "$(yq -r '.data.browser_connect_attempts' "$CFG")" = 4 ]
}

@test "settings table defaults match a new-user render of .chezmoi.yaml.tmpl" {
  [ -n "$REAL_CHEZMOI" ] || skip "chezmoi not installed"
  local render="$TEST_DIR/render.yaml" key type def opt got want ref refs
  # A home with no chezmoi config yet, as on a new Mac.
  mkdir -p "$TEST_DIR/new-home"
  HOME="$TEST_DIR/new-home" "$REAL_CHEZMOI" init --source "$REPO_ROOT" --config-path "$render" --promptDefaults >/dev/null 2>&1
  [ -s "$render" ]
  rendered() {
    yq -r ".data | has(\"$1\")" "$render" | grep -qx true || return 1
    yq -r ".data[\"$1\"] as \$v | (if (\$v | tag) == \"!!seq\" then (\$v | join(\",\")) else (\$v | tostring) end)" "$render"
  }
  # Every rendered key is in the table.
  while IFS= read -r key; do
    yq -e ".settings | has(\"$key\")" "$TABLE" >/dev/null || { echo "template key not in the table: $key"; return 1; }
  done < <(yq -r '.data | keys | .[]' "$render")
  # Every table key has the template's default (or is optional and omitted).
  while IFS=$'\t' read -r key opt def; do
    [ "$def" = "null" ] && def=""
    if ! got="$(rendered "$key")"; then
      [ "$opt" = "true" ] || { echo "not rendered and not optional: $key"; return 1; }
      continue
    fi
    case "$def" in
      derived) continue ;;
      @*)
        want=false
        IFS='|' read -r -a refs <<< "${def#@}"
        for ref in "${refs[@]}"; do
          yq -e ".settings | has(\"$ref\")" "$TABLE" >/dev/null || { echo "$key refers to unknown $ref"; return 1; }
          [ "$(rendered "$ref")" = "true" ] && want=true
        done
        ;;
      *) want="$def" ;;
    esac
    [ "$got" = "$want" ] || { echo "$key: table default '$want', template renders '$got'"; return 1; }
  done < <(yq -r '.settings | to_entries | .[] | .key + "\t" + ((.value.optional // false) | tostring) + "\t" + (.value.default | tostring)' "$TABLE")
}

@test "every table key is in the template's data block and in the README Configuration table" {
  local key section
  section="$(awk '/^### Configuration/ { on = 1; next } on && /^### / { exit } on' "$REPO_ROOT/README.md")"
  while IFS= read -r key; do
    grep -qE "^  $key:( |\$)" "$REPO_ROOT/.chezmoi.yaml.tmpl" || { echo "not in the template data: $key"; return 1; }
    [[ "$section" == *"\`$key\`"* ]] || { echo "not in README Configuration: $key"; return 1; }
  done < <(table_keys)
}
