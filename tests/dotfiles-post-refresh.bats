#!/usr/bin/env bats

load test_helper

setup() {
  TEST_DIR="$BATS_TEST_TMPDIR"
  export HOME="$TEST_DIR/home"
  export CALLS="$TEST_DIR/calls"
  export SCENARIO=healthy
  applied="$TEST_DIR/applied agentbrew"
  script="$TEST_DIR/bin/dotfiles-post-refresh"
  mkdir -p "$HOME" "$applied/dist" "$TEST_DIR/bin"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-post-refresh" "$script"

  cat > "$TEST_DIR/bin/git" <<'SH'
#!/bin/bash
[ "$1" = "-C" ] && [ -d "$2/dist" ] && [ "$*" = "-C $2 describe --tags" ] || exit 2
echo version >> "$CALLS"
echo v1.25.1-2-g1234abc
SH

  cat > "$applied/dist/cli.js" <<'SH'
#!/bin/bash
[ "$PWD" = "$HOME" ] && [ "$DO_NOT_TRACK" = 1 ] && [ -z "${DOTFILES_DIR:-}" ] || exit 2
case "$*" in
  "sync --pull --no-recommended --agentfile $HOME/.config/agentbrew/Agentfile.yaml")
    echo sync >> "$CALLS"
    echo "synthetic-private-host" >&2
    [ "$SCENARIO" != sync-fails ]
    ;;
  "memory doctor --json")
    echo doctor >> "$CALLS"
    case "$SCENARIO" in
      fix) [ -f "$HOME/fixed" ] && healthy=true || healthy=false ;;
      disabled) healthy=false ;;
      repair|backup-fails|apply-fails) [ -f "$HOME/repaired" ] && healthy=true || healthy=false ;;
      *) healthy=true ;;
    esac
    if [ "$SCENARIO" = advisory ]; then
      project_sync='{"name":"project_memory_sync","ok":false,"severity":"advisory","detail":"2/23 stores need sync"}'
    else
      project_sync='{"name":"project_memory_sync","ok":true,"severity":"advisory"}'
    fi
    printf '{"ok":%s,"checks":[{"name":"bootstrap_profile","ok":%s,"detail":"synthetic-private-memory"},%s]}\n' \
      "$healthy" "$healthy" "$project_sync"
    [ "$healthy" = true ]
    ;;
  "memory status --json")
    echo status >> "$CALLS"
    if [ "$SCENARIO" = disabled ]; then
      echo '{"enabled":false}'
    else
      echo '{"enabled":true}'
    fi
    ;;
  "memory fix")
    echo fix >> "$CALLS"
    touch "$HOME/fixed"
    [ "$SCENARIO" = fix ]
    ;;
  "memory repair-confidence --json")
    echo preview >> "$CALLS"
    echo '{"ok":true,"convertibleIds":["synthetic-private-id"]}'
    ;;
  "memory backup --json")
    echo backup >> "$CALLS"
    [ "$SCENARIO" != backup-fails ] || { echo '{"ok":false}'; exit 1; }
    touch "$HOME/verified-backup"
    echo '{"ok":true,"dest":"/synthetic-private-backup-path"}'
    ;;
  "memory repair-confidence --apply")
    echo apply >> "$CALLS"
    [ -f "$HOME/verified-backup" ] || exit 2
    touch "$HOME/repaired"
    [ "$SCENARIO" != apply-fails ]
    ;;
  *)
    echo unexpected >> "$CALLS"
    exit 2
    ;;
esac
SH

  cat > "$TEST_DIR/bin/dotfiles" <<'SH'
#!/bin/bash
[ "$*" = "background-parity --stale" ] && [ "$DO_NOT_TRACK" = 1 ] || exit 2
echo parity >> "$CALLS"
if [ "$SCENARIO" = stale ]; then
  echo "stale synthetic-private-job"
  exit 1
fi
SH
  chmod +x "$TEST_DIR/bin/git" "$TEST_DIR/bin/dotfiles" "$applied/dist/cli.js"
  export PATH="$TEST_DIR/bin:$PATH"
}

teardown() {
  # Bats owns BATS_TEST_TMPDIR.
  :
}

assert_private_summary() {
  [[ "$output" != *synthetic-private* ]]
  [ "${lines[${#lines[@]}-1]}" = 'Type `/work` in a new session.' ]
}

@test "post-refresh reports pass in order on repeat runs" {
  for _ in 1 2; do
    run "$script" "$applied"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "- AgentBrew version: pass (v1.25.1-2-g1234abc)" ]
    [ "${lines[1]}" = "- AgentBrew sync: pass" ]
    [ "${lines[2]}" = "- Shared memory: pass" ]
    [ "${lines[3]}" = "- Background jobs: pass" ]
    [ "${lines[4]}" = "Needed from you" ]
    [ "${#lines[@]}" -eq 6 ]
    assert_private_summary
  done
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor parity version sync doctor parity)" ]
}

@test "post-refresh retries doctor after fix" {
  export SCENARIO=fix
  run "$script" "$applied"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Shared memory: fixed"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor status fix doctor parity)" ]
}

@test "post-refresh previews confidence repair and backs up before apply" {
  export SCENARIO=repair
  run "$script" "$applied"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Shared memory: fixed"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor status fix doctor preview backup apply doctor parity)" ]
  assert_private_summary
}

@test "post-refresh refuses confidence apply after a failed backup" {
  export SCENARIO=backup-fails
  run "$script" "$applied"
  [ "$status" -eq 1 ]
  [[ "$output" == *"- Shared memory: failed"* ]]
  [[ "$output" == *"Confidence repair needs a verified backup."* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor status fix doctor preview backup parity)" ]
  assert_private_summary
}

@test "post-refresh fails if parity finds a stale job" {
  export SCENARIO=stale
  run "$script" "$applied"
  [ "$status" -eq 1 ]
  [[ "$output" == *"- Background jobs: failed"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor parity)" ]
  assert_private_summary
}

@test "post-refresh keeps checking after sync fails" {
  export SCENARIO=sync-fails
  run "$script" "$applied"
  [ "$status" -eq 1 ]
  [[ "$output" == *"- AgentBrew sync: failed"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor parity)" ]
  assert_private_summary
}

@test "post-refresh leaves AgentBrew alone in endpoint safe mode" {
  mkdir -p "$HOME/.local/state/dotfiles"
  touch "$HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"
  run "$script" "$applied"
  [ "$status" -eq 1 ]
  [[ "$output" == *"endpoint safe mode clears"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version parity)" ]
}

@test "post-refresh leaves disabled shared memory off" {
  export SCENARIO=disabled
  run "$script" "$applied"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Shared memory: pass (disabled by configuration)"* ]]
  [[ "$output" != *"agentbrew memory sync-projects"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor status parity)" ]
}

@test "post-refresh rechecks doctor but keeps an apply error visible" {
  export SCENARIO=apply-fails
  run "$script" "$applied"
  [ "$status" -eq 1 ]
  [[ "$output" == *"- Shared memory: failed"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor status fix doctor preview backup apply doctor parity)" ]
}

@test "post-refresh leaves project-memory ingestion to the owner" {
  export SCENARIO=advisory
  run "$script" "$applied"
  [ "$status" -eq 0 ]
  [[ "$output" == *"2/23 stores need sync. Run agentbrew memory sync-projects"* ]]
  [ "$(cat "$CALLS")" = "$(printf '%s\n' version sync doctor parity)" ]
  assert_private_summary
}
