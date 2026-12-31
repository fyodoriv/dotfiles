#!/usr/bin/env bats
# PreToolUse Bash hook: full test suites and builds must run through heavy-run (#357).

HOOK="./agent-hooks/require-heavy-run.sh"

run_hook() {
  local json
  json="$(jq -cn --arg c "$1" '{tool_input:{command:$c}}')"
  run bash -c 'printf "%s" "$1" | '"$HOOK" _ "$json"
}

@test "blocks unwrapped full runs with the fix-it message" {
  for c in "yarn test:coverage" "npm test" "npm run test" "npm run test:all" "pnpm test" \
           "npx vitest run" "vitest run" "npx jest" "jest" "npx playwright test" \
           "yarn build" "npm run build" "npm run -s build" "bats tests" "bats tests/" \
           "cd app && yarn test" "FOO=1 npm test" "yarn build && yarn lint && yarn test:coverage"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
    [[ "$output" == *'Run this as `heavy-run <command>`.'* ]] || { echo "no message: $c"; return 1; }
  done
}

@test "blocks other headless-browser entry points (e2e, ui, exec playwright, make e2e)" {
  for c in "npm run e2e" "npm run e2e:ci" "yarn e2e" "npm run ui" "pnpm ui:audit" \
           "pnpm exec playwright test" "yarn playwright test" "npm exec playwright test" \
           "npx playwright test --ui" "make e2e" "make test-all" "cd app && npm run ui" \
           "make test-force" "pnpm --filter web e2e" "pnpm -F web run e2e" "pnpm dlx playwright test" "bunx playwright test"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "blocks fake one-test forms and prefixed runs" {
  for c in "npx playwright test -g ." "npx playwright test --config a/b.ts" "pnpm ui -g ''" \
           "npm run e2e -- --grep=." "pnpm e2e ." "pnpm e2e tests/" \
           "npm run e2e -- --config playwright.config.ts" "playwright test -g '.*'" \
           "time make e2e" "timeout 600 make e2e" "env CI=1 make e2e" "nice -n 5 make e2e" \
           "nohup make test-all" "caffeinate -i make e2e" "command make e2e" "exec make e2e" \
           "time nice -n 5 npm run ui"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "allows quoted text, heredoc bodies, and prefixed wrapped runs" {
  for c in 'git commit -m "fix; make e2e now"' 'gh pr create --body "npm ci && make e2e"' \
           "echo 'make e2e && npm test'" "printf 'make test-all\\n'" "time heavy-run make e2e" \
           "nice -n 5 heavy-run npm run ui" "timeout 600 heavy-run make e2e" "pnpm ui -g 'login flow'"; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
  run_hook $'cat > notes.md <<\'EOF\'\nmake e2e\nnpm test\nEOF\ngit status'
  [ "$status" -eq 0 ] || { echo "blocked heredoc ($output)"; return 1; }
  run_hook $'git commit -q -F - <<EOF\nfix: x\n\nmake e2e\nEOF'
  [ "$status" -eq 0 ] || { echo "blocked heredoc2 ($output)"; return 1; }
  run_hook $'cat <<\'EOF\'\nhi\nEOF\nmake e2e'
  [ "$status" -eq 2 ] || { echo "heredoc hid a real run"; return 1; }
}

@test "blocks prefix flags, sudo, control flow, flag values, and command substitution" {
  for c in "time -p npm test" "timeout -s KILL 5 npm test" "nice -n 10 make e2e" "env A=1 make e2e" \
           "env -u FOO make e2e" "sudo npm test" "sudo -u me make e2e" "caffeinate -t 60 make e2e" \
           "if true; then npm test; fi" "while true; do make e2e; done" "true && (npm test)" \
           "{ make e2e; }" "for f in a b; do npm run ui; done" \
           "npx playwright test --output out/res" "npx playwright test --outputFile a/b.xml" \
           "npm run e2e -- --output-dir results/run1" \
           'echo "$(npm test)"' 'echo "`make e2e`"'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "vitest and jest: a flag value is not a test file" {
  for c in "npx vitest --reporter=junit --outputFile a/b.xml" "npx jest --outputFile a/b.json" \
           "vitest run --outputFile a/b.xml" "npx vitest run --coverage.reportsDirectory cov/out"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
  for c in "npx vitest run src/a.test.ts" "npx jest src/x.test.js" "npx vitest run -t foo" \
           "npx vitest --outputFile a/b.xml src/a.test.ts"; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
}

@test "allows wrapped prefixed runs, control flow, and test filters" {
  for c in "time -p heavy-run make e2e" "sudo heavy-run make e2e" "timeout -s KILL 5 heavy-run npm test" \
           "if true; then heavy-run npm test; fi" "npm run test -- -t foo" "pnpm ui -t foo" \
           "npx playwright test --headed tests/a.spec.ts" 'echo "hello (world)"' 'echo "$(date)"' \
           "if true; then echo ok; fi"; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
}

@test "allows wrapped runs and single-file runs" {
  for c in "heavy-run yarn test:coverage" "heavy-run npm run build" "npx vitest run one.test.ts" \
           "npx vitest run src/a/b.test.ts" "npx jest src/x.test.js" "bats tests/foo.bats" \
           "bats -f 'x' tests/foo.bats" "git status" "echo npm test" "rg 'yarn build' docs" \
           "cd app && heavy-run yarn test" "npm install" "npm run lint" \
           "pnpm ui -g login" "pnpm ui tests/one.spec.ts" "npm run e2e -- --grep=login" "npx playwright test -g login" \
           "npx playwright test tests/a.spec.ts" "make -n e2e" "make --dry-run test-all" "pnpm exec playwright test -g x" \
           "heavy-run npm run ui" "heavy-run make e2e" "pnpm exec playwright install" "make lint"; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
}

@test "blocks npx and npm exec with flags and version suffixes, and node_modules/.bin paths" {
  for c in "npx -y playwright@1 test" "npx --yes playwright@1.40.0 test" "npx -y vitest@2 run" \
           "npm exec -y playwright test" "npm exec --yes -- playwright test" "npm exec -p playwright playwright test" \
           "pnpm dlx playwright@1 test" "pnpm exec -- playwright test" \
           "./node_modules/.bin/playwright test" "node_modules/.bin/vitest run" "/usr/bin/make e2e"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "blocks bun, turbo, and gmake" {
  for c in "bun test" "bun run test" "bun run e2e" "bun x playwright test" "bunx -y playwright@1 test" \
           "turbo run test" "turbo test" "turbo run build --filter=web" "turbo run e2e" "gmake e2e" "gmake test-all"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "blocks bash -c and sh -c strings, and command substitution inside a word" {
  for c in 'bash -c "make e2e"' "sh -c 'npm test'" 'bash -lc "cd app && yarn test"' 'sudo bash -c "make e2e"' \
           'zsh -c "bun run e2e"' 'bash -c "bash -c \"make e2e\""' \
           'make -j$(nproc) e2e' 'make -j`nproc` e2e' 'make -j"$(nproc)" e2e' 'make -j$(sysctl -n hw.ncpu) test-all'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
}

@test "blocks vitest, jest, and turbo behind exec, dlx, and bun x" {
  for c in "pnpm exec vitest" "npm exec -- jest" "pnpm dlx vitest" "bun x vitest" "pnpm exec turbo run test" \
           "yarn dlx vitest run" "npm exec -y vitest@2 run"; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
  for c in "pnpm exec vitest run src/a.test.ts" "npm exec -- jest src/x.test.js" "pnpm exec turbo run lint" \
           "heavy-run pnpm exec vitest" "pnpm exec prettier --check ."; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
}

@test "blocks bash -c behind timeout, nice, caffeinate, and shell flags with values" {
  for c in 'timeout 600 bash -c "make e2e"' 'nice -n 5 bash -c "make e2e"' 'caffeinate -i bash -c "make e2e"' \
           'bash -euo pipefail -c "make e2e"' 'timeout -s KILL 600 sh -c "npm test"'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
  done
  for c in 'timeout 600 bash -c "heavy-run make e2e"' 'nice -n 5 bash -c "heavy-run make e2e"' \
           'caffeinate -i bash -c "heavy-run make e2e"' 'bash -euo pipefail -c "heavy-run make e2e"' \
           'timeout 600 bash -c "echo hi"'; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
}

@test "allows the new forms under heavy-run and their single-test runs" {
  for c in "heavy-run npx -y playwright@1 test" "heavy-run npm exec -y playwright test" \
           "heavy-run ./node_modules/.bin/playwright test" "~/bin/heavy-run make e2e" "heavy-run bun test" \
           "heavy-run turbo run test" "heavy-run gmake e2e" 'bash -c "heavy-run make e2e"' "sh -c 'heavy-run npm test'" \
           'heavy-run make -j$(nproc) e2e' \
           "npx -y playwright@1 test -g login" "npx -y vitest@2 run src/a.test.ts" "./node_modules/.bin/playwright test tests/a.spec.ts" \
           "bun test src/a.test.ts" "turbo run lint" "bun install" "npx -y prettier@3 --check ." \
           'bash -c "echo hi"' 'git commit -m "run bash -c \"make e2e\" later"' 'echo "x; bash -c \"make e2e\""' \
           'make -j$(nproc) lint' 'echo $(date)'; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
  done
}

@test "HEAVY_RUN_HOOK=off turns the hook off" {
  json='{"tool_input":{"command":"npm test"}}'
  run env HEAVY_RUN_HOOK=off bash -c 'printf "%s" "$1" | '"$HOOK" _ "$json"
  [ "$status" -eq 0 ]
}

@test "empty or non-Bash input passes" {
  run bash -c "printf '{}' | $HOOK"
  [ "$status" -eq 0 ]
}

@test "the hook is wired in the Agentfile and installed by the agent-hooks script" {
  # Its Bash hook is bash-hooks.sh, which runs it in-process (#921).
  grep -q 'hooks/bash-hooks.sh' Agentfile.yaml
  grep -q '^_dotfiles_guards=(.*require-heavy-run.sh' agent-hooks/bash-hooks.sh
  grep -q 'require-heavy-run.sh' .chezmoiscripts/run_after_agent-hooks.sh
  grep -q 'test-command.sh' .chezmoiscripts/run_after_agent-hooks.sh
}

@test "Bats exemptions require explicit test scope" {
  local c failures=0
  for c in 'bats -f "one test" tests/one.bats' 'bats tests/one.bats' \
           'bats -f "one test" tests/one.bats tests/two.bats'; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; failures=$((failures + 1)); }
  done
  for c in 'bats tests/' 'bats tests/ tests/one.bats' 'bats tests/*.bats'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "allowed: $c ($status)"; failures=$((failures + 1)); }
  done
  [ "$failures" -eq 0 ]
}

# 2026-11-15: an agent ran a gate script under `nice -n 15` outside heavy-run
# beside another heavy job, and the Mac froze (forced power-off). Project gate
# scripts and parallel pytest runs must queue like npm and cargo runs do.
@test "blocks unwrapped project gate scripts and parallel or whole-suite pytest" {
  local c failures=0
  for c in "scripts/check.sh" "scripts/check.sh fast" "./scripts/check.sh" "bash scripts/check.sh fast" \
           "nice -n 15 scripts/check.sh" "CHECK_STEPS=unit scripts/check.sh" "scripts/e2e.sh" \
           "nice -n 15 scripts/public-readiness.sh --release --released --first-run" \
           "uv run pytest -q -n 8 tests/unit" "uv run pytest -n auto" "uv run pytest -q" \
           "uv run --frozen pytest tests/unit" "pytest --numprocesses=4 tests/a.py" \
           "python -m pytest -n 8 tests/a.py" "cd app && uv run pytest" \
           "bash -x scripts/check.sh" "sh -e scripts/check.sh fast" "bash --noprofile scripts/check.sh" \
           "source scripts/check.sh" ". scripts/check.sh" "python -I -m pytest" "python3 -X dev -m pytest" \
           "python3 -mpytest" "uv tool run pytest" "uv run --with-editable . pytest" "uv run --no-group dev pytest" \
           "uv run --index https://x.example.com pytest" "pytest tests/unit tests/unit/test_a.py" \
           "pytest tests/unit/test_a.py tests/e2e" "pytest --ignore-glob setup.py" \
           "pytest -k '' -n 8" "pytest -k '' tests/" "python3 -Im pytest" "python3 -Bm pytest" \
           'pytest "tests/"' 'uv run pytest -q "tests/unit"' 'pytest "$TESTS"' 'pytest --log-cli-level "INFO"' \
           "pytest -k '' \"tests/\"" "pytest tests/a.py unit" "pytest tests/a.py src" \
           "pytest tests/a.py --rootdir . tests" 'bash "scripts/check.sh"' '"scripts/check.sh" fast' 'uv run "pytest"' \
           'bash "check.sh"' '"python3" -m pytest' '"uv" run pytest' '"${ROOT}/scripts/check.sh" fast'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; failures=$((failures + 1)); }
  done
  [ "$failures" -eq 0 ]
}

@test "allows single pytest files, light gate modes and self-queuing scripts" {
  local c failures=0
  for c in "uv run pytest tests/unit/test_a.py::test_b -q" "uv run pytest -q tests/a.py tests/b.py" \
           "pytest -n 0 tests/a.py" "uv run pytest -k version -q" "scripts/check.sh inputs unit" \
           "scripts/check.sh --help" "scripts/public-readiness.sh" "scripts/public-readiness.sh --tree HEAD" \
           "scripts/batch-gate.sh 1 2" "heavy-run scripts/check.sh fast" \
           "heavy-run nice -n 15 scripts/public-readiness.sh --first-run" "uv run ruff check ." \
           "uv run careerbrew actions" "grep -n check.sh AGENTS.md" "pytest --version" "pytest -V" \
           "pytest --help" "uv run pytest -q --co" "pytest --collect-only" "pytest --fixtures" "pytest --markers" \
           "uv sync" "uv run python script.py" "bash -n scripts/check.sh" "bash -x -n scripts/check.sh" \
           "uv run pytest tests/x.py -q 2>&1 | tail -20" "uv run pytest tests/x.py -q > out.log 2>&1" \
           "pytest tests/a.py -q 2>/dev/null" "pytest tests/a.py --log-cli-level INFO" "pytest tests/a.py --count 3" \
           "pytest 'tests/a.py::test_x[case-1]'" "python3 -m pip install x" "pytest 'tests/a.py'" \
           'pytest tests/a.py -m "not slow"' 'pytest tests/a.py -k "foo or bar"' "pytest tests/a.py --log-cli-level INFO" \
           "pytest -v tests/a.py tests/b.py >> log.txt" \
           'pytest -k "test_foo"' 'pytest "$PWD/tests/a.py"' 'pytest "tests/a.py::test_x[a b]"' 'git commit -m "scripts/check.sh"' \
           'echo "${ROOT}/scripts/check.sh"' 'pytest "${ROOT}/tests/a.py"' 'git commit -m "tests/a.py::test_x (pytest)"' 'git commit -m "bash"'; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; failures=$((failures + 1)); }
  done
  [ "$failures" -eq 0 ]
}

# #877: the refusal can print the exact wrapped command.
run_hook_in() {
  local json
  json="$(jq -cn --arg c "$2" --arg d "$1" '{tool_input:{command:$c},cwd:$d}')"
  run env -u DOTFILES_ALLOW_LOCAL_TESTS bash -c 'printf "%s" "$1" | '"$HOOK" _ "$json"
}

# The suggested command: the lines between the two fixed message lines.
suggested() {
  printf '%s\n' "$output" | sed -n '/^Run this exact command instead:$/,/^In Claude Code/p' | sed '1d;$d'
}

@test "a refusal prints the exact heavy-run command and the run_in_background hint" {
  local d="$BATS_TEST_TMPDIR/plain" c want failures=0
  mkdir -p "$d"
  while IFS='#' read -r c want; do
    run_hook_in "$d" "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; failures=$((failures + 1)); continue; }
    [ "$(suggested)" = "$want" ] || { echo "suggested for $c: $(suggested)"; failures=$((failures + 1)); }
    [[ "$output" == *'set run_in_background: true'* ]] || { echo "no background hint: $c"; failures=$((failures + 1)); }
    run_hook_in "$d" "$want"
    [ "$status" -eq 0 ] || { echo "suggestion still refused: $want"; failures=$((failures + 1)); }
  done <<'CASES'
cargo test#heavy-run cargo test
cd app && yarn test#cd app && heavy-run yarn test
time make e2e#time heavy-run make e2e
if true; then make e2e; fi#if true; then heavy-run make e2e; fi
yarn build && yarn lint && yarn test:coverage#heavy-run yarn build && yarn lint && heavy-run yarn test:coverage
cargo test 2>&1 | tail -5#heavy-run cargo test 2>&1 | tail -5
bats tests/#heavy-run bats tests/
CASES
  run_hook_in "$d" $'git status\ncargo build'
  [ "$status" -eq 2 ] || { echo "multi-line not blocked"; failures=$((failures + 1)); }
  [ "$(suggested)" = $'git status\nheavy-run cargo build' ] || { echo "multi-line: $(suggested)"; failures=$((failures + 1)); }
  [ "$failures" -eq 0 ]
}

@test "a wrapped command stays unchanged and passes" {
  local d="$BATS_TEST_TMPDIR/plain" c
  mkdir -p "$d"
  for c in "heavy-run cargo test" "cd app && heavy-run yarn test" "time heavy-run make e2e"; do
    run_hook_in "$d" "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; return 1; }
    [ -z "$output" ] || { echo "output for $c: $output"; return 1; }
  done
}

@test "#1206: native hook input keeps refusals on stderr and emits no update" {
  local plain="$BATS_TEST_TMPDIR/plain" checkout="$BATS_TEST_TMPDIR/checkout"
  local err="$BATS_TEST_TMPDIR/stderr" host cwd command envelope json
  mkdir -p "$plain" "$checkout/agent-hooks" "$checkout/bin"
  touch "$checkout/agent-hooks/require-heavy-run.sh" "$checkout/bin/dotfiles-doctor"

  for host in claude-default claude-auto codex checkout; do
    cwd="$plain"
    command="cargo test"
    case "$host" in
      claude-auto) envelope='{"permission_mode":"auto","transcript_path":"/tmp/fixture.jsonl"}' ;;
      codex) envelope='{"turn_id":"fixture-turn"}' ;;
      *) envelope='{"permission_mode":"default","transcript_path":"/tmp/fixture.jsonl"}' ;;
    esac
    if [ "$host" = checkout ]; then
      cwd="$checkout"
      command="bats tests/"
    fi
    json="$(jq -cn --argjson envelope "$envelope" --arg cwd "$cwd" --arg command "$command" \
      '$envelope + {hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$cwd,tool_input:{command:$command}}')"
    run env -u DOTFILES_ALLOW_LOCAL_TESTS -u HEAVY_RUN_HOOK bash -c \
      'printf "%s" "$1" | "$2" 2>"$3"' _ "$json" "$HOOK" "$err"
    [ "$status" -eq 2 ] && [ -z "$output" ] || {
      echo "$host: expected exit 2 and empty stdout, got $status ($output)"
      return 1
    }
    grep -Fq 'must queue on the Mac-wide lock' "$err"
    if [ "$host" = checkout ]; then
      if grep -Fq 'Run this exact command instead:' "$err"; then
        echo "checkout: got a retry for a forbidden local suite"
        return 1
      fi
    else
      grep -Fxq 'heavy-run cargo test' "$err"
      grep -Fq 'set run_in_background: true' "$err"
    fi
  done
}

