#!/bin/bash
# Doctor checks for agentbrew module
# Agent config (MCP, skills, rules) is managed by agentbrew, not dotfiles.
# These checks verify agentbrew is installed, the Agentfile exists, and state is in sync.

AGENTFILE="$DOTFILES_DIR/Agentfile.yaml"

_agentbrew_cli_available() {
  command -v agentbrew >/dev/null 2>&1
}
check "agentbrew.cli_available" "agentbrew CLI available" \
  "_agentbrew_cli_available" ""

_agentbrew_hook_ids() {
  local hooks
  hooks="$(yq -o=json '.hooks' "$1")" || return 1
  jq -er '
    select(type == "array" and all(.[];
      type == "object" and (.id | type == "string" and test("^[A-Za-z0-9._-]+$"))
    ))
    | map(.id) | unique | join("\n")
  ' <<< "$hooks"
}

_agentbrew_path_has_checkout_hooks() {
  local path_cli checkout checkout_ids path_ids
  command -v yq >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 0
  [ -r "$DOTFILES_DIR/lib/agentbrew-locate.sh" ] || return 0
  # shellcheck source=../../lib/agentbrew-locate.sh
  source "$DOTFILES_DIR/lib/agentbrew-locate.sh"
  checkout="$(agentbrew_locate)" || return 0
  [ -x "$checkout/dist/cli.js" ] || return 0

  path_cli="${_dotfiles_doctor_agentbrew_on_path-$(type -P agentbrew)}" || return 0
  [ -x "$path_cli" ] || return 0
  path_cli="$(realpath "$path_cli")" || return 0
  case "$path_cli" in */dist/cli.js) ;; *) return 0 ;; esac
  [ "$path_cli" -ef "$checkout/dist/cli.js" ] && return 0

  # A warning requires two readable manifests with valid hook IDs.
  checkout_ids="$(_agentbrew_hook_ids "$checkout/hooks/manifest.yaml")" || return 0
  path_ids="$(_agentbrew_hook_ids "${path_cli%/dist/cli.js}/hooks/manifest.yaml")" || return 0
  [ -z "$(LC_ALL=C comm -23 <(printf '%s\n' "$checkout_ids") <(printf '%s\n' "$path_ids"))" ]
}

printf -v _agentbrew_repair_cli '%q' "$DOTFILES_DIR/bin/agentbrew"
check_advisory "agentbrew.path_hook_coverage" "Agentbrew PATH hook coverage" \
  "_agentbrew_path_has_checkout_hooks" \
  "Use the checkout shim. Run: cd \"\$HOME\" && $_agentbrew_repair_cli sync --no-recommended --agentfile \"\$HOME/.config/agentbrew/Agentfile.yaml\" && $_agentbrew_repair_cli hooks verify --agent claude-code --json"
unset _agentbrew_repair_cli

check "agentbrew.agentfile_exists" "Agentfile.yaml in dotfiles" \
  "[ -f '$AGENTFILE' ]" ""

check "agentbrew.initialized" "agentbrew state initialized" \
  "[ -f '$HOME/.config/agentbrew/state.yaml' ]" \
  "agentbrew init"

check "agentbrew.global_agentfile" "global Agentfile exists" \
  "[ -f '$HOME/.config/agentbrew/Agentfile.yaml' ] || [ -f '$HOME/.config/agentbrew/Agentfile' ]" \
  "bash '$DOTFILES_DIR/.chezmoiscripts/run_after_agentbrew-sync.sh'"

