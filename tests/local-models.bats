#!/usr/bin/env bats
# bin/local-models keeps only the Ollama models some app reserves in
# `.agents/local-models`. These tests pin what it must keep: reserved models,
# young models, and everything when no reservation exists or Ollama is down.

load test_helper

SCRIPT="$BATS_TEST_DIRNAME/../bin/local-models"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME/apps"
  export LOCAL_MODELS_ROOTS="$HOME/apps"
  export LOCAL_MODELS_MANIFESTS="$TEST_DIR/manifests"
  export LOCAL_MODELS_OPENCODE="$TEST_DIR/opencode.json"
  export LOCAL_MODELS_EXTRA="$TEST_DIR/extra"
  export LOCAL_MODELS_CURRENT="$TEST_DIR/current"
  touch "$LOCAL_MODELS_CURRENT"
  export FAKE_STATE="$TEST_DIR/installed"
  export FAKE_LOG="$TEST_DIR/ollama.log"
  # Fake ollama prints the fixture state and records model changes.
  cat > "$TEST_DIR/ollama" <<'SH'
#!/bin/bash
case "$1" in
  list) [ -f "$FAKE_STATE.down" ] && exit 1
        echo "NAME ID SIZE MODIFIED"; cat "$FAKE_STATE" ;;
  ps) [ -f "$FAKE_STATE.ps-down" ] && exit 1
      echo "NAME ID SIZE PROCESSOR UNTIL"
      if [ -f "$FAKE_STATE.loaded" ]; then cat "$FAKE_STATE.loaded"; fi ;;
  run) echo "run $2" >> "$FAKE_LOG"
       if [ -f "$FAKE_STATE.evict-on-run" ]; then : > "$FAKE_STATE.loaded"; fi
       [ ! -f "$FAKE_STATE.prompt-fails" ] && echo OK ;;
  rm|pull) echo "$1 $2" >> "$FAKE_LOG"; printf "SPINNER-NOISE\n" >&2
           [ ! -f "$FAKE_STATE.rm-fails" ] ;;
esac
SH
  chmod +x "$TEST_DIR/ollama"
  export LOCAL_MODELS_OLLAMA="$TEST_DIR/ollama"
  printf '%s\n' "qwen3:14b abc 9.3 GB 6days" "qwen3.6:27b def 17 GB 6weeks" "llama3.2:3b ghi 2.0 GB 3days" > "$FAKE_STATE"
  model_age qwen3:14b 6; model_age qwen3.6:27b 40; model_age llama3.2:3b 3
}

teardown() { rm -rf "$TEST_DIR"; }

model_age() {
  local d="$LOCAL_MODELS_MANIFESTS/${1%%:*}"
  mkdir -p "$d" && touch -t "$(date -v-"$2"d +%Y%m%d%H%M)" "$d/${1#*:}"
}

reserve() { mkdir -p "$HOME/apps/$1/.agents"; printf '%s\n' "${@:2}" > "$HOME/apps/$1/.agents/local-models"; }

