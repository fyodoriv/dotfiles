#!/bin/bash
# Company plugins (issue #145): lock, manifest, verify, and the lookup.
# Every caller uses these functions. Do not copy the lookup inline.
#
# A plugin is active only when it is listed in plugins.lock and still
# matches it (plugin_verify). Folder names never make code trusted.
# The v1 overlay (EXTRA_* variables, chezmoi extra_* keys) was removed in
# step 11b; plugin_v1_guard turns a leftover setting into one clear error.
#
# Usage (sourced):
#   source "$DOTFILES_DIR/lib/plugin.sh"
#   plugin_v1_guard || exit 1
#   if root="$(plugin_overlay_root)"; then ...; fi   # first verified plugin
#
# Lock file (machine-local, mode 0600, never in a repo):
#   ${DOTFILES_PLUGINS_LOCK:-~/.config/dotfiles/plugins.lock}
#   plugins:
#     acme:
#       source: <git url>
#       ref: <tag>
#       version: <manifest version>
#       commit: <full sha>
#       tree_hash: <HEAD tree sha>
#       capabilities_sha: sha256-<hex of the canonical capabilities JSON>
#       signer: <ssh public key that signed the tag; must stay trusted>
#       path: <checkout>
#       dev: false
#       locked_at: <UTC time>

# Without the signers lib, plugin_verify fails closed for pinned plugins.
if [ -f "$(dirname "${BASH_SOURCE[0]}")/plugin-signers.sh" ]; then
  # shellcheck source=lib/plugin-signers.sh
  source "$(dirname "${BASH_SOURCE[0]}")/plugin-signers.sh"
fi

# Assign in the caller's scope to avoid a subshell during hook lookups.
_plugin_lock_path() {
  printf -v "$1" '%s' "${DOTFILES_PLUGINS_LOCK:-${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/plugins.lock}"
}

plugin_lock_file() {
  local lock
  _plugin_lock_path lock
  printf '%s' "$lock"
}

plugin_home() {
  printf '%s' "${DOTFILES_PLUGINS_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/dotfiles/plugins}"
}

plugin_schema_file() {
  printf '%s' "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/config/dotfiles-plugin.schema.json"
}

# Prints the locked plugin names, one per line, in lock order.
plugin_lock_names() {
  local lock
  _plugin_lock_path lock
  [ -f "$lock" ] || return 0
  # Only an explicit map, including plugins: {}, can confirm removals.
  # Join before -e checks the result so an empty map still succeeds.
  yq eval-all -er '
    [.] | select(length == 1) | .[0].plugins |
    select(kind == "map") | keys | join("\n")
  ' "$lock" 2>/dev/null || {
    echo "Cannot read plugin map in $lock. Restore a valid plugins.lock." >&2
    return 1
  }
}

# plugin_lock_get <name> <field>: prints one field of a lock entry.
plugin_lock_get() {
  local lock
  lock="$(plugin_lock_file)"
  [ -f "$lock" ] || return 1
  N="$1" F="$2" yq -r '.plugins[strenv(N)][strenv(F)] // ""' "$lock" 2>/dev/null
}

