#!/bin/bash
# Blocks destructive git commands before Claude executes them.
# Receives tool input as JSON on stdin.

set -euo pipefail
set -f # Keep branch words literal when split below.
# SECONDS counts the hook's whole run; it caps the total time spent in gh.
SECONDS=0
_hook_dir="${_dotfiles_hook_dir:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)}"; unset BASH_ENV ENV
# shellcheck source=refuse.sh
source "$_hook_dir/refuse.sh" || exit 2
# shellcheck source=native-dispatch.sh
if [ -r "$_hook_dir/native-dispatch.sh" ]; then source "$_hook_dir/native-dispatch.sh"; fi
# shellcheck source=bootstrap-endpoint-path.sh
source "$_hook_dir/bootstrap-endpoint-path.sh"
# bash-hooks.sh has read the input already.
input="${_dotfiles_hook_input-$(cat)}"
command="${_dotfiles_hook_command-$(printf '%s' "$input" \
  | /usr/bin/plutil -extract tool_input.command raw -o - -- - 2>/dev/null || true)}"
if [ -z "$command" ]; then
  refuse 'missing or invalid command input.'
fi
hook_cwd="${_dotfiles_hook_cwd-$(printf '%s' "$input" \
  | /usr/bin/plutil -extract cwd raw -o - -- - 2>/dev/null || true)}"

# The hook runner drops a guard that runs past its limit and then runs the
# command unchecked. So the checks of a long command run in a child with their
# own, shorter limit, and a child that passes it is a refusal. Short commands
# skip the two extra processes. Standalone calls own their groups. Under
# bash-hooks.sh the supervisor cleans up the entire group, including sleep.
guard_with_limit() {
  local limit="${DOTFILES_GIT_GUARD_LIMIT:-20}" child timer status=0 group_prefix=-
  case "$limit" in ''|*[!0-9]*) limit=20 ;; esac
  if [ "${_dotfiles_supervised:-}" = 1 ]; then
    group_prefix=
  else
    set -m
  fi
  # Bash can report a harmless "setpgid" race when it starts a job. Keep that
  # off the message the agent reads; the child still writes to stderr (fd 3).
  exec 3>&2 2>/dev/null
  (
    exec 2>&3 3>&-
    _guard_child=1
    # shellcheck disable=SC2034 # read by native-dispatch.sh
    DOTFILES_NATIVE_GUARD_BYPASS=1
    _dotfiles_hook_dir="$_hook_dir" _dotfiles_hook_input="$input"
    _dotfiles_hook_command="$command" _dotfiles_hook_cwd="$hook_cwd"
    set +m
    # shellcheck source=/dev/null # this file
    source "${BASH_SOURCE[0]}"
  ) </dev/null &
  child=$!
  (sleep "$limit"; kill -KILL -- "$group_prefix$child") </dev/null >/dev/null 2>&1 3>&- &
  timer=$!
  set +m
  exec 2>&3 3>&-
  { wait "$child" || status=$?; } 2>/dev/null
  kill -KILL -- "$group_prefix$timer" 2>/dev/null || true
  { wait "$timer" || true; } 2>/dev/null
  if [ "$status" -eq 137 ]; then
    refuse "the git guard could not check this command within ${limit} s. No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>."
  fi
  # A check that died gave no answer: refuse, or the runner lets the command run.
  if [ "$status" -gt 128 ]; then
    refuse "the git guard crashed (status $status) before it finished this command. No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>."
  fi
  exit "$status"
}
if [ -z "${_guard_child-}" ] && [ "${#command}" -gt 2048 ]; then guard_with_limit; fi

