#!/usr/bin/env bats

load test_helper

setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_STATE_HOME="$HOME/state"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
  export GIT_AUTHOR_EMAIL=fixture@example.com GIT_COMMITTER_EMAIL=fixture@example.com
  export FIXTURE="$BATS_TEST_TMPDIR/dotfiles"
  export SHIMS="$BATS_TEST_TMPDIR/shims"
  export PATH="$SHIMS:$PATH"
  mkdir -p "$HOME" "$FIXTURE/bin" "$FIXTURE/lib" "$SHIMS"
  touch "$GIT_CONFIG_GLOBAL"
  touch "$FIXTURE/Brewfile.core"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles" "$FIXTURE/bin/"
  cp "$BATS_TEST_DIRNAME/../lib/"{colors.sh,work-session-maintenance.py} "$FIXTURE/lib/"
  CLI="$FIXTURE/bin/dotfiles"
  RECEIPT="$XDG_STATE_HOME/dotfiles/maintenance/receipt.json"
  REPORT="${RECEIPT%/*}/latest.html"
  cat > "$SHIMS/uname" <<'SH'
#!/bin/bash
if [ "$*" = "-s" ]; then echo "${KERNEL:-Darwin}"; else exec /usr/bin/uname "$@"; fi
SH
  cat > "$SHIMS/chezmoi" <<'SH'
#!/bin/bash
case "$1" in
  execute-template)
    [ "${PROFILE_UNREADABLE:-0}" = 0 ] || exit 1
    printf '[%s,%s,"%s",%s,[],14,30]\n' "${OWNER_MACHINE:-true}" "${ENTERPRISE:-false}" "${TIER:-core}" "${SIGNING:-true}" ;;
  source-path) printf '%s\n' "$FIXTURE" ;;
  *) exit 1 ;;
esac
SH
  cat > "$FIXTURE/bin/agent-scratch-prune" <<'SH'
#!/bin/bash
[ "$*" = "--weekly" ] || exit 2
printf '%s\n' ran >> "$HOME/passes"
sleep 0.3
if [ -f "$HOME/fail" ]; then
  echo private-fixture-output >&2
  exit 1
fi
echo "${AGENT_SCRATCH_TIMEOUT_SECONDS:-unset}" > "$HOME/scratch-limit"
echo 'removed unreserved model: fixture:7b (4.2 GB)'
echo 'local-models: time limit reached; 3 model(s) not looked at; the next run starts again from the full list'
echo 'agent-scratch-prune: freed 2.0 GiB in 1 item(s)'
SH
  cat > "$FIXTURE/bin/dotfiles-doctor" <<'SH'
#!/bin/bash
[ "$*" = "--json" ] || exit 2
echo '[]'
SH
  cat > "$SHIMS/agentbrew" <<'SH'
#!/bin/bash
[ "$*" = "memory status --json" ] || exit 2
echo '{"enabled":true,"dbExists":true,"projectMemorySync":{"stale":2}}'
SH
  cat > "$SHIMS/brew" <<'SH'
#!/bin/bash
[ "$*" = 'outdated --json=v2' ] || exit 2
echo '{"formulae":[],"casks":[]}'
SH
  chmod +x "$SHIMS/"* "$FIXTURE/bin/"*
  git init -q "$FIXTURE"
}

