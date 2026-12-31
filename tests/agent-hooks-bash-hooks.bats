#!/usr/bin/env bats
# bash-hooks.sh: one dotfiles PreToolUse:Bash hook process per Bash call (#921).

load test_helper

@test "#1206: both hosts keep the full refusal for uncertain forms" {
  local c host json expected
  for c in 'cargo build & cargo test' "cargo build && env 'MODE=ci' cargo test" \
    'echo example\; cargo test' 'cargo build || cargo test' 'cargo build | cat' \
    'cargo build; cargo build' 'cargo build $(date)' 'cargo build `date`' \
    'cargo build &> log' 'cargo build |& tail -5' 'cargo build < input' \
    'cargo build; (cargo test)' 'cargo build && { cargo test; }' 'cargo build # note' \
    'MODE=ci cargo build' 'cargo build && "cargo" test' 'cargo build; env "X=1" cargo test' \
    'cargo build; bash -c "cargo test"' 'cargo build >>log' 'cargo build | tee file | cat'; do
    json="$(payload "$c" "$BATS_TEST_TMPDIR")"
    run hook ./agent-hooks/require-heavy-run.sh "$(jq 'del(.permission_mode)' <<<"$json")"
    [ "$status" -eq 2 ] || { echo "$c"; return 1; }
    expected="$(cat "$BATS_TEST_TMPDIR/err")"
    [ -n "$expected" ]
    for host in claude codex; do
      if [ "$host" = codex ]; then json="$(jq '.turn_id="fixture"' <<<"$json")"; fi
      run hook ./agent-hooks/bash-hooks.sh "$json"
      [ "$status" -eq 2 ] || { echo "$host $c"; return 1; }
      [ -z "$output" ]
      [ "$(cat "$BATS_TEST_TMPDIR/err")" = "$expected" ] || { echo "$host $c"; return 1; }
    done
  done
}

@test "#1206: only newly backgrounded calls drop short timeouts" {
  local json flag
  json="$(payload 'cargo build' "$BATS_TEST_TMPDIR" | jq '.tool_input.timeout=120000')"
  run hook ./agent-hooks/bash-hooks.sh "$json"
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput | (.additionalContext | contains("30 minutes")) and
    (.updatedInput | .run_in_background == true and (has("timeout")|not))' <<<"$output"
  for flag in true false; do
    run hook ./agent-hooks/bash-hooks.sh "$(jq ".tool_input.run_in_background=$flag" <<<"$json")"
    [ "$status" -eq 0 ]
    jq -e --argjson flag "$flag" '.hookSpecificOutput.updatedInput |
      .timeout == 120000 and .run_in_background == $flag' <<<"$output"
  done
  run hook ./agent-hooks/bash-hooks.sh "$(jq '.turn_id="fixture"' <<<"$json")"
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput.updatedInput | keys == ["command"]' <<<"$output"
}

@test "#1206: background suites need a limit on the same command" {
  local c json
  for c in 'pytest' 'npx vitest run' 'bats tests/' 'cargo test' 'npm test' \
    'cargo nextest run --no-fail-fast' 'pytest -x && pytest' 'pytest --maxfail=0'; do
    run hook ./agent-hooks/bash-hooks.sh "$(payload "$c" "$BATS_TEST_TMPDIR")"
    [ "$status" -eq 2 ] || { echo "$c"; return 1; }
    [ -z "$output" ]
    case "$c" in
      pytest) grep -Fxq 'heavy-run pytest --maxfail=50' "$BATS_TEST_TMPDIR/err" ;;
      'npx vitest run') grep -Fxq 'heavy-run npx vitest run --bail=50' "$BATS_TEST_TMPDIR/err" ;;
      'bats tests/') grep -Fxq 'heavy-run bats --abort tests/' "$BATS_TEST_TMPDIR/err" ;;
    esac
  done
  for c in 'pytest' 'cargo test'; do
    json="$(payload "$c" "$BATS_TEST_TMPDIR")"
    run hook ./agent-hooks/bash-hooks.sh "$(jq '.tool_input.run_in_background=false' <<<"$json")"
    [ "$status" -eq 0 ]
    jq -e '.hookSpecificOutput.updatedInput.run_in_background == false' <<<"$output"
    run hook ./agent-hooks/bash-hooks.sh "$(jq '.turn_id="fixture"' <<<"$json")"
    [ "$status" -eq 0 ]
    jq -e --arg c "$c" '.hookSpecificOutput.updatedInput.command | endswith("heavy-run " + $c)' <<<"$output"
  done
}

@test "#1206: closed forms preserve every argument and redirect" {
  local c
  for c in 'cargo build 2>&1 | tail -5' 'cargo build > file' 'pytest -x | head -5' \
    'cargo nextest run' 'npx vitest run --bail=50 | tee file' 'bats --abort tests/'; do
    run hook ./agent-hooks/bash-hooks.sh "$(payload "$c" "$BATS_TEST_TMPDIR")"
    [ "$status" -eq 0 ] || { echo "$c"; cat "$BATS_TEST_TMPDIR/err"; return 1; }
    jq -e --arg c "$c" '.hookSpecificOutput.updatedInput.command | endswith("heavy-run " + $c)' <<<"$output"
  done
}

