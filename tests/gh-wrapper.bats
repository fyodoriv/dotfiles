#!/usr/bin/env bats

load test_helper

GH_WRAPPER="$BATS_TEST_DIRNAME/../bin/gh"

setup() {
  TEST_DIR="$(mktemp -d)"
  # A fixture private-pattern file, so the leak gate does not depend on the
  # machine's ~/.config/oss-readiness (a hosted runner has none, and the
  # gate then fails closed on every agent write).
  export XDG_CONFIG_HOME="$TEST_DIR/config"
  mkdir -p "$XDG_CONFIG_HOME/oss-readiness"
  PATTERN_FILE="$XDG_CONFIG_HOME/oss-readiness/oss-readiness.env"
  printf '%s\n' "OSS_READINESS_INTERNAL_PATTERN='zzfixture-private-marker'" \
    "OSS_READINESS_PRIVATE_EMAIL_PATTERN='@fixture[.]test$'" \
    "OSS_READINESS_PATTERN_VERSION=$(cat "$BATS_TEST_DIRNAME/../config/oss-readiness-min-version")" \
    > "$PATTERN_FILE"
  GH_STUB="$TEST_DIR/real-gh"
  GH_ARGS="$TEST_DIR/gh-args.txt"
  GH_BODY="$TEST_DIR/gh-body.md"
  GH_COMMENT="$TEST_DIR/gh-comment.txt"
  GH_API_BODY="$TEST_DIR/gh-api-body.md"
  GH_API_INPUT="$TEST_DIR/gh-api-input.json"
  cat > "$GH_STUB" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" > "$GH_ARGS"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --body-file|--notes-file)
      shift
      cat "$1" > "$GH_BODY"
      ;;
    --comment|-c)
      shift
      printf '%s' "$1" > "$GH_COMMENT"
      ;;
    -F=body=@*|--field=body=@*|-Fbody=@*)
      printf '%s' "$1" > "$GH_API_REF"
      cat "${1#*=@}" > "$GH_API_BODY"
      ;;
    --input)
      shift
      # Capture the JSON document the wrapper passed via --input so
      # the api-input tests can inspect strip + footer behaviour
      # the same way the api-body tests inspect $GH_API_BODY.
      cat "$1" > "$GH_API_INPUT"
      ;;
    -F|--field)
      # A typed field reads "@" as a file or as stdin.
      shift
      case "$1" in
        body=@-)
          printf '%s' "$1" > "$GH_API_REF"
          cat > "$GH_API_BODY"
          ;;
        body=@*)
          printf '%s' "$1" > "$GH_API_REF"
          cat "${1#body=@}" > "$GH_API_BODY"
          ;;
        body=*)
          # Capture every `body=…` field value the wrapper emitted so
          # the api-body tests can inspect strip + footer behaviour
          # the same way the body-file tests inspect $GH_BODY.
          printf '%s' "${1#body=}" > "$GH_API_BODY"
          ;;
      esac
      ;;
    -f|--raw-field)
      # A raw field keeps the text as it is, "@" included.
      shift
      case "$1" in
        body=*) printf '%s' "${1#body=}" > "$GH_API_BODY" ;;
      esac
      ;;
  esac
  shift || break
done
printf 'https://github.example/pr/1\n'
exit 0
STUB
  chmod +x "$GH_STUB"
  export DOTFILES_REAL_GH="$GH_STUB"
  # Footer name is the first word of git user.name; pin it for the tests.
  export AGENT_FOOTER_NAME=Fyodor
  export GH_ARGS
  export GH_BODY
  export GH_COMMENT
  export GH_API_BODY
  export GH_API_REF="$TEST_DIR/gh-api-ref.txt"
  export GH_API_INPUT
}

teardown() {
  rm -rf "$TEST_DIR"
}


agent_pr_validation_prefix() {
  printf '%s\n'     '## Requirements checklist'     '- [x] test requirement'     ''     '## Previous state'     '1. before state'     ''     '## Validation steps'     '1. verify'
}

agent_pr_approval() {
  local repo="$1" base="$2" title="$3" body="$4" body_sha
  body_sha="$(printf '%s' "$body" | shasum -a 256 | awk '{print $1}')"
  printf 'repo=%s base=%s title=%s body_sha256=%s' "$repo" "$base" "$title" "$body_sha"
}

@test "agent PR create appends canonical footer when body had no vendor footer" {
  local expected_body approval
  expected_body=$'## Summary\nFixes an unsafe public write path.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._\n'
  approval="$(agent_pr_approval "your-org/example-cli" "master" "fix: guard" "$expected_body")"

  run env AGENT_PUBLIC_WRITE_GUARD=1 AGENT_PUBLIC_WRITE_APPROVAL="$approval" "$GH_WRAPPER" pr create \
    --repo your-org/example-cli \
    --title "fix: guard" \
    --base master \
    --body $'## Summary\nFixes an unsafe public write path.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
  grep -q "Written by an agent, not Fyodor" "$GH_BODY"
}

@test "agent PR create with --body-file - still appends footer and validates approval" {
  local input_body expected_body approval
  input_body=$'## Summary\nFixes the stdin body path from the incident.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'
  expected_body=$'## Summary\nFixes the stdin body path from the incident.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._\n'
  approval="$(agent_pr_approval "your-org/example-cli" "master" "fix: guard stdin" "$expected_body")"

  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_PUBLIC_WRITE_APPROVAL="$approval" \
    GH_WRAPPER="$GH_WRAPPER" INPUT_BODY="$input_body" \
    bash -c 'printf "%s" "$INPUT_BODY" | "$GH_WRAPPER" pr create --repo your-org/example-cli --title "fix: guard stdin" --base master --body-file -'

  [ "$status" -eq 0 ]
  grep -q "Fixes the stdin body path" "$GH_BODY"
  grep -q "Written by an agent, not Fyodor" "$GH_BODY"
}

