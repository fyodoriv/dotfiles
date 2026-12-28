#!/bin/bash
# gh public leak guard. bin/gh sources this file and calls
# `gh_public_leak_guard "$@"` for write-shaped argv only (see
# _gh_is_write_shaped in bin/gh), before any exec or pass-through.
#
# Git hooks never see the text that gh publishes: PR and issue titles,
# bodies and comments, release notes and asset names, squash-merge
# messages, gist files, repo and label descriptions, and gh api fields or
# --input JSON. This guard blocks that text when it carries a private
# reference and the target is public on github.com.
#
# Order of work:
#   1. Parse argv and resolve the target host. No file, stdin, or network.
#   2. A host other than github.com returns 0 here, so GitHub Enterprise
#      posts are never scanned and never cause a network call.
#   3. Collect the raw text before the bin/gh strip pass: flag values,
#      file contents (not path operands), and stdin. Stdin is buffered to
#      a temp file and fd 0 is re-pointed at it, so gh still reads it.
#   4. Run the matchers. No finding returns 0 with no network call.
#   5. Confirm the target is public: config/public-push-remotes.txt
#      first, then the GitHub API. A failed lookup counts as public.
#   6. Exit 1. The message names the field, the class, and the target
#      only. It never prints the matched text or a pattern.
#
# Deliberate post: a person runs `dotfiles leak allow --once` at a terminal
# (lib/leak-allow.sh); the next blocked write uses that grant. No environment
# variable skips the guard. MINSKY_PIPELINE does not skip it either.
#
# State scope: `_ghpl_*` shell variables in one bin/gh process. The temp
# dir is removed before the guard returns or exits. Helpers set result
# variables instead of printing, to keep process forks low.

case "${BASH_SOURCE[0]}" in
  */*) _ghpl_dir="${BASH_SOURCE[0]%/*}" ;;
  *) _ghpl_dir=. ;;
esac

_ghpl_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Sets _ghpl_auth (hosts gh can use, one per line: hosts.yml keys, plus
# github.com when a github.com token is in the environment) and
# _ghpl_dh (the host gh uses when argv and the checkout name none:
# GH_HOST, else the only signed-in host, else github.com).
_ghpl_load_hosts() {
  local hosts_file="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}/hosts.yml"
  _ghpl_auth=""
  if [ -f "$hosts_file" ]; then
    _ghpl_auth="$(awk '/^[^[:space:]#][^:]*:/ {
      h = $0; sub(/:.*/, "", h); gsub(/["'"'"']/, "", h); h = tolower(h)
      if (!(h in seen)) { seen[h] = 1; print h }
    }' "$hosts_file" 2>/dev/null || true)"
  fi
  if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ] && ! _ghpl_auth_has github.com; then
    _ghpl_auth="${_ghpl_auth:+$_ghpl_auth$'\n'}github.com"
  fi
  if [ -n "${GH_HOST:-}" ]; then
    _ghpl_norm_host "$GH_HOST"
    _ghpl_dh="$_ghpl_nh"
  else
    case "$_ghpl_auth" in
      ""|*$'\n'*) _ghpl_dh=github.com ;;
      *) _ghpl_dh="$_ghpl_auth" ;;
    esac
  fi
}

_ghpl_auth_has() {
  case $'\n'"$_ghpl_auth"$'\n' in
    *$'\n'"$1"$'\n'*) return 0 ;;
  esac
  return 1
}

# Sets _ghpl_nh to host "$1" in lower case, without a port, with the
# github.com aliases folded in.
_ghpl_norm_host() {
  _ghpl_nh="${1%%:*}"
  case "$_ghpl_nh" in
    *[A-Z]*) _ghpl_nh="$(_ghpl_lower "$_ghpl_nh")" ;;
  esac
  case "$_ghpl_nh" in
    www.github.com|api.github.com|gist.github.com|ssh.github.com) _ghpl_nh=github.com ;;
  esac
}

# Sets _ghpl_nh for an ssh host. An alias (for example github.com-work)
# resolves to its real host. Known gh hosts skip the ssh lookup.
_ghpl_ssh_host() {
  local real=""
  _ghpl_norm_host "$1"
  if [ "$_ghpl_nh" = github.com ] || _ghpl_auth_has "$_ghpl_nh"; then
    return 0
  fi
  real="$(ssh -G "$1" 2>/dev/null </dev/null | awk '$1 == "hostname" { print $2; exit }' || true)"
  [ -z "$real" ] || _ghpl_norm_host "$real"
}

# Splits a repo reference into _ghpl_rh (host, empty when the reference
# names none) and _ghpl_rs (OWNER/REPO). Accepts OWNER/REPO,
# HOST/OWNER/REPO, URLs, git@HOST:OWNER/REPO, and ssh://git@HOST/OWNER/REPO.
_ghpl_parse_ref() {
  local ref="$1" path="" h="" owner rest repo
  _ghpl_rh=""
  _ghpl_rs=""
  case "$ref" in
    git@*:*)
      h="${ref#git@}"; h="${h%%:*}"; path="${ref#*:}"
      _ghpl_ssh_host "$h"; h="$_ghpl_nh"
      ;;
    ssh://*)
      path="${ref#ssh://}"; h="${path%%/*}"; h="${h#*@}"; h="${h%%:*}"; path="${path#*/}"
      _ghpl_ssh_host "$h"; h="$_ghpl_nh"
      ;;
    http://*|https://*|git://*)
      path="${ref#*://}"; h="${path%%/*}"; h="${h#*@}"; path="${path#*/}"
      ;;
    */*/*) h="${ref%%/*}"; path="${ref#*/}" ;;
    */*) path="$ref" ;;
    *) return 0 ;;
  esac
  if [ -n "$h" ]; then
    _ghpl_norm_host "$h"
    _ghpl_rh="$_ghpl_nh"
  fi
  owner="${path%%/*}"
  rest="${path#*/}"
  [ "$rest" != "$path" ] || return 0
  repo="${rest%%/*}"
  repo="${repo%.git}"
  if [ -n "$owner" ] && [ -n "$repo" ]; then _ghpl_rs="$owner/$repo"; fi
  return 0
}

_ghpl_add_target() {
  _ghpl_th+=("$1")
  _ghpl_ts+=("$2")
}

