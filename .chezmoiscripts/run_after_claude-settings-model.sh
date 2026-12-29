#!/bin/bash
# Pin Claude Code's default model and permission mode in ~/.claude/settings.json.
#
# Per AGENTS.md § Model Configuration, Claude Code's tier-1 default is
# "Claude Opus 5.6 XHigh" — which Claude Code expresses as:
#   - model:       "claude-opus-5-6"   (rejects effort suffixes such as -max)
#   - effortLevel: "xhigh"             (persistable: low/medium/high/xhigh; max is in-session only)
#
# Keep these values equal to defaultModel/defaultEffort in Agentfile.yaml.
# One machine or an org overlay can pick another pair without editing this
# file: see the override block below.
# agentbrew writes the same keys; this pin covers machines where agentbrew
# cannot run (tests/claude-model-agentfile-consistency.bats).
#
# ~/.claude/settings.json is owned by Claude Code itself — it writes hooks,
# MCPs, plugins, etc. into the same file. We use `jq` to merge in just the
# model/permission keys, preserving every other field. Runs after every chezmoi
# apply. Idempotent.
#
# The ~/bin/claude wrapper installed by run_after_claude-wrapper.sh strips
# ANTHROPIC_MODEL env leaks (different concern); this script is the
# config-file source of truth for which model Claude Code launches with.
set -euo pipefail

_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd 2>/dev/null || true)"
if [ -f "$_script_dir/lib/dotfiles-endpoint-paths.sh" ]; then
  # shellcheck source=../lib/dotfiles-endpoint-paths.sh
  source "$_script_dir/lib/dotfiles-endpoint-paths.sh"
  dotfiles_prepend_endpoint_tool_paths "$_script_dir/bin"
fi
unset _script_dir

SETTINGS="$HOME/.claude/settings.json"
DESIRED_MODEL="claude-opus-5-6"
DESIRED_EFFORT="xhigh"
DESIRED_PERMISSION_MODE="bypassPermissions"

# Per-machine override. Env wins over chezmoi data, key by key; an unset key
# keeps the base default above.
#   env:          DOTFILES_CLAUDE_MODEL, DOTFILES_CLAUDE_EFFORT, DOTFILES_CLAUDE_PERMISSIONS
#   chezmoi data: claude_model, claude_effort, claude_permissions (~/.config/chezmoi/chezmoi.yaml)
# claude_permissions: manage (default) pins bypassPermissions and grants each
# top-level MCP server; keep leaves the person's permission settings and prompts alone.
_data_model=""
_data_effort=""
_data_permissions=""
if { [ -z "${DOTFILES_CLAUDE_MODEL:-}" ] || [ -z "${DOTFILES_CLAUDE_EFFORT:-}" ] || [ -z "${DOTFILES_CLAUDE_PERMISSIONS:-}" ]; } \
  && command -v chezmoi >/dev/null 2>&1; then
  IFS='|' read -r _data_model _data_effort _data_permissions < <(
    chezmoi execute-template '{{ dig "claude_model" "" . }}|{{ dig "claude_effort" "" . }}|{{ dig "claude_permissions" "" . }}' 2>/dev/null || true
  ) || true
fi
PERMISSIONS_MODE="${DOTFILES_CLAUDE_PERMISSIONS:-${_data_permissions:-manage}}"
case "$PERMISSIONS_MODE" in
  manage|keep) ;;
  *) echo "⚠ claude_permissions '$PERMISSIONS_MODE' is not manage or keep — using manage" >&2; PERMISSIONS_MODE="manage" ;;
esac
unset _data_permissions
DESIRED_MODEL="${DOTFILES_CLAUDE_MODEL:-${_data_model:-$DESIRED_MODEL}}"
_effort="${DOTFILES_CLAUDE_EFFORT:-${_data_effort:-$DESIRED_EFFORT}}"
# Only the keys this Mac overrides (lib/claude-model-layer.sh); empty = unset.
_override_model="${DOTFILES_CLAUDE_MODEL:-${_data_model:-}}"
_override_effort=""
case "$_effort" in
  low|medium|high|xhigh)
    DESIRED_EFFORT="$_effort"
    _override_effort="${DOTFILES_CLAUDE_EFFORT:-${_data_effort:-}}" ;;
  *) echo "⚠ Claude effort '$_effort' is not persistable (low/medium/high/xhigh) — keeping $DESIRED_EFFORT" >&2 ;;