@test "agent PR create accepts -F from a file or stdin and checks the template" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"
  printf '%s\n' '## Summary' 'Fix a stale preview. Refresh the preview.' '' \
    '## Details' '- Refresh the preview.' '' '## Docs' 'Update the guide.' '' \
    'Exempt: existing preview fixture' > "pr body.md"

  for source in "pr body.md" -; do
    : > "$GH_BODY"
    run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
      --title "fix: preview" --base main -F "$source" < "pr body.md"
    [ "$status" -eq 0 ]
    grep -q '^## Summary$' "$GH_BODY"
    grep -q 'Written by an agent, not Fyodor' "$GH_BODY"
  done

  printf '%s\n' 'Missing summary' > invalid.md
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create -F invalid.md
  [ "$status" -eq 1 ]
  [[ "$output" == *'open with ## Summary'* ]]
}

@test "agent PR comment and other body commands filter -F before calling gh" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"
  printf '%s\n' 'Review notes' '' 'Co-Authored-By: Claude <claude@example.com>' > body.md
  check_body_file pr comment 1 -F body.md
  check_body_file pr edit 1 -Fbody.md
  check_body_file pr review 1 -F=body.md --approve
  grep -q ' --approve$' "$GH_ARGS"
  check_body_file pr comment 1 -F- < body.md
  check_body_file issue create --title "Preview" -F body.md
  check_body_file issue edit 1 -F body.md
  check_body_file issue comment 1 -F body.md
}

check_body_file() {
  : > "$GH_BODY"
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" "$@"
  [ "$status" -eq 0 ]
  grep -q '^Review notes$' "$GH_BODY"
  [[ "$(cat "$GH_BODY")" != *'Co-Authored-By:'* ]]
  [ "$(grep -c 'Written by an agent, not Fyodor' "$GH_BODY")" -eq 1 ]
}

@test "agent PR create blocks bodies without the Summary opener" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: guard" \
    --base main \
    --body "Fixes an unsafe public write path."

  [ "$status" -eq 1 ]
  [[ "$output" == *"open with ## Summary"* ]]
}

@test "agent PR guard blocks pr new without the Summary opener" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr new --repo someone/else --body 'Status: wip'

  [ "$status" -eq 1 ]
  [[ "$output" == *"open with ## Summary"* ]]
  [ ! -e "$GH_ARGS" ]
}

@test "agent PR guard blocks pr new without a body" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr new

  [ "$status" -eq 1 ]
  [[ "$output" == *"use --body/--body-file"* ]]
  [ ! -e "$GH_ARGS" ]
}

@test "agent PR guard validates piped /dev/stdin" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GH_WRAPPER="$GH_WRAPPER" \
    bash -c 'printf "## Details\nStatus: wip" | "$GH_WRAPPER" pr create --repo someone/else --body-file /dev/stdin'

  [ "$status" -eq 1 ]
  [[ "$output" == *"open with ## Summary"* ]]
  [ ! -e "$GH_ARGS" ]
}

@test "agent PR guard validates a process substitution" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GH_WRAPPER="$GH_WRAPPER" \
    bash -c '"$GH_WRAPPER" pr create --repo someone/else --body-file <(printf "## Details\nStatus: wip")'

  [ "$status" -eq 1 ]
  [[ "$output" == *"open with ## Summary"* ]]
  [ ! -e "$GH_ARGS" ]
}

guard_body() {
  printf '%s\n' '## Summary' 'Fix the guard. Cover both aliases.' '' \
    '## Details' "- ${1:-Check approval.}" '' '## Docs' 'Update the guide.' '' \
    'Exempt: existing wrapper fixture'
}

@test "agent PR guard validates --body-file=- and checks approval on pr new" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GH_WRAPPER="$GH_WRAPPER" INPUT_BODY="$(guard_body)" \
    bash -c 'printf "%s" "$INPUT_BODY" |
      "$GH_WRAPPER" pr new --repo someone/else --title guard --base main --body-file=-'

  [ "$status" -eq 1 ]
  [[ "$output" == *"without current-session approval"* ]]
  [ ! -e "$GH_ARGS" ]
}

@test "agent PR guard filters a valid pr new body from a pipe" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GH_WRAPPER="$GH_WRAPPER" INPUT_BODY="$(guard_body)" \
    bash -c 'printf "%s\nGenerated with [Claude Code](https://example.com)\n" "$INPUT_BODY" |
      "$GH_WRAPPER" pr new --title guard --base main --body-file=/dev/stdin'

  [ "$status" -eq 0 ]
  grep -q 'Fix the guard' "$GH_BODY"
  [[ "$(cat "$GH_BODY")" != *"Generated with"* ]]
  [ "$(grep -c 'Written by an agent, not Fyodor' "$GH_BODY")" -eq 1 ]
}

@test "agent PR guard refuses an unopened FIFO without waiting for a writer" {
  mkfifo "$TEST_DIR/body"
  run timeout 10 env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create --body-file="$TEST_DIR/body"

  [ "$status" -eq 1 ]
  [[ "$output" == *"use --body-file -"* ]]
  [ ! -e "$GH_ARGS" ]
}

@test "agent PR guard scans a piped body for private references" {
  cd "$(make_origin_checkout https://github.com/fyodoriv/dotfiles.git)"
  run env AGENT_PUBLIC_WRITE_GUARD=1 GH_WRAPPER="$GH_WRAPPER" INPUT_BODY="$(guard_body zzfixture-private-marker)" \
    bash -c 'printf "%s" "$INPUT_BODY" |
      "$GH_WRAPPER" pr create --repo fyodoriv/dotfiles --body-file /dev/stdin'

  [ "$status" -eq 1 ]
  [[ "$output" == *"private reference"* ]]
  [ ! -e "$GH_ARGS" ]
}

@test "agent PR create blocks bodies without Docs" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: guard" \
    --base main \
    --body $'## Summary\nThe guard refused a normal PR. This fixes the guard.\n\n## Details\n- Update the check.'

  [ "$status" -eq 1 ]
  [[ "$output" == *"include ## Docs"* ]]
}

