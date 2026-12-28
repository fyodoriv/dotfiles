#!/bin/bash
# OSS-readiness shared library: secret scanning, optional private-reference
# scanning, and optional private-email checks used by git hooks, tests,
# doctor modules, and CI.

# Keep inherited pattern values in this shell and out of child environments.
export -n OSS_READINESS_INTERNAL_PATTERN="${OSS_READINESS_INTERNAL_PATTERN:-}"
export -n OSS_READINESS_PRIVATE_EMAIL_PATTERN="${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}"

# A push sends the stored objects, so the scans read those: no replace refs and
# no graft file. A path under /dev/null cannot exist, so Git reads no grafts
# and prints no hint. Git calls of a script that loads this library inherit it.
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null/no-grafts

OSS_READINESS_SECRET_PATTERNS=(
  'ghp_[A-Za-z0-9]{36}'
  'gho_[A-Za-z0-9]{36}'
  'ghu_[A-Za-z0-9]{36}'
  'ghs_[A-Za-z0-9]{36}'
  'ghr_[A-Za-z0-9]{36}'
  'AKIA[A-Z0-9]{16}'
  'ASIA[A-Z0-9]{16}'
  'xox[bpra]-[A-Za-z0-9-]{20,}'
  'sk_(live|test)_[A-Za-z0-9]{24,}'
  'npm_[A-Za-z0-9]{36}'
  'sk-ant-[A-Za-z0-9_-]{90,}'
  'sk-(proj-)?[A-Za-z0-9_-]{40,}'
  'github_pat_[A-Za-z0-9_]{80,}'
  'AIza[0-9A-Za-z_-]{35}'
  'glpat-[A-Za-z0-9_-]{20}'
  'hf_[A-Za-z0-9]{34}'
  '-----BEGIN [A-Z ]*PRIVATE KEY-----'
)

# Keys a pattern file may set. Any other line is ignored.
OSS_READINESS_ENV_KEYS=" OSS_READINESS_INTERNAL_PATTERN OSS_READINESS_PRIVATE_EMAIL_PATTERN OSS_READINESS_PATTERN_VERSION OSS_READINESS_ALLOWED_ROOTS OSS_READINESS_REPO "

# Reads a pattern file as DATA. It never runs the file (issue #145 gap S2).
# Each line is KEY=VALUE for a key in OSS_READINESS_ENV_KEYS, with an optional
# export prefix and surrounding whitespace. Quoted values keep their spaces.
# A value in single quotes is literal. A value in double
# quotes may start with ${KEY:-} or $KEY of the same key, to append to it.
# An unterminated quoted value fails parsing. Other lines are ignored.
oss_readiness_parse_env_file() {
  local file="$1" line key value prefix previous
  [ -f "$file" ] && [ -r "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%"${line##*[![:space:]]}"}"
    [[ "$line" =~ ^[[:blank:]]*(export[[:blank:]]+)?([A-Z_]+)[[:blank:]]*=(.*)$ ]] || continue
    key="${BASH_REMATCH[2]}"
    value="${BASH_REMATCH[3]}"
    value="${value#"${value%%[![:blank:]]*}"}"
    case "$OSS_READINESS_ENV_KEYS" in *" $key "*) ;; *) continue ;; esac
    if [[ "$value" =~ ^\'(.*)\'$ ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "$value" =~ ^\"(.*)\"$ ]]; then
      value="${BASH_REMATCH[1]}"
      case "$value" in
        "\${$key:-}"*) prefix="\${$key:-}" ;;
        "\${$key}"*) prefix="\${$key}" ;;
        "\$$key"*) prefix="\$$key" ;;
        *) prefix='' ;;
      esac
      if [ -n "$prefix" ]; then
        value="${value#"$prefix"}"
        previous="${!key:-}"
        [ -n "$previous" ] || value="${value#|}"
        value="$previous$value"
      fi
    elif [[ "$value" == \'* || "$value" == \"* ]]; then
      return 1
    fi
    printf -v "$key" '%s' "$value"
    case "$key" in
      OSS_READINESS_INTERNAL_PATTERN | OSS_READINESS_PRIVATE_EMAIL_PATTERN)
        export -n "${key?}"
        ;;
      *) export "${key?}" ;;
    esac
  done < "$file"
}

# Prints the overlay root when one is configured or found, else nothing.
oss_readiness_overlay_root() {
  local lib_dir
  lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  [ -f "$lib_dir/plugin.sh" ] || return 1
  # shellcheck source=lib/plugin.sh
  source "$lib_dir/plugin.sh"
  plugin_overlay_root 2>/dev/null
}

# Prefer the local file over the overlay. Return 1 if both are absent or 2
# if the selected file cannot supply a private reference pattern.
oss_readiness_load_private_env() {
  local candidate overlay_root
  local previous_email_pattern="${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}"

  OSS_READINESS_INTERNAL_PATTERN=''
  OSS_READINESS_PATTERN_VERSION=''
  _oss_readiness_file_has_email_pattern=0

  # Well-known local-only candidate. Never committed; not part of any repo.
  candidate="${XDG_CONFIG_HOME:-$HOME/.config}/oss-readiness/oss-readiness.env"
  if [ ! -e "$candidate" ] && [ ! -L "$candidate" ]; then
    overlay_root="$(oss_readiness_overlay_root || true)"
    [ -n "$overlay_root" ] || return 1
    candidate="$overlay_root/oss-readiness.env"
  fi

  [ -e "$candidate" ] || [ -L "$candidate" ] || return 1
  # Read the email pattern from the file before restoring any optional fallback.
  unset OSS_READINESS_PRIVATE_EMAIL_PATTERN
  if ! oss_readiness_parse_env_file "$candidate"; then
    OSS_READINESS_INTERNAL_PATTERN=''
    OSS_READINESS_PATTERN_VERSION=''
    OSS_READINESS_PRIVATE_EMAIL_PATTERN="$previous_email_pattern"
    return 2
  fi
  if [ -n "${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}" ]; then
    _oss_readiness_file_has_email_pattern=1
  fi
  OSS_READINESS_PRIVATE_EMAIL_PATTERN="${OSS_READINESS_PRIVATE_EMAIL_PATTERN-$previous_email_pattern}"
  [ -n "$OSS_READINESS_INTERNAL_PATTERN" ] || return 2
}

