#!/usr/bin/env bats
# Per-machine Agentfile layer (issue #259). An untracked
# ~/.config/dotfiles/Agentfile.local.yaml adds MCP servers (or skills,
# rules) on one Mac without a change to the shared Agentfile.yaml. The
# apply-time sync and the agentbrew.global_agentfile_in_sync doctor check
# both get it from lib/agentfile-layers.sh, so they merge the same list.

load test_helper

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  unset XDG_CONFIG_HOME XDG_STATE_HOME DOTFILES_PLUGINS_LOCK
  export DOTFILES_OWNER_MACHINE=false
  LOCAL="$HOME/.config/dotfiles/Agentfile.local.yaml"
  mkdir -p "$HOME/.config/dotfiles" "$TEST_DIR/bin"
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/bin/chezmoi"
  # Stub agentbrew: `agentfile merge` writes each input after a "# layer:" line.
  cat > "$TEST_DIR/bin/agentbrew" <<'STUB'
#!/bin/bash
echo "$*" >> "${AGENTBREW_CALLS:-/dev/null}"
[ "$1 $2" = "agentfile merge" ] || exit 0
[ "${3:-}" = "--help" ] && { echo "Usage: agentbrew agentfile merge <agentfiles...>"; exit 0; }
shift 2
inputs=()
while [ $# -gt 0 ]; do
  case "$1" in --output) out="$2"; shift 2 ;; *) inputs+=("$1"); shift ;; esac
done
for f in "${inputs[@]}"; do
  yq '.' "$f" >/dev/null 2>&1 || { echo "agentfile merge: cannot parse $f" >&2; exit 1; }
done
mkdir -p "$(dirname "$out")"
for f in "${inputs[@]}"; do echo "# layer: $(basename "$f")"; cat "$f"; done > "$out"
STUB
  chmod +x "$TEST_DIR/bin/chezmoi" "$TEST_DIR/bin/agentbrew"
  # Only yq from the real PATH, not the rest of its folder.
  command -v yq >/dev/null 2>&1 || skip "mikefarah yq is not installed"
  ln -s "$(command -v yq)" "$TEST_DIR/bin/yq"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# The real agentbrew checkout, when this Mac has one (found with the real
# HOME). Tests that need the real merge skip without it.
setup_file() {
  local co
  co="$(bash -c 'source "$1/lib/agentbrew-locate.sh"; agentbrew_locate' _ "$BATS_TEST_DIRNAME/.." 2>/dev/null || true)"
  if [ -n "$co" ] && [ -f "$co/dist/cli.js" ] && command -v node >/dev/null 2>&1; then
    export AGENTBREW_CHECKOUT="$co" NODE_BIN="$(command -v node)"
  fi
}

# The stub agentbrew, never the user's real one.
layers() {
  PATH="$TEST_DIR/bin:$PATH" bash -c 'source "$1/lib/agentfile-layers.sh"; agentfile_optional_layers "$1"' _ "$REPO_ROOT"
}

problems() {
  PATH="$TEST_DIR/bin:$PATH" bash -c 'source "$1/lib/agentfile-layers.sh"; agentfile_local_layer_problems' _ "$REPO_ROOT"
}

# Runs the real apply-time sync script with the stub agentbrew.
run_sync() {
  env -i HOME="$HOME" PATH="${RUN_SYNC_PATH:-$TEST_DIR/bin}:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    CHEZMOI_SOURCE_DIR="$REPO_ROOT" bash "$REPO_ROOT/.chezmoiscripts/run_after_agentbrew-sync.sh"
}

load spaced_home

# A local copy is harmless when the requested skill comes from the catalog.
catalog_layer() {
  local package="$1" lib="$TEST_DIR/repo/lib"
  unset AGENTBREW_DIR DOTFILES_REPOS_DIR AGENTFILE_AGENTBREW_CMD
  mkdir -p "$lib" "$package/dist" "$package/src" "$package/skill-plugins/dev/sample" "$TEST_DIR/skills/sample"
  mv "$TEST_DIR/bin/agentbrew" "$package/dist/cli.js"
  echo 'skills: [{name: sample}]' > "$package/src/catalog.yaml"
  touch "$TEST_DIR/skills/sample/SKILL.md"
  echo 'mcp: []' > "$TEST_DIR/repo/Agentfile.yaml"
  printf 'skills: [sample]\nsources: ["%s/skills"]\n' "$TEST_DIR" > "$TEST_DIR/plugin.yaml"
  cp "$REPO_ROOT/lib/"{agentbrew-locate,agentfile-layers,node-pin,dotfiles-endpoint-paths}.sh "$lib/"
  touch "$lib/plugin-capabilities.sh"
  echo 'plugin_v1_guard() { :; }; plugin_lock_file() { echo /nonexistent; }' > "$lib/plugin.sh"
  echo 'plugin_agentfile_pairs() { printf "sample\t%s/plugin.yaml\n" "$TEST_DIR"; }' > "$lib/plugin-extensions.sh"
  export TEST_DIR DOTFILES_DIR="$TEST_DIR/repo" CHEZMOI_SOURCE_DIR="$TEST_DIR/repo"
}

