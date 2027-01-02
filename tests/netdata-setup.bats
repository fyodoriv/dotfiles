#!/usr/bin/env bats
# Tests for the local-only Netdata monitor setup and validation (#1389).

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
SETUP="$REPO_ROOT/bin/dotfiles-netdata-setup"

setup() {
  TEST_DIR="$(mktemp -d)"
  ORIG_HOME="$HOME"
  ORIG_PATH="$PATH"
  export HOME="$TEST_DIR/home"
  export USER="$(id -un)"
  mkdir -p "$HOME/.config/netdata" "$HOME/Library/LaunchAgents" "$TEST_DIR/bin" "$TEST_DIR/brew/etc/netdata" "$TEST_DIR/brew/sbin"
  printf '#!/bin/sh\nexit 0\n' > "$TEST_DIR/brew/sbin/netdata"
  chmod 755 "$TEST_DIR/brew/sbin/netdata"

  export DOTFILES_NETDATA_BIN="$TEST_DIR/brew/sbin/netdata"
  export DOTFILES_NETDATA_BREW_ETC="$TEST_DIR/brew/etc/netdata"
  export DOTFILES_NETDATA_PLIST_DEST="$TEST_DIR/LaunchDaemons/com.dotfiles.netdata.plist"
  export DOTFILES_NETDATA_RENDERED_PLIST="$TEST_DIR/rendered/com.dotfiles.netdata.plist"
  export DOTFILES_NETDATA_LSOF="$TEST_DIR/bin/lsof"
  export DOTFILES_CURL_BIN="$TEST_DIR/bin/curl"
  export PATH="$TEST_DIR/bin:$ORIG_PATH"
  render_config
}

teardown() {
  export HOME="$ORIG_HOME"
  rm -rf "$TEST_DIR"
}

render_config() {
  sed -e "s|{{ .chezmoi.username }}|$(id -un)|g" \
    -e "s|{{ .chezmoi.homeDir }}|$HOME|g" \
    "$REPO_ROOT/dot_config/netdata/netdata.conf.tmpl" > "$HOME/.config/netdata/netdata.conf"
}

write_charts() {
  local first="${1:-}" last="${2:-}" swap_chart="${3:-system.swap}"
  local now
  now="$(date +%s)"
  first="${first:-$now}"
  last="${last:-$now}"
  cat > "$TEST_DIR/charts.json" <<EOF
{"hostname": "test", "charts_count": 5, "charts": {
  "system.cpu": {"first_entry": $first, "last_entry": $last},
  "system.load": {"first_entry": $first, "last_entry": $last},
  "system.ram": {"first_entry": $first, "last_entry": $last},
  "$swap_chart": {"first_entry": $first, "last_entry": $last},
  "disk.disk0": {"first_entry": $first, "last_entry": $last}
}}
EOF
}

stub_live_stack() {
  local listener="${1:-127.0.0.1:19999}" user="${2:-$(id -un)}"
  local now
  now="$(date +%s)"
  export BOOT_EPOCH="${3:-$((now - 3600))}"
  export DOTFILES_NETDATA_BOOT_EPOCH="$BOOT_EPOCH"
  cat > "$TEST_DIR/bin/ps" <<EOF
#!/bin/bash
case "\$*" in
  "-A -o pid=,user=,comm=")
    printf '  400 %s /opt/homebrew/sbin/netdata\n  401 %s /opt/homebrew/libexec/netdata/plugins.d/apps.plugin\n' "$user" "$user" ;;
  "-A -o pid=,ppid=")
    # The last process is unrelated, as on a real Mac.
    printf '  400 1\n  401 400\n  402 1\n' ;;
  "-A -o pid=,ppid=,%cpu=,rss=")
    printf '  400 1 1.5 102400\n  401 400 0.5 51200\n' ;;
  *) printf '' ;;
esac
EOF
  cat > "$TEST_DIR/bin/lsof" <<EOF
