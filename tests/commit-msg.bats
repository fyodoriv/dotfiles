#!/usr/bin/env bats
# Tests for commit-msg hook — conventional commits enforcement

load test_helper

HOOK="$BATS_TEST_DIRNAME/../git-hooks/commit-msg"

setup() {
  TEST_DIR="$(mktemp -d)"
  MSG_FILE="$TEST_DIR/COMMIT_EDITMSG"
  # Clear orchestrator pipeline env vars so tests run in a clean non-pipeline
  # context unless they explicitly set MINSKY_PIPELINE=1.
  unset MINSKY_PIPELINE
}

teardown() {
  rm -rf "$TEST_DIR"
}

# Helper: write message to file and run hook
run_hook() {
  echo "$1" > "$MSG_FILE"
  run "$HOOK" "$MSG_FILE"
}

# ── Valid conventional commits ────────────────────────────────────

@test "commit-msg checks the X11 subjects outside a Git repo" {
  cd "$TEST_DIR"
  run_hook "bad subject"
  [ "$status" -ne 0 ]
  run_hook "feat: add revamp fixture"
  [ "$status" -eq 0 ]
}

@test "commit-msg ignores valid headers and exemptions in the body" {
  run_hook $'bad subject\n\nfeat: valid body line'
  [ "$status" -ne 0 ]
  run_hook $'bad subject\n\nfixup! unrelated change'
  [ "$status" -ne 0 ]
}

@test "commit-msg does not load commitlint config from the clone" {
  cd "$TEST_DIR"
  echo 'throw new Error("untrusted config")' > commitlint.config.cjs
  run_hook "feat: fixture"
  [ "$status" -eq 0 ]
  run_hook "v1.2.3"
  [ "$status" -ne 0 ]
}

@test "commit-msg sends only the header to commitlint and honors its rejection" {
  cat > "$TEST_DIR/commitlint" <<'SH'
#!/bin/sh
cat > "$HEADER_FILE"
exit 1
SH
  chmod +x "$TEST_DIR/commitlint"
  export HEADER_FILE="$TEST_DIR/header" PATH="$TEST_DIR:$PATH"
  run_hook $'feat: add revamp fixture\n\nBody text'
  [ "$status" -ne 0 ]
  [ "$(cat "$HEADER_FILE")" = "feat: add revamp fixture" ]
}

@test "commit-msg accepts feat: message" {
  run_hook "feat: add login flow"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts fix: message" {
  run_hook "fix: resolve crash on startup"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts docs: message" {
  run_hook "docs: update README"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts chore: message" {
  run_hook "chore: bump dependencies"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts test: message" {
  run_hook "test: add unit tests for auth module"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts refactor: message" {
  run_hook "refactor: extract helper function"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts type with scope" {
  run_hook "feat(auth): add login flow"
  [ "$status" -eq 0 ]
}

@test "commit-msg accepts all valid types" {
  for type in feat fix docs style refactor perf test build ci chore revert hotfix release; do
    echo "$type: valid message" > "$MSG_FILE"
    run "$HOOK" "$MSG_FILE"
    [ "$status" -eq 0 ]
  done
}

@test "commit-msg accepts the breaking-change mark with and without a scope" {
  run_hook "refactor!: remove x"
  [ "$status" -eq 0 ]
  run_hook "refactor(cli)!: remove x"
  [ "$status" -eq 0 ]
}

# ── Invalid messages ─────────────────────────────────────────────

@test "commit-msg rejects message without type prefix" {
  run_hook "add login flow"
  [ "$status" -ne 0 ]
  [[ "$output" == *"conventional commits"* ]]
}

@test "commit-msg rejects unknown type" {
  run_hook "feature: add login flow"
  [ "$status" -ne 0 ]
}

@test "commit-msg rejects missing colon" {
  run_hook "feat add login flow"
  [ "$status" -ne 0 ]
}

@test "commit-msg rejects missing description after colon" {
  run_hook "feat: "
  [ "$status" -ne 0 ]
}

@test "commit-msg rejects capitalized type" {
  run_hook "Feat: add login flow"
  [ "$status" -ne 0 ]
}

