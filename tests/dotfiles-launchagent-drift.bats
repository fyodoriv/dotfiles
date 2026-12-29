#!/usr/bin/env bats
# bin/dotfiles-launchagent-drift (issue #297): after `dotfiles apply`, a plist
# on disk can be right while launchd still runs the old loaded copy, and a
# KeepAlive job bootstrapped from a non-GUI shell can stay not running. The
# script compares each loaded com.dotfiles.* job with its plist and, with
# --fix, reloads a drifted job and kickstarts a stopped one. A launchctl stub
# stands in for launchd; nothing real is loaded.

load test_helper

SCRIPT="$BATS_TEST_DIRNAME/../bin/dotfiles-launchagent-drift"

setup() {
  REAL_CHEZMOI="$(command -v chezmoi || true)"
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  AGENTS="$HOME/Library/LaunchAgents"
  mkdir -p "$AGENTS" "$TEST_DIR/bin" "$TEST_DIR/print"
  cat > "$TEST_DIR/bin/launchctl" <<EOF2
#!/bin/bash
echo "\$*" >> "$TEST_DIR/calls"
case "\$1" in
  print)
    f="$TEST_DIR/print/\${2##*/}"
    [ -f "\$f" ] || exit 113
    cat "\$f" ;;
  print-disabled) cat "$TEST_DIR/disabled" 2>/dev/null ;;
  list) cat "$TEST_DIR/list" 2>/dev/null ;;
  asuser)
    [ "\$3" = /bin/launchctl ] && [ "\$4" = getenv ] || exit 2
    [ ! -e "$TEST_DIR/domain-env-offline" ] || exit 2
    case "\$5" in
      TOOLING_ROOT|BASH_ENV) cat "$TEST_DIR/inherited-\$5" 2>/dev/null || true ;;
      *) exit 2 ;;
    esac ;;
  bootout)
    [ ! -e "$TEST_DIR/bootout-fails" ] || exit 5
    rm -f "$TEST_DIR/print/\${2##*/}" ;;
esac
exit 0
EOF2
  cat > "$TEST_DIR/bin/chezmoi" <<'STUB'
#!/bin/bash
[ "${FIXTURE_PREFS_UNREADABLE:-0}" = 1 ] && exit 1
printf '%s\n' "${FIXTURE_SCHEDULES:-true true true full true}"
STUB
  chmod +x "$TEST_DIR/bin/launchctl" "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH"
  export DOTFILES_LAUNCHCTL="$TEST_DIR/bin/launchctl"
}

teardown() { rm -rf "$TEST_DIR"; }

# plist <label> <keepalive true|false> <arg>...
plist() {
  local label="$1" keep="$2" a args=""
  shift 2
  for a in "$@"; do args="$args<string>$a</string>"; done
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Label</key><string>%s</string><key>ProgramArguments</key><array>%s</array><key>RunAtLoad</key><true/><key>KeepAlive</key><%s/></dict></plist>\n' \
    "$label" "$args" "$keep" > "$AGENTS/$label.plist"
}

# loaded <label> <state> <arg>...: what `launchctl print` shows.
loaded() {
  local label="$1" state="$2" a
  shift 2
  { printf 'gui/501/%s = {\n\tstate = %s\n\tprogram = %s\n\targuments = {\n' "$label" "$state" "$1"
    for a in "$@"; do printf '\t\t%s\n' "$a"; done
    printf '\t}\n\tjob state = exited\n}\n'
  } > "$TEST_DIR/print/$label"
}

tool_checkout() {
  TOOL_CHECKOUT="$TEST_DIR/checkout"
  mkdir -p "$TOOL_CHECKOUT/bin" "$TOOL_CHECKOUT/lib" "$TEST_DIR/job-bin"
  cp "$SCRIPT" "$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  cp "$BATS_TEST_DIRNAME/../lib/"{launchagent-args,launchagent-preferences,self-reload}.sh "$TOOL_CHECKOUT/lib/"
}

sync_fixture() {
  tool_checkout
  SYNC_PROBE="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  SYNC_SCRIPT="$TOOL_CHECKOUT/bin/dotfiles-sync"
  SYNC_LABEL=com.dotfiles.dotfiles-sync
  SYNC_PLIST="$AGENTS/$SYNC_LABEL.plist"
  printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/script-ran" > "$SYNC_SCRIPT"
  printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/tool-ran" > "$TEST_DIR/job-chezmoi"
  chmod +x "$TEST_DIR/job-chezmoi"
  chmod +x "$SYNC_SCRIPT" "$TEST_DIR/bin/chezmoi"
  plist "$SYNC_LABEL" true /bin/bash "$SYNC_SCRIPT"
}

sync_job_path() {
  /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$SYNC_PLIST"
  /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$1" "$SYNC_PLIST"
}