# Base-repo candidates from the checkout, in gh's order: a remote marked
# gh-resolved wins; else upstream, github, origin, then the rest. Like gh,
# only remotes on hosts gh can use count, when any remote is on one.
_ghpl_cwd_targets() {
  local remotes resolved name url idx kept=0
  local names=() urls=() ordered=() hosts=() slugs=()
  # `git remote -v` prints URLs after insteadOf rewrites, like gh sees them.
  remotes="$(git remote -v 2>/dev/null || true)"
  [ -n "$remotes" ] || return 0
  while IFS=$'\t' read -r name url; do
    case "$url" in
      *" (fetch)") names+=("$name"); urls+=("${url% (fetch)}") ;;
    esac
  done <<< "$remotes"
  [ "${#names[@]}" -gt 0 ] || return 0
  resolved="$(git config --get-regexp '^remote\..*\.gh-resolved$' 2>/dev/null | head -n 1 || true)"
  if [ -n "$resolved" ]; then
    name="${resolved%% *}"; name="${name#remote.}"; name="${name%.gh-resolved}"
    resolved="${resolved#* }"
    for idx in "${!names[@]}"; do
      [ "${names[$idx]}" = "$name" ] || continue
      _ghpl_parse_ref "${urls[$idx]}"
      # Older gh stored OWNER/REPO here instead of "base".
      case "$resolved" in */*) _ghpl_rs="$resolved" ;; esac
      _ghpl_add_target "${_ghpl_rh:-$_ghpl_dh}" "$_ghpl_rs"
      return 0
    done
  fi
  for name in upstream github origin; do
    for idx in "${!names[@]}"; do
      [ "${names[$idx]}" != "$name" ] || ordered+=("$idx")
    done
  done
  for idx in "${!names[@]}"; do
    case "${names[$idx]}" in upstream|github|origin) ;; *) ordered+=("$idx") ;; esac
  done
  for idx in "${ordered[@]}"; do
    _ghpl_parse_ref "${urls[$idx]}"
    [ -n "$_ghpl_rh" ] || continue
    hosts+=("$_ghpl_rh")
    slugs+=("$_ghpl_rs")
  done
  [ "${#hosts[@]}" -gt 0 ] || return 0
  for idx in "${!hosts[@]}"; do
    if _ghpl_auth_has "${hosts[$idx]}" || [ "${hosts[$idx]}" = "$_ghpl_dh" ]; then
      _ghpl_add_target "${hosts[$idx]}" "${slugs[$idx]}"
      kept=1
    fi
  done
  if [ "$kept" = 0 ]; then
    for idx in "${!hosts[@]}"; do _ghpl_add_target "${hosts[$idx]}" "${slugs[$idx]}"; done
  fi
  return 0
}

# ── Argv parsing (no I/O) ────────────────────────────────────────────

# Sets _ghpl_k to the kind of flag "$1" for the current command:
# bool, skip, repo, hostname, method, input, field-raw, field-typed,
# gistfile, public, private, text:<label>, file:<label>, asset:<label>.
# Labels are fixed strings, never user text.
_ghpl_flag_kind() {
  local f="$1"
  _ghpl_k=bool
  if [ "$_ghpl_cmd" = api ]; then
    case "$f" in
      -X|--method) _ghpl_k=method ;;
      -f|--raw-field) _ghpl_k=field-raw ;;
      -F|--field) _ghpl_k=field-typed ;;
      --input) _ghpl_k=input ;;
      --hostname) _ghpl_k=hostname ;;
      -H|--header|-q|--jq|-t|--template|-p|--preview|--cache) _ghpl_k=skip ;;
    esac
    return 0
  fi
  case "$f" in
    -R|--repo) _ghpl_k=repo; return 0 ;;
    --hostname) _ghpl_k=hostname; return 0 ;;
  esac
  case "$_ghpl_cmd $_ghpl_sub" in
    gist\ *)
      case "$f" in
        -d|--desc) _ghpl_k="text:description" ;;
        -f|--filename|-r|--remove) _ghpl_k="text:gist file name" ;;
        -a|--add) _ghpl_k=gistfile ;;
      esac
      ;;
    repo\ *)
      case "$f" in
        -d|--description) _ghpl_k="text:description" ;;
        -h|--homepage) _ghpl_k="text:homepage" ;;
        --add-topic|--remove-topic) _ghpl_k="text:topic" ;;
        -s|--source) _ghpl_k=skip ;;
        -g|--gitignore|-l|--license|-r|--remote|-t|--team|-p|--template|--default-branch|--squash-merge-commit-message|--visibility)
          _ghpl_k="text:repo setting" ;;
        --public) _ghpl_k=public ;;
        --private|--internal) _ghpl_k=private ;;
      esac
      ;;
    label\ *)
      case "$f" in
        -c|--color) _ghpl_k="text:color" ;;
        -d|--description) _ghpl_k="text:description" ;;
        -n|--name) _ghpl_k="text:label name" ;;
      esac
      ;;
    release\ *)
      case "$f" in
        -t|--title) _ghpl_k="text:title" ;;
        -n|--notes) _ghpl_k="text:notes" ;;
        -F|--notes-file) _ghpl_k="file:notes" ;;
        --discussion-category|--notes-start-tag|--target|--tag) _ghpl_k="text:release setting" ;;
      esac
      ;;
    "pr merge")
      case "$f" in
        -t|--subject) _ghpl_k="text:subject" ;;
        -b|--body) _ghpl_k="text:body" ;;
        -F|--body-file) _ghpl_k="file:body" ;;
        -A|--author-email) _ghpl_k="text:author email" ;;
        --match-head-commit) _ghpl_k=skip ;;
      esac
      ;;
    "pr review")
      case "$f" in
        -b|--body) _ghpl_k="text:body" ;;
        -F|--body-file) _ghpl_k="file:body" ;;
      esac
      ;;
    pr\ *|issue\ *)
      case "$f" in
        -t|--title) _ghpl_k="text:title" ;;
        -b|--body) _ghpl_k="text:body" ;;
        -F|--body-file) _ghpl_k="file:body" ;;
        -c|--comment) _ghpl_k="text:comment" ;;
        --attach) _ghpl_k="asset:attachment" ;;
        --recover) _ghpl_k=skip ;;
        -T|--template|-a|--assignee|-B|--base|-H|--head|-l|--label|-m|--milestone|-p|--project|-r|--reviewer|--reason|--type|--parent|--blocked-by|--blocking|--duplicate-of|--add-assignee|--add-label|--add-project|--add-reviewer|--add-blocked-by|--add-blocking|--add-sub-issue|--remove-assignee|--remove-label|--remove-project|--remove-reviewer|--remove-blocked-by|--remove-blocking|--remove-sub-issue)
          _ghpl_k="text:metadata" ;;
      esac
      ;;
  esac
  return 0
}

_ghpl_item() {
  _ghpl_ik+=("$1")
  _ghpl_il+=("$2")
  _ghpl_iv+=("$3")
  _ghpl_ii+=("${4:-}")
}

# Records flag "$1" with value "$2" by its kind in _ghpl_k.
_ghpl_take() {
  local val="$2"
  case "$_ghpl_k" in
    repo) _ghpl_repo_flag="$val" ;;
    hostname) _ghpl_hostname="$val" ;;
    method) _ghpl_method="$val" ;;
    skip) ;;
    input)
      # gh uses the last scalar option. Never open a superseded path.
      if [ -n "$_ghpl_input_index" ]; then
        _ghpl_ik[$_ghpl_input_item]=skip
        _ghpl_skip[$_ghpl_input_index]=1
        if [ "$_ghpl_input_split" = 1 ]; then
          _ghpl_skip[$((_ghpl_input_index - 1))]=1
        fi
      fi
      _ghpl_input_index="$3"
      _ghpl_input_split="${4:-0}"
      _ghpl_input_item="${#_ghpl_ik[@]}"
      _ghpl_item input "input" "$val" "$3"
      ;;
    field-raw|field-typed)
      _ghpl_item "$_ghpl_k" "" "$val"
      case "$val" in
        private=true|visibility=private|visibility=internal)
          [ "$_ghpl_newrepo_vis" = public ] || _ghpl_newrepo_vis=private ;;
        private=*|visibility=*) _ghpl_newrepo_vis=public ;;
      esac
      ;;
    gistfile) _ghpl_item gistfile "" "$val" ;;
    text:*) _ghpl_item text "${_ghpl_k#text:}" "$val" ;;
    file:*) _ghpl_item file "${_ghpl_k#file:}" "$val" "$3" ;;
    asset:*) _ghpl_item asset "${_ghpl_k#asset:}" "$val" ;;
  esac
  return 0
}

_ghpl_positional() {
  local arg="$1"
  _ghpl_npos=$((_ghpl_npos + 1))
  case "$_ghpl_cmd" in
    api)
      if [ "$_ghpl_npos" = 1 ]; then
        _ghpl_endpoint="$arg"
        _ghpl_item text "endpoint" "$arg"
      else
        _ghpl_item text "argument" "$arg"
      fi
      ;;
    pr|issue)
      case "$arg" in
        http://*/*/*/pull/*|https://*/*/*/pull/*|http://*/*/*/issues/*|https://*/*/*/issues/*)
          [ -n "$_ghpl_url_ref" ] || _ghpl_url_ref="$arg" ;;
      esac
      _ghpl_item text "argument" "$arg"
      ;;
    release)
      if [ "$_ghpl_npos" = 1 ]; then
        _ghpl_item text "tag" "$arg"
      else
        _ghpl_item asset "asset name" "$arg"
      fi
      ;;
    gist)
      if [ "$_ghpl_sub" = edit ] && [ "$_ghpl_npos" = 1 ]; then
        case "$arg" in http://*|https://*) _ghpl_url_ref="$arg" ;; esac
      else
        _ghpl_gist_pos=$((_ghpl_gist_pos + 1))
        _ghpl_item gistfile "" "$arg"
      fi
      ;;
    repo)
      [ "$_ghpl_npos" != 1 ] || _ghpl_pos_ref="$arg"
      [ "$_ghpl_sub" != create ] || _ghpl_item text "repo name" "$arg"
      ;;
    label)
      if [ "$_ghpl_npos" = 1 ]; then
        _ghpl_item text "label name" "$arg"
      else
        _ghpl_item text "argument" "$arg"
      fi
      ;;
    *) _ghpl_item text "argument" "$arg" ;;
  esac
  return 0
}

# Values that hold no text: numbers, true and false, project and option ids.
_ghpl_no_text='^([0-9]+|true|false|PVT[A-Z]*_[A-Za-z0-9_-]+|[0-9a-f]{8})$'

# Project writes and workflow run: a new gh version adds flags, so every
# word is checked, whatever flag it belongs to. Only the target flags are
# read by name, and --json, which takes the inputs from stdin.
_ghpl_every_word() {
  local arg val n=0 path
  while [ "$#" -gt 0 ]; do
    arg="$1"
    shift
    n=$((n + 1))
    case "$arg" in
      -R|--repo) _ghpl_repo_flag="${1:-}"; [ "$#" -eq 0 ] || shift; continue ;;
      --repo=*) _ghpl_repo_flag="${arg#*=}"; continue ;;
      -R?*) val="${arg#-R}"; _ghpl_repo_flag="${val#=}"; continue ;;
      --hostname) _ghpl_hostname="${1:-}"; [ "$#" -eq 0 ] || shift; continue ;;
      --hostname=*) _ghpl_hostname="${arg#*=}"; continue ;;
      --json|--json=true)
        if [ "$_ghpl_cmd" = workflow ] && [ ! -t 0 ]; then _ghpl_item input "input" -; fi
        continue
        ;;
      --*=*) val="${arg#*=}" ;;
      --*) val="$arg" ;;
      -??*) val="${arg:2}"; val="${val#=}" ;;
      *) val="$arg" ;;
    esac
    [[ "$val" =~ $_ghpl_no_text ]] || _ghpl_item text "argument $n" "$arg"
    # gh can read a field value from a file or from stdin.
    case "$val" in
      *=@*)
        path="${val#*=@}"
        if [ "$path" = - ] || [ -e "$path" ]; then _ghpl_item file "argument $n file" "$path"; fi
        ;;
    esac
  done
}

_ghpl_parse() {
  local args=("$@") n="$#" i=1 arg flag val rest c end_opts=0
  _ghpl_cmd="${1:-}"
  _ghpl_sub=""
  _ghpl_ik=(); _ghpl_il=(); _ghpl_iv=(); _ghpl_ii=()
  _ghpl_repo_flag=""; _ghpl_hostname=""; _ghpl_method=""; _ghpl_endpoint=""
  _ghpl_url_ref=""; _ghpl_pos_ref=""; _ghpl_newrepo_vis=""
  _ghpl_input_index=""; _ghpl_skip=(); _ghpl_repo_update=0
  _ghpl_dynamic=0; _ghpl_unknown_target=0
  _ghpl_npos=0; _ghpl_gist_pos=0
  [ "$_ghpl_cmd" != api ] || _ghpl_sub=api
  case "$_ghpl_cmd ${2:-}" in
    "workflow run"|project\ *)
      _ghpl_sub="${2:-}"
      _ghpl_every_word "${@:3}"
      return 0
      ;;
  esac
  while [ "$i" -lt "$n" ]; do
    arg="${args[$i]}"
    i=$((i + 1))
    if [ "$end_opts" = 1 ] || [ "$arg" = "-" ] || [ "${arg#-}" = "$arg" ]; then
      if [ -z "$_ghpl_sub" ]; then
        _ghpl_sub="$arg"
        [ "$_ghpl_sub" != new ] || _ghpl_sub=create
      else
        _ghpl_positional "$arg"
      fi
      continue
    fi
    case "$arg" in
      --) end_opts=1 ;;
      --*=*)
        flag="${arg%%=*}"
        val="${arg#*=}"
        _ghpl_flag_kind "$flag"
        case "$_ghpl_k" in
          public) [ "$val" = false ] || _ghpl_newrepo_vis=public ;;
          private) [ "$val" = false ] || _ghpl_newrepo_vis=private ;;
          bool) ;;
          *) _ghpl_take "$flag" "$val" "$((i - 1))" ;;
        esac
        ;;
      --*)
        _ghpl_flag_kind "$arg"
        case "$_ghpl_k" in
          public) _ghpl_newrepo_vis=public ;;
          private) _ghpl_newrepo_vis=private ;;
          bool) ;;
          *)
            val="${args[$i]:-}"
            i=$((i + 1))
            _ghpl_take "$arg" "$val" "$((i - 1))" 1
            ;;
        esac
        ;;
      *)
        # A short-flag cluster: the first flag that takes a value consumes
        # the rest of the cluster, or the next argument.
        rest="${arg#-}"
        while [ -n "$rest" ]; do
          c="${rest:0:1}"
          rest="${rest:1}"
          _ghpl_flag_kind "-$c"
          [ "$_ghpl_k" != bool ] || continue
          if [ -n "$rest" ]; then
            val="${rest#=}"
          else
            val="${args[$i]:-}"
            i=$((i + 1))
          fi
          _ghpl_take "-$c" "$val" "$((i - 1))"
          break
        done
        ;;
    esac
  done
  return 0
}

# ── Target ───────────────────────────────────────────────────────────

# Fills _ghpl_th/_ghpl_ts with the write targets and sets _ghpl_kind:
# repo (check visibility), public (gists, graphql, no repo), or newrepo.
_ghpl_resolve_targets() {
  local h ep ref idx rest owner repo base
  _ghpl_th=(); _ghpl_ts=(); _ghpl_kind=repo
  if [ -n "$_ghpl_hostname" ]; then
    _ghpl_norm_host "$_ghpl_hostname"
    _ghpl_dh="$_ghpl_nh"
  fi
  case "$_ghpl_cmd" in
    api)
      h="$_ghpl_dh"
      ep="$_ghpl_endpoint"
      case "$ep" in
        http://*|https://*)
          ep="${ep#*://}"; h="${ep%%/*}"; ep="${ep#*/}"
          case "$ep" in api/v3/*) ep="${ep#api/v3/}" ;; esac
          ;;
      esac
      [ -z "$_ghpl_hostname" ] || h="$_ghpl_hostname"
      _ghpl_norm_host "$h"
      h="$_ghpl_nh"
      ep="${ep#/}"
      ep="${ep%%\?*}"
      case "$ep" in
        repos/*/*)
          ref="${ep#repos/}"
          owner="${ref%%/*}"
          rest="${ref#*/}"
          repo="${rest%%/*}"
          if [ "${rest%/}" = "$repo" ] && [[ "$_ghpl_method" = [Pp][Aa][Tt][Cc][Hh] ]]; then
            _ghpl_repo_update=1
          fi
          case "$owner/$repo" in
            *"{owner}"*|*"{repo}"*|:owner/*|*/:repo)
              if [ -n "${GH_REPO:-}" ]; then
                _ghpl_parse_ref "$GH_REPO"
                _ghpl_add_target "$h" "$_ghpl_rs"
              else
                _ghpl_cwd_targets
                [ "${#_ghpl_th[@]}" -gt 0 ] || _ghpl_add_target "$h" ""
              fi
              for idx in "${!_ghpl_th[@]}"; do
                _ghpl_th[$idx]="$h"
                base="${_ghpl_ts[$idx]}"
                rest="$owner/$repo"
                case "$owner" in '{owner}'|:owner) rest="${base%%/*}/$repo" ;; esac
                case "$repo" in '{repo}'|:repo) rest="${rest%%/*}/${base#*/}" ;; esac
                _ghpl_ts[$idx]="$rest"
              done
              ;;
            *) _ghpl_add_target "$h" "$owner/$repo" ;;
          esac
          for rest in "${_ghpl_ts[@]}"; do
            case "$rest" in /*|*/|*'{'*|*':'*) _ghpl_unknown_target=1 ;; esac
          done
          ;;
        user/repos|orgs/*/repos)
          _ghpl_kind=newrepo
          [ -n "$_ghpl_newrepo_vis" ] || _ghpl_newrepo_vis=public
          _ghpl_add_target "$h" ""
          ;;
        *) _ghpl_kind=public; _ghpl_add_target "$h" "" ;;
      esac
      # With --input, typed fields are query parameters, not body fields.
      if [ -n "$_ghpl_input_index" ]; then
        _ghpl_newrepo_vis=public
      elif [ "$_ghpl_repo_update" = 1 ] && [ "$_ghpl_newrepo_vis" = public ]; then
        _ghpl_kind=public
      fi
      ;;
    project)
      # A project has its own visibility, not a repo's: count it as public.
      _ghpl_kind=public
      _ghpl_norm_host "$_ghpl_dh"
      _ghpl_add_target "$_ghpl_nh" ""
      ;;
    gist)
      _ghpl_kind=public
      h="$_ghpl_dh"
      if [ -n "$_ghpl_url_ref" ]; then
        h="${_ghpl_url_ref#*://}"
        h="${h%%/*}"
      fi
      _ghpl_norm_host "$h"
      _ghpl_add_target "$_ghpl_nh" ""
      ;;
    repo)
      if [ "$_ghpl_sub" = create ]; then
        _ghpl_kind=newrepo
        _ghpl_parse_ref "$_ghpl_pos_ref"
        _ghpl_add_target "${_ghpl_rh:-$_ghpl_dh}" "$_ghpl_rs"
      else
        ref="${_ghpl_pos_ref:-${GH_REPO:-}}"
        if [ -n "$ref" ]; then
          _ghpl_parse_ref "$ref"
          _ghpl_add_target "${_ghpl_rh:-$_ghpl_dh}" "$_ghpl_rs"
        else
          _ghpl_cwd_targets
        fi
      fi
      ;;
    *)
      ref="${_ghpl_url_ref:-${_ghpl_repo_flag:-${GH_REPO:-}}}"
      if [ -n "$ref" ]; then
        _ghpl_parse_ref "$ref"
        _ghpl_add_target "${_ghpl_rh:-$_ghpl_dh}" "$_ghpl_rs"
      else
        _ghpl_cwd_targets
      fi
      ;;
  esac
  [ "${#_ghpl_th[@]}" -gt 0 ] || _ghpl_add_target "$_ghpl_dh" ""
  return 0
}

# True when any target is on github.com. Drops the other targets.
_ghpl_keep_github_targets() {
  local idx hs=() ss=()
  for idx in "${!_ghpl_th[@]}"; do
    if [ "${_ghpl_th[$idx]}" = github.com ]; then
      hs+=("github.com")
      ss+=("${_ghpl_ts[$idx]}")
    fi
  done
  [ "${#hs[@]}" -gt 0 ] || return 1
  _ghpl_th=("${hs[@]}")
  _ghpl_ts=("${ss[@]}")
  return 0
}

# Sets _ghpl_target (for the message) and _ghpl_unconfirmed. Returns 1
# when every github.com target is private, so the write may go through.
_ghpl_confirm_public() {
  local slug visibility
  _ghpl_unconfirmed=0
  case "$_ghpl_kind" in
    public)
      _ghpl_target="github.com"
      return 0
      ;;
    newrepo)
      slug="${_ghpl_ts[0]}"
      _ghpl_target="github.com${slug:+/$slug}"
      case "$_ghpl_newrepo_vis" in
        private) return 1 ;;
        public) return 0 ;;
      esac
      _ghpl_unconfirmed=1
      return 0
      ;;
  esac
  for slug in "${_ghpl_ts[@]}"; do
    _ghpl_target="github.com${slug:+/$slug}"
    if [ -z "$slug" ]; then
      _ghpl_unconfirmed=1
      return 0
    fi
    if grep -qixF -- "github.com/$slug" "$_ghpl_dir/../config/public-push-remotes.txt" 2>/dev/null; then
      return 0
    fi
    if ! visibility="$("$REAL_GH" api --hostname github.com "repos/$slug" --jq .visibility </dev/null 2>/dev/null)"; then
      _ghpl_unconfirmed=1
      return 0
    fi
    case "$visibility" in
      private|internal) continue ;;
      public) return 0 ;;
    esac
    _ghpl_unconfirmed=1
    return 0
  done
  return 1
}

# ── Text collection (reads files and stdin) ──────────────────────────

# The largest release asset that the guard reads.
_ghpl_asset_max=$((10 * 1024 * 1024))

_ghpl_new_piece() {
  printf -v _ghpl_pf '%s/p%04d' "$_ghpl_tmp" "${#_ghpl_pl[@]}"
  _ghpl_pl+=("$1")
  : > "$_ghpl_pf"
}

_ghpl_text() {
  _ghpl_new_piece "$1" || return 1
  printf '%s\n' "$2" > "$_ghpl_pf"
}

_ghpl_buffer_stdin() {
  [ -z "$_ghpl_stdin" ] || return 0
  local buffer="$_ghpl_tmp/stdin"
  cat > "$buffer" || return 1
  exec 0<"$buffer" || return 1
  _ghpl_stdin="$buffer"
}

# Adds file "$2" ("-" is stdin) under label "$1". When "$3" is 1, the
# agent PR wrapper will buffer and check a nonregular body file later.
_ghpl_file() {
  local path="$2"
  _ghpl_pf=""
  if [ "$path" = "-" ]; then
    _ghpl_buffer_stdin || return 1
    path="$_ghpl_stdin"
  fi
  if [ ! -f "$path" ]; then
    [ "${3:-0}" = 1 ] || return 1
    return 0
  fi
  [ -r "$path" ] || return 1
  _ghpl_new_piece "$1" || return 1
  cat "$path" > "$_ghpl_pf" 2>/dev/null
}

# A release asset or attachment: "<path>#<label>". The file name and the
# label are published. A release asset is also a public download, so its
# contents are checked too.
_ghpl_asset() {
  local val="$2" path alt="" dir
  path="${val%%#*}"
  [ "$path" = "$val" ] || alt="${val#*#}"
  if [ -e "$path" ]; then
    _ghpl_text "$1" "${path##*/}"$'\n'"$alt" || return 1
    [ "$_ghpl_cmd" != release ] || _ghpl_asset_contents "$path"
    return
  fi
  _ghpl_text "$1" "$val" || return 1
  [ "$_ghpl_cmd" = release ] || return 0
  case "$path" in
    *[*?[]*)
      _ghpl_problems+=("asset name: it holds a glob character, so name the files one by one")
      return 0
      ;;
  esac
  # A folder that cannot be listed hides its files.
  dir="$path"
  while [[ "$dir" == */* ]]; do
    dir="${dir%/*}"
    if [ -d "$dir" ] && { [ ! -r "$dir" ] || [ ! -x "$dir" ]; }; then
      _ghpl_problems+=("asset contents: a folder cannot be listed or read")
      return 0
    fi
  done
  # gh reports a missing file itself.
  return 0
}

# Adds the contents of asset "$1" to the scan. A file that cannot be checked
# goes to _ghpl_problems, and only a person's grant lets it through.
_ghpl_asset_contents() {
  local f="$1" size
  if [ ! -f "$f" ]; then
    _ghpl_problems+=("asset contents: not a regular file")
    return 0
  fi
  if [ ! -r "$f" ] || ! size="$(wc -c < "$f" 2>/dev/null)"; then
    _ghpl_problems+=("asset contents: the file cannot be read")
    return 0
  fi
  if [ "$size" -gt "$_ghpl_asset_max" ]; then
    _ghpl_problems+=("asset contents: larger than $((_ghpl_asset_max / 1048576)) MiB")
    return 0
  fi
  _ghpl_new_piece "asset contents" || return 1
  cat "$f" > "$_ghpl_pf" 2>/dev/null || return 1
  # Text means valid UTF-8 without NUL bytes.
  if ! LC_ALL=C tr -d '\000' < "$_ghpl_pf" | cmp -s - "$_ghpl_pf" ||
     ! iconv -f UTF-8 -t UTF-8 < "$_ghpl_pf" >/dev/null 2>&1; then
    _ghpl_problems+=("asset contents: not readable as text")
  fi
  return 0
}

_ghpl_gistfile() {
  local val="$1" f matched=0
  if [ "$val" = "-" ]; then
    _ghpl_file "gist file" -
    return $?
  fi
  if [ -e "$val" ] || [ -L "$val" ]; then
    _ghpl_file "gist file" "$val" || return 1
    _ghpl_text "gist file name" "${val##*/}"
    return $?
  fi
  # gh expands glob patterns itself.
  while IFS= read -r f; do
    matched=1
    _ghpl_file "gist file" "$f" || return 1
    _ghpl_text "gist file name" "${f##*/}" || return 1
  done < <(compgen -G "$val" 2>/dev/null || true)
  [ "$matched" = 1 ] || _ghpl_text "gist file name" "$val"
}

