#!/bin/bash
# Blocks full test suites and builds that do not run through heavy-run (#357).
# Receives Claude Code PreToolUse tool input as JSON on stdin.
# Supported single-test runners stay allowed for fast iteration.
# HEAVY_RUN_HOOK=off turns the hook off.

set -euo pipefail
_hook_dir="${_dotfiles_hook_dir:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)}"
# shellcheck source=bootstrap-endpoint-path.sh
source "$_hook_dir/bootstrap-endpoint-path.sh"

[ "${HEAVY_RUN_HOOK:-on}" = off ] && exit 0

# bash-hooks.sh has read the input already.
input="${_dotfiles_hook_input-$(cat)}"
command="${_dotfiles_hook_command-$(printf '%s' "$input" \
  | /usr/bin/plutil -extract tool_input.command raw -o - -- - 2>/dev/null || true)}"
[ -n "$command" ] || exit 0

# This exact search disables rg configuration and ends option parsing before
# reading the resolved runner file. All other substitutions keep the guard.
_read_only_runner_search=$'^[ \t]*(command[ \t]+-v[ \t]+bats[ \t]*&&[ \t]*)?rg[ \t]+--no-config[ \t]+(-(n|l)[ \t]+)?--[ \t]+\047[A-Za-z0-9_.-]+\047[ \t]+"\\$\\(command[ \t]+-v[ \t]+bats\\)"[ \t]*$'
if [[ "$command" != *$'\n'* && "$command" =~ $_read_only_runner_search ]]; then
  exit 0
fi

