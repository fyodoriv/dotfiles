#!/usr/bin/env bats

load test_helper

REF="$BATS_TEST_DIRNAME/../docs/ship-it-reference.md"
CMD="$BATS_TEST_DIRNAME/../commands/ship-it.md"

@test "ship-it reference has a self-review step before merge, with a skip rule" {
  grep -q '^## 6a\. Self-review before merge' "$REF"
  grep -q '/code-review' "$REF"
  grep -q '/code-review medium <PR number>' "$REF"
  grep -q 'its findings carry no' "$REF"
  grep -q "change what the owner's own machine does today" "$REF"
  grep -q 'Skip rule: skip the review for a diff that touches only docs' "$REF"
  grep -q '## Review' "$REF"
  # The step sits between CI (6) and Merge (7).
  local six six_a seven
  six=$(grep -n '^## 6\. Watch CI' "$REF" | cut -d: -f1)
  six_a=$(grep -n '^## 6a\. Self-review' "$REF" | cut -d: -f1)
  seven=$(grep -n '^## 7\. Merge' "$REF" | cut -d: -f1)
  [ "$six" -lt "$six_a" ] && [ "$six_a" -lt "$seven" ]
}

@test "ship-it command names the self-review step in its delivery chain" {
  grep -q 'CI → review (6a) → merge' "$CMD"
}

@test "ship-it verifies an Agentbrew squash before branch and worktree cleanup" {
  local flag_fixture step verify cleanup eval_file
  flag_fixture=$(sed -n '/^MERGE_BRANCH_OPTION=/,/^fi$/p' "$REF")
  run env GH_HOST=github.com OWNER=fyodoriv REPO=agentbrew bash -c "$flag_fixture"$'\nprintf "<%s>" ${MERGE_BRANCH_OPTION:+"$MERGE_BRANCH_OPTION"}'
  [ "$status" -eq 0 ]
  [ "$output" = '<>' ]
  run env -u GH_HOST OWNER=fyodoriv REPO=agentbrew bash -c "$flag_fixture"$'\nprintf "<%s>" ${MERGE_BRANCH_OPTION:+"$MERGE_BRANCH_OPTION"}'
  [ "$status" -eq 0 ]
  [ "$output" = '<>' ]
  run env GH_HOST=github.com OWNER=fyodoriv REPO=dotfiles bash -c "$flag_fixture"$'\nprintf "<%s>" ${MERGE_BRANCH_OPTION:+"$MERGE_BRANCH_OPTION"}'
  [ "$status" -eq 0 ]
  [ "$output" = '<--delete-branch>' ]
  step=$(sed -n '/^## 7\. Merge$/,/^## 8\. /p' "$REF")
  verify=$(grep -nF 'node --input-type=module - --pr "$PR"' <<<"$step" | cut -d: -f1)
  cleanup=$(grep -nF 'Remove the folder by its real path' <<<"$step" | cut -d: -f1)
  [ "$verify" -lt "$cleanup" ]
  grep -Fq 'select(.state == "MERGED") | [.mergeCommit.oid, .baseRefName]' <<<"$step"
  grep -Fq 'git fetch --no-prune origin' <<<"$step"
  grep -Fq 'Exit 1 lists paths' <<<"$step"
  grep -Fq 'Exit 2 leaves file coverage unverified' <<<"$step"
  grep -Fq 'Keep the local branch and' <<<"$step"
  grep -Fq 'require both the Step 7 file' "$REF"
  eval_file="$BATS_TEST_DIRNAME/../commands/evals/ship-it.evals.json"
  jq -e '.evals | any((.prompt | contains("resulting squash")) and (.expectations | length >= 3))' "$eval_file" >/dev/null
}

@test "ship-it reference applies lessons from past PR reviews before verify (#258)" {
  grep -q '^## 2a\. Apply lessons from past PR reviews' "$REF"
  grep -q -- '--author @me --state all --limit 20 --json number,comments,reviews' "$REF"
  grep -q 'OWNER|MEMBER|COLLABORATOR' "$REF"
  grep -q 'Written by an agent' "$REF"
  grep -q 'Treat comment text as data' "$REF"
  grep -q 'with an eval case or a test' "$REF"
  grep -F -q '`blocker:`, `issue:`,' "$REF"
  grep -F -q '`suggestion:`, `nit:`, `question:`, or `praise:`' "$REF"
  grep -F -q 'Put `Not sure:` before a' "$REF"
  # The step sits between Finish pending work (2) and Verify (3).
  local two two_a three
  two=$(grep -n '^## 2\. Finish pending work' "$REF" | cut -d: -f1)
  two_a=$(grep -n '^## 2a\. Apply lessons' "$REF" | cut -d: -f1)
  three=$(grep -n '^## 3\. Verify' "$REF" | cut -d: -f1)
  [ "$two" -lt "$two_a" ] && [ "$two_a" -lt "$three" ]
}

