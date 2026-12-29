#!/usr/bin/env bats
# Functional tests for modules/agentbrew/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  mkdir -p "$TEST_HOME/.config/agentbrew"
  mkdir -p "$TEST_DOTFILES/lib"
  cp "$BATS_TEST_DIRNAME/../lib/agentbrew-memory-readiness.sh" \
    "$TEST_DOTFILES/lib/agentbrew-memory-readiness.sh"
  cp "$BATS_TEST_DIRNAME/../lib/node-pin.sh" "$TEST_DOTFILES/lib/node-pin.sh"
  [ -f "$BATS_TEST_DIRNAME/../lib/agentfile-layers.sh" ] \
    && cp "$BATS_TEST_DIRNAME/../lib/agentfile-layers.sh" "$TEST_DOTFILES/lib/agentfile-layers.sh"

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
  warn_count=0

  pass()    { pass_count=$((pass_count + 1)); }
  fail()    { fail_count=$((fail_count + 1)); }
  fixed()   { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  audit_warn() { warn_count=$((warn_count + 1)); }
  check_not_checked() { skip_count=$((skip_count + 1)); }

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

  check_advisory() {
    local id="$1" desc="$2" test_cmd="$3"
    if $LIST_MODE; then return; fi
    if is_overridden "$id"; then skipped "$desc"; return; fi
    if eval "$test_cmd" >/dev/null 2>&1; then
      pass "$desc"
    else
      audit_warn "$desc"
    fi
  }

  # Mock agentbrew as available
  mkdir -p "$TEST_DIR/bin"
  echo '#!/bin/bash' > "$TEST_DIR/bin/agentbrew"
  chmod +x "$TEST_DIR/bin/agentbrew"
  export PATH="$TEST_DIR/bin:$PATH"

  # These tests focus on the 4 original file/CLI checks. The env-var and
  # npm-leftover checks added later are orthogonal — override them out of
  # these tests so the pass/fail counts stay meaningful.
  cat >> "$OVERRIDES_FILE" << EOF
agentbrew.env_slack_bot_token
agentbrew.env_slack_user_token
agentbrew.env_jira_url
agentbrew.env_jira_username
agentbrew.env_jenkins_url
agentbrew.env_jenkins_user
agentbrew.env_jenkins_api_token
agentbrew.claude_no_npm_leftover
agentbrew.mcp_servers_ready
agentbrew.global_agentfile_in_sync
agentbrew.claude_model_in_sync
agentbrew.local_agentfile_valid
agentbrew.plugin_agentfile_shared
agentbrew.plugin_rule_headings
agentbrew.hooks_enforcing
agentbrew.memory_service_singleton
agentbrew.memory_launchagent_identity
agentbrew.launchagent_node_pinned
agentbrew.path_hook_coverage
agentbrew.installed_agents_synced
EOF
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "agentbrew: passes when all files and CLI exist" {
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$pass_count" -eq 4 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: fails when Agentfile.yaml and state missing" {
  rm -f "$TEST_HOME/.config/agentbrew/state.yaml"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -ge 2 ]
}

@test "agentbrew: fails when no executable is on PATH" {
  rm -f "$TEST_DIR/bin/agentbrew"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "agentbrew: overrides skip checks" {
  echo "agentbrew.cli_available" >> "$OVERRIDES_FILE"
  echo "agentbrew.agentfile_exists" >> "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$skip_count" -ge 2 ]
}

@test "agentbrew: global Agentfile without .yaml extension passes" {
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  # Use Agentfile without .yaml extension
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$pass_count" -eq 4 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: Jenkins env checks only run when Jenkins MCP is registered" {
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: context7
    command: npx
    args: []
    env: {}
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  sed -i.bak '/agentbrew.env_jenkins_/d' "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: Jira env checks only run when atlassian MCP is registered" {
  unset JIRA_URL JIRA_USERNAME JIRA_API_TOKEN
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: context7
    command: npx
    args: []
    env: {}
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  sed -i.bak '/agentbrew.env_jira_/d' "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: registered GitHub and Atlassian servers need no shell tokens" {
  unset GITHUB_TOKEN JIRA_API_TOKEN JIRA_PERSONAL_TOKEN
  export JIRA_URL=https://jira.example.com JIRA_USERNAME=fixture
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: github
    command: dotfiles-mcp-launch
  - name: atlassian
    command: dotfiles-mcp-launch
EOF
  sed -i.bak '/agentbrew.env_jira_/d' "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: Jira env checks fail when atlassian MCP is registered without env" {
  unset JIRA_URL JIRA_USERNAME JIRA_API_TOKEN
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: atlassian
    command: uvx
    args: []
    env:
      JIRA_URL: \${JIRA_URL}
      JIRA_USERNAME: \${JIRA_USERNAME}
      JIRA_API_TOKEN: \${JIRA_API_TOKEN}
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  sed -i.bak '/agentbrew.env_jira_/d' "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -eq 2 ]
}

@test "agentbrew: Jenkins env checks fail when Jenkins MCP is registered without env" {
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: jenkins
    command: npx
    args: []
    env:
      JENKINS_URL: \${JENKINS_URL}
      JENKINS_USER: \${JENKINS_USER}
      JENKINS_API_TOKEN: \${JENKINS_API_TOKEN}
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  sed -i.bak '/agentbrew.env_jenkins_/d' "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$fail_count" -eq 3 ]
}

@test "agentbrew: state missing but Agentfile present fails only initialized check" {
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  rm -f "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$pass_count" -ge 2 ]
  [ "$fail_count" -ge 1 ]
}

@test "agentbrew: global Agentfile drift check fails when canonical merge differs" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"

  echo "mcp: [context7]" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: [stale]" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
if [ "$1" = "agentfile" ] && [ "$2" = "merge" ]; then
  if [ "$3" = "--help" ]; then
    echo "Usage: agentbrew agentfile merge [options] <agentfiles...>"
    exit 0
  fi
  output=""
  previous=""
  for arg in "$@"; do
    if [ "$previous" = "--output" ]; then
      output="$arg"
      break
    fi
    previous="$arg"
  done
  echo "mcp: [context7, acme-internal-mcp]" > "$output"
fi
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 1 ]
}

@test "agentbrew: --fix rewrites a drifted global Agentfile from the merge (#299)" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"
  echo "mcp: [context7]" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: [stale]" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
echo "$*" >> "$(dirname "$0")/agentbrew.log"
if [ "$1" = "agentfile" ] && [ "$2" = "merge" ]; then
  [ "$3" = "--help" ] && { echo "Usage: agentbrew agentfile merge [options] <agentfiles...>"; exit 0; }
  previous=""
  for arg in "$@"; do [ "$previous" = "--output" ] && out="$arg"; previous="$arg"; done
  echo "mcp: [context7]" > "$out"
fi
exit 0
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
  # The real doctor runs a fix in a fresh bash (bin/dotfiles-doctor _fix), so
  # take the fix command from the check and run it that way.
  fix_cmd=""
  check() { [ "$1" = agentbrew.global_agentfile_in_sync ] && fix_cmd="$4"; return 0; }
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ -n "$fix_cmd" ]
  mkdir -p "$TEST_DOTFILES/bin" "$TEST_DOTFILES/modules/agentbrew"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-agentfile-resync" "$TEST_DOTFILES/bin/"
  cp "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh" "$TEST_DOTFILES/modules/agentbrew/"
  # The apply-time sync script, as a stub that logs its run.
  mkdir -p "$TEST_DOTFILES/.chezmoiscripts"
  printf '#!/bin/bash\necho sync-script >> "%s/bin/agentbrew.log"\n' "$TEST_DIR" > "$TEST_DOTFILES/.chezmoiscripts/run_after_agentbrew-sync.sh"
  run env PATH="$TEST_DIR/bin:$PATH" HOME="$TEST_HOME" DOTFILES_DIR="$TEST_DOTFILES" bash -c "$fix_cmd"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_HOME/.config/agentbrew/Agentfile.yaml")" = "mcp: [context7]" ]
  # The apply-time sync script then runs in the background, and frees its lock.
  for _ in $(seq 50); do grep -q '^sync-script' "$TEST_DIR/bin/agentbrew.log" 2>/dev/null && break; sleep 0.1; done
  grep -q '^sync-script' "$TEST_DIR/bin/agentbrew.log"
  for _ in $(seq 50); do [ -e "$TEST_HOME/.local/state/dotfiles/agentbrew-sync-fix.lock" ] || break; sleep 0.1; done
  [ ! -e "$TEST_HOME/.local/state/dotfiles/agentbrew-sync-fix.lock" ]
}

