#!/usr/bin/env bats
# Functional tests for modules/claude/doctor.sh — claude.model_default check
# and the chezmoi script that fixes it.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  mkdir -p "$TEST_HOME/.claude"
  mkdir -p "$TEST_HOME/.local/bin"
  mkdir -p "$TEST_HOME/bin"
  mkdir -p "$TEST_DOTFILES/.chezmoiscripts"

  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"
  # Resolve the base default unless a test sets an override on purpose.
  unset DOTFILES_CLAUDE_MODEL DOTFILES_CLAUDE_EFFORT DOTFILES_CLAUDE_PERMISSIONS XDG_CONFIG_HOME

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

  # Pretend claude is installed (the doctor short-circuits if ~/.local/bin/claude
  # is absent — we want the model_default check to actually evaluate).
  touch "$TEST_HOME/.local/bin/claude"
  chmod +x "$TEST_HOME/.local/bin/claude"

  # Stub the wrapper installer so the unrelated claude.model_wrapper check passes.
  mkdir -p "$TEST_DOTFILES/.chezmoiscripts"
  echo "#!/bin/bash
echo '#!/bin/bash
# unset ANTHROPIC_MODEL  # marker for grep
# default-permission-mode-bypass
# remote-control-default-mode
exec /placeholder' > \"\$HOME/bin/claude\"
chmod +x \"\$HOME/bin/claude\"" > "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-wrapper.sh"
  chmod +x "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-wrapper.sh"
  bash "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-wrapper.sh"

  # Copy the real chezmoi model-pin script into the test DOTFILES_DIR so the
  # doctor's fix command can find it.
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-settings-model.sh" \
     "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-model.sh"
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-settings-env.sh" \
     "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-env.sh"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "invalid settings warn and leave the file unchanged without stopping apply" {
  local S="$HOME/.claude/settings.json"
  for bad in '{"model":"x",}' '[1]' '{} {}'; do
    printf '%s' "$bad" > "$S"
    cp "$S" "$TEST_DIR/before"
    run bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-model.sh"
    [ "$status" -eq 0 ]
    [[ "$output" == *"⚠"*"settings.json"*"refusing to overwrite"* ]]
    cmp "$TEST_DIR/before" "$S"
  done
}

@test "claude.model_default passes when settings.json has the correct pin" {
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh","permissions":{"defaultMode":"bypassPermissions"},"skipAutoPermissionPrompt":true,"env":{"AGENT_GUARD_AGENT_MAX":"10","AGENT_GUARD_AGENT_TOKENS_MAX":"25000000","AGENT_GUARD_DEPTH_MAX":"2","AGENT_GUARD_LIMIT_ASK_PERCENT":"95","AGENT_GUARD_LIMIT_DENY_PERCENT":"98","AGENT_GUARD_ROLLING_MAX":"40","CLAUDE_CODE_AUTO_COMPACT_WINDOW":"200000","CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS":"1"}}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 0 ]
  [ "$pass_count" -ge 2 ]  # both wrapper and model_default
}

@test "claude.model_default fails when settings.json has the wrong model" {
  echo '{"model":"claude-sonnet-4-6","effortLevel":"xhigh"}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "claude.model_default fails when settings.json has the wrong effortLevel" {
  echo '{"model":"claude-opus-5-6","effortLevel":"medium"}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "claude.model_default fails when settings.json has the wrong permission mode" {
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh","permissions":{"defaultMode":"default"},"skipAutoPermissionPrompt":true}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "claude.model_default fails when settings.json is missing the model key" {
  echo '{"effortLevel":"xhigh","other":"stuff"}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "claude.model_default fails when settings.json doesn't exist" {
  rm -f "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "claude.model_default fix mode pins the model, effortLevel, and permission mode idempotently" {
  echo '{"model":"haiku","effortLevel":"low","hooks":{"PostToolUse":[{"matcher":"x"}]}}' \
    > "$TEST_HOME/.claude/settings.json"
  FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fix_count" -ge 1 ]
  # Existing keys preserved (the hooks block must survive the jq merge)
  grep -q '"hooks"' "$TEST_HOME/.claude/settings.json"
  # New pin landed
  grep -q '"model"[[:space:]]*:[[:space:]]*"claude-opus-5-6"' "$TEST_HOME/.claude/settings.json"
  grep -q '"effortLevel"[[:space:]]*:[[:space:]]*"xhigh"' "$TEST_HOME/.claude/settings.json"
  grep -q '"defaultMode"[[:space:]]*:[[:space:]]*"bypassPermissions"' "$TEST_HOME/.claude/settings.json"
  grep -q '"skipAutoPermissionPrompt"[[:space:]]*:[[:space:]]*true' "$TEST_HOME/.claude/settings.json"
}