# Runs the plugin Agentfile filter (lib/agentfile-layers.sh) once per doctor run:
# _agentbrew_plugin_kept holds the plugin Agentfiles apply merges, and
# _agentbrew_plugin_problem what it skips and why.
_agentbrew_plugin_layers_done="" _agentbrew_plugin_kept="" _agentbrew_plugin_problem=""
_agentbrew_plugin_layers_once() {
  local _plib errf pairs mode=""
  [ -z "$_agentbrew_plugin_layers_done" ] || return 0
  _agentbrew_plugin_layers_done=1
  [ -f "$DOTFILES_DIR/lib/agentfile-layers.sh" ] && [ -f "$DOTFILES_DIR/lib/plugin-extensions.sh" ] &&
    command -v yq >/dev/null 2>&1 || return 0
  for _plib in plugin plugin-capabilities plugin-extensions agentfile-layers; do
    # shellcheck source=/dev/null
    source "$DOTFILES_DIR/lib/$_plib.sh"
  done
  if ! pairs="$(plugin_agentfile_pairs "$@")"; then
    _agentbrew_plugin_problem="cannot read the registered plugin Agentfiles"
    return 1
  fi
  [ -n "$pairs" ] || return 0
  [ "${1:-}" != snapshot ] || [ ! -s "${2:-}" ] || mode=required
  if ! errf="$(mktemp "${TMPDIR:-/tmp}/dotfiles-plugin-agentfiles.XXXXXX" 2>/dev/null)"; then
    _agentbrew_plugin_problem="cannot check plugin Agentfiles (no temp file)"
    [ "$mode" != required ] || return 1
    return 0
  fi
  local agentbrew_layer_cli=agentbrew
  if [ -f "$DOTFILES_DIR/lib/agentbrew-locate.sh" ]; then
    # shellcheck source=../../lib/agentbrew-locate.sh
    source "$DOTFILES_DIR/lib/agentbrew-locate.sh"
    agentbrew_layer_cli="$(agentbrew_resolve_cli)" || agentbrew_layer_cli=agentbrew
  fi
  if ! _agentbrew_plugin_kept="$(printf '%s\n' "$pairs" |
      AGENTFILE_AGENTBREW_CMD="$agentbrew_layer_cli" agentfile_plugin_layers "$AGENTFILE" "$mode" 2>"$errf")"; then
    rm -f "$errf"
    _agentbrew_plugin_problem="cannot check the plugin Agentfiles"
    return 1
  fi
  _agentbrew_plugin_problem="$(sed 's/^⚠ //' "$errf" | paste -sd ' ' - | sed 's/  */ /g')"
  rm -f "$errf"
}

