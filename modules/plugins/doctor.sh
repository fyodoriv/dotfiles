#!/bin/bash
# Doctor checks for company plugins in plugins.lock (issue #145).
# A plugin that no longer matches its lock entry is disabled: the core
# lookup skips it, and this check fails with the difference.

# shellcheck source=../../lib/plugin.sh
source "$DOTFILES_DIR/lib/plugin.sh"

if command -v yq >/dev/null 2>&1; then
  for _plugin_name in $(plugin_lock_names); do
    # A pinned plugin is reinstalled in place from its locked tag.
    _plugin_fix="dotfiles plugin update $_plugin_name $(plugin_lock_get "$_plugin_name" ref)"
    [ "$(plugin_lock_get "$_plugin_name" dev)" != true ] ||
      _plugin_fix="dotfiles plugin remove $_plugin_name, then add it again"
    check "plugins.$_plugin_name.verified" \
      "plugin $_plugin_name matches plugins.lock (fix: $_plugin_fix)" \
      "plugin_verify '$_plugin_name'" \
      ""
    # Secrets by reference and pinned launchers (step 8).
    if [ -f "$DOTFILES_DIR/lib/plugin-extensions.sh" ]; then
      # shellcheck source=../../lib/plugin-capabilities.sh
      source "$DOTFILES_DIR/lib/plugin-capabilities.sh"
      # shellcheck source=../../lib/plugin-extensions.sh
      source "$DOTFILES_DIR/lib/plugin-extensions.sh"
      check "plugins.$_plugin_name.lint" \
        "plugin $_plugin_name exports no secrets and pins every package (fix: see dotfiles plugin lint $_plugin_name)" \
        "plugin_lint \"\$(plugin_lock_get '$_plugin_name' path)\" >/dev/null" \
        ""
      # Read the per-plugin retry markers without creating state during doctor.
      _plugin_pending=""
      _plugin_prefix="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/plugins/$_plugin_name.launchagents."
      for _plugin_marker in "$_plugin_prefix"*.pending; do
        [ -f "$_plugin_marker" ] || continue
        _plugin_label="${_plugin_marker#"$_plugin_prefix"}"
        _plugin_label="${_plugin_label%.pending}"
        launchctl print "gui/$UID/$_plugin_label" >/dev/null 2>&1 && continue
        _plugin_pending="${_plugin_pending:+$_plugin_pending, }$_plugin_label"
      done
      check "plugins.$_plugin_name.launchagents" \
        "plugin $_plugin_name has no pending LaunchAgents" \
        '[ -z "$_plugin_pending" ]' "" \
        "plugin $_plugin_name has pending jobs: $_plugin_pending. Update the plugin and run dotfiles apply."
      unset _plugin_pending _plugin_prefix _plugin_marker _plugin_label
    fi
    # Blocked software listed by the plugin (data only; the core scans).
    _plugin_root="$(plugin_lock_get "$_plugin_name" path)"
    _plugin_blocked="$(N="$_plugin_name" yq -r '.contributes.blocked_software // ""' "$_plugin_root/dotfiles-plugin.yaml" 2>/dev/null)"
    if [ -n "$_plugin_blocked" ] && [ -f "$_plugin_root/$_plugin_blocked" ] && plugin_verify "$_plugin_name" >/dev/null 2>&1; then
      # shellcheck source=../../lib/blocked-software.sh
      source "$DOTFILES_DIR/lib/blocked-software.sh"
      check "plugins.$_plugin_name.blocked_software" \
        "no software that plugin $_plugin_name blocks is installed (fix: uninstall each item that blocked_software_found '$_plugin_root/$_plugin_blocked' prints)" \
        "[ -z \"\$(blocked_software_found '$_plugin_root/$_plugin_blocked')\" ]" \
        ""
    fi
    if [ "$(plugin_lock_get "$_plugin_name" dev)" = true ]; then
      audit_warn "plugin $_plugin_name is a dev link: not pinned or verified"
    fi
  done
  # An add or update cut off by SIGKILL or a power cut (lib/plugin.sh).
  _plugin_leftover="$(plugin_staging_leftovers 2>/dev/null | head -1)"
  check "plugins.staging_clean" \
    "no plugin update was cut off${_plugin_leftover:+ ($_plugin_leftover is left; fix: dotfiles plugin list finishes or rolls it back, or says what to move by hand)}" \
    "[ -z \"\$(plugin_staging_leftovers 2>/dev/null)\" ]" \
    ""
  unset _plugin_name _plugin_root _plugin_blocked _plugin_leftover
fi