# A note body is data: a here-document with a quoted opener whose reader only
# keeps the text. Cut each proven body out before any check reads the command.
# Parser failures, special files, shells and pipelines retain the original check.
without_note_bodies() {
  local LC_ALL=C notes destinations path parent spans start end stripped="$command"
  command -v shfmt >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 1
  notes=$(printf '%s' "$command" | shfmt --to-json 2>/dev/null |
    jq -ce -f "$_hook_dir/plain-document-write.jq" 2>/dev/null) || return 1
  destinations=$(printf '%s' "$notes" | jq -r '.destinations[]') || return 1
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in /*) ;; *) path="${hook_cwd:-$PWD}/$path" ;; esac
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then return 1; fi
    parent=$(cd "$(dirname "$path")" 2>/dev/null && pwd -P) || return 1
    case "$parent" in /dev|/dev/*|/proc|/proc/*|/sys|/sys/*) return 1 ;; esac
  done <<< "$destinations"
  spans=$(printf '%s' "$notes" | jq -r '.spans[] | @tsv') || return 1
  while IFS=$'\t' read -r start end; do
    [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
    [ "$start" -le "$end" ] && [ "$end" -le "${#stripped}" ] || return 1
    stripped="${stripped:0:start}${stripped:end}"
  done <<< "$spans"
  printf '%s' "$stripped"
}
case "$command" in
  *'<<'*)
    if _without_notes=$(without_note_bodies); then command="$_without_notes"; fi
    ;;
esac
unset _without_notes

block() {
  refuse "'$1' is not permitted. Ask the user to run it manually."
}

# The merged-branch allowance needs one plain git call. Say so, so an agent
# retries in that form instead of handing a safe delete to the user.
block_branch_delete() {
  if [[ "$command" =~ (^|[[:space:]])branch[[:space:]]+(-f|--force)([[:space:]]|$) ]]; then
    refuse "Cannot verify that moving this branch keeps its old tip. Create a new branch at the destination instead. A forced move needs one plain command and a merged tip or another ref that keeps it."
  fi
  refuse "'git branch -D' is allowed only for a branch whose PR is merged, as one plain command with nothing before git and no chain: git -C <absolute repo path> branch -D <branch>. Retry in that form; if it still blocks, the branch is not proven merged, so ask the user. If the command only names the delete (a note, a search, a loop that reads branch names): write the text or script with the file tool and pass the file, and read branch names in a command of their own."
}

# A squash merge leaves the branch commits off the default branch, so the safe
# lowercase delete refuses the branch. Treat a branch as merged only when:
#   1. its tip is already in the default branch, or
#   2. its whole diff is already on the default branch as one commit (same
#      stable patch-id), or
#   3. its tip is the head commit of a MERGED pull request into the default
#      branch (gh is asked last, only for branches 1 and 2 do not prove).

# Run gh under gtimeout or timeout. The time for ALL gh calls together is capped
# (DOTFILES_GH_BUDGET, default 15 s); one call gets at most DOTFILES_GH_TIMEOUT
# (default 10 s). With no timeout binary the PR proof is skipped, because a perl
# alarm cannot stop gh (Go ignores SIGALRM). A hung, missing, or over-budget gh
# gives no output, so the PR proof fails and the branch stays blocked.
# DOTFILES_TIMEOUT_BIN overrides the lookup (empty = none; used by tests).
gh_with_timeout() {
  local t="${DOTFILES_GH_TIMEOUT:-10}" budget="${DOTFILES_GH_BUDGET:-15}" tmo left
  tmo="${DOTFILES_TIMEOUT_BIN-$(command -v gtimeout || command -v timeout || true)}"
  [ -n "$tmo" ] || return 1
  left=$(( budget - SECONDS ))
  [ "$left" -gt 0 ] || return 1
  [ "$t" -le "$left" ] || t="$left"
  # GNU timeout otherwise moves gh out of the supervised process group.
  if [ "${_dotfiles_supervised:-}" = 1 ]; then
    "$tmo" --foreground "$t" "${DOTFILES_GH:-gh}" "$@"
  else
    "$tmo" "$t" "${DOTFILES_GH:-gh}" "$@"
  fi
}

# Print the default branch ref (refs/remotes/origin/<name>) or fail closed. A
# forged origin/HEAD that points outside refs/remotes/origin/ is refused.
default_ref() {
  # Status 1: git says there is no default branch. Status 2: git gave no answer.
  # With "strict", status 3: a branch was found, but after a lookup error.
  local target cand got status=1
  if target="$(query_git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"; then
    case "$target" in
      refs/remotes/origin/?*) printf '%s\n' "$target"; return 0 ;;
      *) return 1 ;;
    esac
  else
    got=$?
    [ "$got" -eq 1 ] || status=2
  fi
  for cand in main master; do
    if query_git show-ref --verify --quiet "refs/remotes/origin/$cand"; then
      printf 'refs/remotes/origin/%s\n' "$cand"
      [ "${1-}" = strict ] && [ "$status" -eq 2 ] && return 3
      return 0
    else
      got=$?
      [ "$got" -eq 1 ] || status=2
    fi
  done
  return "$status"
}

# Patch-ids of the default branch's last 200 commits, computed once per run.
FP_CACHE="" FP_DONE=0
default_fingerprints() {
  local default="$1" cand
  [ "$FP_DONE" -eq 1 ] && return 0
  FP_CACHE="$(git log -n 200 --format=%H "$default" | while read -r cand; do
    git show "$cand" | git patch-id --stable | cut -d' ' -f1
  done)"
  FP_DONE=1
}

branch_is_merged() {
  local branch="$1" tip default name base pid out
  git show-ref --verify --quiet "refs/heads/$branch" || return 1
  tip="$(git rev-parse "refs/heads/$branch")" || return 1
  default="$(default_ref)" || return 1
  name="${default#refs/remotes/origin/}"
  # Never trust a default branch that carries the name of the branch to delete.
  [ "$name" != "$branch" ] || return 1
  if git merge-base --is-ancestor "$tip" "$default" 2>/dev/null; then return 0; fi
  base="$(git merge-base "$default" "$tip" 2>/dev/null)" || return 1
  pid="$(git diff "$base" "$tip" | git patch-id --stable | cut -d' ' -f1)"
  if [ -n "$pid" ]; then
    default_fingerprints "$default"
    if grep -qx -- "$pid" <<<"$FP_CACHE"; then return 0; fi
  fi
  # Only a PR merged into the default branch counts (not a side branch). Save
  # gh's answer first: grep -q would stop reading early and kill a big answer.
  out="$(gh_with_timeout pr list --state merged --head "$branch" --base "$name" \
    --json headRefOid --jq '.[].headRefOid' 2>/dev/null)" || return 1
  grep -qx -- "$tip" <<<"$out"
}

# A glued option value still starts a git call: rebase -x<cmd>, grep -O<cmd>,
# clone -u<cmd>, --extcmd=<cmd> and the ! of a shell alias.
is_git_word() {
  case "$1" in
    [gG][iI][tT]|-[xOu][gG][iI][tT]|-[!-]*[xOu][gG][iI][tT]|*[=!][gG][iI][tT]) return 0 ;;
  esac
  return 1
}
is_branch_word() { case "$1" in [bB][rR][aA][nN][cC][hH]) return 0 ;; esac; return 1; }

# True when the word is a long option that git would read as --delete (or
# --force): git accepts any unambiguous prefix. Every prefix of delete counts
# (--d, --de); force needs 4 letters (--fo and --for clash with --format).
is_long_prefix() {
  local name="${1#--}" min=1
  [ "$2" = force ] && min=4
  [ "${#name}" -ge "$min" ] || return 1
  case "$2" in "$name"*) return 0 ;; esac
  return 1
}

# Bash 3.2 rescans the whole string for each ${x//y/} match, so a large text
# with many matches takes minutes. Word splitting reads it once: split the
# caller's text at every character of $1 and join the fields with $2 (globbing is
# off). A separator at the very end is dropped, which changes no word.
rejoin() {
  local LC_ALL=C IFS="$1"
  local -a fields
  # shellcheck disable=SC2206
  fields=($text)
  IFS="$2"
  text="${fields[*]-}"
}

# Set the caller's array w to the words of the command, quotes and \ dropped.
unquoted_words() {
  local text="$command"
  rejoin "\"'\\" ''
  # shellcheck disable=SC2206
  w=($text)
}

# A command can hide a subcommand from the word checks: a quoted global option
# value splits at its spaces or separators, an inline alias holds the delete,
# and for-each-repo names the subcommand after its own options. Set _reworded to
# the command with those read as Git reads them. The checks read it as well as
# the command, never in its place.
_value_re=$'^([^[:space:]"\'\\\\]|\'[^\']*\'|"([^"\\\\]|\\\\.)*"|\\\\"[^"\\\\]*\\\\"|\\\\.)+'
# Only a value with a quote or backslash, or an alias, can change.
_option_re=$'^(.*[[:space:]])(-[cC]|--(git-dir|work-tree|namespace|config-env|attr-source))([[:space:]]+|=)(([^[:space:]"\'\\\\]*["\'\\\\]|[aA][lL][iI][aA][sS]\\.).*)$'
_config_start_re=$'^\\\\?["\']?[A-Za-z][A-Za-z0-9-]*\\.'
_each_repo_re='^(.*)for-each-repo([[:space:]]+(--con[a-z]*[[:space:]]+[^-[:space:]][^[:space:]]*|-[^[:space:]]*))*([[:space:]].*)$'
# A command over 8 KB is not rewritten: each match reads the text again and the
# checks then read it twice, which could pass the guard's time limit.
reword_options() {
  local LC_ALL=C rest="$1" out="" opt sep after value plain
  _reworded="$1"
  [ "${#1}" -le 8192 ] || return 0
  case "$1" in *[gG][iI][tT]*) ;; *) return 0 ;; esac
  case "$1" in *[\"\'\\]*|*[aA][lL][iI][aA][sS].*|*for-each-repo*) ;; *) return 0 ;; esac
  # A regex over a long command is costly: run it only when an option is there.
  case "$1" in
    *[[:space:]]-[cC][[:space:]=]*|*--git-dir*|*--work-tree*|*--namespace*|*--config-env*|*--attr-source*) ;;
    *) rest="" out="$1" ;;
  esac
  while [[ "$rest" =~ $_option_re ]]; do
    rest="${BASH_REMATCH[1]}" opt="${BASH_REMATCH[2]}" sep="${BASH_REMATCH[4]}"
    after="${BASH_REMATCH[5]}$out"
    out="$opt$sep$after"
    [[ "$after" =~ $_value_re ]] || continue
    value="${BASH_REMATCH[0]}"
    case "$opt" in
      -c|--config-env)
        # Only a name.key value is git config; bash -c text stays as it is.
        [[ "$value" =~ $_config_start_re ]] || continue
        plain="${value//\"/}"
        plain="${plain//\'/}"
        plain="${plain//\\/}"
        case "$plain" in
          [aA][lL][iI][aA][sS].*=*)
            plain="${plain#*=}"
            out="${plain#!}${after:${#value}}"
            continue ;;
        esac ;;
    esac
    case "$value" in *[\"\'\\]*) out="$opt${sep}Q${after:${#value}}" ;; esac
  done
  _reworded="$rest$out"
  while [[ "$_reworded" =~ $_each_repo_re ]]; do
    _reworded="${BASH_REMATCH[1]}${BASH_REMATCH[4]}"
  done
}

looks_like_branch_delete() {
  names_branch_delete && return 0
  reword_options "$command"
  [ "$_reworded" != "$command" ] || return 1
  local command="$_reworded"
  names_branch_delete
}

# True when the command could destroy or overwrite a local branch: the old
# literal text anywhere, or a git word, then global options, then a subcommand
# that can do it:
#   branch   with -D, -d with -f, --delete with --force (or prefixes), -M, -m
#            with -f, or a lone -f/--force (moves a branch);
#   update-ref  with -d, --stdin, or a refs/heads/ word;
#   push     with a "." word (push to this same repo, e.g. ". :<branch>").
# Words are normalized first (quotes and backslashes dropped, path stripped),
# so 'git', g''it, \git, /usr/bin/git and git \branch are all seen. A command
# the shell rewrites before git runs ($'..', ${..}, $(..), backticks, a glob in
# the git path) that also names branch or update-ref and a delete-like flag is
# a match too. The strict parser below then rejects every such form, so they
# block.
names_branch_delete() {
  local -a w rw
  local n opt word base dyn=0 sub=0 flagish=0 rwflag=0 ro=0
  case "$command" in
    *[gG][iI][tT]" "[bB][rR][aA][nN][cC][hH]" -D"*) return 0 ;;
  esac
  unquoted_words
  # shellcheck disable=SC2206
  rw=($command)
  n=${#w[@]}
  # Shell-rewrite spellings: the words below cannot be read, so fail closed.
  case "$command" in
    *\$\'*|*\$\"*|*\$\{*|*\$\(*|*\`*) dyn=1 ;;
    *'$'*' branch '*) dyn=2 ;;
  esac
  for word in "${rw[@]}"; do
    base="${word##*/}"
    case "$base" in
      *[\?\*\[]*) [ "${#base}" -le 4 ] && dyn=1 ;;
    esac
    case "$word" in
      \$\'*|\$\{*|\`*) rwflag=1 ;;
    esac
  done
  if [ "$dyn" -ne 0 ]; then
    # Scan one invocation at a time (split at ; && || | &). In each, the
    # subcommand must follow a git word (or a rewritten word, which could be
    # git) and global options; a delete-like flag counts only after it. Words
    # of other commands (commit messages, search patterns) never count (#502).
    local g=0 skip=0 dynw bare
    for opt in "${w[@]}" ";"; do
      case "$opt" in
        *\;|\;*|'&&'|'||'|'|'|'&')
          # A rewritten word could expand to a flag, unless the command is in a
          # read-only listing mode (git branch --list ${x}).
          if [ "$sub" -eq 1 ] && { [ "$flagish" -eq 1 ] || { [ "$rwflag" -eq 1 ] && [ "$ro" -eq 0 ]; }; }; then
            return 0
          fi
          g=0 skip=0 sub=0 flagish=0 rwflag=0 ro=0
          continue ;;
      esac
      dynw=0
      case "$opt" in \$*|*\`*) dynw=1 ;; esac
      # A leading $ comes from $'branch' once its quotes are dropped.
      bare="${opt#\$}"
      if [ "$sub" -eq 1 ]; then
        case "$bare" in
          --list|-l|--show-current|--contains|--merged|--no-merged|--points-at) ro=1 ;;
        esac
        case "$opt" in
          --*) if is_long_prefix "$opt" delete || is_long_prefix "$opt" force; then flagish=1; fi ;;
          -?*) case "$opt" in *[DdfMm]*) flagish=1 ;; esac ;;
        esac
        [ "$dynw" -eq 1 ] && rwflag=1
      elif [ "$g" -ne 0 ]; then
        if [ "$skip" -eq 1 ]; then
          skip=0
        elif is_branch_word "$bare" || [ "$bare" = update-ref ]; then
          # A plain variable only warrants the extra scan if it could
          # supply the executable. A -C operand is skipped above. For
          # literal Git, check_git_commands checks variable options.
          if [ "$dyn" -eq 1 ] || [ "$g" -eq 2 ]; then sub=1; fi
        else
          case "$opt" in
            -C|--git-dir|--work-tree|--namespace|-c|--config-env) skip=1 ;;
            -*) ;;
            # The rest of a split substitution ($(echo git) gives "git)").
            *[gG][iI][tT]*|*\)|*\`) ;;
            *) [ "$dynw" -eq 1 ] || g=0 ;;
          esac
        fi
      else
        case "${bare##*/}" in *[gG][iI][tT]*|*[\?\*\[]*) g=1 ;; esac
        [ "$dynw" -eq 1 ] && g=2
      fi
    done
  fi
  git_words_delete_branch
}

# True when a git word in the array w (set by the caller) starts a call that
# could destroy or overwrite a local branch. Every later word counts, so a
# caller that passes one parsed command checks only that command.
# One pass: bash 3.2 reads ${w[i]} by walking the array, so no index loops.
# Later words only add flags, so the first call of each kind covers the rest.
git_words_delete_branch() {
  # Looking for the subcommand after a git word and its global options:
  # a plain, b after an option that can define an alias (-c, unknown), c and d
  # the same two while the next word is an option's value.
  local word a=0 b=0 c=0 d=0 na nb nc nd found unk
  # Subcommands seen so far, and the branch flags after each of the two kinds.
  local rewritten=0 uref=0 push=0 br=0 other=0
  local hD hd hf hM od=0 of=0
  for word in ${w[@]+"${w[@]}"}; do
    if [ "$rewritten" -eq 1 ]; then
      case "$word" in
        --*) if is_long_prefix "$word" delete || is_long_prefix "$word" force; then return 0; fi ;;
        -?*) case "$word" in *[DdfMm]*) return 0 ;; esac ;;
      esac
    fi
    if [ "$uref" -eq 1 ]; then
      # A shell operator may be attached to the last option in this
      # whitespace-only prefilter. The parsed check reads the full word.
      case "${word%%[;&|)]*}" in -d|--stdin|refs/heads/*|refs/remotes/*) return 0 ;; esac
    fi
    if [ "$push" -eq 1 ] && [ "$word" = "." ]; then return 0; fi
    if [ "$br" -eq 1 ] || [ "$other" -eq 1 ]; then
      hD=0 hd=0 hf=0 hM=0
      case "$word" in
        --*)
          if is_long_prefix "$word" delete; then hd=1; fi
          if is_long_prefix "$word" force; then hf=1; fi ;;
        -?*)
          case "$word" in *D*) hD=1 ;; esac
          case "$word" in *d*) hd=1 ;; esac
          case "$word" in *f*) hf=1 ;; esac
          case "$word" in *M*) hM=1 ;; esac ;;
      esac
      if [ "$br" -eq 1 ]; then
        # Moving or renaming over a branch only counts for the branch subcommand.
        if [ "$hD" -eq 1 ] || [ "$hM" -eq 1 ] || [ "$hf" -eq 1 ]; then return 0; fi
      fi
      if [ "$other" -eq 1 ]; then
        [ "$hD" -eq 0 ] || return 0
        [ "$hd" -eq 0 ] || od=1
        [ "$hf" -eq 0 ] || of=1
        if [ "$od" -eq 1 ] && [ "$of" -eq 1 ]; then return 0; fi
      fi
    fi
    na=$c nb=$d nc=0 nd=0 found=0 unk=0
    if [ "$a" -eq 1 ] || [ "$b" -eq 1 ]; then
      case "$word" in
        -C|--git-dir|--work-tree|--namespace) [ "$a" -eq 0 ] || nc=1; [ "$b" -eq 0 ] || nd=1 ;;
        -c) nd=1 ;;
        --config-env) nd=1; _alias_candidate=1 ;;
        --config-env=*) nb=1; _alias_candidate=1 ;;
        --git-dir=*|--work-tree=*|--namespace=*|--no-pager|-p|--paginate)
          [ "$a" -eq 0 ] || na=1; [ "$b" -eq 0 ] || nb=1 ;;
        -*) nb=1 ;;
        *) found=1 unk=$b ;;
      esac
    fi
    if [ "$found" -eq 1 ]; then
      # A rewritten subcommand ($'branch', $(..), a backtick) cannot be read: it
      # is a match when a delete-like flag follows, and the parser then blocks.
      case "$word" in \$*|*\`*) rewritten=1 ;; esac
      case "$word" in
        update-ref) uref=1 ;;
        push) push=1 ;;
        # Reuse this pass to flag possible aliases. A shell separator can
        # still be attached to a builtin in the unquoted word list.
        status|diff|log|show|rev-parse|ls-files|fetch|add|switch|grep|tag|remote|branch) ;;
        *) case "${word%%[;&|)]*}" in
             status|diff|log|show) ;;
             *) _alias_candidate=1 ;;
           esac ;;
      esac
      if is_branch_word "$word"; then br=1; elif [ "$unk" -eq 1 ]; then other=1; fi
    fi
    if is_git_word "${word##*/}"; then na=1
    else case "$word" in *[\(\;\&\|]git) _alias_candidate=1 ;; esac
    fi
    a=$na b=$nb c=$nc d=$nd
  done
  return 1
}

# A branch that does not exist yet has nothing to lose; an existing one needs
# the merged proof.
target_ok() {
  git show-ref --verify --quiet "refs/heads/$1" || return 0
  branch_is_merged "$1"
}

# Keep nocasematch local to the comparison. On a case-insensitive volume
# two spellings can name the same loose branch. Symbolic refs follow it.
has_independent_ref() (
  local other symbolic
  shopt -s nocasematch
  while read -r other symbolic; do
    if [[ -n "$other" && "$other" != "$1" && -z "$symbolic" ]]; then return 0; fi
  done
  return 1
)

# Only a move can use this proof. A fetch can prune a remote-tracking
# ref, so only a local branch or tag can preserve an unmerged tip.
move_target_ok() {
  local ref="refs/heads/$1" tip refs
  git rev-parse --git-dir >/dev/null 2>&1 || return 1
  if git symbolic-ref -q "$ref" >/dev/null; then return 1; fi
  git show-ref --verify --quiet "$ref" || { [ "$?" -eq 1 ]; return; }
  tip=$(git rev-parse --verify "$ref^{commit}") || return 1
  refs=$(git for-each-ref --contains="$tip" --format='%(refname) %(symref)' refs/heads refs/tags) || return 1
  has_independent_ref "$ref" <<< "$refs" && return 0
  branch_is_merged "$1"
}

# True when the command is one plain git call that deletes or overwrites
# branches and every branch it would lose is proven merged, in the repo the
# command acts on. Anything unusual fails closed.
branch_delete_allowed() {
  local rest word seen=0 name_re='^[A-Za-z0-9._/-]+$' dir_re='^[A-Za-z0-9._/-]+$'
  local rev_re='^[A-Za-z0-9._/~^@-]+$' hex_re='^[0-9a-f]{7,64}$'
  local -a w names
  local i n opt dflag=0 Dflag=0 fflag=0 Mflag=0 mflag=0 gitdir="" sub name
  # A chained command (; & | newline) may hide a second delete, and a backslash
  # can continue the line. Fail closed on any of them, anywhere in the command.
  # A redirect to /dev/null or stderr-to-stdout never changes which branches go,
  # but only as its own word: glued to a name (m2>&1) it stays and fails below.
  case "$command" in *$'\n'*) return 1 ;; esac
  rest=" $command "
  for _ in 1 2 3; do
    rest="${rest// 2>&1 / }"
    rest="${rest// 2>\/dev\/null / }"
    rest="${rest// >\/dev\/null / }"
  done
  case "$rest" in *[\;\&\|\\$'\n']*) return 1 ;; esac
  # shellcheck disable=SC2206
  w=($rest)
  n=${#w[@]}
  [ "$n" -ge 3 ] || return 1
  # Nothing may come before git (a cd, GIT_DIR=..., another command).
  is_git_word "${w[0]}" || return 1
  if [ -n "$hook_cwd" ]; then cd "$hook_cwd" 2>/dev/null || return 1; fi
  i=1
  # Global options: only -C <dir> and --git-dir[=]<dir> are understood.
  while [ "$i" -lt "$n" ]; do
    opt="${w[i]}"
    case "$opt" in
      -C)
        [ $((i + 1)) -lt "$n" ] || return 1
        [[ "${w[i+1]}" =~ $dir_re ]] || return 1
        cd "${w[i+1]}" 2>/dev/null || return 1
        i=$((i + 2)) ;;
      --git-dir)
        [ $((i + 1)) -lt "$n" ] || return 1
        [[ "${w[i+1]}" =~ $dir_re ]] || return 1
        gitdir="${w[i+1]}"; i=$((i + 2)) ;;
      --git-dir=*)
        gitdir="${opt#--git-dir=}"
        [[ "$gitdir" =~ $dir_re ]] || return 1
        i=$((i + 1)) ;;
      -*) return 1 ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 1
  if [ -n "$gitdir" ]; then
    gitdir="$(cd "$gitdir" 2>/dev/null && pwd -P)" || return 1
    export GIT_DIR="$gitdir"
  fi
  sub="${w[i]}"
  i=$((i + 1))
  case "$sub" in
    update-ref)
      # update-ref [-d] [--no-deref] <refs/...> [<value>]
      for ((; i < n; i++)); do
        word="${w[i]}"
        case "$word" in
          -d|--no-deref) continue ;;
          refs/remotes/*) return 1 ;;
          refs/heads/*)
            name="${word#refs/heads/}"
            [[ "$name" =~ $name_re ]] || return 1
            target_ok "$name" || return 1
            seen=1 ;;
          refs/*)
            [[ "$word" =~ $name_re ]] || return 1
            seen=1 ;;
          *)
            # A value (commit or revision) may follow the ref, never lead.
            [ "$seen" -eq 1 ] || return 1
            { [[ "$word" =~ $hex_re ]] || [[ "$word" =~ $rev_re ]]; } || return 1
            case "$word" in -*) return 1 ;; esac ;;
        esac
      done
      [ "$seen" -eq 1 ]
      return ;;
    push)
      # push . :<branch> ...: only deletions into this same repo are understood.
      [ "${w[i]}" = "." ] || return 1
      i=$((i + 1))
      for ((; i < n; i++)); do
        word="${w[i]}"
        case "$word" in
          :refs/heads/*) name="${word#:refs/heads/}" ;;
          :*) name="${word#:}" ;;
          *) return 1 ;;
        esac
        [[ "$name" =~ $name_re ]] || return 1
        case "$name" in -*) return 1 ;; esac
        target_ok "$name" || return 1
        seen=1
      done
      [ "$seen" -eq 1 ]
      return ;;
    *)
      is_branch_word "$sub" || return 1 ;;
  esac
  names=()
  for ((; i < n; i++)); do
    word="${w[i]}"
    case "$word" in
      --) continue ;;
      --delete) dflag=1; continue ;;
      --force) fflag=1; continue ;;
      --*)
        # A shortened long option (--del, --forc) is the same option.
        if is_long_prefix "$word" delete; then dflag=1; continue; fi
        if is_long_prefix "$word" force; then fflag=1; continue; fi
        return 1 ;;
      -D) Dflag=1; continue ;;
      -d) dflag=1; continue ;;
      -f) fflag=1; continue ;;
      -M) Mflag=1; continue ;;
      -m) mflag=1; continue ;;
      -df|-fd) dflag=1; fflag=1; continue ;;
      -Df|-fD) Dflag=1; fflag=1; continue ;;
    esac
    # Strict allow list: no braces, quotes, expansions, globs, or other flags
    # (-Dr and -r would touch remote-tracking refs).
    [[ "$word" =~ $name_re ]] || return 1
    case "$word" in -*) return 1 ;; esac
    names+=("$word")
  done
  [ "${#names[@]}" -ge 1 ] || return 1
  if [ "$Dflag" -eq 1 ] || { [ "$dflag" -eq 1 ] && [ "$fflag" -eq 1 ]; }; then
    # Delete: every branch named must exist and be proven merged.
    [ "$Mflag" -eq 0 ] && [ "$mflag" -eq 0 ] || return 1
    for name in "${names[@]}"; do
      branch_is_merged "$name" || return 1
    done
    return 0
  fi
  [ "$dflag" -eq 0 ] || return 1
  if [ "$Mflag" -eq 1 ] || { [ "$mflag" -eq 1 ] && [ "$fflag" -eq 1 ]; }; then
    # Rename over the last name: its old tip must be proven merged.
    target_ok "${names[${#names[@]} - 1]}"
    return
  fi
  if [ "$fflag" -eq 1 ] && [ "$mflag" -eq 0 ]; then
    # Move the first name to another commit.
    move_target_ok "${names[0]}"
    return
  fi
  return 1
}

# A lone rg search reads its quoted pattern as data, never runs it (#472).
# Only the trusted Homebrew installations qualify. Do not execute a candidate
# to identify it: an unknown executable or spoofed version is not evidence.
# Inherited config and every option outside the small read-only allowlist keep
# the conservative text match below.
trusted_search() {
  [ -z "${RIPGREP_CONFIG_PATH+x}" ] || return 1
  local rg_path
  rg_path=$(type -P rg) || return 1
  case "$rg_path" in
    /opt/homebrew/bin/rg|/usr/local/bin/rg) ;;
    *) return 1 ;;
  esac
  [ -x "$rg_path" ] && [ "$(command -v rg)" = "$rg_path" ] || return 1
}
literal_search_only() {
  trusted_search || return 1
  case "$command" in
    "rg "*) ;;
    *) return 1 ;;
  esac
  case "$command" in
    *[\;\&\|\`\$\<\>\(\)\\]*|*$'\n'*) return 1 ;;
  esac
  local rest quote pattern after path opt
  rest=${command#rg }
  for opt in -n --line-number -F --fixed-strings; do
    case "$rest" in
      "$opt "*) rest=${rest#"$opt "}; break ;;
    esac
  done
  case "$rest" in
    \'*) quote="'" ;;
    \"*) quote='"' ;;
    *) return 1 ;;
  esac
  rest=${rest#"$quote"}
  pattern=${rest%%"$quote"*}
  case "$pattern" in -*) return 1 ;; esac
  after=${rest#*"$quote"}
  [ "$after" != "$rest" ] || return 1
  case "$after" in
    " "*) path=${after# } ;;
    *) return 1 ;;
  esac
  case "$path" in
    ''|-*|*[!A-Za-z0-9_./-]*) return 1 ;;
  esac
  return 0
}
literal_search_only && exit 0

# Verify the leading read-only comparison as one complete Bash condition.
# The branch scanner retains the original suffix.
read_only_branch_prefix_end() {
  local shfmt_bin="$1" jq_bin="$2" end prefix offset=0 kind=literal
  local comparison='^test "\$\(git branch --show-current\)" = "\$\(gh pr view [1-9][0-9]* --json headRefName --jq \.headRefName\)"$'
  local literal='^test "\$\(git branch --show-current\)" = '
  local branch_name='[A-Za-z0-9][A-Za-z0-9._/-]*'
  case "$command" in $'set -e\n'*) offset=7 ;; esac
  # shellcheck disable=SC2016
  case "${command:offset}" in
    'test "$(git branch --show-current)" = "$(gh pr view '*)
      [ "$offset" -eq 0 ] || return 1
      kind='pr' ;;
    'test "$(git branch --show-current)" = '*)
      comparison="$literal($branch_name|'$branch_name')$" ;;
    *) return 1 ;;
  esac
  end=$(printf '%s' "$command" | "$shfmt_bin" --to-json 2>/dev/null |
    "$jq_bin" -er --argjson offset "$offset" --arg kind "$kind" '
    def first_condition:
      select(.Background != true and .Coprocess != true and .Negated != true and
        ((.Redirs // []) | length) == 0)
      | if .Cmd.Type == "BinaryCmd" and .Cmd.Op == "&&"
        then .Cmd.X | first_condition
        else .
        end;
    select(.Type == "File" and ($kind == "literal" or (.Stmts | length) == 1))
    | if $offset == 0 then .Stmts[0] else .Stmts[1] end | first_condition
    | select(.Cmd.Type == "CallExpr" and .Pos.Offset == $offset)
    | .End.Offset
  ' 2>/dev/null) || return 1
  [[ "$end" =~ ^[0-9]+$ ]] || return 1
  prefix=${command:offset:end-offset}
  [[ "$prefix" =~ $comparison ]] || return 1
  printf '%s' "$end"
}

# Mask proven branch queries for the branch scan. Keep the surrounding shell
# syntax and every other command so the existing safeguards still see them.
without_read_only_branch_queries() {
  local LC_ALL=C shfmt_bin="$1" jq_bin="$2" spans start end stripped="$command"
  case "$command" in *--list*|*--contains*) ;; *) return 1 ;; esac
  spans=$(printf '%s' "$command" | "$shfmt_bin" --to-json 2>/dev/null |
    "$jq_bin" -er '
      def direct_call:
        select(.Background != true and .Coprocess != true and .Negated != true and
          ((.Redirs // []) | length) == 0)
        | if .Cmd.Type == "BinaryCmd" and (.Cmd.Op | IN("&&", "||", "|", "|&"))
          then (.Cmd.X, .Cmd.Y) | direct_call
          else .Cmd | select(.Type == "CallExpr" and ((.Assigns // []) | length) == 0)
          end;
      select(.Type == "File")
      | [.Stmts[] | direct_call
        | select(all(.Args[]; (.Parts | length) == 1 and .Parts[0].Type == "Lit"))
        | [.Args[].Parts[0].Value] as $args
        | select($args == ["git", "branch", "--list"] or
          ($args[0:3] == ["git", "branch", "--contains"] and ($args | length) == 4 and
           ($args[3] | test("^[A-Za-z0-9][A-Za-z0-9._/~^@-]*$"))))
        | [.Pos.Offset, .End.Offset]]
      | sort_by(.[0]) | reverse | .[] | @tsv
    ' 2>/dev/null) || return 1
  while IFS=$'\t' read -r start end; do
    [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
    [ "$start" -lt "$end" ] && [ "$end" -le "${#command}" ] || return 1
    stripped="${stripped:0:start}:${stripped:end}"
  done <<< "$spans"
  printf '%s' "$stripped"
}

find_boundary_parser() {
  local tool
  _boundary_shfmt="" _boundary_jq=""
  for tool in /opt/homebrew/bin/shfmt /usr/local/bin/shfmt; do
    if [ -x "$tool" ]; then _boundary_shfmt="$tool"; break; fi
  done
  for tool in /opt/homebrew/bin/jq /usr/local/bin/jq; do
    if [ -x "$tool" ]; then _boundary_jq="$tool"; break; fi
  done
  [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ]
}

without_literal_issue_body() {
  local LC_ALL=C span start end
  span=$(printf '%s' "$command" | "$_boundary_shfmt" --to-json 2>/dev/null |
    "$_boundary_jq" -er --arg mode issue-body -f "$_hook_dir/plain-document-write.jq" 2>/dev/null) || return 1
  IFS=$'\t' read -r start end <<< "$span"
  [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
  [ "$start" -lt "$end" ] && [ "$end" -le "${#command}" ] || return 1
  printf "%s''%s" "${command:0:start}" "${command:end}"
}

without_inert_branch_text() {
  local LC_ALL=C spans start end kind replacement suffix stripped="$command" search=no
  local semicolon='^[[:blank:]]*;'
  case "$command" in
    *echo*|*printf*|*--arg*|*--show-current*|*'<<'*|*'rg -n '*|*update-ref*) ;;
    *) return 1 ;;
  esac
  if [[ "$command" == *'rg -n '* ]] && trusted_search; then search=yes; fi
  spans=$(printf '%s' "$command" | "$_boundary_shfmt" --to-json 2>/dev/null |
    "$_boundary_jq" -er --arg mode branch-inert --arg search "$search" -f "$_hook_dir/plain-document-write.jq" 2>/dev/null) || return 1
  while IFS=$'\t' read -r start end kind; do
    [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
    [ "$start" -lt "$end" ] && [ "$end" -le "${#stripped}" ] || return 1
    suffix="${stripped:end}"
    case "$kind" in
      argument) replacement="''" ;;
      comparison)
        replacement=' : ; '
        if [[ "$suffix" =~ $semicolon ]]; then
          suffix="${suffix:${#BASH_REMATCH[0]}}"
        fi
        ;;
      *) return 1 ;;
    esac
    stripped="${stripped:0:start}$replacement$suffix"
  done <<< "$spans"
  printf '%s' "$stripped"
}

# #1553: true when the call is only listings and loops that print each folder's
# branch. The loop can read $d unquoted, so every name a loop word gives now
# must stay one plain word. Nothing in such a call adds a name later.
print_loop_only() {
  local words LC_ALL=C
  # shfmt and the shells read some characters differently (a backslash, a
  # carriage return, a comment sign in $( )). Only the characters that the
  # #1553 command needs reach the parser.
  local other=$'*[!A-Za-z0-9_ \n"$()*./;|-]*'
  # shellcheck disable=SC2254 # $other is a pattern.
  case "$command" in $other) return 1 ;; esac
  words=$(printf '%s' "$command" | "$_boundary_shfmt" --to-json 2>/dev/null |
    "$_boundary_jq" -er --arg mode print-loop -f "$_hook_dir/plain-document-write.jq" 2>/dev/null) || return 1
  (
    cd "${hook_cwd:-$PWD}" 2>/dev/null || exit 1
    IFS=$'\n' name_re='^[A-Za-z0-9_./][A-Za-z0-9_./-]*$'
    shopt -s nullglob
    set +f
    for path in $words; do
      [[ "$path" =~ $name_re ]] || exit 1
    done
  )
}

case "$command" in
  *gh*issue*create*)
    if find_boundary_parser && _without_issue_body=$(without_literal_issue_body); then
      command="$_without_issue_body"
    fi
    ;;
esac

# --- Parsed Git checks (#880) ---
# Each simple command is read as words from shfmt's typed tree. Quoted text,
# jq --arg values and quoted heredoc bodies stay data, so prose that names a
# dangerous command never matches. A command that runs another program's text
# (bash -c, eval, python3, ssh, ...) or a failed parse also gets a word scan of
# the whole text, the conservative check from before.

block_hint() {
  refuse "'$1' is not permitted. $2"
}

# In detect mode (the first, process-free text scan) a hit is only recorded;
# the parsed scan then decides. Otherwise a hit blocks.
_git_detect=0 _git_hit=0
git_block() {
  if [ "$_git_detect" -eq 1 ]; then _git_hit=1; return 0; fi
  if [ "$#" -eq 1 ]; then block "$1"; fi
  block_hint "$1" "$2"
}

# shellcheck disable=SC2016
GIT_CALLS_JQ='
def unq: gsub("\\\\(?<c>.)"; "\(.c)");
def dq: gsub("\\\\(?<c>[\"\\\\$`])"; "\(.c)");
def home_exp:
  .Type == "ParamExp" and .Param.Value == "HOME" and
  ((keys - ["Type", "Pos", "End", "Dollar", "Short", "Rbrace", "Param"]) == []);