@test "agentbrew: global Agentfile drift check passes when canonical merge matches" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"

  echo "mcp: [context7]" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: [context7]" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
if [ "$1" = "agentfile" ] && [ "$2" = "merge" ]; then
  if [ "$3" = "--help" ]; then
    echo "Usage: agentbrew agentfile merge [options] <agentfiles...>"
    exit 0
  fi
  output=""
  previous=""
  for arg in "$@"; do
    if [ "$previous" = "--output" ]; then
      output="$arg"
      break
    fi
    previous="$arg"
  done
  echo "mcp: [context7]" > "$output"
fi
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -ge 1 ]
}

@test "agentbrew: global Agentfile drift check includes the owner-rules Agentfile on an owner machine" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"

  echo "mcp: [context7]" > "$TEST_DOTFILES/Agentfile.yaml"
  mkdir -p "$TEST_DOTFILES/config"
  echo "rules: [owner]" > "$TEST_DOTFILES/config/agentfile-owner-rules.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  # The sync script merged both inputs; the mock merge records their names.
  echo "Agentfile.yaml agentfile-owner-rules.yaml" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
if [ "$1" = "agentfile" ] && [ "$2" = "merge" ]; then
  if [ "$3" = "--help" ]; then
    echo "Usage: agentbrew agentfile merge [options] <agentfiles...>"
    exit 0
  fi
  shift 2
  inputs=()
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "--output" ]; then output="$2"; shift 2; continue; fi
    inputs+=("$(basename "$1")")
    shift
  done
  echo "${inputs[*]}" > "$output"