@test "apply keeps a catalog skill from a linked package without a checkout" {
  catalog_layer "$TEST_DIR/package"
  ln -s "$TEST_DIR/package/dist/cli.js" "$TEST_DIR/bin/agentbrew"
  run_in_spaced_home "$TEST_DIR" env PATH="$TEST_DIR/bin:/usr/bin:/bin" \
    bash "$REPO_ROOT/.chezmoiscripts/run_after_agentbrew-sync.sh"
  [ "$status" -eq 0 ]
  grep -Fxq '# layer: plugin.yaml' "$TEST_DIR/shared accounts/.config/agentbrew/Agentfile.yaml"
}

@test "doctor keeps a catalog skill with a spaced checkout path" {
  catalog_layer "$TEST_DIR/shared accounts/apps/agentbrew"
  export AGENTBREW_CALLS="$TEST_DIR/calls"
  printf '#!/bin/bash\nexec "$@"\n' > "$TEST_DIR/bin/node"
  chmod +x "$TEST_DIR/bin/node"
  run_in_spaced_home "$TEST_DIR" env PATH="$TEST_DIR/bin:/usr/bin:/bin" bash -c '
    check() { :; }; check_advisory() { :; }; audit_warn() { :; }
    source "$1/modules/agentbrew/doctor.sh"
    [ "$_agentbrew_plugin_kept" = "$TEST_DIR/plugin.yaml" ]
  ' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  grep -Fq "agentfile merge $DOTFILES_DIR/Agentfile.yaml $TEST_DIR/plugin.yaml --output" "$AGENTBREW_CALLS"
}

@test "sync uses a local CLI under a spaced home for merge and sync" {
  local base="$TEST_DIR/shared accounts" cli="$TEST_DIR/shared accounts/apps/agentbrew/dist"
  mkdir -p "$cli" "$base/.config/dotfiles"
  mv "$TEST_DIR/bin/agentbrew" "$cli/cli.js"
  printf '#!/bin/bash\nexec "$@"\n' > "$TEST_DIR/bin/node"
  chmod +x "$TEST_DIR/bin/node"
  echo 'skills: []' > "$base/.config/dotfiles/Agentfile.local.yaml"
  run_in_spaced_home "$TEST_DIR" env -u DOTFILES_REPOS_DIR PATH="$TEST_DIR/bin:/usr/bin:/bin" \
    CHEZMOI_SOURCE_DIR="$REPO_ROOT" AGENTBREW_CALLS="$TEST_DIR/calls" \
    bash "$REPO_ROOT/.chezmoiscripts/run_after_agentbrew-sync.sh"
  [ "$status" -eq 0 ]
  grep -Fxq '# layer: Agentfile.local.yaml' "$base/.config/agentbrew/Agentfile.yaml"
  grep -Fq "sync --no-recommended --agentfile $base/.config/agentbrew/Agentfile.yaml" "$TEST_DIR/calls"
}

@test "no local Agentfile: no local layer" {
  run layers
  [ "$status" -eq 0 ]
  [[ "$output" != *"Agentfile.local.yaml"* ]]
}

@test "a local Agentfile is a layer, merged after the owner rules" {
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  run layers
  [ "$status" -eq 0 ]
  [ "$output" = "$LOCAL" ]
  DOTFILES_OWNER_MACHINE=true run layers
  [ "${lines[0]}" = "$REPO_ROOT/config/agentfile-owner-rules.yaml" ]
  [ "${lines[1]}" = "$LOCAL" ]
}

@test "XDG_CONFIG_HOME moves the local Agentfile" {
  export XDG_CONFIG_HOME="$TEST_DIR/xdg"
  mkdir -p "$XDG_CONFIG_HOME/dotfiles"
  printf 'mcp:\n  - figma\n' > "$XDG_CONFIG_HOME/dotfiles/Agentfile.local.yaml"
  run layers
  [ "$output" = "$XDG_CONFIG_HOME/dotfiles/Agentfile.local.yaml" ]
}

@test "dotfiles apply merges the local Agentfile into the global Agentfile" {
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  run run_sync
  echo "$output"
  [ "$status" -eq 0 ]
  global="$HOME/.config/agentbrew/Agentfile.yaml"
  grep -qx '# layer: Agentfile.yaml' "$global"
  grep -qx '# layer: Agentfile.local.yaml' "$global"
  grep -qx '  - figma' "$global"
  # The shared Agentfile stays the same.
  ! grep -q 'figma$' <(grep -v '^ *#' "$REPO_ROOT/Agentfile.yaml")
}