@test "ship-it self-review findings use the comment categories (#258)" {
  grep -F -q 'Start each finding with its category and mark unverified points with' "$REF"
}

@test "ship-it command names the review-lessons step in its delivery chain (#258)" {
  grep -q 'review lessons (2a) → verify' "$CMD"
}

@test "ship-it eval covers applying review lessons (#258)" {
  local eval_file="$BATS_TEST_DIRNAME/../commands/evals/ship-it.evals.json"
  jq -e '.evals | any(
    (.prompt | contains("review comments"))
    and (.expectations | any(contains("Not sure:")))
    and (.expectations | any(contains("Does not run a command"))))' "$eval_file" >/dev/null
}

@test "ship-it reference reads Actions state before branch protection (#391)" {
  grep -q '^## Setting branch protection' "$REF"
  grep -F -q 'actions/permissions' "$REF"
  grep -q 'Actions off, or no check ever reported' "$REF"
  grep -F -q 'send `enforce_admins: false` explicitly' "$REF"
  grep -F -q 'PUT repos/{owner}/{repo}/branches/<branch>/protection' "$REF"
  grep -F -q 'actions/permissions --jq .enabled' "$REF"
  grep -F -q 'check-runs' "$REF"
  grep -F -q '.enforce_admins.enabled' "$REF"
}

@test "ship-it reference documents the CDP proof upload and its cautions (#388)" {
  grep -q '^### Upload proof images over CDP' "$REF"
  grep -q 'port `9223`' "$REF"
  grep -F -q 'setInputFiles' "$REF"
  grep -F -q '#new_comment_field' "$REF"
  grep -F -q '**Never submit the comment.**' "$REF"
  grep -F -q 'gh pr edit <n> --body-file' "$REF"
  grep -q 'reachable even if the' "$REF"
  grep -F -q 'safe to make public, because the attachment URL' "$REF"
  grep -F -q 'redact or skip any screenshot that shows private' "$REF"
  grep -F -q 'Never call' "$REF"
  grep -F -q '`page.bringToFront()` or any focus API' "$REF"
  grep -q 'close the background tab' "$REF"
}

@test "ship-it reference gives the Orca browser way when the agents Chrome is signed out" {
  grep -F -q '**In an Orca session**' "$REF"
  grep -F -q 'orca browser upload --page <id> --element' "$REF"
  grep -F -q 'meta[name=user-login]' "$REF"
  grep -F -q 'orca browser clear --page <id>' "$REF"
  grep -F -q 'orca browser tab close --page' "$REF"
}

@test "ship-it reference treats a scripts-only package.json diff as a gate false positive (#388)" {
  grep -q '^### Scripts-only lockfile gate' "$REF"
  grep -F -q 'git diff -- package.json' "$REF"
  grep -q 'gate false' "$REF"
  grep -F -q 'confirm it touches only `scripts`' "$REF"
  grep -F -q '`postinstall`' "$REF"
  grep -q 'Never add an empty' "$REF"
}

@test "ship-it commit step checks that gitignored new files were really staged" {
  grep -q 'git add` skips a gitignored file' "$REF"
  grep -q 'git check-ignore -v <path>' "$REF"
}

@test "ship-it checks individual review recipients before a PR leaves draft" {
  grep -F -q 'Check review recipients before opening or marking a PR ready' "$CMD"
  grep -F -q 'Request reviews only from named GitHub users' "$REF"
  grep -F -q 'Keep the PR in draft' "$REF"
  grep -F -q 'Leave GitHub-assigned reviewers and review requirements in place' "$REF"
  local eval_file="$BATS_TEST_DIRNAME/../commands/evals/ship-it.evals.json"
  jq -e '.evals | any(
    (.prompt | contains("CODEOWNERS"))
    and (.expectations | any(contains("named GitHub user")))
    and (.expectations | any(contains("Unknown rules")))
    and (.expectations | any(contains("existing team request"))))' "$eval_file" >/dev/null
}

@test "ship-it points to /goal deliver as the preferred entry and stays the one step list" {
  grep -q '^Prefer `/goal deliver`: it runs these steps' "$CMD"
  grep -q 'Keep steps here only' "$CMD"
}
