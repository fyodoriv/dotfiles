#!/bin/sh
# Stand-in for Orca's agent hook (~/.orca/agent-hooks/*-hook.sh): read the
# payload, try the Orca app with short curl limits, and always answer {}.
cat >/dev/null
if [ -n "${ORCA_AGENT_HOOK_PORT:-}" ] && [ -n "${ORCA_AGENT_HOOK_TOKEN:-}" ] && [ -n "${ORCA_PANE_KEY:-}" ]; then
  curl -sS --connect-timeout 0.5 --max-time 1.5 "http://127.0.0.1:$ORCA_AGENT_HOOK_PORT/hook/claude" >/dev/null 2>&1 || :
fi
printf '{}\n'
exit 0