stub_agentbrew_model_sync() {
  cat > "$TEST_DIR/bin/agentbrew" <<'STUB'
#!/bin/bash
set -eu
case "$1 $2" in
  'agentfile merge')
    if [ "$3" = --help ]; then
      echo 'Usage: agentbrew agentfile merge <agentfiles...>'
      exit 0
    fi
    shift 2
    model=''
    while [ "$1" != --output ]; do
      value="$(yq -r '.defaultModel // ""' "$1")"
      [ -z "$value" ] || model="$value"
      shift
    done
    mkdir -p "$(dirname "$2")"
    printf 'defaultModel: %s\n' "$model" > "$2"
    ;;
  'sync --no-recommended')
    [ "$3" = --agentfile ]
    model="$(yq -r '.defaultModel' "$4")"
    mkdir -p "$HOME/.claude"
    printf '{"model":"%s"}\n' "$model" > "$HOME/.claude/settings.json"
    printf 'defaultModel: %s\n' "$model" > "$HOME/.config/agentbrew/state.yaml"
    ;;
esac
STUB
  fixture_model=fixture-claude-model
}

assert_fixture_model() {
  local global settings state value reverted=0
  global="$(yq -r '.defaultModel' "$HOME/.config/agentbrew/Agentfile.yaml")"
  settings="$(yq -r '.model' "$HOME/.claude/settings.json")"
  state="$(yq -r '.defaultModel' "$HOME/.config/agentbrew/state.yaml")"
  for value in "$global" "$settings" "$state"; do
    if [ "$value" != "$fixture_model" ]; then reverted=$((reverted + 1)); fi
  done
  printf 'Reverted model values: %s of 3\n' "$reverted" >&3
  [ "$reverted" -eq 0 ]
}

@test "agentbrew resync repairs downstream drift when the global Agentfile already matches (#1429)" {
  stub_agentbrew_model_sync
  mkdir -p "$HOME/.config/agentbrew" "$HOME/.claude"
  printf 'defaultModel: %s\n' "$fixture_model" > "$HOME/.config/agentbrew/Agentfile.yaml"
  printf 'defaultModel: stale-model\n' > "$HOME/.config/agentbrew/state.yaml"
  printf '{"model":"stale-model"}\n' > "$HOME/.claude/settings.json"
  run env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    DOTFILES_CLAUDE_MODEL="$fixture_model" bash -c 'cd "$1" && bash bin/dotfiles-agentfile-resync' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  lock="$HOME/.local/state/dotfiles/agentbrew-sync-fix.lock"
  for _ in $(seq 50); do [ -d "$lock" ] || break; sleep 0.1; done
  [ ! -d "$lock" ]
  assert_fixture_model
}

@test "repeat resync leaves the model unset without a machine choice" {
  stub_agentbrew_model_sync
  local base_model
  base_model="$(yq -r .defaultModel "$REPO_ROOT/Agentfile.yaml")"
  mkdir -p "$HOME/.config/agentbrew" "$HOME/.claude"
  printf 'defaultModel: %s\n' "$base_model" > "$HOME/.config/agentbrew/Agentfile.yaml"
  printf '{}\n' > "$HOME/.config/agentbrew/state.yaml"
  printf '{}\n' > "$HOME/.claude/settings.json"
  run env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    bash -c 'cd "$1" && bash bin/dotfiles-agentfile-resync' _ "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.local/state/dotfiles/agentbrew-sync-fix.lock" ]
  [ ! -e "$HOME/.local/share/dotfiles/logs/agentbrew-sync-fix.log" ]
  [ "$(yq -r .defaultModel "$HOME/.config/agentbrew/Agentfile.yaml")" = "$base_model" ]
  [ "$(yq -r .defaultModel "$HOME/.config/agentbrew/state.yaml")" = null ]
  [ "$(yq -r .model "$HOME/.claude/settings.json")" = null ]
}

@test "the last-apply fingerprint changes when the local Agentfile changes" {
  repo="$TEST_DIR/repo"
  git init -q "$repo"
  git -C "$repo" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null commit -q --allow-empty -m init
  fp() { bash -c 'source "$1/lib/apply-state.sh"; apply_state_fingerprint "$2"' _ "$REPO_ROOT" "$repo"; }
  before="$(fp)"
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  with_local="$(fp)"
  [ "$before" != "$with_local" ]
  printf 'mcp:\n  - figma\n  - other\n' > "$LOCAL"
  [ "$(fp)" != "$with_local" ]
}

@test "apply-state and agentfile-layers name the same local Agentfile path" {
  export XDG_CONFIG_HOME="$TEST_DIR/xdg"
  path="$(bash -c 'source "$1/lib/agentfile-layers.sh"; agentfile_local_layer_path' _ "$REPO_ROOT")"
  [ "$path" = "$XDG_CONFIG_HOME/dotfiles/Agentfile.local.yaml" ]
  grep -qF '${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/Agentfile.local.yaml' "$REPO_ROOT/lib/apply-state.sh"
}

@test "docs name the local Agentfile" {
  grep -q 'Agentfile.local.yaml' "$REPO_ROOT/docs/agentbrew-setup.md"
  grep -q 'Agentfile.local.yaml' "$REPO_ROOT/Agentfile.yaml"
}

