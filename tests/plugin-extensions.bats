#!/usr/bin/env bats
# Typed extension points for company plugins (issue #145, step 6).

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
CLI="$BATS_TEST_DIRNAME/../bin/dotfiles-plugin"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export MARKER="$TEST_DIR/ran"
  unset DOTFILES_PLUGINS_LOCK DOTFILES_PLUGINS_HOME
  mkdir -p "$HOME" "$TEST_DIR/stub"
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/stub/chezmoi"
  printf '#!/bin/sh\necho "brew $*" >> "%s"\n[ -z "${BREW_FAIL:-}" ]\n' "$MARKER" > "$TEST_DIR/stub/brew"
  cat > "$TEST_DIR/stub/launchctl" <<'STUB'
#!/bin/bash
case "$1" in
  print-disabled) exit 0 ;;
  print) [ -f "$HOME/${2##*/}.loaded" ] && exit 0 || exit 113 ;;
esac
echo "launchctl $*" >> "$MARKER"
case "$1" in
  bootout) rm -f "$HOME/${2##*/}.loaded" ;;
  bootstrap)
    [ "${LOAD_STATUS:-0}" = 0 ] || exit "$LOAD_STATUS"
    file="${3##*/}"
    touch "$HOME/${file%.plist}.loaded" ;;
esac
STUB
  export DOTFILES_LAUNCHAGENTS_DIR="$TEST_DIR/LaunchAgents" XDG_STATE_HOME="$HOME/.local/state"
  chmod +x "$TEST_DIR/stub/"*
  export PATH="$TEST_DIR/stub:$PATH"
  PLUGIN="$TEST_DIR/dotfiles-acme"
  mkdir -p "$PLUGIN"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# install_plugin <capabilities yaml> <contributes yaml>
install_plugin() {
  printf 'schema: 1\nname: acme\nversion: 1.0.0\ncapabilities:\n%s\ncontributes:\n%s\n' "$1" "$2" \
    > "$PLUGIN/dotfiles-plugin.yaml"
  bash "$CLI" add --dev "$PLUGIN" --yes >/dev/null
}

ext() {
  bash -c 'for f in plugin plugin-capabilities plugin-extensions; do source "$1/lib/$f.sh"; done; shift; "$@"' \
    _ "$REPO_ROOT" "$@"
}

@test "6a: a declared plugin Brewfile gets its own brew bundle pass" {
  printf 'tap "acme/private"\ncask "acme-app"\nbrew "jq"\n' > "$PLUGIN/Brewfile"
  install_plugin '  brew: {taps: [acme/private], casks: true}' '  brewfile: Brewfile'
  run ext plugin_brew_pass
  [ "$status" -eq 0 ]
  grep -qE "^brew bundle --no-upgrade --file=.*/dotfiles-acme/Brewfile$" "$MARKER"
}

@test "6a: an undeclared tap refuses the plugin Brewfile" {
  printf 'tap "other/tap"\n' > "$PLUGIN/Brewfile"
  install_plugin '  brew: {taps: [acme/private]}' '  brewfile: Brewfile'
  run ext plugin_brew_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"capability not declared: brew_tap other/tap (plugin acme)"* ]]
  [ ! -f "$MARKER" ]
}

@test "6a: casks need capabilities.brew.casks" {
  printf 'cask "acme-app"\n' > "$PLUGIN/Brewfile"
  install_plugin '  sudo: false' '  brewfile: Brewfile'
  run ext plugin_brew_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"capability not declared: brew_cask"* ]]
}

@test "6a: a failed bundle is reported as unreachable, not a silent pass" {
  printf 'brew "jq"\n' > "$PLUGIN/Brewfile"
  install_plugin '  sudo: false' '  brewfile: Brewfile'
  BREW_FAIL=1 run ext plugin_brew_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"unreachable (plugin acme)"* ]]
}

@test "6a: a plugin that fails verification is skipped" {
  printf 'brew "jq"\n' > "$PLUGIN/Brewfile"
  install_plugin '  sudo: false' '  brewfile: Brewfile'
  printf '  sudo: true\n' >> "$PLUGIN/dotfiles-plugin.yaml"
  sed -i.bak '/^  sudo: false$/d' "$PLUGIN/dotfiles-plugin.yaml" && rm -f "$PLUGIN/dotfiles-plugin.yaml.bak"
  run ext plugin_brew_pass
  [[ "$output" == *"skipped plugin acme"* ]]
  [ ! -f "$MARKER" ]
}

plist() {
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$1</string>
<key>ProgramArguments</key><array><string>@PLUGIN_DIR@/bin/run</string><string>@HOME@</string></array>
</dict></plist>
PLIST
}

@test "6b: a declared LaunchAgent template is rendered, installed and loaded" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  run ext plugin_launchagents_pass
  [ "$status" -eq 0 ]
  dest="$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist"
  [ -f "$dest" ]
  grep -q "<string>$HOME</string>" "$dest"
  grep -q "dotfiles-acme/bin/run" "$dest"
  ! grep -q '@HOME@\|@PLUGIN_DIR@' "$dest" || false
  grep -q "launchctl bootstrap gui/" "$MARKER"
}

@test "6b: a changed plugin waits before replacing the plist and retries error 5" {
  mkdir -p "$PLUGIN/launchagents" "$DOTFILES_LAUNCHAGENTS_DIR"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  export OLD_PLIST="$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist"
  echo old > "$OLD_PLIST"
  cat "$BATS_TEST_DIRNAME/fixtures/slow-launchctl.sh" > "$TEST_DIR/stub/launchctl"
  run ext plugin_launchagents_pass
  [ "$status" -eq 0 ]
  [ -e "$HOME/loaded" ]
  [ ! -e "$HOME/early-replacement" ]
  [ "$(paste -sd, "$HOME/calls")" = print-disabled,bootout,print,print,bootstrap,bootstrap ]
}

