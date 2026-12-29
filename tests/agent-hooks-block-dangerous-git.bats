#!/usr/bin/env bats

@test "blocks git reset --hard" {
  run bash -c "echo '{\"tool_input\": {\"command\": \"git reset --hard\"}}' | ./agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 2 ]
  [ "$output" = "BLOCKED: 'git reset --hard' is not permitted. Ask the user to run it manually." ]
}

@test "blocks git clean -f" {
  run bash -c "echo '{\"tool_input\": {\"command\": \"git clean -f\"}}' | ./agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 2 ]
  [ "$output" = "BLOCKED: 'git clean -f' is not permitted. Ask the user to run it manually." ]
}

@test "blocks git branch -D" {
  run bash -c "echo '{\"tool_input\": {\"command\": \"git branch -D\"}}' | ./agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == "BLOCKED: 'git branch -D' is allowed only for a branch whose PR is merged"* ]]
}

@test "blocks git checkout ." {
  run bash -c "echo '{\"tool_input\": {\"command\": \"git checkout .\"}}' | ./agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 2 ]
  [ "$output" = "BLOCKED: 'git checkout .' is not permitted. Ask the user to run it manually." ]
}

@test "blocks git restore ." {
  run bash -c "echo '{\"tool_input\": {\"command\": \"git restore .\"}}' | ./agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 2 ]
  [ "$output" = "BLOCKED: 'git restore .' is not permitted. Ask the user to run it manually." ]
}

@test "allows other commands" {
  run bash -c "echo '{\"tool_input\": {\"command\": \"git status\"}}' | ./agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 0 ]
}

@test "parses hook JSON without Python" {
  grep -q '/usr/bin/plutil' agent-hooks/block-dangerous-git.sh
  ! grep -vE '^[[:space:]]*#' agent-hooks/block-dangerous-git.sh \
    | grep -qE '(^|[[:space:]])python3([[:space:]]|$)'
}

_check_command_text() {
  local payload
  payload=$(jq -n --arg command "$1" '{tool_input: {command: $command}}')
  run bash -c 'printf "%s" "$1" | ./agent-hooks/block-dangerous-git.sh' _ "$payload"
}

@test "allows verbose branch listing" {
  _check_command_text 'git branch -vv'
  [ "$status" -eq 0 ]
}

@test "a later listing flag belongs to its own command" {
  _check_command_text 'git branch --list; ls -f'
  [ "$status" -eq 0 ]
}

@test "a filter flag after a branch listing belongs to the pipeline stage" {
  _check_command_text 'git branch --list | cut -f1'
  [ "$status" -eq 0 ]
}

@test "a later command keeps its own flag after a branch query" {
  _check_command_text 'git branch --list && rm -f /nonexistent-x'
  [ "$status" -eq 0 ]
}

@test "a filter after a containment query keeps its own flag" {
  _check_command_text 'git branch --contains X; echo x | cut -f1'
  [ "$status" -eq 0 ]
}

@test "a branch query inside a list still leaves later flags with their commands" {
  _check_command_text 'git status; git branch --list || cut -f1'
  [ "$status" -eq 0 ]
}

@test "byte offsets preserve the commands around multiple branch queries" {
  _check_command_text 'printf "%s" "café"; git branch --list; git branch --contains X | cut -f1'
  [ "$status" -eq 0 ]
  _check_command_text 'printf "%s" "café"; git branch --list; git branch --contains X | git branch -f topic HEAD'
  [ "$status" -eq 2 ]
}

@test "a branch listing leaves subsequent force and dynamic branch guards active" {
  _check_command_text 'git branch --list; git branch --delete --force topic'
  [ "$status" -eq 2 ]
  _check_command_text 'git branch --list | git branch -f topic HEAD'
  [ "$status" -eq 2 ]
  _check_command_text 'git branch --list && git branch "${force_flag}" topic'
  [ "$status" -eq 2 ]
}

@test "a leading literal branch comparison can precede a status check" {
  local text
  text=$(printf '%s\n' 'test "$(git branch --show-current)" = docs/topic' 'test -z "$(git status --porcelain)"')
  _check_command_text "$text"
  [ "$status" -eq 0 ]
}

@test "a literal branch comparison can follow a leading set -e" {
  local text
  text=$(printf '%s\n' 'set -e' 'test "$(git branch --show-current)" = docs/topic' 'test -z "$(git status --porcelain)"')
  _check_command_text "$text"
  [ "$status" -eq 0 ]
}

@test "a single-quoted branch name can precede a status check" {
  local preflight="test \"\$(git branch --show-current)\" = 'docs/topic'"
  _check_command_text "$(printf '%s\n' "$preflight" 'test -z "$(git status --porcelain)"')"
  [ "$status" -eq 0 ]
}

@test "a single-quoted branch name can follow set -e" {
  local preflight="test \"\$(git branch --show-current)\" = 'fix/run-2'"
  _check_command_text "$(printf '%s\n' 'set -e' "$preflight" 'test -z "$(git status --porcelain)"')"
  [ "$status" -eq 0 ]
}

@test "a quoted branch comparison keeps unsupported operands and later changes blocked" {
  local preflight="test \"\$(git branch --show-current)\" = 'docs/topic'"
  local status_check='test -z "$(git status --porcelain)"'
  _check_command_text "$(printf '%s\n' "$preflight" 'git branch --delete --force topic')"
  [ "$status" -eq 2 ]
  _check_command_text "$(printf '%s\n' "$preflight" 'git reset --hard')"
  [ "$status" -eq 2 ]
  _check_command_text "$(printf '%s\n' "test \"\$(git branch --show-current)\" = 'docs topic'" "$status_check")"
  [ "$status" -eq 2 ]
  _check_command_text "$(printf '%s\n' 'test "$(git branch --show-current)" = "$(printf docs/topic)"' "$status_check")"
  [ "$status" -eq 2 ]
}

@test "a literal branch comparison keeps later branch and reset refusals" {
  local preflight
  preflight='test "$(git branch --show-current)" = docs/topic'
  _check_command_text "$(printf '%s\n' "$preflight" 'git branch --delete --force topic')"
  [ "$status" -eq 2 ]
  _check_command_text "$(printf '%s\n' "$preflight" 'git reset --hard')"
  [ "$status" -eq 2 ]
}

@test "a dynamic or nonleading branch comparison keeps conservative matching" {
  local status_check literal
  status_check='test -z "$(git status --porcelain)"'
  literal='test "$(git branch --show-current)" = docs/topic'
  _check_command_text "$(printf '%s\n' 'test "$(git branch --show-current)" = "$branch"' "$status_check")"
  [ "$status" -eq 2 ]
  _check_command_text "$(printf '%s\n' 'set -u' "$literal" "$status_check")"
  [ "$status" -eq 2 ]
}

@test "a repo-scoped branch comparison does not change how later Git commands are read" {
  run ./tests/fixtures/guard-repo-query-timing.sh
  [ "$status" -eq 0 ]
}

@test "ordinary quoted text can mention Git branch deletion" {
  _check_command_text "echo 'A note about git branch -D demo'"
  [ "$status" -eq 0 ]
}

@test "a quoted jq argument can mention Git branch deletion" {
  _check_command_text "jq -n --arg note 'A note about git branch -D demo' '\$note'"
  [ "$status" -eq 0 ]
}

@test "quoted command substitutions still count as executable input" {
  _check_command_text 'echo "$(git branch -D demo)"'
  [ "$status" -eq 2 ]
}

@test "repo-scoped comparisons leave later destructive statements visible" {
  local text
  text="$(printf '%s\n' 'repo=/tmp/example-tooling' '[ "$(git -C "$repo" branch --show-current)" = main ]' 'git branch -D demo')"
  _check_command_text "$text"
  [ "$status" -eq 2 ]
  _check_command_text '[ "$(git -C "$repo" branch --show-current)" = main ];git branch --delete --force demo'
  [ "$status" -eq 2 ]
}

@test "#1095 blocks variable delete flags with and without a branch comparison" {
  local comparison='[ "$(git -C "$repo" branch --show-current)" = main ]' text
  local failures=0
  for text in \
    "$comparison;"' f=-D; git branch $f demo' \
    "$comparison;"' set -- -D demo; git branch "$@"' \
    "$comparison;"' git branch "$f" demo' \
    'f=-D; git branch $f demo' \
    'git -C "$repo" update-ref "$flag" "$ref"' \
    'git update-ref "$@"' \
    'git branch demo "$flag"'; do
    _check_command_text "$text"
    if [ "$status" -ne 2 ]; then
      echo "expected 2, got $status for $text"
      failures=$((failures + 1))
    fi
  done
  [ "$failures" -eq 0 ]
}

@test "#1095 keeps branch queries and a single branch name safe" {
  local text
  for text in \
    '[ "$(git -C "$repo" branch --show-current)" = main ]; git branch --show-current' \
    'git branch $name' \
    'git branch "$name"; echo done' \
    'git branch --list "$pattern"' \
    'git branch --contains "$commit"' \
    'git branch -- "$name" HEAD'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "unexpected block for $text: $output"; return 1; }
  done
}

@test "#1095 distinguishes literal dollar signs from parameters" {
  _check_command_text "git branch '\$name' HEAD"
  [ "$status" -eq 0 ]
  _check_command_text "echo 'git branch \$flag demo'"
  [ "$status" -eq 0 ]
}

@test "Git guard allows a literal GitHub issue body with its long flag" {
  _check_command_text "gh issue create --title 'Synthetic' --body 'A note about git branch -D topic'"
  [ "$status" -eq 0 ]
}

@test "Git guard allows a literal GitHub issue body with its short flag" {
  _check_command_text 'gh issue create --title "Synthetic" -b "A note about git branch -D topic"'
  [ "$status" -eq 0 ]
}

@test "Git guard allows a literal GitHub issue body joined to its flag" {
  _check_command_text 'gh issue create --title "Synthetic" --body="A note about git branch -D topic"'
  [ "$status" -eq 0 ]
}