# Literal dependencies for bin/bats-affected.
GUARD_PATHS=(
  agent-hooks/block-guard-limits-edit.sh
  agent-hooks/block-local-tests.sh
  agent-hooks/require-heavy-run.sh
  agent-hooks/block-dangerous-git.sh
)
GUARDS=("${GUARD_PATHS[@]##*/}")

# Claude Code input for one Bash call.
payload() {
  jq -cn --arg c "$1" --arg cwd "$2" '{session_id:"s",transcript_path:"/tmp/t.jsonl",
    cwd:$cwd,permission_mode:"default",hook_event_name:"PreToolUse",tool_name:"Bash",
    tool_input:{command:$c,description:"d"}}'
}

# Run one hook with the payload on stdin. stdout is $output; stderr goes to
# $BATS_TEST_TMPDIR/err.
hook() {
  printf '%s' "$2" | env -u BASH_ENV -u ENV "$1" 2>"$BATS_TEST_TMPDIR/err"
}

# Lines "event|matcher|command|timeout", one per hook in the Agentfile.
agentfile_hooks() {
  awk '
    /^hooks:/ { in_hooks = 1; next }
    /^[^[:space:]#]/ { in_hooks = 0 }
    !in_hooks { next }
    /^  - event:/ { if (ev != "") print ev "|" m "|" c "|" t; ev = $3; m = c = t = ""; next }
    /^    matcher:/ { m = $2 }
    /^    command:/ { c = $2 }
    /^    timeout:/ { t = $2 }
    END { if (ev != "") print ev "|" m "|" c "|" t }
  ' "$BATS_TEST_DIRNAME/../Agentfile.yaml" | tr -d '"'
}

@test "the Agentfile registers one dotfiles Bash hook, with a timeout" {
  run agentfile_hooks
  [ "$status" -eq 0 ]
  echo "$output"
  bash_hooks="$(printf '%s\n' "$output" | awk -F'|' '$1 == "PreToolUse" && $2 == "Bash" && $3 ~ /^~\/.config\/dotfiles\/hooks\//')"
  [ "$bash_hooks" = 'PreToolUse|Bash|~/.config/dotfiles/hooks/bash-hooks.sh|60' ]
}

@test "every Bash rewriter has a guide row and a verdict matrix" {
  cd "$BATS_TEST_DIRNAME/.."
  local sources rows
  ruby -ryaml -e '
    known = %w[bash-hooks prepend-endpoint-path session-endpoint-path
               block-tasks-md-edit block-guard-limits-edit]
    commands = YAML.load_file("Agentfile.yaml").fetch("hooks").map { |hook| hook.fetch("command") }
    expected = known.map { |name| "~/.config/dotfiles/hooks/#{name}.sh" }
    abort "Review the hook inventory for #883" unless commands.uniq.sort == expected.sort
  '
  sources="$(git grep -lE 'updatedInput|updated_input|updatedCommand' -- Agentfile.yaml agent-hooks/)"
  rows="$(awk -F'`' '/^Bash rewriter: `agent-hooks\// {print $2}' docs/agent-hooks.md)"
  [ "$sources" = "$rows" ] || { printf 'sources=%s guide=%s\n' "$sources" "$rows"; return 1; }
  [ "$rows" = $'agent-hooks/prepend-endpoint-path.sh\nagent-hooks/require-heavy-run.sh' ]
}

@test "#1206: both native hosts get one PATH and queue replacement" {
  local host json
  mkdir -p "$TEST_DOTFILES/bin"
  for host in claude codex; do
    json="$(payload 'cargo build' "$BATS_TEST_TMPDIR")"
    if [ "$host" = codex ]; then json="$(jq '.turn_id="fixture"' <<<"$json")"; fi
    run hook ./agent-hooks/bash-hooks.sh "$json"
    [ "$status" -eq 0 ]
    [ ! -s "$BATS_TEST_TMPDIR/err" ]
    jq -se 'length == 1 and (.[0].hookSpecificOutput.updatedInput.command |
      startswith("PATH=") and endswith("; heavy-run cargo build"))' <<<"$output"
  done
}

@test "#1206: a duplicate part must never leave a second test outside the queue" {
  run hook ./agent-hooks/bash-hooks.sh "$(payload 'cargo test; cargo test' "$BATS_TEST_TMPDIR")"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$(cat "$BATS_TEST_TMPDIR/err")" = 'BLOCKED: a full test suite or build must queue on the Mac-wide lock. Run this as `heavy-run <command>`.' ]
}

@test "#1206: a Git refusal wins over a queue change" {
  run hook ./agent-hooks/bash-hooks.sh "$(payload 'git reset --hard && cargo test' "$BATS_TEST_TMPDIR")"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -Fq 'reset' "$BATS_TEST_TMPDIR/err"
  if grep -Fq 'Run this exact command instead:' "$BATS_TEST_TMPDIR/err"; then return 1; fi
}