@test "agent PR create allows bodies with rationale and validation sections" {
  local expected_body approval
  expected_body=$'## Summary\nFixes foo because bar broke.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] fix bug\n\n## Previous state\n1. repro\n\n## Validation steps\n1. verify\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._\n'
  approval="$(agent_pr_approval "your-org/example-cli" "master" "fix: guard" "$expected_body")"

  run env AGENT_PUBLIC_WRITE_GUARD=1 AGENT_PUBLIC_WRITE_APPROVAL="$approval" "$GH_WRAPPER" pr create \
    --repo your-org/example-cli \
    --title "fix: guard" \
    --base master \
    --body $'## Summary\nFixes foo because bar broke.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] fix bug\n\n## Previous state\n1. repro\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
  grep -q "Requirements checklist" "$GH_BODY"
  grep -q "Validation steps" "$GH_BODY"
}

@test "agent PR create normalizes hard-wrapped prose paragraphs" {
  local expected_body approval
  expected_body=$'## Summary\nThis paragraph was hard wrapped by an agent into several short lines.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._\n'
  approval="$(agent_pr_approval "your-org/example-cli" "master" "fix: guard" "$expected_body")"

  run env AGENT_PUBLIC_WRITE_GUARD=1 AGENT_PUBLIC_WRITE_APPROVAL="$approval" "$GH_WRAPPER" pr create \
    --repo your-org/example-cli \
    --title "fix: guard" \
    --base master \
    --body $'## Summary\nThis paragraph was hard wrapped\nby an agent into several\nshort lines.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
  grep -q "This paragraph was hard wrapped by an agent into several short lines." "$GH_BODY"
}

@test "agent PR create keeps consecutive numbered list items on their own lines" {
  local expected_body approval
  expected_body=$'## Summary\nFixes list rendering.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. build\n2. test\n10. ship\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._\n'
  approval="$(agent_pr_approval "your-org/example-cli" "master" "fix: guard" "$expected_body")"

  run env AGENT_PUBLIC_WRITE_GUARD=1 AGENT_PUBLIC_WRITE_APPROVAL="$approval" "$GH_WRAPPER" pr create \
    --repo your-org/example-cli \
    --title "fix: guard" \
    --base master \
    --body $'## Summary\nFixes list rendering.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. build\n2. test\n10. ship'

  [ "$status" -eq 0 ]
  [[ "$output" != *"regexp escape sequence"* ]]
  grep -qx "2. test" "$GH_BODY"
  grep -qx "10. ship" "$GH_BODY"
}

@test "agent PR create requires approval token with body hash" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --repo your-org/example-cli \
    --title "fix: guard" \
    --base master \
    --body $'## Summary\nFixes an unsafe public write path.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored PR create"* ]]
  [[ "$output" == *"body_sha256="* ]]
}

@test "agent PR create requires approval even for trusted delivery repos" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --repo github.example.com/your-org/example-repo \
    --title "fix: trusted delivery" \
    --base main \
    --body $'## Summary\nKeeps routine trusted-repo delivery explicit.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored PR create"* ]]
  [[ "$output" == *"repo=github.example.com/your-org/example-repo"* ]]
  [ ! -f "$GH_BODY" ]
}

make_origin_checkout() {
  local dir="$TEST_DIR/checkout"
  git init -q "$dir"
  git -C "$dir" remote add origin "$1"
  printf '%s' "$dir"
}

@test "agent PR create treats HOST/OWNER/REPO of the current checkout as the same repo" {
  cd "$(make_origin_checkout git@github.example.com:your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --repo github.example.com/your-org/example-repo \
    --title "fix: same repo" \
    --base main \
    --body $'## Summary\nSame repo, host-qualified.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
  [ -f "$GH_BODY" ]
}

@test "agent PR create still gates the same OWNER/REPO on another host" {
  cd "$(make_origin_checkout git@github.example.com:your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --repo github.com/your-org/example-repo \
    --title "fix: other host" \
    --base main \
    --body $'## Summary\nA public mirror is a different repo.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored PR create"* ]]
  [ ! -f "$GH_BODY" ]
}

@test "agent PR create allowlist does not cover the same OWNER/REPO on another host" {
  local allowlist="$TEST_DIR/allowlist.txt"
  printf 'your-org/example-repo\n' > "$allowlist"
  cd "$(make_origin_checkout git@github.example.com:your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 AGENT_GH_ALLOWLIST_FILE="$allowlist" "$GH_WRAPPER" pr create \
    --repo github.com/your-org/example-repo \
    --title "fix: public host" \
    --base main \
    --body $'## Summary\nThe allowlist names the enterprise repo only.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored PR create"* ]]
  [ ! -f "$GH_BODY" ]
}

@test "agent PR create accepts the ship-it Summary heading as the rationale" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: ship-it body" \
    --base main \
    --body $'## Summary\nThe preview went stale after a 409. Now it refreshes.\n\n## Details\n- apply refreshes the preview\n\n## Docs\nUpdate the guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
  grep -q "^## Summary" "$GH_BODY"
}

@test "agent PR create skips approval gate when target repo is allowlisted" {
  local allowlist="$TEST_DIR/allowlist.txt"
  cat > "$allowlist" <<'ALLOW'
# blanket-approved repos
your-org/example-repo
your-org/another-allowed   # trailing comment

  your-org/whitespace-ok
ALLOW

  run env \
    AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_GH_ALLOWLIST_FILE="$allowlist" \
    "$GH_WRAPPER" pr create \
    --repo your-org/example-repo \
    --title "feat: covered by allowlist" \
    --base main \
    --body $'## Summary\nRepo lives in the per-machine allowlist.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
  [ -f "$GH_BODY" ]
  grep -q "Written by an agent, not Fyodor" "$GH_BODY"
}

@test "agent PR create allowlist tolerates comments, blank lines, and whitespace" {
  local allowlist="$TEST_DIR/allowlist.txt"
  cat > "$allowlist" <<'ALLOW'

# leading comment
  your-org/whitespace-ok  
# trailing comment line
ALLOW

  run env \
    AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_GH_ALLOWLIST_FILE="$allowlist" \
    "$GH_WRAPPER" pr create \
    --repo your-org/whitespace-ok \
    --title "feat: pad" \
    --base main \
    --body $'## Summary\nWhitespace-padded entries should still match.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 0 ]
}