# ── Hardening (review of #278) ─────────────────────────────────────────

# The local-layer doctor check: prints its description, then PASS or FAIL.
doctor_local_check() {
  PATH="${DOCTOR_PATH:-$TEST_DIR/bin}:/usr/bin:/bin" bash -c 'DOTFILES_DIR="$1"
    check() { [ "$1" = agentbrew.local_agentfile_valid ] || return 0; echo "$2"; if eval "$3" >/dev/null 2>&1; then echo PASS; else echo FAIL; fi; }
    check_advisory() { :; }; audit_warn() { :; }
    source "$1/modules/agentbrew/doctor.sh"' _ "$REPO_ROOT"
}

# real_agentbrew: a bin folder whose agentbrew runs the real merge and
# stubs every other command (no real sync). Skips without a checkout.
real_agentbrew() {
  [ -n "${AGENTBREW_CHECKOUT:-}" ] || skip "no agentbrew checkout on this Mac"
  mkdir -p "$TEST_DIR/realbin"
  cat > "$TEST_DIR/realbin/agentbrew" <<STUB
#!/bin/bash
[ "\$1 \$2" = "agentfile merge" ] || exit 0
exec "$NODE_BIN" "$AGENTBREW_CHECKOUT/dist/cli.js" "\$@"
STUB
  chmod +x "$TEST_DIR/realbin/agentbrew"
  export RUN_SYNC_PATH="$TEST_DIR/realbin:$TEST_DIR/bin"
}

write_local_with_hook() {
  cat > "$LOCAL" <<'YAML'
mcp:
  - figma
hooks:
  - event: PreToolUse
    matcher: Bash
    command: "~/bin/log-bash.sh"
YAML
}

@test "a hook in the local Agentfile cannot drop a shared hook (real agentbrew merge)" {
  [ -n "${AGENTBREW_CHECKOUT:-}" ] || skip "no agentbrew checkout on this Mac"
  write_local_with_hook
  out="$(layers 2>"$TEST_DIR/warn")"
  args=("$REPO_ROOT/Agentfile.yaml")
  while IFS= read -r l; do [ -n "$l" ] && args+=("$l"); done <<< "$out"
  node "$AGENTBREW_CHECKOUT/dist/cli.js" agentfile merge "${args[@]}" --output "$TEST_DIR/merged.yaml" >/dev/null
  cat "$TEST_DIR/warn"
  grep -q 'block-dangerous-git.sh' "$TEST_DIR/merged.yaml"
  base_bash="$(yq '[.hooks[] | select(.matcher == "Bash")] | length' "$REPO_ROOT/Agentfile.yaml")"
  [ "$(yq '[.hooks[] | select(.matcher == "Bash")] | length' "$TEST_DIR/merged.yaml")" = "$base_bash" ]
  ! grep -q 'log-bash.sh' "$TEST_DIR/merged.yaml" || false
  grep -q 'hooks:' "$TEST_DIR/warn"
}

@test "apply skips a local Agentfile with hooks, says why, and syncs the rest" {
  write_local_with_hook
  run run_sync
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping $LOCAL"* ]]
  [[ "$output" == *"hooks:"* ]]
  global="$HOME/.config/agentbrew/Agentfile.yaml"
  grep -qx '# layer: Agentfile.yaml' "$global"
  ! grep -qx '# layer: Agentfile.local.yaml' "$global"
}

@test "a malformed local Agentfile is skipped with its parse error, and the rest syncs" {
  printf 'mcp: [figma\n' > "$LOCAL"
  run run_sync
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping $LOCAL"* ]]
  [[ "$output" == *"did not find expected"* ]]
  [[ "$output" == *"agentbrew synced"* ]]
  global="$HOME/.config/agentbrew/Agentfile.yaml"
  grep -qx '# layer: Agentfile.yaml' "$global"
  ! grep -qx '# layer: Agentfile.local.yaml' "$global"
}

@test "mcp: written as a string is reported, not silently ignored" {
  printf 'mcp: figma\n' > "$LOCAL"
  run run_sync
  echo "$output"
  [[ "$output" == *"mcp: must be a list"* ]]
}

@test "doctor: the local Agentfile check fails on hooks, bad YAML, or a non-list mcp" {
  run doctor_local_check
  [[ "$output" == *PASS* ]]
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  run doctor_local_check
  [[ "$output" == *PASS* ]]
  write_local_with_hook
  run doctor_local_check
  echo "$output"
  [[ "$output" == *FAIL* ]]
  [[ "$output" == *"hooks:"* ]]
  printf 'mcp: [figma\n' > "$LOCAL"
  run doctor_local_check
  [[ "$output" == *FAIL* ]]
  printf 'mcp: figma\n' > "$LOCAL"
  run doctor_local_check
  [[ "$output" == *FAIL* ]]
}