wait_for_receipt() {
  local expected="$1" i
  for ((i=0; i<100; i++)); do
    if [ -f "$RECEIPT" ] && jq -e --arg state "$expected" '.status == $state' "$RECEIPT" >/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

@test "concurrent work-session starts run one pass and a later start inside seven days does nothing" {
  "$CLI" maintenance work-session &
  local caller=$!
  "$CLI" maintenance work-session
  wait "$caller"
  wait_for_receipt succeeded
  "$CLI" maintenance work-session
  sleep 0.5
  [ "$(wc -l < "$HOME/passes")" -eq 1 ]
  jq -e '.next_eligible - .attempted == 604800 and .successful >= .attempted' "$RECEIPT"
  grep -F 'Git skipped: no registered repositories.' "$REPORT"
  grep -F 'removed unreserved model: fixture:7b (4.2 GB)' "$REPORT"
  grep -F '3 model(s) not looked at; the next run starts again' "$REPORT"
  # The cleanup stops itself before the weekly caller would kill it.
  [ "$(cat "$HOME/scratch-limit")" = 840 ]
  grep -F '2 project stores have unsynced changes' "$REPORT"
}

@test "the first work-session start after seven elapsed days is eligible" {
  mkdir -p -m 700 "$(dirname "$RECEIPT")"
  jq -n '{attempted:(now | floor | .-604800), successful:0, status:"failed"}' > "$RECEIPT"
  "$CLI" maintenance work-session
  wait_for_receipt succeeded
  [ "$(wc -l < "$HOME/passes")" -eq 1 ]
}

# Run the same worker synchronously. The launcher returns before profile().
run_profile_worker() {
  python3 -B - "$FIXTURE/lib/work-session-maintenance.py" <<'PY'
import os
import runpy
import sys

os.umask(0o077)
module = runpy.run_path(sys.argv[1])
try:
    sys.exit(module["worker"]("work-session"))
except module["StepError"] as error:
    sys.exit(str(error))
PY
}

@test "enterprise profile and implicit invocation never run the pass" {
  export ENTERPRISE=true
  run "$CLI" maintenance
  [ "$status" -eq 2 ]
  run_profile_worker
  [ ! -f "$HOME/passes" ]
  [ ! -f "$RECEIPT" ]
}

@test "unreadable, other-owner and non-Darwin profiles leave state untouched" {
  PROFILE_UNREADABLE=1 run run_profile_worker
  [ "$status" -eq 1 ]
  [[ "$output" == *"machine profile could not be read"* ]]
  OWNER_MACHINE=false run_profile_worker
  KERNEL=Linux run_profile_worker
  [ ! -f "$HOME/passes" ]
  [ ! -e "${RECEIPT%/*}" ]
}

@test "corrupt or future-dated receipts fail once and allow an explicit retry" {
  mkdir -p -m 700 "${RECEIPT%/*}"
  echo 'not JSON' > "$RECEIPT"
  "$CLI" maintenance work-session
  wait_for_receipt failed
  grep -F 'receipt could not be read' "${REPORT%/*}/last-failure.html"
  jq -n '{attempted:(now | floor | .+604800), successful:0, status:"running"}' > "$RECEIPT"
  "$CLI" maintenance work-session
  wait_for_receipt failed
  grep -F 'receipt has invalid timestamps' "${REPORT%/*}/last-failure.html"
  echo 'corrupt again' > "$RECEIPT"
  run "$CLI" maintenance retry
  [ "$status" -eq 0 ]
  wait_for_receipt succeeded
  [ "$(wc -l < "$HOME/passes")" -eq 1 ]
}

@test "unsafe state is left alone and the startup failure is written beside it" {
  mkdir -p -m 755 "${RECEIPT%/*}"
  "$CLI" maintenance work-session
  local report="$XDG_STATE_HOME/dotfiles/maintenance-startup-failure.html"
  for ((i=0; i<50; i++)); do
    [ ! -f "$report" ] || break
    sleep 0.1
  done
  grep -F 'maintenance state must be a private directory' "$report"
  [ ! -e "$RECEIPT" ]
  [ ! -e "$HOME/passes" ]
}

@test "an unexpected phase exception leaves a final failure receipt and a safe report" {
  run python3 -B - "$FIXTURE/lib/work-session-maintenance.py" <<'PY'
import os
import runpy
import sys

def broken(_):
    raise RuntimeError("private fixture detail")

worker = runpy.run_path(sys.argv[1])["worker"]
worker.__globals__["housekeep_git"] = broken
os.umask(0o077)
sys.exit(worker("work-session"))
PY
  [ "$status" -eq 1 ]
  wait_for_receipt failed
  grep -F 'Local Git failed: inspection failed' "$REPORT"
  ! grep -F 'private fixture detail' "$REPORT" || false
  [ -f "$HOME/passes" ]
}

@test "a failed pass leaves a safe report and waits for an explicit retry" {
  touch "$HOME/fail"
  "$CLI" maintenance work-session
  wait_for_receipt failed
  jq -e '.attempted > 0 and .successful == 0' "$RECEIPT"
  grep -F 'dotfiles maintenance retry' "$REPORT"
  ! grep -F 'private-fixture-output' "$REPORT" || false
  "$CLI" maintenance work-session
  sleep 0.5
  [ "$(wc -l < "$HOME/passes")" -eq 1 ]
  rm "$HOME/fail"
  run "$CLI" maintenance retry
  [ "$status" -eq 0 ]
  wait_for_receipt succeeded
  [ "$(wc -l < "$HOME/passes")" -eq 2 ]
  [ -f "${REPORT%/*}/last-failure.html" ]
}

@test "Homebrew upgrades an official installed formula and skips an installer cask" {
  export SIGNING=false TIER=full
  printf 'brew "bat"\ncask "example-cask"\n' > "$FIXTURE/Brewfile.full"
  cat > "$SHIMS/brew" <<'SH'
#!/bin/bash
[ "$HOMEBREW_NO_SUDO" = 1 ] && [ "$HOMEBREW_NO_AUTO_UPDATE" = 1 ] || exit 2
case "$*" in
  'outdated --json=v2')
    echo '{"formulae":[{"name":"bat","installed_versions":["1.0"]}],"casks":[{"name":"example-cask"}]}' ;;
  'info --formula --json=v2 homebrew/core/bat')
    echo '{"formulae":[{"tap":"homebrew/core","installed":[{"version":"1.0"}]}]}' ;;
  'upgrade --formula homebrew/core/bat') echo upgraded > "$HOME/brew-upgrades" ;;
  'list --formula --versions homebrew/core/bat') echo 'bat 1.1' ;;
  'info --cask --json=v2 homebrew/cask/example-cask')
    echo '{"casks":[{"tap":"homebrew/cask","installed":"1.0","sha256":"abc","artifacts":[{"pkg":["example.pkg"]}]}]}' ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$SHIMS/brew"
  "$CLI" maintenance work-session
  wait_for_receipt succeeded
  [ -f "$HOME/brew-upgrades" ]
  grep -F 'Homebrew upgraded bat. Installed: bat 1.1. Previous: 1.0.' "$REPORT"
  grep -F 'Homebrew skipped example-cask: cask needs manual review.' "$REPORT"
}