esac
unset _data_model _data_effort _effort

# modules/claude/doctor.sh reads the resolved pair here, so check and fix agree.
if [ "${1:-}" = "--print-desired" ]; then
  printf '%s %s\n' "$DESIRED_MODEL" "$DESIRED_EFFORT"
  exit 0
fi
# The ~/bin/claude wrapper and the doctor read the permission mode here too.
if [ "${1:-}" = "--print-permissions" ]; then
  printf '%s\n' "$PERMISSIONS_MODE"
  exit 0
fi
if [ "${1:-}" = "--print-override" ]; then
  printf '%s|%s\n' "$_override_model" "$_override_effort"
  exit 0
fi
unset _override_model _override_effort

# Skip if Claude Code isn't installed (no ~/.local/bin/claude binary).
[ -e "$HOME/.local/bin/claude" ] || exit 0

# Skip if jq isn't available — better to no-op than to corrupt the file.
command -v jq >/dev/null 2>&1 || {
  echo "✗ jq missing — cannot safely merge ~/.claude/settings.json (install jq via Brewfile)"
  exit 0
}

mkdir -p "$HOME/.claude"

# Both the model pin and the MCP-only sync must rename over the target.
if [ -L "$SETTINGS" ]; then
  SETTINGS="$(readlink -f "$SETTINGS")"
fi

# Validate and merge the same bytes. Each write owns a fresh snapshot.
_skip_settings() {
  echo "⚠ $1. $2 and retry dotfiles apply." >&2
  exit 0
}

SNAPSHOT="$(mktemp "$(dirname "$SETTINGS")/.settings.snapshot.XXXXXX" 2>/dev/null)" ||
  _skip_settings "Cannot create a snapshot of $SETTINGS" "Check directory permissions and free space"
TMP=""
trap 'rm -f "$SNAPSHOT" "$TMP"' EXIT
RETRY_SETTINGS=true
if [ "${1:-}" = --retry-settings ]; then RETRY_SETTINGS=false; fi

_read_settings() {
  if [ -e "$SETTINGS" ]; then
    HAD_SETTINGS=true
    if [ ! -f "$SETTINGS" ] || ! cat "$SETTINGS" > "$SNAPSHOT" 2>/dev/null; then
      _skip_settings "Cannot copy $SETTINGS to a snapshot" "Check read permission and free space"
    fi
  else
    HAD_SETTINGS=false
    : > "$SNAPSHOT"
  fi
}

_install_settings() {
  if [ -e "$SETTINGS" ]; then
    chmod "$(stat -c '%a' "$SETTINGS" 2>/dev/null || stat -f '%Lp' "$SETTINGS")" "$TMP"
  fi
  if { "$HAD_SETTINGS" && ! cmp -s "$SNAPSHOT" "$SETTINGS"; } ||
     { ! "$HAD_SETTINGS" && [ -e "$SETTINGS" ]; }; then
    if $RETRY_SETTINGS; then
      # Restart both checks with a fresh snapshot, including on a grant-only write.
      bash "${BASH_SOURCE[0]}" --retry-settings
      exit 0
    fi
    _skip_settings "$SETTINGS changed during the merge" "Finish editing"
  fi
  # Another writer can still save between the comparison and this rename.
  mv "$TMP" "$SETTINGS"
  TMP=""
}

_new_settings_tmp() {
  TMP="$(mktemp "$(dirname "$SETTINGS")/.settings.json.XXXXXX" 2>/dev/null)" ||
    _skip_settings "Cannot create a temporary file for $SETTINGS" "Check directory permissions and free space"
}

# Read current state, defaulting to {} if file missing/empty.
_read_settings
if [ -s "$SNAPSHOT" ]; then
  jq -se 'length == 1 and (.[0] | type == "object")' "$SNAPSHOT" >/dev/null 2>&1 || {
    echo "⚠ $SETTINGS is not a single JSON object — refusing to overwrite it. Restore one JSON object and retry." >&2
    exit 0
  }
  CURRENT="$(cat "$SNAPSHOT")"
else
  CURRENT="{}"
fi

