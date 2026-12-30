#!/usr/bin/env bats

load test_helper

REPO="$BATS_TEST_DIRNAME/.."
SCRIPT="$REPO/bin/dotfiles-podman-idle-stop"

setup() {
  export PODMAN_FIXTURE="$(mktemp -d)"
  export XDG_STATE_HOME="$PODMAN_FIXTURE/state"
  export PODMAN_SCENARIO=idle
  mkdir -p "$PODMAN_FIXTURE/bin"
  cat > "$PODMAN_FIXTURE/bin/podman" <<'STUB'
#!/bin/bash
set -eu
calls="$PODMAN_FIXTURE/calls"
if [[ "${PODMAN_GUEST:-0}" == 1 ]]; then
  [[ "$1" == --remote=false ]] || exit 2
  shift
  store="${PODMAN_STORE:-managed}"
  printf '%s %s\n' "$store" "$1" >> "$calls"
  case "$1" in
    info)
      if [[ "$PODMAN_SCENARIO" == logger-off && "$store" == root ]]; then echo none; else echo journald; fi ;;
    ps)
      case "$PODMAN_SCENARIO:$store" in
        build-managed:managed|build-root:root)
          if [[ " $* " == *" --external "* ]]; then echo storage; fi ;;
        running:root) echo running ;;
        paused:managed) echo paused ;;
        rootful-with-rootless-work:managed) echo running ;;
      esac ;;
    events)
      case "$PODMAN_SCENARIO:$store" in
        recent-event:managed) echo start ;;
        event-read-error:managed) echo 'Failed to read event' >&2 ;;
      esac ;;
    *) exit 2 ;;
  esac
  exit 0
fi

case "$1:$2" in
  machine:inspect)
    [[ "$3" == local-fixture ]] || exit 2
    printf 'inspect %s\n' "$3" >> "$calls"
    [[ "$PODMAN_SCENARIO" != down ]] || exit 1
    boot=2026-01-01T00:00:00Z
    if [[ "$PODMAN_SCENARIO" == reboot && "$(grep -c '^inspect ' "$calls")" -gt 1 ]]; then
      boot=2026-01-01T01:00:00Z
    fi
    printf 'local-fixture|running|2025-12-01T00:00:00Z|%s|core\n' "$boot"
    ;;
  machine:ssh)
    shift 2
    store=managed
    if [[ "${1:-}" == --username=core ]]; then
      shift
    elif [[ "$PODMAN_SCENARIO" == rootful-with-rootless-work ]]; then
      store=root
    fi
    [[ "$*" == "local-fixture sh -s -- 30" ]] || exit 2
    printf 'ssh %s\n' "$1" >> "$calls"
    shift
    PODMAN_GUEST=1 PODMAN_STORE="$store" "$@"
    ;;
  machine:stop)
    [[ "$3" == local-fixture ]] || exit 2
    printf 'stop %s\n' "$3" >> "$calls"
    [[ "$PODMAN_SCENARIO" != stop-fails ]]
    ;;
  *) exit 2 ;;
esac
STUB
  cat > "$PODMAN_FIXTURE/bin/sudo" <<'STUB'
#!/bin/bash
[[ "$1" == -n ]] || exit 2
shift
PODMAN_STORE=root exec "$@"
STUB
  cat > "$PODMAN_FIXTURE/bin/journalctl" <<'STUB'
#!/bin/bash
store="${PODMAN_STORE:-managed}"
case "$store:$1" in
  managed:--user|root:--system) ;;
  *) exit 2 ;;
esac
case "$PODMAN_SCENARIO:$store" in
  short-history:root|short-user-history:managed) ;;
  *) echo '1767225600.000000 guest journal entry' ;;
esac
STUB
  chmod +x "$PODMAN_FIXTURE/bin/"*
  export PATH="$PODMAN_FIXTURE/bin:$PATH"
}

teardown() {
  rm -rf "$PODMAN_FIXTURE"
}

@test "Podman idle stop makes no calls without an opted-in machine" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$PODMAN_FIXTURE/calls" ]
}

@test "Podman idle stop finds the official installer outside the LaunchAgent PATH" {
  local prefix="$PODMAN_FIXTURE/opt/podman" agent_bin="$PODMAN_FIXTURE/agent-bin" tool
  mkdir -p "$prefix/bin" "$agent_bin"
  mv "$PODMAN_FIXTURE/bin/podman" "$prefix/bin/"
  # Isolate the job from any Podman installed on the test host.
  for tool in dirname mkdir ln rm sh grep date sudo journalctl; do
    ln -s "$(command -v "$tool")" "$agent_bin/$tool"
  done
  ln -s "$(command -v gtimeout || command -v timeout)" "$agent_bin/gtimeout"

  run env PATH="$agent_bin" DOTFILES_PODMAN_PREFIX="$prefix" /bin/bash "$SCRIPT" local-fixture 30
  [ "$status" -eq 0 ]
  grep -Fxq 'stop local-fixture' "$PODMAN_FIXTURE/calls"
}