# Fails, and prints the reason, when an overlay is installed but no private
# pattern is loaded. The leak gates then block instead of scanning with an
# empty pattern (issue #145 gap S1).
oss_readiness_check_overlay_patterns() {
  local overlay_root
  [ -z "${OSS_READINESS_INTERNAL_PATTERN:-}" ] || return 0
  overlay_root="$(oss_readiness_overlay_root || true)"
  [ -n "$overlay_root" ] || return 0
  echo "an overlay is installed ($overlay_root), but no private pattern is loaded; add OSS_READINESS_INTERNAL_PATTERN to ~/.config/oss-readiness/oss-readiness.env or to the overlay's oss-readiness.env"
  return 1
}

# Runs the installed overlay's own hook "$1" (hooks/<name>), when it is
# executable. Extra arguments go to the hook. Stdin goes to the hook.
# Returns the hook's exit status, or 0 when there is no such hook
# (issue #145 gap S4).
oss_readiness_run_overlay_hook() {
  local name="$1" overlay_root hook
  shift
  overlay_root="$(oss_readiness_overlay_root || true)"
  [ -n "$overlay_root" ] || return 0
  hook="$overlay_root/hooks/$name"
  [ -x "$hook" ] || return 0
  # A plugin from plugins.lock must declare the hook (issue #145, step 5).
  local lib_dir plugin
  lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [ -f "$lib_dir/plugin.sh" ] && [ -f "$lib_dir/plugin-capabilities.sh" ]; then
    # shellcheck source=lib/plugin.sh
    source "$lib_dir/plugin.sh"
    # shellcheck source=lib/plugin-capabilities.sh
    source "$lib_dir/plugin-capabilities.sh"
    if plugin="$(plugin_name_for_root "$overlay_root")"; then
      plugin_require "$plugin" hooks "$name" || return
    fi
  fi
  "$hook" "$@"
}

_oss_readiness_config_dir() {
  printf '%s\n' "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/config"
}

_oss_readiness_repo_keys() {
  [ -r "$1" ] || return 0
  sed 's/#.*//; s/[[:space:]]//g; /^$/d' "$1" | tr '[:upper:]' '[:lower:]'
}

# Prints the lower-case "host/path" key of a git remote URL, the one form
# every public-repo list is matched against (issue #1148). One owner, so the
# pre-push hook, the pre-commit hook, bin/git and dotfiles-sync agree. It:
#   - drops the scheme, the user and a ":port" (ssh://git@github.com:22/...)
#   - maps ssh.github.com (SSH over the HTTPS port) to github.com
#   - collapses repeated slashes and strips a leading "/" (git@host:/o/r)
#   - strips a query, a fragment, a trailing "/" and a ".git" suffix
# A value with no host (a local path, file://) keeps its path, with its
# leading "/", as the key.
oss_readiness_remote_key() {
  local url auth host path keep_lead=0
  url="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"
  url="${url%%[?#]*}"
  case "$url" in
    *://*)
      url="${url#*://}"
      auth="${url%%/*}"
      case "$url" in */*) path="${url#*/}" ;; *) path="" ;; esac
      host="${auth##*@}"
      host="${host%%:*}"
      # file:///abs/path has no host: keep it absolute, like a local path.
      [ -n "$host" ] || { path="/$path"; keep_lead=1; }
      ;;
    *:*)
      auth="${url%%:*}"
      path="${url#*:}"
      host="${auth##*@}"
      ;;
    *)
      # A local path has no host. Its leading "/" is part of the key.
      host=""
      path="$url"
      keep_lead=1
      ;;
  esac
  host="${host%.}"
  [ "$host" != "ssh.github.com" ] || host="github.com"
  path="$(printf '%s' "$path" | sed -E 's#/+#/#g; s#/$##; s#\.git$##; s#/$##')"
  [ "$keep_lead" -eq 1 ] || path="${path#/}"
  if [ -n "$host" ]; then
    printf '%s/%s\n' "$host" "$path"
  else
    printf '%s\n' "$path"
  fi
}

# Prints the owner's committed repos as lower-case "host/owner/repo" lines.
oss_readiness_owner_public_repos() {
  _oss_readiness_repo_keys "$(_oss_readiness_config_dir)/public-push-remotes.txt"
}

# Succeeds when "$1" (a "host/owner/repo" key) is one of the owner's public
# repos. Only the owner can push there, so a push or post to one comes
# from the owner's machine.
oss_readiness_is_owner_public() {
  local key
  key="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"
  [ -n "$key" ] || return 1
  # Check committed entries independently so a broken fixture cannot hide one.
  oss_readiness_owner_public_repos | grep -xF -- "$key" >/dev/null && return 0
  [ -n "${BATS_TEST_FILENAME:-}" ] && [ -n "${DOTFILES_PUBLIC_PUSH_ALLOWLIST:-}" ] || return 1
  _oss_readiness_repo_keys "$DOTFILES_PUBLIC_PUSH_ALLOWLIST" | grep -xF -- "$key" >/dev/null
}

# Prints the lowest private pattern file version that a push or post to an
# owner's public repo accepts (config/oss-readiness-min-version).
oss_readiness_min_version() {
  local v
  v="$(tr -cd '0-9' 2>/dev/null < "$(_oss_readiness_config_dir)/oss-readiness-min-version" || true)"
  printf '%s\n' "${v:-1}"
}

