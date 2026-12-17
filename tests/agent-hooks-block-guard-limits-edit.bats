#!/usr/bin/env bats
# PreToolUse hook: agents may not edit the guard-limits file or its log.
# Only the owner approves a limit, with `dotfiles guard-limits set` (#905).

HOOK="$BATS_TEST_DIRNAME/../agent-hooks/block-guard-limits-edit.sh"
# shellcheck disable=SC2088  # literal ~ paths, as an agent types them
LIMITS='~/.config/dotfiles/guard-limits.env'
LOG='~/.local/state/dotfiles/guard-limits.log'

run_file() {
  local json
  json="$(jq -cn --arg f "$1" --arg t "${2:-Write}" \
    '{tool_name:$t,tool_input:{file_path:$f,content:"AGENT_GUARD_AGENT_MAX=40"},cwd:"/tmp"}')"
  run bash -c 'printf "%s" "$1" | bash "$2"' _ "$json" "$HOOK"
}

run_cmd() {
  local json
  json="$(jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:"/tmp"}')"
  run bash -c 'printf "%s" "$1" | bash "$2"' _ "$json" "$HOOK"
}

@test "Edit, Write and MultiEdit of the limits file are refused with the set command" {
  for tool in Write Edit MultiEdit; do
    run_file "$HOME/.config/dotfiles/guard-limits.env" "$tool"
    [ "$status" -eq 2 ] || { echo "not blocked: $tool"; return 1; }
    [[ "$output" == *"agents may not edit ~/.config/dotfiles/guard-limits.env"* ]]
    [[ "$output" == *"dotfiles guard-limits set <KEY> <value>"* ]]
  done
}

@test "the log, a relative path and another letter case are refused too" {
  run_file "$HOME/.local/state/dotfiles/guard-limits.log"
  [ "$status" -eq 2 ]
  run_file "guard-limits.env" Edit
  [ "$status" -eq 2 ]
  run_file "/Users/x/.config/dotfiles/GUARD-LIMITS.ENV"
  [ "$status" -eq 2 ]
}

@test "a symlink with another name that points at the file is refused" {
  mkdir -p "$BATS_TEST_TMPDIR/cfg"
  : > "$BATS_TEST_TMPDIR/cfg/guard-limits.env"
  ln -s "$BATS_TEST_TMPDIR/cfg/guard-limits.env" "$BATS_TEST_TMPDIR/limits"
  run_file "$BATS_TEST_TMPDIR/limits"
  [ "$status" -eq 2 ]
  # A relative link, and a chain of two links.
  ln -s cfg/guard-limits.env "$BATS_TEST_TMPDIR/rel"
  ln -s rel "$BATS_TEST_TMPDIR/chain"
  run_file "$BATS_TEST_TMPDIR/rel"
  [ "$status" -eq 2 ]
  run_file "$BATS_TEST_TMPDIR/chain" Edit
  [ "$status" -eq 2 ]
  # A link to another file passes.
  : > "$BATS_TEST_TMPDIR/cfg/notes.md"
  ln -s cfg/notes.md "$BATS_TEST_TMPDIR/notes"
  run_file "$BATS_TEST_TMPDIR/notes"
  [ "$status" -eq 0 ]
}

@test "other files pass, including the guard-limits command and its tests" {
  for f in "$HOME/.config/dotfiles/settings.env" bin/dotfiles-guard-limits \
    tests/dotfiles-guard-limits.bats docs/model-configuration.md; do
    run_file "$f" Edit
    [ "$status" -eq 0 ] || { echo "blocked: $f"; return 1; }
  done
}

@test "shell writes to the file are refused" {
  local c
  for c in \
    "echo AGENT_GUARD_AGENT_MAX=40 > $LIMITS" \
    "echo AGENT_GUARD_AGENT_MAX=40 >> \"\$HOME/.config/dotfiles/guard-limits.env\"" \
    "printf x >| $LIMITS" \
    "echo 'id=1 decision=approved-tty' >> $LOG" \
    "f=$LIMITS; echo AGENT_GUARD_AGENT_MAX=40 > \"\$f\"" \
    "cd ~/.config/dotfiles; echo A=1 > guard-limits.env" \
    "sed -i.bak s/10/40/ $LIMITS" \
    "sed -E -i s/10/40/ $LIMITS" \
    "sed --in-place s/10/40/ $LIMITS" \
    "cp /tmp/x $LIMITS" \
    "mv /tmp/x $LIMITS" \
    "/bin/cp /tmp/x $LIMITS" \
    "printf A=1 | tee $LIMITS" \
    "perl -pi -e s/10/40/ $LIMITS" \
    "python3 -c \"open('/h/.config/dotfiles/guard-limits.env','w')\"" \
    "rm $LIMITS" \
    "touch -r /tmp/old $LIMITS"; do
    run_cmd "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
    [[ "$output" == *"dotfiles guard-limits set"* ]]
  done
}

@test "reads and the guard-limits command pass" {
  local c
  for c in \
    "cat $LIMITS" \
    "cat $LIMITS 2>/dev/null | rg AGENT" \
    "rg -n guard-limits.env docs/ README.md" \
    "sed -n 1,20p $LOG" \
    "jq -R . $LIMITS > /dev/null" \
    "stat -f %m $LIMITS" \
    "dotfiles guard-limits" \
    "dotfiles guard-limits set AGENT_GUARD_AGENT_MAX 20" \
    "dotfiles guard-limits check 2>&1 | tail -3" \
    "dotfiles guard-limits log > /tmp/out" \
    "git add bin/dotfiles-guard-limits tests/dotfiles-guard-limits.bats" \
    "echo hello > /tmp/notes.md"; do
    run_cmd "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c"; return 1; }
  done
}

@test "the hook is registered for both tools, installed, and timed" {
  local root="$BATS_TEST_DIRNAME/.."
  [ "$(grep -c 'hooks/block-guard-limits-edit.sh' "$root/Agentfile.yaml")" -eq 1 ]
  grep -B2 'hooks/block-guard-limits-edit.sh' "$root/Agentfile.yaml" | grep -q 'matcher: "Edit|Write|MultiEdit"'
  # For Bash, bash-hooks.sh runs it in-process (#921).
  grep -B1 'hooks/bash-hooks.sh' "$root/Agentfile.yaml" | grep -q 'matcher: Bash'
  grep -q '^_dotfiles_guards=(.*block-guard-limits-edit.sh' "$root/agent-hooks/bash-hooks.sh"
  grep -q 'block-guard-limits-edit.sh' "$root/.chezmoiscripts/run_after_agent-hooks.sh"
  grep -q '^hook-block-guard-limits-edit' "$root/config/perf-budget.tsv"
}