@test "6b: a disabled plugin stays off across two successful applies" {
  mkdir -p "$PLUGIN/launchagents" "$DOTFILES_LAUNCHAGENTS_DIR"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  local dest="$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist"
  local pending="$XDG_STATE_HOME/dotfiles/plugins/acme.launchagents.com.acme.sync.pending"
  mkdir -p "${pending%/*}"
  touch "$pending"
  echo old > "$dest"
  cat > "$TEST_DIR/stub/launchctl" <<'STUB'
#!/bin/bash
echo "$1" >> "$MARKER"
case "$1" in
  print-disabled) echo '"com.acme.sync" => disabled' ;;
  print) exit 113 ;;
  bootstrap) exit 5 ;;
esac
STUB
  printf '#!/bin/sh\necho sleep >> "$MARKER"\n' > "$TEST_DIR/stub/sleep"
  chmod +x "$TEST_DIR/stub/sleep"
  run ext plugin_launchagents_pass
  local first_status="$status" first_output="$output"
  run ext plugin_launchagents_pass
  [ "$first_status $status" = "0 0" ]
  [ "$(cat "$MARKER")" = $'print-disabled\nprint-disabled' ]
  [ "$first_output" = "⊘ Skipping com.acme.sync (disabled in launchd)" ]
  [ "$output" = "$first_output" ]
  [ ! -e "$pending" ]
  grep -q "dotfiles-acme/bin/run" "$dest"
}

@test "6b: a failed load reports the label and retries the same plist next time" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  cat > "$TEST_DIR/stub/launchctl" <<'STUB'
#!/bin/bash
echo "$1" >> "$MARKER"
case "$1" in
  print) exit 113 ;;
  bootstrap) exit "${LOAD_STATUS:-0}" ;;
esac
STUB
  LOAD_STATUS=64 run ext plugin_launchagents_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not load com.acme.sync"* ]]
  [[ "$output" != *"→ loaded"* ]]
  [ "$(grep -c '^bootstrap$' "$MARKER")" -eq 1 ]
  run ext plugin_launchagents_pass
  [ "$status" -eq 0 ]
  [ "$(grep -c '^bootstrap$' "$MARKER")" -eq 2 ]
}

@test "6b: recover an unloaded matching plist left without a pending marker" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  ext plugin_launchagents_pass
  rm "$HOME/com.acme.sync.loaded"
  [ ! -e "$XDG_STATE_HOME/dotfiles/plugins/acme.launchagents.com.acme.sync.pending" ]
  ext plugin_launchagents_pass
  [ -f "$HOME/com.acme.sync.loaded" ]
  [ "$(grep -c '^launchctl bootstrap ' "$MARKER")" -eq 2 ]
}

apply_agents() {
  local script="$TEST_DIR/apply-agents"
  printf 'set -euo pipefail\nfailed=%s\nfailed_names=(core)\n' "${1:-0}" > "$script"
  sed -n '/^# .*Company plugin LaunchAgents/,$p' "$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl" >> "$script"
  grep -qx "plugin_failed=false" "$script" || return 2
  SOURCE_DIR="$REPO_ROOT" bash -ec 'bash "$1"; echo "later step ran"' _ "$script"
}

plugin_job_doctor() {
  bash -c '
    check() { if eval "$3"; then echo "PASS $1"; else echo "FAIL $1 ${5:-$2}"; fi; }
    audit_warn() { :; }
    DOTFILES_DIR="$1"; source "$1/modules/plugins/doctor.sh"' _ "$REPO_ROOT"
}

@test "6b: a persistent plugin load failure reaches doctor without blocking later steps" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  export LOAD_STATUS=64
  run apply_agents
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not load com.acme.sync"*"dotfiles apply"* ]]
  [[ "$output" != *"All LaunchAgents active"* ]]
  [[ "$output" == *"later step ran"* ]]
  run plugin_job_doctor
  grep -q '^FAIL plugins\.acme\.launchagents .*com\.acme\.sync' <<< "$output"
  local marker="$XDG_STATE_HOME/dotfiles/plugins/acme.launchagents.com.acme.sync.pending"
  cp "$marker" "$TEST_DIR/first"
  run apply_agents
  [ "$status" -eq 0 ]
  run cmp "$marker" "$TEST_DIR/first"
  [ "$status" -eq 1 ]
  touch "$HOME/com.acme.sync.loaded"
  run plugin_job_doctor
  grep -qx 'PASS plugins\.acme\.launchagents' <<< "$output"
  run apply_agents
  [ "$status" -eq 0 ]
  [ ! -e "$marker" ]
  [ "$(grep -c '^launchctl bootstrap ' "$MARKER")" -eq 2 ]
}

@test "6b: a core job failure still stops apply" {
  run apply_agents 1
  [ "$status" -eq 1 ]
  [[ "$output" == *"manual follow-up: core"* ]]
  [[ "$output" != *"later step ran"* ]]
}

@test "6b: bad and empty locks warn instead of claiming all jobs are active" {
  mkdir -p "$XDG_CONFIG_HOME/dotfiles"
  local lock="$XDG_CONFIG_HOME/dotfiles/plugins.lock"
  printf 'plugins: [unclosed\n' > "$lock"
  for mode in broken empty; do
    if [ "$mode" = empty ]; then : > "$lock"; fi
    run apply_agents
    [ "$status" -eq 0 ]
    [[ "$output" == *"plugins.lock cannot be read"* ]]
    [[ "$output" != *"All LaunchAgents active"* ]]
  done
  printf 'plugins: {}\n' > "$lock"
  run apply_agents
  [ "$status" -eq 0 ]
  [[ "$output" == *"All LaunchAgents active"* ]]
}