def dq_part:
  if .Type == "Lit" then (.Value | dq) elif home_exp then $home else null end;
def literal_word:
  [(.Parts // []) | to_entries[] | .key as $k | .value |
    if .Type == "Lit" then
      (.Value | unq | if $k == 0 and (. == "~" or startswith("~/"))
        then $home + .[1:] else . end)
    elif .Type == "SglQuoted" then (if .Dollar == true then null else .Value end)
    elif .Type == "DblQuoted" then
      (if .Dollar == true then null
       else [(.Parts // [])[] | dq_part] | if any(. == null) then null else join("") end
       end)
    elif home_exp then $home
    else null end]
  | if any(. == null) then "\u0001" else join("") end;
# Keep the unknown-word prefix, but distinguish a plain parameter from
# literal text and from "$@", which can supply both a flag and its target.
def word:
  (.Parts | if length == 1 and .[0].Type == "DblQuoted" then .[0].Parts else . end) as $p
  | if ($p | length) == 1 and $p[0].Type == "ParamExp" and $p[0].Short
       and ($p[0] | home_exp | not)
    then "\u0001$" + $p[0].Param.Value
    else literal_word end;
# A subshell has its own working directory. Emit scope markers so a cd
# there cannot redirect the next lookup in the parent shell.
def nodes:
  if ((.Type? // "") | IN("Subshell", "CmdSubst")) then
    {scope:"enter"}, (.[]? | nodes), {scope:"leave"}
  else ., (.[]? | nodes) end;
nodes | objects
| if .Type? == "CallExpr" then
    [(.Assigns[]? | .Name.Value | select(startswith("GIT_") and
       (IN("GIT_EDITOR", "GIT_SEQUENCE_EDITOR", "GIT_PAGER", "GIT_SSH_COMMAND") | not)) | . + "="),
     (.Args[]? | word)] | select(length > 0) | @tsv
  elif .scope? == "enter" then "\u0004"
  elif .scope? == "leave" then "\u0005"
  elif (.Op? | type) == "string" and (.Op | IN(">", ">>", ">|", "&>", "&>>", "<>", ">&")) and
    .Word? != null then
    (.Word | word) as $t
    | select(.Op != ">&" or ($t | test("^([0-9]+-?|-)$") | not))
    | "\u0002" + ([$t] | @tsv)
  elif (.Name? | type) == "object" and .Value? != null and
    (.Name.Value | IN("GIT_SEQUENCE_EDITOR", "GIT_EDITOR", "GIT_PAGER", "GIT_SSH_COMMAND")) and
    (.Value | word | test("[Gg][Ii][Tt]|^\u0001")) then "\u0003"
  else empty end'

# Set _jd to folder $2 joined to $1, as text (no process: this runs for every
# -C and cd word). Empty means unknown: a rewritten word ($x, `..`) or an
# unknown base. Git resolves the path when a check runs a query in it.
join_dir() {
  local base="$1" p="$2"
  _jd=""
  case "$p" in $'\001'*|''|*'$'*|*'`'*) return 0 ;; esac
  case "$p" in
    /*) _jd="$p" ;;
    *) [ -z "$base" ] || _jd="$base/$p" ;;
  esac
}

# Physical form of a path that may not exist yet. Fails on "..", which could
# climb out of a folder that does not exist yet.
physical_path() {
  local p="$1" tail=""
  while [ ! -d "$p" ]; do
    tail="/${p##*/}$tail"
    p="${p%/*}"
    [ -n "$p" ] || p=/
  done
  case "$tail/" in */../*) return 1 ;; esac
  p="$(cd "$p" 2>/dev/null && pwd -P)" || return 1
  printf '%s%s\n' "${p%/}" "$tail"
}

# True when an output redirect writes only to a plain file (or /dev/null).
# A pipe, device, symlink or rewritten target could feed a program that runs
# the text, so the conservative scan applies.
redirect_is_plain() {
  local t="$1" parent
  case "$t" in
    /dev/null|/dev/stdout|/dev/stderr) return 0 ;;
    $'\001'*|'') return 1 ;;
    /*) ;;
    *) [ -n "$_git_dir" ] || return 1; t="$_git_dir/$t" ;;
  esac
  [ ! -L "$t" ] || return 1
  if [ -e "$t" ] && [ ! -f "$t" ]; then return 1; fi
  parent="$(cd "$(dirname "$t")" 2>/dev/null && pwd -P)" || return 0
  case "$parent" in /dev|/dev/*|/proc|/proc/*|/sys|/sys/*) return 1 ;; esac
  return 0
}

# True when the same call's text holds the option an unreadable word could
# carry. Without this, "$(git branch --show-current)" would count as a command
# to run. An option of another call in the chain does not count.
may_hide_option() {
  local opt re
  case "$1" in
    difftool) opt='--ex|[[:space:]"'\'']-[A-Za-z]*x' ;;
    grep) opt='--op|[[:space:]"'\'']-[A-Za-z]*O' ;;
    config) opt='[aA][lL][iI][aA][sS]\.|[eE][dD][iI][tT][oO][rR]|[pP][aA][gG][eE][rR]|[sS][sS][hH][cC]' ;;
    fetch|pull) opt='--upl' ;;
    ls-remote) opt='--upl|--ex' ;;
    clone) opt='--upl|[[:space:]"'\'']-[A-Za-z]*u' ;;
    push) opt='--rece|--ex' ;;
    archive) opt='--ex' ;;
    *) return 1 ;;
  esac
  re="$1[^;&|"$'\n'"]*($opt)"
  [[ "$command" =~ $re ]]
}

# True for a git subcommand that runs one of its arguments as a command, or
# stores one that Git runs later. A bare marker is an unreadable word: it can
# hide a joined value such as --exec=$v.
git_runs_argument() {
  local sub="$1" w key=0
  shift
  case "$sub" in
    difftool|grep|config|fetch|pull|ls-remote|clone|push|archive)
      for w; do
        if [ "$w" = $'\001' ] && may_hide_option "$sub"; then return 0; fi
      done ;;
  esac
  case "$sub" in
    filter-branch|for-each-repo|send-email) return 0 ;;
    submodule) for w; do [ "$w" != foreach ] || return 0; done ;;
    bisect) for w; do [ "$w" != run ] || return 0; done ;;
    rebase)
      for w; do
        case "$w" in $'\001'|--ex|--exe|--exec|--ex=*|--exe=*|--exec=*|-x*|-[!-]*x*) return 0 ;; esac
      done ;;
    difftool)
      for w; do
        case "$w" in --ex*|-x*|-[!-]*x*) return 0 ;; esac
      done ;;
    grep)
      for w; do
        case "$w" in -O?*|-[!-ef]*O?*|--op*=*) return 0 ;; esac
      done ;;
    config)
      # Git can run an editor, pager or SSH command.
      for w; do
        case "$w" in !*[gG][iI][tT]*) return 0 ;; esac
        if [ "$key" -eq 1 ]; then
          case "$w" in $'\001'*|*[gG][iI][tT]*) return 0 ;; esac
        fi
        case "$w" in
          [cC][oO][rR][eE].[eE][dD][iI][tT][oO][rR]) key=1 ;;
          [cC][oO][rR][eE].[pP][aA][gG][eE][rR]) key=1 ;;
          [cC][oO][rR][eE].[sS][sS][hH][cC][oO][mM][mM][aA][nN][dD]) key=1 ;;
          [sS][eE][qQ][uU][eE][nN][cC][eE].[eE][dD][iI][tT][oO][rR]) key=1 ;;
          *) key=0 ;;
        esac
      done ;;
    fetch|pull|ls-remote|clone|push|archive)
      for w; do
        case "$sub:$w" in
          fetch:--upl*|pull:--upl*|ls-remote:--upl*|ls-remote:--ex*) return 0 ;;
          clone:--upl*|clone:-u*|clone:-[!-]*u*) return 0 ;;
          push:--rece*|push:--ex*|archive:--ex*) return 0 ;;
        esac
      done ;;
  esac
  return 1
}

# Fail-safe default: quoted words count as data only for a known command that
# never runs its arguments as code. Any other command (rg --pre, awk system(),
# make, npm, ...) keeps the conservative scan. git qualifies unless a global
# -c or --config-env could define an alias that runs a shell, or the subcommand
# runs an argument as a command.
is_inert_call() {
  local i
  case "${1##*/}" in
    echo|printf|jq|cat|gh|test|'['|:|true|false|cd|pwd|ls|mkdir|touch) return 0 ;;
    head|tail|wc|sort|uniq|cut|tr|diff|grep|date|tee|basename|dirname|realpath) return 0 ;;
    git)
      for ((i = 2; i <= $#; i++)); do
        case "${!i}" in
          -c|-c?*|--config-env|--config-env=*) return 1 ;;
          -C|--git-dir|--work-tree|--namespace|--super-prefix|--attr-source|--shallow-file)
            i=$((i + 1)) ;;
          -*) ;;
          *) ! git_runs_argument "${@:i}"; return ;;
        esac
      done
      return 0 ;;
  esac
  return 1
}