# Runs a grep with pattern "$1" on a pipe, never on a command line,
# where every process list would show it. The command names it with
# "-f /dev/fd/3". Returns 2 for an empty or multi-line pattern, so the caller
# fails closed: -f reads each line as its own pattern.
oss_readiness_with_pattern() {
  local pattern="$1"
  shift
  case "$pattern" in "" | *$'\n'*) return 2 ;; esac
  "$@" 3< <(printf '%s\n' "$pattern")
}

# Empty input gives grep nothing to match. A valid expression returns 1.
# Some matchers include the expression in their diagnostics.
oss_readiness_check_private_patterns() {
  local pattern
  for pattern in "$OSS_READINESS_INTERNAL_PATTERN" "$OSS_READINESS_PRIVATE_EMAIL_PATTERN"; do
    [ -n "$pattern" ] || continue
    oss_readiness_with_pattern "$pattern" grep -E -f /dev/fd/3 </dev/null >/dev/null 2>&1 || [ "$?" -eq 1 ] || {
      echo "the private pattern does not compile"
      return 1
    }
  done
  return 0
}

# Require a private reference pattern and a current version from the file.
# Owner-public writes also pass --require-email. Print a reason if the
# selected file cannot supply the required patterns.
oss_readiness_check_private_env() {
  local min have
  min="$(oss_readiness_min_version)"
  if [ -z "${OSS_READINESS_INTERNAL_PATTERN:-}" ]; then
    echo "the private pattern file (~/.config/oss-readiness/oss-readiness.env) is missing or has no OSS_READINESS_INTERNAL_PATTERN"
    return 1
  fi
  have="${OSS_READINESS_PATTERN_VERSION:-0}"
  case "$have" in '' | *[!0-9]*) have=0 ;; esac
  if [ "$have" -lt "$min" ]; then
    echo "the private pattern file is version $have, and this dotfiles needs version $min or later; copy the current ~/.config/oss-readiness/ from the machine that has it"
    return 1
  fi
  if [ "${1:-}" = --require-email ] && [ "${_oss_readiness_file_has_email_pattern:-0}" != 1 ]; then
    echo "the private pattern file (~/.config/oss-readiness/oss-readiness.env) has no OSS_READINESS_PRIVATE_EMAIL_PATTERN"
    return 1
  fi
  oss_readiness_check_private_patterns
}

# Prints one extended regex for the path globs in .oss-readiness-allow at
# revision "$2" of repo "$1" (one glob per line, # comments). Only globs
# under tests/ without ** can exempt paths from the generic marker scan.
# Prints nothing when the file is missing or empty.
oss_readiness_allow_regex() {
  git -C "$1" show "$2:.oss-readiness-allow" 2>/dev/null |
    sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$' |
    awk '/^tests\/.+/ && !/\*\*/ {
      g = $0; r = ""
      for (i = 1; i <= length(g); i++) {
        c = substr(g, i, 1)
        if (c == "*") r = r "[^/]*"
        else if (c == "?") r = r "[^/]"
        else if (index(".+()|[]{}^$\\", c)) r = r "\\" c
        else r = r c
      }
      out = out (out == "" ? "" : "|") "^" r "$"
    } END { if (out != "") print out }'
}

# Extract candidates from public text, including quoted local parts.
# Only oss_readiness_email_is_safe decides whether an address is private.
OSS_READINESS_EMAIL_RE='([A-Za-z0-9._%+-]+|"([^"\\]|\\.)*")@[A-Za-z0-9.-]+[.][A-Za-z]+'

oss_readiness_mailmap_is_safe() {
  local emails
  emails="$(LC_ALL=C grep -aoE "$OSS_READINESS_EMAIL_RE")" || {
    [ "$?" -eq 1 ] && return 0
    return 2
  }
  oss_readiness_email_is_safe "$emails"
}

# Return 1 for a private email and 2 if the matcher failed.
oss_readiness_email_is_safe() {
  local email="$1"
  [ -n "${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}" ] || return 0
  if oss_readiness_with_pattern "$OSS_READINESS_PRIVATE_EMAIL_PATTERN" grep -iE -f /dev/fd/3 <<< "$email" >/dev/null 2>&1; then
    return 1
  else
    [ "$?" -eq 1 ] || return 2
  fi
}

oss_readiness_scan_internal_refs() {
  local hit=1 file status
  [ -n "${OSS_READINESS_INTERNAL_PATTERN:-}" ] || return 1
  for file in "$@"; do
    [ -f "$file" ] || continue
    status=0
    oss_readiness_with_pattern "$OSS_READINESS_INTERNAL_PATTERN" grep -lIiE -f /dev/fd/3 -- "$file" 2>/dev/null || status=$?
    [ "$status" -le 1 ] || return 2
    [ "$status" -ne 0 ] || hit=0
  done
  return "$hit"
}

# Succeeds when the secret scan skips path "$1": a listed fixture, where a
# fake token is the point. Any other test file must carry the inline
# `# dotfiles-secret-allowlist: <reason>` comment on the line. The path may be
# absolute or relative to the repo root.
oss_readiness_secret_path_skipped() {
  case "/$1" in
    */home/zshenv.secrets.example) return 0 ;;
    *.example) return 0 ;;
    */tests/*fixture*) return 0 ;;
    */tests/audit.bats) return 0 ;;
    */tests/module-security.bats) return 0 ;;
    */src/core/secret-detector.test.ts) return 0 ;;
    */src/core/telemetry.test.ts) return 0 ;;
    */src/lint.test.ts) return 0 ;;
    */src/mcp/env-vars.test.ts) return 0 ;;
    */src/mcp/mcp-wizard.test.ts) return 0 ;;
    */src/sync/mcp-sync-pure.test.ts) return 0 ;;
    */src/sync/mcp-sync.test.ts) return 0 ;;
  esac
  return 1
}

