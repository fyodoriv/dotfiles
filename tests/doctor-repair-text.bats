#!/usr/bin/env bats
# The repair text of a `check` call (4th argument) runs as a shell command.
# A sentence there can never repair anything. Guidance goes in the 5th argument.

load test_helper

ROOT="$BATS_TEST_DIRNAME/.."

# Programs a repair may start with. Add a new one here.
PROGRAMS='[ { agentbrew bash brew chezmoi chmod codesign command curl defaults dockutil
dotfiles duti echo for fzf gh git install launchctl ln ls mkdir npm open pipx sed
source sudo touch zoxide'

# Print "check-id<TAB>repair" for each `check` call of one module. Each call is
# evaluated alone, with no PATH, so no command in an argument can run.
repair_texts() {
  local line call=""
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$call" ] || [[ "$line" =~ ^[[:space:]]*check[[:space:]] ]] || continue
    call+="$line"$'\n'
    [[ "$line" != *\\ ]] || continue
    printf '%s' "$call" | "$BASH" -n 2>/dev/null || continue
    env -i HOME=/nonexistent PATH=/nonexistent DOTFILES_DIR="$ROOT" "$BASH" -c \
      'check() { printf "%s\t%s\n" "$1" "${4:-}"; }; eval "$1"' _ "$call" 2>/dev/null || true
    call=""
  done < "$1"
  [ -z "$call" ] || printf 'unparsed\t%s\n' "$1"
}

runs() {
  local word="$1"
  case "$word" in
    \'\'*|\"\") return 0 ;; # the program name comes from a variable
    \'*) word="${word#\'}"; word="${word%%\'*}" ;;
    \"\$\(*) word="${word#\"\$\(}"; word="${word%%\)*}" ;;
    \"*) word="${word#\"}"; word="${word%%\"*}" ;;
  esac
  case "$word" in
    "$ROOT"/*) [ -e "$word" ] ;;
    /*|\~*|\$*) return 0 ;;
    *)
      [[ " $(printf '%s' "$PROGRAMS" | tr '\n' ' ') " == *" $word "* ]] && return 0
      [ -x "$ROOT/bin/$word" ] && return 0
      grep -rqE "^[[:space:]]*${word}\(\)" "$ROOT/modules" "$ROOT/lib"
      ;;
  esac
}

@test "doctor: every check repair starts with a program, function or path" {
  local module id repair calls=0 bad=""
  for module in "$ROOT"/modules/*/doctor.sh; do
    while IFS=$'\t' read -r id repair; do
      # A repair of several lines prints extra records without an id.
      [[ "$id" =~ ^[a-z][a-z0-9_-]*\. || "$id" == unparsed ]] || continue
      calls=$((calls + 1))
      if [ "$id" = unparsed ]; then bad+="unparsed: $repair"$'\n'; continue; fi
      [ -n "$repair" ] || continue
      runs "${repair%% *}" || bad+="$id: $repair"$'\n'
    done < <(repair_texts "$module")
  done
  printf '%s' "$bad"
  [ "$calls" -gt 150 ]
  [ -z "$bad" ]
}
