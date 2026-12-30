#!/usr/bin/env bats
# Functional tests for modules/sync/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  mkdir -p "$TEST_HOME"
  mkdir -p "$TEST_DOTFILES"

  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"

  OVERRIDES_FILE="$TEST_DOTFILES/.overrides"
  touch "$OVERRIDES_FILE"
  FIX_MODE=false
  LIST_MODE=false
  pass_count=0
  fail_count=0
  fix_count=0
  skip_count=0

  pass()    { pass_count=$((pass_count + 1)); }
  fail()    { fail_count=$((fail_count + 1)); }
  fixed()   { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  check_not_checked() { skipped "$2"; printf 'skip:%s %s\n' "$1" "$2"; }
  # A warning counts as neither pass nor fail.
  check_advisory() { :; }

  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }

  check() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="$4"
    if $LIST_MODE; then return; fi
    if is_overridden "$id"; then skipped "$desc"; return; fi
    if eval "$test_cmd" >/dev/null 2>&1; then
      pass "$desc"
    elif $FIX_MODE && [ -n "$fix_cmd" ]; then
      if eval "$fix_cmd" >/dev/null 2>&1; then fixed "$desc"; else fail "$desc"; fi
    else
      fail "$desc"
    fi
  }

  # Exercise checks for a machine that opted into scheduled sync.
  chezmoi() {
    case "$*" in
      *launchagents_off*) printf '%s\n' "${FIXTURE_LAUNCHAGENTS_OFF:-}" ;;
      *auto_sync*) printf '%s\n' 'true false false full true' ;;
    esac
  }

  # Mock launchctl
  launchctl() { return 1; }

  # Init a git repo in dotfiles dir for the clean check
  git -C "$TEST_DOTFILES" init -q
  export GIT_CONFIG_GLOBAL="$TEST_DIR/gitconfig"
  touch "$GIT_CONFIG_GLOBAL"
  git config --global user.name "Test"
  git config --global user.email "test@test.com"
  echo "# init" > "$TEST_DOTFILES/README.md"
  git -C "$TEST_DOTFILES" add . && git -C "$TEST_DOTFILES" commit -q -m "init" --no-gpg-sign

  # Stats file for sync.recent
  export DOTFILES_STATS_FILE="$TEST_DIR/stats.jsonl"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "sync: clean check passes when no uncommitted changes" {
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  # sync.clean should pass (repo is clean)
  [ "$pass_count" -ge 1 ]
}

@test "sync: clean check fails with uncommitted changes" {
  echo "dirty" > "$TEST_DOTFILES/newfile.txt"
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  # sync.clean should fail
  [ "$fail_count" -ge 1 ]
}

@test "sync: clean check uses the applied checkout when development differs" {
  local applied="$TEST_DIR/applied"
  mkdir -p "$applied"
  git -C "$applied" init -q
  echo "# applied" > "$applied/README.md"
  git -C "$applied" add README.md
  git -C "$applied" commit -q -m "init applied" --no-gpg-sign
  echo "dirty development checkout" > "$TEST_DOTFILES/newfile.txt"
  local now_ts
  now_ts=$(date -u "+%Y-%m-%dT%H:%M:%SZ")
  echo "{\"task\":\"sync\",\"timestamp\":\"$now_ts\"}" > "$DOTFILES_STATS_FILE"
  launchctl() { printf 'Label\n'; }
  DOTFILES_LINK_DIR="$applied"
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$fail_count" -eq 0 ]
}

@test "sync: recent check passes with fresh sync timestamp" {
  local now_ts
  now_ts=$(date -u "+%Y-%m-%dT%H:%M:%SZ")
  echo "{\"task\":\"sync\",\"timestamp\":\"$now_ts\"}" > "$DOTFILES_STATS_FILE"
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  # sync.recent should pass
  [ "$pass_count" -ge 1 ]
}

@test "sync: recent check rejects a failed latest sync until the next success" {
  date() { echo 10000; }
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  local record='{"task":"sync","timestamp":"2026-01-01T00:00:00Z"'
  echo "$record,\"ok\":true}" > "$DOTFILES_STATS_FILE"
  echo "$record,\"ok\":false}" >> "$DOTFILES_STATS_FILE"
  run _last_sync_recent
  [ "$status" -eq 1 ]
  echo "$record,\"ok\":true}" >> "$DOTFILES_STATS_FILE"
  _last_sync_recent
}

@test "sync: recent check fails when no stats file" {
  rm -f "$DOTFILES_STATS_FILE"
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  # sync.recent should fail (no stats file)
  [ "$fail_count" -ge 1 ]
}

# date(1) of macOS on every OS: -j -f reads the time as local time unless -u
# says it is UTC. GNU date has no -j, so CI needs this to see the difference.
bsd_date() {
  date() {
    local zone="${TZ:-UTC0}" ts
    case "$*" in
      "-j -u -f "*) zone=UTC0 ts="$5" ;;
      "-jf "*) ts="$3" ;;
      *) command date "$@"; return ;;
    esac
    ts="${ts%Z}"
    ts="${ts/T/ }"
    TZ="$zone" command date -d "$ts" +%s 2>/dev/null ||
      TZ="$zone" command date -j -f '%Y-%m-%d %H:%M:%S' "$ts" +%s
  }
}

