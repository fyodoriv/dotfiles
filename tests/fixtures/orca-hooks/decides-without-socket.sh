#!/bin/sh
# A broken Orca hook: with Orca quit it denies the tool call instead of
# failing open.
cat >/dev/null
if [ -n "${ORCA_AGENT_HOOK_PORT:-}" ]; then
  printf '{"decision":"block","reason":"Orca is not running"}\n'
  exit 0
fi
printf '{}\n'
