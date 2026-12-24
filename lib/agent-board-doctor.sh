#!/bin/bash
# ── Agent message board (#1512) ─────────────────────────────────────
# agentbrew owns the board (its docs/agent-board.md). Doctor asks only the
# agent-board command, whose status holds on or off and counts, never a post.
# `agentbrew config` lists agentBoard only when it can install the board.
_agentbrew_board_setting() {
  agentbrew config 2>/dev/null | awk '$1 == "agentBoard" { print $2; exit }'
}

_agentbrew_board_check() {
  local title="agent message board" command_path output fields setting
  local state reason database python threads posts
  declare -F check_not_checked >/dev/null || return 0
  if $LIST_MODE; then
    check "agentbrew.board" "$title works" "true" ""
    return
  fi
  command_path="$(command -v agent-board)" || command_path="$HOME/.local/bin/agent-board"

  if [ ! -x "$command_path" ]; then
    setting="$(_agentbrew_board_setting)"
    case "$setting" in
      on) check "agentbrew.board" "$title works" "false" "" \
        "$title: the agent-board command is not installed; run: agentbrew sync" ;;
      off) check_not_checked "agentbrew.board" "$title: off" ;;
      *) check_not_checked "agentbrew.board" "$title: this agentbrew has no board yet" ;;
    esac
    return
  fi

  # status exits 1 for a broken database and still prints its JSON.
  output="$("$command_path" status --json 2>/dev/null)" || true
  fields="$(jq -r '[.status, .reason // "-", .database, .python, .threads, .posts]
    | map(tostring) | join("\t")' <<<"$output" 2>/dev/null)" || fields=""
  if [ -z "$fields" ]; then
    if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
      check "agentbrew.board" "$title works" "false" "" \
        "$title: Python 3.10 or newer is needed; run: dotfiles apply"
    else
      check "agentbrew.board" "$title works" "false" "" \
        "$title: agent-board status gave no answer; run: agentbrew sync"
    fi
    return
  fi
  IFS=$'\t' read -r state reason database python threads posts <<<"$fields"

  if [ "$state" = off ]; then
    case "$reason" in
      "turned off") check_not_checked "agentbrew.board" "$title: off" ;;
      # A first install that failed leaves this too, so the setting decides.
      "not installed")
        if [ "$(_agentbrew_board_setting)" = on ]; then
          check "agentbrew.board" "$title works" "false" "" \
            "$title: the board is not installed; run: agentbrew sync"
        else
          check_not_checked "agentbrew.board" "$title: off"
        fi
        ;;
      *) check "agentbrew.board" "$title works" "false" "" \
        "$title: $reason (python3 is $python); run: agentbrew sync" ;;
    esac
  elif [ "$state" != on ]; then
    check "agentbrew.board" "$title works" "false" "" \
      "$title: agent-board status gave no on or off; run: agentbrew sync"
  elif [ "$database" = broken ]; then
    check "agentbrew.board" "$title works" "false" "" \
      "$title: the database ~/.agent-board/board.db is broken; move it aside, then run: agentbrew sync"
  else
    check "agentbrew.board" "$title works (threads: $threads, posts: $posts)" "true" ""
  fi
}