@test "doctor repairs a registered job through its named pass-through launcher" {
  sync_fixture
  local launcher="$TOOL_CHECKOUT/launchagents/bin/dotfiles-sync"
  mkdir -p "${launcher%/*}"
  cp "$BATS_TEST_DIRNAME/../launchagents/bin/dotfiles-sync" "$launcher"
  plist "$SYNC_LABEL" true "$launcher" /bin/bash "$SYNC_SCRIPT"
  /usr/bin/plutil -insert Program -string "$launcher" "$SYNC_PLIST"
  sync_job_path "$TEST_DIR/job-bin"

  run bash "$SYNC_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $SYNC_LABEL: chezmoi is missing"* ]]
  ! grep -q '^bootstrap ' "$TEST_DIR/calls" || false

  printf '#!/bin/sh\nexit 0\n' > "$launcher"
  run bash "$SYNC_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $SYNC_LABEL:"* ]]
  ! grep -q '^bootstrap ' "$TEST_DIR/calls" || false

  cp "$BATS_TEST_DIRNAME/../launchagents/bin/dotfiles-sync" "$launcher"
  cp "$TEST_DIR/job-chezmoi" "$TEST_DIR/job-bin/chezmoi"
  run bash "$SYNC_PROBE" --fix
  [ "$status" -eq 0 ]
  grep -q '^bootstrap ' "$TEST_DIR/calls"
  [ ! -e "$TEST_DIR/script-ran" ]
  [ ! -e "$TEST_DIR/tool-ran" ]
}

@test "the sync job reports a missing tool without using the caller PATH or repairing" {
  sync_fixture
  sync_job_path "$TEST_DIR/job-bin"
  loaded "$SYNC_LABEL" waiting /bin/bash "$SYNC_SCRIPT"
  run "$SYNC_PROBE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $SYNC_LABEL: chezmoi is missing"* ]]
  [[ "$output" != *"$TEST_DIR/job-bin"* ]]
  run "$SYNC_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $SYNC_LABEL:"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/script-ran" ] && [ ! -e "$TEST_DIR/tool-ran" ]
}

@test "the sync job uses the stripped default to stop an unsafe bootstrap" {
  sync_fixture
  run "$SYNC_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $SYNC_LABEL: chezmoi is missing"* ]]
  [ -z "$(grep '^bootstrap ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/script-ran" ] && [ ! -e "$TEST_DIR/tool-ran" ]
}

@test "the sync job can find an executable on the declared PATH without running it" {
  sync_fixture
  cp "$TEST_DIR/job-chezmoi" "$TEST_DIR/job-bin/chezmoi"
  sync_job_path "/usr/bin:$TEST_DIR/job-bin"
  loaded "$SYNC_LABEL" running /bin/bash "$SYNC_SCRIPT"
  run "$SYNC_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $SYNC_LABEL" ]
  [ ! -e "$TEST_DIR/script-ran" ] && [ ! -e "$TEST_DIR/tool-ran" ]
}

@test "the tool check never runs a startup file or an unregistered command form" {
  sync_fixture
  printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/startup-ran" > "$TEST_DIR/startup"
  sync_job_path "$TEST_DIR/job-bin"
  /usr/bin/plutil -insert EnvironmentVariables.BASH_ENV -string "$TEST_DIR/startup" "$SYNC_PLIST"
  loaded "$SYNC_LABEL" running /bin/bash "$SYNC_SCRIPT"
  run "$SYNC_PROBE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tool-path-unverified $SYNC_LABEL:"* ]]
  [[ "$output" != *"$TEST_DIR/startup"* ]]
  [ ! -e "$TEST_DIR/startup-ran" ]
  rm "$TEST_DIR/print/$SYNC_LABEL"
  run "$SYNC_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $SYNC_LABEL:"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/startup-ran" ]
  plist "$SYNC_LABEL" true /bin/bash -c "touch $TEST_DIR/inline-ran"
  loaded "$SYNC_LABEL" running /bin/bash -c "touch $TEST_DIR/inline-ran"
  run "$SYNC_PROBE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tool-path-unverified $SYNC_LABEL:"* ]]
  [ ! -e "$TEST_DIR/inline-ran" ]
  [ ! -e "$TEST_DIR/script-ran" ] && [ ! -e "$TEST_DIR/tool-ran" ]
}

@test "a disabled sync job stays out of the tool check and repair" {
  sync_fixture
  printf '    "%s" => disabled\n' "$SYNC_LABEL" > "$TEST_DIR/disabled"
  run "$SYNC_PROBE" --fix
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/script-ran" ] && [ ! -e "$TEST_DIR/tool-ran" ]
}