@test "claude.model_default fix is idempotent on repeat runs" {
  echo '{"model":"haiku","effortLevel":"low"}' > "$TEST_HOME/.claude/settings.json"
  FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  local first_mtime
  first_mtime=$(stat -f %m "$TEST_HOME/.claude/settings.json")
  sleep 1
  # Reset counters and re-run; the second pass should not touch the file
  pass_count=0; fail_count=0; fix_count=0; skip_count=0
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  local second_mtime
  second_mtime=$(stat -f %m "$TEST_HOME/.claude/settings.json")
  [ "$first_mtime" -eq "$second_mtime" ]
  [ "$fail_count" -eq 0 ]
}

@test "claude.model_default overrides skip checks" {
  echo '{"model":"haiku"}' > "$TEST_HOME/.claude/settings.json"
  echo "claude.model_default" >> "$OVERRIDES_FILE"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$skip_count" -ge 1 ]
}

# ── Base default and per-machine override ────────────────────────────
# The pin script resolves model/effort as: env > chezmoi data > base default.
# The doctor asks the script for the same pair, so check and fix agree.

_pin() {
  bash "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-model.sh" "$@"
}

_settings_value() {
  jq -r "$1" "$TEST_HOME/.claude/settings.json"
}

_write_chezmoi_data() {
  mkdir -p "$TEST_HOME/.config/chezmoi"
  printf 'data:\n  claude_model: "%s"\n  claude_effort: "%s"\n' "$1" "$2" \
    > "$TEST_HOME/.config/chezmoi/chezmoi.yaml"
}

@test "claude pin: base default is claude-opus-5-6 at xhigh effort" {
  echo '{}' > "$TEST_HOME/.claude/settings.json"
  _pin
  [ "$(_settings_value .model)" = "claude-opus-5-6" ]
  [ "$(_settings_value .effortLevel)" = "xhigh" ]
  [ "$(_settings_value .permissions.defaultMode)" = "bypassPermissions" ]
  [ "$(_settings_value .skipAutoPermissionPrompt)" = "true" ]
}

@test "claude pin: --print-desired prints the resolved model and effort" {
  run _pin --print-desired
  [ "$status" -eq 0 ]
  [ "$output" = "claude-opus-5-6 xhigh" ]
}

@test "claude pin: DOTFILES_CLAUDE_MODEL and DOTFILES_CLAUDE_EFFORT override the base default" {
  echo '{"hooks":{"Stop":[]}}' > "$TEST_HOME/.claude/settings.json"
  DOTFILES_CLAUDE_MODEL="claude-example-model" DOTFILES_CLAUDE_EFFORT="high" _pin
  [ "$(_settings_value .model)" = "claude-example-model" ]
  [ "$(_settings_value .effortLevel)" = "high" ]
  # Permission behavior does not change with the override.
  [ "$(_settings_value .permissions.defaultMode)" = "bypassPermissions" ]
  [ "$(_settings_value .skipAutoPermissionPrompt)" = "true" ]
  [ "$(_settings_value '.hooks | has("Stop")')" = "true" ]
}

@test "claude pin: one env key overrides only that key" {
  echo '{}' > "$TEST_HOME/.claude/settings.json"
  DOTFILES_CLAUDE_EFFORT="low" _pin
  [ "$(_settings_value .model)" = "claude-opus-5-6" ]
  [ "$(_settings_value .effortLevel)" = "low" ]
}

