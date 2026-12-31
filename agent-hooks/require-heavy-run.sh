#!/bin/bash
# Blocks full test suites and builds that do not run through heavy-run (#357).
# Receives Claude Code PreToolUse tool input as JSON on stdin.
# Supported single-test runners stay allowed for fast iteration.
# HEAVY_RUN_HOOK=off turns the hook off.

set -euo pipefail
_hook_dir="${_dotfiles_hook_dir:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)}"
# shellcheck source=refuse.sh
source "$_hook_dir/refuse.sh" || exit 2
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
  read -r -a w < <(printf '%s\n' "$1") || true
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

# Print each heavy part of a command, one per line, without leading space.
_heavy_segments() {
  local stripped line seg piped=0 _lookup_ok
  stripped="$(printf '%s\n' "$1" | _strip_text queue)"
  # The command -v lookup allowance holds only for a top-level probe whose
  # output feeds nothing: no pipe (| or |&) or process substitution anywhere in
  # the command, and not a line lifted out of $(...), backticks, sh -c, or eval
  # text.
  grep -qE '(^|[^|])\|([^|]|$)|[<>]\(' < <(printf '%s\n' "$stripped") && piped=1
  while IFS= read -r line; do
    _lookup_ok=1
    [ "$piped" -eq 0 ] || _lookup_ok=0
    case "$line" in $'\x01'*) _lookup_ok=0; line="${line#$'\x01'}" ;; esac
    while IFS= read -r seg; do
      seg="${seg#"${seg%%[![:space:]]*}"}"
      case "$seg" in heavy-run|heavy-run\ *) continue ;; esac
      _is_heavy "$seg" && printf '%s\n' "$seg"
    done < <(printf '%s\n' "$line" | sed -E 's/\{\}/ARG/g; s/(&&|\|\||;|\||[(){}])/\n/g')
  done < <(printf '%s\n' "$stripped")
}

# True when the words run a shell that reads its script from stdin.
_reads_stdin_script() {
  local -a w
  local a skip=0
  read -r -a w < <(printf '%s\n' "${1//$'\n'/ }") || true
  _normalize_command queue || return 1
  case "${w[0]}" in sh|bash|zsh|dash|ksh) ;; *) return 1 ;; esac
  for a in "${w[@]:1}"; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$a" in
      -|-s|/dev/stdin) return 0 ;;
      --rcfile|--init-file) skip=1 ;;
      --*) ;;
      -*[cn]*) return 1 ;;
      [-+]*[oO]) skip=1 ;;
      [-+]*|*'>'*|*'<'*) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# True when the shell syntax tree (shfmt) shows a heavy run that the text pass