@test "6b: an undeclared Label is refused and not installed" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.other.agent > "$PLUGIN/launchagents/x.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  run ext plugin_launchagents_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"capability not declared: launchagents com.other.agent (plugin acme)"* ]]
  [ ! -e "$DOTFILES_LAUNCHAGENTS_DIR/com.other.agent.plist" ]
}

@test "6b: an unchanged agent is not reloaded" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  ext plugin_launchagents_pass
  rm -f "$MARKER"
  run ext plugin_launchagents_pass
  [ "$status" -eq 0 ]
  [ ! -f "$MARKER" ]
}

@test "6b: apply unloads only the dropped LaunchAgent and forgets it once" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.a > "$PLUGIN/launchagents/a.plist"
  plist com.acme.b > "$PLUGIN/launchagents/b.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  ext plugin_launchagents_pass
  state="$XDG_STATE_HOME/dotfiles/plugins/acme.launchagents"
  [ -f "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.b.plist" ]
  grep -Fxq com.acme.b "$state"

  rm "$PLUGIN/launchagents/b.plist" "$MARKER"
  ext plugin_launchagents_pass
  [ ! -e "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.b.plist" ]
  [ -f "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.a.plist" ]
  [ "$(cat "$state")" = com.acme.a ]
  [ "$(cat "$MARKER")" = "launchctl bootout gui/$(id -u)/com.acme.b" ]

  rm "$MARKER"
  ext plugin_launchagents_pass
  [ ! -e "$MARKER" ]
}

@test "6b: the last plugin to drop a shared LaunchAgent unloads it" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  ext plugin_launchagents_pass
  state="$XDG_STATE_HOME/dotfiles/plugins/acme.launchagents"
  cp "$state" "$XDG_STATE_HOME/dotfiles/plugins/other.launchagents"
  rm "$PLUGIN/launchagents/sync.plist" "$MARKER"
  ext plugin_launchagents_pass
  [ ! -s "$state" ]
  [ ! -e "$MARKER" ]
  [ -f "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist" ]

  cp "$XDG_STATE_HOME/dotfiles/plugins/other.launchagents" "$state"
  ext plugin_launchagents_remove other
  [ ! -e "$MARKER" ]
  [ -f "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist" ]

  ext plugin_launchagents_pass
  [ ! -e "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist" ]
  [ "$(cat "$MARKER")" = "launchctl bootout gui/$(id -u)/com.acme.sync" ]
}

@test "6b: a failed render keeps prior labels until the contribution is removed" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  ext plugin_launchagents_pass
  rm "$MARKER"
  plist com.other.refused > "$PLUGIN/launchagents/sync.plist"
  run ext plugin_launchagents_pass
  [ "$status" -ne 0 ]
  [ ! -e "$MARKER" ]
  [ -f "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist" ]

  yq -i 'del(.contributes.launchagents)' "$PLUGIN/dotfiles-plugin.yaml"
  ext plugin_launchagents_pass
  [ ! -e "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist" ]
  [ "$(cat "$MARKER")" = "launchctl bootout gui/$(id -u)/com.acme.sync" ]
}

@test "6b: plugin remove unloads and deletes its LaunchAgents" {
  mkdir -p "$PLUGIN/launchagents"
  plist com.acme.sync > "$PLUGIN/launchagents/sync.plist"
  install_plugin '  launchagents: [com.acme.*]' '  launchagents: launchagents'
  ext plugin_launchagents_pass
  run bash "$CLI" remove acme --yes
  [ "$status" -eq 0 ]
  [ ! -e "$DOTFILES_LAUNCHAGENTS_DIR/com.acme.sync.plist" ]
  grep -q "launchctl bootout gui/.*/com.acme.sync" "$MARKER"
}

@test "6d: a declared shell fragment is sourced by the generated loader" {
  mkdir -p "$PLUGIN/shell"
  printf 'export ACME_FRAGMENT=loaded\n' > "$PLUGIN/shell/zshrc.zsh"
  install_plugin '  shell_fragment: true' '  shell: shell/zshrc.zsh'
  run ext plugin_shell_pass
  [ "$status" -eq 0 ]
  loader="$XDG_STATE_HOME/dotfiles/plugin-shell.zsh"
  run zsh -fc "source '$loader'; print -r -- \$ACME_FRAGMENT"
  [ "$output" = loaded ]
}

@test "6d: an undeclared shell fragment is left out" {
  mkdir -p "$PLUGIN/shell"
  printf 'touch "%s"\n' "$MARKER" > "$PLUGIN/shell/zshrc.zsh"
  install_plugin '  sudo: false' '  shell: shell/zshrc.zsh'
  run ext plugin_shell_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"capability not declared: shell_fragment (plugin acme)"* ]]
  ! grep -q zshrc.zsh "$XDG_STATE_HOME/dotfiles/plugin-shell.zsh"
}

@test "6d: plugin add and remove refresh the loader" {
  mkdir -p "$PLUGIN/shell"
  printf ':\n' > "$PLUGIN/shell/zshrc.zsh"
  install_plugin '  shell_fragment: true' '  shell: shell/zshrc.zsh'
  grep -q 'shell/zshrc.zsh' "$XDG_STATE_HOME/dotfiles/plugin-shell.zsh"
  bash "$CLI" remove acme --yes
  ! grep -q 'shell/zshrc.zsh' "$XDG_STATE_HOME/dotfiles/plugin-shell.zsh"
}

@test "6d: home/zshrc loads plugin fragments before ~/.zshrc.local" {
  run awk '/plugin-shell.zsh/ && !p { p = NR } /source ~\/.zshrc.local/ && !l && p { l = NR } END { exit !(p && l && p < l) }' \
    "$REPO_ROOT/home/zshrc"
  [ "$status" -eq 0 ]
}