@test "agent PR create allowlist with missing file falls through to per-PR approval gate" {
  run env \
    AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_GH_ALLOWLIST_FILE="$TEST_DIR/does-not-exist.txt" \
    "$GH_WRAPPER" pr create \
    --repo your-org/example-repo \
    --title "fix: missing allowlist file" \
    --base main \
    --body $'## Summary\nNo allowlist file means strict approval.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored PR create"* ]]
}

@test "agent PR create allowlist with unrelated entries does not approve target repo" {
  local allowlist="$TEST_DIR/allowlist.txt"
  cat > "$allowlist" <<'ALLOW'
your-org/something-else
another-org/totally-different
ALLOW

  run env \
    AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_GH_ALLOWLIST_FILE="$allowlist" \
    "$GH_WRAPPER" pr create \
    --repo your-org/example-repo \
    --title "fix: not on the list" \
    --base main \
    --body $'## Summary\nTarget repo is not in the allowlist.\n\n## Details\n- Keep the guard behavior.\n\n## Docs\nUpdate the wrapper guide.\n\nExempt: existing wrapper fixture\n\n## Requirements checklist\n- [x] test requirement\n\n## Previous state\n1. before state\n\n## Validation steps\n1. verify'

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored PR create"* ]]
}

# ── pr close|reopen + issue close|reopen --comment coverage ──────────────────
#
# Regression: orchestrator-driven `gh pr close --comment "..."`
# calls posted the comment under Fyodor's identity without the canonical
# agent footer because the wrapper's allow-list only covered create / edit
# / comment / review. The cases below pin the extended scope so that
# regression cannot land again. They also verify
# the agent-context gating: agents always get the footer auto-appended,
# humans don't.

@test "pr close --comment appends footer in agent context (regression)" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 1561 \
    --repo github.example.com/your-org/example-repo \
    --delete-branch \
    --comment "Closing — generated by orchestrator pipeline that pushed an empty workspace branch."

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
  grep -q "Closing" "$GH_COMMENT"
}

@test "pr close -c (short form) appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 42 -c "Closing as no-longer-needed."

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
}

@test "pr close --comment=value (equals form) appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 99 --comment="Closing — superseded by a later PR."

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
}

@test "pr close --comment is idempotent when footer already present (agent context)" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 100 \
    --comment $'Closing — already attributed.\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._'

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  local footer_count
  footer_count=$(grep -c "Written by an agent, not Fyodor" "$GH_COMMENT")
  [ "$footer_count" = "1" ]
}

# Regression: when an agent rule injects its own
# "Written by an agent, not <github-username>" footer (the template used to
# expand `{{ user_name }}` into the GitHub login, not the canonical name),
# the wrapper used to stack a second canonical "not Fyodor" footer on top,
# producing two divider blocks at the end of the comment. We now normalize
# any foreign agent footer to the single canonical Fyodor one.
@test "pr close --comment strips foreign agent footer and emits exactly one canonical footer" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 101 \
    --comment $'Body line.\n\n---\n_🤖 Written by an agent, not the-owner. Ping me if this looks off._'

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  ! grep -q "Written by an agent, not the-owner" "$GH_COMMENT" || false
  local footer_count
  footer_count=$(grep -c "Written by an agent, not Fyodor" "$GH_COMMENT")
  [ "$footer_count" = "1" ]
  local divider_count
  divider_count=$(grep -c '^---$' "$GH_COMMENT")
  [ "$divider_count" = "1" ]
}

@test "pr close strips foreign agent attribution from --comment (agent context)" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 200 \
    --comment $'Closing — was created by an agent.\n\nGenerated with [Devin](https://devin.ai)\nCo-Authored-By: Devin <devin-ai-integration[bot]@users.noreply.github.com>'

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  ! grep -q "Generated with \[Devin\]" "$GH_COMMENT" || false
  ! grep -qi "Co-Authored-By: Devin" "$GH_COMMENT" || false
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
}

@test "pr reopen --comment appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr reopen 50 --comment "Reopening — fix landed in main."

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
}

@test "issue close --comment appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" issue close 200 --comment "Closing — fixed in 2026-04 sprint."

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
}

@test "issue reopen --comment appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" issue reopen 201 --comment "Reopening — regression observed in 2026-05."

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  grep -q "Written by an agent, not Fyodor" "$GH_COMMENT"
}

@test "pr close --comment leaves text unchanged for human-context invocation (no auto-footer)" {
  # Defence against false-positive on the footer rule: when no agent
  # marker env vars are set, the wrapper must NOT auto-append Fyodor's
  # footer to a human-authored close comment.
  #
  # Explicitly unset every agent-detection env var the wrapper's
  # `_gh_wrapper_is_agent_context` consults. Without this, DEVIN_MODEL
  # leaks from the operator's interactive shell (set by zshrc.ai-tools)
  # and the wrapper unconditionally appends the footer — combined with
  # bash's POSIX `set -e` silencing for negated commands, the `! grep`
  # below would silently pass even when the negation logically fails.
  # Matches the env-isolation pattern in the "gh api --input" test below.
  run env -u AGENT_PUBLIC_WRITE_GUARD -u DEVIN_MODEL -u DEVIN_SESSION_ID \
         -u CLAUDE_CODE_SSE_PORT -u CURSOR_AGENT -u WINDSURF_AGENT \
         -u CODEX_AGENT \
    "$GH_WRAPPER" pr close 400 --comment "Thanks for the contribution!"

  [ "$status" -eq 0 ]
  [ -f "$GH_COMMENT" ]
  ! grep -q "Written by an agent" "$GH_COMMENT" || false
  grep -q "Thanks for the contribution" "$GH_COMMENT"
}

# ── pr comment / pr edit footer coverage ────────────────────────────────────
#
# Same regression class: before the footer fix, `_ensure_agent_footer`
# only ran for `pr create`. Agent-authored `gh pr comment` / `gh pr edit`
# / `gh issue comment` calls posted under Fyodor's identity without the
# canonical footer. These tests pin the agent-context behaviour so the
# fix can never quietly regress.