#!/bin/bash
printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n'
printf 'netdata 400 %s 10u IPv4 0x0 0t0 TCP %s (LISTEN)\n' "$user" "$listener"
EOF
  cat > "$TEST_DIR/bin/curl" <<EOF
#!/bin/bash
while [ \$# -gt 0 ]; do
  if [ "\$1" = -o ]; then cp "$TEST_DIR/charts.json" "\$2"; exit 0; fi
  shift
done
exit 0
EOF
  cat > "$TEST_DIR/bin/sysctl" <<EOF
#!/bin/bash
[ "\$*" = "-n kern.boottime" ] && { printf '{ sec = %s, usec = 0 } Wed Dec 20 00:00:00 2026\n' "$BOOT_EPOCH"; exit 0; }
exit 1
EOF
  chmod +x "$TEST_DIR/bin/ps" "$TEST_DIR/bin/lsof" "$TEST_DIR/bin/curl" "$TEST_DIR/bin/sysctl"
}

stub_macos_boottime() {
  stub_live_stack
  unset DOTFILES_NETDATA_BOOT_EPOCH
  cat > "$TEST_DIR/bin/uname" <<'EOF'
#!/bin/bash
[ "$*" = "-s" ] && printf 'Darwin\n'
EOF
  cat > "$TEST_DIR/bin/sysctl" <<'EOF'
#!/bin/bash
[ "$*" = "-n kern.boottime" ] && printf '%s\n' "$BOOTTIME_OUTPUT"
EOF
  chmod +x "$TEST_DIR/bin/uname" "$TEST_DIR/bin/sysctl"
}

stub_25h_macos_history() {
  write_charts 1700000000 1700090000
  stub_macos_boottime
  cat > "$TEST_DIR/bin/date" <<'EOF'
#!/bin/bash
[ "$*" = "+%s" ] && printf '1700090000\n'
EOF
  chmod +x "$TEST_DIR/bin/date"
}

@test "netdata is in both Brewfiles exactly once" {
  [ "$(grep -c '^brew "netdata"$' "$REPO_ROOT/Brewfile.core")" -eq 1 ]
  [ "$(grep -c '^brew "netdata"$' "$REPO_ROOT/Brewfile.full")" -eq 1 ]
}

@test "config template is loopback read-only, telemetry off, and keeps 2d of 1s history" {
  local tmpl="$REPO_ROOT/dot_config/netdata/netdata.conf.tmpl"
  grep -qx '    bind to = 127.0.0.1=dashboard' "$tmpl"
  # Netdata reports a 127.0.0.1 client as "localhost"; an IP here refuses everyone.
  grep -qx '    allow connections from = localhost' "$tmpl"
  grep -qx '    allow dashboard from = localhost' "$tmpl"
  grep -qx '    crash reports = off' "$tmpl"
  grep -qx '    dbengine tier 0 retention time = 2d' "$tmpl"
  grep -qx '    otel = no' "$tmpl"
  if grep -Eq '^[[:space:]]*bind to = .*\*' "$tmpl"; then
    echo "wildcard bind in $tmpl" >&2
    return 1
  fi
}

@test "boot daemon template runs as the primary user, never root, with telemetry disabled" {
  local tmpl="$REPO_ROOT/data/netdata/com.dotfiles.netdata.plist.tmpl"
  grep -A1 '<key>UserName</key>' "$tmpl" | grep -q '<string>{{ .chezmoi.username }}</string>'
  grep -q '<key>DISABLE_TELEMETRY</key>' "$tmpl"
  grep -q '<string>-c</string>' "$tmpl"
  run grep -q 'AbandonProcessGroup' "$tmpl"
  [ "$status" -eq 1 ]
}

@test "B1: opt-out marker lives in the active config dir and --check requires it" {
  bash "$SETUP" >/dev/null
  [ -f "$HOME/.config/netdata/.opt-out-from-anonymous-statistics" ]
  [ -f "$DOTFILES_NETDATA_BREW_ETC/.opt-out-from-anonymous-statistics" ]
  run bash "$SETUP" --check
  [ "$status" -eq 0 ]

  rm -f "$HOME/.config/netdata/.opt-out-from-anonymous-statistics"
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail managed config"* ]]
}

