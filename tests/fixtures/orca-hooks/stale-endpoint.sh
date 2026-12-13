#!/bin/sh
# A broken Orca hook: it blocks when the endpoint file is readable. A crashed
# Orca leaves a stale endpoint.env that names a closed port, so only a probe
# with a stale file finds it.
cat >/dev/null
[ -r "${ORCA_AGENT_HOOK_ENDPOINT:-}" ] && exit 2
printf '{}\n'