@test "pr comment --body appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr comment 1565 \
    --body $'Correction on the previous comment — see the new wrapper coverage.'

  [ "$status" -eq 0 ]
  [ -f "$GH_BODY" ]
  grep -q "Written by an agent, not Fyodor" "$GH_BODY"
}

@test "pr comment --body leaves human-authored text unchanged (no auto-footer)" {
  # Env-isolation per the same rationale as the `pr close --comment`
  # human-context test above: scrub the agent-detection env vars so
  # `! grep -q "Written by an agent"` is meaningful instead of silent.
  run env -u AGENT_PUBLIC_WRITE_GUARD -u DEVIN_MODEL -u DEVIN_SESSION_ID \
         -u CLAUDE_CODE_SSE_PORT -u CURSOR_AGENT -u WINDSURF_AGENT \
         -u CODEX_AGENT \
    "$GH_WRAPPER" pr comment 1565 --body "Thanks!"

  [ "$status" -eq 0 ]
  [ -f "$GH_BODY" ]
  ! grep -q "Written by an agent" "$GH_BODY" || false
  grep -q "Thanks!" "$GH_BODY"
}

@test "issue comment --body appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" issue comment 100 \
    --body $'Triaged — root cause identified, PR coming.'

  [ "$status" -eq 0 ]
  [ -f "$GH_BODY" ]
  grep -q "Written by an agent, not Fyodor" "$GH_BODY"
}

@test "pr close without --comment is a pure pass-through (no comment file written)" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr close 300 --delete-branch

  [ "$status" -eq 0 ]
  [ ! -f "$GH_COMMENT" ]
  grep -q "pr close 300 --delete-branch" "$GH_ARGS"
}

@test "pr view (read-only) remains pure pass-through after extending the allow-list" {
  run "$GH_WRAPPER" pr view 1
  [ "$status" -eq 0 ]
  [ ! -f "$GH_COMMENT" ]
  [ ! -f "$GH_BODY" ]
  grep -q "pr view 1" "$GH_ARGS"
}

@test "release create does not treat -c as a comment flag" {
  # Defence against false-positive on the new --comment / -c handler:
  # release subcommands also have short flags, but `-c` is not one of
  # them. The wrapper must only intercept --comment / -c on the
  # close/reopen subcommands. This test makes sure the release path is
  # untouched.
  run "$GH_WRAPPER" release create v1.2.3 \
    --notes $'## Why this is needed\nShipping v1.2.3 with bug fixes.'

  [ "$status" -eq 0 ]
  [ -f "$GH_BODY" ]
  [ ! -f "$GH_COMMENT" ]
  grep -q "Why this is needed" "$GH_BODY"
}

# `gh api -f body=…` coverage. Agents can post review-comment replies
# and other comment-shaped bodies via the raw API surface (e.g.
# `gh api -X POST repos/.../pulls/comments/<id>/replies -f body=…`).
# Before this coverage existed, those calls bypassed the wrapper's
# strip + footer pipeline entirely (regression observed on
# workspace-capabilities#1952 review-comment reply). These tests
# pin the agent-context behaviour so the gap can never quietly reopen.

@test "gh api -f body= appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/pulls/comments/123/replies \
    -f "body=Replying to a review comment thread."

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  grep -q "Replying to a review comment thread." "$GH_API_BODY"
  grep -q "Written by an agent, not Fyodor" "$GH_API_BODY"
}

@test "gh api --field body= appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/100/comments \
    --field "body=Triaged — root cause identified."

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  grep -q "Triaged" "$GH_API_BODY"
  grep -q "Written by an agent, not Fyodor" "$GH_API_BODY"
}

@test "gh api -F body= (raw-field short) appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X PATCH repos/owner/repo/pulls/comments/456 \
    -F "body=Updating my earlier review note."

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  grep -q "Updating my earlier" "$GH_API_BODY"
  grep -q "Written by an agent, not Fyodor" "$GH_API_BODY"
}

@test "gh api -f=body= (equals form) appends footer in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/pulls/1/reviews \
    "-f=body=Approving with one nit."

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  grep -q "Approving with one nit." "$GH_API_BODY"
  grep -q "Written by an agent, not Fyodor" "$GH_API_BODY"
}

@test "gh api -f body= leaves human-authored text unchanged (no auto-footer)" {
  # Env-isolation per the `pr close --comment` human-context test above.
  run env -u AGENT_PUBLIC_WRITE_GUARD -u DEVIN_MODEL -u DEVIN_SESSION_ID \
         -u CLAUDE_CODE_SSE_PORT -u CURSOR_AGENT -u WINDSURF_AGENT \
         -u CODEX_AGENT \
    "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/100/comments \
    -f "body=Thanks!"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  grep -q "Thanks!" "$GH_API_BODY"
  # Keep the negated grep last: bats ignores a mid-test `!` status.
  ! grep -q "Written by an agent" "$GH_API_BODY"
}

@test "gh api -f body= strips foreign agent attribution in agent context" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/100/comments \
    -f $'body=Useful context here.\n\nGenerated with [Devin](https://devin.ai/)\n\nCo-Authored-By: Devin <devin@example.com>'

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  grep -q "Useful context here." "$GH_API_BODY"
  ! grep -q "Generated with \[Devin\]" "$GH_API_BODY" || false
  ! grep -q "Co-Authored-By: Devin" "$GH_API_BODY" || false
  grep -q "Written by an agent, not Fyodor" "$GH_API_BODY"
}

@test "gh api -f body= is idempotent when footer already present (agent context)" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/100/comments \
    -f $'body=Thanks for the review!\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._'

  [ "$status" -eq 0 ]
  [ -f "$GH_API_BODY" ]
  # Exactly one occurrence of the footer line — no duplication.
  count="$(grep -c 'Written by an agent, not Fyodor' "$GH_API_BODY")"
  [ "$count" = "1" ]
}

