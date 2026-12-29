#!/usr/bin/env bats
# Tests for .github/workflows/* — pin the OSS-readiness rewrite.
#
# Before the OSS migration these workflows had a `validation` job that
# uses an enterprise-only GHE composite action and gated every other
# job on it via `needs: validation` + `if: ${{ !cancelled() }}`. The
# rewrite drops the validation job entirely; this file pins that
# structural change so a future "fixup" cannot silently re-introduce
# the enterprise-only dependency on a public GitHub.com fork.

REPO_ROOT="$BATS_TEST_DIRNAME/.."
WORKFLOWS=(
  ci.yml
  macos.yml
  release.yml
  brew-audit.yml
)

@test "workflow files: no jobs depend on a validation job" {
  for wf in "${WORKFLOWS[@]}"; do
    ! grep -q '^[[:space:]]*needs: validation[[:space:]]*$' \
      "$REPO_ROOT/.github/workflows/$wf" || {
      echo "$wf still has 'needs: validation'"
      return 1
    }
  done
}

@test "workflow files: no validation job is declared" {
  for wf in "${WORKFLOWS[@]}"; do
    ! grep -q '^[[:space:]]*validation:[[:space:]]*$' \
      "$REPO_ROOT/.github/workflows/$wf" || {
      echo "$wf still declares a 'validation:' job"
      return 1
    }
  done
}

@test "workflow files: no '!cancelled()' bypass guard remains" {
  # The `!cancelled()` guard only made sense to keep jobs running when
  # the upstream validation job failed. With the validation job gone,
  # leaving the guard would mute legitimate cancellations.
  for wf in "${WORKFLOWS[@]}"; do
    ! grep -qF '!cancelled()' "$REPO_ROOT/.github/workflows/$wf" || {
      echo "$wf still has '!cancelled()' guard"
      return 1
    }
  done
}

@test "workflow files: ci.yml jobs are still defined" {
  # Pin the existing job names so removing the validation job doesn't
  # accidentally take the real CI jobs with it.
  local file="$REPO_ROOT/.github/workflows/ci.yml"
  for job in lint test; do
    grep -qE "^[[:space:]]*${job}:[[:space:]]*$" "$file" || {
      echo "ci.yml is missing the '$job' job"
      return 1
    }
  done
  # The repo-content audit runs as steps of lint (one job slot, #1386).
  ! grep -qE '^[[:space:]]*audit:[[:space:]]*$' "$file" || false
  grep -qF 'run: ./bin/dotfiles-audit' "$file"
  [ "$(sed -n '/^jobs:/,$p' "$file" | grep -cE '^  [a-z]+:[[:space:]]*$')" -eq 2 ]
}

@test "workflow files: default-branch pushes queue in one group and never cancel" {
  local file="$REPO_ROOT/.github/workflows/ci.yml"
  grep -qF "(github.event_name == 'push' && github.ref)" "$file"
  grep -qF "cancel-in-progress: \${{ github.event_name == 'pull_request' }}" "$file"
  cd "$REPO_ROOT" || return 1
  run ruby scripts/lint-workflow-runners.rb
  [ "$status" -eq 0 ]
}

@test "ci docs-only classifier: only prose docs skip the heavy steps" {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  git init -q -b base "$BATS_TEST_TMPDIR/repo"
  cd "$BATS_TEST_TMPDIR/repo" || return 1
  git config user.email t@example.com
  git config user.name t
  mkdir -p docs/sub bin
  : > README.md
  git add README.md
  git commit -q -m base
  local base
  base="$(git rev-parse HEAD)"
  classify() { bash "$REPO_ROOT/.github/scripts/ci-docs-only.sh" "$base"; }

  [ "$(classify)" = false ]
  echo x > docs/a.md
  git add docs/a.md
  git commit -q -m docs
  [ "$(classify)" = true ]
  echo y > README.md
  git commit -q -am readme
  [ "$(classify)" = true ]
  echo z > docs/sub/b.md
  git add docs/sub/b.md
  git commit -q -m nested
  [ "$(classify)" = false ]
  git rm -q docs/sub/b.md
  git commit -q -m unnest
  [ "$(classify)" = true ]
  echo c > bin/tool
  git add bin/tool
  git commit -q -m code
  [ "$(classify)" = false ]
}