# True for a word that runs text the parser cannot read as commands.
is_runner_word() {
  case "${1##*/}" in
    bash|sh|zsh|dash|ksh|fish|csh|tcsh|eval|alias|trap|env|perl|ruby|node|deno|bun) return 0 ;;
    osascript|ssh|su|script|watch|parallel|tmux|screen|expect|python|python[0-9]*) return 0 ;;
  esac
  return 1
}

# The read-only queries below skip script wrappers named git (such as the
# dotfiles bin/git shim, about 20 ms per call) and run the first real binary.
# Call find_query_git outside a $(...) so the answer is kept for the run.
_query_git=""
find_query_git() {
  local cand magic
  [ -z "$_query_git" ] || return 0
  _query_git=git
  for cand in $(type -a -p git 2>/dev/null); do
    magic=""
    IFS= read -r -n 2 magic < "$cand" 2>/dev/null || true
    if [ "$magic" != '#!' ]; then _query_git="$cand"; return 0; fi
  done
}
# Only replay literal Git selectors. Never evaluate a command or load an
# arbitrary inline setting in the guard. The fallback ref queries use these too.
history_opts=()
query_git() { "${_query_git:-git}" ${history_opts[@]+"${history_opts[@]}"} "$@"; }

# Replaced history: HEAD shares no commit with the default branch. A shallow
# clone, a missing default branch, or an unborn HEAD cannot tell, so it passes.
# Two git calls: one rev-parse answers shallow, HEAD and origin/HEAD at once.
_history_ok=$'\n'
# A folder with no HEAD to read: remember "not a repository" and an unborn HEAD.
remember_unanswered() {
  local got=0
  query_git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || got=$?
  if [ "$got" -eq 0 ]; then
    query_git -C "$1" rev-parse -q --verify HEAD >/dev/null 2>&1 || got=$?
    [ "$got" -eq 1 ] || return 0
  else
    [ "$got" -eq 128 ] || return 0
  fi
  _history_ok+="$1"$'\n'
}
# Remember a literal branch or start point by worktree, even across cd and -C.
# File checkouts, a new branch at HEAD and unresolved names keep the prior tip.
select_history_tip() {
  local dir="$1" sub="$2" word ref="" skip=0 repo oid
  local -a history_opts=(${selectors[@]+"${selectors[@]}"})
  shift 2
  case "$command" in *push*|*pull*|*merge*) ;; *) return 0 ;; esac
  if [ "$_git_detect" = 1 ]; then _git_hit=1; return 0; fi
  for word; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$word" in
      --orphan|--orphan=*) history_changed=1; return 0 ;;
      --) [ "$sub" != checkout ] || return 0 ;;
      -b|-B|-c|-C|--create|--force-create) skip=1 ;;
      -) ref='@{-1}' ;;
      -*) ;;
      *) [ -z "$ref" ] || return 0; ref="$word" ;;
    esac
  done
  if [ "$history_unknown" = 1 ]; then history_changed=1; return 0; fi
  [ -n "$dir" ] || return 0
  case "$ref" in ''|HEAD|$'\001'*|*'$'*|*'`'*) return 0 ;; esac
  find_query_git
  oid="$(query_git -C "$dir" rev-parse -q --verify --end-of-options "$ref^{commit}" 2>/dev/null)" || return 0
  repo="$(query_git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null)" || return 0
  switched_dirs+=("$repo")
  switched_oids+=("$oid")
}
check_history() {
  local dir="$1" verb="$2" out def got unsure=0 tip=HEAD repo i
  local -a f
  if [ "$verb" = push ] && { [ "$history_unknown" = 1 ] || [ "$history_changed" = 1 ]; }; then
    git_block "git $verb" "The guard cannot determine the repository or history. Run git $verb separately from the intended worktree after earlier steps finish."
    return 0
  fi
  [ -n "$dir" ] || return 0
  # A directory alone cannot identify an explicit Git context. Scope the
  # cache to this call, including any entries made by remember_unanswered.
  local -a history_opts=(${selectors[@]+"${selectors[@]}"})
  if [ "${#switched_dirs[@]}" -gt 0 ]; then
    find_query_git
    repo="$(query_git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null)" || return 0
    for ((i = ${#switched_dirs[@]} - 1; i >= 0; i--)); do
      if [ "${switched_dirs[i]}" = "$repo" ]; then tip="${switched_oids[i]}"; break; fi
    done
  fi
  if [ "${#history_opts[@]}" -gt 0 ] || [ "$tip" != HEAD ]; then local _history_ok=$'\n'; fi
  # A large text can name push a hundred times: ask git once for each folder.
  # Remember a folder only after a definite answer. After a timeout, a signal or
  # another error, the next call for this folder asks again.
  case "$_history_ok" in *$'\n'"$dir"$'\n'*) return 0 ;; esac
  find_query_git
  out="$(query_git -C "$dir" rev-parse --is-shallow-repository "$tip" \
    --abbrev-ref refs/remotes/origin/HEAD 2>/dev/null)" || {
    # A missing ref gives 128. Another status is a lookup error.
    [ "$?" -eq 128 ] || unsure=1
    # No origin/HEAD: fall back to origin/main or origin/master.
    out="$(query_git -C "$dir" rev-parse --is-shallow-repository "$tip" 2>/dev/null)" || {
      # The push passes here. The calls below only decide what to remember.
      remember_unanswered "$dir"
      return 0
    }
    got=0
    def="$(cd "$dir" && default_ref strict)" || got=$?
    case "$got" in
      0) ;;
      3) unsure=1 ;;
      *)
        [ "$got" -ne 1 ] || [ "$unsure" -eq 1 ] || _history_ok+="$dir"$'\n'
        return 0 ;;
    esac
    out="$out"$'\n'"${def#refs/remotes/}"
  }
  # shellcheck disable=SC2206
  f=(${out//$'\n'/ })
  [ "${#f[@]}" -eq 3 ] || return 0
  def="${f[2]}"
  # A shallow clone cannot tell. A block is never remembered.
  if [ "${f[0]}" != false ] ||
    query_git -C "$dir" merge-base "$tip" "refs/remotes/$def" >/dev/null 2>&1; then
    [ "$unsure" -eq 1 ] || _history_ok+="$dir"$'\n'
    return 0
  fi
  git_block "git $verb" "HEAD shares no commit with $def (git merge-base is empty): this branch carries replaced history. Start a new branch from $def and cherry-pick your commits onto it. If $def is stale, run: git remote set-head origin --auto."
}

# In a tooling repo (under ~/apps/tooling), a new worktree must go under
# ~/apps/tooling/wt or Orca's ~/orca/workspaces, as a literal path.
check_worktree_add() {
  local dir="$1" common troot path root ok=0 i=0
  shift
  local -a a=("$@")
  local troot_raw="${DOTFILES_TOOLING_ROOT:-$HOME/apps/tooling}"
  troot="$(cd "$troot_raw" 2>/dev/null && pwd -P)" || return 0
  local hint="In tooling repos, add worktrees under ~/apps/tooling/wt/<name> (or Orca's ~/orca/workspaces/), as a literal path."
  find_query_git
  if [ -n "$dir" ]; then
    common="$(query_git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
    common="$(cd "$common/.." 2>/dev/null && pwd -P)" || return 0
    case "$common/" in "$troot"/*) ;; *) return 0 ;; esac
  fi
  path=""
  while [ "$i" -lt "${#a[@]}" ]; do
    case "${a[i]}" in
      -b|-B|--reason) i=$((i + 2)) ;;
      --) path="${a[i+1]-}"; break ;;
      -*) i=$((i + 1)) ;;
      *) path="${a[i]}"; break ;;
    esac
  done
  [ -n "$path" ] || return 0
  case "$path" in
    $'\001'*) git_block "git worktree add" "$hint" ;;
    /*) ;;
    *) [ -n "$dir" ] || git_block "git worktree add" "$hint"; path="$dir/$path" ;;
  esac
  path="$(physical_path "$path")" || git_block "git worktree add" "$hint"
  for root in "$troot/wt" "$HOME/orca/workspaces"; do
    root="$(physical_path "$root")" || continue
    case "$path" in "$root"/?*) ok=1 ;; esac
  done
  [ "$ok" -eq 1 ] || git_block "git worktree add" "$hint"
}

# Treat alias values as data. A plain alias starts with a Git subcommand.
check_alias_value() {
  local hook_cwd="$1" command="$2" _git_dir _alias_depth=$((${_alias_depth:-0} + 1))
  shift 2
  [ "$_alias_depth" -le 8 ] || refuse "Git alias chain is too long. Spell out the command."
  case "$command" in
    !*) command="${command#!}" ;;
    *) command="git $command" ;;
  esac
  command+=" $*"
  text_scan
  if looks_like_branch_delete; then block_branch_delete; fi
}

# Check one git invocation. $1 is the folder it runs in (empty when unknown);
# the rest are the words after the git word.
check_git_invocation() {
  local dir="$1" sub w j=0 staged=0 worktree=0 dot=0 msg=0 value=0
  local -a selectors=()
  local history_unknown="$call_unknown"
  shift
  local -a a=("$@")
  while [ "$j" -lt "${#a[@]}" ]; do
    case "${a[j]}" in
      -C) join_dir "$dir" "${a[j+1]-}"; dir="$_jd"; value=1; j=$((j + 2)) ;;
      $'\001'*|*'$'*)
        history_unknown=1; value=1; j=$((j + 1)) ;;
      --git-dir|--work-tree|--git-dir=*|--work-tree=*)
        w="${a[j]}"
        case "$w" in
          *=*) j=$((j + 1)) ;;
          *) w="$w=${a[j+1]-}"; j=$((j + 2)) ;;
        esac
        case "${w#*=}" in
          ''|$'\001'*|*'$'*|*'`'*) history_unknown=1 ;;
          *) selectors+=("$w") ;;
        esac
        value=1 ;;
      --no-replace-objects) selectors+=("${a[j]}"); j=$((j + 1)) ;;
      --bare) selectors+=("--git-dir=$dir"); j=$((j + 1)) ;;
      -c)
        # An inline alias runs its value: check that with the words after it.
        case "${a[j+1]-}" in
          [aA][lL][iI][aA][sS].*=*)
            w="${a[j+1]#*=}"
            # shellcheck disable=SC2086
            check_git_invocation "$dir" $w ${a[@]+"${a[@]:j+2}"} ;;
          user.name=*|user.email=*|color.*=*) ;;
          *) history_unknown=1 ;;
        esac
        value=1; j=$((j + 2)) ;;
      --config-env|--config-env=*)
        w="${a[j]}"
        if [ "$w" = --config-env ]; then w="${a[j+1]-}"; j=$((j + 1)); else w="${w#*=}"; fi
        case "$w" in
          [aA][lL][iI][aA][sS].*) git_block "Git environment alias" "Spell out the Git command so the guard can check it." ;;
        esac
        history_unknown=1; value=1; j=$((j + 1)) ;;
      --namespace|--super-prefix|--attr-source|--shallow-file)
        history_unknown=1; value=1; j=$((j + 2)) ;;
      -*=*) history_unknown=1; value=1; j=$((j + 1)) ;;
      -p|-P|-v|-h|--paginate|--no-pager|--literal-pathspecs|\
      --glob-pathspecs|--noglob-pathspecs|--icase-pathspecs|--no-optional-locks|--no-lazy-fetch|\
      --no-advice|--exec-path|--html-path|--man-path|--info-path|--version|--help)
        j=$((j + 1)) ;;
      -*)
        # An unknown option: the next word may be its value or the subcommand.
        case "${a[j+1]-}" in
          ''|-*) j=$((j + 1)) ;;
          *) check_git_invocation "$dir" "${a[@]:j+1}"; value=1; j=$((j + 2)) ;;
        esac ;;
      *) break ;;
    esac
  done
  [ "$j" -lt "${#a[@]}" ] || return 0
  # The text scan splits a quoted value at its spaces, so the subcommand may come
  # later. Only mark a possible hit here; the parsed words then decide.
  if [ "$_git_detect" -eq 1 ] && [ "$value" -eq 1 ]; then
    case " ${a[*]:j+1} " in
      *" reset "*|*" clean "*|*" checkout "*|*" restore "*|*" stash "*|*" push "*|\
      *" pull "*|*" merge "*|*" commit "*|*" worktree "*) _git_hit=1 ;;
    esac
  fi
  sub="${a[j]}"
  a=(${a[@]+"${a[@]:j+1}"})
  case "$sub" in
    branch|update-ref)
      # A lone branch name is common. A second word can be the target of
      # a hidden flag, and "$@" can supply both words by itself.
      local variable=0
      for w in ${a[@]+"${a[@]}"}; do
        case "$w" in
          --) break ;;
          --list|-l|--show-current|--contains|--merged|--no-merged|--points-at)
            if [ "$sub" = branch ]; then return 0; fi ;;
          "$_param_prefix@"*) variable=1 ;;
          "$_param_prefix"[a-zA-Z_0-9]*)
            if [ "${#a[@]}" -gt 1 ]; then variable=1; fi ;;
        esac
      done
      if [ "$variable" -eq 1 ]; then
        git_block "git $sub" "A variable could supply a delete flag. Spell out the options and use -- before branch names."
      fi ;;
    reset)
      for w in ${a[@]+"${a[@]}"}; do
        [ "$w" = --hard ] && git_block "git reset --hard"
      done ;;
    clean)
      for w in ${a[@]+"${a[@]}"}; do
        case "$w" in
          --force) git_block "git clean -f" ;;
          --*) ;;
          -*f*) git_block "git clean -f" ;;
        esac
      done ;;
    checkout)
      for w in ${a[@]+"${a[@]}"}; do
        case "$w" in .|./) git_block "git checkout ." ;; esac
      done ;;
    restore)
      for w in ${a[@]+"${a[@]}"}; do
        case "$w" in
          .|./) dot=1 ;;
          --staged) staged=1 ;;
          --worktree) worktree=1 ;;
          --*) ;;
          -*)
            case "$w" in *S*) staged=1 ;; esac
            case "$w" in *W*) worktree=1 ;; esac ;;
        esac
      done
      # --staged alone only unstages; the working tree stays.
      if [ "$dot" -eq 1 ] && { [ "$staged" -eq 0 ] || [ "$worktree" -eq 1 ]; }; then
        git_block "git restore ."
      fi ;;
    stash)
      case "${a[0]-}" in
        drop|clear)
          git_block "git stash ${a[0]}" "The stash list is shared by every worktree and agent session, so this can delete another session's work. Ask the user to run it." ;;
        save)
          [ "${#a[@]}" -ge 2 ] && return 0
          git_block "git stash save" "Give it a unique message, or set work aside with a WIP commit." ;;
        ''|push|-*)
          for w in ${a[@]+"${a[@]}"}; do
            case "$w" in -m*|--message|--message=*|-[!-]*m) msg=1 ;; esac
          done
          [ "$msg" -eq 1 ] || git_block "git stash" "The stash list is shared by every worktree and agent session. Set work aside with a WIP commit, or run: git stash push -u -m \"<unique-tag>\", then git stash apply <sha> (never pop)." ;;
      esac ;;
    push)
      for w in ${a[@]+"${a[@]}"}; do
        case "$w" in
          --*) [ "$w" = --force ] || continue ;;
          -*f*|+?*) ;;
          *) continue ;;
        esac
        git_block "git push --force" "Use --force-with-lease=<branch>:<expected-oid>, which refuses to overwrite commits you have not seen."
      done
      check_history "$dir" push ;;
    pull|merge)
      check_history "$dir" "$sub" ;;
    commit)
      for w in ${a[@]+"${a[@]}"}; do
        [ "$w" = --allow-empty ] || continue
        # The first commit of a new repo may be empty.
        find_query_git
        if [ -z "$dir" ] || query_git -C "$dir" rev-parse -q --verify HEAD >/dev/null 2>&1; then
          git_block "git commit --allow-empty" "An empty commit only re-triggers CI. Read the failed log, fix the cause, or re-run the job with: gh run rerun <run-id> --failed."
        fi
      done ;;
    worktree)
      [ "${a[0]-}" = add ] && check_worktree_add "$dir" ${a[@]+"${a[@]:1}"} ;;
    config)
      for ((j = 0; j + 1 < ${#a[@]}; j++)); do
        case "${a[j]}" in
          --get*|--unset*|get|unset|list) break ;;
          [aA][lL][iI][aA][sS].*)
            if [ "$_git_detect" = 1 ]; then _git_hit=1
            elif [ "${_parsed:-0}" = 1 ]; then check_alias_value "$dir" "${a[j+1]}"
            fi
            break ;;
        esac
      done ;;
    status|diff|log|show|rev-parse|ls-files|fetch|add|switch|grep|tag|remote|symbolic-ref|\
    clone|init|rebase|cherry-pick|merge-base|show-ref|cat-file|ls-remote|for-each-ref|\
    rev-list|diff-tree|diff-index|blame|submodule|apply|revert|help|version) ;;
    *)
      # Only look up a possible alias in its parsed worktree. Never run its value.
      if [[ "$sub" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_./-]*$ ]]; then
        if [ "$_git_detect" = 1 ]; then _git_hit=1
        elif [ "${_parsed:-0}" = 1 ] && [ -n "$dir" ]; then
          find_query_git
          if w="$(query_git -C "$dir" ${selectors[@]+"${selectors[@]}"} config --get "alias.$sub" 2>/dev/null)"; then
            check_alias_value "$dir" "$w" ${a[@]+"${a[@]}"}
          fi
        fi
      fi ;;
  esac
  # Embedded words in the fallback text scan can be repeated prose. Only
  # record state changes for a command, while still checking every Git word.
  [ "$embedded" = 0 ] || return 0
  # Predict explicit branch changes. Routine sync and integration commands
  # keep the ancestry check without imposing a separate push.
  case "$sub" in
    checkout|switch) select_history_tip "$dir" "$sub" ${a[@]+"${a[@]}"} ;;
    reset|update-ref|replace|filter-branch|filter-repo) history_changed=1 ;;
    symbolic-ref|config)
      case "${a[0]-}" in
        --get*|--list|-l|--show-origin|--show-scope|get|list) ;;
        *) [ "${#a[@]}" -lt 2 ] || history_changed=1 ;;
      esac ;;
    remote)
      case "${a[0]-}" in add|remove|rm|rename|set-*) history_changed=1 ;; esac ;;
  esac
  return 0
}

# Check each git word in one simple command, and follow a literal cd.
check_call_words() {
  local word i=0 call_unknown=0 embedded=0
  [ "$#" -gt 0 ] || return 0
  if [ "$1" = cd ]; then
    case "${2-}" in
      '') join_dir "$_git_dir" "$HOME"; _git_dir="$_jd" ;;
      -) _git_dir="" ;;
      *) join_dir "$_git_dir" "$2"; _git_dir="$_jd" ;;
    esac
    return 0
  fi
  # Bash 3.2 saves and restores the arguments on every function call, and reads
  # ${a[i]} by walking the array: keep the words in an array and do not index.
  local -a cw=("$@")
  set --
  for word in "${cw[@]}"; do
    i=$((i + 1))
    case "$word" in
      GIT_DIR=*|GIT_WORK_TREE=*|GIT_COMMON_DIR=*|GIT_CONFIG*=*|GIT_OBJECT_*=*|\
      GIT_ALTERNATE_*=*|GIT_NAMESPACE=*|GIT_*REPLACE*=*|GIT_SHALLOW_FILE=*|GIT_GRAFT_FILE=*)
        call_unknown=1
        if [ "${cw[0]}" = export ] || [ "${#cw[@]}" -eq 1 ]; then history_changed=1; fi ;;
    esac
    is_git_word "${word##*/}" || continue
    if [ "$i" -gt 1 ] && [ "${cw[i-2]}" = '=' ]; then embedded=1; fi
    check_git_invocation "$_git_dir" "${cw[@]:i}"
  done
}