# Count the lines of the files in a Git tree that match the private pattern,
# as "grep -aiE" reads them. Returns 2 when the tree or a file cannot be read,
# or the matcher fails. The body is a subshell, so its traps stay in it and
# remove the work folder also after a signal.
oss_readiness_count_tree_refs() (
  ref="$1" total=0
  work="$(mktemp -d "${TMPDIR:-/tmp}/oss-readiness-count.XXXXXX")" || exit 2
  trap 'rm -rf "$work"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  git ls-tree -r -z --full-tree "$ref" > "$work/tree" 2>/dev/null || exit 2
  while IFS= read -r -d '' meta; do
    meta="${meta%%$'\t'*}"
    [[ "$meta" == *" blob "* ]] || continue
    git cat-file blob "${meta##* }" > "$work/blob" 2>/dev/null || exit 2
    status=0
    count="$(oss_readiness_with_pattern "$OSS_READINESS_INTERNAL_PATTERN" \
      grep -aicE -f /dev/fd/3 < "$work/blob" 2>/dev/null)" || status=$?
    [ "$status" -le 1 ] || exit 2
    total=$((total + count))
  done < "$work/tree"
  printf '%s\n' "$total"
)

# Read the complete matcher output, ignoring allowlisted lines. Return 2 if
# either process fails. Only the result flag leaves the pipeline.
_oss_readiness_secret_match() {
  local match flags="${2:--nIE}"
  match="$(
    grep "$flags" -f /dev/fd/3 -- "$1" 2>/dev/null |
      LC_ALL=C awk '!index($0, "# dotfiles-secret-allowlist:") { found=1 } END { print found+0 }' 2>/dev/null
    scan_status=("${PIPESTATUS[@]}")
    [ "${scan_status[0]}" -le 1 ] && [ "${scan_status[1]}" -eq 0 ]
  )" || return 2
  [ "$match" = 1 ]
}

# Prints the file label and the public secret rule that matched, never the
# matching text. Returns 0 for a hit, 1 for a clean scan, or 2 on error.
_oss_readiness_secret_hit() {
  local content="$1" label="$2" pattern
  [[ "$label" != *@* ]] || label='[path omitted]'
  # A name with control characters is printed quoted, never raw.
  [[ "$label" != *[[:cntrl:]]* ]] || printf -v label '%q' "$label"
  _oss_readiness_secret_match "$content" \
    3< <(printf '%s\n' "${OSS_READINESS_SECRET_PATTERNS[@]}") || return "$?"
  for pattern in "${OSS_READINESS_SECRET_PATTERNS[@]}"; do
    if oss_readiness_with_pattern "$pattern" _oss_readiness_secret_match "$content"; then
      printf '%s: matches /%s/\n' "$label" "$pattern"
      return 0
    elif [ "$?" -ne 1 ]; then
      return 2
    fi
  done
  return 2
}

# Scans files as they are on disk. Returns 0 for a hit, 1 for a clean scan,
# or 2 if any file could not be scanned.
oss_readiness_scan_secrets() {
  local hit=1 file
  for file in "$@"; do
    [ -f "$file" ] || continue
    oss_readiness_secret_path_skipped "$file" && continue
    if _oss_readiness_secret_hit "$file" "$file"; then
      hit=0
    elif [ "$?" -ne 1 ]; then
      return 2
    fi
  done
  return "$hit"
}

# Writes the lines of file "$2" that no blob "$3"... of repo "$1" holds. One
# Git call reads each distinct blob once. Returns 2 when a blob cannot be read.
oss_readiness_lines_not_in() {
  # The table below needs bash 4. An older shell must never read as clean.
  [ "${BASH_VERSINFO[0]}" -ge 4 ] || return 2
  local repo="$1" content="$2" sha known status=0
  local -a ids=()
  local -A seen=()
  shift 2
  for sha in "$@"; do
    [ -n "${seen[$sha]:-}" ] || ids+=("$sha")
    seen[$sha]=1
  done
  known="$(mktemp "${TMPDIR:-/tmp}/oss-readiness-known.XXXXXX")" || return 2
  if [ "${#ids[@]}" -gt 0 ]; then
    # No input line has a "rest", so the line before each blob is empty.
    printf '%s\n' "${ids[@]}" | git -C "$repo" cat-file --batch='%(rest)' > "$known" 2>/dev/null ||
      { rm -f "$known"; return 2; }
    # A blob that is not there does not fail the call. It prints "<id> missing".
    LC_ALL=C grep -q -a -x -F -f <(printf '%s missing\n' "${ids[@]}") -- "$known" || status=$?
    [ "$status" -eq 1 ] || { rm -f "$known"; return 2; }
    status=0
  fi
  LC_ALL=C grep -a -v -x -F -f "$known" -- "$content" || status=$?
  rm -f "$known"
  [ "$status" -le 1 ] || return 2
}

# Writes the lines of file "$3" that no revision "$4"... holds in path "$2"
# of repo "$1". One Git call looks up all revisions, so the cost does not grow
# with the destination's branches (#1586). Returns 2 when a revision cannot be
# read.
oss_readiness_new_lines() {
  local repo="$1" path="$2" content="$3" rev out tree entry
  local -a blobs=()
  shift 3
  # Treat unusual path names as new lines.
  if [[ "$path" == *$'\n'* || "$path" == *$'\r'* || "$path" =~ -g[0-9a-fA-F]{4,} ]]; then
    cat -- "$content" || return 2
    return 0
  fi
  # Two answers for each revision: its tree, to prove that it can be read, and
  # the entry at the path, which is "<name> missing" when there is none.
  out="$(for rev in "$@"; do printf '%s^{tree}\n%s:%s\n' "$rev" "$rev" "$path"; done |
    git -C "$repo" cat-file --batch-check 2>/dev/null)" || return 2
  while IFS= read -r tree && IFS= read -r entry; do
    [[ "$tree" =~ ^[0-9a-f]+\ tree\ [0-9]+$ ]] || return 2
    [[ ! "$entry" =~ ^([0-9a-f]+)\ blob\ [0-9]+$ ]] || blobs+=("${BASH_REMATCH[1]}")
  done <<< "$out"
  oss_readiness_lines_not_in "$repo" "$content" "${blobs[@]}"
}