@test "SF9: standalone first run creates ~/.config/netdata and the opt-out marker" {
  rm -rf "$HOME/.config/netdata"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [ -f "$HOME/.config/netdata/netdata.conf" ]
  [ -f "$HOME/.config/netdata/.opt-out-from-anonymous-statistics" ]
}

@test "config disables the registry and checks toggles per section" {
  bash "$SETUP" >/dev/null
  local tmpl="$HOME/.config/netdata/netdata.conf"
  grep -A3 '^\[registry\]' "$tmpl" | grep -q '^    enabled = no$'
  grep -A3 '^\[registry\]' "$tmpl" | grep -q '^    registry to announce = *$'
  run bash "$SETUP" --check
  [ "$status" -eq 0 ]

  # Turn off only ML and StatsD; health stays on. The section-aware check must fail.
  python3 - "$tmpl" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
t = p.read_text()
for section in ("[ml]", "[statsd]"):
    head, rest = t.split(section, 1)
    body, tail = rest.split("\n[", 1)
    t = head + section + body.replace("enabled = no", "enabled = yes") + "\n[" + tail
p.write_text(t)
PY
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
}

@test "Netdata keeps macOS collectors enabled without starting the privileged powermetrics probe loop" {
  python3 - "$HOME/.config/netdata/netdata.conf" <<'PY'
from configparser import ConfigParser
import sys

config = ConfigParser(interpolation=None)
config.read(sys.argv[1])
assert config.getboolean("plugins", "macos")
assert not config.getboolean("plugin:macos", "powermetrics", fallback=True)
# Netdata 2.13 enables these independent macos.plugin collectors by default.
for collector in ("sensors", "gpu"):
    assert config.getboolean("plugin:macos", collector, fallback=True), collector
assert set(config["plugin:macos"]) == {"powermetrics"}
PY
}

@test "Netdata setup trims a large log while its writer keeps the same descriptor" {
  export DOTFILES_NETDATA_STATE_HOME="$TEST_DIR/state"
  python3 - "$SETUP" <<'PY'
import os
from pathlib import Path
import subprocess
import sys

log = Path(os.environ["DOTFILES_NETDATA_STATE_HOME"]) / "log/launchd.log"
log.parent.mkdir(parents=True)
with log.open("ab", buffering=0) as writer:
    writer.truncate(55_000_000)
    writer.write(b"recent line\n")
    subprocess.run(["bash", sys.argv[1]], check=True, stdout=subprocess.DEVNULL)
    assert os.path.samestat(log.stat(), os.fstat(writer.fileno()))
    writer.write(b"still running\n")
    assert log.stat().st_size <= 50_000_000, log.stat().st_size
    with log.open("rb") as reader:
        reader.seek(-len(b"recent line\nstill running\n"), 2)
        assert reader.read() == b"recent line\nstill running\n"
PY
}

@test "Netdata setup leaves a small launchd log untouched" {
  export DOTFILES_NETDATA_STATE_HOME="$TEST_DIR/state"
  local log="$DOTFILES_NETDATA_STATE_HOME/log/launchd.log"
  mkdir -p "$(dirname "$log")"
  seq 1 1000 > "$log"
  cp "$log" "$TEST_DIR/original"
  touch -t 202001010000 "$log"
  bash "$SETUP"
  cmp "$log" "$TEST_DIR/original"
  [ "$log" -ot "$TEST_DIR/original" ]
}