@test "the PATH rewrite preserves all four guard verdicts on ten inert inputs" {
  local repo guard command original rewritten after expected status_before prefix=
  repo="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  mkdir -p "$TEST_DOTFILES/bin"
  # Only the hooks read these strings. Never evaluate them as shell commands.
  while IFS='|' read -r refused_by command; do
    original="$(payload "$command" "$repo")"
    run hook "$repo/agent-hooks/prepend-endpoint-path.sh" "$original"
    [ "$status" -eq 0 ]
    rewritten="$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$output")"
    if [ -z "$prefix" ]; then
      prefix="${rewritten%%; *}"
      [[ "$prefix" == PATH=* ]]
    fi
    [ "$rewritten" = "$prefix; ${command/\/usr\/bin\/grep/$TEST_DOTFILES/bin/grep}" ]
    after="$(payload "$rewritten" "$repo")"
    for guard in "${GUARDS[@]}"; do
      expected=0
      if [ "$guard" = "$refused_by" ]; then expected=2; fi
      run hook "$repo/agent-hooks/$guard" "$original"
      status_before="$status"
      run hook "$repo/agent-hooks/$guard" "$after"
      [ "$status_before" -eq "$expected" ] && [ "$status" -eq "$status_before" ] || {
        echo "$guard expected=$expected before=$status_before after=$status sample=$command"
        return 1
      }
    done
  done <<'CASES'
-|echo fixture
-|make lint
-|git status
-|echo 'make e2e && npm test'
-|/usr/bin/grep -n a README.md
block-guard-limits-edit.sh|/usr/bin/grep -n a README.md > guard-limits.env
block-guard-limits-edit.sh|echo x > guard-limits.env
block-local-tests.sh|bats tests/x.bats
require-heavy-run.sh|FOO=1 npm test
block-dangerous-git.sh|git reset --hard
CASES
}

@test "the installer links bash-hooks.sh and every guard it runs" {
  local name
  for name in bash-hooks.sh "${GUARDS[@]}" refuse.sh prepend-endpoint-path.sh bootstrap-endpoint-path.sh; do
    grep -qE "^for hook in (.* )?$name( |;)" "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_agent-hooks.sh" \
      || { echo "not linked: $name"; return 1; }
  done
  for name in "${GUARDS[@]}"; do
    grep -qE "^_dotfiles_guards=\((.* )?$name( |\))" "$BATS_TEST_DIRNAME/../agent-hooks/bash-hooks.sh" \
      || { echo "not run: $name"; return 1; }
  done
}

@test "standalone guards refuse with closed stderr, a dead reader or no temporary directory" {
  local copy="$BATS_TEST_TMPDIR/solo"
  mkdir -p "$copy/.git" "$copy/bin"
  cp -R agent-hooks lib "$copy/"
  touch "$copy/bin/dotfiles-doctor"
  printf 'task_backend: github-issues\n' > "$copy/Agentfile.yaml"
  # Use the actual Git timer and refusal, pausing only the long-command child.
  sed '/then guard_with_limit; fi/a\
[ -z "${_guard_child-}" ] || sleep 8
' agent-hooks/block-dangerous-git.sh > "$copy/agent-hooks/block-dangerous-git.sh"
  env -u BASH_ENV -u ENV -u DOTFILES_ALLOW_LOCAL_TESTS -u DOTFILES_ALLOW_TASKS_MD_EDIT \
    HEAVY_RUN_HOOK=on DOTFILES_GIT_GUARD_LIMIT=1 ORCA_STRUCTURED_SESSION=1 python3 - "$copy" <<'PY'
import json, os, pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
for name, tool, args, reason in (
    ("block-guard-limits-edit", "Write", dict(file_path="guard-limits.env"), b"agents may not edit"),
    ("block-tasks-md-edit", "Edit", dict(file_path="TASKS.md"), b"GitHub issues"),
    ("kimi-orca-goal-guard", "CreateGoal", {}, b"Kimi goal mode"),
    ("block-local-tests", "Bash", dict(command="bats tests/x.bats"), b"dotfiles tests"),
    ("require-heavy-run", "Bash", dict(command="npm test"), b"Mac-wide lock"),
    ("block-dangerous-git", "Bash", dict(command="git reset --hard"), b"not permitted"),
    ("block-dangerous-git", "Bash", dict(command="git status -- " + "a"*4096), b"within 1 s"),
    ("bash-hooks", "Bash", dict(command="echo x > guard-limits.env"), b"agents may not edit"),
):
    script = root / "agent-hooks" / (name + ".sh")
    payload = json.dumps(dict(tool_name=tool, cwd=str(root), tool_input=args)).encode()
    for mode in ("normal", "closed", "gone", "missing"):
        env = os.environ.copy()
        command = [str(script)]
        err = subprocess.PIPE
        if mode == "closed":
            command = ["/bin/bash", "-c", 'exec "$1" 2>&-', "_", str(script)]
        elif mode == "gone":
            reader, err = os.pipe()
            os.close(reader)
        elif mode == "missing":
            env.update(TMPDIR=str(root / "absent/tmp"), XDG_CACHE_HOME=str(root / "absent/cache"))
        try:
            result = subprocess.run(command, env=env, input=payload, stdout=subprocess.PIPE,
                                    stderr=err, timeout=7)
        finally:
            if mode == "gone":
                os.close(err)
        assert result.returncode == 2 and not result.stdout, (name, mode, result)
        if mode in ("normal", "missing"):
            assert reason in result.stderr, (name, mode, result)
PY
}

