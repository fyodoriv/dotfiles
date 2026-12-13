#!/bin/sh
# An Orca hook that reads the field each event carries and blocks when it is
# missing. Only a probe that sends real event payloads passes it.
payload=$(cat)
case "$payload" in
  *'"hook_event_name":"UserPromptSubmit"'*) field='"prompt"' ;;
  *'"hook_event_name":"PostToolUse"'*) field='"tool_response"' ;;
  *'"hook_event_name":"Notification"'*) field='"message"' ;;
  *) field='"hook_event_name"' ;;
esac
case "$payload" in
  *"$field"*) printf '{}\n' ;;
  *) printf '{"decision":"block","reason":"no %s"}\n' "$field" ;;
esac
