#!/usr/bin/env bats
# Functional tests for modules/claude/doctor.sh
#
# Pin the public Claude CLI and configuration checks. Any company-specific
# branch lives in a company plugin (docs/plugins.md).

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  mkdir -p "$TEST_HOME"
  mkdir -p "$TEST_DOTFILES"

  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"
  unset DOTFILES_CLAUDE_MODEL DOTFILES_CLAUDE_EFFORT XDG_CONFIG_HOME

  # claude.model_default asks the pin script for the expected model/effort.
  mkdir -p "$TEST_DOTFILES/.chezmoiscripts"
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-settings-model.sh" \
     "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-model.sh"
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-settings-env.sh" \
     "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-env.sh"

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
  # Advisory checks only warn; they never change the pass or fail counts.
  check_advisory() { :; }
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "claude: skip a fresh install with AI tools off" {
  chezmoi() { [ "$*" = 'execute-template {{ .use_ai_tools }}' ] && echo false; }
  PATH=/usr/bin:/bin source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -eq 0 ]
}

@test "claude: keep checks with AI tools off if Claude is on PATH" {
  chezmoi() { echo false; }
  ln -s /usr/bin/true "$TEST_DIR/claude"
  [ -x "$TEST_DIR/claude" ]
  PATH="$TEST_DIR:/usr/bin:/bin" source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$fail_count" -eq 3 ]
}

@test "claude: keep checks with AI tools off for a broken local link" {
  chezmoi() { echo false; }
  mkdir -p "$HOME/.local/bin"
  ln -s "$HOME/missing" "$HOME/.local/bin/claude"
  PATH=/usr/bin:/bin source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$fail_count" -eq 3 ]
}

@test "claude: keep checks with AI tools off for a local install outside PATH" {
  chezmoi() { echo false; }
  mkdir -p "$HOME/.local/bin"
  touch "$HOME/.local/bin/claude"
  PATH=/usr/bin:/bin source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$fail_count" -eq 3 ]
}

@test "claude: keep checks when chezmoi cannot read the setting" {
  chezmoi() { return 1; }
  PATH=/usr/bin:/bin source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$fail_count" -eq 3 ]
}

@test "claude: wrapper check passes when ~/bin/claude strips ANTHROPIC_MODEL" {
  mkdir -p "$TEST_HOME/bin" "$TEST_HOME/.claude" "$TEST_HOME/.local/bin"
  touch "$TEST_HOME/.local/bin/claude"
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh","permissions":{"defaultMode":"bypassPermissions"},"skipAutoPermissionPrompt":true,"env":{"AGENT_GUARD_AGENT_MAX":"10","AGENT_GUARD_AGENT_TOKENS_MAX":"25000000","AGENT_GUARD_DEPTH_MAX":"2","AGENT_GUARD_LIMIT_ASK_PERCENT":"95","AGENT_GUARD_LIMIT_DENY_PERCENT":"98","AGENT_GUARD_ROLLING_MAX":"40","CLAUDE_CODE_AUTO_COMPACT_WINDOW":"350000","CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS":"1"}}' > "$TEST_HOME/.claude/settings.json"
  cat > "$TEST_HOME/bin/claude" <<'WRAPPER'
#!/bin/bash
unset ANTHROPIC_MODEL
# default-permission-mode-bypass
# remote-control-default-mode
exec "$HOME/.local/bin/claude" "$@"
WRAPPER

  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$pass_count" -eq 9 ]
  [ "$fail_count" -eq 0 ]
}

@test "claude: wrapper check fails for a wrapper without the remote-control fix" {
  mkdir -p "$TEST_HOME/bin"
  cat > "$TEST_HOME/bin/claude" <<'WRAPPER'
#!/bin/bash
unset ANTHROPIC_MODEL
# default-permission-mode-bypass
exec "$HOME/.local/bin/claude" "$@"
WRAPPER

  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$pass_count" -eq 6 ]
  [ "$fail_count" -eq 3 ]
}