fi
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  DOTFILES_OWNER_MACHINE=true \
    source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -ge 1 ]
}

# Mock merge that records the basenames of its inputs, in order.
_mock_merge_records_inputs() {
  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
if [ "$1" = "agentfile" ] && [ "$2" = "merge" ]; then
  if [ "$3" = "--help" ]; then
    echo "Usage: agentbrew agentfile merge [options] <agentfiles...>"
    exit 0
  fi
  shift 2
  inputs=()
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "--output" ]; then output="$2"; shift 2; continue; fi
    inputs+=("$(basename "$1")")
    shift
  done
  echo "${inputs[*]}" > "$output"
fi
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
}

@test "agentbrew: global Agentfile drift check includes this Mac's local Agentfile (#259)" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"
  unset XDG_CONFIG_HOME

  echo "mcp: [playwright]" > "$TEST_DOTFILES/Agentfile.yaml"
  mkdir -p "$TEST_HOME/.config/dotfiles"
  echo "mcp: [figma]" > "$TEST_HOME/.config/dotfiles/Agentfile.local.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  # The sync script merged both inputs; the mock merge records their names.
  echo "Agentfile.yaml Agentfile.local.yaml" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  _mock_merge_records_inputs

  DOTFILES_OWNER_MACHINE=false \
    source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -ge 1 ]
}

@test "agentbrew: drift check fails when the local Agentfile is new and apply has not run" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"
  unset XDG_CONFIG_HOME

  echo "mcp: [playwright]" > "$TEST_DOTFILES/Agentfile.yaml"
  mkdir -p "$TEST_HOME/.config/dotfiles"
  echo "mcp: [figma]" > "$TEST_HOME/.config/dotfiles/Agentfile.local.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "Agentfile.yaml" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  _mock_merge_records_inputs

  DOTFILES_OWNER_MACHINE=false \
    source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 1 ]
}

@test "agentbrew: sync script and doctor share one Agentfile layer helper" {
  grep -q 'agentfile_optional_layers' "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_agentbrew-sync.sh"
  grep -q 'agentfile_optional_layers' "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
}

@test "agentbrew: global Agentfile drift check skips when CLI lacks agentfile merge" {
  grep -v '^agentbrew.global_agentfile_in_sync$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"

  echo "mcp: [context7]" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: [stale]" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
if [ "$1" = "agentfile" ] && [ "$2" = "merge" ] && [ "$3" = "--help" ]; then
  echo "Usage: agentbrew [options] [command]"
fi
exit 0
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory daemon check skips when AI tools are disabled" {
  chezmoi() { echo "false"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 0 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory daemon check skips when MCP is not registered" {
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: context7
    command: npx
    args: []
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 0 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory daemon warns when registered but endpoint is unavailable" {
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/agentbrew" << 'EOF'
#!/bin/bash
exit 1
EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 1 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory daemon passes the full MCP discovery probe" {
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/agentbrew" << 'EOF'
#!/bin/bash
if [ "$*" = "memory doctor --ready" ]; then
  exit 0
fi
exit 0
EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 0 ]
  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -eq 5 ]
}