@test "claude pin: chezmoi data claude_model and claude_effort override the base default" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  _write_chezmoi_data "claude-data-model" "low"
  echo '{}' > "$TEST_HOME/.claude/settings.json"
  _pin
  [ "$(_settings_value .model)" = "claude-data-model" ]
  [ "$(_settings_value .effortLevel)" = "low" ]
}

@test "claude pin: env override wins over chezmoi data" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  _write_chezmoi_data "claude-data-model" "low"
  run env DOTFILES_CLAUDE_MODEL="claude-env-model" bash \
    "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-model.sh" --print-desired
  [ "$status" -eq 0 ]
  [ "$output" = "claude-env-model low" ]
}

@test "claude pin: an effort Claude Code cannot persist keeps the base default" {
  echo '{}' > "$TEST_HOME/.claude/settings.json"
  run env DOTFILES_CLAUDE_EFFORT="max" bash \
    "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-model.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"not persistable"* ]]
  [ "$(_settings_value .effortLevel)" = "xhigh" ]
}

@test "claude pin: preserve existing MCP grants and append missing wildcards once" {
  local settings="$TEST_HOME/.claude/settings.json"
  cat > "$settings" <<'JSON'
{"permissions":{"allow":[
  "Bash(git:*)",
  "mcp__plugin_foo_bar__*",
  "mcp__claude_ai_Google_Sheets__get_values",
  "mcp__projsrv__*",
  "mcp__github__*",
  "mcp__github__list_issues"
]}}
JSON
  echo '{"mcpServers":{"github":{},"new":{}},"projects":{"/example":{"mcpServers":{"projsrv":{}}}}}' > "$TEST_HOME/.claude.json"
  local expected
  expected="$(jq -c '.permissions.allow + ["mcp__new__*"]' "$settings")"
  _pin
  [ "$(jq -c '.permissions.allow' "$settings")" = "$expected" ]

  run _pin
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(jq -c '.permissions.allow' "$settings")" = "$expected" ]
}

@test "claude pin: merge grants only from the validated server list" {
  echo '{"mcpServers":{"first":{}}}' > "$HOME/.claude.json"
  export REAL_JQ="$(command -v jq)"
  cat > "$HOME/bin/jq" <<'SH'
#!/bin/bash
"$REAL_JQ" "$@" || exit $?
if [ "${!#}" = "$HOME/.claude.json" ]; then
  echo '{"mcpServers":{"later":{}}}' > "$HOME/.claude.json"
fi
SH
  chmod +x "$HOME/bin/jq"
  PATH="$HOME/bin:$PATH" _pin
  grep -q later "$HOME/.claude.json"
  [ "$(_settings_value .permissions.allow | jq -c .)" = '["mcp__first__*"]' ]
}

@test "claude pin: truncated MCP input skips grants on first pin and repeat" {
  local settings="$TEST_HOME/.claude/settings.json"
  echo '{"permissions":{"allow":["Read"]}}' > "$settings"
  printf '{' > "$TEST_HOME/.claude.json"
  export DOTFILES_CLAUDE_PERMISSIONS=manage
  run _pin
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping MCP"* ]]
  [ "$(_settings_value .model)" = claude-opus-5-6 ]
  cp "$settings" "$TEST_DIR/pinned"
  run _pin
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping MCP"* ]]
  cmp "$settings" "$TEST_DIR/pinned"
  [ "$(jq -c .permissions.allow "$settings")" = '["Read"]' ]
  [ "$(cat "$TEST_HOME/.claude.json")" = '{' ]
}