@test "6c: settings merge default < plugin < user < force, and reports conflicts" {
  mkdir -p "$PLUGIN/settings" "$XDG_CONFIG_HOME/dotfiles/settings"
  printf '{"a": 1, "b": {"x": 1, "y": 1}, "c": 1, "d": 1}\n' > "$TEST_DIR/base.json"
  printf '{"b": {"x": 2}, "c": 2, "d": 2, "_force": {"d": 9}}\n' > "$PLUGIN/settings/vscode.json"
  printf '{"c": 3, "d": 3}\n' > "$XDG_CONFIG_HOME/dotfiles/settings/vscode.user.json"
  install_plugin '  sudo: false' '  settings: {vscode: settings/vscode.json}'
  run ext plugin_settings_merge vscode "$TEST_DIR/base.json" "$TEST_DIR/out.json"
  [ "$status" -eq 0 ]
  [ "$(jq -c . "$TEST_DIR/out.json")" = '{"a":1,"b":{"x":2,"y":1},"c":3,"d":9}' ]
  [[ "$output" == *"settings conflict (vscode): c: plugin acme vs user"* ]]
  [[ "$output" == *"settings conflict (vscode): d: plugin acme vs user"* ]]
  [[ "$output" != *"conflict (vscode): b.x"* ]]
}

@test "6c: with no plugins the core settings pass through unchanged" {
  printf '{"a": 1}\n' > "$TEST_DIR/base.json"
  run ext plugin_settings_merge vscode "$TEST_DIR/base.json" "$TEST_DIR/out.json"
  [ "$status" -eq 0 ]
  [ "$(jq -c . "$TEST_DIR/out.json")" = '{"a":1}' ]
}

@test "6c: invalid plugin settings JSON fails without writing" {
  mkdir -p "$PLUGIN/settings"
  printf '{"a": 1}\n' > "$TEST_DIR/base.json"
  printf '{not json\n' > "$PLUGIN/settings/vscode.json"
  install_plugin '  sudo: false' '  settings: {vscode: settings/vscode.json}'
  run ext plugin_settings_merge vscode "$TEST_DIR/base.json" "$TEST_DIR/out.json"
  [ "$status" -ne 0 ]
  [ ! -f "$TEST_DIR/out.json" ]
}

# Collects results the way bin/dotfiles-doctor's check() would.
doctor_run() {
  bash -c '
    for f in plugin plugin-capabilities plugin-extensions; do source "$1/lib/$f.sh"; done
    check() { printf "%s|%s|%s\n" "$1" "$3" "$2"; }
    while IFS=$'"'"'\t'"'"' read -r n r m; do plugin_doctor_run "$n" "$r" "$m" "$2"; done < <(plugin_doctor_modules all)
    echo "IN_PROCESS=${ACME_SET_ME:-unset}"
  ' _ "$REPO_ROOT" "$1"
}

@test "6e: plugin doctor modules run in a child with a cleaned env, ids namespaced" {
  mkdir -p "$PLUGIN/doctor/acme"
  cat > "$PLUGIN/doctor/acme/doctor.sh" <<'MOD'
ACME_SET_ME=leaked
check "acme.clean_env" "no inherited token" '[ -z "${SECRET_TOKEN:-}" ] && [ -z "${DOTFILES_DIR:-}" ]' ""
check "acme.cwd" "runs in plugin root" '[ -f dotfiles-plugin.yaml ]' ""
check "acme.bad" "a failing check" 'false' ""
echo "noise that is not a result"
MOD
  install_plugin '  sudo: false' '  doctor_modules: doctor'
  SECRET_TOKEN=s3cr3t DOTFILES_DIR=/x run doctor_run run
  echo "$output"
  [[ "$output" == *"acme/acme.clean_env|true|"* ]]
  [[ "$output" == *"acme/acme.cwd|true|"* ]]
  [[ "$output" == *"acme/acme.bad|false|a failing check"* ]]
  [[ "$output" == *"IN_PROCESS=unset"* ]]
  [[ "$output" != *"noise"* ]]
}

@test "6e: a module that hangs is stopped and reported" {
  mkdir -p "$PLUGIN/doctor/slow"
  printf 'sleep 30\n' > "$PLUGIN/doctor/slow/doctor.sh"
  install_plugin '  sudo: false' '  doctor_modules: doctor'
  DOTFILES_PLUGIN_TIMEOUT=1 run doctor_run run
  [[ "$output" == *"acme/slow.ran|false|"*"142 = timeout"* ]]
}

@test "6e: list mode names checks without running them" {
  mkdir -p "$PLUGIN/doctor/acme"
  printf 'check "acme.one" "one" "touch %s" ""\n' "$MARKER" > "$PLUGIN/doctor/acme/doctor.sh"
  install_plugin '  sudo: false' '  doctor_modules: doctor'
  run doctor_run list
  [[ "$output" == *"acme/acme.one|true|one"* ]]
  [ ! -f "$MARKER" ]
}

@test "6e: plugin validate scripts report through pass/fail/warn" {
  mkdir -p "$PLUGIN/validate"
  printf 'pass "ok one"\nfail "bad one"\naudit_warn "careful"\n' > "$PLUGIN/validate/a.sh"
  printf 'exit 4\n' > "$PLUGIN/validate/b.sh"
  install_plugin '  sudo: false' '  validate: validate'
  run bash -c '
    for f in plugin plugin-capabilities plugin-extensions; do source "$1/lib/$f.sh"; done
    pass() { echo "P:$*"; }; fail() { echo "F:$*"; }; audit_warn() { echo "W:$*"; }
    plugin_validate_run; echo "IDS:${failed_check_ids[*]}"' _ "$REPO_ROOT"
  [[ "$output" == *"P:acme: ok one"* ]]
  [[ "$output" == *"F:acme: bad one"* ]]
  [[ "$output" == *"W:acme: careful"* ]]
  [[ "$output" == *"F:plugin acme validate script b.sh failed (exit 4"* ]]
  [[ "$output" == *"IDS:plugin.acme.validate plugin.acme.validate"* ]]
}