@test "no suggestion when the part is ambiguous, not plain text, or holds env values" {
  local d="$BATS_TEST_TMPDIR/plain" c
  mkdir -p "$d"
  for c in "cargo test; cargo test" 'bash -c "make e2e"' 'make -j$(nproc) e2e' "exec -a x make e2e" \
           "FOO=1 npm test" "env CARGO_BUILD_JOBS=1 cargo build" "cd app && SECRET=x yarn test" \
           "HEAVY_RUN_HELD=SYNTHETIC_FOREIGN cargo test" "cargo test --features x # HEAVY_RUN_HELD" \
           $'cargo test\e[2J' $'cargo test \xc3\xa9'; do
    run_hook_in "$d" "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
    [[ "$output" == *'Run this as `heavy-run <command>`.'* ]] || { echo "no message: $c"; return 1; }
    [[ "$output" != *'Run this exact command instead'* ]] || { echo "suggested for $c: $output"; return 1; }
  done
}

@test "no suggestion where block-local-tests forbids local test runs" {
  local d="$BATS_TEST_TMPDIR/checkout" c
  mkdir -p "$d/agent-hooks" "$d/bin"
  touch "$d/agent-hooks/require-heavy-run.sh" "$d/bin/dotfiles-doctor"
  for c in "bats tests/" "make e2e" "cd sub && make test-all"; do
    run_hook_in "$d" "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c"; return 1; }
    [[ "$output" != *'Run this exact command instead'* ]] || { echo "suggested in checkout for $c: $output"; return 1; }
  done
  # A build that block-local-tests allows still gets its exact command.
  run_hook_in "$d" "cargo build"
  [ "$status" -eq 2 ]
  [ "$(suggested)" = "heavy-run cargo build" ]
}