_ghpl_field() {
  local typed="$1" kv="$2" key val label before src
  key="${kv%%=*}"
  val=""
  [ "$key" = "$kv" ] || val="${kv#*=}"
  key="${key%%\[*}"
  label="field"
  case "$key" in
    body|title|message|description|name|note|query|content|homepage|subject|tag_name|commit_message|commit_title|text|summary|path|branch)
      label="field $key" ;;
  esac
  before="${#_ghpl_pl[@]}"
  if [ "$typed" = 1 ]; then
    case "$val" in
      *'{branch}'*|*'{owner}'*|*'{repo}'*|*':branch'*|*':owner'*|*':repo'*) _ghpl_dynamic=1 ;;
    esac
  fi
  if [ "$typed" = 1 ] && [ "${val#@}" != "$val" ]; then
    _ghpl_file "$label" "${val#@}" || return 1
  else
    _ghpl_text "$label" "$kv" || return 1
  fi
  # The contents API takes base64. Scan the decoded file too.
  if [ "$key" = content ] && [ "${#_ghpl_pl[@]}" -gt "$before" ]; then
    src="$_ghpl_pf"
    _ghpl_new_piece "$label (decoded)" || return 1
    sed 's/^content=//' "$src" | base64 --decode > "$_ghpl_pf" 2>/dev/null || true
  fi
}