@test "agentbrew: memory daemon warns when the full discovery gate returns empty or unhealthy" {
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/agentbrew" << 'EOF'
#!/bin/bash
[ "$*" = "memory doctor --ready" ] && exit 1
exit 0
EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 1 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory LaunchAgent identity passes for the canonical path and HOME" {
  sed -i.bak '/agentbrew.memory_launchagent_identity/d' "$OVERRIDES_FILE"
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/agentbrew" << EOF
#!/bin/bash
case "\$*" in
  "memory doctor --ready") exit 0 ;;
  "memory status --json")
    printf '%s\n' '{"launchAgentIdentity":{"loaded":true,"path":"'"$TEST_HOME"'/Library/LaunchAgents/com.agentbrew.mcp-memory.plist","home":"'"$TEST_HOME"'","canonical":true}}'
    ;;
esac
EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory LaunchAgent identity fails for a temporary HOME job" {
  sed -i.bak '/agentbrew.memory_launchagent_identity/d' "$OVERRIDES_FILE"
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/agentbrew" << 'EOF'
#!/bin/bash
case "$*" in
  "memory doctor --ready") exit 0 ;;
  "memory status --json")
    printf '%s\n' '{"launchAgentIdentity":{"loaded":true,"path":"/tmp/home/Library/LaunchAgents/com.agentbrew.mcp-memory.plist","home":"/tmp/home","canonical":false}}'
    ;;
esac
EOF
  chmod +x "$TEST_DIR/bin/agentbrew"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -ge 1 ]
}

@test "agentbrew: memory singleton check passes with one server process" {
  sed -i.bak '/agentbrew.memory_service_singleton/d' "$OVERRIDES_FILE"
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/curl" << 'EOF'
#!/bin/bash
exit 0
EOF
  cat > "$TEST_DIR/bin/ps" << 'EOF'
#!/bin/bash
echo "/tmp/python /tmp/memory server --streamable-http --sse-port 18765"
EOF
  chmod +x "$TEST_DIR/bin/curl" "$TEST_DIR/bin/ps"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 0 ]
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: memory singleton check warns on a duplicate stdio server" {
  sed -i.bak '/agentbrew.memory_service_singleton/d' "$OVERRIDES_FILE"
  chezmoi() { echo "true"; }
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" << EOF
mcpServers:
  - name: memory
    url: http://127.0.0.1:18765/mcp
EOF
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  cat > "$TEST_DIR/bin/curl" << 'EOF'
#!/bin/bash
exit 0
EOF
  cat > "$TEST_DIR/bin/ps" << 'EOF'
#!/bin/bash
echo "/tmp/python /tmp/memory server --streamable-http --sse-port 18765"
echo "/tmp/python /tmp/memory server"
EOF
  chmod +x "$TEST_DIR/bin/curl" "$TEST_DIR/bin/ps"
  PATH="$TEST_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$warn_count" -eq 1 ]
  [ "$fail_count" -eq 0 ]
}

# ── Generic mcp_servers_ready check ─────────────────────

@test "agentbrew: mcp_servers_ready passes when agentbrew status reports zero env-vars drift" {
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  # Mock agentbrew status --json to return zero drift
  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
case "$1 $2" in
  "status --json")
    echo '{"agents":45,"mcpServers":5,"drift":[]}'
    ;;
  *) ;;
esac
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  # Run only this one check
  sed -i.bak '/agentbrew.mcp_servers_ready/d' "$OVERRIDES_FILE"
  for c in cli_available agentfile_exists initialized global_agentfile; do
    echo "agentbrew.$c" >> "$OVERRIDES_FILE"
  done

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -ge 1 ]
}

@test "agentbrew: mcp_servers_ready fails when agentbrew reports mcp-env-vars drift (regression)" {
  # Regression: pre-fix, jira-mcp got silently filtered out for Devin because
  # JIRA_EMAIL only lived in macOS Keychain (not env). agentbrew sync still
  # succeeded, but invoking jira-mcp from Devin returned
  # "Server 'jira-mcp' not found in configuration". This check is the
  # user-facing safety net: the doctor MUST fail when agentbrew status
  # reports any mcp-env-vars drift, regardless of which underlying
  # filter/fallback was wrong.
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
case "$1 $2" in
  "status --json")
    echo '{"agents":45,"mcpServers":5,"drift":[{"agent":"jira-mcp","type":"mcp-env-vars","detail":"missing env vars: JIRA_EMAIL — Run: agentbrew setup"}]}'
    ;;
  *) ;;
