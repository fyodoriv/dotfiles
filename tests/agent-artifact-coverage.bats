#!/usr/bin/env bats

load test_helper

repo_root() {
  printf '%s\n' "$BATS_TEST_DIRNAME/.."
}

agentfile_block_items() {
  local block="$1" file="$2"
  awk -v block="$block" '
    $0 == block ":" { in_block = 1; next }
    in_block && /^[^[:space:]#][^:]*:/ { exit }
    in_block && /^[[:space:]]*-[[:space:]]+/ {
      line = $0
      sub(/^[[:space:]]*-[[:space:]]+/, "", line)
      if (line ~ /^name:/) {
        sub(/^name:[[:space:]]*/, "", line)
      }
      sub(/[[:space:]]+#.*$/, "", line)
      gsub(/^"|"$/, "", line)
      print line
    }
  ' "$file"
}

command_has_eval() {
  local root="$1" name="$2" eval_file="$root/commands/evals/$name.evals.json"
  [ -f "$eval_file" ] || return 1
  jq -e --arg name "$name" '.command_name == $name and (.evals | type == "array") and (.evals | length > 0)' "$eval_file" >/dev/null
}

command_has_static_bats_coverage() {
  local root="$1" name="$2"
  grep -R -F -q "commands/$name.md" "$root/tests" 2>/dev/null ||
    grep -R -F -q "$name command" "$root/tests" 2>/dev/null ||
    grep -R -F -q "$name.evals.json" "$root/tests" 2>/dev/null
}

check_command_coverage() {
  local root="$1" status=0 command_file name
  shopt -s nullglob
  for command_file in "$root"/commands/*.md; do
    name="$(basename "$command_file" .md)"
    if ! command_has_eval "$root" "$name" && ! command_has_static_bats_coverage "$root" "$name"; then
      printf 'uncovered command: %s (add commands/evals/%s.evals.json or a literal Bats assertion)\n' "$name" "$name"
      status=1
    fi
  done
  shopt -u nullglob
  return "$status"
}

@test "all dotfiles commands have evals or static Bats coverage" {
  run check_command_coverage "$(repo_root)"

  [ "$status" -eq 0 ]
}

@test "coverage gate fails for a new command without eval or static coverage" {
  local fixture="$TEST_DIR/fixture"
  mkdir -p "$fixture"
  cp -R "$(repo_root)/commands" "$fixture/commands"
  mkdir -p "$fixture/tests"
  cp "$(repo_root)/tests/agentbrew-command-sources.bats" "$fixture/tests/agentbrew-command-sources.bats"
  cat > "$fixture/commands/uncovered-tool.md" <<'EOF'
---
description: Uncovered fixture command
---

# Uncovered fixture command
EOF

  run check_command_coverage "$fixture"

  [ "$status" -eq 1 ]
  [[ "$output" == *"uncovered command: uncovered-tool"* ]]
}

@test "command eval files are valid and point at existing commands" {
  local root eval_file filename_name json_name
  root="$(repo_root)"
  shopt -s nullglob
  for eval_file in "$root"/commands/evals/*.evals.json; do
    filename_name="$(basename "$eval_file" .evals.json)"
    json_name="$(jq -r '.command_name' "$eval_file")"

    [ "$json_name" = "$filename_name" ]
    # An eval covers a command file, or a CLI in bin/ that has no command file.
    [ -f "$root/commands/$json_name.md" ] || [ -x "$root/bin/$json_name" ]
    jq -e '.evals | type == "array" and length > 0' "$eval_file" >/dev/null
  done
  shopt -u nullglob
}

@test "Agentfile command source entries resolve to dotfiles-owned command dirs" {
  local root agentfile items item path command_files
  root="$(repo_root)"
  agentfile="$root/Agentfile.yaml"
  items="$(agentfile_block_items commands "$agentfile")"

  [[ "$items" == *"./commands"* ]]
  shopt -s nullglob
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    [[ "$item" == ./* ]]
    path="$root/${item#./}"
    [ -d "$path" ]
    command_files=("$path"/*.md)
    [ "${#command_files[@]}" -gt 0 ]
  done <<< "$items"
  shopt -u nullglob
}

@test "Agentfile skill and source artifacts stay explicit and safe" {
  local agentfile skills sources
  agentfile="$(repo_root)/Agentfile.yaml"
  skills="$(agentfile_block_items skills "$agentfile")"
  sources="$(agentfile_block_items sources "$agentfile")"

  [[ "$skills" == *"verification-before-completion"* ]]
  [[ "$skills" == *"debug"* ]]
  [[ "$skills" == *"review"* ]]
  [[ "$skills" == *"test-driven-development"* ]]
  [[ "$sources" == *"anthropics/skills"* ]]
  [[ "$sources" == *"modelcontextprotocol/ext-apps"* ]]
  [[ "$sources" == *"nutlope/hallmark"* ]]
  [[ "$skills$sources" != *"~/.claude"* ]]
  [[ "$skills$sources" != *"~/.cursor"* ]]
  [[ "$skills$sources" != *"~/.config/devin"* ]]
  [[ "$skills$sources" != *"~/.codeium"* ]]
}

@test "Agentfile declares each skill once and no same-job pair together" {
  local agentfile skills pair a b
  agentfile="$(repo_root)/Agentfile.yaml"
  skills="$(agentfile_block_items skills "$agentfile")"

  [ -z "$(printf '%s\n' "$skills" | sort | uniq -d)" ]
  # Each pair does the same job; keep the first, never both.
  for pair in skill-creator:skill-development \
    hallmark:frontend-design hallmark:effective-ui-design; do
    a="${pair%%:*}"; b="${pair##*:}"
    printf '%s\n' "$skills" | grep -qx "$a"
    ! printf '%s\n' "$skills" | grep -qx "$b" || false
  done
  # writing-hookify-rules needs the hookify plugin, which is not enabled.
  ! printf '%s\n' "$skills" | grep -qx writing-hookify-rules
}

@test "Agentfile inline rules cover delivery safety invariants" {
  local agentfile owner_rules
  agentfile="$(repo_root)/Agentfile.yaml"
  # Owner-only rules merge only on the owner's Macs (run_after_agentbrew-sync.sh).
  owner_rules="$(repo_root)/config/agentfile-owner-rules.yaml"

  grep -q "approved repo families" "$owner_rules"
  grep -q "never bypass-merge someone else's PR" "$owner_rules"
  grep -q "Every PR needs uncommitted visual proof" "$agentfile"
}

# Include source indentation and newlines. Match duties across line wraps.
check_rule() {
  local file="$1" start="$2" end="$3" limit="$4" rule bytes duty
  shift 4
  rule="$(awk -v start="$start" -v end="$end" '
    $0 ~ end && active { found=1; exit }
    $0 ~ start { active=1 }
    active { print }
    END { if (!found) exit 1; printf "." }
  ' "$file")" || { echo "Missing rule boundaries: $start to $end"; return 1; }
  # Remove the marker that protects trailing newlines in command substitution.
  rule="${rule%.}"
  bytes="$(printf '%s' "$rule" | wc -c)"
  rule="$(printf '%s' "$rule" | awk '{$1=$1; printf "%s ", $0}')"
  for duty in "$@"; do
    [[ "$rule" == *"$duty"* ]] || { echo "Missing duty: $duty"; return 1; }
  done
  [ "$bytes" -le "$limit" ] || { echo "$start: $bytes bytes exceeds $limit"; return 1; }
}

@test "owner status summary keeps each duty within 1000 bytes" {
  check_rule "$(repo_root)/dot_config/agentbrew/owner-rules/workflow.md" \
    '^## Status' '^## Orca' 1000 \
    'End every reply with these lines in order' \
    '**Follow-ups:**' \
    '**Waiting on:**' \
    '**Needed from you:**' \
    'Check each wait live' \
    'independent judge' \
    'Never ask for anything covered by standing approval' \
    'Before reporting a wait or asking for anything, read the full checklist in status-lines.md'
}

@test "heavy commands keep queue, cache and evidence duties within 700 bytes" {
  check_rule "$(repo_root)/Agentfile.yaml" '^  During each iteration' '^  Never drive' 700 \
    'measure delays' \
    'Fix those in scope' \
    'Use affected checks' \
    'Reuse a pass only for identical inputs including external state' \
    'without exposing values or guessable hashes' \
    'Test cache invalidation' \
    'Run all for unknown dependencies' \
    'Keep the required final gate' \
    'Use `heavy-run` for all heavy work (suites, e2e, browsers, timing)' \
    'Use --exclusive for timing only' \
    'Raise queue or project slots only with owner consent' \
    'Run in background' \
    'Log to file' \
    'Work meanwhile' \
    'Push a reviewable branch if approved' \
    'Count only green hosted CI for the same checks, change and base' \
    'Keep local-only checks queued. Claim only when done' \
    'Never bypass gates, privacy or approvals'
}

@test "owner app summary keeps each safety duty within 400 bytes" {
  check_rule "$(repo_root)/dot_config/agentbrew/owner-rules/workflow.md" \
    '^## App building' '^## Feedback' 400 \
    'Before any work on an app, a tool or a UI, read owner-rules/app-building.md' \
    'Browsers started by code must use `--use-mock-keychain --password-store=basic`' \
    'stop at the sensitive step' \
    'run a real end-to-end check' \
    'Never print a secret'
}

@test "pending footer C1 canonical owner contract puts Follow-ups and Waiting on before Needed" {
  local owner_rules="$(repo_root)/dot_config/agentbrew/owner-rules/status-lines.md"
  grep -Fq 'Right before the Needed-from-you line' "$owner_rules"
  grep -Fq '**Follow-ups:**' "$owner_rules"
  grep -Fq '**Waiting on:**' "$owner_rules"
  # Follow-ups comes first, then Waiting on, then Needed from you.
  [ "$(grep -nF '"**Follow-ups:** <' "$owner_rules" | cut -d: -f1)" -lt "$(grep -nF '"**Waiting on:** <' "$owner_rules" | cut -d: -f1)" ]
  [ "$(grep -nF '"**Waiting on:** <' "$owner_rules" | cut -d: -f1)" -lt "$(grep -nF '"**Needed from you:** <' "$owner_rules" | cut -d: -f1)" ]
  # The old mixed Pending line is gone.
  run grep -F '**Pending:**' "$owner_rules"
  [ "$status" -eq 1 ]
}

@test "pending footer C4 base Agentfile excludes both personal footer rules" {
  run grep -E '\*\*(Pending|Waiting on|Follow-ups|Needed from you):\*\*' "$(repo_root)/Agentfile.yaml"
  [ "$status" -eq 1 ]
}

@test "pending footer C8 preserves the existing ask and status judge" {
  local owner_rules="$(repo_root)/dot_config/agentbrew/owner-rules/status-lines.md" tail_hash
  grep -Fq 'Before the Needed-from-you line asks for anything, an independent judge' "$owner_rules"
  # Preserve the judge and status requirements verbatim after moving them.
  tail_hash="$(awk '/^End every message/ { capture=1 } /^$/ { capture=0 } capture' "$owner_rules" | shasum -a 256 | awk '{print $1}')"
  [ "$tail_hash" = "292760639f4cbb349e1f798aba4b786bfb65eb9d56d8a5d41ead5d228e3d05d7" ]
}

@test "ask judge rejects an ask that lacks full context" {
  local owner_rules="$(repo_root)/dot_config/agentbrew/owner-rules/status-lines.md"
  grep -Fq 'The judge also checks full context.' "$owner_rules"
  grep -Fq 'It rejects an ask that names' "$owner_rules"
  grep -Fq 'a term, file, flag, hook, step, or internal name without explaining it in' "$owner_rules"
  grep -Fq 'plain words: what it is, why it needs me, each option and what it changes' "$owner_rules"
  grep -Fq 'for me, and where to do it.' "$owner_rules"
  grep -Fq 'Link the exact item or the place to act. Recommend one option and give' "$owner_rules"
  grep -Fq 'it pending. The judge rejects an ask that lacks the link or a reason for' "$owner_rules"
}

@test "owner rules: an Orca worker on a hosted run is waiting, and review precedes merge" {
  local owner_rules="$(repo_root)/dot_config/agentbrew/owner-rules/workflow.md"
  grep -Fq 'only waits for a hosted run is waiting, not done' "$owner_rules"
  grep -Fq 'Do not send `worker_done` yet' "$owner_rules"
  grep -Fq '`WAIT <repo> <run id>`' "$owner_rules"
  grep -Fq 'A Claude Code background watcher wakes the same chat.' "$owner_rules"
  grep -Fq "only when the coordinator's order names who wakes you." "$owner_rules"
  grep -Fq 'With no waker, keep the fail-fast watcher in the foreground.' "$owner_rules"
  grep -Fq 'A WAIT turn needs no "Needed from you" line: WAIT is its last line.' "$owner_rules"
  grep -Fq 'a fresh-context review of the diff before the merge' "$owner_rules"
}

@test "owner rules: agents look daily for an early usage reset and pace to it" {
  local owner_rules="$(repo_root)/dot_config/agentbrew/owner-rules/workflow.md"
  grep -Fq 'Look once a day, and before each new usage target' "$owner_rules"
  grep -Fq '(`scripts/next_reset.py`)' "$owner_rules"
  grep -Fq 'use that subscription to 95% just before the reset' "$owner_rules"
  grep -Fq 'Never guess a date.' "$owner_rules"
  grep -Fq "Only the account's own numbers prove a reset." "$owner_rules"
  grep -Fq 'the daily look for an early AI usage reset' "$(repo_root)/config/agentfile-owner-rules.yaml"
}

@test "owner rules: only the owner layer installs the skill that the reset look names" {
  local root names
  root="$(repo_root)"
  grep -Fq '`quota-sprint`' "$root/dot_config/agentbrew/owner-rules/workflow.md"
  names='puts YAML.load_file(ARGV.fetch(0)).fetch("skills").map { |s| s.is_a?(Hash) ? s["name"] : s }'
  run /usr/bin/ruby -ryaml -e "$names" "$root/config/agentfile-owner-rules.yaml"
  [ "$status" -eq 0 ]
  [ "$output" = "quota-sprint" ]
  run /usr/bin/ruby -ryaml -e "$names" "$root/Agentfile.yaml"
  [ "$status" -eq 0 ]
  [[ "$output" == *"run-goal"* ]]
  [[ "$output" != *"quota-sprint"* ]]
}

@test "Agentfile inline rules do not repeat the agentbrew bootstrap" {
  local agentfile
  agentfile="$(repo_root)/Agentfile.yaml"

  # The agentbrew bootstrap (templates/AGENTS.md) and shared-rules.md already
  # deploy these rules into every agent's global file.
  ! grep -q "No completion claims without fresh verification evidence" "$agentfile" || false
  ! grep -q "generated agent config is owned by agentbrew" "$agentfile" || false
  ! grep -q "Keep TASKS.md in tasks.md format" "$agentfile"
}

@test "Agentfile inline rules use task-aware structured memory lifecycle calls" {
  local agentfile
  agentfile="$(repo_root)/dot_config/agentbrew/owner-rules/workflow.md"

  grep -q "memory_bootstrap_profile.*task_summary" "$agentfile"
  grep -Fq 'Use memory_search to search ranked memory and mistake notes' "$agentfile"
  grep -Fq 'memory_commit_session once' "$agentfile"
  grep -Fq 'Store only reusable facts' "$agentfile"
  grep -Fq 'Only on unknown-tool errors use get_bootstrap_profile or commit_session_legacy respectively.' "$agentfile"
  [ "$(grep -Ec 'get_bootstrap_profile|commit_session_legacy' "$agentfile")" -eq 1 ]
  grep -q "decisions as {what, why}" "$agentfile"
  grep -q "errors as {error, tool, resolution}" "$agentfile"
  grep -q "user corrections as {original, corrected_to}" "$agentfile"
}

@test "AGENTS and CLAUDE stay mirrored for delivery-critical guidance" {
  local root
  root="$(repo_root)"

  cmp -s "$root/AGENTS.md" "$root/CLAUDE.md"
  grep -q "Hook-based enforcement" "$root/AGENTS.md"
  grep -q "generated agent config" "$root/AGENTS.md"
  grep -q "Approved-family standing approval" "$root/AGENTS.md"
  grep -q "admin/bypass PR merges" "$root/AGENTS.md"
  grep -q "someone else's PR" "$root/AGENTS.md"
}

@test "owner rules keep long procedures in the served reference" {
  local root="$(repo_root)"
  local owner="$root/config/agentfile-owner-rules.yaml"
  local reference=".config/agentbrew/owner-rules/workflow.md"
  run /usr/bin/ruby -ryaml -e 'puts YAML.load_file(ARGV.fetch(0)).fetch("rules").length' "$owner"
  [ "$status" -eq 0 ]
  [ "$output" -le 1500 ]
  grep -Fq "~/$reference" "$owner"
  test -s "$root/dot_config/${reference#.config/}"
}