_ghpl_input() {
  local path="$1" stream=0
  if [ "$path" = "-" ] || [ "$path" = /dev/stdin ]; then
    _ghpl_buffer_stdin || return 1
    path="$_ghpl_stdin"
  elif [ ! -f "$path" ]; then
    [ "${_ghpl_endpoint#/}" = graphql ] && [ -p "$path" ] && [ -z "$_ghpl_graphql_stream" ] || return 1
    stream=1
  fi
  [ -r "$path" ] || return 1
  _ghpl_new_piece "input" || return 1
  cat < "$path" > "$_ghpl_pf" 2>/dev/null || return 1
  path="$_ghpl_pf"
  if [ "$_ghpl_kind" = newrepo ] || [ "$_ghpl_repo_update" = 1 ]; then
    if ! _ghpl_newrepo_vis=$(jq -ser '
      select(length == 1) | .[0] | objects |
      if (.private == false or .visibility == "public") then "public"
      elif (.private == true or .visibility == "private" or .visibility == "internal") then "private"
      else "unchanged" end' < "$path" 2>/dev/null); then
      echo "gh wrapper: provide one JSON object for repository visibility." >&2
      exit 1
    fi
    if [ "$_ghpl_repo_update" = 1 ] && [ "$_ghpl_newrepo_vis" = public ]; then
      _ghpl_kind=public
    fi
  fi
  if [ "$stream" = 1 ]; then
    _ghpl_graphql_stream="$path"
    _ghpl_graphql_stream_index="$2"
    _ghpl_new_piece "input query" || return 1
    jq -er '.query | strings' < "$path" > "$_ghpl_pf" 2>/dev/null
    return $?
  fi
  command -v jq >/dev/null 2>&1 || return 0
  # Decoded strings catch JSON escapes such as \/ and /, and
  # decoded `content` catches base64 file bodies.
  _ghpl_new_piece "input" || return 1
  jq -r '.. | strings, (objects | keys_unsorted[])' < "$path" > "$_ghpl_pf" 2>/dev/null || true
  _ghpl_new_piece "input (decoded content)" || return 1
  { jq -r '.. | objects | .content? | strings' < "$path" 2>/dev/null || true; } \
    | base64 --decode > "$_ghpl_pf" 2>/dev/null || true
}

_ghpl_collect() {
  local idx kind label val
  _ghpl_pl=()
  _ghpl_problems=()
  for idx in "${!_ghpl_ik[@]}"; do
    kind="${_ghpl_ik[$idx]}"
    label="${_ghpl_il[$idx]}"
    val="${_ghpl_iv[$idx]}"
    case "$kind" in
      skip) continue ;;
      text) _ghpl_text "$label" "$val" ;;
      file)
        _ghpl_file "$label" "$val" "${_ghpl_defer_agent_pr_body:-0}" || return 1
        # Only body and notes flags have an argv index. Keep attached
        # options intact and leave deferred pipes to the wrapper.
        if [ -n "${_ghpl_ii[$idx]}" ] && [ -n "$_ghpl_pf" ] && [ "$val" != - ]; then
          local pos="${_ghpl_ii[$idx]}"
          _ghpl_body_args[$pos]="${_ghpl_args[$pos]%"$val"}$_ghpl_pf"
        fi
        ;;
      asset) _ghpl_asset "$label" "$val" ;;
      gistfile) _ghpl_gistfile "$val" ;;
      field-raw) _ghpl_field 0 "$val" ;;
      field-typed) _ghpl_field 1 "$val" ;;
      input) _ghpl_input "$val" "${_ghpl_ii[$idx]}" ;;
    esac || return 1
  done
  # gh gist create with no file operand reads stdin.
  if [ "$_ghpl_cmd $_ghpl_sub" = "gist create" ] && [ "$_ghpl_gist_pos" = 0 ] && [ ! -t 0 ]; then
    _ghpl_file "gist file" - || return 1
  fi
  return 0
}