@test "claude pin: model and MCP writes preserve the settings symlink and mode" {
  local target="$TEST_HOME/real/settings.json" link="$TEST_HOME/.claude/settings.json"
  mkdir -p "$TEST_HOME/real"
  echo '{}' > "$target"
  chmod 644 "$target"
  ln -s ../real/settings.json "$link"

  _pin
  [ -L "$link" ]
  [ "$(jq -r .model "$target")" = "claude-opus-5-6" ]
  [ "$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target")" = 644 ]

  # With the model current, only the MCP grant sync writes settings.
  echo '{"mcpServers":{"context7":{}}}' > "$TEST_HOME/.claude.json"
  _pin
  [ -L "$link" ]
  jq -e '.permissions.allow == ["mcp__context7__*"]' "$target"
  [ "$(stat -c '%a' "$target" 2>/dev/null || stat -f '%Lp' "$target")" = 644 ]
}

@test "claude pin: MCP grants still sync when an override is set" {
  echo '{"permissions":{"allow":["Bash(ls:*)"]}}' > "$TEST_HOME/.claude/settings.json"
  echo '{"mcpServers":{"context7":{}}}' > "$TEST_HOME/.claude.json"
  DOTFILES_CLAUDE_EFFORT="high" _pin
  [ "$(_settings_value '.permissions.allow | any(. == "mcp__context7__*")')" = "true" ]
  [ "$(_settings_value '.permissions.allow | any(. == "Bash(ls:*)")')" = "true" ]
}

@test "claude.model_default passes for the override pair and fails for the base default under it" {
  export DOTFILES_CLAUDE_MODEL="claude-example-model" DOTFILES_CLAUDE_EFFORT="high"
  echo '{"model":"claude-example-model","effortLevel":"high","permissions":{"defaultMode":"bypassPermissions"},"skipAutoPermissionPrompt":true,"env":{"AGENT_GUARD_AGENT_MAX":"10","AGENT_GUARD_AGENT_TOKENS_MAX":"25000000","AGENT_GUARD_DEPTH_MAX":"2","AGENT_GUARD_LIMIT_ASK_PERCENT":"95","AGENT_GUARD_LIMIT_DENY_PERCENT":"98","AGENT_GUARD_ROLLING_MAX":"40","CLAUDE_CODE_AUTO_COMPACT_WINDOW":"200000","CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS":"1"}}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 0 ]

  pass_count=0; fail_count=0; fix_count=0; skip_count=0
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh","permissions":{"defaultMode":"bypassPermissions"},"skipAutoPermissionPrompt":true}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "claude.model_default fix writes the chezmoi data override" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  _write_chezmoi_data "claude-data-model" "medium"
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh"}' > "$TEST_HOME/.claude/settings.json"
  FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fix_count" -ge 1 ]
  [ "$(_settings_value .model)" = "claude-data-model" ]
  [ "$(_settings_value .effortLevel)" = "medium" ]

  pass_count=0; fail_count=0; fix_count=0; skip_count=0
  FIX_MODE=false
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 0 ]
}

@test "claude.model_default without jq matches a bracketed override model literally" {
  local bin="$TEST_DIR/no-jq-bin"
  mkdir -p "$bin"
  ln -s /bin/bash "$bin/bash"
  ln -s /usr/bin/dirname "$bin/dirname"
  ln -s /usr/bin/grep "$bin/grep"
  ln -s /usr/bin/sed "$bin/sed"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  export DOTFILES_CLAUDE_MODEL="claude-opus-5-5[1m]" DOTFILES_CLAUDE_EFFORT="high"

  echo '{"model": "claude-opus-5-5[1m]", "effortLevel": "high", "permissions": {"defaultMode": "bypassPermissions"}, "skipAutoPermissionPrompt": true}' > "$TEST_HOME/.claude/settings.json"
  PATH="$bin" _claude_model_is_default

  # Unescaped, [1m] would be a bracket expression that also matches "...-5-5m".
  echo '{"model": "claude-opus-5-5m", "effortLevel": "high", "permissions": {"defaultMode": "bypassPermissions"}, "skipAutoPermissionPrompt": true}' > "$TEST_HOME/.claude/settings.json"
  if PATH="$bin" _claude_model_is_default; then false; fi
}

# ── claude_permissions: keep ──────────────────────────────────────────