@test "Git guard keeps executable input in and after a GitHub issue body" {
  _check_command_text 'gh issue create --title "Synthetic" --body "$(git branch -D synthetic-topic)"'
  [ "$status" -eq 2 ]
  _check_command_text "gh issue create --title 'Synthetic' --body 'A note'; git branch -D synthetic-topic"
  [ "$status" -eq 2 ]
  _check_command_text 'gh issue create --title "$(git branch -D synthetic-topic)" --body "A note"'
  [ "$status" -eq 2 ]
  _check_command_text 'gh issue create --body $"A note about git branch -D synthetic-topic"'
  [ "$status" -eq 2 ]
}

# Issue #761: prose that names the branch delete is data. Only a parsed Git
# call that deletes a branch counts.
@test "#761 allows prose that names the branch delete" {
  local text
  for text in \
    'gh issue comment 5 --body "The hook blocks git branch -D in text"' \
    'gh pr comment 5 --body "Run git branch -d topic, then rm -rf build"' \
    'gh issue create -- --body "A note about git branch -D synthetic-topic"' \
    "printf '%s\n' \"git branch -D topic\" > notes.md" \
    'git commit -m "fix: stop git branch -D false matches"' \
    'git log --grep "git branch -D"' \
    'git branch -d topic && ls -f' \
    "$(printf "gh issue create --title x --body-file - <<'EOF'\nUse git branch -D topic after merge.\nEOF")" \
    "$(printf "git commit -F - <<'EOF'\nfix: stop matching git branch -D in text\nEOF")" \
    "$(printf "cat >> notes.md <<'EOF'\ngit branch -D topic\nEOF")"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "expected pass, got $status: $text"; return 1; }
  done
}

