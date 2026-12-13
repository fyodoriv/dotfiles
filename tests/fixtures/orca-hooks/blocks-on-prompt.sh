#!/bin/sh
# A broken Orca hook: it refuses a new prompt (exit 2 blocks the agent). Only
# a probe that sends every wired event finds it.
payload=$(cat)
case "$payload" in *'"hook_event_name":"UserPromptSubmit"'*) echo "no Orca pane" >&2; exit 2 ;; esac
printf '{}\n'