# A sync record written $1 seconds ago, in UTC as dotfiles-sync writes it.
sync_record_aged() {
  local at ts
  at=$(($(command date +%s) - $1))
  ts=$(command date -u -d "@$at" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null ||
    command date -u -r "$at" '+%Y-%m-%dT%H:%M:%SZ')
  printf '{"task":"sync","timestamp":"%s"}\n' "$ts" > "$DOTFILES_STATS_FILE"
}

@test "sync: recent check reads the timestamp as UTC in New York and Tokyo" {
  bsd_date
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  local zone
  for zone in America/New_York Asia/Tokyo; do
    export TZ="$zone"
    sync_record_aged 19800
    run _last_sync_recent
    [ "$status" -eq 1 ] || { echo "$zone: a sync 5.5 hours old passed"; return 1; }
    sync_record_aged 600
    run _last_sync_recent
    [ "$status" -eq 0 ] || { echo "$zone: a sync 10 minutes old failed"; return 1; }
  done
}

@test "sync: clean check fails when git fails" {
  mkdir -p "$TEST_DIR/not-a-repo"
  DOTFILES_LINK_DIR="$TEST_DIR/not-a-repo"
  printf 'sync.launchagent\nsync.recent\n' >> "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$fail_count" -eq 1 ]
  [ "$pass_count" -eq 0 ]
}

@test "sync: overrides skip checks" {
  echo "sync.launchagent" >> "$OVERRIDES_FILE"
  echo "sync.recent" >> "$OVERRIDES_FILE"
  echo "sync.clean" >> "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$skip_count" -eq 3 ]
  [ "$fail_count" -eq 0 ]
}

@test "sync: launchd opt-out skips the loaded and recent checks" {
  launchctl() {
    [ "$1" = print-disabled ] || return 1
    printf '"com.dotfiles.dotfiles-sync" => disabled\n'
  }
  fail() { printf 'fail:%s\n' "$1"; }
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *'skip:sync.launchagent'*'off on purpose'* ]]
  [[ "$output" == *'skip:sync.recent'*'off on purpose'* ]]
  [[ "$output" != *'fail:'* ]]
}

@test "sync: an enabled job that is unloaded and has no recent sync still fails" {
  source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$fail_count" -eq 2 ]
}

@test "sync: skips a checklist opt-out and fails on unreadable settings" {
  FIXTURE_LAUNCHAGENTS_OFF=dotfiles-sync
  fail() { printf 'fail:%s\n' "$1"; }
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *'skip:sync.launchagent'*'off on purpose'* ]]
  [[ "$output" == *'skip:sync.recent'*'off on purpose'* ]]
  [[ "$output" != *'fail:'* ]]

  chezmoi() { return 2; }
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [[ "$output" == *'fail:sync LaunchAgent preference could not be read'* ]]
  [[ "$output" == *'fail:scheduled sync preference could not be read'* ]]
  [[ "$output" != *'off on purpose'* ]]
}

# Publish the checkout's branch as the default branch of a local remote.
publish_checkout() {
  git init -q --bare "$TEST_DIR/remote.git"
  git -C "$TEST_DOTFILES" checkout -q -B main
  git -C "$TEST_DOTFILES" remote add origin "$TEST_DIR/remote.git"
  git -C "$TEST_DOTFILES" push -q -u origin main
  git -C "$TEST_DOTFILES" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}

@test "sync: doctor warns once about a commit that is not on the remote (#1771)" {
  check_advisory() { eval "$3" || printf 'warn:%s %s | %s\n' "$1" "$2" "${4:-}"; }
  publish_checkout
  git -C "$TEST_DOTFILES" commit -q --allow-empty --no-gpg-sign -m "sync: auto-update"
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [[ "$output" == *"warn:sync.pushed 1 commit(s) are not on the remote; see them: git -C "*" log --oneline @{u}.. | git -C "*" push origin main"* ]]
  [ "$(grep -c 'warn:sync.pushed' <<< "$output")" -eq 1 ]
}

@test "sync: doctor says nothing about pushed commits or a branch without upstream (#1771)" {
  check_advisory() { eval "$3" || printf 'warn:%s\n' "$1"; }
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [ "$status" -eq 0 ]
  [[ "$output" != *"warn:sync.pushed"* ]]
  publish_checkout
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [[ "$output" != *"warn:sync.pushed"* ]]
}

@test "sync: doctor warns once about noted commits that never reached the remote (#1771)" {
  check_advisory() { eval "$3" || printf 'warn:%s %s | %s\n' "$1" "$2" "${4:-}"; }
  publish_checkout
  unset XDG_STATE_HOME
  local note="$HOME/.local/state/dotfiles/sync-needs-review" sha
  mkdir -p "${note%/*}"
  echo edit > "$TEST_DOTFILES/sync.conf"
  git -C "$TEST_DOTFILES" add sync.conf
  git -C "$TEST_DOTFILES" commit -q --no-gpg-sign -m "sync: auto-update"
  sha="$(git -C "$TEST_DOTFILES" rev-parse --short HEAD)"
  echo "2026-01-01T00:00:00Z origin $sha" > "$note"
  git -C "$TEST_DOTFILES" reset -q --keep HEAD~1
  run source "$BATS_TEST_DIRNAME/../modules/sync/doctor.sh"
  [[ "$output" == *"warn:sync.older_commits 1 older sync commit(s) never reached the remote; see them: git -C "*" show $sha | rm "*"sync-needs-review"* ]]
  [ "$(grep -c 'warn:sync.older_commits' <<< "$output")" -eq 1 ]
  [[ "$output" != *"warn:sync.pushed"* ]]
}