@test "the load sampler needs both declared tools before repair" {
  tool_checkout
  local label=com.dotfiles.load-sampler
  local sampler="$TOOL_CHECKOUT/bin/dotfiles-load-sampler"
  local probe="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  local file="$AGENTS/$label.plist" tool other
  for tool in "$sampler" "$TEST_DIR/bin/sysctl" "$TEST_DIR/bin/ps"; do
    printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/executed" > "$tool"
    chmod +x "$tool"
  done
  plist "$label" true /bin/bash "$sampler"
  /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$file"
  /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$file"
  loaded "$label" waiting /bin/bash "$sampler"

  for tool in sysctl ps; do
    other=ps
    [ "$tool" = ps ] && other=sysctl
    cp "$TEST_DIR/bin/$other" "$TEST_DIR/job-bin/$other"
    run "$probe"
    [ "$status" -eq 1 ]
    [[ "$output" == *"tool-path $label: $tool is missing"* ]]
    [[ "$output" != *"$TEST_DIR"* ]]
    run "$probe" --fix
    [ "$status" -eq 1 ]
    [[ "$output" == *"tool-path $label: $tool is missing"* ]]
    rm "$TEST_DIR/job-bin/$other"
  done

  cp "$TEST_DIR/bin/sysctl" "$TEST_DIR/bin/ps" "$TEST_DIR/job-bin/"
  loaded "$label" running /bin/bash "$sampler"
  run "$probe"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $label" ]

  plist "$label" true /bin/bash "$sampler" --report
  rm "$TEST_DIR/print/$label"
  run "$probe" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $label:"* ]]

  printf '    "%s" => disabled\n' "$label" > "$TEST_DIR/disabled"
  run "$probe" --fix
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

pmset_watch_fixture() {
  tool_checkout
  PMSET_LABEL=com.dotfiles.pmset-drift-watch
  PMSET_SCRIPT="$TOOL_CHECKOUT/bin/dotfiles-pmset-drift-watch"
  PMSET_PROBE="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  PMSET_TOOLS=(mkdir dirname cat date head diff ps awk cut pgrep)
  local executable file="$AGENTS/$PMSET_LABEL.plist" tool
  for tool in "${PMSET_TOOLS[@]}"; do
    executable="$TEST_DIR/job-bin/$tool"
    printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/pmset-watch-executed" > "$executable"
    chmod +x "$executable"
  done
  printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/pmset-watch-executed" > "$PMSET_SCRIPT"
  chmod +x "$PMSET_SCRIPT"
  plist "$PMSET_LABEL" false /bin/bash "$PMSET_SCRIPT"
  /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$file"
  /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$file"
}

@test "the power-settings watcher reports each missing job PATH utility" {
  pmset_watch_fixture
  loaded "$PMSET_LABEL" running /bin/bash "$PMSET_SCRIPT"
  local tool
  for tool in "${PMSET_TOOLS[@]}"; do
    mv "$TEST_DIR/job-bin/$tool" "$TEST_DIR/absent"
    run "$PMSET_PROBE"
    [ "$status" -eq 1 ]
    [[ "$output" == *"tool-path $PMSET_LABEL: $tool is missing"* ]]
    [[ "$output" != *"$TEST_DIR"* ]]
    mv "$TEST_DIR/absent" "$TEST_DIR/job-bin/$tool"
  done
  [ ! -e "$TEST_DIR/pmset-watch-executed" ]
}

@test "the power-settings watcher cannot bootstrap without its process tool" {
  pmset_watch_fixture
  rm "$TEST_DIR/job-bin/ps"
  run "$PMSET_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $PMSET_LABEL: ps is missing"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/pmset-watch-executed" ]
}

@test "the complete power-settings watcher PATH passes without executing files" {
  pmset_watch_fixture
  loaded "$PMSET_LABEL" running /bin/bash "$PMSET_SCRIPT"
  run "$PMSET_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $PMSET_LABEL" ]
  [ ! -e "$TEST_DIR/pmset-watch-executed" ]
}

morning_fixture() {
  tool_checkout
  MORNING_LABEL=com.dotfiles.morning
  MORNING_SCRIPT="$TOOL_CHECKOUT/bin/morning"
  MORNING_PROBE="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  MORNING_TOOLS=(dirname mktemp rm tail date df awk)
  local tool file="$AGENTS/$MORNING_LABEL.plist"
  for tool in "${MORNING_TOOLS[@]}"; do
    printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/morning-executed" > "$TEST_DIR/job-bin/$tool"
    chmod +x "$TEST_DIR/job-bin/$tool"
  done
  printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/morning-executed" > "$MORNING_SCRIPT"
  chmod +x "$MORNING_SCRIPT"
  plist "$MORNING_LABEL" false /bin/bash "$MORNING_SCRIPT"
  /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$file"
  /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$file"
}

@test "the morning job reports each missing required PATH utility" {
  morning_fixture
  loaded "$MORNING_LABEL" running /bin/bash "$MORNING_SCRIPT"
  local tool missed=0
  for tool in "${MORNING_TOOLS[@]}"; do
    mv "$TEST_DIR/job-bin/$tool" "$TEST_DIR/absent"
    run "$MORNING_PROBE"
    if [ "$status" -ne 1 ] || [[ "$output" != *"tool-path $MORNING_LABEL: $tool is missing"* ]]; then
      printf 'Expected missing %s with exit 1. Received exit %s.\n' "$tool" "$status" >&2
      missed=$((missed + 1))
    fi
    [[ "$output" != *"$TEST_DIR"* ]]
    mv "$TEST_DIR/absent" "$TEST_DIR/job-bin/$tool"
  done
  [ "$missed" -eq 0 ]
  [ ! -e "$TEST_DIR/morning-executed" ]
}

@test "the morning job cannot bootstrap without its temporary-file tool" {
  morning_fixture
  rm "$TEST_DIR/job-bin/mktemp"
  run "$MORNING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $MORNING_LABEL: mktemp is missing"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/morning-executed" ]
}

@test "the complete morning job PATH passes without executing files" {
  morning_fixture
  loaded "$MORNING_LABEL" running /bin/bash "$MORNING_SCRIPT"
  run "$MORNING_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $MORNING_LABEL" ]
  [ ! -e "$TEST_DIR/morning-executed" ]
}

