#!/bin/bash
# Read the applied chezmoi choices once per command. The apply script uses
# its rendered values instead, so staged or fixture configs work too.
# LAUNCHAGENT_PREFERENCES_READABLE=false means chezmoi could not render the
# config: that is unknown, never an opt-out.
# shellcheck disable=SC2120 # dotfiles-install passes --config for a saved copy.
launchagent_read_preferences() {
  local values opt rc=0
  values="$(chezmoi execute-template "$@" '{{ dig "auto_sync" false . }} {{ dig "auto_upgrade" false . }} {{ dig "morning_schedule" false . }} {{ dig "profile" "core" . }} {{ dig "git_maintenance" true . }}' 2>/dev/null)" || rc=$?
  # The installer also uses the Git choice when it restores a backup.
  # shellcheck disable=SC2034
  read -r AUTO_SYNC AUTO_UPGRADE MORNING_SCHEDULE LAUNCHAGENT_PROFILE LAUNCHAGENT_GIT_MAINTENANCE <<< "$values"
  LAUNCHAGENT_PREFERENCES_READABLE=true
  if [ "$rc" -ne 0 ] ||
    ! [[ "$AUTO_SYNC $AUTO_UPGRADE $MORNING_SCHEDULE $LAUNCHAGENT_PROFILE $LAUNCHAGENT_GIT_MAINTENANCE" =~ ^(true|false)\ (true|false)\ (true|false)\ (core|full)\ (true|false)$ ]]; then
    LAUNCHAGENT_PREFERENCES_READABLE=false
    AUTO_SYNC="" AUTO_UPGRADE="" MORNING_SCHEDULE="" LAUNCHAGENT_PROFILE="" LAUNCHAGENT_GIT_MAINTENANCE=""
    return 1
  fi
  # launchagents_off (#1208): short names the user unchecked in the install
  # checklist. A failed read means no opt-out, never a guess.
  LAUNCHAGENT_OPTOUT=""
  opt="$(chezmoi execute-template "$@" '{{ $v := dig "launchagents_off" (list) . }}{{ if kindIs "slice" $v }}{{ join "," $v }}{{ end }}' 2>/dev/null)" || opt=""
  [[ "$opt" =~ ^[A-Za-z0-9,.-]*$ ]] && LAUNCHAGENT_OPTOUT="$opt"
  return 0
}

launchagent_read_disabled() {
  local ctl="${1:-launchctl}"
  LAUNCHAGENT_DISABLED="$("$ctl" print-disabled "gui/$(id -u)" 2>/dev/null || true)"
}

launchagent_read_disabled_once() {
  [ "${_launchagent_disabled_read:-false}" = true ] && return 0
  launchagent_read_disabled
  _launchagent_disabled_read=true
}

launchagent_disabled() {
  grep -Fq -e "\"$1\" => disabled" -e "\"$1\" => true" <<< "${LAUNCHAGENT_DISABLED:-}"
}

# Retired labels include earlier names of jobs that no longer have a template.
# Keep the list in the function so it follows the exported check into repairs.
launchagent_retired() {
  local labels=(
    com.dotfiles.cursor-priority com.dotfiles.cursor-at-login com.dotfiles.heal-stuck-agents
    com.dotfiles.chrome-debug com.dotfiles.debug-chrome com.dotfiles.tooling-chrome
    com.dotfiles.git-maintain com.dotfiles.mcp-memory com.dotfiles.mcp-memory-maintain
    com.dotfiles.ollama com.dotfiles.local-ai-warmup com.dotfiles.app-priority
    com.dotfiles.memory-sync-projects com.dotfiles.dotfiles-doctor com.dotfiles.claude-remote-control
    com.dotfiles.agent-keepawake com.dotfiles.cascade-caffeinate com.dotfiles.network-resilience
    dev.mise.app-priority dev.mise.memory-sync-projects dev.mise.dotfiles-doctor
    dev.mise.claude-remote-control dev.mise.morning dev.mise.dotfiles-sync
    dev.mise.tooling-sync dev.mise.dotfiles-upgrade dev.mise.mise-heal
    dev.mise.agent-keepawake dev.mise.network-resilience
  )
  if [ "${1:-}" = --list ]; then
    printf '%s\n' "${labels[@]}"
    return
  fi
  local label
  for label in "${labels[@]}"; do
    [ "$1" != "$label" ] || return 0
  done
  return 1
}

launchagent_retired_labels() {
  launchagent_retired --list
}

# These two jobs need their recorded assertions reconciled before removal.
launchagent_has_keepawake_cleanup() {
  case "$1" in
    com.dotfiles.agent-keepawake|com.dotfiles.cascade-caffeinate) return 0 ;;
    *) return 1 ;;
  esac
}

