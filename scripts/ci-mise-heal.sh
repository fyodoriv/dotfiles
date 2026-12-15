#!/bin/bash
# Only a disposable login can isolate launchd and cfprefsd. A temp HOME cannot.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted && ${RUNNER_OS:-} == macOS ]] || {
  echo "Requires a GitHub-hosted macOS runner" >&2
  exit 1
}
launchctl print "gui/$UID" >/dev/null
cd "$(mktemp -d "$RUNNER_TEMP/mise-heal.XXXXXX")"
version=v2026.12.2
archive=mise-$version-macos-arm64.tar.gz
curl -fsSL --retry 3 -o "$archive" "https://github.com/jdx/mise/releases/download/$version/$archive"
echo "b24d58ea19dceb85c19847c6ea9fc8977e215f7f33b05036881703fb509370f9  $archive" | shasum -a 256 -c -
tar xzf "$archive"
mise=$PWD/mise/bin/mise
"$mise" --version

domain=com.example.miseheal
label=dev.mise.dotfiles-heal
target=gui/$UID/$label
plist=$HOME/Library/LaunchAgents/$label.plist
if [[ -e $plist ]] || launchctl print "$target" >/dev/null 2>&1 || defaults read "$domain" >/dev/null 2>&1; then
  echo "Refusing to overwrite existing fixture state" >&2
  exit 1
fi

cleanup() {
  if [[ -f agent.log ]]; then cat agent.log; fi
  launchctl bootout "$target" 2>/dev/null || true
  rm -f "$plist"
  defaults delete "$domain" probe 2>/dev/null || true
}
trap cleanup EXIT
cat > mise.toml <<TOML
[bootstrap.settings.macos.defaults]
"$domain" = { probe = true }

[bootstrap.macos.launchd.agents.dotfiles-heal]
program = "$mise"
args = ["bootstrap", "--only", "macos-defaults", "--yes"]
working_directory = "$PWD"
start_interval = 20
run_at_load = false
stdout_path = "$PWD/agent.log"
stderr_path = "$PWD/agent.log"
TOML

check_status() {
  local rc=0
  "$mise" bootstrap status --missing || rc=$?
  echo "bootstrap status --missing: $rc (expected $1)"
  [[ $rc == "$1" ]]
}

"$mise" trust
"$mise" bootstrap --only macos-defaults,macos-launchd-agents --yes
launchctl print "$target" >/dev/null
echo "$label loaded in GUI session"
check_status 0
[[ $(defaults read "$domain" probe) == 1 ]]

defaults write "$domain" probe -bool false
start=$SECONDS
[[ $(defaults read "$domain" probe) == 0 ]]
check_status 1
# Only observe until the scheduled run completes.
until [[ $(defaults read "$domain" probe) == 1 ]] && launchctl print "$target" | grep 'last exit code = 0$'; do
  if ((SECONDS - start >= 30)); then
    echo "No successful repair within 30 seconds" >&2
    exit 1
  fi
  sleep 1
done
elapsed=$((SECONDS - start))
echo "probe restored by launchd in $elapsed seconds"
((elapsed <= 30))
check_status 0

# Stop the timer before replacing the executable.
launchctl bootout "$target"
"$mise" bootstrap --self-update --yes --only macos-defaults
"$mise" --version