@test "bash-hooks.sh gives the standalone verdicts and the same PATH update" {
  local repo c p want_status want_err got_out g
  repo="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  mkdir -p "$TEST_DOTFILES/bin"
  for c in "git status --short" "git reset --hard" "git stash drop" "FOO=1 npm test" \
    "bats tests/x.bats" "make lint" "echo x > ~/.config/dotfiles/guard-limits.env" \
    "cat ~/.config/dotfiles/guard-limits.env" "/usr/bin/grep -n a README.md" ""; do
    p="$(payload "$c" "$repo")"
    want_status=0 want_err=
    for g in "${GUARDS[@]}"; do
      run hook "$repo/agent-hooks/$g" "$p"
      if [ "$status" -eq 2 ]; then
        want_status=2 want_err="$(head -1 "$BATS_TEST_TMPDIR/err")"
        break
      fi
    done
    run hook "$repo/agent-hooks/bash-hooks.sh" "$p"
    [ "$status" -eq "$want_status" ] || { echo "status $status, want $want_status: $c"; cat "$BATS_TEST_TMPDIR/err"; return 1; }
    if [ "$want_status" -eq 2 ]; then
      [ -z "$output" ] || { echo "a blocked call printed a PATH update: $c"; return 1; }
      grep -qF -- "$want_err" "$BATS_TEST_TMPDIR/err" || { echo "message differs: $c"; cat "$BATS_TEST_TMPDIR/err"; return 1; }
      continue
    fi
    got_out="$output"
    run hook "$repo/agent-hooks/prepend-endpoint-path.sh" "$p"
    [ "$(printf '%s' "$got_out" | jq -S .)" = "$(printf '%s' "$output" | jq -S .)" ] \
      || { echo "PATH update differs: $c"; echo "got: $got_out"; echo "want: $output"; return 1; }
  done
}

@test "bash-hooks.sh keeps the guard opt-outs" {
  mkdir -p "$TEST_DOTFILES/bin"
  p="$(payload "npm run build" /tmp)"
  run hook ./agent-hooks/bash-hooks.sh "$p"
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput.updatedInput.command | endswith("; heavy-run npm run build")' <<<"$output"
  HEAVY_RUN_HOOK=off run hook ./agent-hooks/bash-hooks.sh "$p"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.hookSpecificOutput.updatedInput.command | endswith("; npm run build")'
}

@test "a guard that fails without blocking is reported and the call goes on" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  printf '#!/bin/bash\nexit 1\n' > "$copy/agent-hooks/require-heavy-run.sh"
  run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "echo ready" /tmp)"
  [ "$status" -eq 0 ]
  grep -q 'require-heavy-run.sh failed with status 1; not blocking' "$BATS_TEST_TMPDIR/err"
  printf '%s' "$output" | jq -e '.hookSpecificOutput.updatedInput.command | endswith("; echo ready")'
}

@test "a block from one guard wins over a pass from the others" {
  run hook ./agent-hooks/bash-hooks.sh "$(payload "git status; git reset --hard" /tmp)"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -q "git reset --hard" "$BATS_TEST_TMPDIR/err"
}

@test "explicit high PATH updater statuses pass through unchanged" {
  local copy="$BATS_TEST_TMPDIR/copy" code
  mkdir -p "$copy"
  cp -R agent-hooks lib "$copy/"
  for code in 141 255; do
    printf 'echo updated\nexit %s\n' "$code" > "$copy/agent-hooks/prepend-endpoint-path.sh"
    run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "echo hello" /tmp)"
    [ "$status" -eq "$code" ]
    [ "$output" = updated ]
    [ ! -s "$BATS_TEST_TMPDIR/err" ]
  done
}

@test "a signal killing the worker blocks instead of returning a high exit code" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy"
  cp -R agent-hooks lib "$copy/"
  # In a command substitution $$ identifies the worker shell.
  printf '%s\n' 'kill -KILL "$$"' > "$copy/agent-hooks/prepend-endpoint-path.sh"
  run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "echo hello" /tmp)"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$(cat "$BATS_TEST_TMPDIR/err")" = "BLOCKED: Bash checks stopped before completion (limit 45 seconds). No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>." ]
}