@test "workflow files: release.yml release job is still defined" {
  grep -qE '^[[:space:]]*release:[[:space:]]*$' \
    "$REPO_ROOT/.github/workflows/release.yml"
}

@test "workflow files: brew-audit.yml audit-manifest job is still defined" {
  grep -qE '^[[:space:]]*audit-manifest:[[:space:]]*$' \
    "$REPO_ROOT/.github/workflows/brew-audit.yml"
}

# ── Safety contract for hosted runs (docs/ci-setup.md) ──────────────
# A public repo runs code from strangers' pull requests, so each rule
# closes one way a workflow could leak a token or get more rights than
# it needs.

workflow_code() {
  # Print a workflow without its YAML comment lines.
  grep -v '^[[:space:]]*#' "$1"
}

@test "workflow files: every action is pinned to a full commit SHA" {
  local wf line
  for wf in "$REPO_ROOT"/.github/workflows/*.yml; do
    while IFS= read -r line; do
      [[ "$line" =~ uses:\ (actions|github)/[A-Za-z0-9._/-]+@[0-9a-f]{40}\ \#\ v[0-9] ]] || {
        echo "$(basename "$wf"): not a GitHub-owned action pinned to a SHA: $line"
        return 1
      }
    done < <(workflow_code "$wf" | grep -E '^[[:space:]]*(-[[:space:]]*)?uses:')
  done
}

@test "workflow files: a git clone is pinned to a full commit SHA" {
  # actions are pinned by the test above; code fetched by a run step must be too.
  local wf
  for wf in "$REPO_ROOT"/.github/workflows/*.yml; do
    if workflow_code "$wf" | grep -qE 'git[[:space:]]+clone'; then
      workflow_code "$wf" | grep -qE 'git[^|;&]*checkout[[:space:]]+[0-9a-f]{40}([[:space:]]|$)' || {
        echo "$(basename "$wf") clones a repository without checking out a pinned commit"
        return 1
      }
    fi
  done
}

@test "native suites run only on a schedule or by hand" {
  local file="$REPO_ROOT/.github/workflows/macos.yml"
  ruby -ryaml -e '
    workflow = YAML.safe_load(File.read(ARGV.first), aliases: true)
    events = workflow["on"] || workflow.fetch(true)
    abort unless events.keys.sort == %w[schedule workflow_dispatch]
    abort unless events.fetch("schedule").size == 2
    abort unless %w[test doctor integrations coverage].all? { |job| workflow.fetch("jobs").key?(job) }
  ' "$file"
  ! workflow_code "$file" | grep -q TEST_SKIP_FILE || return 1
  workflow_code "$file" | grep -q 'run: make test-all'
}

@test "native suites run every integration without step filters" {
  ruby -ryaml -e '
    workflow = YAML.safe_load(File.read(ARGV.first), aliases: true)
    job = workflow.fetch("jobs").fetch("integrations")
    abort "integrations needs a Mac" unless job.fetch("runs-on").start_with?("macos-")
    commands = job.fetch("steps").reject { |step| step.key?("if") }.flat_map do |step|
      step["run"].to_s.lines.map(&:strip)
    end
    required = [
      "./bin/heavy-run scripts/app-priority-native-probe/target/release/app-priority-native-probe",
      "(cd rust && ../bin/heavy-run cargo test --locked --offline --manifest-path app-priority/Cargo.toml)",
      "bash .github/scripts/hook-status-fixture.sh",
      "bash scripts/ci-opencode-managed-trial.sh"
    ]
    missing = required - commands
    abort "Missing unconditional integration: #{missing.join(", ")}" unless missing.empty?
    guards = commands.select { |line| line.start_with?("printf ") && line.include?("| ./agent-hooks/block-dangerous-git.sh") }
    %w[status reset].each do |action|
      abort "Missing guard check for git #{action}" unless guards.any? { |line| line.include?("git #{action}") }
    end
  ' "$REPO_ROOT/.github/workflows/macos.yml"
}

@test "mise heal trial runs alone on request and refuses a self-hosted Mac" {
  ruby -ryaml -e '
    workflow = YAML.safe_load(File.read(ARGV.first), aliases: true)
    events = workflow["on"] || workflow.fetch(true)
    input = events.dig("workflow_dispatch", "inputs", "mise_heal_only")
    abort unless input.fetch("type") == "boolean" && input.fetch("default") == false
    jobs = workflow.fetch("jobs")
    abort unless jobs.fetch("mise-heal").fetch("if") == "inputs.mise_heal_only"
    %w[test doctor integrations coverage].each do |name|
      abort unless jobs.fetch(name).fetch("if").end_with?("&& !inputs.mise_heal_only")
    end
  ' "$REPO_ROOT/.github/workflows/macos.yml"

  run env GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=self-hosted RUNNER_OS=macOS \
    bash "$REPO_ROOT/scripts/ci-mise-heal.sh"
  [ "$status" -eq 1 ]
  [ "$output" = "Requires a GitHub-hosted macOS runner" ]
}

@test "workflow files: every workflow sets top-level permissions" {
  local wf
  for wf in "$REPO_ROOT"/.github/workflows/*.yml; do
    workflow_code "$wf" | grep -q '^permissions:' || {
      echo "$(basename "$wf") has no top-level permissions block"
      return 1
    }
  done
}

@test "workflow files: no fork code runs with repo rights or secrets" {
  local wf
  for wf in "$REPO_ROOT"/.github/workflows/*.yml; do
    ! workflow_code "$wf" | grep -q 'pull_request_target' || {
      echo "$(basename "$wf") uses pull_request_target"
      return 1
    }
    ! workflow_code "$wf" | grep -qE '\$\{\{[[:space:]]*secrets\.' || {
      echo "$(basename "$wf") reads a secret"
      return 1
    }
    # A step that prints the environment could expose values in a public log.
    ! workflow_code "$wf" | grep -qE '^[[:space:]]*(-[[:space:]]*)?run:[[:space:]]*(env|printenv|set)[[:space:]]*$' || {
      echo "$(basename "$wf") prints the environment"
      return 1
    }
  done
}

@test "workflow files: only PR runs cancel and both gates use read-only checkouts" {
  local file="$REPO_ROOT/.github/workflows/ci.yml"
  ! workflow_code "$file" | grep -qE ':[[:space:]]*write\b' || {
    echo "ci.yml grants a write permission"
    return 1
  }
  grep -qF "cancel-in-progress: \${{ github.event_name == 'pull_request' }}" "$file"
  grep -qF 'github.event.pull_request.number || (github.event_name' "$file"
  for file in "$file" "$REPO_ROOT/.github/workflows/macos.yml"; do
    ! workflow_code "$file" | grep -qE ':[[:space:]]*write' || return 1
    [ "$(grep -c 'persist-credentials: false' "$file")" -eq "$(workflow_code "$file" | grep -c 'uses: actions/checkout@')" ]
  done
}

test_job_has_ripgrep() {
  awk '/^  test:/ { in_job = 1; next } in_job && /^  [a-z]+:/ { exit } in_job' "$1" |
    grep -qE '^[[:space:]]*run:[[:space:]]*brew[[:space:]]+install([[:space:]]+[^[:space:]#]+)*[[:space:]]+ripgrep([[:space:]]|$)'
}

test_job_adds_repo_bin() {
  awk '/^  test:/ { in_job = 1; next }
    in_job && /^  [a-z]+:/ { exit }
    in_job && /echo "\$RUNNER_TEMP\/timing-tools" >> "\$GITHUB_PATH"/ { found = 1 }
    in_job && /run: make perf-gate/ { exit !found }
    END { if (!found) exit 1 }' "$1"
}

@test "hosted performance gate can find the exclusive queue" {
  local file="$REPO_ROOT/.github/workflows/macos.yml"
  test_job_adds_repo_bin "$file"
  local fixture="$BATS_TEST_TMPDIR/workflow.yml"
  printf '%s\n' '  test:' '    # no checkout bin' > "$fixture"
  ! test_job_adds_repo_bin "$fixture"
}

@test "workflow files: nightly test job has the native gate tools" {
  local file="$REPO_ROOT/.github/workflows/macos.yml"
  grep -qE '^[[:space:]]*run: make test-all$' "$file"
  awk '/^  test:/ { in_job = 1; next } in_job && /^  [a-z]+:/ { exit } in_job' "$file" | grep -q 'runs-on: macos-latest'
  test_job_has_ripgrep "$file"
  local fixture="$BATS_TEST_TMPDIR/workflow.yml"
  printf '%s\n' '  test:' '    # run: brew install ripgrep' '    run: brew install not-ripgrep' > "$fixture"
  ! test_job_has_ripgrep "$fixture"
}

@test "migration inventory uses the same path filter for PRs and pushes" {
  ruby -ryaml -e '
    workflow = YAML.safe_load(File.read(ARGV.first), aliases: true)
    events = workflow["on"] || workflow.fetch(true)
    paths = events.dig("pull_request", "paths")
    abort "missing inventory PR paths" unless paths.is_a?(Array) && !paths.empty?
    abort "inventory push paths differ from PR paths" unless events.dig("push", "paths") == paths
  ' "$REPO_ROOT/.github/workflows/migration-inventory.yml"
}

@test "migration inventory refreshes the ledger pins before every ledger test" {
  ruby -ryaml -e '
    jobs = YAML.safe_load(File.read(ARGV.first), aliases: true).fetch("jobs")
    jobs.each do |name, job|
      runs = job.fetch("steps").map { |step| step["run"].to_s }
      refresh = runs.index { |run| run.include?("scripts/inventory-ledger-refresh.sh") }
      check = runs.index { |run| run.include?("cargo test") }
      abort "#{name}: no ledger refresh before cargo test" unless refresh && check && refresh < check
      abort "#{name}: no shell parser before the refresh" unless runs.take(refresh).any? { |run| run.include?("shfmt") }
      abort "#{name}: the refresh step does not build the scanner" unless runs[refresh].include?("cargo build")
      abort "#{name}: the check job must not push" if runs.any? { |run| run.include?("git push") }
    end
  ' "$REPO_ROOT/.github/workflows/migration-inventory.yml"
}

@test "migration inventory runs for every hand-pinned source" {
  cd "$REPO_ROOT"
  ruby -ryaml -rjson -e '
    workflow = YAML.safe_load(File.read(".github/workflows/migration-inventory.yml"), aliases: true)
    paths = (workflow["on"] || workflow.fetch(true)).dig("pull_request", "paths")
    reviews = Dir["tests/fixtures/migration-receipts/rust-*-boundary-review.json"]
    sources = reviews.flat_map { |file| JSON.parse(File.read(file)).fetch("entries").map { |entry| entry.fetch("path") } }.uniq
    abort "no hand-pinned sources found" if sources.empty?
    missed = sources.reject do |source|
      paths.any? { |path| path.end_with?("/**") ? source.start_with?(path.delete_suffix("**")) : File.fnmatch(path, source, File::FNM_PATHNAME) }
    end
    abort "not in the inventory path filter: #{missed.join(", ")}" unless missed.empty?
  '
}

# The ledger refresh is the one workflow that pushes to feat/chezmoi
# (docs/ci-setup.md). Fork code must never reach its write token: it runs
# only on a schedule or by hand, and keeps no token in .git/config.
@test "workflow files: the inventory ledger refresh runs only on schedule or by hand" {
  local file="$REPO_ROOT/.github/workflows/inventory-ledger-refresh.yml" triggers
  triggers=$(awk '/^on:/ { in_on = 1; next } in_on && /^[^[:space:]]/ { exit } in_on && /^  [a-z_]+:/ { sub(/:.*/, ""); sub(/^ +/, ""); print }' "$file" | LC_ALL=C sort | tr '\n' ' ')
  [ "$triggers" = "schedule workflow_dispatch " ] || { echo "triggers: $triggers"; return 1; }
  [ "$(workflow_code "$file" | grep -cE 'contents:[[:space:]]*write')" -eq 1 ]
  [ "$(grep -c 'persist-credentials: false' "$file")" -eq "$(workflow_code "$file" | grep -c 'uses: actions/checkout@')" ]
  grep -q 'scripts/inventory-ledger-refresh.sh' "$file"
  grep -q 'runs-on: ubuntu-latest' "$file"
  grep -q 'cancel-in-progress: false' "$file"
  grep -q 'queue: max' "$file"
}

