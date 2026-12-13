#!/bin/sh
# A broken Orca hook: outside Orca it prints text (read as a decision); with
# Orca quit it exits 1.
cat >/dev/null
[ -n "${ORCA_AGENT_HOOK_PORT:-}" ] && exit 1
echo hello