@test "commit-msg rejects a misplaced or doubled breaking-change mark" {
  for header in "refactor!!: remove x" "refactor!(cli): remove x" \
    "refactor !: remove x" "refactor!: " "feature!: remove x"; do
    run_hook "$header"
    [ "$status" -ne 0 ] || return 1
  done
}

# ── Header length enforcement ────────────────────────────────────

@test "commit-msg accepts message at 72 chars" {
  # "feat: " is 6 chars, need 66 more chars of description = 72 total
  msg="feat: $(printf 'x%.0s' {1..66})"
  [ ${#msg} -eq 72 ]
  run_hook "$msg"
  [ "$status" -eq 0 ]
}

@test "commit-msg rejects message over 72 chars" {
  # "feat: " is 6 chars, 68 more = 74 total (over limit)
  msg="feat: $(printf 'x%.0s' {1..68})"
  [ ${#msg} -gt 72 ]
  run_hook "$msg"
  [ "$status" -ne 0 ]
  [[ "$output" == *"72 characters"* ]]
}

# ── Skip logic (merge, fixup, auto-generated) ────────────────────

@test "commit-msg skips merge commits" {
  run_hook "Merge branch 'feature' into main"
  [ "$status" -eq 0 ]
}

@test "commit-msg skips fixup commits" {
  run_hook "fixup! feat: original message"
  [ "$status" -eq 0 ]
}

@test "commit-msg skips squash commits" {
  run_hook "squash! feat: original message"
  [ "$status" -eq 0 ]
}

@test "commit-msg skips amend commits" {
  run_hook "amend! feat: original message"
  [ "$status" -eq 0 ]
}

@test "commit-msg skips Revert commits" {
  run_hook "Revert \"feat: something\""
  [ "$status" -eq 0 ]
}

@test "commit-msg skips sync: auto-generated commits" {
  run_hook "sync: auto-update 2024-01-01"
  [ "$status" -eq 0 ]
}

@test "commit-msg skips wip commits" {
  run_hook "wip"
  [ "$status" -eq 0 ]
}

# ── Error output quality ─────────────────────────────────────────

@test "commit-msg error shows the rejected message" {
  run_hook "bad commit message"
  [ "$status" -ne 0 ]
  [[ "$output" == *"bad commit message"* ]]
}

@test "commit-msg error shows valid types" {
  run_hook "bad commit message"
  [ "$status" -ne 0 ]
  [[ "$output" == *"feat"* ]]
  [[ "$output" == *"fix"* ]]
}

# ── Strip tool-specific Co-Authored-By trailers ───────────────────

# Helper: write a multi-line message to the file and run the hook.
# Cannot use run_hook because it uses echo which collapses newlines.
write_msg() {
  printf '%s' "$1" > "$MSG_FILE"
}

@test "commit-msg strips Co-Authored-By Devin trailer by name" {
  write_msg "feat: add feature

Some details here.

Co-Authored-By: Devin <158243242+devin-ai-integration[bot]@users.noreply.github.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By: Devin" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg strips Co-Authored-By Claude trailer by name" {
  write_msg "feat: add feature

Co-Authored-By: Claude <noreply@anthropic.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By: Claude" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg strips Co-Authored-By by devin-ai-integration email" {
  # Agents sometimes use a display name like 'devin-ai-integration[bot]' —
  # match on email pattern too so name variations don't slip through.
  write_msg "feat: add feature

Co-Authored-By: devin-ai-integration[bot] <158243242+devin-ai-integration[bot]@users.noreply.github.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "devin-ai-integration" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg strips multiple agent trailers in one commit" {
  write_msg "feat: add feature

Co-Authored-By: Devin <158243242+devin-ai-integration[bot]@users.noreply.github.com>
Co-Authored-By: Claude <noreply@anthropic.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -cE "Co-Authored-By: (Devin|Claude)" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg preserves human Co-Authored-By trailers" {
  # Real human co-authors must pass through unchanged.
  write_msg "feat: add feature

Co-Authored-By: Alice Smith <alice@example.com>
Co-Authored-By: Bob Jones <bob@company.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By: Alice Smith" "$MSG_FILE"
  [ "$output" = "1" ]
  run grep -c "Co-Authored-By: Bob Jones" "$MSG_FILE"
  [ "$output" = "1" ]
}

@test "commit-msg preserves human trailers when agent trailers are also present" {
  write_msg "feat: add feature

Co-Authored-By: Alice Smith <alice@example.com>
Co-Authored-By: Devin <158242+devin-ai-integration[bot]@users.noreply.github.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By: Alice Smith" "$MSG_FILE"
  [ "$output" = "1" ]
  run grep -c "Co-Authored-By: Devin" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg leaves foreign trailer untouched when MINSKY_PIPELINE is set" {
  # Orchestrator pipelines (minsky) bypass the rewrite entirely so the
  # orchestrator stays in control of attribution.
  write_msg "feat: add feature

Co-Authored-By: Devin <158242+devin-ai-integration[bot]@users.noreply.github.com>
"
  MINSKY_PIPELINE=1 run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By: Devin" "$MSG_FILE"
  [ "$output" = "1" ]
}

@test "commit-msg warns when stripping an agent trailer" {
  write_msg "feat: add feature

Co-Authored-By: Devin <158242+devin-ai-integration[bot]@users.noreply.github.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"attribution"* ]]
  [[ "$output" == *"MINSKY_PIPELINE"* ]]
}

@test "commit-msg strips Cursor and Windsurf and Copilot agent trailers" {
  write_msg "feat: add feature

Co-Authored-By: Cursor <agent@cursor.com>
Co-Authored-By: Windsurf <agent@windsurf.com>
Co-Authored-By: GitHub Copilot <copilot@github.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By:" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg does not add a Co-Authored-By line for commits without one" {
  # Negative test: passing through a plain commit must not introduce any trailers.
  write_msg "feat: a clean commit with no trailers
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By" "$MSG_FILE"
  [ "$output" = "0" ]
}

# ── Strip "Generated with [<AgentName>]" footer lines ─────────────

@test "commit-msg strips 'Generated with [Devin]' footer line" {
  write_msg "feat: add feature

Some details here.

Generated with [Devin](https://cli.devin.ai/docs)
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Generated with \[Devin\]" "$MSG_FILE"
  [ "$output" = "0" ]
  run grep -c "cli.devin.ai" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg strips 'Generated with [Claude Code]' footer line" {
  write_msg "feat: add feature

Generated with [Claude Code](https://claude.com/code)
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Generated with \[Claude" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg strips 'Generated by [Devin]' alternate wording" {
  write_msg "feat: add feature

Generated by [Devin](https://app.devin.ai/sessions/abc)
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Generated by \[Devin\]" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg preserves 'Generated with [Devin]' when MINSKY_PIPELINE is set" {
  # Pure-bypass mode: the library leaves the message exactly as written.
  write_msg "feat: add feature

Generated with [Devin](https://cli.devin.ai/docs)
"
  MINSKY_PIPELINE=1 run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Generated with \[Devin\]" "$MSG_FILE"
  [ "$output" = "1" ]
}

@test "commit-msg strips both Co-Authored-By and Generated-with in one commit" {
  write_msg "feat: add feature

Generated with [Devin](https://cli.devin.ai/docs)

Co-Authored-By: Devin <158242+devin-ai-integration[bot]@users.noreply.github.com>
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -cE "Generated with \[Devin\]|Co-Authored-By: Devin" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg preserves prose that mentions Devin without the footer format" {
  # The hook must only strip literal footer/trailer formats, not prose.
  # A commit discussing Devin as a subject should pass through unchanged.
  write_msg "feat: refactor Devin integration module

Moves the Devin backend logic from backend/devinCliBackend.ts to
backend/devin/. Updates tests that imported the old path.
"
  run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Devin" "$MSG_FILE"
  # Two mentions in the prose should survive — one in subject, one in body.
  [ "$output" = "2" ]
}

# ── MINSKY_PIPELINE pure-bypass mode ────────────────────────────────
#
# Orchestrator pipelines (minsky etc.) bypass attribution rewriting
# entirely. The library does NOT inject any orchestrator-specific
# trailer — the orchestrator deliberately has no bot identity (see its
# user-story 012: "no new bot account"). The operator's commit message
# survives byte-for-byte; the orchestrator can add whatever attribution
# it wants from its own pipeline driver.

@test "commit-msg does not inject any orchestrator trailer when MINSKY_PIPELINE=1" {
  write_msg "feat: add feature JIRA-123
"
  MINSKY_PIPELINE=1 run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  # No tool-named trailer is added by the library in pipeline mode.
  run grep -c "Co-Authored-By:" "$MSG_FILE"
  [ "$output" = "0" ]
  run grep -c "Generated by" "$MSG_FILE"
  [ "$output" = "0" ]
}

@test "commit-msg preserves foreign Co-Authored-By trailers when MINSKY_PIPELINE=1" {
  # When the orchestrator already wrote a Co-Authored-By trailer, the library
  # leaves it alone so the orchestrator's attribution choices win.
  write_msg "feat: add feature JIRA-123

Co-Authored-By: Claude <noreply@anthropic.com>
"
  MINSKY_PIPELINE=1 run "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run grep -c "Co-Authored-By: Claude" "$MSG_FILE"
  [ "$output" = "1" ]
}

@test "commit-msg delegates to the repo's own .git/hooks/commit-msg" {
  local repo="$TEST_DIR/repo"
  git init --quiet "$repo"
  cat > "$repo/.git/hooks/commit-msg" <<'SCRIPT'
#!/bin/bash
echo "repo-local commit-msg ran" >&2
exit 43
SCRIPT
  chmod +x "$repo/.git/hooks/commit-msg"
  write_msg "feat: add feature"

  run bash -c 'cd "$1" && "$2" "$3"' _ "$repo" "$HOOK" "$MSG_FILE"
  [ "$status" -ne 0 ]
  [[ "$output" == *"repo-local commit-msg ran"* ]]
}

# ── Agent footer keeps git trailers last ──────────────────────────
# git reads trailers only from the last paragraph. `--no-divider` makes
# `git interpret-trailers` read them like `git log %(trailers)` does:
# without it, git treats the footer's `---` line as a patch divider.

parse_trailers() {
  git interpret-trailers --parse --no-divider < "$MSG_FILE"
}

@test "commit-msg puts the agent footer before Task trailers" {
  write_msg "feat: add feature

Some details here.

Task: fix-the-thing
Task-Claim: abc123
Co-Authored-By: Claude <noreply@anthropic.com>
"
  run env AGENT_FOOTER_NAME=Fyodor "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run parse_trailers
  [[ "$output" == *"Task: fix-the-thing"* ]]
  [[ "$output" == *"Task-Claim: abc123"* ]]
  run grep -c "Written by an agent, not Fyodor" "$MSG_FILE"
  [ "$output" = "1" ]
  run grep -c "Co-Authored-By: Claude" "$MSG_FILE"
  [ "$output" = "0" ]
  run tail -1 "$MSG_FILE"
  [ "$output" = "Task-Claim: abc123" ]
}

@test "commit-msg keeps Task trailers readable by git log after the hook" {
  local repo="$TEST_DIR/repo"
  git init --quiet "$repo"
  write_msg "feat: add feature

Task: fix-the-thing
Task-Claim: abc123
Co-Authored-By: Claude <noreply@anthropic.com>
"
  run env AGENT_FOOTER_NAME=Fyodor "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  git -C "$repo" -c user.name=t -c user.email=t@example.com \
    commit --quiet --allow-empty --no-verify --cleanup=verbatim -F "$MSG_FILE"
  run git -C "$repo" log -1 --format='%(trailers:key=Task-Claim,valueonly)'
  [ "$output" = "abc123" ]
}

@test "commit-msg appends the agent footer at the end when there are no trailers" {
  write_msg "feat: add feature

Some details here.
Co-Authored-By: Claude <noreply@anthropic.com>
"
  run env AGENT_FOOTER_NAME=Fyodor "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  run tail -1 "$MSG_FILE"
  [ "$output" = "_🤖 Written by an agent, not Fyodor. Ping me if this looks off._" ]
  run tail -2 "$MSG_FILE"
  [[ "$output" == "---"* ]]
}

@test "commit-msg leaves a plain prose ending unchanged and adds no footer" {
  write_msg "feat: add feature

Fixes the bug: it was slow.
"
  local before
  before="$(cat "$MSG_FILE")"
  run env AGENT_FOOTER_NAME=Fyodor "$HOOK" "$MSG_FILE"
  [ "$status" -eq 0 ]
  [ "$(cat "$MSG_FILE")" = "$before" ]
}