# Plans the scan of merge "$2" in repo "$1" into file "$3": one record for each
# path to read, as five NUL-terminated fields: path, mode and blob id at the
# merge, 1 when a known parent has an entry of that name, and the blob ids the
# known parents hold there. A file that already exists is this merge's plan.
# Every parent is known by default. With OSS_READINESS_SCAN_LIST set (a file of
# the commit ids this run scans), a parent is known only when that list holds it
# or a commit in OSS_READINESS_TRUSTED_TIPS reaches it. A path is read when it
# differs from every known parent, or with none known, from any parent: one
# diff-tree for each of those parents, so the cost does not grow with the files.
# Returns 2 when git failed.
oss_readiness_merge_plan() {
  local repo="$1" commit="$2" out="$3" row parent unreached path meta old_mode new_mode old_sha new_sha kind dir known status every=""
  local -a parents=() tips=() known_parents=() refs=() order=() gone=()
  local -A hits=() modes=() shas=() held=() bases=() folders=()
  [ ! -f "$out" ] || return 0
  row="$(git -C "$repo" rev-list --parents -n 1 "$commit" 2>/dev/null)" || return 2
  read -r -a parents <<< "$row"
  parents=("${parents[@]:1}")
  read -r -a tips <<< "${OSS_READINESS_TRUSTED_TIPS:-}"
  for parent in "${parents[@]}"; do
    known=1
    if [ -n "${OSS_READINESS_SCAN_LIST:-}" ]; then
      status=0
      grep -qxF -- "$parent" "$OSS_READINESS_SCAN_LIST" || status=$?
      [ "$status" -le 1 ] || return 2
      [ "$status" -eq 0 ] || known=0
      if [ "$known" -eq 0 ] && [ "${#tips[@]}" -gt 0 ]; then
        # One call for all tips (#1584). It prints nothing when a tip reaches
        # the parent, and fails when a tip cannot be read. Each "^" must be on
        # stdin: a --not on the command line does not apply there. Git walks by
        # commit date: wrong dates can only make the scan look at more commits,
        # never at fewer.
        status=0
        unreached="$(printf '^%s\n' "${tips[@]}" |
          git -C "$repo" rev-list --max-count=1 "$parent" --stdin 2>/dev/null)" || status=$?
        [ "$status" -eq 0 ] || return 2
        [ -n "$unreached" ] || known=1
      fi
    fi
    [ "$known" -eq 0 ] || known_parents+=("$parent")
  done
  refs=("${known_parents[@]}")
  [ "${#refs[@]}" -gt 0 ] || refs=("${parents[@]}")
  for parent in "${refs[@]}"; do
    every+=x
    git -C "$repo" diff-tree -r --no-commit-id --no-abbrev -z "$parent" "$commit" > "$out.raw" 2>/dev/null || return 2
    # -z record pairs: ":<old mode> <new mode> <old sha> <new sha> <status>", then the path.
    while IFS= read -r -d '' meta; do
      IFS= read -r -d '' path || return 2
      read -r old_mode new_mode old_sha new_sha kind <<< "${meta#:}"
      if [ "$kind" = D ]; then
        # The merge deleted it. Each folder above it is a name the parent has,
        # which counts when the merge puts a file in its place.
        dir="$path"
        while [[ "$dir" == */* ]]; do
          dir="${dir%/*}"
          [ "${#known_parents[@]}" -eq 0 ] || held[$dir]=1
        done
        [ "${#known_parents[@]}" -gt 0 ] || gone+=("$path")
        continue
      fi
      dir="$path"
      while [ "${#known_parents[@]}" -eq 0 ] && [[ "$dir" == */* ]]; do
        dir="${dir%/*}"
        folders[$dir]=1
      done
      if [ -z "${modes[$path]:-}" ]; then
        order+=("$path")
        modes[$path]="$new_mode"
        shas[$path]="$new_sha"
      fi
      hits[$path]+=x
      [ "${#known_parents[@]}" -gt 0 ] || continue
      [ "$kind" = A ] || held[$path]=1
      case "$old_mode" in 100* | 120000) bases[$path]+=" $old_sha" ;; esac
    done < "$out.raw"
  done
  # With no known parent, a file that the merge turns into a folder is a name
  # to read too.
  for path in "${gone[@]}"; do
    [ -n "${folders[$path]:-}" ] && [ -z "${modes[$path]:-}" ] || continue
    order+=("$path")
    modes[$path]=040000
  done
  : > "$out.new" || return 2
  for path in "${order[@]}"; do
    [ "${#known_parents[@]}" -eq 0 ] || [ "${hits[$path]}" = "$every" ] || continue
    printf '%s\0%s\0%s\0%s\0%s\0' \
      "$path" "${modes[$path]}" "${shas[$path]:-}" "${held[$path]:-0}" "${bases[$path]:-}" >> "$out.new" || return 2
  done
  rm -f "$out.raw"
  mv "$out.new" "$out" || return 2
}

# Writes to file "$2" the lines of blob "$3" in repo "$1" that no blob in the
# space-separated list "$4" holds. A file that already exists is kept, so the
# scans of one push read each blob once. Returns 2 when git failed.
oss_readiness_merge_new() {
  local repo="$1" out="$2" sha="$3"
  local -a blobs=()
  [ ! -f "$out" ] || return 0
  read -r -a blobs <<< "$4"
  git -C "$repo" cat-file blob "$sha" > "$out.blob" 2>/dev/null || return 2
  oss_readiness_lines_not_in "$repo" "$out.blob" "${blobs[@]}" > "$out.new" || return 2
  rm -f "$out.blob"
  mv "$out.new" "$out" || return 2
}