@test "gh api with no -f body= field is a pure pass-through" {
  # gh api calls that don't post body content (read-only queries,
  # field-typed flags for non-body keys) must not get touched.
  run "$GH_WRAPPER" api repos/owner/repo/pulls/1
  [ "$status" -eq 0 ]
  [ ! -f "$GH_API_BODY" ]
  grep -q "api repos/owner/repo/pulls/1" "$GH_ARGS"
}

@test "gh api -f title= (non-body field) is left untouched" {
  # When -f appears with a non-body key, the wrapper must not
  # mistakenly intercept it. This guards against a regression where
  # the wrapper greedily consumed any -f value.
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues \
    -f "title=My new issue" \
    -f "body=Filing this for follow-up."

  [ "$status" -eq 0 ]
  # body= field still got the footer treatment …
  [ -f "$GH_API_BODY" ]
  grep -q "Filing this for follow-up." "$GH_API_BODY"
  grep -q "Written by an agent, not Fyodor" "$GH_API_BODY"
  # … and the title= field was forwarded verbatim.
  grep -q "title=My new issue" "$GH_ARGS"
}

# ── `gh api --input <file>` coverage ─────────────────────────────────
#
# Agents can post a full JSON payload via `gh api --input body.json`
# — that path bypasses -f / --field / --raw-field, so without the
# JSON-aware filter the strip + footer pipeline would be skipped and
# Devin's foreign attribution + a bare body would land verbatim. The
# wrapper now parses the JSON via jq, runs top-level string-valued
# `body` / `note` fields through the same pipeline as -f body=, and
# substitutes --input <tmpfile>.

_write_input_json() {
  # Write JSON to a file inside TEST_DIR; print the path.
  local path="$TEST_DIR/input-$BATS_TEST_NUMBER.json"
  cat > "$path"
  printf '%s' "$path"
}

@test "gh api --input appends footer in agent context" {
  input=$(printf '{"body":"Replying via --input."}' | _write_input_json)
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/pulls/1/comments \
    --input "$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "Replying via --input." "$GH_API_INPUT"
  grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
  # And the original input file is left untouched on disk.
  grep -qv "Written by an agent, not Fyodor" "$input"
}

@test "gh api --input=file form appends footer in agent context" {
  input=$(printf '{"body":"Equals form path."}' | _write_input_json)
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/9/comments \
    --input="$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "Equals form path." "$GH_API_INPUT"
  grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input - reads from stdin and filters" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 bash -c '
    printf "%s" "{\"body\":\"From stdin.\"}" |
      "$0" api -X POST repos/owner/repo/pulls/2/comments --input -
  ' "$GH_WRAPPER"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "From stdin." "$GH_API_INPUT"
  grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input leaves human-authored body unchanged (no auto-footer)" {
  input=$(printf '{"body":"Human reply via --input."}' | _write_input_json)
  # Explicitly unset every agent-detection env var that the wrapper's
  # `_gh_wrapper_is_agent_context` consults. Without this, DEVIN_MODEL
  # leaks from the operator's interactive shell (set by zshrc.ai-tools)
  # and the wrapper unconditionally appends the footer — making this
  # test silently meaningless under the operator's normal shell.
  run env -u AGENT_PUBLIC_WRITE_GUARD -u DEVIN_MODEL -u DEVIN_SESSION_ID \
         -u CLAUDE_CODE_SSE_PORT -u CURSOR_AGENT -u WINDSURF_AGENT \
         -u CODEX_AGENT \
    "$GH_WRAPPER" api \
      -X POST repos/owner/repo/issues/9/comments \
      --input "$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "Human reply via --input." "$GH_API_INPUT"
  ! grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input strips foreign agent attribution in agent context" {
  input=$(_write_input_json <<'JSON'
{"body":"Useful context here.\n\nGenerated with [Devin](https://devin.ai/)\n\nCo-Authored-By: Devin <devin@example.com>"}
JSON
  )
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/9/comments \
    --input "$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "Useful context here." "$GH_API_INPUT"
  ! grep -q "devin@example.com" "$GH_API_INPUT" || false
  ! grep -q "Generated with \[Devin\]" "$GH_API_INPUT" || false
  grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input is idempotent when footer already present" {
  input=$(_write_input_json <<'JSON'
{"body":"Thanks for the review!\n\n---\n_🤖 Written by an agent, not Fyodor. Ping me if this looks off._"}
JSON
  )
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/issues/9/comments \
    --input "$input"

  [ "$status" -eq 0 ]
  # Exactly one canonical footer in the result — no duplication.
  [ -f "$GH_API_INPUT" ]
  footer_count=$(grep -c "Written by an agent, not Fyodor" "$GH_API_INPUT" || true)
  [ "$footer_count" = "1" ]
}

@test "gh api --input with no body field is a pure pass-through" {
  input=$(printf '{"title":"Just a title","draft":true}' | _write_input_json)
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/pulls \
    --input "$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  # Object shape preserved; no body, no footer injected.
  grep -q '"title"' "$GH_API_INPUT"
  grep -q '"draft"' "$GH_API_INPUT"
  ! grep -q "body" "$GH_API_INPUT" || false
  ! grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input filters note field (project cards)" {
  input=$(printf '{"note":"Project card note from agent."}' | _write_input_json)
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST projects/columns/1/cards \
    --input "$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "Project card note from agent." "$GH_API_INPUT"
  grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input ignores nested body fields (top-level only)" {
  # Nested `body` inside an array element — wrapper must leave it alone.
  # The wrapper's strip regex is conservative; nested bodies could come
  # from passthrough payloads we don't want to silently rewrite.
  input=$(printf '{"items":[{"body":"nested-body-untouched"}]}' | _write_input_json)
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api \
    -X POST repos/owner/repo/some-endpoint \
    --input "$input"

  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "nested-body-untouched" "$GH_API_INPUT"
  ! grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "gh api --input leaves non-api subcommands untouched" {
  # `gh pr edit --input file.json` would be invalid gh CLI usage, but if
  # someone passes --input to a non-`api` subcommand the wrapper should
  # NOT try to filter it as JSON.
  input=$(printf '{"body":"unrelated"}' | _write_input_json)
  # The leak guard scans positional arguments. Linux CI puts TMPDIR
  # under HOME, so use a relative path to isolate JSON handling.
  cd "$TEST_DIR"
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr edit 42 \
    --input "${input##*/}"

  # The wrapper passes through; the stub captures --input via its case
  # statement, but the filtering should NOT have happened.
  [ "$status" -eq 0 ]
  [ -f "$GH_API_INPUT" ]
  grep -q "unrelated" "$GH_API_INPUT"
  ! grep -q "Written by an agent, not Fyodor" "$GH_API_INPUT"
}

@test "agentPolicy=false: a contributor's agent opens a fork PR with no owner gates" {
  printf '[dotfiles]\n\tagentPolicy = false\n' > "$TEST_DIR/gitconfig"
  run env GIT_CONFIG_GLOBAL="$TEST_DIR/gitconfig" AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --repo fyodoriv/dotfiles --head alex:fix-x --title "fix: x" --body "Short body."
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_BODY")" = "Short body." ]
  [[ "$(cat "$GH_ARGS")" == *"--repo fyodoriv/dotfiles"* ]]
}