@test "killing just a guard or just the PATH updater blocks and discards output" {
  local copy name
  for name in block-dangerous-git.sh prepend-endpoint-path.sh; do
    copy="$BATS_TEST_TMPDIR/$name"
    mkdir -p "$copy"
    cp -R agent-hooks lib "$copy/"
    # exec retains the individual check PID. It never targets the worker.
    cat > "$copy/agent-hooks/$name" <<'SH'
exec /bin/sh -c 'kill -KILL "$$"'
SH
    if [ "$name" = block-dangerous-git.sh ]; then
      printf 'echo unexpected\n' > "$copy/agent-hooks/prepend-endpoint-path.sh"
      run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "git reset --hard" /tmp)"
    else
      run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "echo hello" /tmp)"
    fi
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    grep -q 'BLOCKED' "$BATS_TEST_TMPDIR/err"
  done
}

@test "a guard that explicitly exits 137 keeps its non-blocking verdict" {
  local copy="$BATS_TEST_TMPDIR/copy" p layout updater err="$BATS_TEST_TMPDIR/err"
  mkdir -p "$copy"
  cp -R agent-hooks lib "$copy/"
  printf 'exit 137\n' > "$copy/agent-hooks/block-local-tests.sh"
  # Trace the actual trap and wait records in the fixture only, before
  # validation. A mismatch would otherwise discard both values.
  sed '/open my [$]err,/a\
    print $err $header;
' agent-hooks/bash-hooks.sh > "$copy/agent-hooks/bash-hooks.sh"
  p="$(payload "echo hello" /tmp)"
  for layout in without-bin with-bin; do
    if [ "$layout" = with-bin ]; then mkdir -p "$TEST_DOTFILES/bin"; fi
    # An empty PATH prefix can make the updater itself return nonzero.
    run hook "$copy/agent-hooks/prepend-endpoint-path.sh" "$p"
    updater=$status
    run hook "$copy/agent-hooks/bash-hooks.sh" "$p"
    printf '# Bash %s %s standalone updater=%s dispatcher=%s\n' "$BASH_VERSION" "$layout" "$updater" "$status" >&3
    awk '$2 == "block-local-tests.sh" || $2 == "updater" { print "#", $0 }' "$err" >&3
    cat "$err"
    [ "$status" -eq "$updater" ]
    grep -q '^done block-local-tests.sh 137$' "$err"
    grep -q '^wait block-local-tests.sh ' "$err"
    grep -q 'block-local-tests.sh failed with status 137; not blocking' "$err"
  done
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.hookSpecificOutput.updatedInput.command | endswith("; echo hello")'
}

@test "an unavailable supervisor blocks before checks start" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy"
  cp -R agent-hooks lib "$copy/"
  sed 's|exec /usr/bin/perl|exec /missing/perl|' agent-hooks/bash-hooks.sh > "$copy/agent-hooks/bash-hooks.sh"
  printf 'echo unexpected\n' > "$copy/agent-hooks/prepend-endpoint-path.sh"
  run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "echo hello" /tmp)"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$(cat "$BATS_TEST_TMPDIR/err")" = "BLOCKED: Bash checks stopped before completion (limit 45 seconds). No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>." ]
}

@test "a launcher can exit while the dispatcher finishes a valid check" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy"
  cp -R agent-hooks lib "$copy/"
  printf 'sleep 2\necho updated\n' > "$copy/agent-hooks/prepend-endpoint-path.sh"
  payload "echo hello" /tmp > "$copy/input"
  run env -u BASH_ENV -u ENV python3 - "$copy" <<'PY'
import subprocess, sys
result = subprocess.run(["sh", "-c", './agent-hooks/bash-hooks.sh < input & exit 0'],
                        cwd=sys.argv[1], capture_output=True, timeout=6, check=True)
assert result.stdout == b"updated\n", result
assert result.stderr == b"", result
PY
  [ "$status" -eq 0 ]
}

@test "the dispatcher sees a forbidden command beyond 64 KiB of pipe input" {
  local body
  body="$(perl -e 'print "note text\n" x 7000')"
  run hook ./agent-hooks/bash-hooks.sh "$(payload "cat > a.txt <<'END'
$body
END
git reset --hard" "$PWD")"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  grep -q 'git reset --hard' "$BATS_TEST_TMPDIR/err"
}

@test "a completed worker does not wait for an inherited report descriptor" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  printf 'sleep 12 </dev/null >/dev/null 2>&1 &\nexit 0\n' > "$copy/agent-hooks/block-local-tests.sh"
  env -u BASH_ENV -u ENV python3 - "$copy/agent-hooks/bash-hooks.sh" <<'PY'
import subprocess, sys
result = subprocess.run([sys.argv[1]], input=b'{"tool_input":{"command":"echo ok"}}',
                        capture_output=True, timeout=4)
assert result.returncode == 0 and result.stdout and not result.stderr, result
PY
}

@test "the deadline covers stalled stdout, stalled stderr and a broken diagnostic pipe" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  sed 's/_dotfiles_deadline=45$/_dotfiles_deadline=2/' agent-hooks/bash-hooks.sh > "$copy/agent-hooks/bash-hooks.sh"
  printf 'echo update\n' > "$copy/agent-hooks/prepend-endpoint-path.sh"
  env -u BASH_ENV -u ENV python3 - "$copy/agent-hooks/bash-hooks.sh" <<'PY'