# plugin_validate_manifest <file>: prints one error per line and fails when
# the manifest breaks config/dotfiles-plugin.schema.json.
plugin_validate_manifest() {
  local file="$1" json errors
  [ -f "$file" ] || { echo "manifest not found: $file"; return 1; }
  json="$(yq -o=json '.' "$file" 2>/dev/null)" || { echo "manifest is not valid YAML: $file"; return 1; }
  errors="$(printf '%s' "$json" | jq -r --slurpfile schema "$(plugin_schema_file)" '
    def resolve($root): if has("$ref") then $root["$defs"][.["$ref"] | sub("^#/\\$defs/"; "")] else . end;
    def jtype: if type == "number" then "integer" else type end;
    def v($s0; $root; $p):
      ($s0 | resolve($root)) as $s
      | (if $s.type and (jtype != $s.type) then "\($p): must be \($s.type)" else empty end),
        (if ($s | has("const")) and (. != $s.const) then "\($p): must be \($s.const)" else empty end),
        (if $s.pattern and type == "string" and (test($s.pattern) | not) then "\($p): does not match \($s.pattern)" else empty end),
        (if type == "object" then
           (($s.required // [])[] as $k | if has($k) then empty else "\($p).\($k): is required" end),
           (to_entries[] as $e
             | if ($s.properties // {}) | has($e.key) then ($e.value | v($s.properties[$e.key]; $root; "\($p).\($e.key)"))
               elif $s.additionalProperties == false then "\($p).\($e.key): unknown key"
               else empty end)
         else empty end),
        (if type == "array" then
           (if $s.uniqueItems and (length != (unique | length)) then "\($p): items must be unique" else empty end),
           (if $s.items then (to_entries[] | .key as $i | .value | v($s.items; $root; "\($p)[\($i)]")) else empty end)
         else empty end);
    $schema[0] as $s | v($s; $s; "manifest")')" || { echo "manifest check failed: $file"; return 1; }
  [ -z "$errors" ] && return 0
  printf '%s\n' "$errors"
  return 1
}

# Prints sha256-<hex> of the canonical JSON of the manifest's capabilities.
plugin_capabilities_sha() {
  local hex
  hex="$(yq -o=json '.capabilities // {}' "$1" | jq -S -c . | shasum -a 256 | cut -d' ' -f1)"
  printf 'sha256-%s' "$hex"
}

# plugin_verify <name> [local]: succeeds when the checkout still matches its
# lock entry. Otherwise prints what differs and fails. A dev entry skips the
# commit and tree checks. With "local", the signer check is skipped: only
# what is on disk counts (commit, tree, files, capabilities).
plugin_verify() {
  local name="$1" scope="${2:-}" path commit tree caps dev signer
  path="$(plugin_lock_get "$name" path)"
  [ -n "$path" ] || { echo "$name: not in $(plugin_lock_file)"; return 1; }
  [ -d "$path" ] || { echo "$name: checkout missing: $path"; return 1; }
  [ -f "$path/dotfiles-plugin.yaml" ] || { echo "$name: dotfiles-plugin.yaml missing"; return 1; }
  dev="$(plugin_lock_get "$name" dev)"
  if [ "$dev" != true ]; then
    commit="$(git -C "$path" rev-parse HEAD 2>/dev/null || true)"
    [ "$commit" = "$(plugin_lock_get "$name" commit)" ] ||
      { echo "$name: commit is $commit, lock has $(plugin_lock_get "$name" commit)"; return 1; }
    tree="$(git -C "$path" rev-parse 'HEAD^{tree}' 2>/dev/null || true)"
    [ "$tree" = "$(plugin_lock_get "$name" tree_hash)" ] ||
      { echo "$name: tree changed"; return 1; }
    signer="$(plugin_lock_get "$name" signer)"
    if [ "$scope" != local ] && { [ -z "$signer" ] || ! grep -qxF -- "$signer" < <(plugin_signers_for "$name"); }; then
      echo "$name: signer revoked or missing (trust it again with: dotfiles plugin trust $name --signer <key>)"
      return 1
    fi
    if [ -n "$(git -C "$path" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
      echo "$name: files changed after install:"
      git -C "$path" status --porcelain --untracked-files=all | sed 's/^/  /'
      return 1
    fi
  fi
  caps="$(plugin_capabilities_sha "$path/dotfiles-plugin.yaml")"
  [ "$caps" = "$(plugin_lock_get "$name" capabilities_sha)" ] ||
    { echo "$name: capabilities changed since approval"; return 1; }
  return 0
}

# plugin_boot_id: an ID for this boot (macOS kern.bootsessionuuid, Linux
# boot_id), so a PID saved before a reboot never counts as live after it.
plugin_boot_id() {
  sysctl -n kern.bootsessionuuid 2>/dev/null ||
    cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown
}

# plugin_staging_owner_write <staging folder>: records this run as the owner
# ("<pid> <boot id>" in owner.pid) right after the folder is made.
plugin_staging_owner_write() {
  printf '%s %s\n' "$$" "$(plugin_boot_id)" > "$1/owner.pid"
}

# _plugin_run_gone <pid> <boot id>: succeeds only when that run is surely
# gone: another boot (both boot IDs known and different), or `kill -0` says
# "No such process". When it cannot tell (an unknown boot ID, a sandbox that
# blocks the check, another user's process), the run counts as live, so
# recovery leaves its folder alone.
_plugin_run_gone() {
  local here out
  here="$(plugin_boot_id)"
  if [ "$2" != unknown ] && [ "$here" != unknown ] && [ "$2" != "$here" ]; then
    return 0
  fi
  out="$(LC_ALL=C kill -0 "$1" 2>&1)" && return 1
  grep -qi 'no such process' <<<"$out"
}

# plugin_staging_leftovers: prints each .staging.* folder whose owner is
# gone: an add or update that died without its exit handler, for example on
# SIGKILL or a power cut. It looks in the plugin home and beside each pinned
# (not --dev) checkout, the only places add and update make staging. Only a
# folder with an owner.pid counts, and only when _plugin_run_gone is sure
# its run is gone. A folder with an empty or unreadable owner.pid, or none
# (made before owner.pid existed), is never listed, so recovery never
# touches it.
plugin_staging_leftovers() {
  local dirs dir s pid boot name
  dirs="$(plugin_home)"
  for name in $(plugin_lock_names); do
    [ "$(plugin_lock_get "$name" dev)" != true ] || continue
    dir="$(plugin_lock_get "$name" path)"
    [ -z "$dir" ] || dirs="$dirs"$'\n'"$(dirname "$dir")"
  done
  printf '%s\n' "$dirs" | awk 'NF && !seen[$0]++' | while IFS= read -r dir; do
    for s in "$dir"/.staging.*; do
      [ -d "$s" ] && [ -f "$s/owner.pid" ] || continue
      { read -r pid boot < "$s/owner.pid"; } 2>/dev/null || continue
      [[ "$pid" =~ ^[0-9]+$ ]] && [ -n "${boot:-}" ] || continue
      _plugin_run_gone "$pid" "$boot" || continue
      printf '%s\n' "$s"
    done
  done
}

# Settings from the removed v1 overlay.
_PLUGIN_V1_VARS="EXTRA_OVERLAY_ROOT EXTRA_DOCTOR_DIR EXTRA_BREWFILE EXTRA_VALIDATE_DIR EXTRA_AGENTFILE"

# plugin_v1_guard: fails with one line when a v1 overlay setting is left.
plugin_v1_guard() {
  local v key
  for v in $_PLUGIN_V1_VARS; do
    if [ -n "${!v:-}" ]; then
      echo "dotfiles: $v (v1 overlay) was removed; convert the overlay with 'dotfiles plugin migrate <dir>', install it with 'dotfiles plugin add', and unset $v (see docs/plugins.md)" >&2
      return 1
    fi
  done
  # Read the chezmoi config file directly: cheap, and no chezmoi call.
  local cfg
  for cfg in "${XDG_CONFIG_HOME:-$HOME/.config}"/chezmoi/chezmoi.yaml "${XDG_CONFIG_HOME:-$HOME/.config}"/chezmoi/chezmoi.toml; do
    [ -f "$cfg" ] || continue
    key="$(grep -oE '^[[:space:]]*(extra_overlay_root|extra_doctor_dir|extra_brewfile)[[:space:]]*[:=][[:space:]]*["'"'"']?[^[:space:]"'"'"']' "$cfg" 2>/dev/null |
      head -1 | sed -E 's/^[[:space:]]*([a-z_]+).*/\1/')"
    if [ -n "$key" ]; then
      echo "dotfiles: chezmoi key $key (v1 overlay) was removed; convert the overlay with 'dotfiles plugin migrate <dir>', then delete the key from $cfg (see docs/plugins.md)" >&2
      return 1
    fi
  done
  return 0
}

# Prints the root of the first plugin in plugins.lock that passes
# plugin_verify, or fails.
plugin_overlay_root() {
  local candidate
  for candidate in $(plugin_lock_names); do
    plugin_verify "$candidate" >/dev/null 2>&1 || continue
    plugin_lock_get "$candidate" path
    return 0
  done
  return 1
}