# ── Matchers ─────────────────────────────────────────────────────────

# Generic markers that need no private pattern: lib/private-ref-markers.awk.

# Prints "<piece file><TAB><class>" for every private reference in the
# collected pieces. A few processes in all, not a few per piece.
_ghpl_scan() {
  local f pattern emails matches secret_args=()
  local email_re="$OSS_READINESS_EMAIL_RE"
  compgen -G "$_ghpl_tmp/p*" >/dev/null || return 0
  if [ -n "${OSS_READINESS_INTERNAL_PATTERN:-}" ]; then
    matches="$(oss_readiness_with_pattern "$OSS_READINESS_INTERNAL_PATTERN" grep -laiE -f /dev/fd/3 -- "$_ghpl_tmp"/p* 2>/dev/null)" ||
      [ "$?" -eq 1 ] || return 2
    while IFS= read -r f; do
      [ -n "$f" ] && printf '%s\tprivate-pattern match\n' "$f"
    done <<< "$matches"
  fi
  if [ -n "${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}" ]; then
    matches="$(grep -laE "$email_re" "$_ghpl_tmp"/p* 2>/dev/null)" ||
      [ "$?" -eq 1 ] || return 2
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      emails="$(grep -aoE "$email_re" "$f" 2>/dev/null)" || return 2
      if oss_readiness_email_is_safe "$emails"; then
        continue
      elif [ "$?" -eq 1 ]; then
        printf '%s\tprivate email\n' "$f"
      else
        return 2
      fi
    done <<< "$matches"
  fi
  awk -v home="${HOME:-}" -v me="${HOME##*/}" -v ent="${_ghpl_auth//$'\n'/ }" -f "$_ghpl_dir/private-ref-markers.awk" \
    "$_ghpl_tmp"/p* 2>/dev/null || return 2
  for pattern in ${OSS_READINESS_SECRET_PATTERNS[@]+"${OSS_READINESS_SECRET_PATTERNS[@]}"}; do
    secret_args+=(-e "$pattern")
  done
  if [ "${#secret_args[@]}" -gt 0 ]; then
    matches="$(grep -laE "${secret_args[@]}" "$_ghpl_tmp"/p* 2>/dev/null)" ||
      [ "$?" -eq 1 ] || return 2
    while IFS= read -r f; do
      [ -z "$f" ] || printf '%s\tsecret\n' "$f"
    done <<< "$matches"
  fi
  return 0
}