# _agentbrew_global_agentfile_in_sync [--write]: succeeds when the global
# Agentfile equals the merge apply would write. With --write (the --fix),
# a drifted file is replaced by that merge (#299). Sync also runs when this
# Mac has an explicit Claude model override, so a matching Agentfile can
# still repair downstream settings (#1429). The sync runs in the background
# (logs/agentbrew-sync-fix.log).
_agentbrew_global_agentfile_in_sync() (
  local write=false
  [ "${1:-}" = --write ] && write=true
  command -v agentbrew >/dev/null 2>&1 || return 0
  local merge_help
  merge_help="$(agentbrew agentfile merge --help 2>&1 || true)"
  grep -q 'agentbrew agentfile merge' <<< "$merge_help" || return 0

  local global_agentfile="$HOME/.config/agentbrew/Agentfile.yaml"
  [ -f "$global_agentfile" ] || return 0

  local paths=()
  [ -f "$AGENTFILE" ] && paths+=("$AGENTFILE")

  # Company plugins can add shipped and per-user Agentfile layers.
  if [ -f "$DOTFILES_DIR/lib/plugin-extensions.sh" ] && [ -f "$DOTFILES_DIR/lib/agentfile-layers.sh" ] &&
     command -v yq >/dev/null 2>&1; then
    local _plib _pf plugin_receipt=""
    for _plib in plugin plugin-capabilities plugin-extensions agentfile-layers; do
      # shellcheck source=/dev/null
      source "$DOTFILES_DIR/lib/$_plib.sh"
    done
    # Keep the same per-user bytes through the filter and the final merge.
    if [ -f "$(plugin_lock_file)" ]; then
      plugin_receipt="$(_agentfile_local_tmp)" || plugin_receipt=""
      trap 'plugin_agentfile_cleanup "$plugin_receipt"' EXIT
    fi
    _agentbrew_plugin_layers_done="" _agentbrew_plugin_kept="" _agentbrew_plugin_problem=""
    _agentbrew_plugin_layers_once snapshot "$plugin_receipt" || return 1
    while IFS= read -r _pf; do
      [ -n "$_pf" ] && paths+=("$_pf")
    done <<< "$_agentbrew_plugin_kept"
  fi
  # Match run_after_agentbrew-sync.sh: same optional layers, same helper.
  if [ -f "$DOTFILES_DIR/lib/agentfile-layers.sh" ]; then
    # shellcheck source=../lib/agentfile-layers.sh
    source "$DOTFILES_DIR/lib/agentfile-layers.sh"
    local _layer
    while IFS= read -r _layer; do
      [ -n "$_layer" ] && paths+=("$_layer")
    done < <(agentfile_optional_layers "$DOTFILES_DIR")
  fi
  [ "${#paths[@]}" -gt 0 ] || return 0

  local expected status layer="" model_override=false
  # Match run_after_agentbrew-sync.sh: this Mac's Claude model/effort goes last.
  if [ -f "$DOTFILES_DIR/lib/claude-model-layer.sh" ]; then
    # shellcheck source=../lib/claude-model-layer.sh
    source "$DOTFILES_DIR/lib/claude-model-layer.sh"
    layer="$(mktemp "${TMPDIR:-/tmp}/dotfiles-claude-model.XXXXXX")" || return 1
    if claude_model_layer_write "$layer"; then
      paths+=("$layer")
      if $write && grep -q '^defaultModel: ' "$layer"; then model_override=true; fi
    else
      rm -f "$layer"
      layer=""
    fi
  fi
  expected="$(mktemp "${TMPDIR:-/tmp}/agentbrew-agentfile.XXXXXX")" || return 1
  if ! agentbrew agentfile merge "${paths[@]}" --output "$expected" >/dev/null 2>&1; then
    rm -f "$expected" "$layer"
    return 1
  fi
  cmp -s "$expected" "$global_agentfile"
  status=$?
  rm -f "$layer"
  if $write && { [ "$status" -ne 0 ] || "$model_override"; }; then
    local log="$HOME/.local/share/dotfiles/logs/agentbrew-sync-fix.log" next
    local lock="$HOME/.local/state/dotfiles/agentbrew-sync-fix.lock"
    if [ "$status" -ne 0 ]; then
      # Write next to the target so a rename cannot leave half a file.
      next="$(mktemp "$(dirname "$global_agentfile")/.Agentfile.yaml.XXXXXX")" &&
        cat "$expected" > "$next" && chmod 644 "$next" && mv -f "$next" "$global_agentfile" || {
        rm -f "$expected" "${next:-}"
        return 1
      }
    fi
    rm -f "$expected"
    mkdir -p "$(dirname "$log")" "$(dirname "$lock")"
    # A redirect that fails would stop the child before it can free the lock.
    if ! true 2>/dev/null >> "$log"; then
      echo "cannot open $log; the sync runs without a log" >&2
      log=/dev/null
    fi
    # A lock whose sync is gone is free at once, and any lock after an hour.
    if { [ -s "$lock.pid" ] && ! kill -0 "$(cat "$lock.pid" 2>/dev/null)" 2>/dev/null; } ||
      [ -n "$(find "$lock" -maxdepth 0 -mmin +60 2>/dev/null)" ]; then
      rm -f "$lock.pid"
      rmdir "$lock" 2>/dev/null
    fi
    if mkdir "$lock" 2>/dev/null; then
      rm -f "$lock.pid"
      # The sync must read the checkout this check read.
      CHEZMOI_SOURCE_DIR="$DOTFILES_DIR" nohup bash -c 'trap "rm -f \"$1.pid\"; rmdir \"$1\"" EXIT; bash "$2"' _ "$lock" \
        "$DOTFILES_DIR/.chezmoiscripts/run_after_agentbrew-sync.sh" >> "$log" 2>&1 < /dev/null &
      echo "$!" > "$lock.pid"
    fi
    return 0
  fi
  rm -f "$expected"
  return "$status"
)

check "agentbrew.global_agentfile_in_sync" "global Agentfile matches dotfiles/overlay merge" \
  "_agentbrew_global_agentfile_in_sync" \
  "bash '$DOTFILES_DIR/bin/dotfiles-agentfile-resync'"

