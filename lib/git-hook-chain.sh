# shellcheck shell=bash
# Picks the per-repo hooks that the global dotfiles git hooks chain to.
#
# The global hooks in git-hooks/ run through `core.hooksPath`, so git ignores
# the repo's own hooks folder. After their gates pass, they call these hooks:
#
#   1. <git common dir>/hooks/<name>: where git itself keeps a repo's hooks
#      (githooks(5)). A clone never fills it, so only you or your tools
#      (pre-commit, git-secrets, lefthook) put a hook there.
#   2. <work tree>/hooks/<name>: a tracked file that comes with the clone.
#      It runs only when the repo opts in with
#      `git config --local dotfiles.chainTrackedHooks true`. A clone cannot
#      set local config, so a cloned repo cannot run its own code (#1136).
#
# A candidate that is the running hook itself (same folder or same file) is
# skipped, so a copy of a global hook in .git/hooks does not call itself.
#
# Works in bash 3.2 (git-hooks/commit-msg runs under /bin/bash).

# git_hook_chain_targets <hook-name> <running-hook-dir>
# Prints each hook to run, one absolute path per line, in run order.
git_hook_chain_targets() {
  local name="$1" self_dir="$2" common top chain
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  [ -z "$common" ] || _git_hook_chain_emit "$common/hooks" "$name" "$self_dir"
  chain="$(git config --local --type=bool --get dotfiles.chainTrackedHooks 2>/dev/null || true)"
  if [ "$chain" = true ]; then
    top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    [ -z "$top" ] || _git_hook_chain_emit "$top/hooks" "$name" "$self_dir"
  fi
  return 0
}

_git_hook_chain_emit() {
  local dir="$1" name="$2" self_dir="$3"
  [ -f "$dir/$name" ] && [ -x "$dir/$name" ] || return 0
  if [ "$dir" -ef "$self_dir" ] || [ "$dir/$name" -ef "$self_dir/$name" ]; then
    return 0
  fi
  printf '%s\n' "$dir/$name"
}