# True when the arguments pick one test: a filter (-g, --grep, -t,
# --testNamePattern) with a real value, or an explicit spec path. "." , ".*",
# a folder ("tests/"), and the value of any other flag (--config, --output
# out/res, --outputFile a/b.xml) do not count.
_one_test_args() {
  local a v
  while [ $# -gt 0 ]; do
    a="$1"; shift
    case "$a" in
      -g|--grep|-t|--testNamePattern)
        v="${1:-}"
        case "$v" in ""|-*|.|".*") ;; *) return 0 ;; esac
        case "$v" in -*) ;; *) shift || true ;; esac ;;
      -g=*|--grep=*|-t=*|--testNamePattern=*)
        v="${a#*=}"
        case "$v" in ""|.|".*") ;; *) return 0 ;; esac ;;
      --|--headed|--ui|--debug|--list|--quiet|--forbid-only|--fully-parallel|--last-failed|--no-deps|--pass-with-no-tests|--update-snapshots|--coverage|--watch|--run) ;;
      --*=*) ;;
      -c|--*) case "${1:-}" in ""|-*) ;; *) shift ;; esac ;;
      -*|run|test|.|..|./|*/) ;;
      */*|*.*) return 0 ;;
    esac
  done
  return 1
}

# True when pytest arguments run in parallel (-n N, N > 0) or name no test
# file and no -k filter (the whole suite or a folder).
_pytest_heavy() {
  local a kfilter=0 files=0 folders=0 after_long=0 prev_long
  while [ $# -gt 0 ]; do
    a="$1"; shift
    prev_long=$after_long; after_long=0
    case "$a" in --*=*) ;; --*) after_long=1 ;; esac
    case "$a" in
      # Info and collect-only forms run no tests.
      --version|-V|--help|-h|--collect-only|--co|--fixtures|--markers) return 1 ;;
      -n|--numprocesses)
        case "${1:-}" in 0) shift ;; *) return 0 ;; esac ;;
      -n0|--numprocesses=0) ;;
      -n*|--numprocesses=*) return 0 ;;
      # An empty -k value vanishes with its quotes: the next flag is not a filter.
      -k) case "${1:-}" in ""|-*|*/*) ;; *) kfilter=1; shift ;; esac ;;
      -k*) kfilter=1 ;;
      -m|-p|-c|-o|-W|-r|--rootdir|--basetemp|--deselect|--ignore|--ignore-glob|--maxfail|--confcutdir|--junitxml|--durations|--log-level|--timeout|--cov|--cov-report|--tb|--import-mode)
        shift || true; after_long=0 ;;
      # A redirection and its target are not test paths.
      '>'|'>>'|'<'|[0-9]'>'|[0-9]'>>'|'&>') shift || true ;;
      *'>'*|*'<'*) ;;
      -*) ;;
      *.py|*.py::*) files=$((files + 1)) ;;
      # A path-like word is a folder. Another word right after a long flag
      # is its value (--count 3); elsewhere it is a folder (Q: any other
      # quoted word, see _strip_text).
      */*|.|..) folders=$((folders + 1)) ;;
      *) [ "$prev_long" -eq 1 ] || folders=$((folders + 1)) ;;
    esac
  done
  [ "$kfilter" -eq 1 ] && return 1
  [ "$files" -gt 0 ] && [ "$folders" -eq 0 ] && return 1
  return 0
}

# True when the script name is a test or build script.
_heavy_script() {
  case "$1" in test|test:*|test-*|t|build|verify|e2e|e2e:*|e2e-*|ui|ui:*|ui-*) return 0 ;; esac
  return 1
}

# True when the words after an exec-style runner start a Playwright test run.
_playwright_test_run() {
  [ "${1%%@*}" = playwright ] && [ "${2:-}" = test ]
}

# shellcheck source=test-command.sh
source "$_hook_dir/test-command.sh"

# True when one simple command (no && ; |) is a heavy run.
_is_heavy() {
  local -a w
  read -r -a w <<< "$1" || true
  _normalize_command queue "$_lookup_ok" || return 1
  # uv run / uvx / python -m pytest / bash <script>.sh run the program after them.
  case "${w[0]}" in
    uv|uvx)
      if [ "${w[0]}" = uvx ]; then w=("${w[@]:1}")
      elif [ "${w[1]:-}" = run ]; then w=("${w[@]:2}")
      elif [ "${w[1]:-}" = tool ] && [ "${w[2]:-}" = run ]; then w=("${w[@]:3}")
      else return 1; fi
      _skip_flags --with --with-editable --with-requirements --from --project --directory -p --python \
        --package --extra --no-extra --group --no-group --only-group --env-file --index \
        --default-index --index-url --extra-index-url -f --find-links --python-platform --config-file
      [ "${#w[@]}" -gt 0 ] || return 1
      _is_heavy "${w[*]}" && return 0
      return 1 ;;
    python|python[0-9]*)
      w=("${w[@]:1}")
      while [ "${#w[@]}" -gt 0 ]; do
        case "${w[0]}" in
          -m|-[A-Za-z]*m) w=("${w[@]:1}"); break ;;
          -m*) w[0]="${w[0]#-m}"; break ;;
          -X|-W) w=("${w[@]:2}") ;;
          -c) return 1 ;;
          -*) w=("${w[@]:1}") ;;
          *) return 1 ;;
        esac
      done
      [ "${w[0]:-}" = pytest ] || return 1 ;;
    bash|sh|zsh|source|.)
      w=("${w[@]:1}")
      # -n reads the script for syntax and runs nothing.
      for a in ${w[@]+"${w[@]}"}; do
        [[ "$a" == -* ]] || break
        [[ "$a" =~ ^-[a-zA-Z]*n[a-zA-Z]*$ ]] && return 1
      done
      _skip_flags -o -O --rcfile --init-file
      [ "${#w[@]}" -gt 0 ] && [[ "${w[0]}" == *.sh ]] || return 1
      w[0]="${w[0]##*/}" ;;
  esac
  case "${w[0]}" in npx|bunx) w=("${w[@]:1}"); _skip_flags -p --package -c --call ;; esac
  [ "${#w[@]}" -gt 0 ] || return 1
  local tool="${w[0]##*/}" a
  # npx -y playwright@1 test: a version suffix names the same tool.
  case "$tool" in @*) ;; *) tool="${tool%%@*}" ;; esac
  local -a rest=() raw=("${w[@]:1}")
  local i=0
  # Drop workspace selectors (and their value) so `pnpm --filter web e2e` reads as `pnpm e2e`.
  while [ "$i" -lt "${#raw[@]}" ]; do
    if [ "$tool" = yarn ] && [ "$i" -eq 0 ] && [ "${raw[$i]}" = workspace ]; then
      i=$((i + 2)); continue
    fi
    case "${raw[$i]}" in
      --filter|-F|--workspace|-w|--prefix|-C) i=$((i + 2)); continue ;;
    esac
    rest+=("${raw[$i]}"); i=$((i + 1))
  done
  case "$tool" in
    # Project gate scripts (2026-11-15 freeze). batch-gate.sh queues itself.
    check.sh|e2e.sh)
      case "${raw[0]:-}" in inputs|--help|-h) return 1 ;; esac
      return 0 ;;
    public-readiness.sh)
      for a in ${raw[@]+"${raw[@]}"}; do [ "$a" = --first-run ] && return 0; done
      return 1 ;;
    pytest|py.test)
      _pytest_heavy ${raw[@]+"${raw[@]}"} && return 0
      return 1 ;;
    cargo)
      rest=(${raw[@]+"${raw[@]}"})
      # Toolchain selection does not make compilation a light command.
      case "${rest[0]:-}" in
        +stable) rest=("${rest[@]:1}") ;;
        +*) return 0 ;;
      esac
      case "${rest[*]-}" in
        --version|-V|--help|help|"help build"|"build --help"|"test --help"|"metadata --no-deps --format-version 1"|"locate-project --message-format plain") return 1 ;;
      esac
      # Unknown subcommands, variable arguments and response files stay refused.
      return 0 ;;
    rustc)
      rest=(${raw[@]+"${raw[@]}"})
      case "${rest[*]-}" in --version|-V|--help|"--print sysroot") return 1 ;; esac
      return 0 ;;
    npm|yarn|pnpm|bun|turbo)
      # npm exec / pnpm exec / pnpm dlx / bun x / yarn playwright test; turbo run <script>
      case "${rest[0]:-}" in
        exec|dlx|x)
          # Drop flags (-y, --yes, -p pkg, --) between exec and the program, then
          # read the program like a plain command (vitest, jest, turbo run test, ...).
          w=("${rest[@]:1}"); _skip_flags -p --package -c --call
          [ "${#w[@]}" -gt 0 ] || return 1
          _is_heavy "${w[*]}" && return 0
          return 1 ;;
      esac
      if _playwright_test_run "${rest[0]:-}" "${rest[1]:-}"; then
        _one_test_args "${rest[@]:2}" && return 1
        return 0
      fi
      for i in "${!rest[@]}"; do
        a="${rest[$i]}"
        case "$a" in -*|run|run-script) continue ;; esac
        _heavy_script "$a" || return 1
        [ "$a" = verify ] && return 0
        _one_test_args "${rest[@]:$((i + 1))}" && return 1
        return 0
      done
      return 1 ;;
    vitest|jest)
      _one_test_args ${rest[@]+"${rest[@]}"} && return 1
      return 0 ;;
    make|gmake)
      for a in ${rest[@]+"${rest[@]}"}; do
        case "$a" in -n|--dry-run|--just-print|--recon) return 1 ;; esac
      done
      for a in ${rest[@]+"${rest[@]}"}; do
        case "$a" in e2e|test-all|test-force) return 0 ;; esac
      done
      return 1 ;;
    playwright)
      if [ "${rest[0]:-}" = test ]; then
        _one_test_args "${rest[@]:1}" && return 1
        return 0
      fi
      return 1 ;;
    bats)
      rest=(${raw[@]+"${raw[@]}"})
      # A lone version or help flag runs no tests.
      case "${rest[*]-}" in --version|-v|--help|-h) return 1 ;; esac
      local filtered=0
      case "${rest[0]:-}" in
        -f|--filter)
          case "${rest[1]:-}" in
            ""|-*|.|".*") return 0 ;;
          esac
          filtered=1
          rest=("${rest[@]:2}") ;;
      esac
      [ "${#rest[@]}" -gt 0 ] || return 0
      [ "$filtered" -eq 1 ] || [ "${#rest[@]}" -eq 1 ] || return 0
      for a in "${rest[@]}"; do
        case "$a" in
          -*|*[!a-zA-Z0-9_./-]*) return 0 ;;
          *.bats) ;;
          *) return 0 ;;
        esac
      done
      return 1 ;;
  esac
  return 1
}

