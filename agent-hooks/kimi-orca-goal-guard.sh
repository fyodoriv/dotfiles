#!/bin/bash
# PreToolUse hook for Kimi Code (CreateGoal, UpdateGoal).
# Inside an Orca ACP chat (ORCA_STRUCTURED_SESSION=1 or ORCA_AGENT_SESSION_ID),
# kimi acp runs goal-continuation turns as system_trigger turns that
# AcpSession.cancel() ignores and AcpSession.driveTurn() rejects with
# turn.agent_busy. Orca then retries session/prompt forever while every user
# follow-up is dropped. Block starting or resuming a goal in Orca so Kimi
# works in normal turns that Orca can steer. Completing or blocking an active
# goal stays allowed. Outside Orca (terminal Kimi, kimi-goal/OpenCode), goal
# mode is untouched.

set -euo pipefail

if [ "${ORCA_STRUCTURED_SESSION:-}" != "1" ] && [ -z "${ORCA_AGENT_SESSION_ID:-}" ]; then
  exit 0
fi

input=$(cat)

case "$input" in
  *CreateGoal*|*UpdateGoal*) ;;
  *) exit 0 ;;
esac

case "${BASH_SOURCE[0]}" in
  */*) _hook_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _hook_dir=. ;;
esac
# shellcheck source=refuse.sh
source "$_hook_dir/refuse.sh" || exit 2

_json_field() {
  printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - -- - 2>/dev/null || true
}

tool="$(_json_field tool_name)"
case "$tool" in
  CreateGoal) ;;
  UpdateGoal)
    [ "$(_json_field tool_input.status)" = "active" ] || exit 0
    ;;
  *) exit 0 ;;
esac

refuse "Kimi goal mode drops follow-ups in Orca chats.
In Orca's ACP transport, goal-continuation turns cannot be cancelled or steered:
kimi acp rejects session/prompt with turn.agent_busy and ignores session/cancel,
so Orca retries forever while the agent never sees the user's messages.
Do the work in normal turns instead so Orca can steer you. If the user wants an
unattended autonomous goal, point them to a terminal \`kimi\` session or \`kimi-goal\`
(OpenCode). To close an already-active goal, call UpdateGoal with complete/blocked."