@test "HEAVY_RUN_HOOK=off still turns the hook off with no message" {
  json='{"tool_input":{"command":"cargo test"},"cwd":"/tmp"}'
  run env HEAVY_RUN_HOOK=off bash -c 'printf "%s" "$1" | '"$HOOK" _ "$json"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "#1171 blocks unqueued runs behind wrappers and literal command names" {
  local c
  for c in 'eval make test-all' '/usr/bin/time make e2e' "'make' e2e" '"make" e2e' \
           '\make e2e' 'xargs make test-all <<< x' $'bash <<\'EOF\'\nmake test-all\nEOF' \
           'arch -arm64 make e2e' 'mise exec -- make e2e' 'direnv exec . make e2e' \
           'yarn workspace web test' 'gtimeout 30 make e2e' 'stdbuf -o L make e2e' \
           'taskpolicy -b make e2e' 'eval "make test-all"' '/usr/bin/env "time" \make e2e' \
           'xargs -I{} -n 1 make e2e' $'/bin/sh <<-END\n\tmake e2e\n\tEND'; do
    run_hook "$c"
    [ "$status" -eq 2 ] && [[ "$output" == *"must queue"* ]] || {
      echo "expected a refusal, got $status for $c ($output)"; return 1
    }
  done
}

@test "#1171 allows light commands, inert text and queued runs" {
  local c
  for c in 'eval make lint' '/usr/bin/time make lint' "'make' -n e2e" '"make" lint' \
           '\make lint' 'xargs -n 1 echo make test-all' $'cat <<EOF\nmake test-all\nEOF' \
           $'bash <<EOF\necho "make e2e"\nEOF' $'bash -n <<EOF\nmake test-all\nEOF' \
           $'heavy-run bash <<EOF\nmake test-all\nEOF' 'arch -arm64 make lint' \
           'mise exec -- heavy-run make e2e' 'direnv exec . make lint' 'yarn workspace web lint' \
           'yarn workspace web test src/a.test.js' 'gtimeout 30 make -n e2e' \
           'stdbuf -o L rg make' 'taskpolicy -b git status' 'echo "eval make e2e"' \
           'git commit -m "yarn workspace web test"'; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "expected 0, got $status for $c"; return 1; }
  done
}