@test "runner lint rejects guarded macOS jobs, mixed matrices and unverified labels on every CI event" {
  cd "$BATS_TEST_TMPDIR"
  mkdir -p .github/workflows
  local event runner
  for event in pull_request push merge_group; do
    for runner in macos-latest '${{ matrix.os }}' "\${{ github.event_name == 'pull_request' && 'ubuntu-latest' || 'macos-latest' }}"; do
      cat > .github/workflows/fixture.yaml <<YAML
on: [$event]
jobs:
  check:
    if: github.event_name != 'pull_request'
    strategy:
      matrix:
        os: [ubuntu-latest, macos-15]
    runs-on: $runner
YAML
      run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
      [ "$status" -eq 1 ]
      [[ "$output" == *"fixture.yaml/check: use only Ubuntu runners"* ]]
    done
  done
}

@test "runner lint checks every PR job even with draft guards or delegation" {
  cd "$BATS_TEST_TMPDIR"
  mkdir -p .github/workflows
  local file=.github/workflows/pr.yml job
  cat > "$file" <<'YAML'
on:
  pull_request:
    types: [opened, synchronize, ready_for_review]
concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
jobs:
  check:
    runs-on: ubuntu-latest
YAML
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 0 ]

  sed -i.bak 's/, ready_for_review//' "$file"
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 1 ]
  [ "$output" = "$file: missing ready_for_review" ]
  mv "$file.bak" "$file"

  cat >> "$file" <<'YAML'
  unguarded:
    runs-on: macos-latest
  ready:
    if: github.event_name != 'pull_request' || !github.event.pull_request.draft
    runs-on: macos-latest
  bypass:
    if: (github.event_name != 'pull_request' || !github.event.pull_request.draft) && success() || true
    runs-on: macos-latest
  delegated:
    uses: ./.github/workflows/reusable.yml