@test "--apply writes fallback loopback config before any start and prints numbered boot steps" {
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"sudo install -o root -g wheel -m 644"* ]]
  [[ "$output" == *"sudo launchctl bootstrap system"* ]]
  [[ "$output" == *"dotfiles-netdata-setup --verify"* ]]
  cmp "$HOME/.config/netdata/netdata.conf" "$DOTFILES_NETDATA_BREW_ETC/netdata.conf"
  [ -f "$DOTFILES_NETDATA_BREW_ETC/.opt-out-from-anonymous-statistics" ]
  [ ! -e "$DOTFILES_NETDATA_PLIST_DEST" ]
  python3 -c 'import plistlib,sys; d=plistlib.load(open(sys.argv[1],"rb")); assert d["UserName"] != "root"; assert d["ProgramArguments"][2:] == ["-c", sys.argv[2]]' \
    "$DOTFILES_NETDATA_RENDERED_PLIST" "$HOME/.config/netdata/netdata.conf"
  # No template text may survive, and PATH must hold the plain system folders.
  run grep -F '{{' "$DOTFILES_NETDATA_RENDERED_PLIST"
  [ "$status" -eq 1 ]
  python3 -c 'import plistlib,sys; p=plistlib.load(open(sys.argv[1],"rb"))["EnvironmentVariables"]["PATH"].split(":"); assert p[1:] == ["/usr/bin","/bin","/usr/sbin","/sbin"], p; assert p[0].endswith("/bin"), p' \
    "$DOTFILES_NETDATA_RENDERED_PLIST"
}

@test "--apply backs up and retires the user-level Netdata plist" {
  local brew_agent="$HOME/Library/LaunchAgents/homebrew.mxcl.netdata.plist"
  printf '<plist/>\n' > "$brew_agent"
  cat > "$TEST_DIR/bin/launchctl" <<'EOF'
#!/bin/bash
echo "$*" >> "$LAUNCHCTL_LOG"
[ "$1" != print ]
EOF
  chmod +x "$TEST_DIR/bin/launchctl"
  export LAUNCHCTL_LOG="$TEST_DIR/launchctl.log"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [ ! -e "$brew_agent" ]
  grep -q 'bootout gui/'"$UID"'/homebrew.mxcl.netdata' "$LAUNCHCTL_LOG"
  grep -qx '<plist/>' \
    "$HOME/.local/share/dotfiles/retired-launchagents"/homebrew.mxcl.netdata.*/homebrew.mxcl.netdata.plist
}

@test "--boot-steps prints a conditional update bootout before bootstrap" {
  run bash "$SETUP" --boot-steps
  [ "$status" -eq 0 ]
  local service='system/com.dotfiles.netdata' guard bootout bootstrap
  guard="if sudo launchctl print $service >/dev/null 2>&1; then"
  bootout="sudo launchctl bootout $service"
  bootstrap="sudo launchctl bootstrap system \"$DOTFILES_NETDATA_PLIST_DEST\""
  [[ "$output" == *"$guard"*"$bootout"*"$bootstrap"* ]]
}

@test "--apply preserves the old Homebrew config and avoids redundant backups" {
  printf '[global]\n    run as user = example\n' > "$TEST_DIR/original.conf"
  cp "$TEST_DIR/original.conf" "$DOTFILES_NETDATA_BREW_ETC/netdata.conf"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  local backups=("$DOTFILES_NETDATA_BREW_ETC"/netdata.conf.backup.*/netdata.conf)
  [ "${#backups[@]}" -eq 1 ]
  cmp "$TEST_DIR/original.conf" "${backups[0]}"
  cmp "$HOME/.config/netdata/netdata.conf" "$DOTFILES_NETDATA_BREW_ETC/netdata.conf"
}

@test "--check detects persisted claim state even with the legacy enabled key" {
  bash "$SETUP" >/dev/null
  local cloud="$HOME/.local/state/netdata/lib/cloud.d"
  mkdir -p "$cloud"
  printf '[global]\n    enabled = no\n    claimed_id = test-claim\n' > "$cloud/cloud.conf"
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
  run bash "$SETUP"
  [ "$status" -eq 1 ]
  grep -q 'claimed_id = test-claim' "$cloud/cloud.conf"
}