@test "agent PR create accepts the canonical owner template" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create     --title "fix: canonical body" --base main     --body $'## Summary\nA stale preview hid the current owner. This change refreshes it.\n\n## Details\n- Refresh the preview.\n\n## Docs\nUpdate the workflow guide.\n\nExempt: existing preview fixture'

  [ "$status" -eq 0 ]
  grep -q '^## Summary$' "$GH_BODY"
}

@test "agent PR create accepts the filled repository PR template" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"
  local body="$TEST_DIR/pr.md"
  sed 's/<[^>]*>/The preview was stale. Refresh it on save./g' \
    "$BATS_TEST_DIRNAME/../.github/PULL_REQUEST_TEMPLATE.md" > "$body"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: refresh the preview" --base feat/chezmoi --body-file "$body"

  [ "$status" -eq 0 ]
  grep -qx '## Summary' "$GH_BODY"
}

@test "agent PR create reports an out-of-order opener and shows the template" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create     --title "fix: wrong opener" --base main     --body $'## Details\n- Fix the case.\n\n## Summary\nThe preview goes stale. This patch refreshes it.\n\n## Docs\nUpdate the guide.\n\nExempt: existing preview fixture\n\n## Delivery plan\nUpdate the skill.\n\n## Test plan\nRun the fixture.'

  [ "$status" -eq 1 ]
  [[ "$output" == *'open with ## Summary'* ]]
  [[ "$output" == *'## Details'* && "$output" == *'## Docs'* && "$output" == *'Exempt:'* ]]
  [ ! -f "$GH_BODY" ]
}

@test "agent PR create refuses a Status line before calling GitHub" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create     --title "fix: status line" --base main     --body $'## Summary\nThe preview goes stale. This patch refreshes it.\n\n## Details\n- Fix the case.\n\n## Docs\nUpdate the guide.\n\nStatus: pending\n\nExempt: existing preview fixture\n\n## Delivery plan\nUpdate the skill.\n\n## Test plan\nRun the fixture.'

  [ "$status" -eq 1 ]
  [[ "$output" == *'Status:'* ]]
  [ ! -f "$GH_BODY" ]
}

@test "agent PR create refuses Vision trace when the checkout has no gate" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create     --title "fix: unneeded trace" --base main     --body $'## Summary\nThe preview goes stale. This patch refreshes it.\n\n## Details\n- Fix the case.\n\n## Docs\nUpdate the guide.\n\nExempt: existing preview fixture\n\n## Vision trace\nOutdated template.\n\n## Delivery plan\nUpdate the skill.\n\n## Test plan\nRun the fixture.'

  [ "$status" -eq 1 ]
  [[ "$output" == *'Vision trace'* ]]
  [ ! -f "$GH_BODY" ]
}

@test "agent PR create preserves prediction fields and ignores status inside a longer fence" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"
  local body
  body=$'## Summary\r\nThe preview could go stale. This refreshes it.\r\n\r\n## Details\r\n- Refresh preview.\r\n\r\n## Docs\r\nUpdate the guide.\r\n\r\n## Pre-registration\r\nHypothesis: fewer stale previews\r\n__Measurement__: run the fixture\r\nSuccess: 0 stale previews\r\nPivot: 1 stale preview\r\nAnchor: preview guide\r\n\r\n````text\r\n```\r\nStatus: sample output\r\n```\r\n````'
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: predicted preview" --base main --body "$body"

  [ "$status" -eq 0 ]
  grep -qx '__Measurement__: run the fixture' "$GH_BODY"
  grep -qx 'Status: sample output' "$GH_BODY"
}

@test "agent PR create accepts a tracked Vision trace gate in the target checkout" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"
  mkdir -p .github/workflows
  printf '%s\n' 'name: PR vision trace' > .github/workflows/pr-vision-trace.yml
  git add .github/workflows/pr-vision-trace.yml
  local body
  body=$'## Summary\nThe preview could go stale. This refreshes it.\n\n## Details\n- Refresh preview.\n\n## Docs\nUpdate the guide.\n\nExempt: existing preview fixture\n\n## Vision trace\nKeep previews current.'
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: traced preview" --base main --body "$body"

  [ "$status" -eq 0 ]
  grep -qx '## Vision trace' "$GH_BODY"
}

@test "agent PR refusal shows a standalone exemption and ordered prediction template" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
    --title "fix: missing opener" --base main --body '## Details'

  [ "$status" -eq 1 ]
  [[ "$output" == *'open with ## Summary'* ]]
  [[ "$output" == *'## Summary'*'## Details'*'## Docs'*'## Pre-registration'* ]]
  [[ "$output" == *$'\nHypothesis: '*$'\nMeasurement: '*$'\nSuccess: '*$'\nPivot: '*$'\nAnchor: '* ]]
  [[ "$output" == *$'\nExempt: <gate>'* ]]
  [ ! -f "$GH_BODY" ]
}