# #1523: each of these ran a test in Bash or zsh and passed the hook.
@test "#1523 blocks runs behind here-doc openers, fed shells, redirects and modifiers" {
  command -v shfmt >/dev/null 2>&1 || skip "needs shfmt"
  local c failures=0
  for c in $'cat <<EOF\n$(cargo test)\nEOF' $'cat <<\'EOF\' | bash\ncargo test\nEOF' \
           "echo 'cargo test' | sh" $'echo "<<EOF"\ncargo test\nEOF' $'# <<EOF\ncargo test\nEOF' \
           $'cat <<\'EOF\' > "$(bash)"\ncargo test\nEOF' "<<E cargo test;#'" $'<<E cargo test\n#<#' \
           $'#<#\n- cargo test' $'#\'\ncargo test' \
           $'printf \'cargo test\\n\' | bash -s' "bash <<< 'cargo test'" "echo cargo test | timeout 5 bash -eu" \
           $'{ echo \'make e2e\'; } | (sh)' $'cat <<A | cat | sh\nmake e2e\nA' \
           '> out.log cargo test' '2>/dev/null make e2e' 'noglob cargo test' '<<A <<B cargo test'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; failures=$((failures + 1)); }
  done
  [ "$failures" -eq 0 ]
}

@test "#1523 keeps text that no shell runs, and queued runs" {
  local c failures=0
  for c in "echo 'cargo test' | grep cargo" "echo 'cargo test' | sh -n" "echo 'cargo test' | bash lint.sh" \
           "echo 'cargo test' | shasum" "echo 'cargo test' || sh" "echo 'cargo test' | heavy-run bash" \
           "echo hello | sh" "bash <<< 'echo \"cargo test\"'" \
           $'cat <<\'EOF\'\n$(cargo test)\nEOF' $'cat <<EOF\n$(heavy-run cargo test)\nEOF' \
           $'cat <<\'EOF\' | grep make\nmake e2e\nEOF' $'bash -c \'cat\' <<\'EOF\'\nmake e2e\nEOF' \
           $'git commit -F - <<\'EOF\'\necho \'cargo test\' | sh\nEOF' \
           $'gh pr create --body "$(cat <<\'EOF\'\nran `cargo test` | sh\nEOF\n)"' \
           '2>/dev/null ls' '> out.log heavy-run cargo test'; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c ($output)"; failures=$((failures + 1)); }
  done
  [ "$failures" -eq 0 ]
}