YAML
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 1 ]
  for job in unguarded ready bypass delegated; do
    [[ "$output" == *"$file/$job: use only Ubuntu runners"* ]] || {
      echo "Missing rejection for $job: $output"
      return 1
    }
  done
}

@test "runner lint requires cancellation by PR number and separate cron groups" {
  cd "$BATS_TEST_TMPDIR"
  mkdir -p .github/workflows
  cat > .github/workflows/pr.yml <<'YAML'
on:
  pull_request:
    types: [opened, synchronize, ready_for_review]
jobs:
  check:
    runs-on: ubuntu-24.04
YAML
  cat > .github/workflows/night.yml <<'YAML'
on:
  schedule:
    - cron: '11 9 * * *'
    - cron: '53 9 * * 0'
jobs:
  check:
    runs-on: macos-latest
    concurrency:
      group: dotfiles-macos-1
      queue: max
YAML
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale PR runs must cancel"* ]]
  [[ "$output" == *"isolate each cron from cancellation"* ]]
  cat >> .github/workflows/pr.yml <<'YAML'
concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
YAML
  cat >> .github/workflows/night.yml <<'YAML'
concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}-${{ github.event.schedule }}
  cancel-in-progress: true
YAML
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 0 ]
}

@test "runner lint limits scheduled and manual Mac jobs across workflows" {
  cd "$BATS_TEST_TMPDIR"
  mkdir -p .github/workflows
  local file=.github/workflows/native.yml
  cat > "$file" <<'YAML'
on:
  schedule:
    - cron: '37 9 1 * *'
  workflow_dispatch:
concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true
jobs:
  build:
    runs-on: ${{ matrix.runner }}
    strategy:
      max-parallel: 2
      matrix:
        include:
          - {runner: macos-15, slot: 1}
          - {runner: macos-15-intel, slot: 2}
    concurrency:
      group: dotfiles-macos-${{ matrix.slot }}
      queue: max
YAML
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 0 ]
  local change
  for change in 's/37 9/37 8/' 's/37 9/00 9/' 's/slot: 2/slot: 3/' \
    's/max-parallel: 2/max-parallel: 3/' '/max-parallel/d' '/queue:/d' \
    's/cancel-in-progress: true/cancel-in-progress: false/'; do
    sed -i.bak "$change" "$file"
    run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
    [ "$status" -eq 1 ] || { echo "accepted $change"; return 1; }
    mv "$file.bak" "$file"
  done
}

