#!/bin/bash
# dotfiles: sourced-library (both test hooks set PATH first)
# Interpret command text as data. Never execute the input.

# Drop leading flags of a command prefix from the array w. Arguments name the
# flags that take a value, which is dropped too.
_skip_flags() {
  local vf=" $* "
  while [ "${#w[@]}" -gt 0 ] && [[ "${w[0]}" == -* ]]; do
    if [[ "$vf" == *" ${w[0]} "* ]]; then w=("${w[@]:2}"); else w=("${w[@]:1}"); fi
  done
}

# True when the words in w after `command` are a lookup: -v or -V (alone or
# with -p), then only literal names and output redirections. A lookup prints
# where a name resolves and never runs it. Any other word is not proven inert.
_lookup_only() {
  local n names=0
  case "${w[0]:-}" in -v|-V|-pv|-pV|-vp|-Vp) ;; *) return 1 ;; esac
  for n in "${w[@]:1}"; do
    case "$n" in
      '>/dev/null'|'1>/dev/null'|'2>/dev/null'|'&>/dev/null'|'2>&1'|'>&2') ;;
      -*|*[!A-Za-z0-9_.+@/-]*) return 1 ;;
      *) names=$((names + 1)) ;;
    esac
  done
  [ "$names" -gt 0 ]
}

# Leave the command and its arguments in the caller's array w.
# The local test policy also looks inside an already queued run.
_normalize_command() {
  while [ "${#w[@]}" -gt 0 ]; do
    # Strip shell escapes and paths at each level, including the wrapper.
    w[0]="${w[0]//\\/}"
    case "${w[0]}" in *=*) w=("${w[@]:1}"); continue ;; esac
    w[0]="${w[0]##*/}"
    case "${w[0]}" in
      if|while|until|then|do|else|elif|'!') w=("${w[@]:1}") ;;
      command)
        w=("${w[@]:1}")
        [ "$1" = queue ] && [ "${2:-0}" = 1 ] && _lookup_only && return 1
        _skip_flags ;;
      time) w=("${w[@]:1}"); _skip_flags -f -o --format --output ;;
      nohup|eval) w=("${w[@]:1}"); _skip_flags ;;
      heavy-run)
        [ "$1" = local ] || return 1
        w=("${w[@]:1}"); _skip_flags ;;
      xargs)
        w=("${w[@]:1}")
        _skip_flags -a -d -E -I -J -L -n -P -R -S -s --arg-file --delimiter --max-args --max-chars --max-procs ;;
      arch) w=("${w[@]:1}"); _skip_flags -arch -e ;;
      stdbuf) w=("${w[@]:1}"); _skip_flags -i -o -e --input --output --error ;;
      taskpolicy) w=("${w[@]:1}"); _skip_flags -d -g -c -t -l -p ;;
      mise)
        [ "${w[1]:-}" = exec ] || break
        while [ "${#w[@]}" -gt 0 ] && [ "${w[0]}" != -- ]; do w=("${w[@]:1}"); done
        w=("${w[@]:1}") ;;
      direnv)
        [ "${w[1]:-}" = exec ] || break
        w=("${w[@]:3}") ;;
      exec) w=("${w[@]:1}"); _skip_flags -a ;;
      timeout|gtimeout)
        w=("${w[@]:1}"); _skip_flags -s -k --signal --kill-after
        w=("${w[@]:1}") ;;
      env) w=("${w[@]:1}"); _skip_flags -u -S -C ;;
      sudo) w=("${w[@]:1}"); _skip_flags -u -g -h -p -C -D -R -T -U -r -t ;;
      nice) w=("${w[@]:1}"); _skip_flags -n --adjustment ;;
      caffeinate) w=("${w[@]:1}"); _skip_flags -t -w ;;
      *) break ;;
    esac
  done
  [ "${#w[@]}" -gt 0 ] || return 1
}

