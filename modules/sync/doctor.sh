#!/bin/bash
# Doctor checks for dotfiles sync module

# Skip the scheduled-sync checks when the operator turned them off with
# chezmoi data `auto_sync: false`; the lifecycle script then removes both
# sync LaunchAgents.
_AUTO_SYNC_ENABLED="$(chezmoi execute-template '{{ dig "auto_sync" false . }}' 2>/dev/null || echo "false")"
if [ "$_AUTO_SYNC_ENABLED" = "true" ]; then
  # shellcheck source=../../lib/launchagent-preferences.sh
  source "${BASH_SOURCE[0]%/*}/../../lib/launchagent-preferences.sh"
  launchagent_read_disabled_once
  if launchagent_disabled com.dotfiles.dotfiles-sync; then
    check_not_checked "sync.launchagent" "sync LaunchAgent is off on purpose (disabled in launchd)"
    check_not_checked "sync.recent" "scheduled sync is off on purpose (disabled in launchd)"
    _AUTO_SYNC_ENABLED=false
  fi
fi
if [ "$_AUTO_SYNC_ENABLED" = "true" ]; then
  # ── LaunchAgent loaded ──────────────────────────────────────────────
  check "sync.launchagent" "sync launchagent loaded" \
    "launchctl list com.dotfiles.dotfiles-sync 2>/dev/null | grep -q Label" \
    ""

  # ── Last sync was recent (within 2 hours) ───────────────────────────
  STATS_FILE="${DOTFILES_STATS_FILE:-$HOME/.dotfiles-stats.jsonl}"
  _last_sync_recent() {
    [ -f "$STATS_FILE" ] || return 1
    local last_sync last_ts
    last_sync=$(grep '"task":"sync"' "$STATS_FILE" | tail -1) || return 1
    [[ "$last_sync" != *'"ok":false'* ]] || return 1
    last_ts=$(printf '%s\n' "$last_sync" | grep -o '"timestamp":"[^"]*"' | cut -d'"' -f4)
    [ -n "$last_ts" ] || return 1
    local last_epoch now_epoch
    last_epoch=$(date -jf "%Y-%m-%dT%H:%M:%SZ" "$last_ts" "+%s" 2>/dev/null) || return 1
    now_epoch=$(date "+%s")
    [ $((now_epoch - last_epoch)) -lt 7200 ]
  }
  check "sync.recent" "last sync succeeded within 2 hours (fix: dotfiles sync)" "_last_sync_recent" ""
fi

# ── No uncommitted dotfiles changes lingering ───────────────────────
_check_sync_worktree() {
  local check_fn=check
  if [ "${DOTFILES_UPDATE_DOCTOR:-0}" = 1 ]; then
    check_fn=check_advisory
  fi
  "$check_fn" "sync.clean" "no uncommitted dotfiles changes" \
    "[ -z \"\$(git -C '${DOTFILES_LINK_DIR:-$DOTFILES_DIR}' status --porcelain 2>/dev/null)\" ]" \
    ""
}
_check_sync_worktree
