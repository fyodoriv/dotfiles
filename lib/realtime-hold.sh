# Real-time app hold for periodic jobs.
# Sourced by the dotfiles-sync, tooling-sync and agent-scratch-prune jobs.
# A game stream (GeForce NOW) lags when Git or disk scans run beside it.
# heavy-run already holds builds for the same apps (HEAVY_RUN_PAUSE_APPS).
# These jobs use the same list and skip one run; the next interval retries.
#
# Usage:
#   if app="$(realtime_app_running)"; then echo "skipped: $app"; exit 0; fi
#
# Settings:
#   HEAVY_RUN_PAUSE_APPS     process names, comma-separated (default GeForceNOW;
#                            empty = off)
#   HEAVY_RUN_PAUSE_FOCUS    1 = hold only while the app is in front (macOS
#                            lsappinfo); 0 = whenever it runs (default 1)
#   DOTFILES_REALTIME_HOLD   0 = never skip (default 1)
#
# A failed probe counts as "not running": a broken pgrep only removes the
# hold, it never stops maintenance for good. When the front app cannot be
# read, a running app holds, as before the focus check existed.

# _realtime_front_pid — print the pid of the app in front; nothing when unknown.
_realtime_front_pid() {
  local asn
  asn="$(lsappinfo front 2>/dev/null)" || return 0
  [ -n "$asn" ] || return 0
  lsappinfo info -only pid "$asn" 2>/dev/null | sed -n 's/.*pid = \([1-9][0-9]*\).*/\1/p' | head -n 1
}

# realtime_app_running — print the first running real-time app and return 0;
# return 1 when none runs (or none is in front) or the hold is off.
realtime_app_running() {
  [ "${DOTFILES_REALTIME_HOLD:-1}" = "0" ] && return 1
  local list="${HEAVY_RUN_PAUSE_APPS-GeForceNOW}" app pids front
  local IFS=,
  for app in $list; do
    [ -n "$app" ] || continue
    pids="$(pgrep -x "$app" 2>/dev/null)" || continue
    if [ "${HEAVY_RUN_PAUSE_FOCUS:-1}" != "0" ]; then
      front="$(_realtime_front_pid)"
      if [ -n "$front" ] && ! printf '%s\n' "$pids" | grep -qx "$front"; then
        continue
      fi
    fi
    printf '%s\n' "$app"
    return 0
  done
  return 1
}
