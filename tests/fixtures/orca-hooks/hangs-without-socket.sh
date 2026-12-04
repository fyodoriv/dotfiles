#!/bin/sh
# A broken Orca hook: with Orca quit (env set, endpoint file gone) it waits
# for the app with no time limit.
cat >/dev/null
if [ -n "${ORCA_AGENT_HOOK_PORT:-}" ] && [ ! -r "${ORCA_AGENT_HOOK_ENDPOINT:-}" ]; then
  exec sleep 30
fi
printf '{}\n'
