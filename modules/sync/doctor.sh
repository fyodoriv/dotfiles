#!/bin/bash
# Doctor checks for dotfiles sync module

# shellcheck source=../../lib/launchagent-preferences.sh
source "${BASH_SOURCE[0]%/*}/../../lib/launchagent-preferences.sh"
_sync_schedule_status=0
launchagent_schedule_off com.dotfiles.dotfiles-sync || _sync_schedule_status=$?
if [ "$_sync_schedule_status" -eq 0 ]; then
  check_not_checked "sync.launchagent" "sync LaunchAgent is off on purpose"
  check_not_checked "sync.recent" "scheduled sync is off on purpose"
elif [ "$_sync_schedule_status" -eq 2 ]; then
  check "sync.launchagent" "sync LaunchAgent preference could not be read" "false" ""
  check "sync.recent" "scheduled sync preference could not be read" "false" ""
else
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
    # The timestamp is UTC: without -u, BSD date reads it as local time.
    last_epoch=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$last_ts" +%s 2>/dev/null ||
      date -u -d "$last_ts" +%s 2>/dev/null) || return 1
    now_epoch=$(date "+%s")
    [ $((now_epoch - last_epoch)) -lt 7200 ]
  }
  check "sync.recent" "last sync succeeded within 2 hours (fix: dotfiles sync)" "_last_sync_recent" ""
fi

# ── No commits that only this Mac has ───────────────────────────────
# shellcheck source=../../lib/unpushed-commits.sh
source "${BASH_SOURCE[0]%/*}/../../lib/unpushed-commits.sh"
_check_sync_pushed() {
  local kind count show_cmd end_cmd
  local pushed="no dotfiles commits wait for a push" pushed_test=true pushed_fix=""
  local older="no noted sync commit is missing on a remote" older_test=true older_fix=""
  while IFS='|' read -r kind count show_cmd end_cmd; do
    case "$kind" in
      push)
        pushed="$count commit(s) are not on the remote; see them: $show_cmd"
        pushed_test=false pushed_fix="$end_cmd"
        ;;
      old)
        older="$count older sync commit(s) never reached the remote; see them: $show_cmd"
        older_test=false older_fix="$end_cmd"
        ;;
    esac
  done < <(unpushed_commits "${DOTFILES_LINK_DIR:-$DOTFILES_DIR}")
  check_advisory "sync.pushed" "$pushed" "$pushed_test" "$pushed_fix"
  check_advisory "sync.older_commits" "$older" "$older_test" "$older_fix"
}
_check_sync_pushed

# ── No uncommitted dotfiles changes lingering ───────────────────────
_check_sync_worktree() {
  local check_fn=check
  if [ "${DOTFILES_UPDATE_DOCTOR:-0}" = 1 ]; then
    check_fn=check_advisory
  fi
  "$check_fn" "sync.clean" "no uncommitted dotfiles changes" \
    "_sync_dirty=\$(git -C '${DOTFILES_LINK_DIR:-$DOTFILES_DIR}' status --porcelain 2>/dev/null) && [ -z \"\$_sync_dirty\" ]" \
    ""
}
_check_sync_worktree