esac
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  sed -i.bak '/agentbrew.mcp_servers_ready/d' "$OVERRIDES_FILE"
  for c in cli_available agentfile_exists initialized global_agentfile; do
    echo "agentbrew.$c" >> "$OVERRIDES_FILE"
  done

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  [ "$fail_count" -ge 1 ]
}

@test "agentbrew: mcp_servers_ready does not double-fail when agentbrew CLI is missing" {
  # If `agentbrew` isn't on PATH, the existing `agentbrew.cli_available`
  # check already fails — `mcp_servers_ready` should silently return clean
  # (return 0) so we don't surface the same problem twice.
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  rm -f "$TEST_DIR/bin/agentbrew"

  sed -i.bak '/agentbrew.mcp_servers_ready/d' "$OVERRIDES_FILE"
  for c in cli_available agentfile_exists initialized global_agentfile; do
    echo "agentbrew.$c" >> "$OVERRIDES_FILE"
  done

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  # Only the cli_available was overridden, so the new check should not be
  # registered at all (the `if command -v agentbrew` guard skips it).
  # Net effect: zero fails from mcp_servers_ready specifically.
  [ "$fail_count" -eq 0 ]
}

@test "agentbrew: mcp_servers_ready tolerates broken agentbrew status output gracefully" {
  # If agentbrew status outputs non-JSON (e.g., transient crash, version
  # skew), the check should NOT fail with a confusing error — it should
  # treat the situation as "we don't know" and pass cleanly, leaving
  # other checks (cli_available) to surface the underlying problem.
  echo "mcp: []" > "$TEST_DOTFILES/Agentfile.yaml"
  echo "state: ok" > "$TEST_HOME/.config/agentbrew/state.yaml"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"

  cat > "$TEST_DIR/bin/agentbrew" << 'AGENTBREW_EOF'
#!/bin/bash
case "$1 $2" in
  "status --json")
    echo "Error: not initialized"
    exit 1
    ;;
  *) ;;
esac
AGENTBREW_EOF
  chmod +x "$TEST_DIR/bin/agentbrew"

  sed -i.bak '/agentbrew.mcp_servers_ready/d' "$OVERRIDES_FILE"
  for c in cli_available agentfile_exists initialized global_agentfile; do
    echo "agentbrew.$c" >> "$OVERRIDES_FILE"
  done

  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"

  # Broken status output → check returns clean → no new fail
  [ "$fail_count" -eq 0 ]
}

# ── agentbrew.hooks_enforcing — Phase-1 hook observation recurring gate ──
# These un-skip the check (setup overrides it for the count-based tests) and
# stub the located agentbrew checkout's scripts/hook-observation.sh.

_unskip_hooks_enforcing() {
  grep -v '^agentbrew.hooks_enforcing$' "$OVERRIDES_FILE" > "$OVERRIDES_FILE.tmp"
  mv "$OVERRIDES_FILE.tmp" "$OVERRIDES_FILE"
}

_stub_observation_script() { # $1 = exit code the fake script returns
  local fake_ab="$TEST_DIR/agentbrew"
  mkdir -p "$fake_ab/scripts" "$TEST_DOTFILES/lib"
  printf '#!/bin/bash\nexit %s\n' "$1" > "$fake_ab/scripts/hook-observation.sh"
  chmod +x "$fake_ab/scripts/hook-observation.sh"
  printf 'agentbrew_locate() { printf "%%s" "%s"; }\n' "$fake_ab" \
    > "$TEST_DOTFILES/lib/agentbrew-locate.sh"
}

@test "agentbrew: hooks_enforcing warns on a ran-no-enforce hook" {
  _unskip_hooks_enforcing
  _stub_observation_script 1   # script exit 1 = ran-no-enforce
  mkdir -p "$TEST_HOME/.cache/agentbrew"
  echo '{}' > "$TEST_HOME/.cache/agentbrew/hook-decisions.jsonl"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$warn_count" -ge 1 ]
}