# Review of #1536: a skip of "-" in raw text refused Markdown bullets in notes.
@test "#1523 keeps notes with Markdown bullets and code tags" {
  local c failures=0
  for c in $'ls # it\'s here\necho \'Next:\n- cargo test\n\'' \
           $'cat > notes.md <<\\EOF\n- cargo test\nEOF' $'cat > notes.md <<\'END NOTES\'\n- cargo test\nEND NOTES' \
           $'cat > notes.md <<\'!\'\n- cargo test\n!' $'cat <<A > a.md; cat <<B > b.md\n- cargo test\nA\n- cargo test\nB' \
           $'cat > a.html <<\\EOF\n<code> cargo test</code>\nEOF' $'cat > notes.md <<\\EOF\n- make test\nnoglob cargo test\nEOF' \
           $'git commit -m \'notes\n- cargo test\n\'' "noglob heavy-run cargo test" "noglob ls" \
           "echo '$(printf 'x%.0s' {1..20000})' | sh"; do
    run_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: ${c:0:200} ($output)"; failures=$((failures + 1)); }
  done
  [ "$failures" -eq 0 ]
}

@test "#1523 gives no retry command that starts a zsh word as a program" {
  command -v shfmt >/dev/null 2>&1 || skip "needs shfmt"
  local d="$BATS_TEST_TMPDIR/plain" c
  mkdir -p "$d"
  for c in "noglob cargo test" "cargo build; - cargo test"; do
    run_hook_in "$d" "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; return 1; }
    [[ "$output" != *'Run this exact command instead'* ]] || { echo "suggested: $output"; return 1; }
  done
}