# install_named <name> <options yaml>: a second dev plugin with options.
install_named() {
  local dir="$TEST_DIR/dotfiles-$1"
  mkdir -p "$dir"
  printf 'schema: 1\nname: %s\nversion: 1.0.0\ncontributes:\n  options:\n%s\n' "$1" "$2" > "$dir/dotfiles-plugin.yaml"
  bash "$CLI" add --dev "$dir" --yes
}

@test "7: an unknown or mistyped option is refused at add" {
  run install_named acme '    chrome.unknown_knob: true'
  [ "$status" -ne 0 ]
  [[ "$output" == *"option chrome.unknown_knob: unknown"* ]]
  run install_named acme '    mas.skip_ids: 123'
  [ "$status" -ne 0 ]
  [[ "$output" == *"option mas.skip_ids: must be a list"* ]]
}

@test "7: booleans use the last plugin in lock order, lists merge" {
  install_named aaa $'    chrome.restore_session: true\n    brew.skip: [foo]'
  install_named bbb $'    chrome.restore_session: false\n    brew.skip: [bar, foo]'
  run ext plugin_option chrome.restore_session
  [ "$output" = false ]
  run ext plugin_option brew.skip
  [ "$output" = $'foo\nbar' ]
  run ext plugin_option spotlight.exclude_worktrees
  [ "$output" = true ]
  run bash "$CLI" options
  [[ "$output" == *"chrome.restore_session = false  (set by: aaa bbb)  conflict"* ]]
  [[ "$output" == *"brew.skip = foo,bar  (set by: aaa bbb)"* ]]
}

@test "7: mas.skip_ids from a plugin keeps dotfiles-mas-upgrade away from that app" {
  install_named acme '    mas.skip_ids: ["123456789"]'
  cat > "$TEST_DIR/stub/mas" <<'STUB'
#!/bin/bash
case "$1" in
  outdated) echo "123456789 Managed (1.0 -> 1.1)" ;;
  upgrade) echo "upgrade $2" >> "$MARKER" ;;
esac
STUB
  chmod +x "$TEST_DIR/stub/mas"
  DOTFILES_MAS_SKIP_IDS="" MAS_BIN="$TEST_DIR/stub/mas" run bash "$REPO_ROOT/bin/dotfiles-mas-upgrade"
  [ "$status" -eq 0 ]
  [ ! -f "$MARKER" ]
}

@test "7: brew.skip from a plugin removes the entry from the core Brewfile" {
  install_named acme '    brew.skip: [blocked-cask]'
  printf 'brew "jq"\ncask "blocked-cask"\n' > "$TEST_DIR/Brewfile"
  awk '/^# Company plugins add names through the core option brew.skip/ { c = 1 } c { print } c && /^fi$/ { exit }' \
    "$REPO_ROOT/.chezmoiscripts/run_onchange_brew.sh.tmpl" |
    sed "s|{{ .chezmoi.sourceDir }}|$REPO_ROOT|g" > "$TEST_DIR/block.sh"
  RENDERED="$TEST_DIR/Brewfile" run bash -c 'RENDERED="$1"; source "$2"' _ "$TEST_DIR/Brewfile" "$TEST_DIR/block.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/Brewfile")" = 'brew "jq"' ]
}

render_chrome_plist() {
  sed "s|{{ .chezmoi.homeDir }}|$HOME|g" "$REPO_ROOT/launchagents/com.dotfiles.agent-browser-chrome.plist.tmpl" > "$1"
}

@test "7b: chrome options default leave the purpose Chrome headless" {
  render_chrome_plist "$TEST_DIR/c.plist"
  run bash -c 'source "$1/lib/chrome-purpose-options.sh"; chrome_purpose_apply_options "$2" false false' _ "$REPO_ROOT" "$TEST_DIR/c.plist"
  [ "$status" -eq 0 ]
  grep -q -- '--headless=new' "$TEST_DIR/c.plist"
  ! grep -q -- '--restore-last-session' "$TEST_DIR/c.plist"
}

@test "7b: chrome.purpose_headed and chrome.restore_session change the plist, idempotently" {
  render_chrome_plist "$TEST_DIR/c.plist"
  for _ in 1 2; do
    bash -c 'source "$1/lib/chrome-purpose-options.sh"; chrome_purpose_apply_options "$2" true true' _ "$REPO_ROOT" "$TEST_DIR/c.plist"
  done
  ! grep -q -- '--headless=new' "$TEST_DIR/c.plist" || false
  [ "$(grep -c -- '--restore-last-session' "$TEST_DIR/c.plist")" -eq 1 ]
  plutil -lint "$TEST_DIR/c.plist"
  # 0-3: named launcher, /bin/bash, dotfiles-quit-relay, the Chrome binary.
  [ "$(plutil -extract ProgramArguments.4 raw -o - "$TEST_DIR/c.plist")" = --remote-debugging-port=9223 ]
}

@test "7b: the launchagents script applies the options to the purpose Chrome" {
  grep -q 'chrome_purpose_apply_options "\$dst.tmp" "\$(_core_option chrome.purpose_headed)"' \
    "$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  for opt in quiet_launch no_freeze restart_on_crash; do
    grep -q "\"\$(_core_option chrome.$opt)\"" "$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  done
}

# apply_chrome_options <quiet> <no_freeze> <restart>: renders the purpose
# Chrome plist into $TEST_DIR/c.plist and applies the #913 options.
apply_chrome_options() {
  bash -c 'source "$1/lib/chrome-purpose-options.sh"; chrome_purpose_apply_options "$2" false false "$3" "$4" "$5"' \
    _ "$REPO_ROOT" "$TEST_DIR/c.plist" "$@"
}