import os, pathlib, subprocess, sys
reader, writer = os.pipe()
try:
    os.set_blocking(writer, False)
    try:
        while True:
            os.write(writer, b"x" * 4096)
    except BlockingIOError:
        pass
    os.set_blocking(writer, True)
    result = subprocess.run([sys.argv[1]], input=b'{"tool_input":{"command":"echo ok"}}',
                            stdout=writer, stderr=subprocess.PIPE, timeout=5)
    assert result.returncode == 2 and b"BLOCKED" in result.stderr, result
    # A failed supervisor must also refuse if the diagnostic cannot drain.
    pathlib.Path(sys.argv[1]).with_name("prepend-endpoint-path.sh").write_text('kill -KILL "$$"\n')
    for broken in (False, True):
        if broken:
            os.close(reader)
            reader = None
        result = subprocess.run([sys.argv[1]], input=b'{"tool_input":{"command":"echo ok"}}',
                                stdout=subprocess.PIPE, stderr=writer, timeout=5)
        assert result.returncode == 2 and not result.stdout, result
finally:
    if reader is not None:
        os.close(reader)
    os.close(writer)
PY
}

@test "real forbidden writes and Git timeouts refuse even when stderr cannot drain" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  # Pause only the long Git child. The real timer and refusal run unchanged.
  sed '/then guard_with_limit; fi/a\
[ -z "${_guard_child-}" ] || sleep 12
' agent-hooks/block-dangerous-git.sh > "$copy/agent-hooks/block-dangerous-git.sh"
  # Resume the nonblocking reader after the guard exits, before the supervisor
  # could report status 1 as an ordinary warning and publish the PATH update.
  sed -e 's/_dotfiles_deadline=45$/_dotfiles_deadline=4/' -e '/^  _dotfiles_status=\$?$/a\
  if [ "${_dotfiles_guards[$_dotfiles_i]}" = "$WATCH_GUARD" ]; then\
    echo "$_dotfiles_status" > "$PROBE/result"\
    while [ ! -e "$PROBE/resume" ]; do sleep 0.02; done\
  fi
' agent-hooks/bash-hooks.sh > "$copy/agent-hooks/bash-hooks.sh"
  cat > "$copy/agent-hooks/prepend-endpoint-path.sh" <<'SH'
/usr/bin/perl -e '
  open my $lock, ">", "$ENV{PROBE}/lock" or die;
  flock $lock, 2 or die;
  syswrite $lock, "1";
  sleep 12;
' </dev/null >/dev/null 2>&1 &
while [ ! -s "$PROBE/lock" ]; do sleep 0.02; done
echo unexpected
SH
  env -u BASH_ENV -u ENV DOTFILES_GIT_GUARD_LIMIT=1 python3 - "$copy" <<'PY'
import fcntl, json, os, pathlib, subprocess, sys, time
root = pathlib.Path(sys.argv[1])
for guard, command, reason in (
    ("block-guard-limits-edit.sh", "echo x > guard-limits.env", b"agents may not edit"),
    ("block-dangerous-git.sh", "git status -- " + "a"*4096, b"within 1 s"),
):
    for mode in ("drain", "closed", "stalled"):
        probe = root / (guard + mode)
        probe.mkdir()
        reader, writer = os.pipe()
        try:
            os.set_blocking(writer, False)
            try:
                while True:
                    os.write(writer, b"x" * 4096)
            except BlockingIOError:
                pass
            if mode == "closed":
                os.close(reader)
                reader = None
            os.set_blocking(writer, mode != "drain")
            env = dict(os.environ, WATCH_GUARD=guard, PROBE=str(probe))
            with subprocess.Popen([root / "agent-hooks/bash-hooks.sh"], env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=writer) as hook:
                hook.stdin.write(json.dumps(dict(tool_input=dict(command=command), cwd="/tmp")).encode())
                hook.stdin.close()
                until = time.monotonic() + 4
                while not (probe / "result").exists():
                    assert time.monotonic() < until, (guard, mode)
                    time.sleep(.01)
                if mode == "drain":
                    os.set_blocking(reader, False)
                    try:
                        while os.read(reader, 65536):
                            pass
                    except BlockingIOError:
                        pass
                (probe / "resume").touch()
                assert hook.wait(timeout=6) == 2, (guard, mode, hook.returncode)
                assert hook.stdout.read() == b""
                assert (probe / "result").read_text().strip() == "2"
                if mode == "drain":
                    assert reason in os.read(reader, 65536)
            with (probe / "lock").open() as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        finally:
            if reader is not None:
                os.close(reader)
            os.close(writer)
PY
}

