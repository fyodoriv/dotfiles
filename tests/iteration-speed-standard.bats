#!/usr/bin/env bats
# The iteration-speed rule has one owner: agentbrew templates/AGENTS.md
# ("Fast, safe iterations"), deployed to every agent. The dotfiles Agentfile
# must not repeat it (agentbrew docs/rule-ownership.md).

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  command -v yq >/dev/null 2>&1 || skip "yq is not installed"
  RULES="$(yq -r '.rules' "$ROOT/Agentfile.yaml")"
}

@test "the base Agentfile leaves the iteration-speed rule to its agentbrew owner" {
  [[ "$RULES" != *"During each iteration"* ]]
  [[ "$RULES" != *"measure recurring slow steps"* ]]
}

@test "the base Agentfile still requires the heavy-run queue for slow checks" {
  [[ "$RULES" == *"heavy-run <command>"* ]]
  [[ "$RULES" == *"Keep required local-only checks queued"* ]]
}