scratch_prune_fixture() {
  tool_checkout
  PRUNE_LABEL=com.dotfiles.agent-scratch-prune
  PRUNE_SCRIPT="$TOOL_CHECKOUT/bin/agent-scratch-prune"
  PRUNE_PROBE="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  printf '#!/bin/bash\n: > "%s"\n' "$TEST_DIR/prune-executed" > "$PRUNE_SCRIPT"
  chmod +x "$PRUNE_SCRIPT"
  plist "$PRUNE_LABEL" false /bin/bash "$PRUNE_SCRIPT" --low-space
  local file="$AGENTS/$PRUNE_LABEL.plist"
  /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$file"
  /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$file"
}

@test "the scratch cleanup job reports its missing startup tool" {
  scratch_prune_fixture
  loaded "$PRUNE_LABEL" running /bin/bash "$PRUNE_SCRIPT" --low-space
  run "$PRUNE_PROBE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $PRUNE_LABEL: dirname is missing"* ]]
  [[ "$output" != *"$TEST_DIR"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/prune-executed" ]
}

@test "the scratch cleanup job cannot start without its startup tool" {
  scratch_prune_fixture
  run "$PRUNE_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $PRUNE_LABEL: dirname is missing"* ]]
  [[ "$output" != *"$TEST_DIR"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/prune-executed" ]
}

@test "the scratch cleanup job PATH passes without executing files" {
  scratch_prune_fixture
  printf '#!/bin/bash\n: > "%s"\n' "$TEST_DIR/tool-executed" > "$TEST_DIR/job-bin/dirname"
  chmod +x "$TEST_DIR/job-bin/dirname"
  loaded "$PRUNE_LABEL" running /bin/bash "$PRUNE_SCRIPT" --low-space
  run "$PRUNE_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $PRUNE_LABEL" ]
  [ ! -e "$TEST_DIR/prune-executed" ] && [ ! -e "$TEST_DIR/tool-executed" ]
}