# misses: a command behind a false here-doc opener, a substitution in an
# unquoted here-doc, or text that a pipe or here-doc feeds to a shell. It only
# adds refusals. Without shfmt, or on a parse error, the text pass decides alone.
# Only here are the zsh words -, noglob and nocorrect skipped: in raw text a
# Markdown bullet would look like a command. A long command skips this pass: all
# Bash guards share one time limit. Each separate check starts new processes, so
# one command gets at most 100 of them (_tree_checks).
_tree_checks=0
_tree_heavy() {
  local tree kind part text src="$1" ends=0 plain=""
  # A command that starts with a redirection or a zsh word opens the pass too.
  local start=$'(^|[;&|({\n])[ \t]*(-[ \t]|noglob[ \t]|nocorrect[ \t]|[0-9]*[<>]|&>)'
  [ "${#1}" -le 16384 ] || return 1
  [[ "$1" == *'<<'* || "$1" =~ \|.*sh || "$1" =~ $start ]] || return 1
  # Bash ends a here-doc with no end line at the end of the text. shfmt 3.14
  # (CI) rejects it, 3.15 does not: add the end line and parse again.
  local unclosed=$'unclosed here-document .(.+).$'
  while ! tree="$(printf '%s' "$src" | shfmt -ln=bash --to-json 2>&1)"; do
    [[ "$tree" =~ $unclosed ]] && [ "$((ends += 1))" -le 5 ] || return 1
    src+=$'\n'"${BASH_REMATCH[1]}"
  done
  while IFS= read -r -d '' kind && IFS= read -r -d '' part; do
    if [ "$kind" = F ]; then
      IFS= read -r -d '' text || return 1
      _reads_stdin_script "$part" || continue
      [ "$((_tree_checks += 1))" -le 100 ] || continue
      [ -z "$(_heavy_segments "$text")" ] || return 0
      _tree_heavy "$text" && return 0
    else
      # One check for all plain commands, on one line for speed. A here-doc or a backslash gets its
      # own, so it cannot pair with the text of another command.
      case "$part" in
        *'<<'*|*\\*)
          [ "$((_tree_checks += 1))" -le 100 ] || continue
          [ -z "$(_heavy_segments "$part")" ] || return 0 ;;
        *) plain+="$part;" ;;
      esac
    fi
  # NUL records: "C command", or "F command text-on-its-stdin". -C0: shfmt
  # counts bytes, whatever PERL_UNICODE says.
  done < <(printf '%s\0%s' "$src" "$tree" | /usr/bin/perl -C0 -MJSON::PP -0 -e '
    chomp(my $src = <STDIN>);
    local $/;
    my $tree = JSON::PP->new->max_depth(10000)->decode(<STDIN>);
    binmode STDOUT;

    sub nodes {
      my ($n) = @_;
      return map { nodes($_) } @$n if ref $n eq "ARRAY";
      return () unless ref $n eq "HASH";
      return ($n, map { nodes($n->{$_}) } sort keys %$n);
    }
    sub source { my ($n) = @_; substr($src, $n->{Pos}{Offset}, $n->{End}{Offset} - $n->{Pos}{Offset}) }
    sub op { my ($n) = @_; substr($src, $n->{OpPos}{Offset}, 3) }
    sub word {
      my ($n) = @_;
      return join "", map {
        my $type = $_->{Type} // "";
        my $value = $_->{Value} // "";
        $value =~ s/\\(.)/$1/gs if $type eq "Lit";
        $type eq "Lit" || $type eq "SglQuoted" ? $value
          : $type eq "DblQuoted" ? word($_) : "S"
      } @{ $n->{Parts} // [] };
    }
    # The arguments of a command, without the zsh words that run the next one.
    sub argv {
      my ($call) = @_;
      my @args = @{ $call->{Args} // [] };
      shift @args while @args && word($args[0]) =~ /^(?:-|noglob|nocorrect)$/;
      return @args;
    }
    # The source text of a command from its first such argument.
    sub command_text {
      my ($call) = @_;
      my @args = argv($call);
      return source($call) if @args == @{ $call->{Args} // [] };
      return @args ? source({ Pos => $args[0]{Pos}, End => $call->{End} }) : "";
    }
    sub calls { grep { ($_->{Type} // "") eq "CallExpr" } nodes($_[0]) }
    sub heredocs {
      my ($stmt) = @_;
      return map {
        op($_) eq "<<<" ? word($_->{Word}) : op($_) =~ /^<</ && $_->{Hdoc} ? source($_->{Hdoc}) : ()
      } @{ $stmt->{Redirs} // [] };
    }
    # Text a pipe source can print: here-docs, and echo or printf words.
    sub printed {
      my ($n) = @_;
      my @text = map { heredocs($_) } nodes($n);
      for my $call (calls($n)) {
        my ($name, @args) = map { word($_) } argv($call);
        next unless ($name // "") =~ m{(?:^|/)(echo|printf)$};
        my $printf = $1 eq "printf";
        shift @args while @args && $args[0] =~ /^-[neE-]+$/;
        my $text = join($printf ? "\n" : " ", @args);
        $text =~ s/\\n/\n/g;
        push @text, $text;
      }
      return join "\n", @text;
    }
    sub feed {
      my ($sinks, $text) = @_;
      return unless length $text;
      print "F\0", command_text($_), "\0$text\0" for calls($sinks);
    }

    for my $n (nodes($tree)) {
      print "C\0", command_text($n), "\0" if ($n->{Type} // "") eq "CallExpr";
      feed($n->{Y}, printed($n->{X}))
        if ($n->{Type} // "") eq "BinaryCmd" && op($n) =~ /^\|(?!\|)/;
      feed($n, join "\n", heredocs($n)) if $n->{Redirs};
    }
  ')
  [ -n "$(_heavy_segments "$plain")" ]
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
  _tree_checks=0
  ! _tree_heavy "$out" || return 1
  if [ -f "$_hook_dir/block-local-tests.sh" ]; then
    printf '%s' "$input" \
      | /usr/bin/perl -MJSON::PP -e 'my $j = JSON::PP->new; my $d = $j->decode(join "", <STDIN>);
          $d->{tool_input}{command} = shift; print $j->encode($d)' "$out" \
      | bash "$_hook_dir/block-local-tests.sh" >/dev/null 2>&1 || return 1
  fi
  printf '%s\n' "$out"
}

[ -n "$(_heavy_segments "$command")" ] || _tree_heavy "$command" || exit 0

_check_siblings() {
  local guard
  for guard in block-guard-limits-edit.sh block-local-tests.sh block-dangerous-git.sh; do
    (
      # Native dispatch would read the already consumed stdin.
      # shellcheck disable=SC2034
      DOTFILES_NATIVE_GUARD_BYPASS=1
      _dotfiles_hook_input="$1"
      _dotfiles_hook_command="$2"
      # shellcheck disable=SC1090
      source "$_hook_dir/$guard"
    ) >/dev/null || return 1
  done
}

# Check the complete original before publishing any proposed replacement.
_queue_update() {
  local candidate="$1"
  if [ "${_dotfiles_supervised-}" = 1 ]; then
    candidate="$(
      # shellcheck source=prepend-endpoint-path.sh
      source "$_hook_dir/prepend-endpoint-path.sh" --queue "$candidate"
    )" || return 1
    [ -n "$candidate" ] || return 1
  fi

  # Emit only after both the original and the final command pass. Never
  # ask for a second rewrite when the final command is still heavy.
  if [ "$candidate" != "$1" ]; then
    [ -z "$(_heavy_segments "$candidate")" ] || return 1
    _tree_checks=0
    ! _tree_heavy "$candidate" || return 1
  fi
  local result
  result="$(printf '%s' "$input" | /usr/bin/perl -MJSON::PP -MEncode=decode_utf8 -e '
    # A closed grammar. Separators cannot occur inside an accepted word.
    # Keep the executable and launcher names literal. No shell evaluation.
    sub eligible {
      my ($text, $background) = @_;
      return 1 if $text =~ /sleep|ci-watch-fail-fast\.sh/;
      my $word = qr{[A-Za-z0-9_./:@%+,-]++};
      my $arg = qr{(?:$word|--[\w-]+=$word|"[A-Za-z0-9_./:@%+, -]*+"|\x27[A-Za-z0-9_./:@%+, -]*+\x27)};
      my $end = qr{(?: +2>&1)?(?: +> *$word| *\| *(?:(?:head|tail) +-[1-9][0-9]*|tee +$word))?};
      my $needs_limit = 0;
      for my $part (split /&&|;/, $text, -1) {
        return 1 unless $part =~ /\A *($word(?: +$arg)*)$end *\z/;
        my $cmd = $1;
        # Mask argument text before looking for switches.
        $cmd =~ s/"[^"]*"|\x27[^\x27]*\x27/Q/g;
        $cmd =~ s/ +/ /g;
        next if $cmd =~ m{\A(?:cd $word|pwd|git status|command -[vV] $word)\z};
        $cmd =~ s{\A(?:time |exec |command )}{};
        $cmd =~ s{\A(?:npx |bunx |(?:pnpm|npm) (?:exec|dlx) |uv run |python[0-9.]* -m )}{};
        my ($tool, @args) = split / /, $cmd;
        $tool =~ s{.*/}{};
        my $sub = $args[0] // "";
        next if $tool =~ /^(?:rustc|check\.sh|e2e\.sh|public-readiness\.sh)$/;
        next if $tool eq "cargo" && $sub =~ /^(?:build|check|clippy|run|bench|doc|fmt|install)$/;
        next if $cmd =~ /^(?:npm|pnpm|yarn) (?:run )?(?:build|lint)(?: |$)/;
        next if $cmd =~ /^(?:make|gmake) (?:e2e|test-all|test-force)(?: |$)/;
        return 1 unless $tool =~ /^(?:pytest|py\.test|bats|jest|vitest|playwright|npm|pnpm|yarn|go|bun)$/
          || ($tool eq "cargo" && $sub =~ /^(?:test|nextest)$/);
        next unless $background;
        # Agentbrew checks the original foreground call. Require a limit
        # on each suite before changing the call to a background task.
        my ($options) = split / --(?: |$)/, $cmd, 2;
        if ($tool eq "cargo" && $sub eq "nextest") {
          next if $options !~ / (?:--nff|--no-fail-fast|--max-fail[ =]all)(?: |$)/
            && ($options !~ / (?:--profile|-P)/ || $options =~ / (?:--fail-fast|--max-fail[ =][1-9][0-9]*)(?: |$)/);
        } elsif ($tool =~ /^(?:pytest|py\.test)$/) {
          next if $options =~ / (?:-x|--exitfirst|--maxfail[ =][1-9][0-9]*)(?: |$)/;
        } elsif ($tool eq "bats") {
          next if $options =~ / --abort(?: |$)/;
        } elsif ($tool eq "go") {
          next if $options =~ / -failfast(?:=true)?(?: |$)/;
        } elsif ($tool eq "playwright") {
          next if $options =~ / --max-failures[ =][1-9][0-9]*(?: |$)/;
        } elsif ($options =~ / (?:--bail(?:=[1-9][0-9]*)?|--fail-fast)(?: |$)/) {
          next;
        }
        $needs_limit = 1;
      }
      return $needs_limit ? 3 : 0;
    }
    my $d = decode_json(join "", <STDIN>);
    exit 1 unless $d->{tool_name} eq "Bash" && $d->{hook_event_name} eq "PreToolUse";
    my $args = $d->{tool_input};
    exit 1 unless $args->{command} eq shift;
    my $claude = !length($d->{turn_id}) && length($d->{permission_mode}) && length($d->{transcript_path});
    my $status = eligible($args->{command}, $claude && ($args->{run_in_background} // 1));
    $args->{command} = decode_utf8(shift);
    my $o = {hookEventName => "PreToolUse", updatedInput => $args};
    if (length $d->{turn_id}) {
      $o->{permissionDecision} = "allow";
      $o->{updatedInput} = {command => $args->{command}};
      $o->{additionalContext} = "Command queued, wait for the tool result or resume the session if the wait yields.";
    } elsif ($claude) {
      my $default = !exists($args->{run_in_background}) && exists($args->{timeout}) && $args->{timeout} < 1800000;
      delete $args->{timeout} if $default;
      $args->{run_in_background} //= JSON::PP::true;
      $o->{additionalContext} = $args->{run_in_background}
        ? ($default ? "Command queued with 30 minutes by default, expect a background task notification."
                    : "Command queued, the result arrives in a background task notification.")
        : "Command queued, the result arrives in this tool call.";
    } else { exit 1 }
    print encode_json($d), "\n", $status, "\n", encode_json({hookSpecificOutput => $o});
  ' "$command" "$candidate")" || return 1
  if [ "${_dotfiles_supervised-}" != 1 ]; then
    _check_siblings "$input" "$command" || return 2
  fi
  _check_siblings "${result%%$'\n'*}" "$candidate" || return 2
  # A veto also suppresses a printed retry for a refused form.
  result="${result#*$'\n'}"
  case "${result%%$'\n'*}" in
    0) ;;
    3) return 3 ;;
    *) return 1 ;;
  esac
  printf '%s\n' "${result#*$'\n'}"
}

reason='a full test suite or build must queue on the Mac-wide lock. Run this as `heavy-run <command>`.'
if suggestion="$(_suggest "$command" 2>/dev/null)"; then
  if _queue_update "$suggestion"; then
    exit 0
  else
    case "$?" in
      2) refuse "$reason" ;;
      3)
        case "$command" in
          pytest|"uv run pytest"|"python -m pytest") suggestion+=" --maxfail=50" ;;
          vitest|"vitest run"|jest|"npx vitest run"|"npx jest") suggestion+=" --bail=50" ;;
          bats|"bats tests/"|"bats tests") suggestion="heavy-run bats --abort${command#bats}" ;;
          *) refuse "$reason Add a fail-fast limit for each background suite or run in the foreground where permitted." ;;
        esac ;;
    esac
  fi
  reason+="
Run this exact command instead:
$suggestion
In Claude Code, also set run_in_background: true. A queued run can wait longer than the Bash timeout."
fi
refuse "$reason"
