#!/bin/bash
# Shared detection/healing for stuck agent git sessions (git-upload-pack hangs,
# idle SSH mux sockets). Sourced by bin/dotfiles-heal-stuck-agents and doctor modules.
#
# Vision: G1 self-healing; US-05. Never steals focus or opens GUI apps.

# shellcheck disable=SC2034  # consumed by callers
HEAL_GIT_UPLOAD_PACK_MAX_AGE_SEC="${HEAL_GIT_UPLOAD_PACK_MAX_AGE_SEC:-1800}"

# macOS BSD ps exposes elapsed time as etime ([[dd-]hh:]mm:ss), not etimes (seconds).
dotfiles_heal_etime_to_seconds() {
  local etime="${1// /}"
  local days=0 hours=0 mins=0 secs=0 colons rest

  [ -n "$etime" ] || return 1

  if [[ "$etime" == *-* ]]; then
    days="${etime%%-*}"
    etime="${etime#*-}"
  fi

  colons=$(grep -o ':' <<< "$etime" | wc -l | tr -d '[:space:]')
  case "$colons" in
    2)
      IFS=: read -r hours mins secs <<< "$etime"
      ;;
    1)
      IFS=: read -r mins secs <<< "$etime"
      ;;
    0)
      secs="$etime"
      ;;
    *)
      return 1
      ;;
  esac

  days=${days#0}; days=${days:-0}
  hours=${hours#0}; hours=${hours:-0}
  mins=${mins#0}; mins=${mins:-0}
  secs=${secs#0}; secs=${secs:-0}

  printf '%s' "$((10#$days * 86400 + 10#$hours * 3600 + 10#$mins * 60 + 10#$secs))"
}

dotfiles_heal_parse_ps_line() {
  local etime
  read -r REPLY_PID etime REPLY_CPU REPLY_ARGS <<< "$1"
  [[ "$REPLY_PID" =~ ^[1-9][0-9]*$ && "$etime" =~ ^[0-9:-]+$ ]] || return 1
  [[ "$REPLY_CPU" =~ ^([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+([.][0-9]+)?$ ]] || return 1
  REPLY_AGE="$(dotfiles_heal_etime_to_seconds "$etime")"
}

dotfiles_heal_is_mux_master() {
  local args="$1"
  [[ "$args" == *"[mux]"* ]]
}

dotfiles_heal_ghe_ssh_host() {
  if [ -n "${DOTFILES_GHE_SSH_HOST:-}" ]; then
    printf '%s' "$DOTFILES_GHE_SSH_HOST"
    return 0
  fi
  if command -v chezmoi >/dev/null 2>&1; then
    local host
    host="$(chezmoi execute-template '{{ dig "ghe_ssh_host" "" . }}' 2>/dev/null || true)"
    if [ -n "$host" ]; then
      printf '%s' "$host"
      return 0
    fi
  fi
  return 1
}

dotfiles_heal_is_hung_git_session() {
  local args="$1" age="$2" ghe_host
  local -a words
  [[ "$age" =~ ^[0-9]+$ ]] || return 1
  [ "$age" -ge "$HEAL_GIT_UPLOAD_PACK_MAX_AGE_SEC" ] || return 1
  dotfiles_heal_is_mux_master "$args" && return 1

  # ps flattens argv. Accept only known Git SSH options before the destination.
  read -r -a words <<< "$args"
  [ -n "${words[0]:-}" ] || return 1
  case "${words[0]##*/}" in
    git-upload-pack) return 0 ;;
    ssh) ;;
    *) return 1 ;;
  esac
  set -- "${words[@]:1}"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -4|-6|-T|-oSendEnv=GIT_PROTOCOL) shift ;;
      -o) [ "${2:-}" = SendEnv=GIT_PROTOCOL ] || return 1; shift 2 ;;
      -p|-i|-F) [ "$#" -ge 2 ] || return 1; shift 2 ;;
      --) shift; break ;;
      -*) return 1 ;;
      *) break ;;
    esac
  done
  [ "${2:-}" = git-upload-pack ] || return 1
  ghe_host="$(dotfiles_heal_ghe_ssh_host 2>/dev/null)" || return 1
  [ -n "$ghe_host" ] && [ "$1" = "git@$ghe_host" ]
}

dotfiles_heal_git_candidates() {
  local line
  # Filter on the executable column before parsing ages or resolving the host.
  ps -axww -o pid= -o etime= -o time= -o args= 2>/dev/null \
    | awk '$4 ~ /^(.*\/)?(ssh|git-upload-pack)$/' \
    | while IFS= read -r line; do
        dotfiles_heal_parse_ps_line "$line" || continue
        dotfiles_heal_is_hung_git_session "$REPLY_ARGS" "$REPLY_AGE" || continue
        printf '%s %s %s\n' "$REPLY_PID" "$REPLY_CPU" "$REPLY_ARGS"
      done
}

dotfiles_heal_list_hung_git_session_pids() {
  local first second
  first="$(dotfiles_heal_git_candidates)" || return 0
  [ -n "$first" ] || return 0
  # Elapsed time includes sleep. Require the same PID, CPU time and command
  # after one shared observation interval, even when many workers qualify.
  sleep 3 || return 0
  second="$(dotfiles_heal_git_candidates)" || return 0
  awk 'NR == FNR { seen[$0] = 1; next } $0 in seen { print $1 }' \
    <(printf '%s\n' "$first") <(printf '%s\n' "$second")
}

dotfiles_heal_count_hung_git_sessions() {
  dotfiles_heal_list_hung_git_session_pids | wc -l | tr -d '[:space:]'
}

dotfiles_heal_ssh_mux_socket() {
  local host
  host="$(dotfiles_heal_ghe_ssh_host 2>/dev/null || true)"
  [ -n "$host" ] || return 1
  printf '%s/.ssh/sockets/git@%s-22\n' "${HOME:?}" "$host"
}

# Return 0 for a reset, 2 for no change and 1 for a failed reset.
dotfiles_heal_reset_ssh_mux_if_idle() {
  local sock host
  sock="$(dotfiles_heal_ssh_mux_socket 2>/dev/null || true)"
  [ -n "$sock" ] && [ -S "$sock" ] || return 2
  host="$(dotfiles_heal_ghe_ssh_host)" || return 1
  # Leave a responsive master alone, even if it has no active sessions.
  if ssh -O check -S "$sock" "git@$host" 2>/dev/null; then
    return 2
  fi
  if ! ssh -O exit -S "$sock" "git@$host" 2>/dev/null; then
    [ -S "$sock" ] || return 2
    rm "$sock" || return 1
  fi
  [ ! -S "$sock" ]
}

dotfiles_heal_kickstart_network_resilience() {
  local domain
  domain="gui/$(id -u)"
  # shellcheck source=launchctl-timeout.sh
  source "${BASH_SOURCE[0]%/*}/launchctl-timeout.sh"
  launchctl_kickstart_with_timeout "$domain/com.dotfiles.network-resilience" 7 2>/dev/null \
    || launchctl start com.dotfiles.network-resilience 2>/dev/null \
    || true
}