@test "runner lint accepts Ubuntu versions and verifies every matrix include" {
  cd "$BATS_TEST_TMPDIR"
  mkdir -p .github/workflows
  cat > .github/workflows/matrix.yml <<'YAML'
on: push
jobs:
  fixed:
    runs-on: ubuntu-22.04
  versions:
    strategy:
      matrix:
        os: [ubuntu-latest, ubuntu-24.04-arm]
    runs-on: ${{ matrix.os }}
  included:
    strategy:
      matrix:
        include:
          - runner: ubuntu-24.04
    runs-on: ${{ matrix.runner }}
YAML
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 0 ]
  sed -i.bak 's/runner: ubuntu-24.04/runner: macos-15/' .github/workflows/matrix.yml
  run ruby "$REPO_ROOT/scripts/lint-workflow-runners.rb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"/included: use only Ubuntu runners"* ]]
}

@test "Linux job runs affected PR tests and full push suite without file exclusions" {
  ruby -ryaml -e '
    workflow = YAML.safe_load(File.read(ARGV.first), aliases: true)
    events = workflow["on"] || workflow.fetch(true)
    trigger = events.fetch("pull_request")
    abort "PR tests must cover the default branch" unless trigger.fetch("branches").include?("feat/chezmoi")
    abort "PR tests must run on open and update" unless (%w[opened synchronize] - trigger.fetch("types")).empty?
    job = workflow.fetch("jobs").fetch("test")
    abort "PR tests must run on Ubuntu" unless job.fetch("runs-on") == "ubuntu-latest"
    abort "Run test on every CI event" if job.key?("if")
    steps = job.fetch("steps")
    pr = steps.find { |s| s["run"].to_s.lines.any? { |line| line.strip == "make test" } }
    full = steps.find { |s| s["run"].to_s.include?("make test-force") }
    abort unless pr && pr["if"] == "github.event_name == \x27pull_request\x27"
    abort unless pr.to_s.include?("github.event.pull_request.base.sha")
    abort unless full && full["if"] == "github.event_name != \x27pull_request\x27"
    abort if job.to_s.include?("TEST_SKIP_FILE")
  ' "$REPO_ROOT/.github/workflows/ci.yml"
}