launchagent_preference_unknown() {
  [ "${LAUNCHAGENT_PREFERENCES_READABLE:-true}" = false ] || return 1
  case "$1" in
    com.dotfiles.dotfiles-sync|com.dotfiles.tooling-sync|com.dotfiles.dotfiles-upgrade|com.dotfiles.morning) return 0 ;;
    *) return 1 ;;
  esac
}

# 0 is off, 1 has no opt-out, and 2 is an unreadable gated choice.
launchagent_preference_off() {
  launchagent_retired "$1" && return 0
  case "$1" in
    com.dotfiles.*) case ",${LAUNCHAGENT_OPTOUT:-}," in *",${1#com.dotfiles.},"*) return 0 ;; esac ;;
  esac
  launchagent_preference_unknown "$1" && return 2
  case "$1" in
    com.dotfiles.dotfiles-sync|com.dotfiles.tooling-sync) [ "${AUTO_SYNC:-false}" != true ] ;;
    com.dotfiles.dotfiles-upgrade) [ "${AUTO_UPGRADE:-false}" != true ] ;;
    com.dotfiles.morning) [ "${LAUNCHAGENT_PROFILE:-core}" != full ] || [ "${MORNING_SCHEDULE:-false}" != true ] ;;
    *) return 1 ;;
  esac
}

# A schedule is off when its saved preference or launchd disables it.
# Return 2 when the saved preference could not be read.
launchagent_schedule_off() {
  launchagent_read_preferences || return 2
  if launchagent_preference_off "$1"; then return 0; fi
  launchagent_read_disabled_once
  launchagent_disabled "$1"
}

# Save and verify a copy before changing launchd state or removing a plist.
launchagent_backup_plist() {
  local plist="$1" label="$2" root="$HOME/.local/share/dotfiles/retired-launchagents" dir
  mkdir -p "$root" &&
    dir="$(mktemp -d "$root/$label.XXXXXX")" &&
    cp -pL "$plist" "$dir/$label.plist" &&
    cp -p "$dir/$label.plist" "$dir/restore.plist" &&
    cmp -s "$plist" "$dir/restore.plist" &&
    rm "$dir/restore.plist" &&
    printf 'Saved %s to %s\n' "$label.plist" "$dir"
}

# A successful bootout can return before launchd finishes removing the job.
# Allow 20 seconds, with one check every quarter second.
launchagent_wait_for_bootout() {
  local ctl="$1" service="$2" attempt
  for ((attempt=0; attempt<80; attempt++)); do
    "$ctl" print "$service" >/dev/null 2>&1 || return 0
    sleep 0.25
  done
  ! "$ctl" print "$service" >/dev/null 2>&1
}

# Only error 5 can indicate a teardown race. Report the final error once.
launchagent_bootstrap() {
  local ctl="$1" domain="$2" plist="$3" delay output rc
  for delay in 1 3 6 0; do
    if output="$("$ctl" bootstrap "$domain" "$plist" 2>&1)"; then
      return 0
    else
      rc=$?
    fi
    [ "$rc" -eq 5 ] && [ "$delay" -gt 0 ] || break
    sleep "$delay"
  done
  [ -z "$output" ] || printf '%s\n' "$output" >&2
  return "$rc"
}

launchagent_remove_retired() {
  local ctl="$1" domain="$2" label="$3" plist="$HOME/Library/LaunchAgents/$3.plist"
  local jobs
  launchagent_retired "$label" || return 1
  if self_reload_is_self "$label"; then
    self_reload_defer "$label" || return 1
    echo "Deferred removal of $label. Run dotfiles-launchagent-drift --fix after the job exits."
    return 0
  fi
  if launchagent_has_keepawake_cleanup "$label"; then
    echo "Run dotfiles-retire-keepawake to reconcile and remove $label." >&2
    return 1
  fi
  if [ -f "$plist" ] && ! launchagent_backup_plist "$plist" "$label"; then
    echo "Cannot back up $label. Preserving its plist." >&2
    return 1
  fi
  if ! "$ctl" print "$domain/$label" >/dev/null 2>&1; then
    if ! jobs="$("$ctl" list 2>/dev/null)"; then
      echo "Cannot check whether $label is loaded. Preserving its plist." >&2
      return 1
    fi
    if ! awk -v label="$label" '$3 == label { found=1 } END { exit !found }' <<< "$jobs"; then
      rm -f "$plist" || return 1
      self_reload_claim "$label" || true
      return 0
    fi
  fi
  if ! "$ctl" bootout "$domain/$label" >/dev/null 2>&1 ||
    ! launchagent_wait_for_bootout "$ctl" "$domain/$label"; then
    echo "Cannot unload $label. Preserving its plist." >&2
    return 1
  fi
  rm -f "$plist" || return 1
  self_reload_claim "$label" || true
}
