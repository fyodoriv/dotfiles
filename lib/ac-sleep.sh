# shellcheck shell=bash
# The one owner of the system sleep time on the power adapter, in minutes
# (0 = never). macos.sh writes it, the doctor checks expect it, and
# `dotfiles config` shows it (#1433). Battery timers are not set here.
#
# ac_sleep_resolve sets AC_SLEEP_MINUTES and AC_SLEEP_REASON in the caller.
# Each input comes from its variable; when the variable is unset, from chezmoi:
#   DOTFILES_AC_SLEEP_SETTING  saved ac_sleep_minutes (empty = not saved)
#   DOTFILES_PROFILE           core or full
#   DOTFILES_HOME_THEATER      true or false (else HOME_THEATER_ENABLED)
# State owner: the calling shell process.

_ac_sleep_data() {
  chezmoi execute-template "$1" 2>/dev/null || true
}

# shellcheck disable=SC2034  # both results are read by the caller
ac_sleep_resolve() {
  local saved profile theater

  if [ -n "${DOTFILES_AC_SLEEP_SETTING+x}" ]; then
    saved="$DOTFILES_AC_SLEEP_SETTING"
  else
    saved="$(_ac_sleep_data '{{ dig "ac_sleep_minutes" "" . }}')"
  fi
  # The result goes into pmset and eval'd doctor checks: digits only.
  if [[ "$saved" =~ ^[0-9]{1,3}$ ]]; then
    AC_SLEEP_MINUTES="$((10#$saved))"
    AC_SLEEP_REASON="you set ac_sleep_minutes"
    return 0
  fi

  profile="${DOTFILES_PROFILE:-$(_ac_sleep_data '{{ dig "profile" "core" . }}')}"
  theater="${DOTFILES_HOME_THEATER:-${HOME_THEATER_ENABLED:-$(_ac_sleep_data '{{ dig "home_theater" false . }}')}}"
  if [ "$profile" = "full" ] && [ "$theater" = "true" ]; then
    AC_SLEEP_MINUTES=0
    AC_SLEEP_REASON="home theater is on, so Plex keeps running"
  else
    AC_SLEEP_MINUTES=1
    AC_SLEEP_REASON="default idle timer"
  fi
}