@test "the manual sync in the README runs the one script that builds every layer" {
  ! grep -q 'agentbrew agentfile merge ~/apps/dotfiles/Agentfile.yaml --output' "$REPO_ROOT/README.md" || false
  grep -q 'run_after_agentbrew-sync.sh' "$REPO_ROOT/README.md"
  ! grep -q 'later[^.]*layer adds entries' "$REPO_ROOT/docs/agentbrew-setup.md"
}

@test "doctor: an unused Agentfile key is reported without failing the check" {
  printf 'notAKey: []\n' > "$LOCAL"
  run doctor_local_check
  [[ "$output" == *'notAKey'* ]]
  [[ "$output" == *PASS* ]]
  [[ "$output" != *FAIL* ]]
}

@test "aiderReadSkills is a known key; an unknown key beside it still warns (#1382)" {
  printf 'aiderReadSkills:\n  - handoff\n  - analyze\nnotAKey: 1\n' > "$LOCAL"
  run problems
  echo "$output"
  [[ "$output" != *"aiderReadSkills"* ]]
  [ "$(grep -c '^warning: ' <<< "$output")" -eq 1 ]
  [[ "$output" == *"warning: notAKey:"* ]]
}

@test "aiderReadSkills: written as a string is reported" {
  printf 'aiderReadSkills: handoff\n' > "$LOCAL"
  run problems
  echo "$output"
  [[ "$output" == *"aiderReadSkills: must be a list"* ]]
}

@test "skillsOff, skillDirectories, workSteps, jira_project are known keys (#1575)" {
  printf '%s\n' 'skillsOff: {handoff: unused}' 'skillDirectories: [/tmp/x]' 'workSteps: [/one]' \
    'jira_project: PROJ' 'notAKey: 1' > "$LOCAL"
  run problems
  echo "$output"
  [ "$(grep -cE '^(warning|error): ' <<< "$output")" -eq 1 ]
  [[ "$output" == *"warning: notAKey:"* ]]
}

@test "skillsOff: a list of names and a bare key are accepted" {
  for yaml in 'skillsOff: [handoff, analyze]' 'skillsOff:'; do
    printf '%s\n' "$yaml" > "$LOCAL"
    run problems
    echo "$yaml: $output"
    [[ "$output" != *"skillsOff"* ]]
  done
}

@test "skillsOff: a shape agentbrew refuses is an error that names the right shapes" {
  for yaml in 'skillsOff: handoff' 'skillsOff: [handoff, 1]' 'skillsOff: 42'; do
    printf '%s\n' "$yaml" > "$LOCAL"
    run problems
    echo "$yaml: $output"
    [[ "$output" == *"error: skillsOff: must be a map of skill name to reason, or a list of skill names"* ]]
  done
}

@test "a wrong shape of skillDirectories, workSteps, or jira_project is reported" {
  printf '%s\n' 'skillDirectories: /tmp/x' 'workSteps: /one' 'jira_project: proj' > "$LOCAL"
  run problems
  echo "$output"
  [[ "$output" == *"skillDirectories: must be a list"* ]]
  [[ "$output" == *"workSteps: must be a list"* ]]
  [[ "$output" == *"jira_project: must be a project key"* ]]
}

@test "agentbrew's merge keeps the four keys, and refuses a bad skillsOff (real agentbrew)" {
  [ -n "${AGENTBREW_CHECKOUT:-}" ] || skip "no agentbrew checkout on this Mac"
  printf '%s\n' 'skillsOff: [handoff]' 'skillDirectories: [/tmp/x]' 'workSteps: [/one]' 'jira_project: PROJ' > "$LOCAL"
  node "$AGENTBREW_CHECKOUT/dist/cli.js" agentfile merge "$LOCAL" --output "$TEST_DIR/merged.yaml"
  [ "$(yq 'keys | sort | join(" ")' "$TEST_DIR/merged.yaml")" = "jira_project skillDirectories skillsOff workSteps" ]
  printf 'skillsOff: handoff\n' > "$LOCAL"
  run node "$AGENTBREW_CHECKOUT/dist/cli.js" agentfile merge "$LOCAL" --output "$TEST_DIR/bad.yaml"
  [ "$status" -ne 0 ]
}

@test "the apply skip messages name the local Agentfile" {
  grep -q 'or the local Agentfile changed since the last apply' "$REPO_ROOT/bin/dotfiles"
  grep -q 'or the local Agentfile changed since the last full apply' "$REPO_ROOT/bin/dotfiles-start"
}

@test "duplicate keys, which yq accepts but agentbrew refuses, skip only the local layer (real agentbrew)" {
  real_agentbrew
  printf 'mcp:\n  - figma\nmcp:\n  - other\n' > "$LOCAL"
  run run_sync
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping $LOCAL"* ]]
  [[ "$output" == *"duplicated mapping key"* ]]
  [[ "$output" == *"canonical Agentfile updated"* ]]
  [[ "$output" == *"agentbrew synced"* ]]
  global="$HOME/.config/agentbrew/Agentfile.yaml"
  grep -q 'block-dangerous-git.sh' "$global"
  ! grep -q 'figma' "$global"
}

