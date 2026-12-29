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
  unset LOCAL_MODELS_PRUNE_DAYS LOCAL_MODELS_PRUNE_SECONDS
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
       if [ -f "$FAKE_STATE.reserve-on-run" ]; then
         mkdir -p "$HOME/apps/late/.agents"
         printf '%s\n' qwen3.6:27b > "$HOME/apps/late/.agents/local-models"
       fi
       if [ -f "$FAKE_STATE.prompt-times-out" ]; then kill -ALRM "$$"; fi
       [ ! -f "$FAKE_STATE.prompt-fails" ] && echo OK ;;
  rm|pull) echo "$1 $2" >> "$FAKE_LOG"; printf "SPINNER-NOISE\n" >&2
           if [ "$1:$2" = rm:big:1b ] && [ -f "$FAKE_STATE.reserve-on-rm" ]; then
             printf '%s\n' SMALL:1B > "$LOCAL_MODELS_EXTRA"
           fi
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

load spaced_home

@test "prune honors app reservations under the default spaced root" {
  unset LOCAL_MODELS_ROOTS
  HOME="$TEST_DIR/shared accounts" reserve search nomic-embed-text:latest
  echo qwen3:14b > "$LOCAL_MODELS_EXTRA"
  echo "nomic-embed-text:latest xyz 274 MB 3weeks" >> "$FAKE_STATE"
  model_age nomic-embed-text:latest 20

  run_in_spaced_home "$TEST_DIR" "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = "rm qwen3.6:27b" ]
}

@test "prune keeps reservations from later lines of an explicit root list" {
  reserve first qwen3:14b
  reserve second qwen3.6:27b
  export LOCAL_MODELS_ROOTS="$HOME/apps/first"$'\n'"$HOME/apps/second"
  run_in_spaced_home "$TEST_DIR" "$SCRIPT" prune --yes --min-age-days 0
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = "rm llama3.2:3b" ]
}

