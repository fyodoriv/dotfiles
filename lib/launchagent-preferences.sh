#!/bin/bash
# Read the applied chezmoi choices once per command. The apply script uses
# its rendered values instead, so staged or fixture configs work too.
launchagent_read_preferences() {
  local values
  values="$(chezmoi execute-template "$@" '{{ dig "auto_sync" false . }} {{ dig "auto_upgrade" false . }} {{ dig "morning_schedule" false . }} {{ dig "profile" "core" . }} {{ dig "git_maintenance" true . }}' 2>/dev/null)" || values=""
  # The installer also uses the Git choice when it restores a backup.
  # shellcheck disable=SC2034
  read -r AUTO_SYNC AUTO_UPGRADE MORNING_SCHEDULE LAUNCHAGENT_PROFILE LAUNCHAGENT_GIT_MAINTENANCE <<< "$values"
}

launchagent_read_disabled() {
  local ctl="${1:-launchctl}"
  LAUNCHAGENT_DISABLED="$("$ctl" print-disabled "gui/$(id -u)" 2>/dev/null || true)"
}

launchagent_disabled() {
  grep -Fq -e "\"$1\" => disabled" -e "\"$1\" => true" <<< "${LAUNCHAGENT_DISABLED:-}"
}

# Save a copy the owner can restore before unloading or removing a plist.
launchagent_backup_plist() {
  local plist="$1" label="$2" backup_root backup_dir
  backup_root="$HOME/.local/share/dotfiles/retired-launchagents"
  mkdir -p "$backup_root" || return 1
  backup_dir="$(mktemp -d "$backup_root/$label.XXXXXX")" || return 1
  cp -pL "$plist" "$backup_dir/$label.plist" &&
    cmp "$plist" "$backup_dir/$label.plist" || return 1
  printf 'Saved %s to %s\n' "$label.plist" "$backup_dir"
}

# Old names stay here so an installed copy cannot return after a rename.
# These mise copies also retire. Chezmoi alone owns the remaining schedules.
launchagent_retired() {
  case "$1" in
    com.dotfiles.app-priority|com.dotfiles.cursor-priority|com.dotfiles.memory-sync-projects|\
    com.dotfiles.dotfiles-doctor|com.dotfiles.claude-remote-control|\
    com.dotfiles.agent-keepawake|com.dotfiles.cascade-caffeinate|com.dotfiles.network-resilience|\
    dev.mise.app-priority|dev.mise.memory-sync-projects|dev.mise.dotfiles-doctor|\
    dev.mise.claude-remote-control|dev.mise.morning|dev.mise.dotfiles-sync|\
    dev.mise.tooling-sync|dev.mise.dotfiles-upgrade|dev.mise.mise-heal|\
    dev.mise.agent-keepawake|dev.mise.network-resilience) return 0 ;;
    *) return 1 ;;
  esac
}

launchagent_preference_off() {
  launchagent_retired "$1" && return 0
  case "$1" in
    com.dotfiles.dotfiles-sync|com.dotfiles.tooling-sync) [ "${AUTO_SYNC:-false}" != true ] ;;
    com.dotfiles.dotfiles-upgrade) [ "${AUTO_UPGRADE:-false}" != true ] ;;
    com.dotfiles.morning) [ "${LAUNCHAGENT_PROFILE:-core}" != full ] || [ "${MORNING_SCHEDULE:-false}" != true ] ;;
    *) return 1 ;;
  esac
}