@test "the scratch cleanup job with an unexpected argument is unverified and never repaired (#1393)" {
  scratch_prune_fixture
  local arg
  for arg in --weekly --dry-run ""; do
    if [ -n "$arg" ]; then
      plist "$PRUNE_LABEL" false /bin/bash "$PRUNE_SCRIPT" "$arg"
    else
      plist "$PRUNE_LABEL" false /bin/bash "$PRUNE_SCRIPT"
    fi
    /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$AGENTS/$PRUNE_LABEL.plist"
    /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$AGENTS/$PRUNE_LABEL.plist"
    run "$PRUNE_PROBE" --fix
    [ "$status" -eq 1 ]
    [[ "$output" == *"tool-path-unverified $PRUNE_LABEL:"* ]]
    [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
    [ ! -e "$TEST_DIR/prune-executed" ]
  done
}

tooling_sync_fixture() {
  tool_checkout
  TOOLING_PROBE="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  TOOLING_SCRIPT="$TOOL_CHECKOUT/bin/tooling-sync"
  TOOLING_LABEL=com.dotfiles.tooling-sync
  TOOLING_PLIST="$AGENTS/$TOOLING_LABEL.plist"
  TOOLING_REPO="$HOME/apps/tooling/agentbrew"
  local executable
  for executable in "$TOOLING_SCRIPT" "$TEST_DIR/bin/git"; do
    printf '#!/bin/bash\ntouch "%s"\n' "$TEST_DIR/executed" > "$executable"
    chmod +x "$executable"
  done
  plist "$TOOLING_LABEL" false /bin/bash "$TOOLING_SCRIPT"
  tooling_sync_env
}

tooling_sync_env() {
  /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$TOOLING_PLIST"
  /usr/bin/plutil -insert EnvironmentVariables.HOME -string "$HOME" "$TOOLING_PLIST"
  /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$TOOLING_PLIST"
}

@test "the hourly tooling sync reports missing Git for an eligible checkout" {
  tooling_sync_fixture
  mkdir -p "$TOOLING_REPO/.git"
  loaded "$TOOLING_LABEL" waiting /bin/bash "$TOOLING_SCRIPT"
  run "$TOOLING_PROBE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $TOOLING_LABEL: git is missing"* ]]
  [[ "$output" != *"$TEST_DIR"* ]]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "the hourly tooling sync with missing Git cannot be bootstrapped" {
  tooling_sync_fixture
  mkdir -p "$TOOLING_REPO/.git"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path $TOOLING_LABEL: git is missing"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "hourly tooling sync tool lookup matches the default checkout condition" {
  tooling_sync_fixture
  loaded "$TOOLING_LABEL" waiting /bin/bash "$TOOLING_SCRIPT"
  run "$TOOLING_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $TOOLING_LABEL" ]

  mkdir -p "$TOOLING_REPO"
  printf '%s\n' 'gitdir: synthetic-worktree' > "$TOOLING_REPO/.git"
  run "$TOOLING_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $TOOLING_LABEL" ]

  rm "$TOOLING_REPO/.git"
  mkdir "$TOOLING_REPO/.git"
  cp "$TEST_DIR/bin/git" "$TEST_DIR/job-bin/git"
  run "$TOOLING_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $TOOLING_LABEL" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "hourly tooling sync keeps repair off with unsupported inputs" {
  tooling_sync_fixture
  /usr/bin/plutil -replace EnvironmentVariables.HOME -string "$TEST_DIR/other" "$TOOLING_PLIST"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]
  [[ "$output" != *"$TEST_DIR"* ]]

  /usr/bin/plutil -replace EnvironmentVariables.HOME -string "$HOME" "$TOOLING_PLIST"
  /usr/bin/plutil -insert EnvironmentVariables.TOOLING_ROOT -string "$TEST_DIR/other" "$TOOLING_PLIST"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]

  plist "$TOOLING_LABEL" false /bin/bash "$TOOLING_SCRIPT" --dry-run
  tooling_sync_env
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "hourly tooling sync leaves repair off with an inherited checkout override" {
  tooling_sync_fixture
  printf '%s\n' "$TEST_DIR/custom" > "$TEST_DIR/inherited-TOOLING_ROOT"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]
  [[ "$output" != *"$TEST_DIR"* ]]
  printf '\n' > "$TEST_DIR/inherited-TOOLING_ROOT"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "hourly tooling sync reports the plan but keeps repair off with inherited startup" {
  tooling_sync_fixture
  mkdir -p "$TOOLING_REPO/.git"
  cp "$TEST_DIR/bin/git" "$TEST_DIR/job-bin/git"
  printf '%s\n' "$TOOLING_SCRIPT" > "$TEST_DIR/inherited-BASH_ENV"
  loaded "$TOOLING_LABEL" waiting /bin/bash "$TOOLING_SCRIPT"
  run "$TOOLING_PROBE"
  [ "$status" -eq 0 ]
  [ "$output" = "ok $TOOLING_LABEL" ]
  rm "$TEST_DIR/print/$TOOLING_LABEL"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]
  [[ "$output" != *"$TEST_DIR"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "hourly tooling sync leaves repair off when the user-domain check fails" {
  tooling_sync_fixture
  touch "$TEST_DIR/domain-env-offline"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path-unverified $TOOLING_LABEL:"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "an intentionally disabled hourly tooling sync job remains off" {
  tooling_sync_fixture
  mkdir -p "$TOOLING_REPO/.git"
  printf '    "%s" => disabled\n' "$TOOLING_LABEL" > "$TEST_DIR/disabled"
  run "$TOOLING_PROBE" --fix
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ ! -e "$TEST_DIR/executed" ]
}

@test "a job whose loaded arguments match its plist and that runs is ok" {
  plist com.dotfiles.a true /bin/bash /x/a.sh
  loaded com.dotfiles.a running /bin/bash /x/a.sh
  run "$SCRIPT"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok com.dotfiles.a"* ]]
}

@test "a loaded executable that differs from Program is drift even when the arguments match" {
  local label=com.dotfiles.example launcher=/fixture/dotfiles-example
  plist "$label" false "$launcher" /usr/bin/true
  /usr/bin/plutil -insert Program -string "$launcher" "$AGENTS/$label.plist"
  loaded "$label" running "$launcher" /usr/bin/true
  sed -i.bak 's|program = /fixture/dotfiles-example|program = /fixture/other|' "$TEST_DIR/print/$label"
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"drift $label:"* ]]
}

@test "a missing named launcher is reported before repair attempts to load it" {
  local label=com.dotfiles.adhoc-sign-bottles
  local launcher="$TEST_DIR/launchagents/bin/dotfiles-adhoc-sign-bottles"
  plist "$label" false "$launcher" /usr/bin/true
  /usr/bin/plutil -insert Program -string "$launcher" "$AGENTS/$label.plist"
  run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"launcher missing $label: restore dotfiles-adhoc-sign-bottles"* ]]
  ! grep -Eq '^(bootstrap|kickstart|bootout) ' "$TEST_DIR/calls"
}

@test "a named launcher whose argument zero differs from Program cannot be repaired" {
  local label=com.dotfiles.adhoc-sign-bottles
  local launcher="$TEST_DIR/launchagents/bin/dotfiles-adhoc-sign-bottles"
  mkdir -p "${launcher%/*}"
  cp "$BATS_TEST_DIRNAME/../launchagents/bin/dotfiles-adhoc-sign-bottles" "$launcher"
  plist "$label" false /bin/sh /usr/bin/true
  /usr/bin/plutil -insert Program -string "$launcher" "$AGENTS/$label.plist"
  run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"launcher invalid $label:"* ]]
  ! grep -Eq '^(bootstrap|kickstart|bootout) ' "$TEST_DIR/calls"
}

@test "a plist with unexpanded log paths is reported without restarting it" {
  local label=com.dotfiles.bad-logs
  plist "$label" true /bin/bash /x/a.sh
  loaded "$label" running /bin/bash /x/old.sh
  /usr/bin/plutil -insert StandardOutPath -string '${HOME}/logs/out' "$AGENTS/$label.plist"
  /usr/bin/plutil -insert StandardErrorPath -string '${HOME}/logs/err' "$AGENTS/$label.plist"
  local before
  before="$(shasum "$AGENTS/$label.plist")"

  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"log-path $label: unexpanded HOME in StandardOutPath, StandardErrorPath."* ]]
  [[ "$output" != *"/logs/"* ]]
  run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"log-path $label:"* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
  [ "$(shasum "$AGENTS/$label.plist")" = "$before" ]
}

