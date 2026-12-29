#!/bin/bash
# Commits on the default branch that are not on the remote. It reads only local
# refs, so it never fetches. It prints nothing on another branch, without an
# upstream, or when the recorded default branch of the remote is unknown.
# When nothing is open, it removes the review note that dotfiles-sync wrote.
# Usage: unpushed_commits <checkout>
# Output, only with open commits: "<count>|<command that shows>|<command that pushes>"
unpushed_commits() {
  local dir="$1" branch remote default upstream count shown
  local tilde='~'
  branch="$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null)" || return 0
  remote="$(git -C "$dir" config "branch.$branch.remote" 2>/dev/null)" || return 0
  default="$(git -C "$dir" symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>/dev/null)" || return 0
  upstream="$(git -C "$dir" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" || return 0
  [ "$upstream" = "$default" ] && [ "$default" = "$remote/$branch" ] || return 0
  count="$(git -C "$dir" rev-list --count '@{u}..HEAD' 2>/dev/null)" || return 0
  if [ "$count" -eq 0 ]; then
    rm -f "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/sync-needs-review"
    return 0
  fi
  case "$dir" in
    "$HOME"/*) shown="$tilde/$(printf '%q' "${dir#"$HOME"/}")" ;;
    *) shown="$(printf '%q' "$dir")" ;;
  esac
  printf '%s|git -C %s log --oneline @{u}..|git -C %s push %s %s\n' "$count" "$shown" "$shown" "$remote" "$branch"
}