# Print the command with its certain text blanked: comments, and the bodies of
# plain here-docs when every statement is a lone "cat" that prints one or writes
# it to a note file. Plain: a delimiter in single quotes made of letters, digits
# and "_", and each target one literal word. shfmt says where the spans are.
# Fail without shfmt or on a parse error, so the refusal stays.
_blank_inert_text() {
  local tree
  # The shell joins or ends lines here in ways shfmt does not.
  case "$1" in *$'\r'* | *\\$'\n'*) return 1 ;; esac
  tree="$(printf '%s' "$1" | shfmt --to-json 2>/dev/null)" || return 1
  TREE="$tree" /usr/bin/perl -MJSON::PP -0777 -pe '
    my (@spans, @bodies_found);
    sub plain {
      my ($word, $type, $form) = @_;
      my @parts = @{ $word->{Parts} || [] };
      return @parts == 1 && $parts[0]{Type} eq $type && !$parts[0]{Dollar} && ($parts[0]{Value} // "") =~ $form;
    }
    sub comments {
      my ($n) = @_;
      if (ref $n eq "ARRAY") { comments($_) for @$n; return }
      return unless ref $n eq "HASH";
      push @spans, [ $n->{Hash}{Offset}, $n->{End}{Offset} ] if ref $n->{Hash};
      comments($_) for values %$n;
    }
    my $other = 0;
    sub note {
      my ($s) = @_;
      my $c = $s->{Cmd} || {};
      if (($c->{Type} // "") eq "BinaryCmd" && ($c->{Op} // "") =~ /^(?:&&|\|\|)$/) {
        note($c->{X}); note($c->{Y}); return;
      }
      return $other++ unless ($c->{Type} // "") eq "CallExpr" && !$c->{Assigns};
      return $other++ unless @{ $c->{Args} || [] } == 1 && plain($c->{Args}[0], "Lit", qr/^cat$/);
      my @bodies;
      for my $r (@{ $s->{Redirs} || [] }) {
        my ($op, $w) = ($r->{Op} // "", $r->{Word} || {});
        if ($op =~ /^<<-?$/) {
          return $other++ unless plain($w, "SglQuoted", qr/^[A-Za-z0-9_]+$/);
          push @bodies, [ $r->{Hdoc}{Pos}{Offset}, $r->{Hdoc}{End}{Offset} ] if $r->{Hdoc};
        } elsif (!plain($w, "Lit", qr{^[A-Za-z0-9_./~-]+\.(?:md|txt|log)$})) {
          return $other++;
        }
      }
      push @bodies_found, @bodies;
    }
    my $tree = JSON::PP->new->decode($ENV{TREE});
    comments($tree);
    note($_) for @{ $tree->{Stmts} || [] };
    push @spans, @bodies_found unless $other;
    for my $span (@spans) {
      my ($from, $to) = @$span;
      substr($_, $from, $to - $from) =~ tr/\n/ /c;
    }
  ' <<< "$1"
}

# Print each heavy part of a command, one per line, without leading space.
_heavy_segments() {
  local stripped line seg piped=0 _lookup_ok
  stripped="$(printf '%s\n' "$1" | _strip_text queue)"
  # The command -v lookup allowance holds only for a top-level probe whose
  # output feeds nothing: no pipe (| or |&) or process substitution anywhere in
  # the command, and not a line lifted out of $(...), backticks, sh -c, or eval
  # text.
  grep -qE '(^|[^|])\|([^|]|$)|[<>]\(' <<< "$stripped" && piped=1
  while IFS= read -r line; do
    _lookup_ok=1
    [ "$piped" -eq 0 ] || _lookup_ok=0
    case "$line" in $'\x01'*) _lookup_ok=0; line="${line#$'\x01'}" ;; esac
    while IFS= read -r seg; do
      seg="${seg#"${seg%%[![:space:]]*}"}"
      case "$seg" in heavy-run|heavy-run\ *) continue ;; esac
      _is_heavy "$seg" && printf '%s\n' "$seg"
    done < <(printf '%s\n' "$line" | sed -E 's/\{\}/ARG/g; s/(&&|\|\||;|\||[(){}])/\n/g')
  done <<< "$stripped"
}

# Put heavy-run in front of the program one heavy part starts. Shell keywords,
# time, exec, and command stay in front: heavy-run cannot start them. Fail on
# any other leading flag.
_wrap_segment() {
  local s="$1" head=""
  local re='^((if|while|until|then|do|else|elif|!|time|exec|command|-p)[[:space:]]+)'
  while [[ "$s" =~ $re ]]; do
    head+="${BASH_REMATCH[1]}"
    s="${s:${#BASH_REMATCH[1]}}"
  done
  case "$s" in -*|eval|eval\ *) return 1 ;; esac
  printf '%s' "${head}heavy-run $s"
}