@test "#761 still blocks a real or hidden branch delete" {
  local text
  for text in \
    'git branch -D topic' \
    'git branch -d topic -f' \
    'git commit -m x && git branch -D topic' \
    'bash -c "git branch -D topic"' \
    'eval "git branch -D topic"' \
    'echo "git branch -D topic" | bash' \
    'command git branch -D topic' \
    'f() { git branch -D topic; }; f' \
    "git config alias.zap '!git branch -D topic'" \
    "gh alias set zap --shell 'git branch -D topic'" \
    "git branch \$'-D' topic" \
    'git branch -d topic $(echo -f)' \
    'echo "git branch -D topic" > /dev/fd/3' \
    'git branch -d topic; rm -rf build' \
    "$(printf "gh issue create --title x --body-file - <<EOF\n\$(git branch -D topic)\nEOF")" \
    "$(printf "cat <<'EOF' | sh\ngit branch -D topic\nEOF")"; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

@test "ignores inert quoted heredoc prose" {
  local text
  text=$(printf "cat <<'NOTE'\ngit branch -D topic\nNOTE\n")
  _check_command_text "$text"
  [ "$status" -eq 0 ]
}

@test "still blocks a destructive command after an inert heredoc" {
  local text
  text=$(printf "cat <<'NOTE'\nexample text\nNOTE\ngit reset --hard\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "a here-string must not hide following commands" {
  local text
  text=$(printf "cat <<<'NOTE'\ngit reset --hard\nNOTE\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "heredoc-like text in a quoted argument must not hide commands" {
  local text
  text=$(printf "echo \"<<'NOTE'\"\ngit reset --hard\nNOTE\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "unquoted heredoc substitutions remain visible to the guard" {
  local text
  text=$(printf 'cat <<NOTE\n$(git reset --hard)\nNOTE\n')
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "nested quotes in substitutions cannot hide a following command" {
  local text
  text=$(printf 'echo "$(printf "<<\047NOTE\047")"\ngit reset --hard\nNOTE\n')
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "a nested heredoc spelling inside an unquoted body cannot hide a command" {
  local text
  text=$(printf 'cat <<PLAIN\ncat <<\047NOTE\047\nPLAIN\ngit reset --hard\nNOTE\n')
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "comments cannot open a heredoc that hides a command" {
  local text
  text=$(printf '# cat <<\047NOTE\047\ngit reset --hard\nNOTE\n')
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "multiple quoted heredocs leave later executable commands visible" {
  local text
  text=$(printf 'cat <<\047FIRST\047 <<"SECOND"\ngit branch -D prose\nFIRST\ngit reset --hard\nSECOND\n')
  _check_command_text "$text"
  [ "$status" -eq 0 ]
}

@test "deployed git guard links its inert-text helper" {
  local scratch="$BATS_TEST_TMPDIR/deployed-home" payload text
  mkdir -p "$scratch"
  run env HOME="$scratch" CHEZMOI_SOURCE_DIR="$BATS_TEST_DIRNAME/.." \
    bash .chezmoiscripts/run_after_agent-hooks.sh
  [ "$status" -eq 0 ]
  [ -L "$scratch/.config/dotfiles/hooks/plain-document-write.jq" ]
  [ -L "$scratch/.config/dotfiles/hooks/python-document-boundaries.py" ]
  text=$(printf "cat <<'NOTE'\ngit branch -D topic\nNOTE\n")
  payload=$(jq -n --arg command "$text" '{tool_input: {command: $command}}')
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$scratch/.config/dotfiles/hooks/block-dangerous-git.sh"
  [ "$status" -eq 0 ]
  text="gh issue create --title 'Résumé' --body 'A note about git branch -D topic'"
  payload=$(jq -n --arg command "$text" '{tool_input: {command: $command}}')
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$scratch/.config/dotfiles/hooks/block-dangerous-git.sh"
  [ "$status" -eq 0 ]
}

@test "missing inert-text parser keeps quoted heredocs blocked until restored" {
  local scratch="$BATS_TEST_TMPDIR/missing-parser" payload text
  mkdir -p "$scratch"
  cp -R agent-hooks "$scratch/agent-hooks"
  rm "$scratch/agent-hooks/plain-document-write.jq"
  text=$(printf "cat <<'NOTE'\ngit branch -D prose\nNOTE\n")
  payload=$(jq -n --arg command "$text" '{tool_input: {command: $command}}')
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$scratch/agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 2 ]
  cp agent-hooks/plain-document-write.jq "$scratch/agent-hooks/plain-document-write.jq"
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$scratch/agent-hooks/block-dangerous-git.sh"
  [ "$status" -eq 0 ]
}

@test "quoted heredoc input to a shell remains executable" {
  local text
  text=$(printf "bash <<'NOTE'\ngit reset --hard\nNOTE\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "quoted heredoc piped to a shell remains executable" {
  local text
  text=$(printf "cat <<'NOTE' | bash\ngit reset --hard\nNOTE\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "arithmetic shifts cannot masquerade as heredocs" {
  local text
  text=$(printf "(( 1 << 'NOTE' ))\ngit reset --hard\nNOTE\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "an emoji before a following executable command cannot shift the filter" {
  local text
  text=$(printf "cat <<'NOTE'\n📄 safe text\nNOTE\ngit reset --hard\n")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "plain document output may contain an otherwise blocked example" {
  local text
  text=$(printf "cat > %s/notes.md <<'NOTE'\ngit reset --hard\nNOTE\n" "$BATS_TEST_TMPDIR")
  _check_command_text "$text"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/notes.md" ]
}

@test "document output to a named pipe keeps the conservative check" {
  local text
  mkfifo "$BATS_TEST_TMPDIR/notes.md"
  text=$(printf "cat > %s/notes.md <<'NOTE'\ngit reset --hard\nNOTE\n" "$BATS_TEST_TMPDIR")
  _check_command_text "$text"
  [ "$status" -eq 2 ]
}

@test "an unavailable parser keeps the conservative check" {
  local text
  shfmt() { return 1; }
  export -f shfmt
  text=$(printf "cat <<'NOTE'\ngit reset --hard\nNOTE\n")
  _check_command_text "$text"
  unset -f shfmt
  [ "$status" -eq 2 ]
}

# Issue #502: with a shell expansion, "branch" and a delete-like flag count only
# inside one git invocation, not anywhere in the command.
@test "#502 allows a commit message with prose next to a shell expansion" {
  _check_command_text 'd=$(mktemp -d) && git commit -m "keep the branch head" -q'
  [ "$status" -eq 0 ]
}

@test "#502 allows a branch create next to an unrelated substitution and -m" {
  _check_command_text 'git commit -q -m init && git branch tmpx && tool run -m x "$(cat p.txt)"'
  [ "$status" -eq 0 ]
}

@test "#502 allows a search over the hook whose pattern mentions branch and -D" {
  _check_command_text 'rg -n "branch" ${HOOK_DIR}/block.sh -D'
  [ "$status" -eq 0 ]
}

@test "#502 still blocks a force delete next to a substitution" {
  _check_command_text 'x=$(pwd) && git branch -D topic'
  [ "$status" -eq 2 ]
}

@test "#502 still blocks a substituted git word" {
  _check_command_text '$(command -v git) branch -D topic'
  [ "$status" -eq 2 ]
}

@test "#502 still blocks a substituted branch word" {
  _check_command_text 'git $(echo branch) -D topic'
  [ "$status" -eq 2 ]
}

@test "#502 still blocks git -C with a substituted dir" {
  _check_command_text 'git -C "$(pwd)" branch --delete --force topic'
  [ "$status" -eq 2 ]
}

@test "#502 still blocks a rewritten flag after branch" {
  _check_command_text 'git branch ${FLAG} topic'
  [ "$status" -eq 2 ]
}

@test "missing empty and malformed command inputs block explicitly" {
  for payload in '{}' '{"tool_input":{"command":""}}' 'not-json'; do
    run bash -c 'printf "%s" "$1" | ./agent-hooks/block-dangerous-git.sh' _ "$payload"
    [ "$status" -eq 2 ] || { echo "expected block for invalid input; got $status"; return 1; }
    [[ "$output" == *"BLOCKED: missing or invalid command input."* ]]
  done
}

@test "allows safe branch and quoted document creation" {
  local command
  command="$(<"$BATS_TEST_DIRNAME/fixtures/guard-safe-document.sh.txt")"
  _check_command_text "$command"
  [ "$status" -eq 0 ] || { echo "guard returned $status: $output"; return 1; }
}

@test "literal document boundary keeps destructive commands visible" {
  local command
  command="$(<"$BATS_TEST_DIRNAME/fixtures/guard-unsafe-document.sh.txt")"
  _check_command_text "$command"
  [ "$status" -eq 2 ]
  command="$command && git branch -D main"
  _check_command_text "$command"
  [ "$status" -eq 2 ]
}

@test "executable Python heredoc does not qualify as a literal writer" {
  local command
  command="$(<"$BATS_TEST_DIRNAME/fixtures/guard-executable-document.sh.txt")"
  _check_command_text "$command"
  [ "$status" -eq 2 ]
}

# Issue #880: the guard reads parsed command words, so quoted data never
# matches, and it closes five gaps that skill text assumed were guarded.
_guard_in() {
  local payload
  payload=$(jq -n --arg command "$2" --arg cwd "$1" '{tool_input: {command: $command}, cwd: $cwd}')
  run bash -c 'printf "%s" "$1" | ./agent-hooks/block-dangerous-git.sh' _ "$payload"
}

_guard_repo() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  mkdir -p "$1"
  git -C "$1" init -q -b main
  git -C "$1" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m one
}

@test "#880 quoted data that names dangerous Git commands passes" {
  local text
  for text in \
    "echo 'do not run git reset --hard or git stash drop'" \
    "jq -n --arg note 'git stash drop, git push --force, git clean -fd' '\$note'" \
    'git commit -m "never git push --force or git stash"' \
    "gh pr create --title x --body 'git commit --allow-empty re-triggers CI'"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

@test "#880 a quoted heredoc that names dangerous Git commands passes" {
  _check_command_text "$(printf "cat <<'NOTE'\ngit stash drop\ngit push --force\nNOTE\n")"
  [ "$status" -eq 0 ]
  _check_command_text "$(printf 'git commit -m "$(cat <<\047EOF\047\nfix: stop git stash drop\nEOF\n)"\n')"
  [ "$status" -eq 0 ]
}

@test "#880 text run by a shell or interpreter keeps the conservative scan" {
  local text
  for text in \
    "bash -c 'git stash drop'" \
    "python3 -c \"import os; os.system('git push --force')\"" \
    "$(printf "while read -r l; do \$l; done <<'E'\ngit stash drop\nE\n")" \
    "$(printf "bash <<'E'\ngit stash\nE\n")" \
    'echo "$(git stash drop)"'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

@test "#880 quoted arguments of a command that may run them stay visible" {
  local text
  for text in \
    "awk 'BEGIN{system(\"git stash drop\")}'" \
    "make X='git reset --hard'" \
    "git -c alias.x='!git stash drop' x"; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

@test "#880 a heredoc written to a named pipe keeps the conservative scan" {
  mkfifo "$BATS_TEST_TMPDIR/pipe.md"
  _check_command_text "$(printf "cat > %s/pipe.md <<'NOTE'\ngit stash drop\nNOTE\n" "$BATS_TEST_TMPDIR")"
  [ "$status" -eq 2 ]
}

@test "#880 bare git stash blocks with a fix hint" {
  local text
  for text in 'git stash' 'git stash -u' 'git stash push' 'git -C . stash'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    [[ "$output" == *'git stash push -u -m "<unique-tag>"'* ]]
  done
}

@test "#1558 no global option hides a refused git command" {
  local option refused text
  for option in \
    '' '-C .' '--no-pager' '-P' '--git-dir .git' '--git-dir=.git' '--work-tree .' \
    '--namespace x' '--bare' '--literal-pathspecs' '-c a.b=c' '--config-env a.b=HOME' \
    '--config-env=a.b=HOME' '--attr-source HEAD' '--attr-source=HEAD' '--exec-path=/tmp' \
    '--list-cmds=x' '--new-option' '--new-option value' "-c user.name='A B'" '-C "a b"'; do
    for refused in 'reset --hard' 'clean -f' 'checkout .' 'restore .' 'stash' \
      'stash drop' 'stash clear' 'push --force' 'push -f origin x' \
      'commit --allow-empty -m x' 'branch -D no-such-topic'; do
      # An unknown folder has no HEAD to prove that the empty commit is not the
      # first. The branch check does not read a quoted path with a space (#1555).
      case "$option|$refused" in '-C "a b"|commit'*|'-C "a b"|branch'*) continue ;; esac
      text="git $option $refused"
      _check_command_text "$text"
      [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    done
  done
}

@test "#1558 harmless commands with global options stay allowed" {
  local text
  for text in \
    'git -c user.name=x commit -m x' \
    'git -c color.ui=never log' \
    'git -c core.pager=cat diff' \
    "git -c user.name='A B' commit -m x" \
    "git -C . commit -m 'never push --force'" \
    'git -C . status' \
    'git --no-pager log --oneline' \
    'git --attr-source HEAD diff' \
    'git --config-env=a.b=HOME log' \
    'git --exec-path=/tmp status' \
    'git --git-dir=.git log --grep=reset' \
    'git -c a.b=c stash list' \
    'git -c a.b=c reset HEAD~1' \
    'git -c a.b=c restore --staged .'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

@test "#1558 aliases and quoted values do not hide a refused command" {
  local text
  for text in \
    "git -c alias.x='reset --hard' x" \
    'git -c alias.x=reset x --hard' \
    "git -c Alias.x='stash drop' x" \
    "git -c alias.x='push --force' x" \
    "git -C . -c alias.x='clean -f' x" \
    "sudo git -c alias.x='reset --hard' x" \
    "bash -c 'git -c alias.x=reset x --hard'" \
    "git -c alias.x='!git reset --hard' x" \
    "git -c alias.x='-c a.b=c reset --hard' x" \
    'git --git-dir="a b" reset --hard' \
    'git --work-tree="a b" push --force' \
    'git -c user.name="Jane (bot)" push --force' \
    'git -c user.name="a;b" reset --hard' \
    'git -c user.name="a|b" clean -f' \
    'git -c user.name="a & b" stash drop' \
    'git -c user.name=Jane\ \(bot\) push --force' \
    'git -C "a (b)" reset --hard' \
    'git -c user.name="Jane
Doe" push --force' \
    'cd $legit/.git && git commit --allow-empty -m x'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

@test "#1558 harmless aliases and quoted values stay allowed" {
  local text
  for text in \
    "git -c alias.l='log --oneline' l" \
    'git -c alias.l=log l' \
    "git -c alias.s='stash list' s" \
    'git --git-dir="a b" log --grep=reset' \
    'git -c user.name="Jane (bot)" commit -m x' \
    'git -c user.name="Jane (bot)" log --grep reset' \
    'git -C "a (b)" push origin topic-x' \
    'git -c user.name="a;b" commit -m "never push --force"'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

@test "#880 git stash drop and clear block" {
  local text
  for text in 'git stash drop' 'git stash drop stash@{0}' 'git stash clear'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    [[ "$output" == *"shared by every worktree"* ]]
  done
}

@test "#880 a tagged stash and read-only stash commands pass" {
  local text
  for text in 'git stash push -u -m "sprint-tag"' 'git stash list' 'git stash show -p' 'git stash apply abc1234'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

@test "#880 a plain force push blocks with a lease hint" {
  local text
  for text in 'git push --force origin main' 'git push -f' 'git push origin +main'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    [[ "$output" == *"--force-with-lease=<branch>:<expected-oid>"* ]]
  done
}

@test "#880 pull, merge and push block when HEAD shares no commit with the default branch" {
  local repo="$BATS_TEST_TMPDIR/replaced" text
  _guard_repo "$repo"
  git -C "$repo" checkout -q --orphan fresh
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m new
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  git -C "$repo" checkout -q main
  for text in 'git pull' 'git merge fresh' 'git push origin main' "git -C $repo push"; do
    _guard_in "$repo" "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    [[ "$output" == *"replaced history"* ]]
  done
  _guard_in "$BATS_TEST_TMPDIR" "cd $repo && git pull"
  [ "$status" -eq 2 ]
}

@test "#880 pull, merge and push pass with shared history" {
  local repo="$BATS_TEST_TMPDIR/shared" text
  _guard_repo "$repo"
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m two
  for text in 'git pull --ff-only' 'git merge origin/main' 'git push -u origin feat/x' 'git push --force-with-lease=main:abc1234 origin main'; do
    _guard_in "$repo" "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

# A git that answers with $2 for the calls that match $1, until the second
# history lookup. It has no shebang line, so the guard takes it as a real git.
_flaky_git() {
  export REAL_GIT FLAKY_FAIL="$1" FLAKY_STATUS="$2" FLAKY_COUNT="$BATS_TEST_TMPDIR/lookups"
  REAL_GIT="$(type -P git)"
  : >"$FLAKY_COUNT"
  mkdir -p "$BATS_TEST_TMPDIR/flaky"
  cat >"$BATS_TEST_TMPDIR/flaky/git" <<'SH'
case "$*" in *--abbrev-ref*) echo x >>"$FLAKY_COUNT" ;; esac
if [ "$(wc -l <"$FLAKY_COUNT")" -lt 2 ]; then
  case "$*" in $FLAKY_FAIL) exit "$FLAKY_STATUS" ;; esac
  case "$*" in ${FLAKY_ALSO:-none}) exit "$FLAKY_STATUS" ;; esac
fi
exec "$REAL_GIT" "$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/flaky/git"
}

_replaced_repo() {
  _guard_repo "$1"
  git -C "$1" update-ref refs/remotes/origin/main HEAD
  git -C "$1" checkout -q --orphan fresh
  git -C "$1" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m new
}

@test "#1619 each call checks its own literal repository including fallback refs" {
  local good="$BATS_TEST_TMPDIR/good" other="$BATS_TEST_TMPDIR/other repo" text
  _guard_repo "$good"
  _replaced_repo "$other"
  for text in "git push && git --git-dir='$other/.git' push" \
    "git -C .. -C 'other repo' push" \
    "cd '$other' && (cd '$good' && git status) && git push" \
    "git -C .. --git-dir 'other repo/.git' pull" \
    "git --git-dir='$other/.git' merge main"; do
    _guard_in "$good" "$text"
    [ "$status" -eq 2 ] && [[ "$output" == *"replaced history"* ]] || { echo "$text: $output"; return 1; }
  done
}

@test "#1619 history options apply to every query in their own call" {
  local repo="$BATS_TEST_TMPDIR/shared" replacement
  _replaced_repo "$repo"
  replacement=$(git -C "$repo" -c user.name=t -c user.email=t@example.com \
    commit-tree HEAD^{tree} -p origin/main -m linked)
  git -C "$repo" replace HEAD "$replacement"
  _guard_in "$repo" 'git push'
  [ "$status" -eq 0 ]
  _guard_in "$repo" 'git push && git --no-replace-objects push'
  [ "$status" -eq 2 ]
  [[ "$output" == *"replaced history"* ]]
}

@test "#1619 unknown push context has one recovery step" {
  local repo="$BATS_TEST_TMPDIR/shared" text
  _guard_repo "$repo"
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  for text in 'GIT_DIR="$folder" git push' 'git --git-dir="$folder" push' \
    'git --config-env=core.worktree=DIR push' 'git config core.worktree elsewhere && git push' \
    'git -c core.worktree=elsewhere push' 'git switch --orphan topic && git push' \
    'git checkout --orphan topic && git push' 'git update-ref HEAD main && git push' \
    'git replace HEAD main && git push' 'git filter-branch HEAD && git push' \
    'git push && git reset HEAD~1 && git push'; do
    _guard_in "$repo" "$text"
    [ "$status" -eq 2 ] && [[ "$output" == *"Run git push separately"* ]] || { echo "$text: $output"; return 1; }
  done
}

@test "#1619 routine preparation and unresolved folders still allow pushes" {
  local repo="$BATS_TEST_TMPDIR/shared" text
  _guard_repo "$repo"
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  for text in 'git fetch && git push' 'git pull && git push' 'git rebase main && git push' \
    'git am patch && git push' 'git cherry-pick topic && git push' 'git revert HEAD && git push' \
    'git bisect reset && git push' 'git remote get-url origin && git push' \
    'git switch main && git push' 'git checkout -b topic && git push' \
    'git switch -c topic main && git push' 'git checkout -- file && git push' \
    'git -C "$folder" push' 'cd "$folder" && git push'; do
    _guard_in "$repo" "$text"
    [ "$status" -eq 0 ] || { echo "$text: $output"; return 1; }
  done
}

@test "#1619 branch changes select the pushed ancestry only in that worktree" {
  local repo="$BATS_TEST_TMPDIR/repo" text
  _replaced_repo "$repo"
  git -C "$repo" worktree add -q -b linked ../linked main
  for text in 'git switch main' 'git checkout -b topic main' 'git switch -c topic origin/main'; do
    _guard_in "$repo" "$text && git push"
    [ "$status" -eq 0 ] || { echo "$text: $output"; return 1; }
  done
  git -C "$repo" checkout -q main
  for text in 'git push && git switch fresh' 'git checkout fresh' 'git switch -c topic fresh' \
    'git checkout -b topic fresh' 'git switch fresh && git checkout -- file' \
    'git switch fresh && git switch -c topic' 'git switch fresh && git -C ../linked switch linked'; do
    _guard_in "$repo" "$text && git push"
    [ "$status" -eq 2 ] && [[ "$output" == *"replaced history"* ]] || { echo "$text: $output"; return 1; }
  done
}

@test "#1619 ordinary pushes keep their history check" {
  local repo="$BATS_TEST_TMPDIR/shared" text
  _guard_repo "$repo"
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  git -C "$repo" worktree add -q -b topic ../linked
  for text in 'git push' 'git -C ../shared push' 'git commit -m update && git push' \
    'git merge --no-edit origin/main && git push' \
    'git status && git push' 'git -c user.name=Example push' 'git push && git push'; do
    _guard_in "$BATS_TEST_TMPDIR/linked" "$text"
    [ "$status" -eq 0 ] || { echo "$text: $output"; return 1; }
  done
}

@test "#2869 a history lookup with no definite answer is asked again" {
  local repo="$BATS_TEST_TMPDIR/replaced" case_
  _replaced_repo "$repo"
  # A timeout, a signal and another status, for every call and for the ref lookup.
  for case_ in '*:124' '*:137' '*:1' 'show-ref*:124' 'show-ref*:137' 'show-ref*:128'; do
    _flaky_git "${case_%:*}" "${case_##*:}"
    PATH="$BATS_TEST_TMPDIR/flaky:$PATH" _guard_in "$repo" "git push; git push"
    [ "$status" -eq 2 ] || { echo "passed after $case_: $output"; return 1; }
    [[ "$output" == *"replaced history"* ]] || { echo "$case_: $output"; return 1; }
  done
}

@test "#2869 a failed diagnostic call does not let one push through" {
  local repo="$BATS_TEST_TMPDIR/replaced" pattern
  _replaced_repo "$repo"
  for pattern in '*--git-dir*' '*--verify HEAD*'; do
    _flaky_git "$pattern" 124
    PATH="$BATS_TEST_TMPDIR/flaky:$PATH" _guard_in "$repo" "git push"
    [ "$status" -eq 2 ] || { echo "passed when $pattern failed: $output"; return 1; }
    [[ "$output" == *"replaced history"* ]] || { echo "$pattern: $output"; return 1; }
  done
}

@test "#2869 an answer from the fallback after a lookup error is asked again" {
  local repo="$BATS_TEST_TMPDIR/replaced" case_
  _replaced_repo "$repo"
  # origin/main has no shared commit, origin/master has one.
  git -C "$repo" update-ref refs/remotes/origin/master HEAD
  for case_ in 'show-ref*origin/main:124' 'symbolic-ref*:137' '*--abbrev-ref*:124'; do
    _flaky_git "${case_%:*}" "${case_##*:}"
    [ "${case_%:*}" = 'show-ref*origin/main' ] || export FLAKY_ALSO='show-ref*origin/main'
    PATH="$BATS_TEST_TMPDIR/flaky:$PATH" _guard_in "$repo" "git push; git push"
    unset FLAKY_ALSO
    [ "$status" -eq 2 ] || { echo "passed after $case_: $output"; return 1; }
    [[ "$output" == *"replaced history"* ]] || { echo "$case_: $output"; return 1; }
  done
}

@test "#2869 a subshell that changes the folder is checked in that folder" {
  local repo="$BATS_TEST_TMPDIR/replaced" good="$BATS_TEST_TMPDIR/good"
  _replaced_repo "$repo"
  _guard_repo "$good"
  git -C "$good" update-ref refs/remotes/origin/main HEAD
  _guard_in "$good" "git push; (cd $repo && git push)"
  [ "$status" -eq 2 ]
  [[ "$output" == *"replaced history"* ]]
}

@test "#2869 a variable in cd does not drop the checks around it" {
  local repo="$BATS_TEST_TMPDIR/replaced" good="$BATS_TEST_TMPDIR/good" text
  _replaced_repo "$repo"
  _guard_repo "$good"
  git -C "$good" update-ref refs/remotes/origin/main HEAD
  for text in "cd \"\$DIR\" && git -C $repo push" "git -C $repo push; cd \"\$DIR\" && git push"; do
    _guard_in "$good" "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    [[ "$output" == *"replaced history"* ]]
  done
}

# agentbrew#2869: each history check starts git. A text that names push on many
# lines started up to three of them for each line outside a clone with origin,
# and the guard passed its time limit.
@test "#2869 history checks ask git once for each folder, also when they pass" {
  local repo="$BATS_TEST_TMPDIR/no-origin" plain="$BATS_TEST_TMPDIR/plain" unborn="$BATS_TEST_TMPDIR/unborn" dir text i
  _guard_repo "$repo"
  mkdir -p "$plain"
  git init -q "$unborn"
  text=$'python3 - <<\'EOF\'\n'
  for i in 1 2 3 4 5 6 7 8 9 10; do text+=$'x = "git push"\ny = "git pull"\n'; done
  text+=$'EOF\n'
  for dir in "$plain" "$repo" "$unborn"; do
    rm -f "$BATS_TEST_TMPDIR/trace"
    GIT_TRACE="$BATS_TEST_TMPDIR/trace" _guard_in "$dir" "$text"
    [ "$status" -eq 0 ] || { echo "blocked in $dir: $output"; return 1; }
    i="$(grep -c -e '--is-shallow-repository' "$BATS_TEST_TMPDIR/trace")"
    [ "$i" -le 2 ] || { echo "$i history checks in $dir"; return 1; }
  done
}

@test "#2869 a pass in one folder does not cover a replaced history in another" {
  local repo="$BATS_TEST_TMPDIR/replaced" plain="$BATS_TEST_TMPDIR/plain"
  _guard_repo "$repo"
  git -C "$repo" checkout -q --orphan fresh
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m new
  git -C "$repo" update-ref refs/remotes/origin/main HEAD
  git -C "$repo" checkout -q main
  mkdir -p "$plain"
  _guard_in "$plain" "git push; git push; git -C $repo push"
  [ "$status" -eq 2 ]
  [[ "$output" == *"replaced history"* ]]
}

@test "#880 an empty commit blocks, except the first commit of a new repo" {
  local repo="$BATS_TEST_TMPDIR/empty" fresh="$BATS_TEST_TMPDIR/fresh"
  _guard_repo "$repo"
  _guard_in "$repo" 'git commit --allow-empty -m "re-trigger CI"'
  [ "$status" -eq 2 ]
  [[ "$output" == *"gh run rerun"* ]]
  mkdir -p "$fresh"
  git -C "$fresh" init -q -b main
  _guard_in "$fresh" 'git commit --allow-empty -m init'
  [ "$status" -eq 0 ]
}

@test "#880 worktrees of a tooling repo go under its wt folder" {
  local root="$BATS_TEST_TMPDIR/tooling" text
  _guard_repo "$root/demo"
  export DOTFILES_TOOLING_ROOT="$root"
  for text in 'git worktree add /tmp/elsewhere -b x' 'git worktree add "$WT" -b x' 'git worktree add ../../outside'; do
    _guard_in "$root/demo" "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
    [[ "$output" == *"~/apps/tooling/wt/"* ]]
  done
  for text in "git worktree add $root/wt/demo-x -b x" 'git worktree add ../wt/demo-y -b y' 'git worktree list'; do
    _guard_in "$root/demo" "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
  _guard_repo "$BATS_TEST_TMPDIR/other"
  _guard_in "$BATS_TEST_TMPDIR/other" 'git worktree add /tmp/elsewhere -b x'
  [ "$status" -eq 0 ]
}

@test "#880 restore and checkout block only a whole-tree discard" {
  local text
  for text in 'git restore --staged .' 'git checkout .github/workflows/ci.yml' 'git checkout main'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
  for text in 'git restore --staged --worktree .' 'git checkout -- .' 'git -C . reset --hard HEAD' 'git clean -df'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

# Issue #1514 names three text-only shapes: a note, a search and a loop that
# reads the current branch. Each passing shape below has a twin with a real
# delete, so the pair breaks if the guard gets tighter or looser.
# shellcheck disable=SC2016
@test "#1514 a note, a search and a branch-reading loop pass" {
  local text
  for text in \
    $'cat > notes.md <<\'EOF\'\ngit branch -D topic\nEOF\ngit add notes.md' \
    'grep -rn "git branch -D" docs | head -5' \
    'for r in a b; do ls -d "$r"; echo "$(git -C "$r" branch --show-current)"; done' \
    'for r in a b; do if [ -d "$r" ]; then echo "$r $(git -C "$r" branch --show-current)"; fi; done' \
    'b=$(git branch --show-current); rm -f "/nonexistent/$b.log"'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "expected pass, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1514 a real delete inside the same shapes stays blocked" {
  local text
  for text in \
    $'cat > notes.md <<\'EOF\'\nnote\nEOF\ngit branch -D topic' \
    $'cat > run.sh <<\'EOF\'\ngit branch -D topic\nEOF\nbash run.sh' \
    'grep -rn x docs | xargs git branch -D' \
    'for r in a b; do ls -d "$r"; git -C "$r" branch -D topic; done' \
    'for r in a b; do echo "$(git -C "$r" branch -D topic)"; done' \
    'b=$(git branch --show-current); git branch -D "$b"'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# Issue #1538: a note body is data, whatever commands follow it.
# shellcheck disable=SC2016
@test "#1538 a quoted note stays data when more commands follow" {
  local text tail_cmds
  tail_cmds='python3 p.py x n.md 2>&1 | tail -1; timeout 60 orca agent send d5ff "text" --json </dev/null | jq -r .result.status'
  for text in \
    $'cat > n.md <<\'EOF\'\n**A branch `gh\nEOF\n'"$tail_cmds" \
    $'cat > n.md <<\'EOF\'\n- `git reset --hard` drops work; **never** run it.\nEOF\n'"$tail_cmds" \
    $'git commit -F - <<\'EOF\'\nfix: review\n\nThe `git stash drop` call | tail is unsafe.\nEOF\npython3 p.py 2>&1 | tail -1' \
    $'gh pr comment 5 --body-file - <<\'EOF\'\n**Review**: `git push --force` and `git branch -D x` are risky.\nEOF\norca agent send d5ff done | jq .'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "expected pass, got $status: $text: $output"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a note that a later command can run stays guarded" {
  local after text
  for after in 'bash n.md' 'sh < n.md' 'source n.md' './n.md' 'python3 n.md' \
    'python3 < n.md' 'cat n.md | python3' 'cat n.md | sh' 'eval "$(cat n.md)"' \
    'chmod +x n.md && ./n.md' 'timeout 5 bash n.md' 'awk -f n.md' \
    'cp n.md r && ./r' 'f=n.md; "$f"' 'python3 -c "exec(open(\"n.md\").read())"' \
    'git branch -D topic'; do
    text=$'cat > n.md <<\'EOF\'\ngit branch -D topic\nEOF\n'"$after"
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a note file named by a glob or a split word stays guarded" {
  local text
  for text in \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\necho ok; python3 *.md' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nchmod +x *.md && ./n*' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ncp *.md r && chmod +x r && ./r' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nfor f in *.md; do python3 "$f"; done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\npython3 < *.md' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nfind . -name \'*.md\' -exec awk -f {} \';\'' \
    $'cat > n.md <<\'EOF\'\nimport os\nos.system(\'git reset --hard\')\nEOF\necho ok; python3 *.md' \
    $'cat > n.md <<\'EOF\'\nimport os\nos.system(\'git reset --hard\')\nEOF\necho ok; python3 n\'\'.md' \
    $'cat > n.md <<\'EOF\'\nimport os\nos.system(\'git reset --hard\')\nEOF\necho ok; python3 n\\.md' \
    $'cat > n.md <<\'EOF\'\nimport os\nos.system(\'git reset --hard\')\nEOF\necho ok; python3 n.{md,}' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nenv n\'\'.md; chmod +x n.m\'\'d; ./n.m\\d' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\n\\sh n\\.md'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a shell spelled another way stays guarded" {
  local text
  for text in \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\n/bin/?h *.md' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B | \\sh' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B | b\\ash' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B | timeout 9 \\sh' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B | /bin/?h'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a message piped to an interpreter stays guarded" {
  local text
  for text in \
    $'git commit -F - <<\'EOF\'\nimport os\nos.system(\'git reset --hard\')\nEOF\ngit log -1 --format=%B | python3' \
    $'git commit -F - <<\'EOF\'\nsystem(\'git reset --hard\');\nEOF\ngit log -1 --format=%B | perl' \
    $'git commit -F - <<\'EOF\'\nBEGIN{system("git reset --hard")}\nEOF\ngit log -1 --format=%B > p; awk -f p' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B | at now'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a tool that reads a note without naming it stays guarded" {
  local text
  for text in \
    $'cat > package.json <<\'EOF\'\n{"scripts": {"x": "git reset --hard"}}\nEOF\nnpm run x' \
    $'cat > CMakeLists.txt <<\'EOF\'\nexecute_process(COMMAND git reset --hard)\nEOF\ncmake .' \
    $'cat > conf.json <<\'EOF\'\n{"hooks": [ "git reset --hard" ]}\nEOF\nnpx hooks-runner'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 exec behind another word stays guarded" {
  local text
  for text in \
    $'command exec > >(python3)\ncat <<\'EOF\'\nimport os; os.system(\'git reset --hard\')\nEOF' \
    $'builtin exec > >(python3)\ncat <<\'EOF\'\nimport os\nos.system(\'git reset --hard\')\nEOF'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a command beside a note that writes a file stays guarded" {
  local text
  for text in \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ncat n.md > r.sh; ./r.sh' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nhead -n 9 n.md > r && chmod +x r && ./r' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ncat n.md >> ~/.zshrc; . ~/.zshrc' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ngit mv n.md r; ./r' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B > r; ./r' \
    $'git commit -F - <<\'EOF\'\ngit reset --hard\nEOF\ngit log -1 --format=%B --output=r; ./r'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1538 a folder variable set after the loop word stays guarded" {
  local text
  for text in \
    $'for d in x*; do export d=\'x branch -D t\'; echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done' \
    $'for d in x*; do declare d=\'x branch -D t\'; echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done' \
    $'for d in x*; do readonly d=\'x branch -D t\'; echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done' \
    $'d=; for d in x*; do : ${d:=\'x branch -D t\'}; echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done' \
    $'for d in x\\ branch\\ -D\\ t; do echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

@test "#1538 a .json note beside another command stays guarded" {
  local text
  for text in \
    $'cat > lefthook.json <<\'EOF\'\ngit reset --hard\nEOF\ntimeout 60 git commit -m x' \
    $'cat > .lintstagedrc.json <<\'EOF\'\ngit reset --hard\nEOF\ntimeout 90 git push' \
    $'cat > package.json <<\'EOF\'\ngit reset --hard\nEOF\ntimeout 90 gh pr create --title t --body b' \
    $'cat > package.json <<\'EOF\'\ngit reset --hard\nEOF\ngit commit -m x && orca agent send a done' \
    $'cat > lefthook.json <<\'EOF\'\ngit reset --hard\nEOF\ngit commit -m x; python3 x.py'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

@test "#1538 each closed-list rule keeps the note guarded" {
  local text
  for text in \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nprintf -v x y\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ngit -c a.b=c status\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ngit push origin :topic\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ngh pr merge 5\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nX=1 ls\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\nls &\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\norca terminal send a\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\norca agent stop a\norca agent send a done' \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\ntimeout -k 5 orca agent send a b\norca agent send a done'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

@test "quoted chat text can mention a branch and a later compiler flag" {
  _check_command_text $'orca agent send a "$(cat <<\'E\'\nCheck git branch first.\nBuild with -DDEBUG next.\nE\n)"'
  [ "$status" -eq 0 ]
}

@test "quoted review text can discuss the branch and base" {
  _check_command_text $'gh pr review 7 --comment --body "$(cat <<\'E\'\nCompare git branch with the `base` revision.\nE\n)"'
  [ "$status" -eq 0 ]
}

@test "a quoted note path beside a review and a send keeps prose inert" {
  _check_command_text $'cat > "review.md" <<\'E\'\nCheck git branch first.\nBuild with -DDEBUG next.\nE\ngh pr review 7 --comment --body-file review.md\norca agent send a done'
  [ "$status" -eq 0 ]
}

@test "a shell heredoc, an executable substitution and an adjacent delete stay guarded" {
  local text
  for text in \
    $'bash <<\'E\'\ngit branch -D topic\nE' \
    $'bash -c "$(cat <<\'E\'\ngit branch -D topic\nE\n)"' \
    $'orca agent send a "$(cat <<\'E\'\nnote\nE\ngit branch -D topic)"' \
    $'cat > "review.md" <<\'E\'\nnote\nE\ngit branch -D topic'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ]
  done
}

@test "#1538 a lone .json note and a note beside a send pass" {
  local text
  for text in \
    $'cat > n.md <<\'EOF\'\ngit reset --hard\nEOF\norca agent send a done' \
    $'cat > conf.json <<\'EOF\'\ngit reset --hard\nEOF'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "expected pass, got $status: $text"; return 1; }
  done
}

_note_links() {
  mkdir -p "$BATS_TEST_TMPDIR/sub"
  : > "$BATS_TEST_TMPDIR/target"
  ln -s "$BATS_TEST_TMPDIR/target" "$BATS_TEST_TMPDIR/link.md"
  ln -s "$BATS_TEST_TMPDIR/target" "$BATS_TEST_TMPDIR/sub/n.md"
}

@test "#1538 a symlink destination stays guarded, also after cd" {
  local text
  _note_links
  for text in \
    $'cd sub\ncat > n.md <<\'EOF\'\ngit reset --hard\nEOF\norca agent send a done' \
    $'cat > link.md <<\'EOF\'\ngit reset --hard\nEOF\norca agent send a done'; do
    _guard_in "$BATS_TEST_TMPDIR" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

@test "#1538 a jq failure while listing destinations refuses" {
  _note_links
  jq() {
    case "$*" in *'.destinations[]'*) return 1 ;; esac
    command jq "$@"
  }
  export -f jq
  _guard_in "$BATS_TEST_TMPDIR" $'cat > link.md <<\'EOF\'\ngit reset --hard\nEOF\norca agent send a done'
  unset -f jq
  [ "$status" -eq 2 ]
}

@test "#1514 the branch refusal says what to do when a command only names it" {
  _check_command_text 'git branch -D topic'
  [ "$status" -eq 2 ]
  [[ "$output" == *"only names the delete"*"with the file tool"*"a command of their own"* ]]
}

# A command of about $1 bytes: a harmless here-document, then $2.
_large_command() {
  local line='    let value = compute(a, b); // "quoted" $x *glob* [1]' body="" i
  for ((i = 0; i < $1 / 57; i++)); do body+="$line"$'\n'; done
  printf "cat > a.rs <<'EOF'\n%sEOF\n%s" "$body" "$2"
}

# Run the guard on $1; set status, output and cpu (processor seconds).
_guard_cpu() {
  local dir="$BATS_TEST_TMPDIR" TIMEFORMAT='%U %S'
  printf '%s' "$1" | jq -Rs '{tool_input: {command: .}}' > "$dir/payload"
  status=0
  { time ./agent-hooks/block-dangerous-git.sh < "$dir/payload" > "$dir/out" 2>&1 || status=$?; } 2> "$dir/cpu"
  output="$(cat "$dir/out")"
  cpu="$(awk '{ print $1 + $2 }' "$dir/cpu")"
}

_under() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a < b) }'; }

@test "#1557 a 20 KB here-document and a harmless git command pass in under 1 s" {
  _guard_cpu "$(_large_command 20000 'git status && git push')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  _under "$cpu" 1 || { echo "cpu=$cpu"; return 1; }
}

@test "#1557 a dangerous command after a 20 KB here-document is refused in under 1 s" {
  _guard_cpu "$(_large_command 20000 'git reset --hard')"
  [ "$status" -eq 2 ]
  [[ "$output" == *"'git reset --hard' is not permitted"* ]]
  _under "$cpu" 1 || { echo "cpu=$cpu"; return 1; }
}

@test "#1557 the guard time grows in line with the command size" {
  local small
  _guard_cpu "$(_large_command 40000 'git push')"
  [ "$status" -eq 0 ]
  small="$cpu"
  _guard_cpu "$(_large_command 80000 'git push')"
  [ "$status" -eq 0 ]
  # Twice the size: linear work doubles, quadratic work is four times.
  _under "$cpu" "$(awk -v s="$small" 'BEGIN { print 3 * s + 0.3 }')" || { echo "40k=$small 80k=$cpu"; return 1; }
}

@test "#1557 thousands of words on one line are read in under 2 s" {
  local words
  words="$(printf 'a %.0s' {1..8000})"
  _guard_cpu "git push origin $words"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  _under "$cpu" 2 || { echo "cpu=$cpu"; return 1; }
}

@test "#1557 one long line full of quotes and separators is read in under 2 s" {
  local text
  text="$(printf 'a b=c (d) "e" ~ %.0s' {1..1200})"
  _guard_cpu "echo '$text' && git push"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  _under "$cpu" 2 || { echo "cpu=$cpu"; return 1; }
  _guard_cpu "echo '$text' && git reset --hard"
  [ "$status" -eq 2 ]
}

@test "#1557 one long line full of dollar parts is read in under 2 s" {
  local part line
  for part in '$HOME' '${HOME}' "\$'a'" '$(a)' '$('; do
    line="$(for ((i = 0; i < 2300; i++)); do printf '%s ' "$part"; done)"
    _guard_cpu "echo $line git push"
    [ "$status" -eq 0 ] || { echo "$part: $output"; return 1; }
    _under "$cpu" 2 || { echo "$part: cpu=$cpu"; return 1; }
  done
}

@test "#1557 a check that dies from a signal refuses" {
  local hook signal
  # The parsed scan runs "command -v" in the guard child itself: end it there.
  command() {
    [ -z "${_guard_child-}" ] || sh -c 'kill -s "$KILL_WITH" "$PPID"'
    builtin command "$@"
  }
  export -f command
  _large_command 4000 'git reset --hard' | jq -Rs '{tool_input: {command: .}}' > "$BATS_TEST_TMPDIR/payload"
  for hook in block-dangerous-git.sh bash-hooks.sh; do
    for signal in TERM HUP ABRT; do
      run env KILL_WITH="$signal" bash -c '"$1" < "$2"' _ "./agent-hooks/$hook" "$BATS_TEST_TMPDIR/payload"
      [ "$status" -eq 2 ] || { unset -f command; echo "$hook $signal: $status $output"; return 1; }
      [[ "$output" == *"the git guard crashed (status "* ]]
    done
  done
  unset -f command
}

@test "#1557 past its own limit the guard refuses and stops what it started" {
  local hook start
  # Slow only for the git guard child; the other guards use shfmt too.
  shfmt() { [ -z "${_guard_child-}" ] || sleep 60; command shfmt "$@"; }
  export -f shfmt
  _large_command 4000 'git reset --hard' | jq -Rs '{tool_input: {command: .}}' > "$BATS_TEST_TMPDIR/payload"
  for hook in block-dangerous-git.sh bash-hooks.sh; do
    start=$SECONDS
    run env DOTFILES_GIT_GUARD_LIMIT=1 bash -c '"$1" < "$2"' _ "./agent-hooks/$hook" "$BATS_TEST_TMPDIR/payload"
    [ "$status" -eq 2 ] || { echo "$hook: $status $output"; return 1; }
    [[ "$output" == *"could not check this command within 1 s. No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>."* ]]
    # A sleep left behind would hold the output open for a minute.
    [ $((SECONDS - start)) -lt 30 ]
  done
  unset -f shfmt
}

@test "#1552 the command that rebase -x or submodule foreach runs is checked" {
  local text
  for text in \
    "git rebase -x 'git reset --hard' HEAD~1" \
    "git rebase --exec 'git stash drop' HEAD~1" \
    "git submodule foreach 'git reset --hard'" \
    "git rebase --exec='git reset --hard' HEAD~1" \
    "git rebase -ix 'git reset --hard' HEAD~1" \
    "git rebase -x'git reset --hard' HEAD~1" \
    "git -C . submodule --quiet foreach --recursive 'git clean -f'" \
    "git rebase -x 'git branch -D topic' HEAD~1" \
    "git rebase -x'git branch -D topic' HEAD~1" \
    "git submodule foreach 'git branch -D topic'"; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

@test "#1552 a harmless rebase -x or submodule foreach command passes" {
  local text
  for text in \
    "git rebase -x 'make lint' HEAD~1" \
    "git rebase -x 'make clean' HEAD~1" \
    "git submodule foreach 'git status'" \
    "git rebase main && git commit -m 'never git reset --hard'"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

@test "#1552 a variable or \$'..' in the run argument does not hide it" {
  local text
  for text in \
    'git rebase --exec="git reset --hard $x" HEAD~1' \
    'git rebase --exec="$x; git reset --hard" HEAD~1' \
    'git rebase -x"git reset --hard $(true)" HEAD~1' \
    'git rebase -ix"git reset --hard $x" HEAD~1' \
    'git rebase $opts"git reset --hard" main' \
    'git rebase "$opts"git\ reset\ --hard main' \
    "git rebase --exec \$'git reset --hard' HEAD~1" \
    "git rebase -x\$'git reset --hard' HEAD~1" \
    "git submodule foreach \$'git reset --hard'"; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

@test "#1552 a rebase onto a variable stays allowed" {
  local text
  for text in \
    'git rebase "$base"' \
    'git rebase --onto "$a" "$b"' \
    'echo $legit reset --hard' \
    "git rebase \"\$base\" && git commit -m 'never git reset --hard'"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

_expect_refused() {
  local text
  for text in "$@"; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "passed: $text"; return 1; }
  done
}

_expect_allowed() {
  local text
  for text in "$@"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "blocked: $text: $output"; return 1; }
  done
}

@test "#1555 filter-branch filters and difftool -x are checked" {
  _expect_refused \
    "git filter-branch --tree-filter 'git reset --hard' HEAD" \
    "git filter-branch --msg-filter 'git clean -f' HEAD" \
    "git difftool -y -x 'git reset --hard' HEAD~1" \
    "git difftool -yx'git reset --hard' HEAD~1" \
    "git difftool --extcmd='git stash drop' HEAD~1" \
    "git filter-branch --tree-filter 'git branch -D topic' HEAD" \
    "git difftool -x 'git branch -d topic -f' HEAD~1"
}

@test "#1555 bisect run, grep -O and for-each-repo are checked" {
  _expect_refused \
    "git bisect run 'git reset --hard'" \
    "git grep -O'git reset --hard' needle" \
    "git grep -nO'git clean -f' needle" \
    "git grep --open-files-in-pager='git reset --hard' needle" \
    'git for-each-repo --config=maintenance.repo reset --hard' \
    'git for-each-repo --config maintenance.repo --keep-going stash drop' \
    'git for-each-repo --config=maintenance.repo branch -D topic'
}

@test "#1555 stored and exported commands are checked" {
  _expect_refused \
    "git config alias.zap '!git reset --hard'" \
    "git config --global alias.zap '!git branch -d topic -f'" \
    "git config core.editor 'git reset --hard'" \
    "git config --global sequence.editor 'git clean -f'" \
    "GIT_SEQUENCE_EDITOR='git reset --hard' git rebase -i HEAD~2" \
    "export GIT_SEQUENCE_EDITOR='git stash drop'; git rebase -i HEAD~2" \
    "GIT_EDITOR='git reset --hard' git commit --amend"
}

@test "#1555 transport commands are checked" {
  _expect_refused \
    "git fetch --upload-pack='git reset --hard' origin" \
    "git fetch --upload-pack 'git clean -f' origin" \
    "git push --receive-pack='git reset --hard' origin topic" \
    "git push --exec 'git stash drop' origin topic" \
    "git archive --remote=origin --exec='git reset --hard' HEAD" \
    "git send-email --sendmail-cmd='git reset --hard' patch.diff"
}

@test "#1555 quoted option values and inline aliases do not hide a branch delete" {
  _expect_refused \
    'git -C "/tmp/a b" branch -D topic' \
    "git --git-dir='/tmp/a b/.git' branch -D topic" \
    'git --git-dir "/tmp/a b/.git" branch -d topic -f' \
    'git -C /tmp/a\ b branch -D topic' \
    "git -c alias.x='branch -D' x topic" \
    "git -c 'alias.x=branch -d -f' x topic" \
    "bash -c 'git -c alias.x=\"branch -D\" x topic'"
}

@test "#1555 a separator in a quoted -c value inside bash -c does not hide" {
  _expect_refused \
    "bash -c 'git -c user.name=\"a;b\" reset --hard'" \
    "bash -c 'git -c user.name=\"a & b\" push --force'" \
    'bash -c "git -c user.name=\"a|b\" clean -f"' \
    "sh -c 'git -C \"a (b)\" stash drop'"
}

@test "#1555 harmless forms of the same calls stay allowed" {
  _expect_allowed \
    "git filter-branch --tree-filter 'rm -f notes.txt' HEAD" \
    "git difftool -y -x 'diff -u' HEAD~1" \
    "git bisect run 'make lint'" \
    "git grep -n 'git reset --hard'" \
    "git grep -Oless needle" \
    'git for-each-repo --config=maintenance.repo fetch' \
    "git config alias.st '!git status'" \
    "git config core.editor 'code --wait'" \
    "GIT_SEQUENCE_EDITOR=: git rebase -i HEAD~2" \
    "git fetch --upload-pack=git-upload-pack origin" \
    "git push --receive-pack=git-receive-pack origin topic" \
    "git archive --remote=origin --exec=git-upload-archive HEAD" \
    "git send-email --sendmail-cmd='msmtp -t' patch.diff" \
    'git -C "/tmp/a b" branch --list' \
    "git -c alias.b='branch --list' b" \
    "bash -c 'git -c user.name=\"a;b\" log --oneline'" \
    "git commit -m \"git -c alias.x='branch -D' x topic\""
}

@test "#1555 an unreadable word without the option it could hide stays allowed" {
  _expect_allowed \
    'git push -u origin "$(git branch --show-current)" && gh pr create --title t --body "The guard refuses git stash drop"' \
    'git fetch origin "$(git branch --show-current)" && git commit -m "docs: why git push --force is refused"' \
    'git pull origin "release/$v" && echo "never run git reset --hard here"' \
    'git clone "$(pwd)/a" b && echo "never run git reset --hard here"' \
    'git ls-remote "$(pwd)" && echo "never run git reset --hard here"' \
    'git archive "$(git rev-parse HEAD)" && echo "never run git reset --hard here"' \
    'git grep "item-$n" && echo "never run git reset --hard here"' \
    'git difftool "$(git rev-parse HEAD)" && echo "never run git reset --hard here"' \
    'git config core.hooksPath "$(pwd)/hooks" && echo "never run git reset --hard here"' \
    'git clone "$url" d && git -C d push -u origin topic && echo "never run git reset --hard here"' \
    'git push origin "$b" && ls --ex && echo "never run git reset --hard here"'
}

@test "#1555 an unreadable value of a named option is still refused" {
  _expect_refused \
    'git fetch --upload-pack="git reset --hard $x" origin' \
    'git push --exec "$x; git reset --hard" origin topic' \
    'git config core.editor "git reset --hard $x"' \
    'GIT_EDITOR="git reset --hard $x" git commit --amend'
}

@test "#1555 a harmless editor value or editor read stays allowed" {
  _expect_allowed \
    'GIT_EDITOR=true git rebase --continue && git commit -m "docs: why git push --force is refused"' \
    'GIT_EDITOR=true git commit -m "docs: git branch -D is refused"' \
    'GIT_EDITOR=: git commit --amend -m "docs: why git push --force is refused"' \
    'git config --get core.editor && echo "never run git reset --hard here"' \
    'git config core.editor vim && echo "never run git reset --hard here"'
}

@test "#1555 a joined clone -u command is refused" {
  _expect_refused \
    "git clone -u'git reset --hard' src dst" \
    "git clone -qu'git reset --hard' src dst" \
    "git clone -u'git clean -f' src dst"
}

@test "#1555 64 KB of prose with many -C and -c words is read in under 3 s" {
  local words
  words="$(printf 'use -C x and -c y %.0s' {1..3600})"
  _guard_cpu "git commit -m '$words'"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  _under "$cpu" 3 || { echo "cpu=$cpu"; return 1; }
  words="$(printf 'git -C "a" log; %.0s' {1..4000})"
  _guard_cpu "bash -c '$words'"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  _under "$cpu" 3 || { echo "cpu=$cpu"; return 1; }
}

# shellcheck disable=SC2016
@test "#1695 printf can label a literal branch deletion example" {
  _check_command_text 'printf "%s %s\n" "$label" "git branch -D topic"'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# shellcheck disable=SC2016
@test "#1695 a branch listing accepts an underscore in a worktree path" {
  mkdir -p "$BATS_TEST_TMPDIR/work_trees/x1"
  _check_in_folder "$BATS_TEST_TMPDIR" 'ls -d work_trees/x*; for d in work_trees/x*; do echo "$d $(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# shellcheck disable=SC2016
@test "#1695 a real branch deletion in a substitution or after a note stays blocked" {
  local text
  for text in \
    'printf "%s %s\n" "$label" "$(git branch -D topic)"' \
    'printf "%s %s\n" "$label" "git branch -D topic"; git branch -D topic' \
    'ls -d work_trees/x*; for d in work_trees/x*; do echo "$d $(git -C $d branch -D topic) $(git -C $d status --porcelain | wc -l)"; done'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected block: $text"; return 1; }
  done
}

# Issue #1553: a loop that only prints each folder's branch.
_check_in_folder() {
  local payload
  payload=$(jq -n --arg command "$2" --arg cwd "$1" '{tool_input: {command: $command}, cwd: $cwd}')
  run bash -c 'printf "%s" "$1" | ./agent-hooks/block-dangerous-git.sh' _ "$payload"
}

# shellcheck disable=SC2016
@test "#1553 a loop that only prints each folder's branch passes" {
  mkdir -p "$BATS_TEST_TMPDIR/wt.noindex/x1" "$BATS_TEST_TMPDIR/wt.noindex/x2"
  _check_in_folder "$BATS_TEST_TMPDIR" 'ls -d wt.noindex/x*; for d in wt.noindex/x*; do echo "$d $(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done'
  [ "$status" -eq 0 ] || { echo "got $status: $output"; return 1; }
}

# shellcheck disable=SC2016
@test "#1553 a loop outside the closed list stays guarded" {
  local text body
  mkdir -p "$BATS_TEST_TMPDIR/x1"
  body='echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"'
  for text in \
    "d=; for d in x*; do $body; export d='x branch -D t'; done" \
    "IFS=1; for d in x*; do $body; done" \
    'for PATH in x*; do echo "$(git -C $PATH branch --show-current) $(git -C $PATH status --porcelain)"; done' \
    "for d in x* 'x branch -D t'; do $body; done" \
    "for d in x**; do $body; done" \
    "for d in x*; do $body; git -C \$d branch -D t; done" \
    "for d in x*; do $body; done; git branch -D t" \
    "for d in x*; do $body; done > out" \
    "for d in x*; do $body | sh; done" \
    'for d in x*; do echo "$(git -C $d branch -D t) $(git -C $d status --porcelain)"; done' \
    'for d in x*; do echo "$(git -C $d branch --show-current) $(git -C $d $d status --porcelain)"; done'; do
    _check_in_folder "$BATS_TEST_TMPDIR" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# The loop reads $d unquoted, so such a name would become git options.
# shellcheck disable=SC2016
@test "#1553 a folder name that splits into words stays guarded" {
  local name text
  text='for d in x*; do echo "$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done'
  for name in 'x branch -D t' $'x\tb' $'x\nb'; do
    rm -rf "$BATS_TEST_TMPDIR/split"
    mkdir -p "$BATS_TEST_TMPDIR/split/$name"
    _check_in_folder "$BATS_TEST_TMPDIR/split" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $name"; return 1; }
  done
}

# shfmt joins a line at a backslash where the shell runs the next line, and zsh
# evaluates a subscript after $d.
# shellcheck disable=SC2016
@test "#1553 a command hidden from the parser stays guarded" {
  local text q1 q2 loop
  mkdir -p "$BATS_TEST_TMPDIR/x1"
  q1='$(git -C $d branch --show-current)'
  q2='$(git -C $d status --porcelain | wc -l)'
  loop="for d in x*; do echo \"$q1 $q2\"; done"
  for text in \
    "$loop; ls x "$'\\\r\n'"git branch -D t" \
    "for d in x*; do echo \"$q1 $q2 "$'$\\\n'"(git branch -D t)\"; done" \
    "for d in x*; do echo \"\$d["$'$\\\n'"(git branch -D t)] $q1 $q2\"; done" \
    "for d in x*; do echo \"\$d[PATH=0] $q1 $q2\"; done"; do
    _check_in_folder "$BATS_TEST_TMPDIR" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# Forms outside the closed list.
# shellcheck disable=SC2016
@test "#1553 each rule of the closed loop list keeps the loop guarded" {
  local text q1 q2
  mkdir -p "$BATS_TEST_TMPDIR/x1"
  q1='$(git -C $d branch --show-current)'
  q2='$(git -C $d status --porcelain | wc -l)'
  for text in \
    "for d in x*; do printf \"$q1 $q2\"; done" \
    "for d in x*; do echo \"\$(X=1 git -C \$d branch --show-current) $q2\"; done" \
    "for d in x*; do echo \"$q1 \$(git -C \$d status --porcelain | wc -c)\"; done" \
    "for d in x?; do echo \"$q1 $q2\"; done" \
    "for d in x*; do echo \"\${d} $q1 $q2\"; done"; do
    _check_in_folder "$BATS_TEST_TMPDIR" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# Bash 3.2 ends $( at a comment sign where shfmt reads a comment.
# shellcheck disable=SC2016
@test "#1553 a comment sign after \$( stays guarded" {
  local text
  mkdir -p "$BATS_TEST_TMPDIR/x1"
  for text in \
    $'for d in x*; do echo "$d $(#) $(git branch -D t)\ngit -C $d branch --show-current)"; done' \
    $'for d in x*; do echo "$(git -C $d status --porcelain |#) $(git branch -D t)\nwc -l)"; done' \
    $'for d in x*; do echo "$(git -C $d branch --show-current;#) $(git branch -D t)\n)"; done'; do
    _check_in_folder "$BATS_TEST_TMPDIR" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

# Every printable ASCII character that is not on the list, and one byte above.
# shellcheck disable=SC2016
@test "#1553 a character outside the closed list stays guarded" {
  local q c
  mkdir -p "$BATS_TEST_TMPDIR/x1"
  q='$(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)'
  _check_in_folder "$BATS_TEST_TMPDIR" "for d in x*; do echo \"$q\"; done"
  [ "$status" -eq 0 ] || { echo "control got $status: $output"; return 1; }
  for c in '!' '#' '%' '&' "'" '+' ',' ':' '<' '=' '>' '?' '@' '[' '\' ']' '^' \
    '_' '`' '{' '}' '~' $'\t' $'\r' 'é'; do
    _check_in_folder "$BATS_TEST_TMPDIR" "for d in x*; do echo \"$c $q\"; done"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $c"; return 1; }
  done
}

# Each case hides a delete in a place that one rule of the filter reads.
# shellcheck disable=SC2016
@test "#1553 a delete in another place of the loop stays guarded" {
  local text q q1 del
  mkdir -p "$BATS_TEST_TMPDIR/x1"
  q1='$(git -C $d branch --show-current)'
  q="$q1 \$(git -C \$d status --porcelain | wc -l)"
  del='$(git branch -D t)'
  for text in \
    "ls $del; for d in x*; do echo \"$q\"; done" \
    "for d in x*; do echo \"\$(git -C \$d branch --show-current; git branch -D t) $q\"; done" \
    "for d in x*; do echo \"\$(git -C $del branch --show-current) $q\"; done" \
    "for d in x*; do echo \"\$(git -c \$d branch --show-current) $q\"; done" \
    "for d in x*; do echo \"\$(git -C \$e branch --show-current) $q\"; done" \
    "for d in x*; do echo $del \"$q\"; done" \
    "for d in x*; do echo \"$q\"$del; done" \
    "for d in x*; do echo \"\$(sh -C \$d branch --show-current) $q\"; done" \
    "for d in x*; do echo \"\$(git -C \$\"\$d\" branch --show-current) $q\"; done" \
    "for d in x*; do echo \$\"$q\"; done" \
    "for d in x*; do echo \"\$(git -C \$d status --porcelain || wc -l) $q\"; done" \
    "select d in x*; do echo \"$q\"; done" \
    "for d in x* $del; do echo \"$q\"; done"; do
    _check_in_folder "$BATS_TEST_TMPDIR" "$text"
    [ "$status" -eq 2 ] || { echo "expected block, got $status: $text"; return 1; }
  done
}

@test "#1565 a push checks the parent history after a subshell" {
  _replaced_repo "$BATS_TEST_TMPDIR/parent"
  _guard_repo "$BATS_TEST_TMPDIR/other"
  _guard_in "$BATS_TEST_TMPDIR/parent" '(cd ../other && git status) && git push'
  [ "$status" -eq 2 ]
  [[ "$output" == *"replaced history"* ]]
}

@test "#1565 a shared parent history passes after a subshell" {
  _guard_repo "$BATS_TEST_TMPDIR/parent"
  _replaced_repo "$BATS_TEST_TMPDIR/other"
  _guard_in "$BATS_TEST_TMPDIR/parent" '(cd ../other && git status) && git push'
  [ "$status" -eq 0 ]
}

@test "#1565 configured aliases check the command and its arguments" {
  _guard_repo "$BATS_TEST_TMPDIR/repo"
  git -C "$BATS_TEST_TMPDIR/repo" config alias.sample reset
  _guard_in "$BATS_TEST_TMPDIR/repo" 'git sample --hard'
  [ "$status" -eq 2 ]
  _guard_in "$BATS_TEST_TMPDIR/repo" "A='stash drop' git --config-env=alias.sample=A sample"
  [ "$status" -eq 2 ]
}

@test "#1565 a configured status alias passes" {
  _guard_repo "$BATS_TEST_TMPDIR/repo"
  git -C "$BATS_TEST_TMPDIR/repo" config alias.sample 'status --short'
  _guard_in "$BATS_TEST_TMPDIR/repo" 'git sample'
  [ "$status" -eq 0 ]
}

@test "#1565 storing a hard reset alias is refused" {
  _check_command_text "git config alias.sample 'reset --hard'"
  [ "$status" -eq 2 ]
}

@test "#1565 storing a log alias passes" {
  _check_command_text "git config alias.sample 'log --oneline'"
  [ "$status" -eq 0 ]
}

@test "#1565 pager and SSH settings check Git commands" {
  local text
  for text in "git config core.pager 'git reset --hard'" \
    "git config core.sshCommand 'git stash drop'" \
    "GIT_PAGER='git reset --hard' git log" "GIT_SSH_COMMAND='git stash drop' git fetch"; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || return 1
  done
}

@test "#1565 ordinary pager and SSH commands pass" {
  local text
  for text in "git config core.pager 'less -R'" "git config core.sshCommand 'ssh -v'" \
    "GIT_PAGER=cat git log" "GIT_SSH_COMMAND='ssh -v' git fetch"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || return 1
  done
}

# shellcheck disable=SC2016
@test "#1754 rename with a variable Git directory passes" {
  _check_command_text 'git -C "$repo" branch -m old new'
  [ "$status" -eq 0 ]
}

# shellcheck disable=SC2016
@test "#1754 safe delete with a variable Git directory passes" {
  _check_command_text 'git -C "$repo" branch -d spare'
  [ "$status" -eq 0 ]
}

# shellcheck disable=SC2016
@test "#1754 rename after changing to a variable directory passes" {
  _check_command_text 'cd "$repo" && git branch -m old new'
  [ "$status" -eq 0 ]
}

# shellcheck disable=SC2016
@test "#1754 safe delete after changing to a variable directory passes" {
  _check_command_text 'cd "$repo" && git branch -d spare'
  [ "$status" -eq 0 ]
}

# shellcheck disable=SC2016
@test "#1754 executable branch deletes stay blocked across command boundaries" {
  local text
  for text in \
    'true && git branch -D spare' \
    'cd tree; git branch -D spare' \
    'git -C tree branch -D spare' \
    'env LC_ALL=C git branch -D spare' \
    'flag=-D; git branch "$flag" spare' \
    'tool=git; "$tool" branch -D spare' \
    'tool=git; "$tool" -C "$repo" branch -D spare' \
    'git -C "$repo" branch "$flag" spare' \
    '(git branch -D spare)' \
    'echo spare | xargs git branch -D' \
    'eval "git branch -D spare"' \
    'sh -c "git branch -D spare"' \
    'drop() { git branch -D spare; }; drop' \
    'alias drop="git branch -D spare"; drop' \
    $'cat <<END | sh\ngit branch -D spare\nEND' \
    $'cat <<\'END\' | bash\ngit branch -D spare\nEND' \
    $'zsh <<END\ngit branch -D spare\nEND' \
    $'xargs sh -c <<END\n"git branch -D spare"\nEND' \
    $'cat > "$dir/report.txt" <<END\ngit branch -D spare\nEND\nsource "$dir/report.txt"' \
    'echo "a sample"; git branch -D spare' \
    'echo "$(git branch --show-current) $(git branch -D spare)"' \
    $'cat > "$dir/report.txt" <<END\n$(git branch -D spare)\nEND' \
    'echo "$(git branch --show-current) $(git log -1)"; git branch -D spare' \
    'rg -n "git branch -D spare" docs | bash' \
    'echo "$(git branch --show-current) $(git log -1 --format=%s)" && ('; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected refusal: $text"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1754 a loop can build a folder from literal names before printing reads" {
  local text
  text='for key in blue green; do d=trees/$key; [ -d $d ] && echo "$key $(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done'
  _check_command_text "$text"
  [ "$status" -eq 0 ]
  _check_command_text "$text; git branch -D spare"
  [ "$status" -eq 2 ]
  _check_command_text 'for key in "blue branch -D spare" green; do d=trees/$key; [ -d $d ] && echo "$key $(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done'
  [ "$status" -eq 2 ]
}

# shellcheck disable=SC2016
@test "#1754 separate reads, note bodies and piped search patterns are data" {
  local text
  for text in \
    'echo "$label $(git branch --show-current) $(git log -1 --format=%s)"' \
    'for tree in red blue; do cd "$tree"; echo "$(git branch --show-current) $(git log -1 --format=%s)"; done' \
    $'cat > "$dir/report.txt" <<\'END\'\nAvoid git branch -D spare here.\nEND' \
    $'cat > "$dir/report.txt" <<END\nAvoid git branch -D spare here.\nEND' \
    "rg -n 'avoid git branch -D spare' guide | head -3"; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "expected pass: $text: $output"; return 1; }
  done
}

# shellcheck disable=SC2016
@test "#1754 separate prose and non-branch refs from later flags" {
  local text
  for text in \
    $'cat > "$file" <<\'DOC\'\nSee the `blue` branch and `guide` for details.\nDOC\nbash report.sh' \
    'cd project; git update-ref -d refs/notes/review; echo done' \
    'for item in one two; do git update-ref refs/review/$item refs/archive/$item; done; ls -d reports'; do
    _check_command_text "$text"
    [ "$status" -eq 0 ] || { echo "expected pass: $text: $output"; return 1; }
  done
  for text in \
    'git update-ref -d refs/notes/report; git update-ref -d refs/heads/spare' \
    'cd project; git update-ref refs/remotes/origin/main HEAD' \
    'git update-ref --stdin; echo done' \
    $'cat > "$file" <<\'DOC\'\ngit branch -D spare\nDOC\nbash "$file"' \
    $'cat > "$file" <<\'DOC\'\ngit branch "$flag" spare\nDOC\nbash "$file"' \
    'rg -n "git branch -D spare" guide | head -3; git branch -D spare'; do
    _check_command_text "$text"
    [ "$status" -eq 2 ] || { echo "expected refusal: $text"; return 1; }
  done
}