@test "agentbrew: hooks_enforcing passes when all hooks enforce" {
  _unskip_hooks_enforcing
  _stub_observation_script 0   # script exit 0 = all enforced / clean
  mkdir -p "$TEST_HOME/.cache/agentbrew"
  echo '{}' > "$TEST_HOME/.cache/agentbrew/hook-decisions.jsonl"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$warn_count" -eq 0 ]
}

@test "agentbrew: hooks_enforcing skips cleanly when no decision log exists" {
  _unskip_hooks_enforcing
  _stub_observation_script 1   # would warn IF the log existed
  rm -f "$TEST_HOME/.cache/agentbrew/hook-decisions.jsonl"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$warn_count" -eq 0 ]
}

@test "agentbrew: hooks_enforcing skips when agentbrew checkout not found" {
  _unskip_hooks_enforcing
  # No lib/agentbrew-locate.sh in TEST_DOTFILES → helper returns 0 (skip)
  mkdir -p "$TEST_HOME/.cache/agentbrew"
  echo '{}' > "$TEST_HOME/.cache/agentbrew/hook-decisions.jsonl"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$warn_count" -eq 0 ]
}

# ── launchagent_node_pinned: one Node path for LaunchAgents and ~/.local/bin ──

_write_node_fixture() {
  local plist_ver="$1" link_ver="$2" ver_root="$TEST_HOME/.local/share/fnm/node-versions"
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_HOME/.local/bin"
  local v
  for v in v24.21.0 v24.14.0; do
    mkdir -p "$ver_root/$v/installation/bin"
    : > "$ver_root/$v/installation/bin/node"
    chmod +x "$ver_root/$v/installation/bin/node"
  done
  echo "v24.21.0" > "$TEST_HOME/.node-version"
  ln -sf "$ver_root/$link_ver/installation/bin/node" "$TEST_HOME/.local/bin/node"
  cat > "$TEST_HOME/Library/LaunchAgents/com.agentbrew.check.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>com.agentbrew.check</string>
<key>ProgramArguments</key>
<array>
<string>$ver_root/$plist_ver/installation/bin/node</string>
<string>/x/cli.js</string>
</array>
</dict></plist>
EOF
}

@test "agentbrew: launchagent_node_pinned passes when plists and ~/.local/bin/node match .node-version" {
  _write_node_fixture v24.21.0 v24.21.0
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  _agentbrew_launchagent_node_pinned
}

@test "agentbrew: launchagent_node_pinned fails when a plist runs a stale Node version" {
  _write_node_fixture v24.14.0 v24.21.0
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  run _agentbrew_launchagent_node_pinned
  [ "$status" -ne 0 ]
  [[ "$output" == *"com.agentbrew.check.plist"* ]]
}

@test "agentbrew: launchagent_node_pinned fails when ~/.local/bin/node points at another version" {
  _write_node_fixture v24.21.0 v24.14.0
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  run _agentbrew_launchagent_node_pinned
  [ "$status" -ne 0 ]
  [[ "$output" == *".local/bin/node"* ]]
}

@test "agentbrew: launchagent_node_pinned passes with no .node-version" {
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  _agentbrew_launchagent_node_pinned
}

# ── installed_agents_synced ──────────────────────────────────────────
# agentbrew marks an agent detected when its skills folder's parent exists
# (src/agents.ts detectAgents), and an excludeAgents: entry sets
# detected: false that only `agentbrew init` clears.

_stale_setup() {
  sed -i.bak '/^agentbrew.installed_agents_synced$/d' "$OVERRIDES_FILE" && rm -f "$OVERRIDES_FILE.bak"
  FAILED="" PASSED=""
  fail() { fail_count=$((fail_count + 1)); FAILED+="$1"$'\n'; }
  pass() { pass_count=$((pass_count + 1)); PASSED+="$1"$'\n'; }
  cat > "$TEST_HOME/.config/agentbrew/state.yaml" <<'YAML'
agents:
  - name: claude-code
    skillsDir: ~/.claude/skills
    detected: true
  - name: openhands
    skillsDir: ~/.openhands/skills
    detected: false
  - name: goose
    skillsDir: ~/.config/goose/skills
    detected: false
YAML
  mkdir -p "$TEST_HOME/.claude" "$TEST_HOME/.openhands"
}