_ghpl_load_patterns() {
  [ -f "$_ghpl_dir/oss-readiness.sh" ] || return 0
  # shellcheck source=lib/oss-readiness.sh
  . "$_ghpl_dir/oss-readiness.sh"
  oss_readiness_load_private_env dotfiles >/dev/null 2>&1
}

# Prints the github.com login from gh's hosts.yml in lower case, or nothing.
_ghpl_github_login() {
  local hosts_file="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}/hosts.yml"
  awk '/^[^[:space:]#]/ { h = $0; sub(/:.*/, "", h); gsub(/["'"'"']/, "", h); inh = (tolower(h) == "github.com"); next }
    inh && /^[[:space:]]+user:/ { u = $0; sub(/^[[:space:]]+user:[[:space:]]*/, "", u); gsub(/["'"'"']/, "", u); print tolower(u); exit }' \
    "$hosts_file" 2>/dev/null || true
}

# Succeeds when the owner writes to one of their own public repos
# (config/public-push-remotes.txt), and sets _ghpl_target to it. A token
# with no known login counts as the owner.
_ghpl_owner_public_write() {
  local slug login
  declare -F oss_readiness_is_owner_public >/dev/null || return 1
  login="$(_ghpl_github_login)"
  if [ -n "$login" ] &&
     ! grep -qxF -- "$login" < <(oss_readiness_owner_public_repos | cut -d/ -f2); then
    return 1
  fi
  for slug in "${_ghpl_ts[@]}"; do
    [ -n "$slug" ] || continue
    if oss_readiness_is_owner_public "github.com/$slug"; then
      _ghpl_target="github.com/$slug"
      return 0
    fi
  done
  return 1
}

