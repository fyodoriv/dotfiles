#!/bin/bash
# Read the applied chezmoi choices once per command. The apply script uses
# its rendered values instead, so staged or fixture configs work too.
# LAUNCHAGENT_PREFERENCES_READABLE=false means chezmoi could not render the
# config: that is unknown, never an opt-out.
launchagent_read_preferences() {
  local values rc=0
  values="$(chezmoi execute-template "$@" '{{ dig "auto_sync" false . }} {{ dig "auto_upgrade" false . }} {{ dig "morning_schedule" false . }} {{ dig "profile" "core" . }} {{ dig "git_maintenance" true . }}' 2>/dev/null)" || rc=$?
  # The installer also uses the Git choice when it restores a backup.
  # shellcheck disable=SC2034
  read -r AUTO_SYNC AUTO_UPGRADE MORNING_SCHEDULE LAUNCHAGENT_PROFILE LAUNCHAGENT_GIT_MAINTENANCE <<< "$values"
  LAUNCHAGENT_PREFERENCES_READABLE=true
  if [ "$rc" -ne 0 ] || [ -z "${LAUNCHAGENT_PROFILE:-}" ] || [ -z "${LAUNCHAGENT_GIT_MAINTENANCE:-}" ]; then
    LAUNCHAGENT_PREFERENCES_READABLE=false
    AUTO_SYNC="" AUTO_UPGRADE="" MORNING_SCHEDULE="" LAUNCHAGENT_PROFILE="" LAUNCHAGENT_GIT_MAINTENANCE=""
    return 1
  fi
  return 0
}

launchagent_read_disabled() {
  local ctl="${1:-launchctl}"
  LAUNCHAGENT_DISABLED="$("$ctl" print-disabled "gui/$(id -u)" 2>/dev/null || true)"
}

launchagent_label_disabled() {
  grep -Fq -e "\"$1\" => disabled" -e "\"$1\" => true" <<< "${LAUNCHAGENT_DISABLED:-}"
}

# LaunchAgent renames: an old label and its replacement. A label with an empty
# replacement was retired without a successor. Adding a rename here retires
# the old plist and carries its launchd disable over to the new label.
LAUNCHAGENT_OLD_LABELS="com.dotfiles.cursor-priority com.dotfiles.cursor-at-login com.dotfiles.heal-stuck-agents com.dotfiles.chrome-debug com.dotfiles.debug-chrome com.dotfiles.tooling-chrome com.dotfiles.git-maintain com.dotfiles.mcp-memory com.dotfiles.mcp-memory-maintain com.dotfiles.ollama com.dotfiles.local-ai-warmup com.dotfiles.app-priority com.dotfiles.memory-sync-projects com.dotfiles.dotfiles-doctor com.dotfiles.claude-remote-control dev.mise.app-priority dev.mise.memory-sync-projects dev.mise.dotfiles-doctor dev.mise.claude-remote-control dev.mise.morning dev.mise.dotfiles-sync dev.mise.tooling-sync dev.mise.dotfiles-upgrade dev.mise.mise-heal"

launchagent_rename_target() {
  LAUNCHAGENT_RENAME_TARGET=""
  case "$1" in
    com.dotfiles.cursor-priority) LAUNCHAGENT_RENAME_TARGET="com.dotfiles.app-priority" ;;
    com.dotfiles.cursor-at-login|com.dotfiles.heal-stuck-agents|\
    com.dotfiles.chrome-debug|com.dotfiles.debug-chrome|com.dotfiles.tooling-chrome|\
    com.dotfiles.git-maintain|com.dotfiles.mcp-memory|com.dotfiles.mcp-memory-maintain|\
    com.dotfiles.ollama|com.dotfiles.local-ai-warmup|com.dotfiles.app-priority|\
    com.dotfiles.memory-sync-projects|com.dotfiles.dotfiles-doctor|\
    com.dotfiles.claude-remote-control|\
    dev.mise.app-priority|dev.mise.memory-sync-projects|dev.mise.dotfiles-doctor|\
    dev.mise.claude-remote-control|dev.mise.morning|dev.mise.dotfiles-sync|\
    dev.mise.tooling-sync|dev.mise.dotfiles-upgrade|dev.mise.mise-heal)
      LAUNCHAGENT_RENAME_TARGET="" ;;
    *) return 1 ;;
  esac
  return 0
}

# Follow the rename chain for $1. Sets LAUNCHAGENT_RESOLVED_LABEL to the live
# label at the end of the chain, or "" when the job was retired.
launchagent_resolve_rename() {
  local label="$1" hops=0
  LAUNCHAGENT_RESOLVED_LABEL=""
  while launchagent_rename_target "$label"; do
    label="$LAUNCHAGENT_RENAME_TARGET"
    [ -n "$label" ] || return 0
    hops=$((hops + 1))
    [ "$hops" -lt 8 ] || return 0
  done
  LAUNCHAGENT_RESOLVED_LABEL="$label"
  return 0
}

# True when $1 is retired or the old name of a renamed job.
launchagent_retired() {
  launchagent_rename_target "$1"
}

# True when launchd disabled $1 or the old label $1 was renamed from.
launchagent_disabled() {
  local candidate
  launchagent_label_disabled "$1" && return 0
  for candidate in $LAUNCHAGENT_OLD_LABELS; do
    if launchagent_resolve_rename "$candidate" && [ "$LAUNCHAGENT_RESOLVED_LABEL" = "$1" ]; then
      launchagent_label_disabled "$candidate" && return 0
    fi
  done
  return 1
}

launchagent_preference_off() {
  launchagent_retired "$1" && return 0
  [ "${LAUNCHAGENT_PREFERENCES_READABLE:-true}" = false ] && return 1
  case "$1" in
    com.dotfiles.dotfiles-sync|com.dotfiles.tooling-sync) [ "${AUTO_SYNC:-false}" != true ] ;;
    com.dotfiles.dotfiles-upgrade) [ "${AUTO_UPGRADE:-false}" != true ] ;;
    com.dotfiles.morning) [ "${LAUNCHAGENT_PROFILE:-core}" != full ] || [ "${MORNING_SCHEDULE:-false}" != true ] ;;
    *) return 1 ;;
  esac
}