# Keep literal words and paths. Mask quoted prose and lift nested commands
# onto separate lines so their arguments cannot affect the outer command.
_strip_text() {
  HOOK_POLICY="$1" /usr/bin/perl -0777 -pe '
    # Only read a here-doc as code when a shell reads its script from stdin.
    # A queued shell still matters to the local-test hook.
    my $queued = $ENV{HOOK_POLICY} eq "local"
      ? qr{(?:(?:\S*\/)?heavy-run[ \t]+(?:--(?:exclusive|no-pause)[ \t]+)?)?} : qr{};
    my $start = qr{(?:^|[;&|(){}\n]|\b(?:then|do|else)\b)[ \t]*(?:[A-Za-z_]\w*=\S*[ \t]+)*};
    my $wrapper = qr{(?:sudo|env|time|nohup|exec|command|nice|caffeinate|g?timeout|arch|stdbuf|taskpolicy)};
    my $options = qr{(?:-\S+|\d\S*|[A-Z]+)[ \t]+};
    my $prefix = qr{$start$queued(?:(?:\S*\/)?(?:
      $wrapper [\t ]+ $options*
      | mise [\t ]+ exec [\t ]+ -- [\t ]+
      | direnv [\t ]+ exec [\t ]+ \S+ [\t ]+
    ))*}x;
    my $shell = qr{$prefix(?:\S*\/)?(?:ba|z|da|k)?sh\b};
    sub strip {
      my ($s) = @_;
      my @extra;
      $s =~ s{(?<!<)<<-?[ \t]*(["\x27]?)([\w.-]+)\1([^\n]*\n)(.*?)^[ \t]*\2[ \t]*$}{
        my ($tail, $body, $pre) = ($3, $4, $`);
        if ($pre =~ m{$shell(?:[ \t]+-(?![a-zA-Z]*[nc])[a-zA-Z]+)*[ \t]*$}) {
          push @extra, strip($body);
        }
        " $tail"
      }gmse;
      $s =~ s/("(?:[^"\\]|\\.)*"|\x27[^\x27]*\x27)/
        my $q = $1; my $pre = $`; my $in = substr($q, 1, -1);
        my $dq = substr($q, 0, 1) eq "\"";
        # Keep simple words and pytest IDs. Remove braces from ${X} because
        # later checks split commands on braces and parentheses.
        my $n = $in =~ s{\$\{(\w+)\}}{\$$1}gr;
        my $r = $in =~ m{^\.\*?$} ? $in
          : $in =~ m{^[A-Za-z_]\w*=} ? "Q=Q"
          : $n =~ m{^[\w.\x2f\$-]+\.py::[^"\x27`\\]*$} ? $n =~ s{[\s(){};&|<>]}{_}gr
          : $n =~ m{^[\w.~\x2f\$-]+$} ? $n
          : length($in) ? "Q" : "";
        if ($dq) {
          while ($in =~ m{\$\(([^)]*)\)|`([^`]*)`}g) { push @extra, defined $1 ? $1 : $2; }
        }
        # Preserve only literal Rust executable identity at command position.
        # Replace its path with the basename so spaces remain one safe token.
        if ($pre =~ m{(?:^|[;&|(){}\n])[ \t]*$}
            && (!$dq || $in !~ m{[\$`\\]})
            && $in =~ m{(?:^|\x2f)(cargo|rustc)$}) {
          $r = $1;
        }
        if ($pre =~ m{$shell[ \t]+(?:-\w+[ \t]+(?:[A-Za-z]\w*[ \t]+)?)*-\w*c\w*[ \t]+$}
            || $pre =~ m{${prefix}eval[ \t]+$}
            || $pre =~ m{$prefix(?:npx|bunx|(?:npm|pnpm)(?:[ \t]+(?:--prefix|-w|--workspace|-C|--dir|--filter|-F|--loglevel)[ \t]+[^\s;&|]+|[ \t]+-[^\s;&|]+)*[ \t]+(?:exec|x|dlx))(?:[ \t]+-[^\s;&|]+)*?[ \t](?:-c|--call)[ \t=]+$}) {
          # Keep the dollar sign escaped: Perl reads it before a backtick as
          # the match variable for the text before the last match (perlvar).
          $in =~ s{\\(["\\\$`])}{$1}g if $dq;
          push @extra, strip($in);
        }
        $r/gsex;
      $s =~ s/\$(\((?:[^()]++|(?1))*\))/push @extra, substr($1, 1, -1); "S"/ge;
      $s =~ s/`([^`]*)`/push @extra, $1; "S"/ge;
      # Mark every lifted line with \x01 so its output is known to feed another command.
      return $s . join("", map { my $e = $_; $e =~ s/^(?!\x01)/\x01/mg; "\n$e\n" } @extra);
    }
    $_ = strip($_);
    # Keep a plain revision prefix together before the queue guard splits
    # brace groups. Preserve the basename so executable paths still match.
    if ($ENV{HOOK_POLICY} eq "queue") {
      my $revision = qr/\$\{([A-Za-z_]\w*)\}:/;
      # A find action starts a program at its next word.
      s/([ \t]-(?:exec|ok)(?:dir)?[ \t]+)(?=$revision)/$1;/g;
      s/$revision/\$$1:/g;
    }
    # Both guards split the masked text at semicolons. Keep redirections
    # and logical AND intact. The pipe in |& already separates commands.
    s/\|&/|/g;
    s/(?<![>&])&(?![>&])/;/g;
    s/^\x01//mg if $ENV{HOOK_POLICY} eq "local";
  '
}