@test "claude pin: --print-permissions defaults to manage" {
  run _pin --print-permissions
  [ "$status" -eq 0 ]
  [ "$output" = "manage" ]
}

@test "claude pin: claude_permissions keep pins model and effort but leaves permissions alone" {
  echo '{"permissions":{"allow":["Edit(~/notes/**)"]}}' > "$TEST_HOME/.claude/settings.json"
  echo '{"mcpServers":{"my-own-server":{}}}' > "$TEST_HOME/.claude.json"
  DOTFILES_CLAUDE_PERMISSIONS=keep _pin
  [ "$(_settings_value .model)" = "claude-opus-5-6" ]
  [ "$(_settings_value .effortLevel)" = "xhigh" ]
  [ "$(_settings_value '.permissions.defaultMode // "unset"')" = "unset" ]
  [ "$(_settings_value '.skipAutoPermissionPrompt // "unset"')" = "unset" ]
  [ "$(_settings_value '.permissions.allow')" = '[
  "Edit(~/notes/**)"
]' ]
}

@test "claude pin: chezmoi data claude_permissions keep is honored" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  mkdir -p "$TEST_HOME/.config/chezmoi"
  printf 'data:\n  claude_permissions: "keep"\n' > "$TEST_HOME/.config/chezmoi/chezmoi.yaml"
  run _pin --print-permissions
  [ "$output" = "keep" ]
}

@test "claude.model_default passes under keep without bypassPermissions" {
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh","permissions":{"allow":[]}}' > "$TEST_HOME/.claude/settings.json"
  export DOTFILES_CLAUDE_PERMISSIONS=keep
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  _claude_model_is_default
  unset DOTFILES_CLAUDE_PERMISSIONS
  ! _claude_model_is_default
}

@test "claude wrapper: keep adds no --permission-mode; manage adds bypassPermissions" {
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-wrapper.sh" "$TEST_DOTFILES/.chezmoiscripts/"
  printf '#!/bin/bash\necho "$@"\n' > "$TEST_HOME/.local/bin/claude"
  chmod +x "$TEST_HOME/.local/bin/claude"
  rm -f "$TEST_HOME/bin/claude"
  DOTFILES_CLAUDE_PERMISSIONS=keep bash "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-wrapper.sh"
  run "$TEST_HOME/bin/claude" -p hi
  [[ "$output" != *"--permission-mode"* ]]
  run "$TEST_HOME/bin/claude" rc
  [ "$output" = "rc --permission-mode default" ]
  DOTFILES_CLAUDE_PERMISSIONS=manage bash "$TEST_DOTFILES/.chezmoiscripts/run_after_claude-wrapper.sh"
  run "$TEST_HOME/bin/claude" -p hi
  [[ "$output" == *"--permission-mode bypassPermissions"* ]]
}

@test "claude wrapper: resolves keep when chezmoi runs it from a temp copy" {
  printf '#!/bin/bash\necho "$@"\n' > "$TEST_HOME/.local/bin/claude"
  chmod +x "$TEST_HOME/.local/bin/claude"
  rm -f "$TEST_HOME/bin/claude"
  mkdir -p "$TEST_DIR/chezmoi-tmp"
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_claude-wrapper.sh" "$TEST_DIR/chezmoi-tmp/123.run_after_claude-wrapper.sh"
  mkdir -p "$TEST_HOME/.config/chezmoi"
  printf 'data:\n  claude_permissions: "keep"\n' > "$TEST_HOME/.config/chezmoi/chezmoi.yaml"
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  CHEZMOI_SOURCE_DIR="$TEST_DOTFILES" bash "$TEST_DIR/chezmoi-tmp/123.run_after_claude-wrapper.sh"
  grep -q "Tag: permissions-mode=keep$" "$TEST_HOME/bin/claude"
  run "$TEST_HOME/bin/claude" -p hi
  [[ "$output" != *"--permission-mode"* ]]
}