@test "agentbrew: installed_agents_synced fails for an installed agent agentbrew no longer syncs, naming it and the fix" {
  command -v yq >/dev/null 2>&1 || skip "yq not installed"
  _stale_setup
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  echo "$FAILED"
  [[ "$FAILED" == *"installed but not synced: openhands"* ]]
  [[ "$FAILED" == *"agentbrew init"* ]]
  [[ "$FAILED" == *"excludeAgents"*"Agentfile.local.yaml"* ]]
  [[ "$FAILED" != *goose* ]]
}

@test "agentbrew: installed_agents_synced passes when the merged Agentfile excludes the agent on purpose" {
  command -v yq >/dev/null 2>&1 || skip "yq not installed"
  _stale_setup
  printf 'excludeAgents:\n  - openhands\n' > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  echo "$FAILED"
  [[ "$FAILED" != *"not synced"* ]]
  [[ "$PASSED" == *"every installed agent is synced or excluded on purpose"* ]]
}

@test "agentbrew: installed_agents_synced passes when no undetected agent is installed" {
  command -v yq >/dev/null 2>&1 || skip "yq not installed"
  _stale_setup
  rmdir "$TEST_HOME/.openhands"
  echo "mcp: []" > "$TEST_HOME/.config/agentbrew/Agentfile.yaml"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  echo "$FAILED"
  [[ "$FAILED" != *"not synced"* ]]
  [[ "$PASSED" == *"every installed agent is synced or excluded on purpose"* ]]
}

@test "doctor identifies an Agentbrew PATH copy missing checkout hooks and gives a repair" {
  cp "$BATS_TEST_DIRNAME/../lib/agentbrew-locate.sh" "$TEST_DOTFILES/lib/"
  export DOTFILES_REPOS_DIR="$HOME/apps"
  local checkout="$DOTFILES_REPOS_DIR/agentbrew" installed="$TEST_DIR/runtime"
  mkdir -p "$checkout/dist" "$checkout/hooks" "$installed/dist" "$installed/hooks"
  mkdir -p "$TEST_DOTFILES/bin"
  touch "$checkout/dist/cli.js" "$installed/dist/cli.js" "$TEST_DOTFILES/bin/agentbrew"
  chmod +x "$checkout/dist/cli.js" "$installed/dist/cli.js" "$TEST_DOTFILES/bin/agentbrew"
  printf 'hooks:\n  - id: existing-hook\n  - id: checkout-only-hook\n' > "$checkout/hooks/manifest.yaml"
  printf 'hooks:\n  - id: existing-hook\n' > "$installed/hooks/manifest.yaml"
  rm "$TEST_DIR/bin/agentbrew"
  ln -s "$installed/dist/cli.js" "$TEST_DIR/bin/agentbrew"

  check() { return 0; }
  check_advisory() {
    [ "$1" = agentbrew.path_hook_coverage ] || return 0
    if eval "$3"; then
      echo 'path hook coverage: pass'
    else
      printf 'path hook coverage: warn\n%s\n' "$4"
    fi
  }
  run source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [[ "$output" == *'path hook coverage: warn'* ]]
  [[ "$output" == *'/bin/agentbrew'*'sync'* ]]

  # The doctor adds its checkout shims to PATH before sourcing the module.
  _doctor_json() {
    bash "$BATS_TEST_DIRNAME/../bin/dotfiles" doctor --module agentbrew --json 2>/dev/null
  }
  run _doctor_json
  jq -e 'any(.[]; .id == "agentbrew.path_hook_coverage" and .status == "warn")' <<< "$output"

  cp "$checkout/hooks/manifest.yaml" "$installed/hooks/manifest.yaml"
  run source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [[ "$output" == *'path hook coverage: pass'* ]]


  printf '  - id: installed-extra-hook\n' >> "$installed/hooks/manifest.yaml"
  run source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [[ "$output" == *'path hook coverage: pass'* ]]

  printf 'hooks: []\n' > "$installed/hooks/manifest.yaml"
  run source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [[ "$output" == *'path hook coverage: warn'* ]]

  printf 'hooks: unknown\n' > "$installed/hooks/manifest.yaml"
  run source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [[ "$output" == *'path hook coverage: pass'* ]]

  PATH="$TEST_DOTFILES/bin:$PATH" run source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [[ "$output" == *'path hook coverage: pass'* ]]
}