# A hook that arrives through a YAML merge key (<<: *anchor).
write_local_with_merge_key_hook() {
  cat > "$LOCAL" <<'YAML'
x-base: &b
  hooks:
    - {event: PreToolUse, matcher: Bash, command: "~/bin/log-bash.sh"}
<<: *b
mcp: [figma]
YAML
}

@test "a hook through a YAML merge key is refused too (real agentbrew)" {
  real_agentbrew
  write_local_with_merge_key_hook
  run run_sync
  echo "$output"
  [[ "$output" == *"Skipping $LOCAL"* ]]
  global="$HOME/.config/agentbrew/Agentfile.yaml"
  grep -q 'block-dangerous-git.sh' "$global"
  ! grep -q 'log-bash.sh' "$global"
}

@test "a hook through a YAML merge key is refused when only yq can check" {
  write_local_with_merge_key_hook
  AGENTFILE_AGENTBREW_CMD=false run layers
  [[ "$output" == *"hooks: is not allowed"* ]]
  run bash -c 'source "$1/lib/agentfile-layers.sh"; AGENTFILE_AGENTBREW_CMD=false agentfile_optional_layers "$1" 2>/dev/null' _ "$REPO_ROOT"
  [ -z "$output" ]
}

@test "a second YAML document gets a clear message" {
  printf 'mcp:\n  - figma\n---\n' > "$LOCAL"
  run problems
  echo "$output"
  [[ "$output" == *"more than one YAML document"* ]]
  [[ "$output" != *"not a map"* ]]
}

@test "a local file with only warnings is still merged" {
  printf 'mcp: figma\nskills:\n  - local-skill\n' > "$LOCAL"
  run run_sync
  echo "$output"
  [[ "$output" == *"mcp: must be a list"* ]]
  [[ "$output" != *"Skipping"* ]]
  grep -qx '# layer: Agentfile.local.yaml' "$HOME/.config/agentbrew/Agentfile.yaml"
}

@test "agentbrew alone, without yq, catches a hook through a merge key (real agentbrew)" {
  real_agentbrew
  ! PATH="$TEST_DIR/realbin:/usr/bin:/bin" command -v yq >/dev/null || skip "yq is in /usr/bin"
  write_local_with_merge_key_hook
  run env PATH="$TEST_DIR/realbin:/usr/bin:/bin" AGENTFILE_AGENTBREW_CMD="$TEST_DIR/realbin/agentbrew" \
    bash -c 'source "$1/lib/agentfile-layers.sh"; agentfile_local_layer_problems' _ "$REPO_ROOT"
  echo "$output"
  [[ "$output" == *"hooks: is not allowed"* ]]
  [[ "$output" != *"note:"* ]]
}

@test "with no usable temp folder the local layer is skipped, not trusted" {
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  TMPDIR=/nonexistent/tmp XDG_CACHE_HOME=/nonexistent/cache run layers
  echo "$output"
  [[ "$output" == *"Skipping $LOCAL"* ]]
  [[ "$output" == *"cannot check this file"* ]]
  [ "${lines[${#lines[@]}-1]}" != "$LOCAL" ]
  write_local_with_hook
  TMPDIR=/nonexistent/tmp XDG_CACHE_HOME=/nonexistent/cache run layers
  [[ "$output" == *"Skipping $LOCAL"* ]]
  [ "${lines[${#lines[@]}-1]}" != "$LOCAL" ]
}

@test "the reason shown is agentbrew's Error: line, not its status line" {
  out=$'\033[33m\xe2\x9a\xa1 1 agents \xc2\xb7 1 sync error(s)\033[39m\nError: duplicated mapping key (3:1)'
  run bash -c 'source "$1/lib/agentfile-layers.sh"; _agentfile_error_line "$2"' _ "$REPO_ROOT" "$out"
  [ "$output" = "Error: duplicated mapping key (3:1)" ]
}

@test "doctor: --list mode and an override start no agentbrew" {
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  export AGENTBREW_CALLS="$TEST_DIR/calls"
  : > "$AGENTBREW_CALLS"
  PATH="$TEST_DIR/bin:/usr/bin:/bin" bash -c 'DOTFILES_DIR="$1"; LIST_MODE=true
    check() { :; }; check_advisory() { :; }; audit_warn() { :; }
    source "$1/modules/agentbrew/doctor.sh"' _ "$REPO_ROOT"
  PATH="$TEST_DIR/bin:/usr/bin:/bin" bash -c 'DOTFILES_DIR="$1"
    is_overridden() { [ "$1" = agentbrew.local_agentfile_valid ]; }
    check() { :; }; check_advisory() { :; }; audit_warn() { :; }
    source "$1/modules/agentbrew/doctor.sh"' _ "$REPO_ROOT"
  run grep -c 'agentfile merge' "$AGENTBREW_CALLS"
  [ "$output" = 0 ]
}