_ghpl_cleanup() {
  _ghpl_body_args=()
  [ -z "${_ghpl_tmp:-}" ] || rm -rf "$_ghpl_tmp"
  _ghpl_tmp=""
}

_ghpl_hint_repo_host() {
  local origin host
  [ -z "${GH_HOST:-}" ] && [ -z "$_ghpl_url_ref" ] && [ -n "$_ghpl_repo_flag" ] || return 0
  case "$_ghpl_repo_flag" in *:*|*/*/*) return 0 ;; esac
  _ghpl_parse_ref "$_ghpl_repo_flag"
  [ -n "$_ghpl_rs" ] || return 0
  origin="$(git remote get-url origin 2>/dev/null)" || return 0
  case "$origin" in
    http://*|https://*|git://*)
      _ghpl_parse_ref "$origin"
      host="$_ghpl_rh"
      ;;
    git@*:*)
      host="${origin#git@}"
      host="${host%%:*}"
      _ghpl_norm_host "$host"
      # Do not evaluate SSH configuration just to print a hint.
      _ghpl_auth_has "$_ghpl_nh" || return 0
      host="$_ghpl_nh"
      ;;
    ssh://*)
      host="${origin#ssh://}"
      host="${host%%/*}"
      _ghpl_norm_host "${host#*@}"
      _ghpl_auth_has "$_ghpl_nh" || return 0
      host="$_ghpl_nh"
      ;;
    *) return 0 ;;
  esac
  if [ -n "$host" ] && [ "$host" != github.com ]; then
    echo "This checkout uses a different origin host. If you meant that host, pass --repo HOST/OWNER/REPO."
  fi
}

gh_public_leak_guard() {
  local hits f class idx line report="" problems="" probe_status=0 pattern_load_status=0
  local _ghpl_args=("$@")
  _ghpl_body_args=()
  _ghpl_replay_index=""
  _ghpl_load_hosts
  _ghpl_parse "$@"
  _ghpl_resolve_targets
  _ghpl_keep_github_targets || return 0
  if [ "$_ghpl_unknown_target" = 1 ]; then
    echo 'gh wrapper: specify a literal repository owner and name.' >&2
    exit 1
  fi

  _ghpl_stdin=""
  _ghpl_graphql_stream=""
  _ghpl_graphql_stream_index=""
  _ghpl_tmp="$(mktemp -d "${TMPDIR:-/tmp}/gh-leak.XXXXXX")"
  trap _ghpl_cleanup EXIT
  if ! _ghpl_collect; then
    if _ghpl_confirm_public || [ "$_ghpl_repo_update" = 1 ]; then
      echo "gh wrapper: blocked a write to public $_ghpl_target: could not collect request content." >&2
      if [ "$_ghpl_cmd" = api ]; then
        echo 'For API input, use a readable regular file or --input -.' >&2
      else
        echo 'Use a readable regular file or - for standard input.' >&2
      fi
      _ghpl_cleanup
      exit 1
    fi
    _ghpl_cleanup; trap - EXIT
    return 0
  fi
  # A graphql call writes only through a mutation. A failed probe
  # cannot establish that the collected payload is read-only.
  if [ "${_ghpl_endpoint#/}" = graphql ]; then
    if ! compgen -G "$_ghpl_tmp/p*" >/dev/null; then
      _ghpl_cleanup; trap - EXIT
      return 0
    fi
    # A field alias followed by a colon is not an operation keyword.
    grep -sE '(^|[^A-Za-z0-9_])mutation([[:space:],]*$|[[:space:],]+[^[:space:],:]|[^A-Za-z0-9_:[:space:],])' "$_ghpl_tmp"/p* \
      >/dev/null 2>&1 || probe_status=$?
    case "$probe_status" in
      1)
        if [ -n "$_ghpl_graphql_stream" ]; then
          if [ -n "$_ghpl_stdin" ] || ! exec 0<"$_ghpl_graphql_stream"; then
            echo "gh wrapper: could not replay the GraphQL stream. Use --input - or a regular file." >&2
            exit 1
          fi
          _ghpl_replay_index="$_ghpl_graphql_stream_index"
        fi
        _ghpl_cleanup; trap - EXIT; return 0
        ;;
      0)
        # bin/gh reads the name of the call here, so a query file is read once.
        for idx in "${!_ghpl_pl[@]}"; do
          [ "${_ghpl_pl[$idx]}" = "field query" ] || continue
          printf -v f '%s/p%04d' "$_ghpl_tmp" "$idx"
          IFS= read -r -d '' _ghpl_query_text < "$f" || true
        done
        if [ -n "$_ghpl_graphql_stream" ]; then
          echo "gh wrapper: GraphQL writes require a readable regular file or --input -." >&2
          exit 1
        fi
        ;;
      *)
        if _ghpl_confirm_public; then
          echo "gh wrapper: blocked a write to public $_ghpl_target: private pattern scan failed during the GraphQL probe." >&2
          _ghpl_cleanup
          exit 1
        fi
        _ghpl_cleanup; trap - EXIT
        return 0
        ;;
    esac
  fi
  if [ "$_ghpl_dynamic" = 1 ]; then
    echo 'gh wrapper: supply a literal value with --raw-field instead of a typed placeholder.' >&2
    exit 1
  fi
  _ghpl_load_patterns || pattern_load_status=$?
  # The owner's public repos need both patterns from a current file.
  if compgen -G "$_ghpl_tmp/p*" >/dev/null && _ghpl_owner_public_write &&
     ! _ghpl_env_problem="$(oss_readiness_check_private_env --require-email)"; then
    {
      echo "gh wrapper: blocked a write to public $_ghpl_target: $_ghpl_env_problem."
      echo "The pattern file is local-only and never goes through a repo. See SECURITY.md \"Private pattern file\"."
    } >&2
    _ghpl_cleanup
    exit 1
  fi
  # An installed overlay brings private patterns. If none loaded, the scan
  # would match nothing, so block a public write instead (issue #145 gap S1).
  if compgen -G "$_ghpl_tmp/p*" >/dev/null &&
     declare -F oss_readiness_check_overlay_patterns >/dev/null &&
     ! _ghpl_env_problem="$(oss_readiness_check_overlay_patterns 2>/dev/null)" &&
     _ghpl_confirm_public; then
    echo "gh wrapper: blocked a write to public $_ghpl_target: $_ghpl_env_problem." >&2
    _ghpl_cleanup
    exit 1
  fi
  if [ "$pattern_load_status" -gt 1 ] && _ghpl_confirm_public; then
    echo "gh wrapper: blocked a write to public $_ghpl_target: the private pattern file is unreadable or invalid." >&2
    _ghpl_cleanup
    exit 1
  fi
  if ! hits="$(_ghpl_scan)"; then
    if _ghpl_confirm_public; then
      echo "gh wrapper: blocked a write to public $_ghpl_target: private pattern scan failed." >&2
      _ghpl_cleanup
      exit 1
    fi
    _ghpl_cleanup; trap - EXIT
    return 0
  fi
  if { [ -z "$hits" ] && [ "${#_ghpl_problems[@]}" -eq 0 ]; } || ! _ghpl_confirm_public; then
    # bin/gh owns the scanned files until this invocation exits.
    if [ "${#_ghpl_body_args[@]}" -gt 0 ]; then return 0; fi
    _ghpl_cleanup; trap - EXIT
    return 0
  fi
  for line in ${_ghpl_problems[@]+"${_ghpl_problems[@]}"}; do
    problems="$problems  - $line"$'\n'
  done
  # Report in field order, one line per field and class.
  [ -z "$hits" ] || while IFS=$'\t' read -r f class; do
    idx="${f##*/p}"
    line="  - ${_ghpl_pl[$((10#$idx))]}: $class"
    case $'\n'"$report" in
      *$'\n'"$line"$'\n'*) ;;
      *) report="$report$line"$'\n' ;;
    esac
  done < <(printf '%s\n' "$hits" | sort -t $'\t' -k1,1 -s)
  {
    if [ -n "$report" ]; then
      echo "gh wrapper: blocked a write to public $_ghpl_target. The text has a private reference:"
      printf '%s' "$report"
    else
      echo "gh wrapper: blocked a write to public $_ghpl_target. The guard cannot check this file:"
    fi
    printf '%s' "$problems"
    [ -z "$problems" ] ||
      echo "Name each file, upload only UTF-8 text of at most $((_ghpl_asset_max / 1048576)) MiB, or ask a person to check the file."
    [ "$_ghpl_unconfirmed" = 0 ] || echo "  (could not confirm the target's visibility, so it counts as public)"
    _ghpl_hint_repo_host
    [ -z "$report" ] ||
      echo "Replace each one with a generic placeholder: ~ for the home dir, github.example.com for a host, PROJ-123 for a ticket."
    echo "If a person checked the text and wants it public, they run 'dotfiles leak allow --once' in a terminal, then rerun."
  } >&2
  if [ -f "$_ghpl_dir/leak-allow.sh" ]; then
    # shellcheck source=lib/leak-allow.sh
    . "$_ghpl_dir/leak-allow.sh"
    if leak_allow_consume any; then
      echo "gh wrapper: used the one-time bypass a person granted." >&2
      if [ "${#_ghpl_body_args[@]}" -gt 0 ]; then return 0; fi
      _ghpl_cleanup; trap - EXIT
      return 0
    fi
  fi
  _ghpl_cleanup
  exit 1
}