@test "a bad log path prevents bootstrap and a rendered log path can bootstrap" {
  local label=com.dotfiles.new
  plist "$label" true /bin/bash /x/c.sh
  /usr/bin/plutil -insert StandardErrorPath -string '${HOME}/logs/err' "$AGENTS/$label.plist"
  run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"log-path $label: unexpanded HOME in StandardErrorPath."* ]]
  [ -z "$(grep '^bootstrap ' "$TEST_DIR/calls")" ]

  /usr/bin/plutil -replace StandardErrorPath -string "$HOME/logs/err" "$AGENTS/$label.plist"
  run "$SCRIPT" --fix
  [ "$status" -eq 0 ]
  [[ "$output" == *"bootstrapped $label"* ]]
  grep -q '^bootstrap ' "$TEST_DIR/calls"
}

@test "a stopped job with a stale loaded log path does not kickstart" {
  local label=com.dotfiles.stale-log
  plist "$label" true /bin/bash /x/a.sh
  /usr/bin/plutil -insert StandardOutPath -string "$HOME/logs/out" "$AGENTS/$label.plist"
  printf 'gui/501/%s = {\n\tstate = not running\n\targuments = {\n\t\t/bin/bash\n\t\t/x/a.sh\n\t}\n\tstdout path = %s\n}\n' \
    "$label" '${HOME}/logs/old' > "$TEST_DIR/print/$label"

  run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"log-path $label: unexpanded HOME in loaded StandardOutPath."* ]]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
}

@test "a job whose loaded arguments differ from its plist is drift, and --fix reloads it" {
  plist com.dotfiles.chrome false /bin/bash /x/relay "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --remote-debugging-port=9223
  loaded com.dotfiles.chrome running "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --remote-debugging-port=9223
  run "$SCRIPT"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"drift com.dotfiles.chrome: the loaded job runs a different command than its plist"* ]]
  run "$SCRIPT" --fix
  echo "$output"
  [ "$status" -eq 0 ]
  grep -q "^bootout gui/$(id -u)/com.dotfiles.chrome" "$TEST_DIR/calls"
  grep -q "^bootstrap gui/$(id -u) $AGENTS/com.dotfiles.chrome.plist" "$TEST_DIR/calls"
  [[ "$output" == *"reloaded com.dotfiles.chrome"* ]]
}

@test "a KeepAlive job that is not running is stopped, and --fix kickstarts it" {
  plist com.dotfiles.b true /bin/bash /x/b.sh
  loaded com.dotfiles.b "not running" /bin/bash /x/b.sh
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"stopped com.dotfiles.b: KeepAlive job is not running"* ]]
  run "$SCRIPT" --fix
  grep -q "^kickstart gui/$(id -u)/com.dotfiles.b" "$TEST_DIR/calls"
  [[ "$output" == *"kickstarted com.dotfiles.b"* ]]
}

@test "a job without KeepAlive may be not running (it ran and exited)" {
  plist com.dotfiles.c false /bin/bash /x/c.sh
  loaded com.dotfiles.c "not running" /bin/bash /x/c.sh
  run "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "a plist that is not loaded is reported, and --fix bootstraps it" {
  plist com.dotfiles.d true /bin/bash /x/d.sh
  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unloaded com.dotfiles.d"* ]]
  run "$SCRIPT" --fix
  grep -q "^bootstrap gui/$(id -u) $AGENTS/com.dotfiles.d.plist" "$TEST_DIR/calls"
}

@test "only com.dotfiles jobs are checked" {
  plist com.other.e true /bin/bash /x/e.sh
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"com.other.e"* ]]
}

@test "a disabled job that is not loaded is off on purpose: no line, and --fix leaves it" {
  plist com.dotfiles.dotfiles-upgrade true /bin/bash /x/u.sh
  printf 'disabled services = {\n\t"com.dotfiles.dotfiles-upgrade" => disabled\n}\n' > "$TEST_DIR/disabled"
  run env PATH="/usr/bin:/bin:$TEST_DIR/bin" bash "$SCRIPT" --fix
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" != *dotfiles-upgrade* ]]
  ! grep -q '^bootstrap' "$TEST_DIR/calls"
}

@test "in endpoint safe mode --fix only reports" {
  plist com.dotfiles.d true /bin/bash /x/d.sh
  mkdir -p "$HOME/.local/state/dotfiles" && touch "$HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"
  run "$SCRIPT" --fix
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"endpoint safe mode: --fix only reports"* ]]
  [[ "$output" == *"unloaded com.dotfiles.d"* ]]
  ! grep -q '^bootstrap' "$TEST_DIR/calls"
}

@test "a job with only Program is compared by its program line" {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Label</key><string>com.dotfiles.p</string><key>Program</key><string>/x/p</string></dict></plist>\n' > "$AGENTS/com.dotfiles.p.plist"
  printf 'gui/501/com.dotfiles.p = {\n\tstate = running\n\tprogram = /x/p\n}\n' > "$TEST_DIR/print/com.dotfiles.p"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok com.dotfiles.p"* ]]
}

