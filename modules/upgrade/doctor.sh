#!/bin/bash
# Doctor checks for upgrade module — ensures software stays up to date.

LAST_UPGRADE_FILE="$HOME/.local/share/dotfiles/last-upgrade"
MAX_STALE_DAYS=14

# Skip the auto-upgrade checks entirely when the operator opted out via
# chezmoi data (`auto_upgrade: false`). The lifecycle script already
# refuses to install the LaunchAgent in that case
# (.chezmoiscripts/run_onchange_launchagents.sh.tmpl `should_skip_agent
# dotfiles-upgrade` branch), so the doctor flagging both checks as failed is a
# false negative.
_AUTO_UPGRADE_ENABLED="$(chezmoi execute-template '{{ dig "auto_upgrade" "false" . }}' 2>/dev/null || echo "false")"
if [ "$_AUTO_UPGRADE_ENABLED" = "true" ]; then
  # shellcheck source=../../lib/launchagent-preferences.sh
  source "${BASH_SOURCE[0]%/*}/../../lib/launchagent-preferences.sh"
  launchagent_read_disabled_once
  if launchagent_disabled com.dotfiles.dotfiles-upgrade; then
    check_not_checked "upgrade.launchagent" "upgrade LaunchAgent is off on purpose (disabled in launchd)"
    check_not_checked "upgrade.recent" "scheduled upgrades are off on purpose (disabled in launchd)"
    _AUTO_UPGRADE_ENABLED=false
  fi
fi
if [ "$_AUTO_UPGRADE_ENABLED" = "true" ]; then
  # ── LaunchAgent loaded ──────────────────────────────────────────────
  check "upgrade.launchagent" "upgrade launchagent loaded" \
    "launchctl list com.dotfiles.dotfiles-upgrade 2>/dev/null | grep -q Label" \
    ""

  # ── Last upgrade was recent (within 14 days) ────────────────────────
  _upgrade_recent() {
    [ -f "$LAST_UPGRADE_FILE" ] || return 1
    local last_epoch now_epoch
    last_epoch=$(cat "$LAST_UPGRADE_FILE" 2>/dev/null) || return 1
    [[ "$last_epoch" =~ ^[0-9]+$ ]] || return 1
    now_epoch=$(date "+%s")
    [ $((now_epoch - last_epoch)) -lt $((MAX_STALE_DAYS * 86400)) ]
  }
  check "upgrade.recent" "last upgrade within ${MAX_STALE_DAYS} days (fix: dotfiles upgrade)" "_upgrade_recent" ""
fi

# ── Homebrew installed ──────────────────────────────────────────────
check "upgrade.brew" "brew installed (fix: https://brew.sh)" "command -v brew" ""