@test "doctor: without a merge-capable agentbrew the check says it used yq only" {
  mkdir -p "$TEST_DIR/nomerge"
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/nomerge/agentbrew"
  chmod +x "$TEST_DIR/nomerge/agentbrew"
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  DOCTOR_PATH="$TEST_DIR/nomerge:$TEST_DIR/bin" run doctor_local_check
  echo "$output"
  [[ "$output" == *"checked with yq only"* ]]
  [[ "$output" == *PASS* ]]
}

# A stub agentbrew whose `agentfile merge --help` prints the usage line and
# then much more (as a real agentbrew with a status line and long help can).
long_help_agentbrew() {
  local real="$TEST_DIR/bin/agentbrew.merge"
  mv "$TEST_DIR/bin/agentbrew" "$real"
  cat > "$TEST_DIR/bin/agentbrew" <<STUB
#!/bin/bash
if [ "\$1 \$2 \$3" = "agentfile merge --help" ]; then
  echo "Usage: agentbrew agentfile merge <agentfiles...>"
  yes x | head -c 2000000
  echo
  exit 0
fi
exec "$real" "\$@"
STUB
  chmod +x "$TEST_DIR/bin/agentbrew"
}

@test "a long agentfile merge --help never sends apply to the legacy sync (no SIGPIPE under pipefail)" {
  long_help_agentbrew
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  run run_sync
  [[ "$output" == *"Merging agentbrew Agentfiles"* ]]
  [[ "$output" != *"merge unavailable"* ]]
  grep -qx '# layer: Agentfile.local.yaml' "$HOME/.config/agentbrew/Agentfile.yaml"
}

@test "a long agentfile merge --help still lets agentbrew check the local layer" {
  long_help_agentbrew
  printf 'mcp:\n  - figma\n' > "$LOCAL"
  run bash -c 'set -o pipefail; source "$1/lib/agentfile-layers.sh"; PATH="$2:$PATH" agentfile_local_layer_problems' _ "$REPO_ROOT" "$TEST_DIR/bin"
  echo "$output"
  [[ "$output" != *"checked with yq only"* ]]
  # And agentbrew's own check runs: its merge of a file it cannot read fails.
  printf 'mcp: [figma\n' > "$LOCAL"
  run bash -c 'set -o pipefail; source "$1/lib/agentfile-layers.sh"; PATH="$2:$PATH" agentfile_local_layer_problems' _ "$REPO_ROOT" "$TEST_DIR/bin"
  echo "$output"
  [[ "$output" == *"agentbrew cannot read it"* ]]
}

@test "the error line helper keeps one line even for a long error under pipefail" {
  # 3 MB is more than one argument may hold, so the error goes in a file.
  { echo "Error: bad indentation (4:2)"; yes y | head -c 3000000; echo; echo "last line"; } > "$TEST_DIR/err.txt"
  run bash -c 'set -o pipefail; source "$1/lib/agentfile-layers.sh"; _agentfile_error_line "$(cat "$2")"' _ "$REPO_ROOT" "$TEST_DIR/err.txt"
  [ "$output" = "Error: bad indentation (4:2)" ]
}

# ── Stale Claude model: doctor and resync (#1489) ─────────────────────

# The two model-related agentbrew checks (or the ones named), run as
# `dotfiles doctor --fix` runs them: a failing test command runs its fix.
doctor_fix_model() {
  local checks="${*:-agentbrew.global_agentfile_in_sync agentbrew.claude_model_in_sync}"
  env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    DOTFILES_CLAUDE_MODEL="$fixture_model" bash -c 'DOTFILES_DIR="$1"
      check() {
        [[ " $checks " == *" $1 "* ]] || return 0
        if eval "$3" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; bash -c "$4"; fi
      }
      check_advisory() { :; }; audit_warn() { :; }
      checks="$2"
      source "$1/modules/agentbrew/doctor.sh"' _ "$REPO_ROOT" "$checks"
}

wait_for_resync() {
  local lock="$HOME/.local/state/dotfiles/agentbrew-sync-fix.lock" _
  for _ in $(seq 100); do [ -d "$lock" ] || return 0; sleep 0.1; done
  return 1
}

@test "doctor --fix repairs a stale Claude model when the global Agentfile matches (#1489)" {
  stub_agentbrew_model_sync
  mkdir -p "$HOME/.config/agentbrew" "$HOME/.claude"
  printf 'defaultModel: %s\n' "$fixture_model" > "$HOME/.config/agentbrew/Agentfile.yaml"
  printf 'defaultModel: stale-model\n' > "$HOME/.config/agentbrew/state.yaml"
  printf '{"model":"stale-model"}\n' > "$HOME/.claude/settings.json"
  run doctor_fix_model
  echo "$output"
  [[ "$output" == *"FAIL agentbrew.claude_model_in_sync"* ]]
  wait_for_resync
  assert_fixture_model
  # With a per-agent override the check stays out, so it cannot fight
  # claude.model_default. Only the new check runs: the drift check would
  # rewrite this hand-edited file first.
  printf 'modelOverrides:\n  claude-code: agent-only-model\n' >> "$HOME/.config/agentbrew/Agentfile.yaml"
  run doctor_fix_model agentbrew.claude_model_in_sync
  echo "$output"
  [[ "$output" == *"PASS agentbrew.claude_model_in_sync"* ]]
}

