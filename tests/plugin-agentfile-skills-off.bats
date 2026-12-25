#!/usr/bin/env bats
# A company plugin's Agentfile may not turn off a shared skill with
# skillsOff: (#1576). tests/plugin-agentfile-hooks.bats needs an agentbrew
# checkout and skips without one, as on hosted CI. These cases use a stand-in
# `agentfile merge` (a yq deep merge that first writes each skillsOff: as a map
# of name to text, as agentbrew does), so both the merge path and the no-merge
# path always run.

load test_helper

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup() {
  grep -q mikefarah <<< "$(yq --version 2>&1)" || skip "mikefarah yq is not installed"
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  cat > "$TEST_DIR/agentbrew" <<'STUB'
#!/bin/bash
[ "${3:-}" = "--help" ] && { echo "Usage: agentbrew agentfile merge <agentfiles...>"; exit 0; }
shift 2
files=()
while [ "$#" -gt 0 ]; do
  case "$1" in --output) out="$2"; shift 2 ;; *) files+=("$1"); shift ;; esac
done
maps=()
for f in "${files[@]}"; do
  yq '(.skillsOff | select(tag == "!!seq")) |= ([.[] | {"key": ., "value": ""}] | from_entries) |
    (.skillsOff | select(tag == "!!set")) tag = "!!map" |
    (.skillsOff | select(tag == "!!map") | .[]) |= "no reason given"' "$f" > "$out.${#maps[@]}"
  maps+=("$out.${#maps[@]}")
done
yq ea '. as $f ireduce ({}; . *+ $f)' "${maps[@]}" > "$out"
rm -f "${maps[@]}"
STUB
  chmod +x "$TEST_DIR/agentbrew"
  printf 'mcp:\n  - playwright\n' > "$TEST_DIR/base.yaml"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# layers <name> <Agentfile yaml> [<name> <yaml>...]: agentfile_plugin_layers
# over base.yaml with those plugins, in order. MERGE=false takes the no-merge
# path. Prints the kept files and why the others were skipped.
layers() {
  local pairs=""
  while [ "$#" -gt 1 ]; do
    printf '%s\n' "$2" > "$TEST_DIR/$1.yaml"
    pairs+="$1"$'\t'"$TEST_DIR/$1.yaml"$'\n'
    shift 2
  done
  printf '%s' "$pairs" | AGENTFILE_AGENTBREW_CMD="${MERGE:-$TEST_DIR/agentbrew}" \
    bash -c 'source "$1/lib/agentfile-layers.sh"; agentfile_plugin_layers "$2"' _ "$REPO_ROOT" "$TEST_DIR/base.yaml"
}

@test "a plugin skillsOff name is skipped and named, with and without agentfile merge" {
  for MERGE in "$TEST_DIR/agentbrew" false; do
    for yaml in 'skillsOff: {handoff: unused}' 'skillsOff: [handoff]' 'skillsOff: !!set {handoff: null}'; do
      run layers acme "$yaml"
      echo "$MERGE $yaml: $output"
      [[ "$output" == *"Skipping the Agentfile of plugin acme"* ]]
      [[ "$output" == *"its skillsOff: turns off skills the shared layer keeps on: handoff"* ]]
      [ "$(grep -cx "$TEST_DIR/acme.yaml" <<< "$output")" = 0 ]
    done
  done
}

@test "a plugin skillsOff that yq cannot read (.nan, .inf) is skipped, with and without agentfile merge" {
  for yaml in 'skillsOff: {handoff: .nan}' 'skillsOff: {handoff: .inf}'; do
    run layers acme "$yaml"
    echo "merge $yaml: $output"
    [[ "$output" == *"Skipping the Agentfile of plugin acme"* ]]
    [[ "$output" == *"keeps on: handoff"* ]]
    MERGE=false run layers acme "$yaml"
    echo "no merge $yaml: $output"
    [[ "$output" == *"Skipping the Agentfile of plugin acme"* ]]
    [[ "$output" == *"its skillsOff: cannot be read"* ]]
    [ "$(grep -cx "$TEST_DIR/acme.yaml" <<< "$output")" = 0 ]
  done
}

@test "a plugin without skillsOff is kept, with and without agentfile merge" {
  for MERGE in "$TEST_DIR/agentbrew" false; do
    for yaml in 'mcp: [figma]' 'skillsOff:' 'skillsOff: {}'; do
      run layers acme "$yaml"
      echo "$MERGE $yaml: $output"
      [ "$output" = "$TEST_DIR/acme.yaml" ]
    done
  done
}

@test "a skillsOff name the shared layer already has is not a new one, in any letter case" {
  printf 'skillsOff: {handoff: unused}\n' >> "$TEST_DIR/base.yaml"
  for MERGE in "$TEST_DIR/agentbrew" false; do
    run layers acme 'skillsOff: {Handoff: also unused}' beta 'skillsOff: {handoff: x, analyze: y}'
    echo "$MERGE: $output"
    [[ "$output" != *"plugin acme"* ]]
    [[ "$output" == *"Skipping the Agentfile of plugin beta"* ]]
    [[ "$output" == *"keeps on: analyze"* ]]
    [ "${lines[0]}" = "$TEST_DIR/acme.yaml" ]
  done
}