@test "--check reports an installed boot plist that differs from the rendered plist" {
  bash "$SETUP" >/dev/null
  mkdir -p "$(dirname "$DOTFILES_NETDATA_PLIST_DEST")"
  cp "$DOTFILES_NETDATA_RENDERED_PLIST" "$DOTFILES_NETDATA_PLIST_DEST"
  run bash "$SETUP" --check
  [ "$status" -eq 0 ]
  printf '\n' >> "$DOTFILES_NETDATA_PLIST_DEST"
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"differs from the rendered plist"* ]]
}

@test "--check rejects a wildcard bind, a cloud claim, or a root boot plist" {
  bash "$SETUP" >/dev/null
  run bash "$SETUP" --check
  [ "$status" -eq 0 ]

  sed -i.bak 's/127.0.0.1=dashboard/*/' "$HOME/.config/netdata/netdata.conf" && rm -f "$HOME/.config/netdata/netdata.conf.bak"
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail managed config"* ]]
  render_config

  touch "$HOME/.config/netdata/claim.conf"
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
  rm -f "$HOME/.config/netdata/claim.conf"

  bash "$SETUP" >/dev/null
  sed -i.bak 's|<string>{{ .chezmoi.username }}</string>|<string>root</string>|; s|'"$(id -un)"'|root|g' "$DOTFILES_NETDATA_RENDERED_PLIST" && rm -f "$DOTFILES_NETDATA_RENDERED_PLIST.bak"
  run bash "$SETUP" --check
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail rendered boot plist"* ]]
}

@test "--verify passes on loopback-only listeners, fresh charts, reboot-surviving history, and prints overhead" {
  local now
  now="$(date +%s)"
  write_charts "$((now - 90000))" "$now"
  stub_live_stack "127.0.0.1:19999"
  run bash "$SETUP" --verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok netdata running unprivileged"* ]]
  [[ "$output" == *"ok listeners loopback-only: 127.0.0.1:19999"* ]]
  [[ "$output" == *"ok charts API answers on 127.0.0.1:19999"* ]]
  [[ "$output" == *"ok history is fresh"* ]]
  [[ "$output" == *"ok history survived the last reboot"* ]]
  [[ "$output" == *"netdata overhead: cpu=2.0% rss=150 MB"* ]]
}

