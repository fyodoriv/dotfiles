#!/bin/bash
# Blocks local test runs inside a dotfiles checkout. Tests run on hosted CI
# only (owner decision 2026-11-16: "Lint local, tests on CI").
# Receives Claude Code PreToolUse tool input as JSON on stdin.
# Blocked there: bats, bin/bats-affected, make check, make test*, make e2e,
# also when started by xargs, find -exec, npx, bunx, npm exec or eval.
# Allowed: make lint*, shellcheck, rg bats, and any command outside a dotfiles
# checkout. A checkout is a folder (or a parent of it) that holds both
# agent-hooks/require-heavy-run.sh and bin/dotfiles-doctor.
# DOTFILES_ALLOW_LOCAL_TESTS=1 turns the hook off. It works only when exported
# before Claude Code or Codex starts. Setting it inside an agent command has no
# effect: the hook reads its own environment, not the command text.

set -euo pipefail

[ "${DOTFILES_ALLOW_LOCAL_TESTS:-}" = 1 ] && exit 0

# bash-hooks.sh has read the input already.
input="${_dotfiles_hook_input-$(cat)}"
command="${_dotfiles_hook_command-$(printf '%s' "$input" \
  | /usr/bin/plutil -extract tool_input.command raw -o - -- - 2>/dev/null || true)}"
[ -n "$command" ] || exit 0

# Keep escapes and quotes between letters. The old star globs retried
# every combination of partial names in a long note. Each negated class
# stops at the first possible next letter, even across newlines.
runner_letters='^([^b]*b[^a]*a[^t]*t[^s]*s|[^m]*m[^a]*a[^k]*k[^e]*e)'
[[ "$command" =~ $runner_letters ]] || exit 0

# Load the shared PATH setup only past the fast exit: the steps above use
# absolute paths, and the bootstrap doubles the hook's time.
_hook_dir="${_dotfiles_hook_dir:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)}"
# shellcheck source=refuse.sh
source "$_hook_dir/refuse.sh" || exit 2
# shellcheck source=bootstrap-endpoint-path.sh
source "$_hook_dir/bootstrap-endpoint-path.sh"

cwd="${_dotfiles_hook_cwd-$(printf '%s' "$input" \
  | /usr/bin/plutil -extract cwd raw -o - -- - 2>/dev/null || true)}"
[ -n "$cwd" ] || cwd="$PWD"

# shellcheck source=test-command.sh
source "$_hook_dir/test-command.sh"

# True when dir (or a parent of it) is a dotfiles checkout.
_is_dotfiles_checkout() {
  local d="$1"
  # shellcheck disable=SC2016,SC2088  # the patterns match literal text
  case "$d" in
    "~") d="$HOME" ;;
    "~/"*) d="$HOME/${d#\~/}" ;;
    '$HOME'|'${HOME}') d="$HOME" ;;
    '$HOME/'*) d="$HOME/${d#\$HOME/}" ;;
    '${HOME}/'*) d="$HOME/${d#\$\{HOME\}/}" ;;
  esac
  case "$d" in /*) ;; *) d="$cwd/$d" ;; esac
  while [ -n "$d" ] && [ "$d" != / ]; do
    if [ -f "$d/agent-hooks/require-heavy-run.sh" ] && [ -f "$d/bin/dotfiles-doctor" ]; then
      return 0
    fi
    d="${d%/*}"
  done
  return 1
}

stripped="$(printf '%s\n' "$command" | _strip_text local)"

# Folders the command may run in: the session folder plus every `cd X`,
# `make -C X`, `git -C X`, and `--directory X` target it names.
dirs=("$cwd")
while IFS= read -r d; do
  [ -n "$d" ] && dirs+=("$d")
done < <(printf '%s\n' "$stripped" \
  | /usr/bin/perl -ne 'while (/(?:^|[;&|(]\s*|\s)(?:cd|-C|--directory|--directory=)[ \t=]+([^\s;&|()]+)/g) { print "$1\n" }')

# True when one simple command runs a test suite.
_is_test_run() {
  local -a w
  read -r -a w < <(printf '%s\n' "$1") || true
  _normalize_command local || return 1
  local tool="${w[0]##*/}" a
  case "$tool" in
    npm|pnpm)
      # `npm exec X`, `npm x X` and `pnpm dlx X` start X, like npx. Global
      # flags (and the values of the common ones) may come first.
      w=("${w[@]:1}")
      while [ "${#w[@]}" -gt 0 ] && [[ "${w[0]}" == -* ]]; do
        case "${w[0]}" in
          --prefix|-w|--workspace|-C|--dir|--filter|-F|--loglevel) w=("${w[@]:2}") ;;
          *) w=("${w[@]:1}") ;;
        esac
      done
      case "${w[0]:-}" in exec|x|dlx) _is_test_run "npx ${w[*]:1}"; return ;; esac
      return 1 ;;
    npx|bunx)
      # A launcher: skip its own flags (and their values), then judge the
      # command it starts.
      w=("${w[@]:1}")
      _skip_flags -p --package -c --call
      [ "${#w[@]}" -gt 0 ] || return 1
      _is_test_run "${w[*]}"
      return ;;
    find)
      # `find ... -exec CMD ...` starts CMD.
      local i
      for i in "${!w[@]}"; do
        case "${w[$i]}" in -exec|-execdir|-ok|-okdir)
          _is_test_run "${w[*]:$((i + 1))}" && return 0 ;;
        esac
      done
      return 1 ;;
    bats|bats-affected|bats-affected.sh)
      # A lone version or help flag runs no tests.
      case "${w[*]:1}" in --version|-v|--help|-h) return 1 ;; esac
      return 0 ;;
    make|gmake)
      for a in "${w[@]:1}"; do
        case "$a" in -n|--dry-run|--just-print|--recon) return 1 ;; esac
      done
      for a in "${w[@]:1}"; do
        case "$a" in check|test|test-*|test_*|e2e|e2e-*) return 0 ;; esac
      done
      return 1 ;;
  esac
  return 1
}

hit=""
while IFS= read -r line; do
  while IFS= read -r seg; do
    seg="${seg#"${seg%%[![:space:]]*}"}"
    [ -n "$seg" ] || continue
    if _is_test_run "$seg"; then hit="$seg"; break 2; fi
  # An empty {} is an xargs or find placeholder, not a brace group.
  done < <(printf '%s\n' "$line" | sed -E 's/\{\}/ARG/g; s/(&&|\|\||;|\||[(){}])/\n/g')
done < <(printf '%s\n' "$stripped")
[ -n "$hit" ] || exit 0

for d in "${dirs[@]}"; do
  if _is_dotfiles_checkout "$d"; then
    refuse 'dotfiles tests run on CI only, not on this Mac.
Run `make lint` (or `shellcheck <file>`) locally. Then push the branch and read CI:
  gh run list --repo fyodoriv/dotfiles --workflow CI --commit "$(git rev-parse HEAD)"
  bash ~/.claude/codeassist/hooks-scripts/lib/ci-watch-fail-fast.sh <run-id> --repo fyodoriv/dotfiles
  gh run view <run-id> --log-failed
  gh pr checks <number> --repo fyodoriv/dotfiles   (one look, before merge)
See docs/ci-setup.md ("Lint local, tests on CI").'
  fi
done
exit 0
