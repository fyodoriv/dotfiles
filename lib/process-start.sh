# shellcheck shell=bash
# Compare ps output in the same locale and time zone across lease holders.
process_start() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]] || return 1
  LC_ALL=C TZ=UTC0 ps -p "$1" -o lstart= 2>/dev/null
}

same_process() {
  local current
  [ -n "$2" ] && current="$(process_start "$1")" && [ "$current" = "$2" ]
}