_upgrade_formula_purposefully_unlinked() {
  local managed_python checkout path_cli
  case "$1" in
    python@3.13|python@3.14|python@3.15)
      [ -r "$HOME/.cache/dotfiles/uv-python3-path" ] || return 1
      IFS= read -r managed_python < "$HOME/.cache/dotfiles/uv-python3-path" || return 1
      [[ "$managed_python" = /* && -x "$managed_python" ]] ;;
    agentbrew)
      path_cli="$(command -v agentbrew)" || return 1
      # shellcheck source=../../lib/agentbrew-locate.sh
      source "${BASH_SOURCE[0]%/*}/../../lib/agentbrew-locate.sh"
      checkout="$(agentbrew_locate)" || return 1
      [[ "$path_cli" -ef "$checkout/dist/cli.js" ]] && return 0
      [[ "$path_cli" -ef "$DOTFILES_DIR/bin/agentbrew" ]] || return 1
      [[ -x "$checkout/dist/cli.js" || -x "$checkout/node_modules/.bin/tsx" ]] ;;
    *) return 1 ;;
  esac
}

# Homebrew's diagnostic excludes keg-only formulae. A pour can also stop
# before writing its receipt, even when the previous keg stays linked.
_upgrade_brew_formulae() {
  local id=upgrade.brew_formulae desc="Homebrew formulae have install receipts and expected links"
  if ${LIST_MODE:-false}; then
    check "$id" "$desc" "true" ""
    return
  fi
  command -v brew >/dev/null 2>&1 || return 0
  if is_overridden "$id"; then
    check "$id" "$desc" "true" ""
    return
  fi

  local cellar keg formula diagnostics link_rc=0 unlinked="" incomplete="" details="" saw_formula=false
  cellar="$(HOMEBREW_NO_AUTO_UPDATE=1 _timeout 10 brew --cellar 2>/dev/null || true)"
  if [[ "$cellar" = /* && -d "$cellar" ]]; then
    for keg in "$cellar"/*/*; do
      [[ -d "$keg" && ! -L "$keg" && ! -f "$keg/INSTALL_RECEIPT.json" ]] || continue
      [[ "${keg##*/}" =~ ^([0-9][A-Za-z0-9._+-]*|HEAD-[A-Za-z0-9._+-]+)$ ]] || continue
      formula="${keg%/*}"
      formula="${formula##*/}"
      [[ "$formula" =~ ^[A-Za-z0-9][A-Za-z0-9._+@-]*$ ]] || continue
      incomplete="${incomplete:+$incomplete, }$formula (${keg##*/})"
    done
  fi
  if [ -n "$incomplete" ]; then
    details="Homebrew formulae missing install receipts: $incomplete. Review before running brew reinstall."
  fi

  diagnostics="$(HOMEBREW_NO_AUTO_UPDATE=1 _timeout 20 brew doctor check_for_unlinked_but_not_keg_only 2>&1)" || link_rc=$?
  if [ "$link_rc" -ne 0 ]; then
    if [[ "$diagnostics" = *"You have unlinked kegs in your Cellar."* ]]; then
      while IFS= read -r formula; do
        if [[ "$formula" =~ ^[[:space:]]*([A-Za-z0-9][A-Za-z0-9._+@-]*)([[:space:]]+\(conflicts[[:space:]].*\))?[[:space:]]*$ ]]; then
          formula="${BASH_REMATCH[1]}"
          saw_formula=true
          if _upgrade_formula_purposefully_unlinked "$formula"; then
            skipped "$formula links are off on purpose (managed replacement in use)"
          else
            unlinked="${unlinked:+$unlinked, }$formula"
          fi
        fi
      done <<< "$diagnostics"
      if [ -n "$unlinked" ] || ! "$saw_formula"; then
        details="${details:+$details }Unlinked Homebrew formulae${unlinked:+: $unlinked}. Run brew doctor check_for_unlinked_but_not_keg_only for details. Review before running brew postinstall or brew link."
      fi
    else
      details="${details:+$details }Homebrew link check failed (exit $link_rc). Run brew doctor check_for_unlinked_but_not_keg_only in a terminal."
    fi
  fi
  check "$id" "$desc" '[ -z "$details" ]' "" "$details"
}
_upgrade_brew_formulae

# Homebrew copies the bundle contents into a random directory before
# emptying the app. Its link to the installed app survives until after removal.
_upgrade_empty_cask_apps() {
  local apps="${DOTFILES_APPLICATIONS_DIR:-/Applications}" prefix="" app backup newest restore
  local -a links
  [ -d "$apps" ] || return 0
  while IFS= read -r -d '' app; do
    if [ -z "$prefix" ]; then
      prefix=$(brew --prefix 2>/dev/null) || return 0
      [[ "$prefix" = /* ]] || return 0
    fi
    newest=""
    for backup in "$prefix"/Caskroom/*/*/.homebrew-backup-*; do
      [[ ! -L "$backup" && -f "$backup/Contents/Info.plist" ]] || continue
      # The backup name does not identify which app in a multi-app cask it belongs to.
      links=("${backup%/*}"/*.app)
      [[ ${#links[@]} -eq 1 && -L "${links[0]}" && "${links[0]}" -ef "$app" ]] || continue
      if [[ -z "$newest" || "$backup" -nt "$newest" ]]; then
        newest="$backup"
      fi
    done
    [ -n "$newest" ] || continue
    # Doctor renders backslash escapes. Never print a distorted shell command.
    [[ "$newest$app" != *[[:cntrl:]\\]* ]] || continue
    printf -v restore 'cp -npR %q %q' "$newest/." "$app"
    check "upgrade.empty_cask_app" "empty cask app — restore: $restore" "false" ""
  done < <(find "$apps" -mindepth 1 -maxdepth 1 -name '*.app' -type d -empty -print0 2>/dev/null)
}
_upgrade_empty_cask_apps

# ── Casks blocked by privilege management absent (managed Macs) ────
# Raycast install/upgrade needs a privilege elevation (admin). It is
# never in the dotfiles Brewfile; if present it was installed manually and
# topgrade's greedy_cask step will try to upgrade it every dotfiles upgrade.
if [ "$(chezmoi execute-template '{{ dig "is_enterprise" "false" . }}' 2>/dev/null || echo "false")" = "true" ]; then
  check "upgrade.no-raycast" "raycast not installed (blocked by privilege management — fix: brew uninstall --cask raycast)" \
    "! brew list --cask raycast &>/dev/null" ""
fi

# ── Non-uv poetry still runs ────────────────────────────────────────
# The official-installer poetry (~/.local/bin/poetry plus
# ~/Library/Application Support/pypoetry/venv) is pinned to the Python it
# was installed with. When that Python is removed, `poetry` and topgrade's
# poetry step fail on every upgrade, and run_after_uv-tools.sh skips
# `uv tool install poetry` because the file is "not uv-managed".
_poetry_bin="$(command -v poetry 2>/dev/null || true)"
if [ -n "$_poetry_bin" ]; then
  _poetry_uv_dir="$(uv tool dir 2>/dev/null || true)"
  _poetry_target="$(readlink "$_poetry_bin" 2>/dev/null || echo "$_poetry_bin")"
  if [ -z "$_poetry_uv_dir" ] || [[ "$_poetry_target" != "$_poetry_uv_dir"/* ]]; then
    _poetry_fix=""
    _poetry_desc="non-uv poetry at $_poetry_bin runs (fix: mv '$_poetry_bin' '$_poetry_bin.bak' && mv ~/Library/Application\\ Support/pypoetry/venv ~/Library/Application\\ Support/pypoetry/venv.bak && uv tool install poetry)"
    if [ -r "$DOTFILES_DIR/lib/poetry-repair.sh" ]; then
      # shellcheck source=../../lib/poetry-repair.sh
      source "$DOTFILES_DIR/lib/poetry-repair.sh"
      if poetry_repair_deferred; then
        _poetry_desc="non-uv poetry at $_poetry_bin runs (automatic migration is off while Python downloads are disabled)"
      elif command -v uv >/dev/null 2>&1; then
        _poetry_fix="source '$DOTFILES_DIR/lib/poetry-repair.sh' && poetry_repair_to_uv '$_poetry_bin'"
      fi
    fi
    check "upgrade.poetry_runs" "$_poetry_desc" "'$_poetry_bin' --version" "$_poetry_fix"
  fi
fi
unset _poetry_bin _poetry_uv_dir _poetry_target _poetry_fix _poetry_desc