# True while the sync that a repair queued is still a live process.
_agentbrew_sync_running() {
  local lock="$HOME/.local/state/dotfiles/agentbrew-sync-fix.lock" pid
  [ -d "$lock" ] && pid="$(cat "$lock.pid" 2>/dev/null)" && [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

# A matching global Agentfile says nothing about Claude's own settings, so
# this compares them with this Mac's model choice (#1489). No agentbrew start.
# Returns 75 after a repair whose sync has not ended.
_agentbrew_claude_model_in_sync() (
  local settings="$HOME/.claude/settings.json" global="$HOME/.config/agentbrew/Agentfile.yaml"
  [ -f "$settings" ] && [ -f "$global" ] && [ -f "$DOTFILES_DIR/lib/claude-model-layer.sh" ] || return 0

  local layer want
  # shellcheck source=../lib/claude-model-layer.sh
  source "$DOTFILES_DIR/lib/claude-model-layer.sh"
  layer="$(mktemp "${TMPDIR:-/tmp}/dotfiles-claude-model.XXXXXX")" || return 1
  claude_model_layer_write "$layer" || { rm -f "$layer"; return 0; }
  want="$(yq -r '.defaultModel // ""' "$layer")"
  rm -f "$layer"
  [ -n "$want" ] || return 0
  # claude.model_default does not read a per-agent override, so a check that
  # wanted it here would turn the model back and forth with that one.
  [ "$(yq -r '(.modelOverrides // {}) | has("claude-code")' "$global" 2>/dev/null)" != true ] || return 0
  [ "$(jq -r '.model // ""' "$settings" 2>/dev/null)" != "$want" ] || return 0
  [ "${DOCTOR_VERIFY_REPAIR:-}" = true ] && _agentbrew_sync_running && return 75
  return 1
)

_agentbrew_claude_model_check() {
  local rc=0
  _agentbrew_claude_model_in_sync || rc=$?
  # shellcheck disable=SC2034 # read by the doctor's _fix
  [ "$rc" -ne 75 ] || DOCTOR_VERIFY_QUEUED="queued, the sync has not ended"
  return "$rc"
}

if command -v yq >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  check "agentbrew.claude_model_in_sync" "Claude uses this Mac's model choice" \
    "_agentbrew_claude_model_check" \
    "bash '$DOTFILES_DIR/bin/dotfiles-agentfile-resync'"
else
  check_advisory "agentbrew.claude_model_in_sync" "Claude model choice not checked: yq or jq is missing" \
    "false" "run dotfiles apply to install yq and jq"
fi

# This Mac's local Agentfile layer (lib/agentfile-layers.sh). A file with an
# error is skipped by apply, so the drift check above still passes; this
# check says why the layer is not in use.
# The problems are computed once here and reused by the check, and not at
# all in --list mode or when the check is overridden (each check starts
# agentbrew).
_agentbrew_local_problems="" _agentbrew_local_note="" _agentbrew_local_unused=""
if [ -f "$DOTFILES_DIR/lib/agentfile-layers.sh" ]; then
  # shellcheck source=../../lib/agentfile-layers.sh
  source "$DOTFILES_DIR/lib/agentfile-layers.sh"
  if [ "${LIST_MODE:-false}" != true ] &&
    ! { declare -F is_overridden >/dev/null && is_overridden "agentbrew.local_agentfile_valid"; }; then
    _agentbrew_local_problems="$(agentfile_local_layer_problems 2>/dev/null)"
    _agentbrew_local_note="$(printf '%s\n' "$_agentbrew_local_problems" | grep -m1 '^note: ' | sed 's/^note: //')"
    _agentbrew_unused_pattern="^warning: [^:]+: agentbrew's merge does not use this key; it is ignored$"
    _agentbrew_local_unused="$(grep -m1 -E "$_agentbrew_unused_pattern" <<< "$_agentbrew_local_problems" || true)"
    _agentbrew_local_problems="$(grep -vE "^note: |$_agentbrew_unused_pattern" <<< "$_agentbrew_local_problems" || true)"
    unset _agentbrew_unused_pattern
  fi
fi
check "agentbrew.local_agentfile_valid" \
  "local Agentfile layer is usable${_agentbrew_local_note:+ ($_agentbrew_local_note)}${_agentbrew_local_unused:+ ($_agentbrew_local_unused)}${_agentbrew_local_problems:+ ($(agentfile_local_layer_path): $(printf '%s\n' "$_agentbrew_local_problems" | head -1))}" \
  "[ -z \"\$_agentbrew_local_problems\" ]" \
  ""

# Company plugin Agentfiles that apply skips because they would take from
# the shared layer (lib/agentfile-layers.sh). Not computed in --list
# mode or when the check is overridden.
if [ "${LIST_MODE:-false}" != true ] &&
  ! { declare -F is_overridden >/dev/null && is_overridden "agentbrew.plugin_agentfile_shared"; }; then
  _agentbrew_plugin_layers_once || true
fi
check "agentbrew.plugin_agentfile_shared" \
  "no plugin Agentfile takes from the shared layer (hooks, excludeAgents, MCP servers, recommended, command, agent, and skill names)${_agentbrew_plugin_problem:+ ($_agentbrew_plugin_problem; fix: give a plugin hook its own command, a plugin MCP server its own name, and a plugin command, agent, or skill its own name, drop excludeAgents and recommended, then release a new tag)}" \
  "[ -z \"\$_agentbrew_plugin_problem\" ]" \
  ""

# Plugin rules: agentbrew appends a plugin's rules: after the shared rules, so
# a plugin rule can say the opposite of a shared one. Content is not checked;
# this lists each kept plugin's rule headings so a person can compare them.
_agentbrew_plugin_rule_lines=""
if [ "${LIST_MODE:-false}" != true ] && [ -n "$_agentbrew_plugin_kept" ]; then
  while IFS= read -r _pf; do
    [ -n "$_pf" ] || continue
    _ph="$(agentfile_rule_headings "$_pf")"
    [ -n "$_ph" ] && _agentbrew_plugin_rule_lines="${_agentbrew_plugin_rule_lines:+$_agentbrew_plugin_rule_lines | }$(basename "$(dirname "$(dirname "$_pf")")"): $_ph"
  done <<< "$_agentbrew_plugin_kept"
fi
check_advisory "agentbrew.plugin_rule_headings" \
  "plugin rule headings, to compare with the shared rules (${_agentbrew_plugin_rule_lines:-no plugin adds rules}; shared rules: $(agentfile_rule_headings "$AGENTFILE" 2>/dev/null | cut -c1-300)...)" \
  "true" \
  "read each plugin rule against the shared rules; see docs/plugins.md (Plugin rules)"

# Installed agents agentbrew does not sync. agentbrew marks an agent
# detected when its skills folder's parent exists (agentbrew src/agents.ts),
# but an old excludeAgents: entry leaves detected: false in state.yaml until
# `agentbrew init` runs again, so the agent misses shared hooks and rules.
# An agent the merged Agentfile still excludes is skipped on purpose (for
# example openhands on the owner's Mac, by the owner's choice).
_agentbrew_stale_agents() {
  local state="$HOME/.config/agentbrew/state.yaml" global="$HOME/.config/agentbrew/Agentfile.yaml"
  local excluded name dir
  [ -f "$state" ] && command -v yq >/dev/null 2>&1 || return 0
  excluded="$(yq -r '(.excludeAgents // [])[]' "$global" 2>/dev/null || true)"
  yq -r '(.agents // [])[] | select(.detected == false) | .name + "\t" + (.skillsDir // "")' "$state" 2>/dev/null |
    while IFS=$'\t' read -r name dir; do
      [ -n "$name" ] && [ -n "$dir" ] || continue
      case "$dir" in '~'*) dir="$HOME${dir#\~}" ;; esac
      [ -d "$(dirname "$dir")" ] || continue
      grep -qxF -- "$name" <<< "$excluded" || printf '%s\n' "$name"
    done
}
_agentbrew_stale=""
if [ "${LIST_MODE:-false}" != true ] &&
  ! { declare -F is_overridden >/dev/null && is_overridden "agentbrew.installed_agents_synced"; }; then
  _agentbrew_stale="$(_agentbrew_stale_agents | paste -sd ' ' -)"
fi
check "agentbrew.installed_agents_synced" \
  "every installed agent is synced or excluded on purpose${_agentbrew_stale:+ (installed but not synced: $_agentbrew_stale; fix: run \`agentbrew init\` to sync it, or list it under excludeAgents in ~/.config/dotfiles/Agentfile.local.yaml to ignore it)}" \
  "[ -z \"\$_agentbrew_stale\" ]" \
  ""

# Check the remaining shell settings for registered servers. GitHub and Jira
# tokens can come from dotfiles-mcp-launch. The drift check below covers
# inherited variables that agentbrew cannot resolve.
_agentbrew_mcp_registered() {
  local server="$1"
  local state="$HOME/.config/agentbrew/state.yaml"
  [ -f "$state" ] || return 1
  awk -v name="$server" '
    /^[^[:space:]][^:]*:/ { in_mcp = ($0 ~ /^mcpServers:/) }
    in_mcp {
      line = $0
      gsub(/["'\''[:space:]]/, "", line)
      if (line == "-name:" name || line == "name:" name) found = 1
    }
    END { exit found ? 0 : 1 }
  ' "$state"
}

_check_env_for_mcp() {
  local server="$1" var_name="$2" desc="$3"
  local id_var
  id_var="$(printf '%s' "$var_name" | tr '[:upper:]' '[:lower:]')"
  if _agentbrew_mcp_registered "$server"; then
    check "agentbrew.env_${id_var}" "$desc" \
      "[ -n \"\${$var_name:-}\" ]" \
      ""
  fi
}

_check_env_for_mcp "atlassian" "JIRA_URL" "JIRA_URL set (needed by atlassian MCP)"
_check_env_for_mcp "atlassian" "JIRA_USERNAME" "JIRA_USERNAME set (needed by atlassian MCP)"
_check_env_for_mcp "jenkins" "JENKINS_URL" "JENKINS_URL set (needed by jenkins MCP)"
_check_env_for_mcp "jenkins" "JENKINS_USER" "JENKINS_USER set (needed by jenkins MCP)"
_check_env_for_mcp "jenkins" "JENKINS_API_TOKEN" "JENKINS_API_TOKEN set (needed by jenkins MCP)"

# ── Generic env-var resolution gate ──────────────────────────────────
# Catches the entire class of "MCP server silently filtered out at sync time
# because its env var didn't resolve" regressions. agentbrew's drift output
# emits a `mcp-env-vars` entry per filtered server. This check is the runtime
# gate: if any registered server can't resolve its env vars via shell + macOS
# Keychain + gh-auth fallbacks, the doctor fails with the server name.
#
# History: 2026-05-21 — jira-mcp was silently filtered because
# `hasUnresolvedInheritedEnv` in agentbrew/mcp-sync.ts checked raw process.env
# instead of the broader `resolveEnvVar` (Keychain + alias fallback). The fix
# in agentbrew PR #1028 aligned the filter with the substitution path; this
# doctor check is the user-facing safety net that catches the same class of
# regression earlier.
# Implementation: parse `agentbrew status --json` with awk + grep, no python3
# dependency. JSON shape is stable: drift items appear as objects with a
# `"type":"mcp-env-vars"` field. We grep for that substring against the
# single-line JSON output; count = number of matches.
_agentbrew_mcp_env_drift_count() {
  command -v agentbrew >/dev/null 2>&1 || return 1
  local json
  json="$(agentbrew status --json 2>/dev/null)" || return 1
  [ -n "$json" ] || return 1
  # Squash newlines so each `{...}` object inside drift[] is searchable in one
  # pass. The mcp-env-vars marker is unambiguous; it only appears as a drift
  # item type.
  printf '%s' "$json" | tr -d '\n' | grep -o '"type":"mcp-env-vars"' | wc -l | tr -d ' '
}

_agentbrew_mcp_env_drift_names() {
  command -v agentbrew >/dev/null 2>&1 || return 1
  local json
  json="$(agentbrew status --json 2>/dev/null)" || return 1
  [ -n "$json" ] || return 1
  # Extract the `"agent":"<name>"` for each `"type":"mcp-env-vars"` drift item.
  # awk walks the squashed JSON, pairs the agent name with the next type and
  # emits the agent name when the type is mcp-env-vars.
  printf '%s' "$json" \
    | tr -d '\n' \
    | grep -oE '"agent":"[^"]+","type":"mcp-env-vars"' \
    | sed -E 's/"agent":"([^"]+)","type":"mcp-env-vars"/\1/' \
    | paste -sd ',' - \
    | sed 's/,/, /g'
}

_agentbrew_mcp_servers_ready() {
  # agentbrew CLI must be reachable. If not, fall back to the existing
  # `agentbrew.cli_available` check above — don't double-fail.
  command -v agentbrew >/dev/null 2>&1 || return 0
  local count
  count="$(_agentbrew_mcp_env_drift_count)"
  # No agentbrew --json output OR parse failure → treat as ready (don't
  # false-fail when status itself is broken; cli_available covers that).
  [ -z "$count" ] && return 0
  [ "$count" = "0" ]
}

if command -v agentbrew >/dev/null 2>&1; then
  # Compute description and failing names ONCE so we don't shell out to
  # `agentbrew status --json` twice per source. `|| true` swallows the
  # non-zero exit when agentbrew status itself fails — the `check` test
  # function then handles the "agentbrew broken" case via cli_available.
  _agentbrew_mcp_ready_failing_names="$(_agentbrew_mcp_env_drift_names 2>/dev/null || true)"
  if [ -n "$_agentbrew_mcp_ready_failing_names" ]; then
    _agentbrew_mcp_ready_desc="all registered MCP servers resolve their env vars (missing: $_agentbrew_mcp_ready_failing_names)"
  else
    _agentbrew_mcp_ready_desc="all registered MCP servers resolve their env vars"
  fi
  check "agentbrew.mcp_servers_ready" "$_agentbrew_mcp_ready_desc" \
    "_agentbrew_mcp_servers_ready" "" \
    "$_agentbrew_mcp_ready_desc (for tokens use dotfiles-mcp-launch --secret NAME=keychain:<item> -- <server>)"
fi

# ── Shared local memory MCP daemon ─────────────────────────────────
_agentbrew_use_ai_tools_enabled() {
  [ "$(chezmoi execute-template '{{ dig "use_ai_tools" false . }}' 2>/dev/null || echo "false")" = "true" ]
}

_agentbrew_memory_service_registered() {
  _agentbrew_mcp_registered "memory" || return 1
  grep -q 'http://127.0.0.1:18765/mcp' "$HOME/.config/agentbrew/state.yaml"
}

_agentbrew_memory_service_http_available() {
  # Keep this check on AgentBrew's canonical readiness contract. The CLI
  # performs initialize → notifications/initialized → tools/list and requires
  # a non-empty tool set, so dotfiles does not maintain a weaker curl-only
  # duplicate that can report a stale MCP host as healthy.
  # Use the shared process-scoped single-flight result.
  # shellcheck source=../../lib/agentbrew-memory-readiness.sh
  source "$DOTFILES_DIR/lib/agentbrew-memory-readiness.sh"
  dotfiles_agentbrew_memory_doctor_ready
}

_agentbrew_memory_launchagent_identity() {
  local status_json expected_path
  expected_path="$HOME/Library/LaunchAgents/com.agentbrew.mcp-memory.plist"
  status_json="$(agentbrew memory status --json 2>/dev/null)" || return 1
  if command -v jq >/dev/null 2>&1; then
    printf '%s\n' "$status_json" |
      jq -e --arg expected_path "$expected_path" --arg expected_home "$HOME" '
        .launchAgentIdentity.loaded == true
        and .launchAgentIdentity.canonical == true
        and .launchAgentIdentity.path == $expected_path
        and .launchAgentIdentity.home == $expected_home
      ' >/dev/null
    return
  fi
  printf '%s\n' "$status_json" |
    grep -Fq "\"path\":\"$expected_path\"" &&
    grep -Fq "\"home\":\"$HOME\"" &&
    grep -Fq '"canonical":true'
}

_agentbrew_memory_service_singleton() {
  command -v ps >/dev/null 2>&1 || return 1
  local process_count
  process_count="$(
    ps -axo command= 2>/dev/null |
      awk '$1 ~ /\/python([0-9.]*)?$/ && $2 ~ /\/memory$/ && $3 == "server" { count++ } END { print count + 0 }'
  )"
  [ "$process_count" -le 1 ]
}

if _agentbrew_use_ai_tools_enabled && _agentbrew_memory_service_registered; then
  check_advisory "agentbrew.memory_service_http" "shared memory MCP discovery healthy (initialize + tools/list)" \
    "_agentbrew_memory_service_http_available" \
    "agentbrew memory fix"
  check "agentbrew.memory_launchagent_identity" \
    "memory LaunchAgent uses the canonical plist path and operator HOME" \
    "_agentbrew_memory_launchagent_identity" \
    "agentbrew memory fix"
  check_advisory "agentbrew.memory_service_singleton" "only one mcp-memory-service server process is running (stop per-chat stdio memory servers)" \
    "_agentbrew_memory_service_singleton" \
    "stop stale per-chat stdio memory servers, then run: agentbrew memory fix"
fi

# ── One Node path for LaunchAgents and ~/.local/bin ─────────────────────
# shellcheck source=../../lib/node-pin.sh
source "$DOTFILES_DIR/lib/node-pin.sh"
check_advisory "agentbrew.launchagent_node_pinned" "LaunchAgents and ~/.local/bin/node use the .node-version Node path" \
  "_agentbrew_launchagent_node_pinned" \
  "dotfiles-node-upgrade \$(cat ~/.node-version)"

# ── npm leftover — stale global npm install of claude-code ─────────
# The native installer is authoritative; the npm global install causes
# 'Multiple installations found' warnings in claude /doctor.
# The repair runs in a fresh shell. Check the native launcher there, since
# PATH can resolve to a wrapper and the launcher can link back into npm.
_claude_npm_leftover() {
  # The package folder, not bin/claude: a Homebrew install also puts a `claude`
  # there, and `npm uninstall` cannot remove that one.
  [ ! -d "$_claude_npm_prefix/lib/node_modules/@anthropic-ai/claude-code" ]
}
_claude_npm_prefix=""
[ "${LIST_MODE:-false}" = true ] || _claude_npm_prefix="$(npm prefix -g 2>/dev/null)" || _claude_npm_prefix=""
if [ "${LIST_MODE:-false}" = true ] || [ -n "$_claude_npm_prefix" ]; then
  # A forwarding script can pass --version using only the npm installation.
  # Keep the repair on one line for doctor's JSON output.
  # shellcheck disable=SC2016 # Expand in the repair shell.
  _claude_npm_repair='prefix="$(npm prefix -g)" && [ -n "$prefix" ] &&
    package="$(realpath "$prefix/lib/node_modules/@anthropic-ai/claude-code")" &&
    native="$(realpath "$HOME/.local/bin/claude")" &&
    [[ "$native" == "$(realpath "$HOME")/.local/share/claude/versions/"* &&
       "$native" != "$package/"* && ! "$native" -ef "$prefix/bin/claude" ]] &&
    "$HOME/.local/bin/claude" --version && npm -g uninstall @anthropic-ai/claude-code'
  check "agentbrew.claude_no_npm_leftover" "no stale npm global claude-code install" \
    "_claude_npm_leftover" "${_claude_npm_repair//$'\n'/ }" \
    "Check that ~/.local/bin/claude works independently of npm before removing the global Claude Code package."
  unset _claude_npm_repair
else
  check_not_checked "agentbrew.claude_no_npm_leftover" \
    "npm global claude-code not checked (npm gave no global folder)"
fi

# ── Hook enforcement observation — deployed hooks still catch violations ──
# Reuses agentbrew's Phase-1 observation gate (scripts/hook-observation.sh)
# against the runtime decision log (~/.cache/agentbrew/hook-decisions.jsonl).
# Advisory, not a hard fail: warns when a hook RAN but never enforced over the
# last 7 days (ran-no-enforce). That's often benign (no violations occurred
# that week) but it's the closest deterministic signal that a hook's matcher /
# detection silently broke — worth a glance on an active multi-agent machine
# where most hooks normally enforce weekly. Skips cleanly when agentbrew, the
# script, or the log isn't present (e.g. the located checkout predates the
# script). The dotfiles-doctor auto-repair launchagent is the scheduler —
# it runs every interval and evaluates the trailing 7-day window. Investigate
# a warned hook with: "$(agentbrew_locate)/scripts/hook-observation.sh --since 7"
_agentbrew_hooks_enforcing() {
  local locate_lib="$DOTFILES_DIR/lib/agentbrew-locate.sh"
  [ -f "$locate_lib" ] || return 0
  # shellcheck source=/dev/null
  source "$locate_lib" 2>/dev/null || return 0
  local ab
  ab="$(agentbrew_locate 2>/dev/null)" || return 0
  local script="$ab/scripts/hook-observation.sh"
  [ -f "$script" ] || return 0
  [ -f "$HOME/.cache/agentbrew/hook-decisions.jsonl" ] || return 0
  bash "$script" --since 7 >/dev/null 2>&1
}
check_advisory "agentbrew.hooks_enforcing" \
  "deployed hooks still enforce — no ran-no-enforce hook in last 7d (else run hook-observation.sh --since 7)" \
  "_agentbrew_hooks_enforcing"

# ── Agent message board (#1512) ─────────────────────────────────────
if [ -f "$DOTFILES_DIR/lib/agent-board-doctor.sh" ]; then
  # shellcheck source=../../lib/agent-board-doctor.sh
  source "$DOTFILES_DIR/lib/agent-board-doctor.sh"
  _agentbrew_board_check
fi