@test "prune refuses when no app reserves anything" {
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"refusing to prune"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "prune keeps reserved models and removes unreserved ones" {
  reserve app1 "Qwen3:14B  # judge model"
  run "$SCRIPT" prune --yes --min-age-days 0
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
  [[ "$output" == *"0 aged model(s)"* ]]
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

@test "active checkout audit skips other linked worktrees and still finds missing live models" {
  local main="$HOME/apps/main" linked="$HOME/apps/linked" script
  script="$(cd "$(dirname "$SCRIPT")" && pwd)/local-models"
  export GIT_CONFIG_GLOBAL=/dev/null
  git init -q "$main"
  git -C "$main" -c user.name=Fixture -c user.email=fixture@example.test \
    -c core.hooksPath=/dev/null commit -q --allow-empty -m fixture
  git -C "$main" worktree add -q --detach "$linked"
  printf '%s\n' 'llama3.2:3b abc 2.0 GB now' > "$FAKE_STATE"
  reserve main llama3.2:3b
  reserve linked fixture-missing:latest

  run bash -c 'cd "$1" && "$2" check --active-checkouts' _ "$main" "$script"
  [ "$status" -eq 0 ]
  [[ "$output" != *'fixture-missing'* ]]
  run bash -c 'cd "$1" && "$2" status --active-checkouts' _ "$main" "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *'1 linked worktree reservation skipped'* ]]

  run bash -c 'cd "$1" && "$2" check --active-checkouts' _ "$linked" "$script"
  [ "$status" -eq 1 ]
  [[ "$output" == *'missing: fixture-missing:latest'* ]]

  reserve main another-missing:latest
  run bash -c 'cd "$1" && "$2" check --active-checkouts' _ "$main" "$script"
  [ "$status" -eq 1 ]
  [[ "$output" == *'missing: another-missing:latest'* ]]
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
  model_age qwen3:14b 20
  printf 'qwen qwen3:32b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3:32b new 20 GB now' 'qwen3:14b loaded 9 GB now' \
    'qwen3-coder:30b pinned 18 GB now' 'qwen3.6:27b idle 17 GB now' > "$FAKE_STATE"
  printf '%s\n' 'qwen3:14b loaded 9 GB GPU 5m' > "$FAKE_STATE.loaded"
  reserve app qwen3-coder:30b qwen3:32b
  printf '%s\n' '{"model":"ollama/qwen3-coder:30b","small_model":"ollama/qwen3-coder:30b"}' > "$LOCAL_MODELS_OPENCODE"
}

size_fixture() {
  printf 'qwen\tqwen3:32b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3:4b small 3 GB now' 'qwen3:14b medium 9 GB now' > "$FAKE_STATE"
  reserve judge qwen3:4b
  reserve eval qwen3:14b
}

@test "check and status accept reserved sizes of the current version without the default size" {
  size_fixture
  run "$SCRIPT" check
  [ "$status" -eq 0 ]
  run "$SCRIPT" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"unreserved: 0.0 GB, missing: 0"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "three reserved sizes need no migration or installation" {
  size_fixture
  echo 'qwen3:32b default 20 GB now' >> "$FAKE_STATE"
  reserve large qwen3:32b
  run "$SCRIPT" status
  [ "$status" -eq 0 ]
  run "$SCRIPT" migrate
  [ "$status" -eq 0 ]
  run "$SCRIPT" ensure
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_LOG" ]
}

@test "an older version of the same size still fails both audits" {
  size_fixture
  echo 'qwen2.5:14b old 9 GB now' >> "$FAKE_STATE"
  reserve legacy qwen2.5:14b
  run "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale config: qwen2.5:14b"* ]]
  [[ "$output" != *"stale config: qwen3:"* ]]
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen has 3 installed models"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "status lists an unreserved size beside reserved sizes" {
  size_fixture
  echo 'qwen3:8b extra 5 GB now' >> "$FAKE_STATE"
  run "$SCRIPT" status
  [[ "$output" == *"qwen3:8b"*"NOT reserved"* ]]
  [[ "$output" == *"unreserved: 5.0 GB, missing: 0"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "the default size cannot satisfy a missing named size" {
  size_fixture
  echo 'qwen3:32b default 20 GB now' >> "$FAKE_STATE"
  reserve large qwen3:32b qwen3:8b
  run "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing: qwen3:8b (ollama pull qwen3:8b)"* ]]
  run "$SCRIPT" status
  [[ "$output" == *"qwen3:8b"*"MISSING"* ]]
  [ ! -f "$FAKE_LOG" ]
}

cleanup_fixture() {
  export LOCAL_MODELS_PRUNE_DAYS=14
  printf 'qwen\tqwen3:32b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3:32b current 20 GB now' 'qwen3:14b medium 9 GB now' \
    "$1 extra 3 GB now" > "$FAKE_STATE"
  reserve app qwen3:32b qwen3:14b
  model_age "$1" 7
}

@test "doctor lists a young unreserved size without failing either model audit" {
  cleanup_fixture qwen3:0.6b
  run "$SCRIPT" check --active-checkouts
  [ "$status" -eq 0 ]
  run "$SCRIPT" status --active-checkouts
  [ "$status" -eq 0 ]
  [[ "$output" == *"qwen3:0.6b"*"NOT reserved"*"7 days old"*"14 days"* ]]
  [[ "$output" == *"unreserved: 3.0 GB, missing: 0"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "cleanup waits for the configured boundary before verifying a spare size" {
  cleanup_fixture qwen3:4b
  run "$SCRIPT" prune --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" != *"would remove"* ]]
  export LOCAL_MODELS_PRUNE_DAYS=7
  run "$SCRIPT" status --active-checkouts
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen has"* ]]
  run "$SCRIPT" prune
  [[ "$output" == *"would remove old model: qwen3:4b"*"verify qwen3:32b first"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "a recently downloaded older version still fails only the family audit" {
  cleanup_fixture qwen2.5:14b
  run "$SCRIPT" check --active-checkouts
  [ "$status" -eq 0 ]
  run "$SCRIPT" status --active-checkouts
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen has 3 installed models"* ]]
  run "$SCRIPT" prune --min-age-days 14
  [[ "$output" == *"would remove old model: qwen2.5:14b"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "an unknown age cannot excuse a conflicting size" {
  cleanup_fixture qwen3:4b
  rm "$LOCAL_MODELS_MANIFESTS/qwen3/4b"
  run "$SCRIPT" status --active-checkouts
  [ "$status" -eq 1 ]
  [[ "$output" == *"age unknown"*"ERROR: qwen has"* ]]
  run "$SCRIPT" prune
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept model of unknown age: qwen3:4b"* ]]
  [[ "$output" != *"would remove"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "status rejects duplicate families and lists every stale config" {
  family_fixture
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen has 4 installed models (current: qwen3:32b)"* ]]
  [[ "$output" == *"qwen3-coder:30b -> qwen3:32b ($HOME/apps/app/.agents/local-models)"* ]]
  [[ "$output" == *"qwen3-coder:30b -> qwen3:32b ($LOCAL_MODELS_OPENCODE)"* ]]
}

@test "family migration removes idle models, keeps loaded ones, and fails on a conflicting reservation" {
  family_fixture
  touch "$FAKE_STATE.evict-on-run"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"kept loaded model: qwen3:14b"* ]]
  [[ "$output" == *"kept referenced model: qwen3-coder:30b (reserved by $HOME/apps/app/.agents/local-models, $LOCAL_MODELS_OPENCODE)"* ]]
  [[ "$output" == *"next step: update that reservation to qwen3:32b"* ]]
  [[ "$output" == *"qwen3-coder:30b -> qwen3:32b ($LOCAL_MODELS_OPENCODE)"* ]]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen3.6:27b' ]
}

@test "migration waits for a loaded and referenced pair of predecessors" {
  family_fixture
  printf '%s\n' 'qwen3:32b new 20 GB now' 'qwen3:14b loaded 9 GB now' \
    'qwen3-coder:30b pinned 18 GB now' > "$FAKE_STATE"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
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

@test "scheduled pruning retires idle unreserved old family models regardless of age" {
  family_fixture
  run "$SCRIPT" prune --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"would remove old model: qwen3.6:27b (17 GB; verify qwen3:32b first)"* ]]
  [[ "$output" == *"kept loaded model: qwen3:14b"* ]]
  [[ "$output" != *"qwen3-coder:30b"* ]]
  [ ! -f "$FAKE_LOG" ]

  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed unreserved model: qwen3.6:27b (17 GB)"* ]]
  [[ "$output" == *"kept loaded model: qwen3:14b"* ]]
  [[ "$output" == *"1 old family model(s), 0 aged model(s)"* ]]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen3.6:27b' ]
}

@test "scheduled pruning keeps every safety stop for old family members" {
  family_fixture
  : > "$FAKE_STATE.loaded"
  touch "$FAKE_STATE.ps-down"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot check loaded models"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "a failed replacement prompt blocks its family without blocking aged non-family models" {
  family_fixture
  : > "$FAKE_STATE.loaded"
  printf '%s\n' 'big:1b old 1 GB 40days' >> "$FAKE_STATE"
  model_age big:1b 40
  local failure
  for failure in prompt-fails prompt-times-out; do
    touch "$FAKE_STATE.$failure"
    run "$SCRIPT" prune --yes --min-age-days 14
    [ "$status" -eq 1 ]
    [[ "$output" == *"test prompt failed for qwen3:32b"* ]]
    [[ "$output" == *"removed unreserved model: big:1b (1 GB)"* ]]
    [[ "$output" != *"removed unreserved model: qwen3.6:27b"* ]]
    [ "$(cat "$FAKE_LOG")" = $'rm big:1b\nrun qwen3:32b' ]
    rm "$FAKE_STATE.$failure" "$FAKE_LOG"
  done
}

@test "scheduled pruning skips the prompt when every old candidate is loaded" {
  family_fixture
  printf '%s\n' 'qwen3:14b a 9 GB GPU 5m' 'qwen3.6:27b b 17 GB GPU 5m' > "$FAKE_STATE.loaded"
  printf '%s\n' 'big:1b old 1 GB 40days' >> "$FAKE_STATE"
  model_age big:1b 40
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept loaded model: qwen3:14b"* ]]
  [[ "$output" == *"kept loaded model: qwen3.6:27b"* ]]
  [ "$(cat "$FAKE_LOG")" = "rm big:1b" ]
}

@test "scheduled pruning re-reads reservations after a replacement prompt" {
  family_fixture
  touch "$FAKE_STATE.reserve-on-run"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept newly reserved model: qwen3.6:27b"* ]]
  [ "$(cat "$FAKE_LOG")" = "run qwen3:32b" ]
}

@test "scheduled pruning checks for a new reservation between removals" {
  printf '%s\n' 'big:1b old 1 GB 40days' 'small:1b old 1 GB 40days' > "$FAKE_STATE"
  model_age big:1b 40
  model_age small:1b 40
  reserve app nomic-embed-text
  touch "$FAKE_STATE.reserve-on-rm"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept newly reserved model: small:1b"* ]]
  [ "$(cat "$FAKE_LOG")" = "rm big:1b" ]
}

@test "scheduled pruning never prunes a family's unreserved current model" {
  printf 'qwen qwen3:32b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3:32b cur 20 GB 40days' > "$FAKE_STATE"
  model_age qwen3:32b 40
  reserve app nomic-embed-text
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_LOG" ]
  [[ "$output" == *"0 old family model(s), 0 aged model(s)"* ]]
}

@test "scheduled pruning never pulls a missing replacement or empties a family" {
  family_fixture
  : > "$FAKE_STATE.loaded"
  printf '%s\n' 'qwen3:14b old 9 GB now' > "$FAKE_STATE"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept old model: qwen3:14b ("*"qwen3:32b is not installed"* ]]
  [ ! -f "$FAKE_LOG" ]

  reserve app nomic-embed-text
  printf '%s\n' '{}' > "$LOCAL_MODELS_OPENCODE"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_LOG" ]
  [[ "$output" == *"kept old model: qwen3:14b ("*"qwen3:32b is not installed"* ]]
}

@test "old-member cleanup skips when ollama list is down" {
  family_fixture
  touch "$FAKE_STATE.down"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping prune"* ]]
  [ ! -f "$FAKE_LOG" ]
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot list installed models"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "ensure pulls the current model when an app still pins an old tag" {
  family_fixture
  printf '%s\n' 'qwen3:14b old 9 GB now' > "$FAKE_STATE"
  run "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"missing: qwen3:32b"* ]]
  [[ "$output" == *"stale config: qwen3-coder:30b -> qwen3:32b"* ]]
  [[ "$output" != *"ollama pull qwen3-coder:30b"* ]]
  run "$SCRIPT" ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale config: qwen3-coder:30b -> qwen3:32b"* ]]
  [ "$(cat "$FAKE_LOG")" = "pull qwen3:32b" ]
}

@test "check and ensure do not hide an old reservation when the current model is already installed" {
  family_fixture
  printf '%s\n' 'qwen3:32b new 20 GB now' > "$FAKE_STATE"
  run "$SCRIPT" check
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale config: qwen3-coder:30b -> qwen3:32b ($HOME/apps/app/.agents/local-models)"* ]]
  [[ "$output" != *"missing:"* ]]
  run "$SCRIPT" ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"stale config: qwen3-coder:30b -> qwen3:32b"* ]]
  [ ! -f "$FAKE_LOG" ]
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
  [ "$status" -eq 1 ]
  [[ "$output" == *"would verify qwen3:32b and remove qwen3.6:27b"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "the dotfiles reservation matches the declared Qwen default" {
  unset LOCAL_MODELS_CURRENT
  run "$SCRIPT" current qwen
  [ "$status" -eq 0 ]
  grep -Fxq "$output" "$BATS_TEST_DIRNAME/../.agents/local-models"
}


@test "_family groups chat tags and separates embedding, vision, guard, namespaced and registry-prefixed tags" {
  local cases=(
    "qwen qwen"
    "qwen3:32b qwen"
    "qwen2.5:14b qwen"
    "qwen3.6:27b qwen"
    "qwen3-coder:30b qwen"
    "qwen3-coder-next qwen"
    "qwen3-coder-unknown qwen3-coder-unknown"
    "qwen99:7b qwen99"
    "qwen2.5-coder:7b qwen"
    "qwq:32b qwen"
    "Qwen3:32B qwen"
    "qwen3-embedding:0.6b qwen3-embedding"
    "qwen3-embedding:8b qwen3-embedding"
    "qwen3-reranker:0.6b qwen3-reranker"
    "qwen3-vl:8b qwen3-vl"
    "qwen2.5vl:32b qwen2.5vl"
    "qwen2.5vl qwen2.5vl"
    "qwen2.5-vl:32b qwen2.5-vl"
    "qwen-vl:7b qwen-vl"
    "qwen3-omni:30b qwen3-omni"
    "llama llama"
    "llama3.1:8b llama"
    "llama99:7b llama99"
    "llama3.2:3b llama"
    "llama3.3:70b llama"
    "llama2-uncensored:7b llama2-uncensored"
    "codellama:13b llama"
    "llama3.2-vision:11b llama3.2-vision"
    "llama-guard3:8b llama-guard3"
    "llama-guard:7b llama-guard"
    "nomic-embed-text nomic-embed-text"
    "myorg/qwen3:14b myorg/qwen3"
    "myorg/llama3.1:8b myorg/llama3.1"
    "registry.ollama.ai/library/qwen3:14b qwen"
    "registry.ollama.ai/library/qwen3-embedding:0.6b qwen3-embedding"
    "registry.ollama.ai/library/llama3.2-vision:11b llama3.2-vision"
    "registry.ollama.ai/library/llama3.1 llama"
  )
  local pair
  for pair in "${cases[@]}"; do
    run bash -c 'source "$1"; _family "$2"' _ "$SCRIPT" "${pair%% *}"
    [ "$status" -eq 0 ]
    if [ "$output" != "${pair#* }" ]; then
      echo "tag ${pair%% *}: expected family ${pair#* }, got $output"
      return 1
    fi
  done
}

@test "non-chat models are never migration candidates or fast-tracked by scheduled prune" {
  printf 'qwen qwen3:32b\nllama llama3.1:8b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' \
    'qwen3:32b cur 20 GB now' \
    'qwen3:14b old 9 GB now' \
    'qwen3-embedding:0.6b emb 600 MB now' \
    'qwen3-vl:8b vis 5 GB now' \
    'qwen2.5vl:32b vis2 19 GB now' \
    'llama3.2-vision:11b lvis 8 GB now' \
    'llama-guard3:8b grd 5 GB now' > "$FAKE_STATE"
  model_age qwen3:14b 20
  model_age qwen3-embedding:0.6b 1
  model_age qwen3-vl:8b 2
  model_age qwen2.5vl:32b 2
  model_age llama3.2-vision:11b 3
  model_age llama-guard3:8b 4
  reserve app Qwen3:32B qwen3-embedding:0.6b

  run "$SCRIPT" migrate --yes
  [ "$status" -eq 0 ]
  [[ "$output" != *"embedding"* ]]
  [[ "$output" != *"vl"* ]]
  [[ "$output" != *"vision"* ]]
  [[ "$output" != *"guard"* ]]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen3:14b' ]

  : > "$FAKE_LOG"
  run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen3:14b' ]
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"qwen3-embedding:0.6b"*"reserved"* ]]
  grep -Eq '^qwen3:32b[[:space:]]+20 GB[[:space:]]+reserved$' <<<"$output"
  [[ "$output" == *"qwen3-vl:8b"*"NOT reserved"* ]]
  [[ "$output" == *"qwen2.5vl:32b"*"NOT reserved"* ]]
  [[ "$output" != *"qwen has 4"* ]]
}

@test "a stale worktree reservation names its file and how to clear it" {
  printf 'qwen qwen3:32b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3:32b new 20 GB now' 'qwen2.5:14b old 9 GB now' > "$FAKE_STATE"
  : > "$FAKE_STATE.loaded"
  reserve qwen-app qwen3:32b
  reserve tooling/wt/stale-pr qwen2.5:14b
  stale="$HOME/apps/tooling/wt/stale-pr/.agents/local-models"

  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale config: qwen2.5:14b -> qwen3:32b ($stale)"* ]]
  [[ "$output" == *"next step: update each file above"* ]]
  [[ "$output" == *"git worktree remove"* ]]

  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"kept referenced model: qwen2.5:14b (reserved by $stale)"* ]]
  [[ "$output" == *"next step: update that reservation to qwen3:32b"* ]]
  [ "$(cat "$FAKE_LOG")" = "run qwen3:32b" ]

  rm -rf "$HOME/apps/tooling/wt/stale-pr"
  : > "$FAKE_LOG"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = $'run qwen3:32b\nrm qwen2.5:14b' ]
}

@test "status names the installed member when the configured current model is absent" {
  printf 'qwen qwen3:32b\nllama llama3.1:8b\n' > "$LOCAL_MODELS_CURRENT"
  printf '%s\n' 'qwen3.6:27b new 17 GB now' 'llama3.2:3b small 2 GB now' > "$FAKE_STATE"
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"ERROR: qwen is missing its current model qwen3:32b (installed: qwen3.6:27b)"* ]]
  [[ "$output" == *"ERROR: llama is missing its current model llama3.1:8b (installed: llama3.2:3b)"* ]]
  [[ "$output" != *"has an old model"* ]]
}

@test "migration stops before pulling or prompting when ollama ps fails" {
  family_fixture
  touch "$FAKE_STATE.ps-down"
  run "$SCRIPT" migrate --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot check loaded models"* ]]
  [ ! -f "$FAKE_LOG" ]
  run "$SCRIPT" migrate
  [ "$status" -eq 1 ]
  [ ! -f "$FAKE_LOG" ]
}

@test "family file validation rejects missing, malformed, mismatched and duplicate rows" {
  rm "$LOCAL_MODELS_CURRENT"
  run "$SCRIPT" status
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot read the declared family list"* ]]

  local bad
  for bad in \
    'qwen qwen3' \
    'qwen qwen3:32b extra' \
    'qwen registry.ollama.ai/library/qwen3:32b' \
    'qwen qwen3-embedding:0.6b' \
    'llama qwen3:32b' \
    $'qwen qwen3:32b\nqwen qwen3.6:27b'; do
    printf '%s\n' "$bad" > "$LOCAL_MODELS_CURRENT"
    run "$SCRIPT" status
    if [ "$status" -ne 1 ]; then
      echo "accepted invalid family row: $bad"
      return 1
    fi
    [[ "$output" == *"invalid or duplicate current model for family"* ]]
    [ ! -f "$FAKE_LOG" ]
  done

  printf '# comment\n\nqwen qwen3:32b\nllama llama3.1:8b\n' > "$LOCAL_MODELS_CURRENT"
  run "$SCRIPT" current qwen
  [ "$status" -eq 0 ]
  [ "$output" = "qwen3:32b" ]
}

@test "prune rejects a missing, non-numeric or negative --min-age-days with a usage line" {
  reserve app1 qwen3:14b
  local value
  for value in abc -1 1.5 ""; do
    run "$SCRIPT" prune --yes --min-age-days "$value"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: local-models prune [--yes] [--min-age-days N]"* ]]
  done
  run "$SCRIPT" prune --yes --min-age-days
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: local-models prune"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "a reservation with library/ protects the same model" {
  reserve app1 library/qwen3:14b Library/llama3.2:3b registry.ollama.ai/library/qwen3.6:27b
  run "$SCRIPT" prune --yes --min-age-days 0
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_LOG" ]
}

@test "a bare prune uses the configured days, 14 when nothing sets them" {
  reserve app1 qwen3:14b
  run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG")" = "rm qwen3.6:27b" ]

  rm "$FAKE_LOG"
  printf '#!/bin/bash\necho 2\n' > "$TEST_DIR/chezmoi"
  chmod +x "$TEST_DIR/chezmoi"
  PATH="$TEST_DIR:$PATH" run "$SCRIPT" prune --yes
  grep -qx "rm llama3.2:3b" "$FAKE_LOG"

  rm "$FAKE_LOG"
  LOCAL_MODELS_PRUNE_DAYS=50 run "$SCRIPT" prune --yes
  [ ! -f "$FAKE_LOG" ]
}

@test "a bare prune keeps models outside managed families when the configured days are 0" {
  reserve app1 qwen3:14b
  LOCAL_MODELS_PRUNE_DAYS=0 run "$SCRIPT" prune --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"local_models_prune_days is 0"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "a model of unknown age is kept, even with --min-age-days 0" {
  reserve app1 qwen3:14b
  rm -rf "$LOCAL_MODELS_MANIFESTS"
  run "$SCRIPT" prune --yes --min-age-days 0
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept model of unknown age: qwen3.6:27b"* ]]
  [ ! -f "$FAKE_LOG" ]
  run "$SCRIPT" status
  [[ "$output" == *"NOT reserved (age unknown)"* ]]
}

@test "prune at its time limit counts the models it did not look at" {
  family_fixture
  LOCAL_MODELS_PRUNE_SECONDS=0 run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" == *"time limit reached; 2 model(s) not looked at; the next run starts again from the full list"* ]]
  [ ! -f "$FAKE_LOG" ]
}

@test "a test prompt cut off by the time limit is not reported as a failed model" {
  family_fixture
  touch "$FAKE_STATE.prompt-times-out"
  LOCAL_MODELS_PRUNE_SECONDS=60 run "$SCRIPT" prune --yes --min-age-days 14
  [ "$status" -eq 0 ]
  [[ "$output" != *"test prompt failed"* ]]
  [[ "$output" == *"time limit reached; 1 model(s) not looked at"* ]]
  [ "$(cat "$FAKE_LOG")" = "run qwen3:32b" ]
}