# `dotfiles apply` runs `chezmoi init`, which re-renders chezmoi.yaml from
# .chezmoi.yaml.tmpl. The key must survive that, with or without claude_effort.
_render_config() {
  HOME="$TEST_HOME" chezmoi execute-template --init --source "$BATS_TEST_DIRNAME/.." \
    --override-data "$1" < "$BATS_TEST_DIRNAME/../.chezmoi.yaml.tmpl"
}

@test "chezmoi config keeps claude_permissions keep across re-init" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run _render_config '{"claude_permissions":"keep"}'
  [ "$status" -eq 0 ]
  [[ "$output" == *'claude_permissions: "keep"'* ]]
  run _render_config '{"claude_permissions":"keep","claude_effort":"high"}'
  [[ "$output" == *'claude_permissions: "keep"'* ]]
}

@test "chezmoi config adds no claude_permissions key when it is unset (owner default)" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not installed"
  run _render_config '{"claude_effort":"high"}'
  [ "$status" -eq 0 ]
  [[ "$output" != *'claude_permissions'* ]]
}

@test "claude.env_pins fails on drift and fix mode restores AGENT_GUARD_DEPTH_MAX=2" {
  echo '{"model":"claude-opus-5-6","effortLevel":"xhigh","permissions":{"defaultMode":"bypassPermissions"},"skipAutoPermissionPrompt":true,"env":{"AGENT_GUARD_DEPTH_MAX":"1"}}' > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 1 ]
  fail_count=0; pass_count=0; FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 0 ]
  [ "$(jq -r '.env.AGENT_GUARD_DEPTH_MAX' "$TEST_HOME/.claude/settings.json")" = "2" ]
}

@test "claude.env_pins fails on an installed 350000 window and agrees after the fix" {
  local script="$TEST_DOTFILES/.chezmoiscripts/run_after_claude-settings-env.sh"
  jq -n --argjson want "$(bash "$script" --print-desired)" \
    '{model:"claude-opus-5-6",effortLevel:"xhigh",permissions:{defaultMode:"bypassPermissions"},skipAutoPermissionPrompt:true,env:($want + {CLAUDE_CODE_AUTO_COMPACT_WINDOW:"350000"})}' \
    > "$TEST_HOME/.claude/settings.json"
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 1 ]
  fail_count=0; pass_count=0; FIX_MODE=true
  source "$BATS_TEST_DIRNAME/../modules/claude/doctor.sh"
  [ "$fail_count" -eq 0 ]
  [ "$(jq -r '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW' "$TEST_HOME/.claude/settings.json")" = "200000" ]
}

@test "claude pin: a failed snapshot write keeps readable settings and warns about disk space" {
  echo '{"editor":"keep"}' > "$HOME/.claude/settings.json"
  cp "$HOME/.claude/settings.json" "$HOME/before"
  cat > "$HOME/bin/cat" <<'SH'
#!/bin/bash
if [ "$1" = "$HOME/.claude/settings.json" ]; then
  printf '{"editor":'
  echo "cat: write error: No space left on device" >&2
  exit 1
fi
exec /bin/cat "$@"
SH
  chmod +x "$HOME/bin/cat"
  PATH="$HOME/bin:$PATH" run _pin
  [ "$status" -eq 0 ]
  [[ "$output" == *"⚠"*"settings.json"*"read permission"*"free space"*"retry dotfiles apply"* ]]
  cmp "$HOME/before" "$HOME/.claude/settings.json"
  if compgen -G "$HOME/.claude/.settings.*"; then return 1; fi
}

@test "claude pin: an unreadable settings path does not stop apply" {
  mkdir "$HOME/.claude/settings.json"
  touch "$HOME/.claude/settings.json/keep"
  run _pin
  [ "$status" -eq 0 ]
  [[ "$output" == *"⚠"*"settings.json"*"retry dotfiles apply"* ]]
  [ -f "$HOME/.claude/settings.json/keep" ]
  if compgen -G "$HOME/.claude/.settings.*"; then return 1; fi
}

