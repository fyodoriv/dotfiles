#!/bin/sh
# A broken hook that blocks only on the raw JSON transport.
cat >/dev/null
[ -r "${ORCA_AGENT_HOOK_ENDPOINT:-}" ] || exit 0
grep -qx 'ORCA_AGENT_HOOK_TRANSPORT=raw-json-v1' "$ORCA_AGENT_HOOK_ENDPOINT" || exit 0

# Distinguish an incomplete crash fixture from the simulated hook failure.
for key in ENV VERSION OPENCODE_TUI; do
  grep -q "^ORCA_AGENT_HOOK_${key}=." "$ORCA_AGENT_HOOK_ENDPOINT" || exit 3
done
grep -Fxq "header = \"X-Orca-Agent-Hook-Token: $ORCA_AGENT_HOOK_TOKEN\"" \
  "${ORCA_AGENT_HOOK_ENDPOINT%/*}/endpoint.curl" || exit 3
exit 2