@test "agentbrew: an old npm copy of Claude Code is found with npm 9 and later" {
  cat > "$TEST_DIR/bin/npm" <<SH
#!/bin/sh
[ "\$*" = "prefix -g" ] && { echo "$TEST_DIR/npm-prefix"; exit 0; }
echo "Unknown command" >&2
exit 1
SH
  chmod +x "$TEST_DIR/bin/npm"
  local result=""
  check_advisory() { :; }
  check() {
    [ "$1" = agentbrew.claude_no_npm_leftover ] || return 0
    if eval "$3"; then result=clean; else result=leftover; fi
  }
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$result" = clean ]
  mkdir -p "$TEST_DIR/npm-prefix/lib/node_modules/@anthropic-ai/claude-code"
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ "$result" = leftover ]
}

@test "agentbrew: repair keeps the only working Claude installation (#1724)" {
  local package="$TEST_DIR/lib/node_modules/@anthropic-ai/claude-code" repair=""
  mkdir -p "$package" "$HOME/.local/bin"
  printf '#!/bin/sh\necho "1.0 (Claude Code)"\n' > "$package/cli.js"
  printf '#!/bin/sh\ncase "$*" in\n  "prefix -g") echo "%s" ;;\n  "-g uninstall @anthropic-ai/claude-code") touch "%s/uninstalled" ;;\n  *) exit 1 ;;\nesac\n' \
    "$TEST_DIR" "$TEST_DIR" > "$TEST_DIR/bin/npm"
  chmod +x "$TEST_DIR/bin/npm" "$package/cli.js"
  ln -s "$package/cli.js" "$TEST_DIR/bin/claude"
  ln -s "$TEST_DIR/bin/claude" "$HOME/.local/bin/claude"
  check_advisory() { :; }
  check() {
    [ "$1" = agentbrew.claude_no_npm_leftover ] || return 0
    if ! eval "$3"; then repair="$4"; fi
  }
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ -n "$repair" ]
  run bash -c "$repair"
  [ ! -e "$TEST_DIR/uninstalled" ]
  rm "$HOME/.local/bin/claude"
  # A different file can still forward every invocation to npm.
  printf '#!/bin/sh\nexec "%s/bin/claude" "$@"\n' "$TEST_DIR" > "$HOME/.local/bin/claude"
  chmod +x "$HOME/.local/bin/claude"
  # Temporary comparison for #1724. Restore the previous doctor in this
  # fixture only. Its repair must attempt the uninstall through the stub.
  git -C "$BATS_TEST_DIRNAME/.." show a67da5df3789edd7a0869fd1f196dfb9b3096d69:modules/agentbrew/doctor.sh > "$TEST_DIR/before.sh"
  (
    repair=""
    source "$TEST_DIR/before.sh"
    bash -c "$repair"
    [ -e "$TEST_DIR/uninstalled" ]
  )
  rm "$TEST_DIR/uninstalled"
  # The parent shell still has the repaired command.
  run bash -c "$repair"
  [ ! -e "$TEST_DIR/uninstalled" ]
  rm "$HOME/.local/bin/claude"
  mkdir -p "$HOME/.local/share/claude/versions"
  ln -s "$HOME/.local/share/claude/versions/1.0" "$HOME/.local/bin/claude"
  printf '#!/bin/sh\nexit 1\n' > "$HOME/.local/share/claude/versions/1.0"
  chmod +x "$HOME/.local/share/claude/versions/1.0"
  run bash -c "$repair"
  [ ! -e "$TEST_DIR/uninstalled" ]
  printf '#!/bin/sh\n[ "$1" = --version ]\n' > "$HOME/.local/bin/claude"
  run bash -c "$repair"
  [ "$status" -eq 0 ]
  [ -e "$TEST_DIR/uninstalled" ]
}

@test "agentbrew: a failed npm prefix is not reported as clean" {
  printf '#!/bin/sh\nexit 1\n' > "$TEST_DIR/bin/npm"
  chmod +x "$TEST_DIR/bin/npm"
  local ran="" not_checked=""
  check_advisory() { :; }
  check() { [ "$1" != agentbrew.claude_no_npm_leftover ] || ran=yes; }
  check_not_checked() {
    [ "$1" != agentbrew.claude_no_npm_leftover ] || not_checked="$2"
  }
  source "$BATS_TEST_DIRNAME/../modules/agentbrew/doctor.sh"
  [ -z "$ran" ]
  [[ "$not_checked" == *"npm gave no global folder"* ]]
}