@test "the command reader gives the same answer with and without earlier text (#1670)" {
  source ./agent-hooks/test-command.sh
  local mode c alone before='echo e-5; '
  for mode in queue local; do
    for c in 'bash -c "echo hi"' 'sh -c "echo \$HOME"' 'eval "echo hi"' 'npx -c "echo hi"'; do
      alone="$(printf '%s\n' "$c" | _strip_text "$mode" 2>&1)"
      run _strip_text "$mode" <<<"$before$c"
      [ "$output" = "$before$alone" ] || { echo "$mode: $c: $output"; return 1; }
    done
  done
}

@test "commands with escaped text stay refused (#1670)" {
  for c in 'bash -c "echo \$HOME; make e2e"' 'sh -c "echo \$(make e2e)"' 'bash -c "echo \$(date); npm test"' \
           'eval "echo \$x; make e2e"' 'npx -c "echo \$x; make e2e"' 'echo a-z; bash -c "make e2e"'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "not blocked: $c ($output)"; return 1; }
  done
}

@test "#1206: queue detection sees independent jobs and quoted env assignments" {
  local c
  for c in 'echo ready & cargo test' "env 'MODE=ci' cargo test" 'env "MODE=ci" cargo build' \
           'echo ready |& cargo test' 'echo ready && cargo build'; do
    run_hook "$c"
    [ "$status" -eq 2 ] || { echo "$c"; return 1; }
  done
  for c in 'echo ready &>cargo' 'echo ready >&cargo' 'echo "one & cargo test"'; do
    run_hook "$c"
    [ "$status" -eq 0 ]
  done
}