@test "Ubuntu package setup ignores an unrelated 403 and fails on a missing package" {
  cd "$REPO_ROOT"
  # An unrestricted refresh hits a broken feed on the simulated runner.
  cat > "$BATS_TEST_TMPDIR/sudo" <<'SH'
#!/bin/bash
[[ $1 == apt-get ]] || exit 1
case " $* " in
  *" -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources -o Dir::Etc::sourceparts=- "*) ;;
  *) echo '403 Forbidden from unused feed'; exit 100 ;;
esac
case " $* " in
  *" update "*) echo refreshed ;;
  *" install -y missing-package "*) echo 'Unable to locate package'; exit 100 ;;
  *" install -y "*) echo installed ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR/sudo"
  export PATH="$BATS_TEST_TMPDIR:$PATH"
  local line count=0
  local -a args
  while read -r line; do
    read -r -a args <<< "${line#run: }"
    run "${args[@]}"
    [ "$status" -eq 0 ]
    [ "$output" = $'refreshed\ninstalled' ]
    count=$((count + 1))
  done < <(grep -hE 'sudo apt-get|ubuntu-apt.sh install' .github/workflows/{ci,guard-standalone,hook-status-fixture}.yml)
  # The lint job downloads pinned ShellCheck directly.
  [ "$count" -eq 3 ]

  run bash .github/scripts/ubuntu-apt.sh install missing-package
  [ "$status" -eq 100 ]
  [[ "$output" == *"Unable to locate package"* ]]
}

@test "weekly upstream checks isolate manual probes from issue writes" {
  ruby -ryaml -e '
    jobs = YAML.safe_load(File.read(ARGV.first), aliases: true).fetch("jobs")
    probe = jobs.fetch("upstream")
    reporter = jobs.fetch("report-upstream")
    abort unless probe.fetch("timeout-minutes") + reporter.fetch("timeout-minutes") < 10
    abort unless probe.fetch("if").include?("53 9 * * 0")
    abort unless probe.fetch("permissions") == {"contents" => "read"}
    authenticated = probe.fetch("steps").select { |step| step.dig("env", "GITHUB_TOKEN") }
    abort unless authenticated.map { |step| step["id"] } == ["shadow"]
    setup = probe.fetch("steps").map { |step| step["run"] }.compact.join("\n")
    %w[HOME CFFIXED_USER_HOME].each do |key|
      abort unless setup.include?(%Q{echo "#{key}=$scratch" >> "$GITHUB_ENV"})
    end
    abort unless reporter.fetch("permissions") == {"issues" => "write"}
    abort unless reporter.fetch("needs") == "upstream"
    guard = reporter.fetch("if")
    abort unless guard.include?("always()") && guard.include?("needs.upstream.result")
    abort if guard.include?("outputs.report")
    abort unless probe.fetch("steps").last.fetch("if") == "failure()"
    abort unless guard.end_with?("&& github.event_name == \x27schedule\x27") && !guard.include?("||")
    abort unless jobs.fetch("audit-manifest").fetch("if").include?("inputs.upstream == \x27audit\x27")
  ' "$REPO_ROOT/.github/workflows/brew-audit.yml"
}