# Edit what follows each $ in the caller's text, in one pass: mode "names" puts
# $HOME in and drops the $' of $'..', mode "paren" turns $( into a new line.
# Split at $ once; the final "." keeps a $ at the very end.
edit_after_dollar() {
  local LC_ALL=C IFS='$' field
  local -a fields parts
  # shellcheck disable=SC2206
  fields=($text.)
  parts=("${fields[0]}")
  for field in "${fields[@]:1}"; do
    case "$1:$field" in
      names:'{HOME}'*) parts+=("$HOME${field:6}") ;;
      names:HOME*) parts+=("$HOME${field:4}") ;;
      names:\'*) parts+=("${field:1}") ;;
      paren:'('*) parts+=($'\n'"${field:1}") ;;
      *) parts+=("\$$field") ;;
    esac
  done
  IFS=''
  text="${parts[*]}"
  text="${text%?}"
}

# Set the caller's text to line $1 with quotes dropped and a new line at each
# shell separator. No pattern spans a line, so line by line gives the same text.
split_commands() {
  text="$1"
  case "$text" in *'$'*) edit_after_dollar names ;; esac # $'git ...' must show the git word.
  rejoin "\"'\\" ''
  case "$text" in *'$('*) edit_after_dollar paren ;; esac
  rejoin ';&|()`{}' $'\n'
}

