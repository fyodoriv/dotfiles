#!/bin/bash
# Doctor checks for claude module — Claude Code CLI (claude.ai/code).
# Agent config (MCP, skills, rules) is managed by agentbrew — see modules/agentbrew/.

# Skip only an explicit opt-out with no install. Keep diagnosing broken links.
if ! command -v claude >/dev/null 2>&1 \
    && [ ! -e "$HOME/.local/bin/claude" ] && [ ! -L "$HOME/.local/bin/claude" ] \
    && [ "$(chezmoi execute-template '{{ .use_ai_tools }}' 2>/dev/null || echo unknown)" = false ]; then
  return 0 2>/dev/null || exit 0
fi

# ── Claude CLI wrapper ────────────────────────────────────────────────
# A wrapper at ~/bin/claude strips any leaked ANTHROPIC_MODEL before exec and
# starts Claude Code with bypassPermissions by default. For Remote Control
# it puts that flag after the verb, which `claude rc` requires.
# Lives in ~/bin/ (not ~/.local/bin/) so claude update cannot overwrite it.
# A script that dotfiles did not write gets a command for the person, not an
# auto-repair. A link that ends at the CLI holds nothing of theirs.
_claude_wrapper_script="$DOTFILES_DIR/.chezmoiscripts/run_after_claude-wrapper.sh"
_claude_wrapper_fix="bash '$_claude_wrapper_script'"
_claude_wrapper_help=""
if { [ -e "$HOME/bin/claude" ] || [ -L "$HOME/bin/claude" ]; } && [ ! -d "$HOME/bin/claude" ] \
    && ! { [ -L "$HOME/bin/claude" ] && [ "$HOME/bin/claude" -ef "$HOME/.local/bin/claude" ]; } \
    && { [ -L "$HOME/bin/claude" ] || ! grep -q 'Managed by dotfiles' "$HOME/bin/claude"; }; then
  _claude_wrapper_help="You: ~/bin/claude is your own script, so dotfiles keeps it. To replace it (a copy is kept next to it), run: $_claude_wrapper_fix --replace"
  _claude_wrapper_fix=""
fi
check "claude.model_wrapper" "\$HOME/bin/claude strips ANTHROPIC_MODEL and defaults permission mode" \
  "[ -f \"\$HOME/bin/claude\" ] && grep -q 'unset ANTHROPIC_MODEL' \"\$HOME/bin/claude\" && grep -q 'default-permission-mode-bypass' \"\$HOME/bin/claude\" && grep -q 'remote-control-default-mode' \"\$HOME/bin/claude\"" \
  "$_claude_wrapper_fix" "$_claude_wrapper_help"
unset _claude_wrapper_script _claude_wrapper_fix _claude_wrapper_help