@test "claude: wrapper check gives your own script a command, not an auto-repair" {
  mkdir -p "$TEST_HOME/bin"
  printf '#!/bin/bash\necho mine\n' > "$TEST_HOME/bin/claude"
  check() {
    [ "$1" = claude.model_wrapper ] || return 0
    printf '%s' "$4" > "$TEST_DIR/fix"
    printf '%s' "${5:-}" > "$TEST_DIR/help"
  }

  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ ! -s "$TEST_DIR/fix" ]
  grep -Fq 'your own script' "$TEST_DIR/help"
  grep -Fq 'run_after_claude-wrapper.sh' "$TEST_DIR/help"
  grep -Fq -- '--replace' "$TEST_DIR/help"
}

@test "claude: wrapper check fails when unmanaged wrapper is missing" {
  chezmoi() { echo true; }
  PATH=/usr/bin:/bin source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"

  [ "$pass_count" -eq 6 ]
  [ "$fail_count" -eq 3 ]
}

@test "claude: doctor module registers expected checks" {
  # Pin the module's surface so a future re-introduction of any
  # company-specific check would have to update this assertion.
  LIST_MODE=true
  collected=()
  check() { collected+=("$1"); }
  check_advisory() { collected+=("$1"); }
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "${#collected[@]}" -eq 10 ]
  [ "${collected[0]}" = "claude.model_wrapper" ]
  [ "${collected[1]}" = "claude.settings_json" ]
  [ "${collected[2]}" = "claude.model_default" ]
  [ "${collected[3]}" = "claude.env_pins" ]
  [ "${collected[4]}" = "claude.guard_limits_approved" ]
  [ "${collected[5]}" = "claude.observe_plugin_server" ]
  [ "${collected[6]}" = "claude.disabled_plugins" ]
  [ "${collected[7]}" = "claude.shadowed_skills" ]
  [ "${collected[8]}" = "claude.mods" ]
  [ "${collected[9]}" = "claude.no_context7_mcp" ]
}

@test "claude: observe check fails when the plugin is enabled and its server is down" {
  mkdir -p "$TEST_HOME/.claude"
  echo '{"enabledPlugins":{"agents-observe@agents-observe":true}}' > "$TEST_HOME/.claude/settings.json"
  export AGENTS_OBSERVE_SERVER_PORT=1
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  run _claude_observe_plugin_ok
  [ "$status" -ne 0 ]
}

@test "claude: observe check passes when the server is idle but Docker answers" {
  mkdir -p "$TEST_HOME/.claude" "$TEST_DIR/stubs"
  echo '{"enabledPlugins":{"agents-observe@agents-observe":true}}' > "$TEST_HOME/.claude/settings.json"
  printf '#!/bin/bash\ncase "$*" in *unix-socket*) exit 0 ;; *) exit 7 ;; esac\n' > "$TEST_DIR/stubs/curl"
  chmod +x "$TEST_DIR/stubs/curl"
  export AGENTS_OBSERVE_SERVER_PORT=1
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  PATH="$TEST_DIR/stubs:$PATH" run _claude_observe_plugin_ok
  [ "$status" -eq 0 ]
}

@test "claude: observe repair starts Rancher Desktop" {
  check() { [ "$1" = "claude.observe_plugin_server" ] && echo "$4" > "$TEST_DIR/fix_cmd"; return 0; }
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$(cat "$TEST_DIR/fix_cmd")" = "bash '$DOTFILES_DIR/bin/rancher-desktop'" ]
}

@test "claude: observe check passes when the plugin is disabled" {
  mkdir -p "$TEST_HOME/.claude"
  echo '{"enabledPlugins":{"agents-observe@agents-observe":false}}' > "$TEST_HOME/.claude/settings.json"
  export AGENTS_OBSERVE_SERVER_PORT=1
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  run _claude_observe_plugin_ok
  [ "$status" -eq 0 ]
}