# Word scan of the whole text: $HOME expanded, quotes and backslashes dropped,
# each shell separator starts a new command. It sees every word the parsed
# scan sees, plus quoted data. Lines and words are split with IFS, not read: a
# here-string needs a temp file, and a failed one would skip the checks (fail
# open). Globbing is off.
text_scan() {
  reword_options "$command"
  local reworded="$_reworded"
  scan_words "$command"
  if [ "$_git_detect" -eq 1 ] && [ "$_git_hit" -eq 1 ]; then return 0; fi
  [ "$reworded" = "$command" ] || scan_words "$reworded"
}

scan_words() {
  local _param_prefix='$' history_changed=0
  local -a switched_dirs=() switched_oids=()
  local row text line word tail old_ifs="$IFS"
  local -a rows lines cw edited
  join_dir "" "${hook_cwd:-$PWD}"; _git_dir="$_jd"
  IFS=$'\n'
  # shellcheck disable=SC2206
  rows=($1)
  IFS="$old_ifs"
  for row in ${rows[@]+"${rows[@]}"}; do
    split_commands "$row"
    IFS=$'\n'
    # shellcheck disable=SC2206
    lines=($text)
    IFS="$old_ifs"
    for line in ${lines[@]+"${lines[@]}"}; do
      # shellcheck disable=SC2206
      cw=($line)
      [ "${#cw[@]}" -gt 0 ] || continue
      # Only a word with one of these characters can change below.
      case "$line" in
        *\~*|*=*|*'!'*|*'$'*)
          edited=()
          for word in "${cw[@]}"; do
            case "$word" in \~) word="$HOME" ;; \~/*) word="$HOME/${word#\~/}" ;; esac
            # X='git ...' and alias.x='!git ...' must show the git word. Other words
            # keep their = and !, so -c name=value stays one value.
            case "$word" in
              *[=!]*)
                tail="${word##*[=!]}"
                if is_git_word "${tail##*/}"; then word="$tail"; fi ;;
            esac
            # $opts"git ..." reaches this scan as $optsgit: it may be a git word.
            # A path such as $repo/.git is not such a word.
            case "$word" in */*) ;; \$*[gG][iI][tT]) word=git ;; esac
            edited+=("$word")
          done
          cw=("${edited[@]}") ;;
      esac
      check_call_words "${cw[@]}"
      # The first pass only asks whether anything matches.
      if [ "$_git_detect" -eq 1 ] && [ "$_git_hit" -eq 1 ]; then return 0; fi
    done
  done
}

# Scan the words of each parsed simple command. Fails (status 1) when the
# command runs text the parser cannot read, or the parse fails.
parsed_scan() {
  local _parsed=1
  local _param_prefix=$'\001$' history_changed=0
  local -a switched_dirs=() switched_oids=()
  local calls line runner=0 word old_ifs="$IFS" depth=0
  local -a lines cw dirs
  command -v shfmt >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 1
  calls="$(printf '%s' "$command" | shfmt --to-json 2>/dev/null |
    jq -r --arg home "$HOME" "$GIT_CALLS_JQ" 2>/dev/null)" || return 1
  join_dir "" "${hook_cwd:-$PWD}"; _git_dir="$_jd"
  IFS=$'\n'
  # shellcheck disable=SC2206
  lines=($calls)
  IFS="$old_ifs"
  for line in ${lines[@]+"${lines[@]}"}; do
    case "$line" in
      $'\002'*) redirect_is_plain "${line#?}" || runner=1; continue ;;
      $'\003') runner=1; continue ;; # Git runs this setting.
      $'\004') dirs[depth]="$_git_dir"; depth=$((depth + 1)); continue ;;
      $'\005') depth=$((depth - 1)); _git_dir="${dirs[depth]}"; continue ;;
    esac
    IFS=$'\t'
    # shellcheck disable=SC2206
    cw=($line)
    IFS="$old_ifs"
    [ "${#cw[@]}" -gt 0 ] || continue
    # A rewritten command word ($cmd) could run any text, such as a line
    # read from a heredoc.
    case "${cw[0]}" in source|.|$'\001'*) runner=1 ;; esac
    is_inert_call "${cw[@]}" || runner=1
    for word in "${cw[@]}"; do
      is_runner_word "$word" && runner=1
    done
    check_call_words "${cw[@]}"
  done
  [ "$runner" -eq 0 ]
}

# Parsed branch proof (#761): true when no parsed simple command can delete or
# overwrite a branch. Each quoted argument and each heredoc body stays data, so
# prose that names the delete in a commit message, an issue body or a note does
# not count. Fails (keeps the text check) when the parse fails, a command runs
# text as code (the parsed_scan rules), a redirect is not a plain file, a word
# is one the parser cannot read ($x, $(..), $"..", a backtick), or the command
# stores text that a later command runs (git config, gh alias).
parsed_branch_calls_inert() {
  local calls line word old_ifs="$IFS"
  local -a lines w
  [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ] || return 1
  # Heredoc bodies stay data only when the deployed document parser is present;
  # without it, keep the conservative text scan.
  [ -r "$_hook_dir/plain-document-write.jq" ] || return 1
  calls="$(printf '%s' "$command" | "$_boundary_shfmt" --to-json 2>/dev/null |
    "$_boundary_jq" -r --arg home "$HOME" "$GIT_CALLS_JQ" 2>/dev/null)" || return 1
  join_dir "" "${hook_cwd:-$PWD}"; _git_dir="$_jd"
  IFS=$'\n'
  # shellcheck disable=SC2206
  lines=($calls)
  IFS="$old_ifs"
  for line in ${lines[@]+"${lines[@]}"}; do
    case "$line" in
      $'\002'*) redirect_is_plain "${line#?}" || return 1; continue ;;
      $'\003') return 1 ;;
      $'\004'|$'\005') continue ;;
    esac
    IFS=$'\t'
    # shellcheck disable=SC2206
    w=($line)
    IFS="$old_ifs"
    [ "${#w[@]}" -gt 0 ] || continue
    case "${w[0]}" in source|.|$'\001'*) return 1 ;; esac
    is_inert_call "${w[@]}" || return 1
    for word in "${w[@]}"; do
      is_runner_word "$word" && return 1
      case "$word" in $'\001'*) return 1 ;; esac
    done
    case "${w[0]##*/}" in
      gh) [ "${w[1]-}" != alias ] || return 1 ;;
      git)
        for word in "${w[@]:1}"; do
          [ "$word" != config ] || return 1
        done ;;
    esac
    git_words_delete_branch && return 1
  done
  return 0
}