# Prints what commit "$2" of repo "$1" adds: "+++ b/<path>" and "+<line>"
# rows, or the file names it adds when "$3" is "names". The "pictures"
# caller also needs the merge result blob id. A merge adds only what
# none of its known parents holds (oss_readiness_merge_plan).
# Returns 2 when git failed.
oss_readiness_commit_adds() {
  local repo="$1" commit="$2" want="${3:-lines}" row path tmp plan mode sha held bases i=0 status=0
  local -a parents=()
  row="$(git -C "$repo" rev-list --parents -n 1 "$commit" 2>/dev/null)" || return 2
  read -r -a parents <<< "$row"
  parents=("${parents[@]:1}")
  if [ "${#parents[@]}" -lt 2 ]; then
    if [ "$want" = "names" ]; then
      git -C "$repo" -c core.quotePath=false show --root --format= --name-only --diff-filter=ACR "$commit" 2>/dev/null || return 2
    else
      git -C "$repo" -c core.quotePath=false show --root --format= --no-color --no-ext-diff --no-textconv --text \
        --full-index --unified=0 --src-prefix=a/ --dst-prefix=b/ "$commit" 2>/dev/null || return 2
    fi
    return 0
  fi
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/oss-readiness-merge.XXXXXX")" || return 2
  # pre-push keeps plans in OSS_READINESS_PLAN_DIR, so its scans share them.
  plan="${OSS_READINESS_PLAN_DIR:-$tmp}/$commit"
  oss_readiness_merge_plan "$repo" "$commit" "$plan" || status=2
  while [ "$status" -eq 0 ] &&
    IFS= read -r -d '' path && IFS= read -r -d '' mode && IFS= read -r -d '' sha &&
    IFS= read -r -d '' held && IFS= read -r -d '' bases; do
    i=$((i + 1))
    if [ "$want" = "names" ]; then
      [ "$held" -eq 1 ] || printf '%s\n' "$path"
      continue
    fi
    case "$mode" in 100* | 120000) ;; *) continue ;; esac # no file content
    oss_readiness_merge_new "$repo" "$plan.$i" "$sha" "$bases" || { status=2; break; }
    # Use the same file and hunk boundaries as the regular commit diff.
    printf 'diff --git\n'
    if [ "$want" = pictures ]; then
      # Names have a separate stream. A newline in a name must never
      # introduce another index header into the picture stream.
      printf 'index 0..%s\n' "$sha"
    else
      printf '+++ b/%s\n' "$path"
    fi
    printf '@@\n'
    LC_ALL=C sed 's/^/+/' "$plan.$i" || status=2
  done < "$plan"
  rm -rf "$tmp"
  return "$status"
}

# Prints the parents of the merge in progress that a remote-tracking ref
# holds, one per line. Prints nothing outside a merge. Returns 2 when git
# failed or a parent cannot be read.
oss_readiness_public_merge_parents() {
  local merge_head parent refs
  local -a parents=()
  merge_head="$(git rev-parse --git-path MERGE_HEAD)" || return 2
  [ -f "$merge_head" ] || return 0
  mapfile -t parents < "$merge_head" || return 2
  for parent in HEAD "${parents[@]}"; do
    git cat-file -e "$parent^{commit}" 2>/dev/null || return 2
    refs="$(git for-each-ref --count=1 --format=x --contains "$parent" refs/remotes/)" || return 2
    [ -z "$refs" ] || printf '%s\n' "$parent"
  done
}

# Prints the commits under HEAD whose text is public: HEAD when a
# remote-tracking ref holds it, else the newest commits under it that one
# holds. Prints nothing when there are none. Returns 2 when git failed.
oss_readiness_public_head() {
  local refs boundary
  git rev-parse --quiet --verify 'HEAD^{commit}' >/dev/null || return 0
  refs="$(git for-each-ref --count=1 --format=x --contains HEAD refs/remotes/)" || return 2
  if [ -n "$refs" ]; then
    git rev-parse HEAD || return 2
    return 0
  fi
  boundary="$(git rev-list --boundary HEAD --not --remotes)" || return 2
  sed -n 's/^-//p' <<< "$boundary"
}

# Scans the STAGED copy of each path, not the working tree: a token that was
# staged and then removed from the file still goes into the commit. Run it
# inside the repo. A line that the same file holds in a public commit, under
# HEAD or at a merge parent, is public already, so it is not a hit.
# Returns 0 on a hit, 1 when clean, and 2 on a read or matcher error.
oss_readiness_scan_secrets_index() {
  local hit=1 file tmp public head match_status
  local -a parents=()
  public="$(oss_readiness_public_merge_parents)" || return 2
  head="$(oss_readiness_public_head)" || return 2
  public="$(printf '%s\n%s\n' "$head" "$public" | sed '/^$/d; /^HEAD$/d')" || return 2
  [ -z "$public" ] || mapfile -t parents <<< "$public"
  tmp="$(mktemp "${TMPDIR:-/tmp}/oss-readiness-index.XXXXXX")" || return 2
  for file in "$@"; do
    oss_readiness_secret_path_skipped "$file" && continue
    # A submodule entry is a commit, not a blob; there is nothing to read.
    [ "$(git cat-file -t ":$file" 2>/dev/null)" = "blob" ] || continue
    git cat-file blob ":$file" > "$tmp" 2>/dev/null || { rm -f "$tmp" "$tmp.new"; return 2; }
    match_status=0
    _oss_readiness_secret_hit "$tmp" "$file" >/dev/null || match_status=$?
    case "$match_status" in
      0) ;;
      1) continue ;;
      *) rm -f "$tmp" "$tmp.new"; return 2 ;;
    esac
    if [ "${#parents[@]}" -gt 0 ]; then
      oss_readiness_new_lines . "$file" "$tmp" "${parents[@]}" > "$tmp.new" || { rm -f "$tmp" "$tmp.new"; return 2; }
      mv "$tmp.new" "$tmp"
    fi
    if _oss_readiness_secret_hit "$tmp" "$file"; then
      hit=0
    elif [ "$?" -ne 1 ]; then
      rm -f "$tmp" "$tmp.new"
      return 2
    fi
  done
  rm -f "$tmp"
  return "$hit"
}