@test "a guard replacing the dispatcher EXIT trap cannot silently pass" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  printf 'trap : EXIT\nexit 0\n' > "$copy/agent-hooks/block-local-tests.sh"
  run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload "echo hello" /tmp)"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "a guard cannot outlive a killed dispatcher or its own deadline" {
  local copy="$BATS_TEST_TMPDIR/copy"
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  # A quiet guard holds a lock even after its output pipes lose their readers.
  # Its own sleep bounds the fixture even on a broken dispatcher.
  cat > "$copy/agent-hooks/block-local-tests.sh" <<'SH'
exec /usr/bin/perl -e '
  open my $lock, ">", $ENV{LOCK} or die $!;
  flock $lock, 2 or die $!;
  syswrite $lock, scalar getpgrp();
  sleep 15;
'
SH
  cp "$copy/agent-hooks/block-local-tests.sh" "$copy/hold"
  for mode in orphan supervisor backup deadline paused long-git gh; do
    if [ "$mode" = gh ]; then
      local tmo
      tmo="$(command -v gtimeout || command -v timeout || true)"
      [ -n "$tmo" ] || continue
      { echo '#!/bin/bash'; cat "$copy/hold"; } > "$copy/gh-stub"
      chmod +x "$copy/gh-stub"
      export DOTFILES_GH="$copy/gh-stub" DOTFILES_TIMEOUT_BIN="$tmo"
      awk '/^gh_with_timeout\(\) {/ { inside=1 } { print }
           inside && /^}/ { print "gh_with_timeout pr list"; inside=0 }' \
        agent-hooks/block-dangerous-git.sh > "$copy/agent-hooks/block-dangerous-git.sh"
    fi
    if [ "$mode" = long-git ]; then
      # Pause inside the real long-command child after it starts its timer.
      sed '/then guard_with_limit; fi/r '"$copy/agent-hooks/block-local-tests.sh" \
        agent-hooks/block-dangerous-git.sh > "$copy/agent-hooks/block-dangerous-git.sh"
      cp agent-hooks/block-local-tests.sh agent-hooks/bash-hooks.sh "$copy/agent-hooks/"
    fi
    if [ "$mode" = deadline ]; then
      sed 's/_dotfiles_deadline=45$/_dotfiles_deadline=2/' agent-hooks/bash-hooks.sh > "$copy/agent-hooks/bash-hooks.sh"
    elif [ "$mode" = paused ]; then
      sed 's/_dotfiles_deadline=45$/_dotfiles_deadline=4/' agent-hooks/bash-hooks.sh > "$copy/agent-hooks/bash-hooks.sh"
    fi
    env -u BASH_ENV -u ENV LOCK="$copy/$mode" python3 - "$copy/agent-hooks/bash-hooks.sh" "$mode" <<'PY'
import fcntl, json, os, pathlib, subprocess, sys, time

lock = pathlib.Path(os.environ["LOCK"])
with subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as hook:
    try:
        command = "echo " + ("a" * 4096 if sys.argv[2] == "long-git" else "hello")
        hook.stdin.write(json.dumps(dict(tool_input=dict(command=command), cwd="/tmp")).encode())
        hook.stdin.close()
        until = time.monotonic() + 4
        while not lock.exists() or not lock.stat().st_size:
            assert time.monotonic() < until, "guard did not start"
            time.sleep(0.02)
        if sys.argv[2] == "orphan":
            hook.stdout.close()
            hook.stderr.close()
            hook.kill()
            hook.wait(timeout=2)
        elif sys.argv[2] in ("supervisor", "long-git", "backup", "gh", "paused"):
            processes = subprocess.check_output(["ps", "-axo", "pid=,ppid="], text=True)
            supervisor, = [int(pid) for pid, parent in map(str.split, processes.splitlines())
                           if int(parent) == hook.pid]
            if sys.argv[2] == "paused":
                import signal
                os.kill(supervisor, signal.SIGSTOP)
                try:
                    time.sleep(4.2)
                finally:
                    os.kill(supervisor, signal.SIGCONT)
                assert hook.wait(timeout=2) == 2
            elif sys.argv[2] == "backup":
                leader = int(lock.read_text())
                assert (str(leader), str(supervisor)) in [tuple(line.split()) for line in processes.splitlines()]
                os.kill(leader, 9)
            else:
                os.kill(supervisor, 9)
            hook.stdin = None
            out, err = hook.communicate(timeout=4)
            assert hook.returncode == 2 and not out and b"BLOCKED" in err
        else:
            assert hook.wait(timeout=4) == 2
            assert hook.stdout.read() == b""
            assert hook.stderr.read() == b"BLOCKED: Bash checks stopped before completion (limit 2 seconds). No step ran. Save the long text with the Write tool, then run one short command that reads it: git commit -F <message-file> or gh pr create --body-file <body-file>.\n"
        until = time.monotonic() + 3
        with lock.open() as fd:
            while True:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    assert time.monotonic() < until, "guard still running"
                    time.sleep(0.05)
    finally:
        if hook.poll() is None:
            hook.kill()
PY
  done
}