# A quoted or escaped global option value. It can hold ; | & ( ) or a newline,
# where the text scan cuts the command before the subcommand.
_quoted_value_re='(^|[[:space:]])(-[cC][[:space:]]+|--(git-dir|work-tree|namespace|config-env|attr-source)(=|[[:space:]]+))[^[:space:]]*["'"'"'\\]'

# The process-free text scan runs first. Only a possible hit pays for the
# parse (shfmt and jq, about 20 ms), which then decides.
check_git_commands() {
  local _git_dir
  _git_detect=1 _git_hit=0
  case "$command" in
    *cd*push*) _git_hit=1 ;;
    *) text_scan ;;
  esac
  _git_detect=0
  [ "$_git_hit" -eq 1 ] || [[ "$command" =~ $_quoted_value_re ]] || return 0
  parsed_scan || text_scan
}

# A cheap text test first: most commands name none of these git subcommands.
_alias_candidate=0 _checked_git=0
case "$command" in
  *[gG][iI][tT]*)
    case "$command" in
      *reset*|*clean*|*checkout*|*restore*|*stash*|*push*|*pull*|*merge*|*commit*|*worktree*|*branch*'$'*|*update-ref*'$'*)
        check_git_commands; _checked_git=1 ;;
    esac ;;
esac

# Checked last so a merged-branch delete never masks another blocked command.
# The subcommand is parsed, so "git -C <dir> branch", "-d -f", "--delete --force",
# "-fd", and a flag after the branch name are checked like the plain form.
_branch_hit=0
if looks_like_branch_delete; then _branch_hit=1; fi
if [ "$_checked_git" = 0 ] && { [ "$_alias_candidate" = 1 ] || [ "$_branch_hit" = 1 ]; }; then
  check_git_commands