@test "Homebrew skips a running app and upgrades another cask with no old version field" {
  export TIER=full
  printf 'cask "running-app"\ncask "closed-app"\n' > "$FIXTURE/Brewfile.full"
  cat > "$SHIMS/ps" <<'SH'
#!/bin/bash
echo '/Applications/Running.app/Contents/MacOS/Running'
SH
  cat > "$SHIMS/brew" <<'SH'
#!/bin/bash
case "$*" in
  'outdated --json=v2') echo '{"formulae":[],"casks":["running-app",{"name":"closed-app"}]}' ;;
  'info --cask --json=v2 homebrew/cask/running-app')
    echo '{"casks":[{"tap":"homebrew/cask","installed":"1.0","sha256":"abc","artifacts":[{"app":["Running.app"]}]}]}' ;;
  'info --cask --json=v2 homebrew/cask/closed-app')
    echo '{"casks":[{"tap":"homebrew/cask","installed":"1.0","sha256":"def","artifacts":[{"app":["Closed.app"]}]}]}' ;;
  'upgrade --cask homebrew/cask/closed-app') echo upgraded > "$HOME/brew-upgrades" ;;
  'list --cask --versions homebrew/cask/closed-app') echo 'closed-app 1.1' ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$SHIMS/ps" "$SHIMS/brew"
  "$CLI" maintenance work-session
  wait_for_receipt succeeded
  [ -f "$HOME/brew-upgrades" ]
  grep -F 'Homebrew skipped running-app: app is running.' "$REPORT"
  grep -F 'Homebrew upgraded closed-app. Installed: closed-app 1.1. Previous: unknown.' "$REPORT"
}

register() {
  git config --global --add maintenance.repo "$1"
}

@test "Git only fast-forwards clean eligible checkouts and preserves hooks without push or prefetch" {
  local repo="$HOME/registered" base tip wt name
  git init -q -b main "$repo"
  echo initial > "$repo/file"
  git -C "$repo" add file
  git -C "$repo" commit -qm initial
  base="$(git -C "$repo" rev-parse HEAD)"
  echo remote-tip > "$repo/file"
  git -C "$repo" add file
  git -C "$repo" commit -qm remote-tip
  tip="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" reset --keep "$base"
  git -C "$repo" remote add origin "$HOME/remote-does-not-exist"
  git -C "$repo" update-ref refs/remotes/origin/main "$tip"
  git -C "$repo" branch --set-upstream-to=origin/main main
  for name in dirty divergent protected; do
    wt="$HOME/$name"
    git -C "$repo" worktree add -q -b "$name" "$wt" "$base"
    git -C "$repo" branch --set-upstream-to=origin/main "$name"
  done
  echo untracked > "$HOME/dirty/keep"
  echo divergent > "$HOME/divergent/file"
  git -C "$HOME/divergent" commit -qam divergent
  git -C "$repo" worktree lock "$HOME/protected"
  git -C "$repo" worktree add -q --detach "$HOME/detached" "$base"
  mkdir "$HOME/hooks"
  cat > "$HOME/hooks/post-merge" <<'SH'
#!/bin/bash
echo ran > "$HOME/hook-ran"
SH
  chmod +x "$HOME/hooks/post-merge"
  git -C "$repo" config core.hooksPath "$HOME/hooks"
  register "$repo"
  register "$HOME/dirty"
  register "$HOME/divergent"
  register "$HOME/protected"
  register "$HOME/detached"
  register "$HOME/missing"
  register "$FIXTURE"
  export GIT_TRACE2_EVENT="$HOME/git-trace"
  "$CLI" maintenance work-session
  wait_for_receipt succeeded
  [ "$(git -C "$repo" rev-parse HEAD)" = "$tip" ]
  [ -f "$HOME/hook-ran" ]
  [ "$(git -C "$repo" config core.hooksPath)" = "$HOME/hooks" ]
  grep -F 'skipped: dirty' "$REPORT"
  grep -F 'skipped: ahead or divergent' "$REPORT"
  grep -F 'skipped: locked' "$REPORT"
  grep -F 'skipped: detached' "$REPORT"
  grep -F 'skipped: checkout missing' "$REPORT"
  grep -F 'skipped: protected checkout' "$REPORT"
  grep -F 'local Git maintenance completed' "$REPORT"
  jq -s -e 'any(.[]; .argv? | arrays | index("maintenance"))' "$GIT_TRACE2_EVENT"
  jq -s -e 'all(.[]; ((.argv? // []) | any(. == "fetch" or . == "push" or . == "--task=prefetch")) | not)' "$GIT_TRACE2_EVENT"
}