# Done-when of #921: an agent starts all registered dotfiles Bash hooks at
# once on every Bash call and waits for the slowest. Their p95 must stay under
# half of the shortest timeout, so load spikes do not reach it.
@test "all dotfiles Bash hooks started at once keep p95 under half their timeout" {
  local ev matcher cmd t p95 hooks=() timeout=60
  while IFS='|' read -r ev matcher cmd t; do
    [ "$ev" = PreToolUse ] && [ "$matcher" = Bash ] || continue
    case "$cmd" in "~/.config/dotfiles/hooks/"*) ;; *) continue ;; esac
    hooks+=("./agent-hooks/${cmd##*/}")
    [ -z "$t" ] || [ "$t" -ge "$timeout" ] || timeout="$t"
  done < <(agentfile_hooks)
  [ "${#hooks[@]}" -eq 1 ]
  mkdir -p "$TEST_DOTFILES/bin"
  run /usr/bin/perl scripts/bash-hooks-benchmark.pl --runs 20 "${hooks[@]}"
  echo "$output"
  [ "$status" -eq 0 ]
  p95="$(printf '%s\n' "$output" | sed -n 's/.* p95_ms=\([0-9]*\) .*/\1/p')"
  [ -n "$p95" ]
  [ "$p95" -lt $((timeout * 1000 / 2)) ]
}

@test "a 60 KB quoted note with repeated partial runner names completes in under a second" {
  local body p
  mkdir -p "$TEST_DOTFILES/bin"
  body="$(perl -e 'print "bat mat git\n" x 5000')"
  p="$(payload "cat > a.txt <<'END'
$body
END" "$PWD")"
  run perl -MTime::HiRes=time -e '
    my $start = time;
    $SIG{ALRM} = "DEFAULT";
    alarm 5;
    open my $in, "|-", "./agent-hooks/bash-hooks.sh" or die $!;
    print $in shift;
    close $in or die "hook failed";
    my $elapsed = time - $start;
    print "elapsed=$elapsed\n";
    exit($elapsed >= 1 ? 1 : 0);
  ' "$p"
  case "$output" in *elapsed=*) echo "${output##*elapsed=}" ;; esac
  if [ "$status" -ne 0 ]; then
    local guard
    for guard in "${GUARDS[@]}" prepend-endpoint-path.sh; do
      printf '%s ' "$guard"
      perl scripts/bash-hooks-benchmark.pl --runs 1 --payload "$p" "./agent-hooks/$guard"
    done
    return 1
  fi
  run hook ./agent-hooks/bash-hooks.sh "$(payload "cat > a.txt <<'END'
$body
END
make test" "$PWD")"
  [ "$status" -eq 2 ]
}

@test "large PATH updates preserve the body and apply the same explicit shim" {
  local body command
  mkdir -p "$TEST_DOTFILES/bin"
  body="$(perl -e 'print "regular text\n" x 500')"
  command="/usr/bin/grep value <<'END'
$body
END"
  run hook ./agent-hooks/bash-hooks.sh "$(payload "$command" "$PWD")"
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e --arg expected "$TEST_DOTFILES/bin/grep value <<'END'
$body
END" '.hookSpecificOutput.updatedInput.command | endswith($expected)'
}

@test "#1206: each guard can veto the final queue and PATH command" {
  local copy="$BATS_TEST_TMPDIR/guards" guard
  mkdir -p "$copy" "$TEST_DOTFILES/bin"
  cp -R agent-hooks lib "$copy/"
  for guard in block-guard-limits-edit.sh block-local-tests.sh block-dangerous-git.sh; do
    # Keep the real guard for the original and the stdin check in _suggest.
    # An early exit there can break the writer's pipe before final validation.
    cat > "$copy/agent-hooks/$guard" <<'GUARD'
case "${_dotfiles_hook_command-}" in
  PATH=*"; heavy-run cargo build") echo "final refusal" >&2; exit 2 ;;
esac
GUARD
    cat "agent-hooks/$guard" >> "$copy/agent-hooks/$guard"
    run hook "$copy/agent-hooks/bash-hooks.sh" "$(payload 'cargo build' "$BATS_TEST_TMPDIR")"
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    grep -Fxq 'final refusal' "$BATS_TEST_TMPDIR/err" || {
      echo "Missing final refusal from $guard"
      cat "$BATS_TEST_TMPDIR/err"
      return 1
    }
    cp "agent-hooks/$guard" "$copy/agent-hooks/$guard"
  done
}

@test "#1206: competing Agentbrew updates keep the refusal and retry" {
  local command json
  for command in 'sleep 90; cargo build' 'bash ci-watch-fail-fast.sh 1; cargo build'; do
    json="$(payload "$command" "$BATS_TEST_TMPDIR")"
    if [[ "$command" == bash* ]]; then json="$(jq '.tool_input.run_in_background=true' <<<"$json")"; fi
    run hook ./agent-hooks/bash-hooks.sh "$json"
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    grep -Fxq "${command%cargo build}heavy-run cargo build" "$BATS_TEST_TMPDIR/err"
  done
}