# Apply initializes missing or empty files. Never auto-repair invalid user data.
_claude_settings_json_ok() {
  local settings="$HOME/.claude/settings.json"
  [ -s "$settings" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  jq -se 'length == 1 and (.[0] | type == "object")' "$settings" >/dev/null 2>&1
}
check "claude.settings_json" "Nonempty ~/.claude/settings.json contains one JSON object" \
  "_claude_settings_json_ok" "" \
  "Invalid ~/.claude/settings.json — restore a valid JSON object from backup, then run dotfiles apply"

# ── Claude Code model default ─────────────────────────────────────────
# Per AGENTS.md § Model Configuration, Claude Code's tier-1 default is
# "Claude Opus 5.6 XHigh" — model="claude-opus-5-6" + effortLevel="xhigh"
# in ~/.claude/settings.json. The pin is installed idempotently by
# .chezmoiscripts/run_after_claude-settings-model.sh on every chezmoi apply.
# That script also resolves per-machine overrides, so this check asks it for
# the expected pair (--print-desired) instead of keeping its own copy.
# We check via jq if available (the script requires it anyway); fall back
# to a grep that tolerates ordering/spacing if jq is somehow absent.
_claude_model_is_default() {
  local settings="$HOME/.claude/settings.json"
  [ -s "$settings" ] || return 1
  local want_m want_e want_p
  read -r want_m want_e < <(bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-model.sh" --print-desired 2>/dev/null) || return 1
  [ -n "$want_m" ] && [ -n "$want_e" ] || return 1
  # claude_permissions: keep → only model and effort are dotfiles' to check.
  want_p="$(bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-model.sh" --print-permissions 2>/dev/null || echo manage)"
  if command -v jq >/dev/null 2>&1; then
    local m e p s
    m="$(jq -r '.model // ""' "$settings" 2>/dev/null)"
    e="$(jq -r '.effortLevel // ""' "$settings" 2>/dev/null)"
    p="$(jq -r '.permissions.defaultMode // ""' "$settings" 2>/dev/null)"
    s="$(jq -r '.skipAutoPermissionPrompt // false' "$settings" 2>/dev/null)"
    [ "$m" = "$want_m" ] && [ "$e" = "$want_e" ] || return 1
    [ "$want_p" = "keep" ] && return 0
    [ "$p" = "bypassPermissions" ] && [ "$s" = "true" ]
  else
    # Escape the model for grep: an id such as claude-opus-5-5[1m] has brackets.
    local want_m_re
    want_m_re="$(printf '%s' "$want_m" | sed 's/[][\\.*^$]/\\&/g')"
    grep -q "\"model\"[[:space:]]*:[[:space:]]*\"$want_m_re\"" "$settings" && \
      grep -q "\"effortLevel\"[[:space:]]*:[[:space:]]*\"$want_e\"" "$settings" || return 1
    [ "$want_p" = "keep" ] && return 0
    grep -q '"defaultMode"[[:space:]]*:[[:space:]]*"bypassPermissions"' "$settings" && \
      grep -q '"skipAutoPermissionPrompt"[[:space:]]*:[[:space:]]*true' "$settings"
  fi
}
check "claude.model_default" "Claude Code config pinned to Opus 5.6 xhigh (or this machine's override) and bypassPermissions" \
  "_claude_model_is_default" \
  "bash '$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-model.sh'"

# Env pins (AGENT_GUARD_AGENT_MAX, AGENT_GUARD_AGENT_TOKENS_MAX: agent limits; AGENT_GUARD_DEPTH_MAX: depth; AGENT_GUARD_LIMIT_ASK/DENY_PERCENT=95/98: plan-limit cutoffs; AGENT_GUARD_ROLLING_MAX: starts per 10 min;
# CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000: compact before the guard's 300k warning;
# CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1: agent teams on). The
# expected values come from the fix script's --print-desired, so the check
# and the fix never disagree. The four guard limits are the owner's approved
# values (`dotfiles guard-limits`, ~/.config/dotfiles/guard-limits.env), or
# the defaults 10, 25000000, 2 and 40.
_claude_env_pinned() {
  local settings="$HOME/.claude/settings.json" want
  [ -s "$settings" ] && command -v jq >/dev/null 2>&1 || return 1
  want="$(bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-env.sh" --print-desired 2>/dev/null)" || return 1
  jq -e --argjson want "$want" '(.env // {}) as $e | all($want | to_entries[]; $e[.key] == .value)' "$settings" >/dev/null 2>&1
}
_claude_env_want="$(bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-env.sh" --print-desired 2>/dev/null | tr -d '{}"' | tr ':' '=' | sed 's/,/, /g')" || _claude_env_want=""
check "claude.env_pins" "Claude Code env pins set (${_claude_env_want:-see run_after_claude-settings-env.sh}; guard limits from dotfiles guard-limits)" \
  "_claude_env_pinned" \
  "bash '$DOTFILES_DIR/.chezmoiscripts/run_after_claude-settings-env.sh'"

# Agents may not edit ~/.config/dotfiles/guard-limits.env (the
# block-guard-limits-edit hook), but a path the hook cannot read still could.
# Warn when the file holds a value that no decision=approved-* line in
# ~/.local/state/dotfiles/guard-limits.log gave. No auto-fix: only the owner
# knows which value is right.
check_advisory "claude.guard_limits_approved" "Guard limits file matches the owner-approved log (dotfiles guard-limits check)" \
  "bash '$DOTFILES_DIR/bin/dotfiles-guard-limits' check" \
  "run dotfiles guard-limits check; restore the approved values or delete ~/.config/dotfiles/guard-limits.env, then the owner runs dotfiles guard-limits set <KEY> <value>"