@test "agent PR create refuses unfilled exemption and prediction templates" {
  cd "$(make_origin_checkout https://github.example.com/your-org/example-repo.git)"
  local opening prediction
  opening=$'## Summary\nThe preview goes stale. This refreshes it.\n\n## Details\n- Refresh preview.\n\n## Docs\nUpdate the guide.'
  for prediction in 'Exempt: <gate>' 'Exempt: ...' \
    $'Hypothesis: fewer stale previews\nMeasurement: <runnable check>\nSuccess: 0 stale previews\nPivot: 1 stale preview\nAnchor: preview guide'; do
    run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" pr create \
      --title "fix: unfilled template" --base main --body "$opening"$'\n\n'"$prediction"

    [ "$status" -eq 1 ]
    [[ "$output" == *'replace prediction placeholders'* ]]
    [ ! -f "$GH_BODY" ]
  done
}

# ── `gh api -F body=@file` (#1670) ──────────────────────────────

attributed_body_file() {
  printf '%s\n' 'Ready to merge.' '' 'Generated with [Claude Code](https://example.com)' \
    'Co-Authored-By: Claude <noreply@anthropic.com>' > "$TEST_DIR/comment.md"
}

# The stub must answer a harmless read before the wrapper gets a write.
prove_gh_stub() {
  "$GH_WRAPPER" api rate_limit >/dev/null && grep -qx 'api rate_limit' "$GH_ARGS"
}

assert_attribution_filtered() {
  grep -q 'Ready to merge.' "$GH_API_BODY"
  ! grep -qE 'Generated with|Co-Authored-By' "$GH_API_BODY"
}

@test "gh api typed body file is filtered for comments, issues and pull requests" {
  prove_gh_stub
  attributed_body_file
  local file="$TEST_DIR/comment.md" endpoint
  for endpoint in repos/o/r/issues/1/comments repos/o/r/issues repos/o/r/pulls/2 \
                  repos/o/r/pulls/2/reviews repos/o/r/pulls/comments/3; do
    : > "$GH_API_BODY"
    run "$GH_WRAPPER" api -X POST "$endpoint" -F "body=@$file"
    [ "$status" -eq 0 ] || { echo "$endpoint: $output"; return 1; }
    assert_attribution_filtered
  done
}

@test "gh api typed body file is filtered in every flag form and from stdin" {
  prove_gh_stub
  attributed_body_file
  local file="$TEST_DIR/comment.md" endpoint=repos/o/r/issues/1/comments form
  for form in "--field body=@$file" "--field=body=@$file" "-F=body=@$file" "-Fbody=@$file"; do
    : > "$GH_API_BODY"
    # shellcheck disable=SC2086  # the form is one or two words without spaces
    run "$GH_WRAPPER" api "$endpoint" $form
    [ "$status" -eq 0 ] || { echo "$form: $output"; return 1; }
    assert_attribution_filtered || { echo "not filtered: $form"; return 1; }
  done
  : > "$GH_API_BODY"
  run "$GH_WRAPPER" api "$endpoint" -F body=@- < "$file"
  [ "$status" -eq 0 ]
  assert_attribution_filtered
}

@test "gh api typed body file without attribution keeps its reference and bytes" {
  prove_gh_stub
  printf 'plain comment\n\n' > "$TEST_DIR/comment.md"
  run "$GH_WRAPPER" api repos/o/r/issues/1/comments -F "body=@$TEST_DIR/comment.md"
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_API_REF")" = "body=@$TEST_DIR/comment.md" ]
  cmp "$TEST_DIR/comment.md" "$GH_API_BODY"
  run "$GH_WRAPPER" api repos/o/r/issues/1/comments -F body=@- < "$TEST_DIR/comment.md"
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_API_REF")" = "body=@-" ]
  cmp "$TEST_DIR/comment.md" "$GH_API_BODY"
}

@test "gh api typed body file stays unchanged for other calls" {
  prove_gh_stub
  attributed_body_file
  run "$GH_WRAPPER" api repos/o/r/releases -F "body=@$TEST_DIR/comment.md"
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_API_REF")" = "body=@$TEST_DIR/comment.md" ]
  cmp "$TEST_DIR/comment.md" "$GH_API_BODY"
}

@test "gh api raw body field with @ stays literal text" {
  prove_gh_stub
  printf 'synthetic file text\n' > "$TEST_DIR/raw-ref.md"
  run "$GH_WRAPPER" api repos/o/r/issues/1/comments -f "body=@$TEST_DIR/raw-ref.md"
  [ "$status" -eq 0 ]
  grep -qxF "@$TEST_DIR/raw-ref.md" "$GH_API_BODY"
  run grep -c 'synthetic file text' "$GH_API_BODY"
  [ "$output" = 0 ]
}

# ── Footer gaps: GraphQL query files, repositories named issues (#1680) ──

@test "gh api graphql with the query in a file filters the comment body" {
  prove_gh_stub
  attributed_body_file
  # shellcheck disable=SC2016  # GraphQL variables, not shell ones
  printf '%s\n' 'mutation($id: ID!, $body: String!) {' \
    '  addComment(input: {subjectId: $id, body: $body}) { clientMutationId }' '}' >"$TEST_DIR/query.graphql"
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GH_WRAPPER" api graphql \
    -F "query=@$TEST_DIR/query.graphql" -F id=X -F "body=@$TEST_DIR/comment.md"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  assert_attribution_filtered
  grep -q 'Written by an agent, not Fyodor' "$GH_API_BODY"
}

@test "gh api release text in a repository named issues or pulls stays unchanged" {
  prove_gh_stub
  attributed_body_file
  local name
  for name in issues pulls comments; do
    : >"$GH_API_BODY"
    run "$GH_WRAPPER" api "repos/o/$name/releases" -F "body=@$TEST_DIR/comment.md"
    [ "$status" -eq 0 ] || { echo "$name: $output"; return 1; }
    cmp "$TEST_DIR/comment.md" "$GH_API_BODY"
    run "$GH_WRAPPER" api "repos/o/$name/issues/1/comments" -F "body=@$TEST_DIR/comment.md"
    [ "$status" -eq 0 ]
    assert_attribution_filtered
  done
}