@test "7c: chrome.quiet_launch, no_freeze and restart_on_crash default to false" {
  for opt in quiet_launch no_freeze restart_on_crash; do
    run yq -r ".options[\"chrome.$opt\"] | .type + \" \" + (.default | tostring)" "$REPO_ROOT/config/plugin-options.yaml"
    [ "$output" = "boolean false" ]
  done
}

@test "7c: with the #913 options off the plist keeps the default launcher and KeepAlive false" {
  render_chrome_plist "$TEST_DIR/c.plist"
  cp "$TEST_DIR/c.plist" "$TEST_DIR/before.plist"
  run apply_chrome_options false false false
  [ "$status" -eq 0 ]
  cmp "$TEST_DIR/before.plist" "$TEST_DIR/c.plist"
  ! grep -q 'agent-browser-chrome-quiet' "$TEST_DIR/c.plist" || false
  ! grep -q -- '--disable-renderer-backgrounding' "$TEST_DIR/c.plist" || false
  [ "$(plutil -extract KeepAlive raw -o - "$TEST_DIR/c.plist")" = false ]
}

@test "7c: chrome.quiet_launch puts the launcher right before the Chrome binary, once" {
  render_chrome_plist "$TEST_DIR/c.plist"
  apply_chrome_options true false false
  apply_chrome_options true false false
  plutil -lint "$TEST_DIR/c.plist"
  [ "$(grep -c 'agent-browser-chrome-quiet' "$TEST_DIR/c.plist")" -eq 1 ]
  [[ "$(plutil -extract ProgramArguments.0 raw -o - "$TEST_DIR/c.plist")" == */launchagents/bin/dotfiles-agent-browser-chrome ]]
  [ "$(plutil -extract ProgramArguments.1 raw -o - "$TEST_DIR/c.plist")" = /bin/bash ]
  [[ "$(plutil -extract ProgramArguments.2 raw -o - "$TEST_DIR/c.plist")" == */bin/dotfiles-quit-relay ]]
  [ "$(plutil -extract ProgramArguments.3 raw -o - "$TEST_DIR/c.plist")" = /bin/bash ]
  [[ "$(plutil -extract ProgramArguments.4 raw -o - "$TEST_DIR/c.plist")" == */bin/agent-browser-chrome-quiet ]]
  [[ "$(plutil -extract ProgramArguments.5 raw -o - "$TEST_DIR/c.plist")" == */Contents/MacOS/Google\ Chrome ]]
  [ "$(plutil -extract ProgramArguments.6 raw -o - "$TEST_DIR/c.plist")" = --remote-debugging-port=9223 ]
  ! grep -q -- '--disable-renderer-backgrounding' "$TEST_DIR/c.plist" || false
  [ "$(plutil -extract KeepAlive raw -o - "$TEST_DIR/c.plist")" = false ]
}

@test "7c: chrome.no_freeze adds the three background flags, once each" {
  render_chrome_plist "$TEST_DIR/c.plist"
  apply_chrome_options false true false
  apply_chrome_options false true false
  plutil -lint "$TEST_DIR/c.plist"
  for flag in --disable-background-timer-throttling --disable-renderer-backgrounding \
    --disable-backgrounding-occluded-windows; do
    [ "$(grep -c -- "<string>$flag</string>" "$TEST_DIR/c.plist")" -eq 1 ]
  done
  ! grep -q 'agent-browser-chrome-quiet' "$TEST_DIR/c.plist" || false
  [ "$(plutil -extract KeepAlive raw -o - "$TEST_DIR/c.plist")" = false ]
}

@test "7c: chrome.restart_on_crash sets KeepAlive SuccessfulExit false" {
  render_chrome_plist "$TEST_DIR/c.plist"
  apply_chrome_options false false true
  apply_chrome_options false false true
  plutil -lint "$TEST_DIR/c.plist"
  [ "$(plutil -extract KeepAlive.SuccessfulExit raw -o - "$TEST_DIR/c.plist")" = false ]
  ! grep -q 'agent-browser-chrome-quiet' "$TEST_DIR/c.plist" || false
  ! grep -q -- '--disable-renderer-backgrounding' "$TEST_DIR/c.plist"
}

# Sources only modules/workflow/doctor.sh with stub check/skipped functions.
workflow_list() {
  mkdir -p "$HOME/apps/tooling"
  DOTFILES_REPOS_DIR="$HOME/apps" bash -c '
    for f in plugin plugin-capabilities plugin-extensions; do source "$1/lib/$f.sh"; done
    check() { echo "CHECK $1 ${5:-}"; }; check_advisory() { echo "CHECK $1"; }
    skipped() { echo "SKIP $*"; }; pass() { :; }; fail() { :; }; audit_warn() { :; }
    DOTFILES_DIR="$1"; DOTFILES_MODULE_DIR="$1"
    source "$1/modules/workflow/doctor.sh"' _ "$REPO_ROOT" < /dev/null 2>/dev/null
}

@test "7c: spotlight.exclude_worktrees defaults on and a plugin can turn it off" {
  run workflow_list
  [[ "$output" == *"CHECK spotlight.agent_worktrees "*"You:"*".noindex"*"dotfiles doctor"* ]]
  install_named acme '    spotlight.exclude_worktrees: false'
  run workflow_list
  [[ "$output" != *"CHECK spotlight.agent_worktrees"* ]]
  [[ "$output" == *"SKIP agent worktrees left in the Spotlight index"* ]]
}

@test "7d: blocked_software lists installed apps, casks and formulae" {
  mkdir -p "$TEST_DIR/Apps/Bad.app"
  printf 'apps: [Bad.app, Fine.app]\ncasks: [bad-cask, ok-cask]\nformulae: [bad-f]\n' > "$TEST_DIR/blocked.yaml"
  cat > "$TEST_DIR/stub/brew" <<'STUB'
#!/bin/sh
case "$*" in
  "list --cask -1") echo bad-cask ;;
  "list --formula -1") printf 'jq\nbad-f\n' ;;