@test "Podman idle stop selects the same named VM and logs one successful stop" {
  export DOTFILES_PODMAN_PREFIX="$PODMAN_FIXTURE/opt/podman"
  mkdir -p "$DOTFILES_PODMAN_PREFIX/bin"
  ln -s /usr/bin/false "$DOTFILES_PODMAN_PREFIX/bin/podman"
  run bash "$SCRIPT" local-fixture 30
  [ "$status" -eq 0 ]
  [ "$(grep -c '^stop ' "$PODMAN_FIXTURE/calls")" -eq 1 ]
  grep -Fxq 'stop local-fixture' "$PODMAN_FIXTURE/calls"
  grep -Fxq 'managed events' "$PODMAN_FIXTURE/calls"
  grep -Fxq 'root events' "$PODMAN_FIXTURE/calls"
  [[ "$output" == *"stopped local-fixture after 30 idle minutes"* ]]
}

@test "Podman idle stop leaves busy or unverified machines running" {
  for scenario in running paused recent-event event-read-error down logger-off short-history short-user-history reboot; do
    : > "$PODMAN_FIXTURE/calls"
    run env PODMAN_SCENARIO="$scenario" bash "$SCRIPT" local-fixture 30
    [ "$status" -eq 0 ]
    if grep -q '^stop ' "$PODMAN_FIXTURE/calls"; then
      echo "stopped in $scenario"
      return 1
    fi
  done
}

@test "Podman idle stop keeps the VM up during a Buildah step in either store" {
  for store in managed root; do
    : > "$PODMAN_FIXTURE/calls"
    run env PODMAN_SCENARIO="build-$store" bash "$SCRIPT" local-fixture 30
    [ "$status" -eq 0 ]
    grep -Fxq "$store ps" "$PODMAN_FIXTURE/calls"
    [ "$(grep -c '^stop ' "$PODMAN_FIXTURE/calls")" -eq 0 ]
  done
}

@test "Podman idle stop reports a failed stop without logging success" {
  run env PODMAN_SCENARIO=stop-fails bash "$SCRIPT" local-fixture 30
  [ "$status" -ne 0 ]
  grep -Fxq 'stop local-fixture' "$PODMAN_FIXTURE/calls"
  [[ "$output" != *"stopped local-fixture"* ]]
}

@test "Podman idle stop reads the rootless store even when SSH defaults to root" {
  run env PODMAN_SCENARIO=rootful-with-rootless-work bash "$SCRIPT" local-fixture 30
  [ "$status" -eq 0 ]
  grep -Fxq 'managed ps' "$PODMAN_FIXTURE/calls"
  ! grep -q '^stop ' "$PODMAN_FIXTURE/calls"
}

@test "Podman LaunchAgent uses the selected machine and polls every ten minutes" {
  local plist="$PODMAN_FIXTURE/job.plist"
  chezmoi execute-template --source "$REPO" \
    --override-data '{"dotfiles_dir":"apps/dotfiles","podman_idle_machine":"local-fixture","podman_idle_minutes":45}' \
    < "$REPO/launchagents/com.dotfiles.podman-idle-stop.plist.tmpl" > "$plist"
  plutil -lint "$plist"
  [ "$(plutil -extract ProgramArguments.3 raw -o - "$plist")" = local-fixture ]
  [ "$(plutil -extract ProgramArguments.4 raw -o - "$plist")" = 45 ]
  [ "$(plutil -extract StartInterval raw -o - "$plist")" = 600 ]
}

@test "Podman LaunchAgent is skipped until enabled" {
  local installer="$REPO/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  eval "$(sed -n '/^should_skip_agent/,/^}/p' "$installer")"
  PODMAN_IDLE_ENABLED=false
  should_skip_agent podman-idle-stop
  PODMAN_IDLE_ENABLED=true
  ! should_skip_agent podman-idle-stop
}

@test "Podman LaunchAgent stays for the official installer outside the installer PATH (#1777)" {
  local installer="$REPO/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  local prefix="$PODMAN_FIXTURE/opt/podman" empty="$PODMAN_FIXTURE/empty"
  eval "$(sed -n '/^should_skip_agent/,/^}/p' "$installer")"
  launchagent_preference_off() { return 1; }
  mkdir -p "$prefix/bin" "$empty"
  PODMAN_IDLE_ENABLED=true
  export DOTFILES_PODMAN_PREFIX="$prefix"

  # No program anywhere: no job.
  run eval 'PATH="$empty"; should_skip_agent podman-idle-stop'
  [ "$status" -eq 0 ]

  mv "$PODMAN_FIXTURE/bin/podman" "$prefix/bin/"
  run eval 'PATH="$empty"; should_skip_agent podman-idle-stop'
  [ "$status" -eq 1 ]
}