# The fast pass over a push (#1596). One stream holds what all plain commits
# add. Only when that stream matches, or for a merge, do the scans read commits
# one by one. A stream must hold every line that the commit-by-commit code
# reads; more lines only cost the slow pass.

# Splits the commit ids in file "$2" of repo "$1" into "$3/plain" (one parent
# or none) and "$3/merges". Returns 2 when git failed or left a commit out.
oss_readiness_split_commits() {
  local repo="$1" commits="$2" dir="$3" id second n=0 got=0
  [ -r "$commits" ] && : > "$dir/list" && : > "$dir/plain" && : > "$dir/merges" || return 2
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    printf '%s\n' "$id" >> "$dir/list" || return 2
    n=$((n + 1))
  done < "$commits"
  [ "$n" -gt 0 ] || return 0
  git -C "$repo" rev-list --no-walk=unsorted --parents --stdin < "$dir/list" > "$dir/parents" 2>/dev/null || return 2
  while read -r id _ second; do
    if [ -n "$second" ]; then
      printf '%s\n' "$id" >> "$dir/merges" || return 2
    else
      printf '%s\n' "$id" >> "$dir/plain" || return 2
    fi
    got=$((got + 1))
  done < "$dir/parents"
  [ "$got" -eq "$n" ] || return 2
}

# Succeeds when the first word of some line of file "$2" is each id in file
# "$1". A stream that lacks one is short.
_oss_readiness_has_ids() {
  LC_ALL=C awk 'NR == FNR { need[$0] = 1; n++; next }
    ($1 in need) { delete need[$1]; n-- }
    END { exit n != 0 }' "$1" "$2" 2>/dev/null
}

# Returns 0 when repo "$1" holds every object id in file "$2"; "$3" is a work
# file. It asks without the content, so no file or message text is read as an
# answer. Returns 2 when git failed, the answer is short or an object is missing.
_oss_readiness_all_present() {
  local status=0
  git -C "$1" cat-file --batch-check='%(objectname) %(objecttype) %(objectsize)' < "$2" > "$3" 2>/dev/null || return 2
  _oss_readiness_has_ids "$2" "$3" || return 2
  LC_ALL=C grep -a -q ' missing$' "$3" || status=$?
  [ "$status" -eq 1 ] || return 2
}

# Writes the blobs with the ids in file "$2" of repo "$1" to file "$3", each
# after a line with its id. One Git call. Returns 2 when git failed or a blob
# is missing.
oss_readiness_blob_stream() {
  git -C "$1" cat-file --batch='%(objectname)' < "$2" > "$3" 2>/dev/null || return 2
  _oss_readiness_has_ids "$2" "$3" && _oss_readiness_all_present "$1" "$2" "$3.check" || return 2
}

# For the commits in "$2/plain" of repo "$1", writes their diffs to "$2/diff",
# the names they add to "$2/names", and their messages to "$2/messages", as
# stored and as Git converts them to UTF-8. Returns 2 when git failed or a
# stream is short.
oss_readiness_plain_streams() {
  local repo="$1" dir="$2"
  : > "$dir/diff" && : > "$dir/names" && : > "$dir/messages" || return 2
  # With no id on stdin, "git log" would read HEAD.
  # "--encoding": i18n.logOutputEncoding would re-encode even the "%H" lines.
  [ -s "$dir/plain" ] || return 0
  git -C "$repo" -c core.quotePath=false log --no-walk=unsorted --stdin --root --encoding=UTF-8 --format=%H -p \
    --no-color --no-ext-diff --no-textconv --text --full-index --unified=0 --src-prefix=a/ --dst-prefix=b/ \
    < "$dir/plain" > "$dir/diff" 2>/dev/null || return 2
  git -C "$repo" -c core.quotePath=false log --no-walk=unsorted --stdin --root --encoding=UTF-8 --format=%H --name-status \
    < "$dir/plain" > "$dir/status" 2>/dev/null || return 2
  LC_ALL=C awk -F '\t' '/^[ACR][0-9]*\t/ { print $NF }' "$dir/status" > "$dir/names" || return 2
  git -C "$repo" cat-file --batch < "$dir/plain" > "$dir/messages" 2>/dev/null || return 2
  git -C "$repo" log --no-walk=unsorted --stdin --encoding=UTF-8 --format='%H%n%B' \
    < "$dir/plain" > "$dir/converted" 2>/dev/null || return 2
  _oss_readiness_has_ids "$dir/plain" "$dir/diff" &&
    _oss_readiness_has_ids "$dir/plain" "$dir/status" &&
    _oss_readiness_has_ids "$dir/plain" "$dir/messages" &&
    _oss_readiness_has_ids "$dir/plain" "$dir/converted" || return 2
  _oss_readiness_all_present "$repo" "$dir/plain" "$dir/present" || return 2
  # The same header lines as "commit_message" prints them, without the prefix.
  LC_ALL=C awk '/^mergetag / { print substr($0, 10); next } /^ / { print substr($0, 2) }' \
    "$dir/messages" > "$dir/unfolded" || return 2
  cat "$dir/unfolded" "$dir/converted" >> "$dir/messages" || return 2
}