@test "managed Bash startup commands require dirname before report or repair" {
  tool_checkout
  local probe="$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  local label name arg script file mode
  while read -r label name arg; do
    label="com.dotfiles.$label"
    file="$AGENTS/$label.plist"
    script="$TOOL_CHECKOUT/bin/$name"
    printf '#!/bin/bash\n: > "%s"\n' "$TEST_DIR/executed" > "$script"
    chmod +x "$script"
    plist "$label" true /bin/bash "$script" ${arg:+"$arg"}
    /usr/bin/plutil -insert EnvironmentVariables -xml '<dict/>' "$file"
    /usr/bin/plutil -insert EnvironmentVariables.PATH -string "$TEST_DIR/job-bin" "$file"
    loaded "$label" running /bin/bash "$script" ${arg:+"$arg"}
  done <<'JOBS'
chrome-dock-guard dotfiles-chrome-dock-guard
chrome-profile chrome-heal
dotfiles-upgrade dotfiles-upgrade --yes
JOBS

  for mode in '' --fix; do
    if [ -n "$mode" ]; then mv "$TEST_DIR/print" "$TEST_DIR/saved"; fi
    run "$probe" ${mode:+"$mode"}
    [ "$status" -eq 1 ]
    [ "${#lines[@]}" -eq 3 ]
    for file in "$AGENTS"/*.plist; do
      label="${file##*/}"
      [[ "$output" == *"tool-path ${label%.plist}: dirname is missing"* ]]
    done
    [[ "$output" != *"$TEST_DIR"* ]]
  done
  mv "$TEST_DIR/saved" "$TEST_DIR/print"
  cp "$script" "$TEST_DIR/job-bin/dirname"
  run "$probe"
  [ "$status" -eq 1 ]
  [[ "$output" == *"tool-path com.dotfiles.chrome-profile: date is missing"* ]]
  cp "$script" "$TEST_DIR/job-bin/date"
  cp "$script" "$TEST_DIR/job-bin/chezmoi"
  run "$probe"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [[ "$output" != *"tool-path"* ]]
  [ ! -e "$TEST_DIR/executed" ]
  [ -z "$(grep -E '^(bootout|bootstrap|kickstart) ' "$TEST_DIR/calls")" ]
}

@test "repair backs up retired network jobs and leaves assertion cleanup to keep-awake retirement (#1389)" {
  tool_checkout
  local label
  local dedicated=(com.dotfiles.agent-keepawake com.dotfiles.cascade-caffeinate)
  local generic=(com.dotfiles.network-resilience dev.mise.agent-keepawake dev.mise.network-resilience)
  for label in "${dedicated[@]}" "${generic[@]}"; do
    plist "$label" false /bin/bash "$TOOL_CHECKOUT/bin/unused"
    loaded "$label" exited /bin/bash "$TOOL_CHECKOUT/bin/unused"
  done

  run "$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift"
  [ "$status" -eq 1 ]
  for label in "${dedicated[@]}" "${generic[@]}"; do
    [[ "$output" == *"retired $label:"* ]]
  done

  run "$TOOL_CHECKOUT/bin/dotfiles-launchagent-drift" --fix
  [ "$status" -eq 1 ]
  for label in "${dedicated[@]}"; do
    [[ "$output" == *"Run dotfiles-retire-keepawake to reconcile and remove $label."* ]]
    [ -f "$AGENTS/$label.plist" ]
    ! grep -Eq "^(bootstrap|kickstart|bootout) .*$label" "$TEST_DIR/calls" || false
  done
  for label in "${generic[@]}"; do
    [[ "$output" == *"removed retired $label"* ]]
    [ ! -e "$AGENTS/$label.plist" ]
    [ -f "$HOME"/.local/share/dotfiles/retired-launchagents/"$label".*/"$label".plist ]
    [ "$(grep -Fxc "bootout gui/$(id -u)/$label" "$TEST_DIR/calls")" -eq 1 ]
  done
}

@test "all shipped LaunchAgents pass a read-only scan with their rendered PATH" {
  [ -n "$REAL_CHEZMOI" ] || skip "chezmoi not installed"
  local root src label file expected="" arg
  local -a args
  root="$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)"
  source "$root/lib/launchagent-args.sh"
  ln -s "$root" "$HOME/checkout"
  mkdir -p "$HOME/.local/bin" "$HOME/apps/tooling/agentbrew/.git"
  printf '#!/bin/bash\n: > "%s"\n' "$TEST_DIR/executed" > "$HOME/.local/bin/chezmoi"
  chmod +x "$HOME/.local/bin/chezmoi"
  for src in "$root"/launchagents/com.dotfiles.*.plist*; do
    label="${src##*/}"
    label="${label%.tmpl}"
    file="$AGENTS/$label"
    label="${label%.plist}"
    if [[ "$src" == *.tmpl ]]; then
      "$REAL_CHEZMOI" execute-template --source "$root" --override-data '{"dotfiles_dir":"checkout"}' < "$src" > "$file"
    else
      cp "$src" "$file"
    fi
    args=()
    while IFS= read -r arg; do args+=("$arg"); done < <(launchagent_plist_args "$file")
    [ "${#args[@]}" -gt 0 ]
    loaded "$label" running "${args[@]}"
    expected="${expected:+$expected$'\n'}ok $label"
  done
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$expected" ] || { diff -u <(printf '%s\n' "$expected") <(printf '%s\n' "$output"); return 1; }
  [ ! -e "$TEST_DIR/executed" ]
}