# ── gh aliases ───────────────────────────────────────────────────────
# bin/gh calls gh_alias_check for a command that gh does not have itself.

# Fills _ghpl_an/_ghpl_av from the YAML that "gh alias list" prints. Fails on
# a line it cannot read. A value on more than one line keeps a newline.
_ghpl_load_aliases() {
  local out line name value idx
  _ghpl_an=(); _ghpl_av=()
  out="$("$REAL_GH" alias list 2>/dev/null </dev/null)" || return 1
  while IFS= read -r line; do
    case "$line" in
      "") continue ;;
      " "*)
        [ "${#_ghpl_av[@]}" -gt 0 ] || return 1
        idx=$((${#_ghpl_av[@]} - 1))
        _ghpl_av[$idx]="${_ghpl_av[$idx]}"$'\n'
        continue
        ;;
      ?*": "*) ;;
      *) return 1 ;;
    esac
    name="${line%%: *}"
    value="${line#*: }"
    case "$name" in
      \'*\'|\"*\") name="${name#?}"; name="${name%?}" ;;
    esac
    case "$value" in
      \'*\'|\"*\") value="${value#?}"; value="${value%?}" ;;
    esac
    _ghpl_an+=("$name"); _ghpl_av+=("$value")
  done <<< "$out"
  return 0
}

# Returns 0 when argv is no alias, or an alias for a read. Otherwise returns 1
# and sets _ghpl_alias_why. Aliases are never expanded into writes.
gh_alias_check() {
  local argv=("$@") words=() at=() rest=() expansion=() i=0 n="$#" k j name value found=-1 skip=0 arg
  _ghpl_alias_why="could not read the gh aliases, so write the full gh command"
  _ghpl_load_aliases || return 1
  [ "${#_ghpl_an[@]}" -gt 0 ] || return 0
  # The first three words that are not flags can name an alias.
  while [ "$i" -lt "$n" ] && [ "${#words[@]}" -lt 3 ]; do
    arg="${argv[$i]}"
    if [ "$skip" = 1 ]; then
      skip=0
    else
      case "$arg" in
        -R|--repo|--hostname) skip=1 ;;
        -*) ;;
        *) words+=("$arg"); at+=("$i") ;;
      esac
    fi
    i=$((i + 1))
  done
  k="${#words[@]}"
  while [ "$k" -gt 0 ]; do
    name="${words[*]:0:$k}"
    for j in "${!_ghpl_an[@]}"; do
      [ "${_ghpl_an[$j]}" != "$name" ] || { found="$j"; break; }
    done
    [ "$found" -lt 0 ] || break
    k=$((k - 1))
  done
  [ "$found" -ge 0 ] || return 0
  _ghpl_alias_why="blocked a gh alias: write the full gh command"
  value="${_ghpl_av[$found]}"
  # A shell alias, quotes, placeholders or more lines: not readable here.
  case "$value" in
    ""|'!'*|'|'*|'>'*|*\'*|*\"*|*'$'*|*\\*|*$'\n'*) return 1 ;;
  esac
  for i in "${!argv[@]}"; do
    case " ${at[*]:0:$k} " in
      *" $i "*) ;;
      *) rest+=("${argv[$i]}") ;;
    esac
  done
  read -r -a expansion <<< "$value"
  _gh_command_first ${expansion[@]+"${expansion[@]}"}
  case "${_gh_argv[0]:-} ${_gh_argv[1]:-}" in
    "pr view"|"pr list"|"pr ls"|"pr status"|"pr checks"|"pr diff"|"pr checkout"|\
    "issue view"|"issue list"|"issue ls"|"issue status"|\
    "repo view"|"repo list"|"repo ls"|"repo clone"|\
    "release view"|"release list"|"release ls"|"release download"|\
    "run view"|"run list"|"run ls"|"run watch"|"run download"|\
    "workflow view"|"workflow list"|"workflow ls"|"label list"|"label ls"|\
    "gist view"|"gist list"|"gist ls"|"gist clone"|\
    "project view"|"project list"|"project ls"|"project item-list"|"project field-list"|\
    "auth status"|"alias list"|search\ *|status\ *) return 0 ;;
    api\ *) ! _gh_is_write_shaped "${_gh_argv[@]}" ${rest[@]+"${rest[@]}"} ;;
    *) return 1 ;;
  esac
}
