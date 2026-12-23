#!/bin/bash
# Match the launch agent's managed install, then fall back to PATH.
opencode_resolve_binary() {
  if [ -x "$HOME/.opencode/bin/opencode" ]; then
    printf '%s\n' "$HOME/.opencode/bin/opencode"
  else
    command -v opencode
  fi
}

# Parse the major version of the executable passed by the caller.
opencode_major_version() {
  local version major
  version="$("$1" --version 2>/dev/null)" || return 1
  version="${version##* }"
  version="${version#v}"
  major="${version%%.*}"
  case "$major" in
    ''|*[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$major"
}

# Unknown versions do not authorize the old server interface.
opencode_legacy_service_required() {
  local major
  major="$(opencode_major_version "$1")" || return 1
  [ "$major" = 1 ]
}

# Classify the service without starting it or exposing its endpoint.
opencode_managed_service_state() {
  local status
  status="$("$1" service status 2>/dev/null)" || return 1
  case "$status" in
    http://*|https://*) printf '%s\n' ready ;;
    stopped) printf '%s\n' stopped ;;
    *) return 1 ;;
  esac
}

opencode_managed_service_healthy() {
  [ "$(opencode_managed_service_state "$1")" = ready ]
}