@test "prune refuses when no app reserves anything" {
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"refusing to prune"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "prune keeps reserved models and removes unreserved ones" {
  reserve app1 "qwen3:14b  # judge model"
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  grep -qx "rm qwen3.6:27b" "$FAKE_LOG"
  grep -qx "rm llama3.2:3b" "$FAKE_LOG"
  ! grep -q "qwen3:14b" "$FAKE_LOG"
}

@test "prune without --yes is a dry run" {
  reserve app1 qwen3:14b
  run "$SCRIPT" prune
  [[ "$output" == *"would remove unreserved model: qwen3.6:27b"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "prune keeps unreserved models younger than --min-age-days" {
  reserve app1 qwen3:14b
  run "$SCRIPT" prune --yes --min-age-days 14
  grep -qx "rm qwen3.6:27b" "$FAKE_LOG"
  ! grep -q "llama3.2" "$FAKE_LOG"
}

@test "opencode and the extra file reserve models too" {
  reserve app1 qwen3:14b
  echo '{"provider":{"ollama":{"models":{"llama3.2:3b":{}}}}}' > "$LOCAL_MODELS_OPENCODE"
  echo "qwen3.6:27b" > "$LOCAL_MODELS_EXTRA"
  run "$SCRIPT" prune --yes
  [ ! -f "$FAKE_LOG" ]
}

@test "OpenCode's plural provider key and default model protect reservations" {
  printf '%s\n' '{"provider":{"ollama":{"models":{"llama3.2:3b":{}}}},"providers":{"ollama":{"models":{"qwen3.6:27b":{}}}},"model":"ollama/qwen3:14b"}' > "$LOCAL_MODELS_OPENCODE"
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen has 2 installed models"* ]]
  [[ "$output" != *"NOT reserved"* ]]
  [[ "$output" == *"unreserved: 0.0 GB, missing: 0"* ]]
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_LOG" ]
}

@test "loaded models are kept, and an unknown loaded state prevents deletion" {
  reserve app qwen3:14b llama3.2:3b
  echo 'qwen3.6:27b def 17 GB GPU 5m' > "$FAKE_STATE.loaded"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept loaded model: qwen3.6:27b"* ]]
  [ ! -f "$FAKE_LOG" ]
  touch "$FAKE_STATE.ps-down"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 1 ]
  [ ! -f "$FAKE_LOG" ]
}

@test "a failed model removal is reported without counting it" {
  reserve app qwen3:14b llama3.2:3b
  touch "$FAKE_STATE.rm-fails"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not remove qwen3.6:27b"* ]]
  [[ "$output" == *"0 unreserved model(s)"* ]]
}

@test "unreadable reservation data gives every command a reason and prevents deletion" {
  echo 'invalid JSON' > "$LOCAL_MODELS_OPENCODE"
  for action in status check ensure prune; do
    run "$SCRIPT" "$action"
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not read all model reservations"* ]]
  done
  [ ! -f "$FAKE_LOG" ]
}

@test "a tag without a version means :latest" {
  echo "nomic-embed-text:latest x 274 MB 1day" >> "$FAKE_STATE"
  reserve app1 qwen3:14b nomic-embed-text qwen3.6:27b llama3.2:3b
  run "$SCRIPT" prune --yes
  [ ! -f "$FAKE_LOG" ]
}

@test "prune skips when Ollama cannot list models" {
  reserve app1 qwen3:14b
  touch "$FAKE_STATE.down"
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping prune"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "check fails and names the pull command for a missing reserved model" {
  reserve app1 qwen3:8b
  run "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"ollama pull qwen3:8b"* ]]
}

@test "status shows reserved, unreserved and missing models with the unreserved total" {
  reserve app1 qwen3:14b qwen3:8b
  run "$SCRIPT" status
  [[ "$output" == *"qwen3:14b"*"reserved"* ]]
  [[ "$output" == *"qwen3.6:27b"*"NOT reserved"* ]]
  [[ "$output" == *"qwen3:8b"*"MISSING"* ]]
  [[ "$output" == *"unreserved: 19.0 GB, missing: 1"* ]]
}

@test "status reports the shortest reservation path for a missing model" {
  : > "$FAKE_STATE"
  reserve tooling/wt/repo qwen3:8b
  reserve repo qwen3:8b
  export LOCAL_MODELS_ROOTS="$HOME/apps/tooling/wt $HOME/apps"
  run "$SCRIPT" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"MISSING (reserved by $HOME/apps/repo/.agents/local-models)"* ]]
  [[ "$output" != *"tooling/wt/repo/.agents/local-models"* ]]
  [[ "$output" == *"missing: 1"* ]]
}

@test "ensure does nothing when no app reserves a model" {
  run "$SCRIPT" ensure
  [[ "$output" == *"nothing to install"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "ensure pulls only the missing reserved models" {
  reserve app1 qwen3:14b qwen3:8b
  run "$SCRIPT" ensure
  [ "$(cat "$FAKE_LOG")" = "pull qwen3:8b" ]
}

@test "reservations in nested worktrees (root/a/b/repo/.agents) count" {
  mkdir -p "$HOME/apps/tooling/wt/repo/.agents"
  printf '%s\n' qwen3:14b qwen3.6:27b llama3.2:3b > "$HOME/apps/tooling/wt/repo/.agents/local-models"
  run "$SCRIPT" prune --yes
  [ ! -f "$FAKE_LOG" ]
}

@test "a symlinked root (like ~/apps/tooling/wt) is followed" {
  mkdir -p "$TEST_DIR/real/repo/.agents"
  printf '%s\n' qwen3:14b qwen3.6:27b llama3.2:3b > "$TEST_DIR/real/repo/.agents/local-models"
  ln -s "$TEST_DIR/real" "$HOME/apps/wt"
  LOCAL_MODELS_ROOTS="$HOME/apps/wt" run "$SCRIPT" prune --yes
  [ ! -f "$FAKE_LOG" ]
}

@test "prune output stays clean: ollama progress on stderr is not logged" {
  reserve app1 qwen3:14b
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [[ "$output" != *"SPINNER-NOISE"* ]]
  [[ "$output" == *"removed unreserved model: qwen3.6:27b"* ]]
}

family_fixture() {
  printf 'qwen qwen3:32b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3:32b new 20 GB now' 'qwen3:14b loaded 9 GB now' \
    'qwen3-coder:30b pinned 18 GB now' 'qwen3.6:27b idle 17 GB now' > "$FAKE_STATE"
  printf '%s\n' 'qwen3:14b loaded 9 GB GPU 5m' > "$FAKE_STATE.loaded"
  reserve app qwen3-coder:30b qwen3:32b
  printf '%s\n' '{"model":"ollama/qwen3-coder:30b","small_model":"ollama/qwen3-coder:30b"}' > "$LOCAL_MODELS_OPENCODE"
}

@test "status rejects duplicate families and lists every stale config" {
  family_fixture
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen has 4 installed models (current: qwen3:32b)"* ]]
  [[ "$output" == *"qwen3-coder:30b -> qwen3:32b ($HOME/apps/app/.agents/local-models)"* ]]
  [[ "$output" == *"qwen3-coder:30b -> qwen3:32b ($LOCAL_MODELS_OPENCODE)"* ]]
}

@test "family migration protects loaded and referenced models and ignores age for the rest" {
  family_fixture
  touch "$FAKE_STATE.evict-on-run"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept loaded model: qwen3:14b"* ]]
  [[ "$output" == *"qwen3-coder:30b -> qwen3:32b ($LOCAL_MODELS_OPENCODE)"* ]]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen3.6:27b' ]
}

@test "migration waits for a loaded and referenced pair of predecessors" {
  family_fixture
  printf '%s\n' 'qwen3:32b new 20 GB now' 'qwen3:14b loaded 9 GB now' \
    'qwen3-coder:30b pinned 18 GB now' > "$FAKE_STATE"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept loaded model: qwen3:14b"* ]]
  [[ "$output" == *"kept referenced model: qwen3-coder:30b"* ]]
  [ "$(cat "$FAKE_LOG")" = "run qwen3:32b" ]

  : > "$FAKE_STATE.loaded"
  reserve app qwen3:32b
  printf '%s\n' '{"model":"ollama/qwen3:32b"}' > "$LOCAL_MODELS_OPENCODE"
  : > "$FAKE_LOG"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen3:14b\nrm qwen3-coder:30b' ]
}

@test "migration stops when the app config is empty" {
  family_fixture
  : > "$LOCAL_MODELS_OPENCODE"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not read all model reservations"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "failed replacement prompt prevents all removals" {
  family_fixture
  touch "$FAKE_STATE.prompt-fails"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"test prompt failed for qwen3:32b"* ]]
  [ "$(cat "$FAKE_LOG")" = "run qwen3:32b" ]
}

@test "scheduled pruning holds old family models for explicit migration" {
  family_fixture
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_LOG" ]
}

@test "ensure pulls the current model when an app still pins an old tag" {
  family_fixture
  printf '%s\n' 'qwen3:14b old 9 GB now' > "$FAKE_STATE"
  run "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing: qwen3:32b"* ]]
  [[ "$output" != *"ollama pull qwen3-coder:30b"* ]]
  run "$SCRIPT" ensure
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = "pull qwen3:32b" ]
}

@test "migration pulls a new replacement before its prompt and old-model removals" {
  family_fixture
  printf '%s\n' 'qwen3:14b old 9 GB now' > "$FAKE_STATE"
  : > "$FAKE_STATE.loaded"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = $'pull qwen3:32b\nrun qwen3:32b\nrm qwen3:14b' ]
}

@test "dry-run migration does not pull, generate or remove models" {
  family_fixture
  run "$SCRIPT" migrate
  [ "$status" -eq 0 ]
  [[ "$output" == *"would verify qwen3:32b and remove qwen3.6:27b"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "the dotfiles reservation matches the declared Qwen default" {
  unset LOCAL_MODELS_CURRENT
  run "$SCRIPT" current qwen
  [ "$status" -eq 0 ]
  grep -Fxq "$output" "$BATS_TEST_DIRNAME/../.agents/local-models"
}