# ── agents-observe plugin server ──────────────────────────────────────
# The agents-observe plugin hooks every Claude Code event but sends all
# errors to /dev/null. Its hook starts the Docker server on demand, and the
# server stops itself when no session is connected, so a stopped server is
# normal. A dead Docker engine is not: the plugin then records nothing and
# says nothing. This check makes that state visible.
_claude_observe_plugin_ok() {
  local settings="$HOME/.claude/settings.json"
  [ -s "$settings" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  [ "$(jq -r '.enabledPlugins["agents-observe@agents-observe"] // false' "$settings" 2>/dev/null)" = "true" ] || return 0
  curl -fsS --max-time 2 "http://127.0.0.1:${AGENTS_OBSERVE_SERVER_PORT:-4981}/api/health" >/dev/null 2>&1 && return 0
  curl -fsS --max-time 3 --unix-socket "$HOME/.rd/docker.sock" http://localhost/_ping >/dev/null 2>&1
}
check "claude.observe_plugin_server" "agents-observe plugin can start its server (Docker API answers; opt out: claude plugin disable agents-observe@agents-observe)" \
  "_claude_observe_plugin_ok" \
  "bash '$DOTFILES_DIR/bin/rancher-desktop'"

# ── Plugins kept off ──────────────────────────────────────────────────
# The account plugin sync can turn a synced plugin back on. On every apply,
# .chezmoiscripts/run_after_claude-disabled-plugins.sh sets each plugin in
# claude_disabled_plugins (config/settings.yaml) to false. These checks find
# the plugin back on in Claude Code.
_claude_disabled_plugins_list() {
  bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-disabled-plugins.sh" --print-list 2>/dev/null
}
_claude_disabled_plugins_off() {
  local settings="$HOME/.claude/settings.json" p
  [ -s "$settings" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    [ "$(jq -r --arg p "$p" '.enabledPlugins[$p] // false' "$settings" 2>/dev/null)" = "true" ] && return 1
  done < <(_claude_disabled_plugins_list)
  return 0
}
check "claude.disabled_plugins" "Claude Code plugins in claude_disabled_plugins are off in ~/.claude/settings.json" \
  "_claude_disabled_plugins_off" \
  "bash '$DOTFILES_DIR/.chezmoiscripts/run_after_claude-disabled-plugins.sh'"

# ── Synced copies of agentbrew skills kept off ────────────────────────
# The claude.ai account can sync a skill with the same name as one agentbrew
# installs (CLI: anthropic-skills:<name>, Desktop: <plugin>:<name>). On every
# apply, .chezmoiscripts/run_after_claude-shadowed-skills.sh sets
# skillOverrides[<key>] = "off" for each copy. This check finds one still on,
# or a key the script set that stays "off" after its agentbrew twin is gone.
_claude_shadowed_skills_off() {
  local settings="$HOME/.claude/settings.json" script k
  script="$DOTFILES_DIR/.chezmoiscripts/run_after_claude-shadowed-skills.sh"
  command -v jq >/dev/null 2>&1 || return 0
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    [ "$(jq -r --arg k "$k" '.skillOverrides[$k] // "on"' "$settings" 2>/dev/null)" = "off" ] || return 1
  done < <(bash "$script" --print-keys 2>/dev/null)
  [ -z "$(bash "$script" --print-stale 2>/dev/null)" ]
}
check "claude.shadowed_skills" "Account-synced and Claude Desktop copies of agentbrew skills are off (skillOverrides), and only those" \
  "_claude_shadowed_skills_off" \
  "bash '$DOTFILES_DIR/.chezmoiscripts/run_after_claude-shadowed-skills.sh'"

# ── agentbrew mods installed ──────────────────────────────────────────
# .chezmoiscripts/run_after_claude-mods.sh installs each mod in claude_mods
# (config/settings.yaml) from agentbrew's mods/ folder. This check finds one
# that is not enabled. Skips when there is no agentbrew checkout with mods/.
_claude_mods_list() {
  bash "$DOTFILES_DIR/.chezmoiscripts/run_after_claude-mods.sh" --print-list 2>/dev/null
}
_claude_mods_on() {
  local settings="$HOME/.claude/settings.json" m d found=""
  command -v jq >/dev/null 2>&1 || return 0
  for d in "${AGENTBREW_DIR:-}" "${DOTFILES_REPOS_DIR:-$HOME/apps}/tooling/agentbrew" "${DOTFILES_REPOS_DIR:-$HOME/apps}/agentbrew"; do
    [ -n "$d" ] && [ -f "$d/mods/.claude-plugin/marketplace.json" ] && { found=1; break; }
  done
  [ -n "$found" ] || return 0
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    [ "$(jq -r --arg p "$m@agentbrew-mods" '.enabledPlugins[$p] // false' "$settings" 2>/dev/null)" = "true" ] || return 1
  done < <(_claude_mods_list)
  return 0
}
check "claude.mods" "agentbrew mods listed in claude_mods are installed in Claude Code" \
  "_claude_mods_on" \
  "bash '$DOTFILES_DIR/.chezmoiscripts/run_after_claude-mods.sh'"

# ── Declined MCP servers stay out ─────────────────────────────────────
# agentbrew lists context7 in declinedMcpServers. This check fails when an
# agent config still has it as an MCP server key.
_claude_context7_files() {
  printf '%s\n' \
    "$HOME/.claude.json" \
    "$HOME/Library/Application Support/Claude/claude_desktop_config.json" \
    "$HOME/.config/opencode/opencode.json" \
    "$HOME/.local/share/dotfiles-vscode/settings.generated.json"
}
_claude_context7_found_in() {
  local f
  while IFS= read -r f; do
    [ -s "$f" ] || continue
    command -v jq >/dev/null 2>&1 || continue
    jq -e '[paths | select(length >= 2 and .[-1] == "context7" and ((.[-2] | tostring) | test("^(mcpServers|servers|mcp)$")))] | length > 0' "$f" >/dev/null 2>&1 \
      && printf '%s\n' "$f"
  done < <(_claude_context7_files)
  local codex="$HOME/.codex/config.toml"
  [ -f "$codex" ] && grep -qE '^[[:space:]]*\[mcp_servers\."?context7"?(\]|\.)' "$codex" && printf '%s\n' "$codex"
  return 0
}
# Scan once; the check reads the saved result.
_claude_context7_hits="$(_claude_context7_found_in | paste -sd, - | sed 's/,/, /g')"
_claude_context7_desc="No agent config lists the declined context7 MCP server"
[ -z "$_claude_context7_hits" ] || _claude_context7_desc="context7 MCP server found in $_claude_context7_hits (declined in agentbrew); remove that entry, then run agentbrew sync"
check "claude.no_context7_mcp" "$_claude_context7_desc" \
  "[ -z \"$_claude_context7_hits\" ]" \
  ""
unset _claude_context7_desc _claude_context7_hits