# Only the hook reads the command strings. Compare both streams byte for byte.
check_native_queue() {
  local host json want="$1" command="$2" retry="${3-}" expected="$BATS_TEST_TMPDIR/expected"
  : > "$expected"
  if [ "$want" = 2 ]; then
    printf '%s\n' 'BLOCKED: a full test suite or build must queue on the Mac-wide lock. Run this as `heavy-run <command>`.' > "$expected"
    if [ -n "$retry" ]; then
      printf '%s\n' 'Run this exact command instead:' "$retry" \
        'In Claude Code, also set run_in_background: true. A queued run can wait longer than the Bash timeout.' >> "$expected"
    fi
  fi
  for host in claude codex; do
    json="$(jq -cn --arg host "$host" --arg cwd "$BATS_TEST_TMPDIR" --arg command "$command" '
      {tool_name:"Bash",hook_event_name:"PreToolUse",cwd:$cwd,tool_input:{command:$command}} +
      (if $host == "codex" then {turn_id:"fixture"} else {permission_mode:"default",transcript_path:"fixture"} end)')"
    run env -u HEAVY_RUN_HOOK bash -c 'printf "%s" "$1" | "$2" >"$3/out" 2>"$3/err"' _ "$json" "$HOOK" "$BATS_TEST_TMPDIR"
    [ "$status" -eq "$want" ] || { echo "$host: $command expected $want got $status"; return 1; }
    [ ! -s "$BATS_TEST_TMPDIR/out" ] || return 1
    diff -u "$expected" "$BATS_TEST_TMPDIR/err" || { echo "$host: $command"; return 1; }
  done
}

