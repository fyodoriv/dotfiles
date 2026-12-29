#!/bin/bash
# Sync commits that are not on a remote. It reads only local refs, so it never
# fetches. It prints nothing on another branch than the default one, without an
# upstream, or when the recorded default branch of the remote is unknown.
# It also judges the review note that dotfiles-sync wrote, one line per skipped
# push ("<time> <remote> <commit>"), and removes the closed lines.
# Usage: unpushed_commits <checkout>
# Output, at most one line of each kind:
#   push|<count>|<command that shows>|<command that pushes>   waits on this branch
#   old|<count>|<command that shows>|<command that ends it>   noted, not on the branch
unpushed_commits() {
  local dir="$1" branch remote default upstream ahead shown
  branch="$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null)" || return 0
  remote="$(git -C "$dir" config "branch.$branch.remote" 2>/dev/null)" || return 0
  default="$(git -C "$dir" symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>/dev/null)" || return 0
  upstream="$(git -C "$dir" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" || return 0
  [ "$upstream" = "$default" ] && [ "$default" = "$remote/$branch" ] || return 0
  ahead="$(git -C "$dir" rev-list '@{u}..HEAD' 2>/dev/null)" || return 0
  shown="$(_unpushed_shown "$dir")"
  if [ -n "$ahead" ]; then
    printf 'push|%s|git -C %s log --oneline @{u}..|git -C %s push %s %s\n' \
      "$(grep -c . <<< "$ahead")" "$shown" "$shown" "$remote" "$branch"
  fi
  _unpushed_note "$dir" "$branch" "$shown" "$ahead"
}

# A path as a shell word, with $HOME written as ~.
_unpushed_shown() {
  local tilde='~'
  case "$1" in
    "$HOME"/*) printf '%s/%q' "$tilde" "${1#"$HOME"/}" ;;
    *) printf '%q' "$1" ;;
  esac
}

# True when the default branch of the remote has the commit, or the same change.
_unpushed_reached() { # <checkout> <remote> <default branch name> <commit>
  local target
  target="$(git -C "$1" symbolic-ref --quiet "refs/remotes/$2/HEAD" 2>/dev/null)" || target="refs/remotes/$2/$3"
  git -C "$1" rev-parse --verify --quiet "$target" > /dev/null || return 1
  git -C "$1" merge-base --is-ancestor "$4" "$target" 2>/dev/null && return 0
  [[ "$(git -C "$1" cherry "$target" "$4" "$4^" 2>/dev/null)" == "- "* ]]
}

# A line is closed when it names no commit (damaged), or its commit reached the
# remote of that line. A commit that this checkout does not know stays, unnamed:
# the note is shared, so another clone can know it.
_unpushed_note() { # <checkout> <branch> <shown checkout> <commits ahead>
  local note="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/sync-needs-review"
  local line remote sha full i judged=0 closed=0 kept="" older="" count=0
  local -a lines=()
  [ -f "$note" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do lines+=("$line"); done < "$note"
  # Newest first. Only 20 lines with a known commit are judged, to stay quick;
  # older ones wait in the note until newer lines close.
  for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
    line="${lines[i]}"
    read -r _ remote sha _ <<< "$line"
    if ! [[ "$sha" =~ ^[0-9a-f]{4,64}$ ]]; then
      closed=1
      continue
    fi
    if [ "$judged" -lt 20 ] && full="$(git -C "$1" rev-parse --verify --quiet "$sha^{commit}")"; then
      judged=$((judged + 1))
      if _unpushed_reached "$1" "$remote" "$2" "$full"; then
        closed=1
        continue
      fi
      # A commit that waits on the branch is counted there already.
      if [[ $'\n'"$4"$'\n' != *$'\n'"$full"$'\n'* && " $older " != *" $sha "* ]]; then
        older=" $sha$older"
        count=$((count + 1))
      fi
    fi
    kept="$line"$'\n'"$kept"
  done
  if [ -z "$kept" ]; then
    rm -f "$note"
  elif [ "$closed" -eq 1 ]; then
    printf '%s' "$kept" > "$note.$$" && mv -f "$note.$$" "$note"
  fi
  [ "$count" -eq 0 ] ||
    printf 'old|%s|git -C %s show%s|rm %s\n' "$count" "$3" "$older" "$(_unpushed_shown "$note")"
}
