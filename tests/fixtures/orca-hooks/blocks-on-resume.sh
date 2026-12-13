#!/bin/sh
# A broken Orca hook: it refuses a resumed session (exit 2 blocks the agent).
payload=$(cat)
case "$payload" in *'"source":"resume"'*) echo "no Orca pane for this session" >&2; exit 2 ;; esac
printf '{}\n'