# Print the command with each heavy part wrapped in heavy-run. Fail when a
# part is not found exactly once at a command boundary, when this hook would
# still refuse the result, or when block-local-tests would refuse it.
# The message must not echo environment values or queue markers
# (docs/plans/queue-caller-coverage.md in git history), and must not echo control
# characters to a terminal. So fail when the command assigns a variable,
# names HEAVY_RUN_, or holds a character that is not printable ASCII.
_suggest() {
  local out="$1" seg rest before after wrapped
  local assign='(^|[[:space:];&|({])[A-Za-z_][A-Za-z0-9_]*='
  [[ "$1" != *HEAVY_RUN_* ]] || return 1
  [[ ! "$1" =~ $assign ]] || return 1
  LC_ALL=C /usr/bin/perl -e 'exit($ARGV[0] =~ /[^\x20-\x7e\t\n]/ ? 1 : 0)' "$1" || return 1
  while IFS= read -r seg; do
    seg="${seg%"${seg##*[![:space:]]}"}"
    [ -n "$seg" ] || continue
    rest="${out#*"$seg"}"
    [ "$rest" != "$out" ] || return 1
    [[ "$rest" != *"$seg"* ]] || return 1
    before="${out%%"$seg"*}"
    after="$before"
    while [[ "$after" == *[' '$'\t'] ]]; do after="${after%?}"; done
    case "$after" in ""|*[\;\&\|\(\{]|*$'\n') ;; *) return 1 ;; esac
    case "$rest" in ""|[[:space:]\;\&\|\)\}]*) ;; *) return 1 ;; esac
    wrapped="$(_wrap_segment "$seg")" || return 1
    out="$before$wrapped$rest"
  done < <(_heavy_segments "$1")
  [ "$out" != "$1" ] || return 1
  [ -z "$(_heavy_segments "$out")" ] || return 1
  if [ -f "$_hook_dir/block-local-tests.sh" ]; then
    printf '%s' "$input" \
      | /usr/bin/perl -MJSON::PP -e 'my $j = JSON::PP->new; my $d = $j->decode(join "", <STDIN>);
          $d->{tool_input}{command} = shift; print $j->encode($d)' "$out" \
      | bash "$_hook_dir/block-local-tests.sh" >/dev/null 2>&1 || return 1
  fi
  printf '%s\n' "$out"
}

[ -n "$(_heavy_segments "$command")" ] || exit 0
# Look once more without the certain text. This can only lift a refusal.
if inert="$(_blank_inert_text "$command")"; then
  [ -n "$(_heavy_segments "$inert")" ] || exit 0
fi

# #1206: Refuse here so the retry gets its own before-tool guard checks (#883).
# Keep the suggestion on stderr and leave stdout empty.
echo "BLOCKED: a full test suite or build must queue on the Mac-wide lock. Run this as \`heavy-run <command>\`." >&2
if suggestion="$(_suggest "$command")"; then
  {
    echo "Run this exact command instead:"
    printf '%s\n' "$suggestion"
    echo "In Claude Code, also set run_in_background: true. A queued run can wait longer than the Bash timeout."
  } >&2
fi
exit 2