esac
STUB
  chmod +x "$TEST_DIR/stub/brew"
  BLOCKED_SOFTWARE_APPS_DIR="$TEST_DIR/Apps" run bash -c 'source "$1/lib/blocked-software.sh"; blocked_software_found "$2"' \
    _ "$REPO_ROOT" "$TEST_DIR/blocked.yaml"
  [ "$status" -eq 0 ]
  [ "$output" = $'app Bad.app\ncask bad-cask\nformula bad-f' ]
}

@test "7d: the plugins doctor adds a blocked_software check for a verified plugin" {
  printf 'apps: [Nothing.app]\n' > "$PLUGIN/blocked.yaml"
  install_plugin '  sudo: false' '  blocked_software: blocked.yaml'
  run bash -c '
    check() { echo "CHECK $1"; eval "$3" && echo PASS || echo FAIL; }; audit_warn() { :; }
    DOTFILES_DIR="$1"; source "$1/modules/plugins/doctor.sh"' _ "$REPO_ROOT"
  [[ "$output" == *"CHECK plugins.acme.blocked_software"* ]]
  [[ "$output" == *"PASS"* ]]
}

@test "8: plugin_lint flags exported keychain tokens and unpinned packages" {
  mkdir -p "$PLUGIN/shell" "$PLUGIN/mcp"
  printf 'export ACME_TOKEN=$(security find-generic-password -s x -w)\nexport OK=1\n' > "$PLUGIN/shell/zshrc.zsh"
  printf 'npx -y acme-mcp\nnpx -y pinned-mcp@1.2.3\nuvx tool@latest\n' > "$PLUGIN/mcp/run.sh"
  install_plugin '  shell_fragment: true' '  shell: shell/zshrc.zsh'
  run ext plugin_lint "$(cd "$PLUGIN" && pwd -P)"
  [ "$status" -ne 0 ]
  [[ "$output" == *"shell/zshrc.zsh:1:"*"exported secret"* ]]
  [[ "$output" == *"mcp/run.sh:1:npx -y acme-mcp"* ]]
  [[ "$output" == *"mcp/run.sh:3:"* ]]
  [[ "$output" != *"pinned-mcp@1.2.3"* ]]
}

@test "8: a clean plugin passes plugin_lint" {
  install_plugin '  sudo: false' '  validate: validate'
  run ext plugin_lint "$PLUGIN"
  [ "$status" -eq 0 ]
}

# ── 6f. Org telemetry sink policy ──────────────────────────────────────

SINK_HEC='{"version":1,"kind":"splunk-hec","consent":"managed","url":"https://splunk.example.com:8088/services/collector/event","token":{"env":"ORG_TEST_TOKEN"},"index":"devtools"}'
SINK_FILE_KIND='{"version":1,"kind":"file","consent":"managed","path":"~/Library/Logs/org-telemetry/dotfiles.jsonl"}'

sink_target() { printf '%s' "$HOME/.config/dotfiles/telemetry-sink.json"; }

@test "6f: a declared file-kind sink policy is installed with mode 600 and recorded" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"installed the telemetry sink policy of plugin acme"* ]]
  cmp "$PLUGIN/sink.json" "$(sink_target)"
  mode="$(stat -f %Lp "$(sink_target)" 2>/dev/null || stat -c %a "$(sink_target)")"
  [ "$mode" = 600 ]
  grep -q "^acme	" "$HOME/.local/state/dotfiles/plugin-telemetry-sink"
  # A second pass with the same policy changes nothing and says nothing.
  run ext plugin_telemetry_sink_pass
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "6f: a splunk-hec host must be listed in network_hosts" {
  printf '%s\n' "$SINK_HEC" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true
  network_hosts: [other.example.com]' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"capability not declared: network_hosts splunk.example.com (plugin acme)"* ]]
  [ ! -e "$(sink_target)" ]
  bash "$CLI" remove acme --yes >/dev/null
  install_plugin '  telemetry_sink: true
  network_hosts: [splunk.example.com]' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  echo "$output"
  [ "$status" -eq 0 ]
  cmp "$PLUGIN/sink.json" "$(sink_target)"
}

@test "6f: a sink without capabilities.telemetry_sink is refused" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  sudo: false' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  [ "$status" -eq 3 ]
  [[ "$output" == *"capability not declared: telemetry_sink (plugin acme)"* ]]
  [ ! -e "$(sink_target)" ]
}

@test "6f: an invalid policy is refused and nothing is written" {
  printf '%s\n' '{"version":1,"kind":"file","path":"/etc/x.jsonl"}' > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"telemetry sink refused: the policy is invalid"* ]]
  [ ! -e "$(sink_target)" ]
  [ -z "$(find "$HOME/.config/dotfiles" -name 'telemetry-sink.json.*' 2>/dev/null)" ]
}

@test "6f: a policy the plugin did not write is never replaced" {
  mkdir -p "$HOME/.config/dotfiles"
  printf '%s\n' '{"version":1,"kind":"off"}' > "$(sink_target)"
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"was not written by a plugin"* ]]
  grep -q '"off"' "$(sink_target)"
}

@test "6f: removing the plugin removes its unchanged policy, keeps a changed one" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  ext plugin_telemetry_sink_pass
  bash "$CLI" remove acme --yes >/dev/null
  run ext plugin_telemetry_sink_pass
  [ "$status" -eq 0 ]
  [ ! -e "$(sink_target)" ]
  [ ! -e "$HOME/.local/state/dotfiles/plugin-telemetry-sink" ]
  # A changed file stays.
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  ext plugin_telemetry_sink_pass
  printf '%s\n' '{"version":1,"kind":"off"}' > "$(sink_target)"
  bash "$CLI" remove acme --yes >/dev/null
  run ext plugin_telemetry_sink_pass
  [ "$status" -eq 0 ]
  grep -q '"off"' "$(sink_target)"
}