fi
if [ "$_branch_hit" = 1 ]; then
  # Keep every segment, including the Python body, in the branch detector.
  _segments=""
  find_boundary_parser || true
  if parsed_branch_calls_inert; then exit 0; fi
  if [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ] && print_loop_only; then exit 0; fi
  if [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ] &&
    _without_inert=$(without_inert_branch_text); then
    _original_command="$command"
    command="$_without_inert"
    if ! looks_like_branch_delete; then exit 0; fi
    command="$_original_command"
  fi
  if [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ] &&
    _prefix_end=$(read_only_branch_prefix_end "$_boundary_shfmt" "$_boundary_jq"); then
    _original_command="$command"
    command="test 1 = 1${command:_prefix_end}"
    if ! looks_like_branch_delete; then exit 0; fi
    command="$_original_command"
  fi
  if [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ] &&
    _without_queries=$(without_read_only_branch_queries "$_boundary_shfmt" "$_boundary_jq"); then
    _original_command="$command"
    command="$_without_queries"
    if ! looks_like_branch_delete; then exit 0; fi
    command="$_original_command"
  fi
  case "$command" in
    *'<<'*)
      if [ -n "$_boundary_shfmt" ] && [ -n "$_boundary_jq" ] &&
        [ -r "$_hook_dir/python-document-boundaries.py" ]; then
        _segments=$(printf '%s' "$command" | "$_boundary_shfmt" --to-json 2>/dev/null |
          /usr/bin/python3 -I -S "$_hook_dir/python-document-boundaries.py" 2>/dev/null) || _segments=""
      fi
      ;;
  esac
  _original_command="$command"
  _segment_match=1
  if [ -n "$_segments" ] && [ "$(printf '%s' "$_segments" | "$_boundary_jq" 'length' 2>/dev/null)" = 4 ]; then
    _segment_match=0
    for _segment_index in 0 1 2 3; do
      command=$(printf '%s' "$_segments" | "$_boundary_jq" -r ".[${_segment_index}]")
      if looks_like_branch_delete; then _segment_match=1; break; fi
    done
  fi
  command="$_original_command"
  if [ "$_segment_match" -eq 1 ]; then
    branch_delete_allowed || block_branch_delete
  fi
fi

exit 0