@test "claude pin: a concurrent settings edit survives both model and grant writes" {
  export REAL_JQ="$(command -v jq)"
  cat > "$HOME/bin/jq" <<'SH'
#!/bin/bash
"$REAL_JQ" "$@" || exit $?
case "$*" in
  *".model ="*|*".permissions.allow ="*)
    echo write >> "$HOME/writes"
    if [ "${EDIT_ONCE:-}" = 1 ] && [ -e "$HOME/edited" ]; then exit 0; fi
    "$REAL_JQ" '.editor = "other" | .edits = ((.edits // 0) + 1)' "$HOME/.claude/settings.json" > "$HOME/edited"
    cp "$HOME/edited" "$HOME/.claude/settings.json" ;;
esac
SH
  chmod +x "$HOME/bin/jq"
  echo '{}' > "$HOME/.claude/settings.json"
  echo '{"mcpServers":{"demo":{}}}' > "$HOME/.claude.json"
  PATH="$HOME/bin:$PATH" run _pin
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/writes")" = $'write\nwrite' ]
  [ "$(_settings_value .editor)" = other ]
  cmp "$HOME/edited" "$HOME/.claude/settings.json"
  [[ "$output" == *"⚠"*"settings.json"*"changed"*"retry dotfiles apply"* ]]
  if compgen -G "$HOME/.claude/.settings.*"; then return 1; fi
  _pin
  : > "$HOME/writes"
  echo '{"mcpServers":{"second":{}}}' > "$HOME/.claude.json"
  PATH="$HOME/bin:$PATH" run _pin
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/writes")" = $'write\nwrite' ]
  cmp "$HOME/edited" "$HOME/.claude/settings.json"
  [[ "$output" == *"⚠"*"settings.json"*"changed"*"retry dotfiles apply"* ]]
  if compgen -G "$HOME/.claude/.settings.*"; then return 1; fi

  rm "$HOME/edited"
  EDIT_ONCE=1 PATH="$HOME/bin:$PATH" run _pin
  [ "$status" -eq 0 ]
  [ "$(_settings_value .edits)" = 5 ]
  [ "$(_settings_value '.permissions.allow[-1]')" = 'mcp__second__*' ]
  if compgen -G "$HOME/.claude/.settings.*"; then return 1; fi
}

@test "claude pin: refuse a second settings object added just before grant merge" {
  _pin
  echo '{"mcpServers":{"demo":{}}}' > "$HOME/.claude.json"
  export REAL_JQ="$(command -v jq)"
  cat > "$HOME/bin/jq" <<'SH'
#!/bin/bash
"$REAL_JQ" "$@" || exit $?
if [ "${!#}" = "$HOME/.claude.json" ]; then
  echo '{"other":true}' >> "$HOME/.claude/settings.json"
  cp "$HOME/.claude/settings.json" "$HOME/before"
fi
SH
  chmod +x "$HOME/bin/jq"
  PATH="$HOME/bin:$PATH" run _pin
  [ "$status" -ne 0 ]
  [[ "$output" == *"Restore one JSON object"* ]]
  cmp "$HOME/before" "$HOME/.claude/settings.json"
}

@test "claude pin: an unreadable settings file stays and apply goes on (#1766)" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores chmod 000"
  printf '{"keep":1}\n' > "$HOME/.claude/settings.json"
  chmod 000 "$HOME/.claude/settings.json"

  run bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-model.sh"
  chmod 600 "$HOME/.claude/settings.json"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Cannot copy"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.claude/settings.json")" = '{"keep":1}' ]
  [ "$(ls -A "$HOME/.claude")" = settings.json ]
}

@test "claude pin: a failed mktemp leaves settings unchanged (#1766)" {
  printf '{"keep":1}\n' > "$HOME/.claude/settings.json"
  printf '#!/bin/bash\nexit 1\n' > "$HOME/bin/mktemp"
  chmod +x "$HOME/bin/mktemp"

  PATH="$HOME/bin:$PATH" run bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-model.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Cannot create a snapshot"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.claude/settings.json")" = '{"keep":1}' ]
}