@test "6f: an unreadable lock preserves the installed policy and receipt" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  ext plugin_telemetry_sink_pass
  local receipt="$XDG_STATE_HOME/dotfiles/plugin-telemetry-sink"
  cp "$receipt" "$TEST_DIR/receipt"
  printf 'plugins: [unclosed\n' > "$XDG_CONFIG_HOME/dotfiles/plugins.lock"
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"plugins.lock"* ]]
  cmp "$PLUGIN/sink.json" "$(sink_target)"
  cmp "$TEST_DIR/receipt" "$receipt"
  : > "$XDG_CONFIG_HOME/dotfiles/plugins.lock"
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"plugins.lock"* ]]
  cmp "$PLUGIN/sink.json" "$(sink_target)"
  cmp "$TEST_DIR/receipt" "$receipt"
  printf 'plugins:\n' > "$XDG_CONFIG_HOME/dotfiles/plugins.lock"
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  grep -Fq 'plugins.lock' <<< "$output"
  cmp "$PLUGIN/sink.json" "$(sink_target)"
  cmp "$TEST_DIR/receipt" "$receipt"
}

@test "6f: a locked plugin that fails verification keeps its policy" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  ext plugin_telemetry_sink_pass
  # Change the capabilities so plugin_verify fails, as after a partial update.
  sed -i.bak 's/^capabilities:$/capabilities:\
  sudo: true/' "$PLUGIN/dotfiles-plugin.yaml" && rm -f "$PLUGIN/dotfiles-plugin.yaml.bak"
  grep -q '^  sudo: true$' "$PLUGIN/dotfiles-plugin.yaml"
  run ext plugin_telemetry_sink_pass
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipped plugin acme"* ]]
  cmp "$PLUGIN/sink.json" "$(sink_target)"
  grep -q "^acme	" "$HOME/.local/state/dotfiles/plugin-telemetry-sink"
}

@test "6f: a policy with the plugin's exact bytes is adopted and recorded" {
  mkdir -p "$HOME/.config/dotfiles"
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  cp "$PLUGIN/sink.json" "$(sink_target)"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  run ext plugin_telemetry_sink_pass
  echo "$output"
  [ "$status" -eq 0 ]
  grep -q "^acme	" "$HOME/.local/state/dotfiles/plugin-telemetry-sink"
  # Adopted: removing the plugin now removes the unchanged file.
  bash "$CLI" remove acme --yes >/dev/null
  run ext plugin_telemetry_sink_pass
  [ "$status" -eq 0 ]
  [ ! -e "$(sink_target)" ]
}

@test "6f: the policy check never reads a token or the Keychain" {
  printf '%s\n' '{"version":1,"kind":"splunk-hec","consent":"managed","url":"https://splunk.example.com:8088/services/collector/event","token":{"keychain":{"service":"s","account":"a"}},"index":"devtools"}' > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true
  network_hosts: [splunk.example.com]' '  telemetry_sink: sink.json'
  printf '#!/bin/sh\necho called >> "%s/security-calls"\nexit 1\n' "$TEST_DIR" > "$TEST_DIR/fake-security"
  chmod +x "$TEST_DIR/fake-security"
  # Control: a plain status on this policy does read the Keychain (CI is
  # cleared, because CI=true alone already skips the token read).
  CI="" DO_NOT_TRACK="" DOTFILES_TELEMETRY_SECURITY="$TEST_DIR/fake-security" \
    DOTFILES_TELEMETRY_SINK_FILE="$PLUGIN/sink.json" bash "$REPO_ROOT/bin/dotfiles-telemetry" status >/dev/null 2>&1 || true
  [ -e "$TEST_DIR/security-calls" ]
  rm -f "$TEST_DIR/security-calls"
  CI="" DO_NOT_TRACK="" DOTFILES_TELEMETRY_SECURITY="$TEST_DIR/fake-security" run ext plugin_telemetry_sink_pass
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"installed the telemetry sink policy of plugin acme"* ]]
  [ ! -e "$TEST_DIR/security-calls" ]
}

@test "6f: a verified plugin that drops its sink loses the policy" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  ext plugin_telemetry_sink_pass
  [ -e "$(sink_target)" ]
  # Same capabilities (still locked and verified), no sink contribution.
  sed -i.bak 's/^  telemetry_sink: sink.json$/  shell: shell.zsh/' "$PLUGIN/dotfiles-plugin.yaml" && rm -f "$PLUGIN/dotfiles-plugin.yaml.bak"
  ! grep -q 'telemetry_sink: sink.json' "$PLUGIN/dotfiles-plugin.yaml" || false
  run ext plugin_telemetry_sink_pass
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$(sink_target)" ]
}

@test "6f: two plugins with a sink is a conflict and installs neither" {
  printf '%s\n' "$SINK_FILE_KIND" > "$PLUGIN/sink.json"
  install_plugin '  telemetry_sink: true' '  telemetry_sink: sink.json'
  OTHER="$TEST_DIR/dotfiles-beta"
  mkdir -p "$OTHER"
  cp "$PLUGIN/sink.json" "$OTHER/sink.json"
  printf 'schema: 1\nname: beta\nversion: 1.0.0\ncapabilities:\n  telemetry_sink: true\ncontributes:\n  telemetry_sink: sink.json\n' > "$OTHER/dotfiles-plugin.yaml"
  bash "$CLI" add --dev "$OTHER" --yes >/dev/null
  run ext plugin_telemetry_sink_pass
  [ "$status" -ne 0 ]
  [[ "$output" == *"more than one plugin ships a policy"* ]]
  [ ! -e "$(sink_target)" ]
}