# Prints the file of commit ids that the secret scan must read one by one: "$2"
# itself, or only its merges when no file that a plain commit adds or changes
# has a token format. "$3" is a work folder. Returns 2 when git or the matcher
# failed or a stream is short.
oss_readiness_secret_candidates() {
  local repo="$1" commits="$2" dir="$3" record path mode blob status=0
  local -a blobs=()
  local -A seen=()
  oss_readiness_split_commits "$repo" "$commits" "$dir" || return 2
  if [ -s "$dir/plain" ]; then
    git -C "$repo" diff-tree --stdin -r --root --always --diff-filter=ACMR -z \
      < "$dir/plain" > "$dir/changes" 2>/dev/null || return 2
    : > "$dir/ids" || return 2
    # A commit id, then ":<old mode> <new mode> <old sha> <new sha> <status>" and a path.
    while IFS= read -r -d '' record; do
      if [[ "$record" != :* ]]; then
        printf '%s\n' "$record" >> "$dir/ids" || return 2
        continue
      fi
      IFS= read -r -d '' path || return 2
      read -r _ mode _ blob _ <<< "$record"
      case "$mode" in 160000 | 000000) continue ;; esac
      [ -z "${seen[$blob]:-}" ] || continue
      oss_readiness_secret_path_skipped "$path" && continue
      seen[$blob]=1
      blobs+=("$blob")
    done < "$dir/changes"
    _oss_readiness_has_ids "$dir/plain" "$dir/ids" || return 2
  fi
  if [ "${#blobs[@]}" -gt 0 ]; then
    printf '%s\n' "${blobs[@]}" > "$dir/blobs" || return 2
    oss_readiness_blob_stream "$repo" "$dir/blobs" "$dir/content" || return 2
    # -a, not -I: one binary file must not hide the text of the others.
    _oss_readiness_secret_match "$dir/content" -aE \
      3< <(printf '%s\n' "${OSS_READINESS_SECRET_PATTERNS[@]}") || status=$?
    [ "$status" -le 1 ] || return 2
    if [ "$status" -eq 0 ]; then
      printf '%s\n' "$commits"
      return 0
    fi
  fi
  printf '%s\n' "$dir/merges"
}

# Scans every file version that the commits in file "$2" add or change
# (one commit id per line), in repo "$1". A token that a later commit removes
# is still public after the push, so each commit counts, not only the tip.
# For a merge, only the lines that no known parent holds are read
# (oss_readiness_merge_plan).
# Prints paths and patterns, never the match. Returns 0 on a hit, 1 when
# clean, and 2 on a read or matcher error. Needs bash 4 for the dedupe table.
oss_readiness_scan_secrets_commits() {
  local repo="$1" commits="$2" hit=1 commit meta path blob mode tmp key row plan sha held bases i match_status work list
  local -a parents=() public=() todo=()
  local -A seen=()
  # What the destination already holds (pre-push sets it); empty reads all.
  read -r -a public <<< "${OSS_READINESS_TRUSTED_TIPS:-}"
  work="$(mktemp -d "${TMPDIR:-/tmp}/oss-readiness-fast.XXXXXX")" || return 2
  list="$(oss_readiness_secret_candidates "$repo" "$commits" "$work")" && mapfile -t todo < "$list" ||
    { rm -rf "$work"; return 2; }
  rm -rf "$work"
  tmp="$(mktemp "${TMPDIR:-/tmp}/oss-readiness-commit.XXXXXX")" || return 2
  for commit in "${todo[@]}"; do
    [ -n "$commit" ] || continue
    row="$(git -C "$repo" rev-list --parents -n 1 "$commit" 2>/dev/null)" || { rm -f "$tmp"; return 2; }
    read -r -a parents <<< "$row"
    if [ "${#parents[@]}" -gt 2 ]; then
      plan="${OSS_READINESS_PLAN_DIR:-}"
      plan="${plan:+$plan/$commit}"
      plan="${plan:-$tmp.plan}"
      oss_readiness_merge_plan "$repo" "$commit" "$plan" || { rm -f "$tmp"*; return 2; }
      i=0
      while IFS= read -r -d '' path && IFS= read -r -d '' mode && IFS= read -r -d '' sha &&
        IFS= read -r -d '' held && IFS= read -r -d '' bases; do
        i=$((i + 1))
        case "$mode" in 100* | 120000) ;; *) continue ;; esac # no file content
        oss_readiness_secret_path_skipped "$path" && continue
        oss_readiness_merge_new "$repo" "$plan.$i" "$sha" "$bases" || { rm -f "$tmp"*; return 2; }
        if _oss_readiness_secret_hit "$plan.$i" "$path"; then
          hit=0
        elif [ "$?" -ne 1 ]; then
          rm -f "$tmp"*
          return 2
        fi
      done < "$plan"
      rm -f "$tmp"*
      continue
    fi
    # -z record pairs: ":<old mode> <new mode> <old sha> <new sha> <status>", then the path.
    while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
      read -r _ mode _ blob _ <<< "$meta"
      case "$mode" in 160000 | 000000) continue ;; esac
      key="$blob $path"
      [ -z "${seen[$key]:-}" ] || continue
      seen[$key]=1
      oss_readiness_secret_path_skipped "$path" && continue
      git -C "$repo" cat-file blob "$blob" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 2; }
      match_status=0
      _oss_readiness_secret_hit "$tmp" "$path" >/dev/null || match_status=$?
      case "$match_status" in
        0) ;;
        1) continue ;;
        *) rm -f "$tmp" "$tmp.new"; return 2 ;;
      esac
      # A line that the same file holds on the destination is public already.
      if [ "${#public[@]}" -gt 0 ]; then
        oss_readiness_new_lines "$repo" "$path" "$tmp" "${public[@]}" > "$tmp.new" || { rm -f "$tmp"*; return 2; }
        mv "$tmp.new" "$tmp" || return 2
      fi
      if _oss_readiness_secret_hit "$tmp" "$path"; then
        hit=0
      elif [ "$?" -ne 1 ]; then
        rm -f "$tmp" "$tmp.new"
        return 2
      fi
    done < <(git -C "$repo" diff-tree -r -m --root --no-commit-id --diff-filter=ACMR -z "$commit" 2>/dev/null)
  done
  rm -f "$tmp"
  return "$hit"
}
