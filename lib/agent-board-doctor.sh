#!/bin/bash
# ── Agent message board (#1512) ─────────────────────────────────────
# agentbrew owns the board. It is on while its state file has a start and
# no stop (agentbrew#2675); otherwise doctor says off and runs no Python.
# The status helper reads the schema and counts, never a post.
_agentbrew_board_check() {
  local helper="$DOTFILES_DIR/lib/agent-board-status.py"
  local state="$HOME/.config/agentbrew/agent-board/state.json"
  local title="agent message board" line
  [ -f "$helper" ] && declare -F check_not_checked >/dev/null || return 0
  if $LIST_MODE; then
    check "agentbrew.board" "$title works" "true" ""
    return
  fi
  if ! grep -q '"startedAt"' "$state" 2>/dev/null || grep -q '"stoppedAt"' "$state"; then
    check_not_checked "agentbrew.board" "$title: off"
    return
  fi
  line="$(python3 "$helper" 2>/dev/null)" || line=$'old-python\tpython3 did not run; the board needs 3.10 or newer'
  case "$line" in
    ok$'\t'*) check "agentbrew.board" "$title works (${line#*$'\t'})" "true" "" ;;
    missing$'\t'*)
      check "agentbrew.board" "$title works" "false" "" \
        "$title: ${line#*$'\t'}; run: python3 ~/.config/agentbrew/agent-board/trial.py on" ;;
    broken$'\t'*)
      check "agentbrew.board" "$title works" "false" "" \
        "$title: ${line#*$'\t'} (~/.agent-board/board.db); move it aside, then run: agent-board init" ;;
    *)
      check "agentbrew.board" "$title works" "false" "" "$title: ${line#*$'\t'}; run: dotfiles apply" ;;
  esac
}