@test "#1206: native hosts allow Cargo formatting and revision arguments" {
  local c
  while IFS= read -r c; do
    check_native_queue 0 "$c"
  done <<'CASES'
cargo fmt
cargo fmt --all
cargo fmt -p fixture
cargo fmt -- --check
cargo +nightly fmt --all -- --check
cargo +stable fmt -p fixture
cd app && cargo +1.85.0 fmt --check; echo done
git show ${REF}:scripts/check.sh
git show "${REF}:scripts/check.sh"
git show $REF:scripts/check.sh
git show ${REF}:scripts/e2e.sh
git cat-file -p ${REF}:scripts/check.sh
echo ${REF}:scripts/e2e.sh
echo ${_REF2}:scripts/check.sh && cargo fmt
CASES
}

@test "#1206: native hosts still refuse each heavy command near light forms" {
  local c retry
  while IFS='^' read -r c retry; do
    check_native_queue 2 "$c" "$retry"
  done <<'CASES'
cargo fmt; cargo build^cargo fmt; heavy-run cargo build
cargo fmt && cargo test^cargo fmt && heavy-run cargo test
cargo fmt | cargo check^cargo fmt | heavy-run cargo check
cargo fmt & cargo test^cargo fmt & heavy-run cargo test
{ cargo test; }^{ heavy-run cargo test; }
(cargo test)^(heavy-run cargo test)
echo $(cargo test)^echo $(heavy-run cargo test)
git show ${REF}:scripts/check.sh && cargo build^git show ${REF}:scripts/check.sh && heavy-run cargo build
echo ${REF}:scripts/e2e.sh; cargo test^echo ${REF}:scripts/e2e.sh; heavy-run cargo test
${REF}scripts/check.sh
echo ${REF}scripts/e2e.sh
echo ${REF:-x}:scripts/check.sh
${REF}:scripts/check.sh
bash ${REF}:scripts/e2e.sh
find . -exec ${REF}:scripts/check.sh {} +
cargo +nightly test^heavy-run cargo +nightly test
cargo +nightly fmt && cargo +nightly build^cargo +nightly fmt && heavy-run cargo +nightly build
cargo fmt-alias^heavy-run cargo fmt-alias
cargo unknown^heavy-run cargo unknown
cargo fmt && env 'MODE=ci' cargo test
CASES
}