@test "repair removes retired schedules and leaves opted-out and disabled jobs off" {
  local label
  for label in app-priority cursor-priority claude-remote-control dotfiles-doctor \
    dotfiles-sync tooling-sync dotfiles-upgrade memory-sync-projects morning chrome-dock-guard; do
    plist "com.dotfiles.$label" true /bin/bash /fixture/job
  done
  printf '  "com.dotfiles.chrome-dock-guard" => disabled\n' > "$TEST_DIR/disabled"
  FIXTURE_SCHEDULES="false false false full false" run "$SCRIPT" --fix
  [ "$status" -eq 0 ]
  for label in app-priority cursor-priority claude-remote-control dotfiles-doctor memory-sync-projects; do
    [[ "$output" == *"removed retired com.dotfiles.$label"* ]]
    [ ! -e "$AGENTS/com.dotfiles.$label.plist" ]
  done
  for label in dotfiles-sync tooling-sync dotfiles-upgrade morning chrome-dock-guard; do
    [ -e "$AGENTS/com.dotfiles.$label.plist" ]
    [[ "$output" != *"$label"* ]]
  done
  ! grep -Eq '^(bootstrap|kickstart) ' "$TEST_DIR/calls" || false
  ! grep -q '^bootout ' "$TEST_DIR/calls"
}

@test "a planted retired plist fails with a next step and --fix removes it" {
  plist com.dotfiles.app-priority true /bin/bash /fixture/job
  plist dev.mise.memory-sync-projects true /bin/bash /fixture/job
  plist com.dotfiles.telemetry false /bin/bash /fixture/telemetry
  loaded com.dotfiles.telemetry running /bin/bash /fixture/telemetry
  cp "$AGENTS/com.dotfiles.telemetry.plist" "$TEST_DIR/telemetry-before"
  cp "$AGENTS/com.dotfiles.app-priority.plist" "$TEST_DIR/retired-before"

  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"retired com.dotfiles.app-priority: retired LaunchAgent is installed or loaded. Next: dotfiles-launchagent-drift --fix"* ]]
  [[ "$output" == *"retired dev.mise.memory-sync-projects:"* ]]
  [ -e "$AGENTS/com.dotfiles.app-priority.plist" ]

  run "$SCRIPT" --fix
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed retired com.dotfiles.app-priority"* ]]
  [[ "$output" == *"removed retired dev.mise.memory-sync-projects"* ]]
  [ ! -e "$AGENTS/com.dotfiles.app-priority.plist" ]
  [ ! -e "$AGENTS/dev.mise.memory-sync-projects.plist" ]
  local backups=("$HOME"/.local/share/dotfiles/retired-launchagents/com.dotfiles.app-priority.*/com.dotfiles.app-priority.plist)
  [ "${#backups[@]}" -eq 1 ]
  cmp "$TEST_DIR/retired-before" "${backups[0]}"
  cmp "$TEST_DIR/telemetry-before" "$AGENTS/com.dotfiles.telemetry.plist"
  ! grep -Eq '^(bootout|bootstrap|kickstart).*com.dotfiles.telemetry' "$TEST_DIR/calls"
}

@test "a loaded retired job without a plist fails and --fix boots it out" {
  printf 'PID\tStatus\tLabel\n-\t0\tcom.dotfiles.dotfiles-doctor\n' > "$TEST_DIR/list"

  run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"retired com.dotfiles.dotfiles-doctor:"* ]]

  run "$SCRIPT" --fix
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed retired com.dotfiles.dotfiles-doctor"* ]]
  grep -q '^bootout gui/[0-9]*/com.dotfiles.dotfiles-doctor$' "$TEST_DIR/calls"
}

@test "unreadable chezmoi settings stop gated repairs and leave ordinary checks active" {
  plist com.dotfiles.morning false /bin/bash /fixture/job
  plist com.dotfiles.gui-path false /bin/bash /fixture/job
  loaded com.dotfiles.gui-path running /bin/bash /fixture/job

  FIXTURE_PREFS_UNREADABLE=1 run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"preferences-unreadable chezmoi: cannot read schedule settings"* ]]
  [[ "$output" == *"ok com.dotfiles.gui-path"* ]]
  [ -f "$AGENTS/com.dotfiles.morning.plist" ]
  ! grep -q 'com.dotfiles.morning' "$TEST_DIR/calls"
}

@test "a failed retired bootout keeps the installed plist" {
  local label=com.dotfiles.app-priority
  plist "$label" false /bin/bash /fixture/job
  loaded "$label" running /bin/bash /fixture/job
  touch "$TEST_DIR/bootout-fails"
  run "$SCRIPT" --fix
  [ "$status" -eq 1 ]
  [[ "$output" == *"Cannot unload $label. Preserving its plist."* ]]
  [ -f "$AGENTS/$label.plist" ]
}
