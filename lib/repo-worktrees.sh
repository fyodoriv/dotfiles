#!/bin/bash
# Git registers Orca workspaces alongside agent scratch. Orca owns their lifetime.
orca_workspaces_root() {
  local root="${DOTFILES_ORCA_WORKSPACES_DIR:-$HOME/orca/workspaces}"
  (cd "$root" 2>/dev/null && pwd -P) || printf '%s\n' "${root%/}"
}

# Print NUL-delimited linked worktree paths outside the Orca root.
agent_repo_worktrees() {
  local repo="$1" orca_root="$2" field checkout first=true
  while IFS= read -r -d '' field; do
    [[ "$field" == "worktree "* ]] || continue
    # Git lists the main checkout first.
    if $first; then
      first=false
      continue
    fi
    checkout="${field#worktree }"
    case "$checkout/" in
      "$orca_root"/*) continue ;;
    esac
    printf '%s\0' "$checkout"
  done < <(git -C "$repo" worktree list --porcelain -z 2>/dev/null)
}