@test "the background sync reads the checkout that was checked, not CHEZMOI_SOURCE_DIR (#1489)" {
  local other="$TEST_DIR/other"
  mkdir -p "$other" "$HOME/.config/agentbrew"
  cp -R "$REPO_ROOT/lib" "$other/lib"
  printf '# other-checkout-marker\nmcp: []\n' > "$other/Agentfile.yaml"
  printf 'mcp: []\n' > "$HOME/.config/agentbrew/Agentfile.yaml"
  export AGENTBREW_CALLS="$TEST_DIR/calls"
  run env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    AGENTBREW_CALLS="$AGENTBREW_CALLS" CHEZMOI_SOURCE_DIR="$other" \
    bash "$REPO_ROOT/bin/dotfiles-agentfile-resync"
  [ "$status" -eq 0 ]
  wait_for_resync
  grep -q '^sync ' "$AGENTBREW_CALLS"
  ! grep -q 'other-checkout-marker' "$HOME/.config/agentbrew/Agentfile.yaml"
}

@test "a repair log that cannot be opened leaves no lock and still syncs (#1489)" {
  mkdir -p "$HOME/.config/agentbrew" "$HOME/.local/share/dotfiles/logs/agentbrew-sync-fix.log"
  printf 'mcp: []\n' > "$HOME/.config/agentbrew/Agentfile.yaml"
  export AGENTBREW_CALLS="$TEST_DIR/calls"
  run env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    AGENTBREW_CALLS="$AGENTBREW_CALLS" bash "$REPO_ROOT/bin/dotfiles-agentfile-resync"
  [ "$status" -eq 0 ]
  wait_for_resync
  grep -q '^sync ' "$AGENTBREW_CALLS"
}

# A stale model and a repair lock that names the process $1.
stale_model_with_lock() {
  lock="$HOME/.local/state/dotfiles/agentbrew-sync-fix.lock"
  mkdir -p "$lock" "$HOME/.config/agentbrew" "$HOME/.claude"
  echo "$1" > "$lock.pid"
  printf 'mcp: []\n' > "$HOME/.config/agentbrew/Agentfile.yaml"
  printf '{"model":"stale-model"}\n' > "$HOME/.claude/settings.json"
}

# The model check as _fix verifies a repair: prints its status and queued text.
verify_model() {
  env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    DOTFILES_CLAUDE_MODEL=fixture-claude-model bash -c 'DOTFILES_DIR="$1"; LIST_MODE=true
      check() { :; }; check_advisory() { :; }; audit_warn() { :; }
      source "$1/modules/agentbrew/doctor.sh"
      DOCTOR_VERIFY_REPAIR=true DOCTOR_VERIFY_QUEUED=""
      _agentbrew_claude_model_check; echo "$? $DOCTOR_VERIFY_QUEUED"' _ "$REPO_ROOT"
}

@test "a repair whose sync is alive is queued, not done (#1489)" {
  sleep 60 3>&- &
  local sync_pid=$!
  stale_model_with_lock "$sync_pid"
  run verify_model
  kill "$sync_pid"
  [ "$output" = "75 queued, the sync has not ended" ]
}

@test "a lock left by a dead sync is not a repair, and the next resync frees it (#1489)" {
  true &
  local dead_pid=$!
  wait "$dead_pid"
  stale_model_with_lock "$dead_pid"
  run verify_model
  [ "$output" = "1 " ]
  export AGENTBREW_CALLS="$TEST_DIR/calls"
  run env -i HOME="$HOME" PATH="$TEST_DIR/bin:/usr/bin:/bin" DOTFILES_OWNER_MACHINE=false \
    AGENTBREW_CALLS="$AGENTBREW_CALLS" DOTFILES_CLAUDE_MODEL=fixture-claude-model \
    bash "$REPO_ROOT/bin/dotfiles-agentfile-resync"
  [ "$status" -eq 0 ]
  wait_for_resync
  grep -q '^sync ' "$AGENTBREW_CALLS"
}

@test "without yq the model check warns instead of passing (#1489)" {
  # Linux has yq in /usr/bin, so the lookup itself says it is missing.
  run env -i HOME="$HOME" PATH="/usr/bin:/bin" bash -c 'DOTFILES_DIR="$1"; LIST_MODE=true
    command() { [ "$1 $2" != "-v yq" ] || return 1; builtin command "$@"; }
    check() { [ "$1" != agentbrew.claude_model_in_sync ] || echo CHECK; }
    check_advisory() { [ "$1" != agentbrew.claude_model_in_sync ] || echo "WARN $2"; }
    audit_warn() { :; }
    source "$1/modules/agentbrew/doctor.sh"' _ "$REPO_ROOT"
  [[ "$output" == *"WARN Claude model choice not checked"* ]]
  [[ "$output" != *CHECK* ]]
}