@test "weekly report names each failed formula with its version" {
  export RUNNER_TEMP="$BATS_TEST_TMPDIR" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
  export GITHUB_SERVER_URL=https://github.example.com GITHUB_REPOSITORY=example/dotfiles GITHUB_RUN_ID=123
  ruby -ryaml -e '
    steps = YAML.safe_load(File.read(ARGV.first), aliases: true).dig("jobs", "upstream", "steps")
    ids = steps.map { |step| step["id"] }
    abort unless %w[shadow checks topgrade].all? { |id| ids.include?(id) }
    # One broken tool must not hide the others.
    %w[shadow checks topgrade].each do |id|
      condition = steps.find { |step| step["id"] == id }.fetch("if")
      abort unless condition.include?("failure()") && condition.include?("steps.install.outcome")
    end
    puts steps.last.fetch("run")
  ' "$REPO_ROOT/.github/workflows/brew-audit.yml" > "$RUNNER_TEMP/report.sh"
  brew() { echo "$3 9.9.9"; }
  export -f brew
  export MISE=success CHEZMOI=failure TOPGRADE=failure
  run bash -eo pipefail "$RUNNER_TEMP/report.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Failed formula: chezmoi 9.9.9"* ]]
  [[ "$output" == *"Failed formula: topgrade 9.9.9"* ]]
  [[ "$output" != *"Failed formula: mise"* ]]
  # Mixed result: a failed check whose version cannot be read keeps its line,
  # or the new report would release the Mac's hold.
  brew() { [ "$3" = chezmoi ] && return 1; echo "$3 9.9.9"; }
  export -f brew
  run bash -eo pipefail "$RUNNER_TEMP/report.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Failed formula: chezmoi unknown"* ]]
  [[ "$output" == *"Failed formula: topgrade 9.9.9"* ]]
}

@test "weekly report edits only an open bot issue and handles missing probe output" {
  export RUNNER_TEMP="$BATS_TEST_TMPDIR" GITHUB_REPOSITORY=example/dotfiles
  export GITHUB_SERVER_URL=https://github.example.com GITHUB_RUN_ID=123 REPORT=""
  ruby -ryaml -e '
    puts YAML.safe_load(File.read(ARGV.first)).dig("jobs", "report-upstream", "steps", 0, "run")
  ' "$REPO_ROOT/.github/workflows/brew-audit.yml" > "$RUNNER_TEMP/report.sh"
  gh() {
    if [ "$1" = api ]; then
      [[ "$*" == *--paginate* && "$*" == *"state=open"* && "$*" != *creator=* ]] || return 1
      printf '%s\n' '[{"number":1,"title":"Weekly upstream compatibility failure","user":{"login":"example"}}]'
      printf '%s\n' "$PAGE_TWO"
    else
      echo "$1 $2 $3"
    fi
  }
  export -f gh
  export PAGE_TWO='[{"number":2,"title":"Weekly upstream compatibility failure","user":{"login":"github-actions[bot]"}}]'
  run bash -eo pipefail "$RUNNER_TEMP/report.sh"
  [ "$status" -eq 0 ]
  # A run that named no formula must keep the holds in the open issue.
  [ "$output" = "issue comment 2" ]
  grep -Fq 'actions/runs/123' "$RUNNER_TEMP/report.md"
  export REPORT="Failed formula: chezmoi 2.75.0"
  run bash -eo pipefail "$RUNNER_TEMP/report.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "issue edit 2" ]
  export REPORT="Failed formula: "
  run bash -eo pipefail "$RUNNER_TEMP/report.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "issue comment 2" ]
  export REPORT=""
  export PAGE_TWO='[]'
  run bash -eo pipefail "$RUNNER_TEMP/report.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "issue create --title" ]
}