_sync_claude_mcp_permissions() {
  [ "$PERMISSIONS_MODE" = "keep" ] && return 0
  local claude_json="$HOME/.claude.json" grants
  [ -f "$claude_json" ] || return 0
  if ! grants="$(jq -cse '
      select(length == 1 and (.[0] | type == "object") and
        (.[0].mcpServers | type == "object" or type == "null")) |
      .[0].mcpServers // {} | keys | map("mcp__" + . + "__*")
    ' "$claude_json" 2>/dev/null)"; then
    echo "⚠ Cannot read server settings in ~/.claude.json — skipping MCP permission sync" >&2
    return 0
  fi
  _new_settings_tmp
  # A prefix cannot tell us who added a grant. Append only missing wildcards.
  # Read the grant array and the entire settings file before writing.
  _read_settings
  if ! jq -s '
    if length == 2 and (.[1] | type == "object") then .
    else error("expected one settings object") end |
    .[0] as $desired | .[1] |
    (.permissions.allow // []) as $current |
    ($desired - $current) as $missing |
    select($missing != []) |
    .permissions.allow = ($current + $missing)
  ' - "$SNAPSHOT" <<< "$grants" > "$TMP" 2>/dev/null; then
    echo "✗ Cannot merge MCP grants into $SETTINGS. Restore one JSON object with a valid permissions list and retry." >&2
    exit 1
  fi
  [ -s "$TMP" ] || return 0
  jq -e . "$TMP" >/dev/null 2>&1 || {
    echo "✗ jq produced invalid JSON — refusing to merge MCP permissions into $SETTINGS"
    exit 1
  }
  _install_settings
  echo "✓ Claude Code MCP permission grants synced from ~/.claude.json"
}

# Check if model pin already correct — skip model write but still sync MCP grants.
CURRENT_MODEL="$(printf '%s' "$CURRENT" | jq -r '.model // ""')"
CURRENT_EFFORT="$(printf '%s' "$CURRENT" | jq -r '.effortLevel // ""')"
CURRENT_PERMISSION_MODE="$(printf '%s' "$CURRENT" | jq -r '.permissions.defaultMode // ""')"
CURRENT_SKIP_AUTO_PROMPT="$(printf '%s' "$CURRENT" | jq -r '.skipAutoPermissionPrompt // false')"
_permissions_current=1
if [ "$PERMISSIONS_MODE" = "manage" ] \
  && { [ "$CURRENT_PERMISSION_MODE" != "$DESIRED_PERMISSION_MODE" ] || [ "$CURRENT_SKIP_AUTO_PROMPT" != "true" ]; }; then
  _permissions_current=0
fi
if [ "$CURRENT_MODEL" = "$DESIRED_MODEL" ] \
  && [ "$CURRENT_EFFORT" = "$DESIRED_EFFORT" ] \
  && [ "$_permissions_current" = "1" ]; then
  _sync_claude_mcp_permissions
  exit 0
fi

# Merge: set model and permission defaults, preserve everything else.
# `--arg` for safe string interpolation. Atomic write via tmp file.
_new_settings_tmp
if [ "$PERMISSIONS_MODE" = "keep" ]; then
  printf '%s' "$CURRENT" \
    | jq --arg model "$DESIRED_MODEL" --arg effort "$DESIRED_EFFORT" '.model = $model | .effortLevel = $effort' \
    > "$TMP"
else
  printf '%s' "$CURRENT" \
    | jq --arg model "$DESIRED_MODEL" --arg effort "$DESIRED_EFFORT" --arg permissionMode "$DESIRED_PERMISSION_MODE" \
         '.model = $model | .effortLevel = $effort | .permissions.defaultMode = $permissionMode | .skipAutoPermissionPrompt = true' \
    > "$TMP"
fi

# Sanity-check the result parses as JSON before installing.
jq -e . "$TMP" >/dev/null 2>&1 || {
  echo "✗ jq produced invalid JSON — refusing to overwrite $SETTINGS"
  exit 1
}

_install_settings
if [ "$PERMISSIONS_MODE" = "keep" ]; then
  echo "✓ Claude Code settings.json pinned: model=$DESIRED_MODEL, effortLevel=$DESIRED_EFFORT (permissions kept)"
else
  echo "✓ Claude Code settings.json pinned: model=$DESIRED_MODEL, effortLevel=$DESIRED_EFFORT, permissionMode=$DESIRED_PERMISSION_MODE"
fi

_sync_claude_mcp_permissions