@test "--verify uses macOS boot seconds to recognize retained pre-reboot history" {
  write_charts 1700000000
  stub_macos_boottime
  export BOOTTIME_OUTPUT='{ sec = 1700000123, usec = 45678 } Tue Nov 14 22:15:23 2023'

  run bash "$SETUP" --verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok history survived the last reboot (first_entry=1700000000 < boot=1700000123,"* ]]
}

@test "--verify leaves reboot survival unconfirmed when macOS boot seconds are absent or malformed" {
  local seconds_field
  stub_25h_macos_history

  for seconds_field in '' 'sec = unknown, ' 'sec = 1700000123bad, ' 'sec = -1700000123, '; do
    export BOOTTIME_OUTPUT="{ ${seconds_field}usec = 45678 } Tue Nov 14 22:15:23 2023"
    run bash "$SETUP" --verify
    [ "$status" -eq 0 ]
    [[ "$output" != *"not yet rebooted"* ]] || { printf '%s\n' "$output"; return 1; }
    [[ "$output" != *"history survived the last reboot"* ]]
    [[ "$output" == *"ok 24h+ history retained (25h)"* ]]
    [[ "$output" == *"reboot survival unconfirmed"* ]]
  done
}

@test "--verify accepts macOS boot seconds at the current time but rejects future seconds as proof" {
  stub_25h_macos_history
  export BOOTTIME_OUTPUT='{ sec = 1700090000, usec = 0 } Wed Nov 15 23:13:20 2023'
  run bash "$SETUP" --verify
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok history survived the last reboot (first_entry=1700000000 < boot=1700090000,"* ]]

  export BOOTTIME_OUTPUT='{ sec = 1700090001, usec = 45678 } Wed Nov 15 23:13:21 2023'
  run bash "$SETUP" --verify
  [ "$status" -eq 0 ]
  [[ "$output" != *"history survived the last reboot"* ]] || { printf '%s\n' "$output"; return 1; }
  [[ "$output" == *"ok 24h+ history retained (25h)"* ]]
  [[ "$output" == *"reboot survival unconfirmed"* ]]
}

@test "--verify fails on a wildcard listener or a root process" {
  local now
  now="$(date +%s)"
  write_charts "$now" "$now"
  stub_live_stack "*:19999"
  run bash "$SETUP" --verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail non-loopback Netdata listener"* ]]

  stub_live_stack "127.0.0.1:19999" root
  run bash "$SETUP" --verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail netdata is running as root"* ]]
}

@test "--verify fails when swap chart is missing or samples are stale" {
  local now
  now="$(date +%s)"
  write_charts "$now" "$now" "other.chart"
  stub_live_stack
  run bash "$SETUP" --verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing expected charts: swap"* ]]

  write_charts "$((now - 90000))" "$((now - 60))"
  run bash "$SETUP" --verify
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail history is stale"* ]]
}

# A real process stands in for the daemon, so the script has something to stop.
stub_running_daemon() { # <etime>
  bash "$SETUP" >/dev/null
  mkdir -p "$(dirname "$DOTFILES_NETDATA_PLIST_DEST")"
  cp "$DOTFILES_NETDATA_RENDERED_PLIST" "$DOTFILES_NETDATA_PLIST_DEST"
  sleep 30 3>&- &
  DAEMON_PID=$!
  cat > "$TEST_DIR/bin/ps" <<EOF
#!/bin/bash
case "\$*" in
  # A hand-started Netdata comes first; only the pid of launchd may be stopped.
  "-A -o pid=,user=,comm=") printf '99999999 %s /opt/homebrew/sbin/netdata\\n' "$(id -un)" ;;
  "-o etime= -p $DAEMON_PID") printf '  %s\\n' "$1" ;;
esac
EOF
  printf '#!/bin/sh\nprintf "\\tstate = running\\n\\tpid = %s\\n"\n' "$DAEMON_PID" > "$TEST_DIR/bin/launchctl"
  chmod +x "$TEST_DIR/bin/ps" "$TEST_DIR/bin/launchctl"
}

@test "--apply restarts a netdata daemon that is older than its config (#1519)" {
  stub_running_daemon "2-00:00:00"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"restarted netdata (pid $DAEMON_PID)"* ]]
  local ended=0
  wait "$DAEMON_PID" || ended=$?
  [ "$ended" -eq 143 ]
}

@test "--apply reads an HH:MM:SS daemon age (#1519)" {
  stub_running_daemon "02:00:00"
  # One hour old: newer than a 2 h daemon, older than a misread 2 min one.
  python3 -c 'import os,sys,time; t=time.time()-3600; os.utime(sys.argv[1],(t,t))' "$HOME/.config/netdata/netdata.conf"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"restarted netdata (pid $DAEMON_PID)"* ]]
  local ended=0
  wait "$DAEMON_PID" || ended=$?
  [ "$ended" -eq 143 ]
}

@test "--apply stops nothing when the boot daemon is not loaded (#1519)" {
  stub_running_daemon "2-00:00:00"
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/bin/launchctl"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" != *"restarted netdata"* ]]
  kill -0 "$DAEMON_PID"
  kill "$DAEMON_PID"
}

@test "--apply keeps a netdata daemon that started after its config (#1519)" {
  stub_running_daemon "01:00"
  touch -t 202001010000 "$HOME/.config/netdata/netdata.conf"
  run bash "$SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" != *"restarted netdata"* ]]
  kill -0 "$DAEMON_PID"
  kill "$DAEMON_PID"
}

@test "lifecycle hook runs dotfiles-netdata-setup on macOS only" {
  local hook="$REPO_ROOT/.chezmoiscripts/run_after_netdata-setup.sh.tmpl"
  grep -q '{{ if eq .chezmoi.os "darwin" -}}' "$hook"
  grep -q 'bin/dotfiles-netdata-setup' "$hook"
}
