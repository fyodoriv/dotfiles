#!/usr/bin/env bats
# Tests for bin/bats-affected — affected test file resolution

DOTFILES_DIR="$BATS_TEST_DIRNAME/.."
SCRIPT="$DOTFILES_DIR/bin/bats-affected"

setup_file() {
  export TEST_REPO="$BATS_FILE_TMPDIR/repo"
  mkdir -p "$TEST_REPO"/{bin,lib,modules/git,tests,config,git-hooks,home,.chezmoiscripts,launchagents,.github/scripts,.github/workflows,skills/update-tooling,skills/tooling-checkup}

  # Initialize a git repo with basic structure
  git -C "$TEST_REPO" init -q
  git -C "$TEST_REPO" config user.email "test@test.com"
  git -C "$TEST_REPO" config user.name "Test"

  # Create bin scripts
  for name in dotfiles dotfiles-doctor dotfiles-audit dotfiles-sync \
              dotfiles-enterprise \
              dotfiles-uninstall dotfiles-stats dotfiles-new-module \
              dotfiles-brew-add dotfiles-defaults-add dotfiles-defaults-preview \
              dotfiles-profile dotfiles-quickstart dotfiles-upgrade dotfiles-validate \
              cheat cleanup morning cached-run git-maintain gh git; do
    printf '#!/bin/bash\necho "%s"\n' "$name" > "$TEST_REPO/bin/$name"
    chmod +x "$TEST_REPO/bin/$name"
  done

  # Create lib files (some bin scripts reference them)
  echo '# colors' > "$TEST_REPO/lib/colors.sh"
  echo '# stats' > "$TEST_REPO/lib/stats.sh"
  echo '# output' > "$TEST_REPO/lib/output.sh"

  # Make cleanup source colors.sh and morning source stats.sh
  printf '#!/bin/bash\nsource lib/colors.sh\n' > "$TEST_REPO/bin/cleanup"
  printf '#!/bin/bash\nsource lib/stats.sh\n' > "$TEST_REPO/bin/morning"

  # Create test files
  for name in cli doctor audit dotfiles-sync enterprise \
              uninstall stats scaffolding smoke cleanup morning validate \
              defaults-preview quickstart dotfiles-upgrade dotfiles-new-module \
              dotfiles-brew-add dotfiles-defaults-add dotfiles-profile \
              cached-run git-maintain gh-wrapper git-wrapper output chezmoi \
              pre-commit commit-msg commit-msg-chain git-hook-chain modules brew-audit coverage tasks-lint verify-counts makefile-bats-jobs perl-alarm \
              agent-artifact-coverage update-tooling-skill tooling-checkup-skill user-stories \
              hook-fixture-verdict github-workflows release launchagents dotfiles-launchagent-drift; do
    echo "# $name tests" > "$TEST_REPO/tests/$name.bats"
  done

  # Create test_helper
  echo '# shared helpers' > "$TEST_REPO/tests/test_helper.bash"

  # Create other source files
  echo "{}" > "$TEST_REPO/config/commitlint.cjs"
  echo '# module' > "$TEST_REPO/modules/git/doctor.sh"
  echo '# macos' > "$TEST_REPO/macos.sh"
  echo '# hook' > "$TEST_REPO/git-hooks/pre-commit"
  echo '# home' > "$TEST_REPO/home/zshrc"
  echo '# tmpl' > "$TEST_REPO/symlink_dot_zshrc.tmpl"
  echo '# brew audit helper' > "$TEST_REPO/.github/scripts/brew-audit-manifest.sh"
  echo '# coverage helper' > "$TEST_REPO/.github/scripts/check-shell-coverage.sh"
  echo '# hook fixture verdict' > "$TEST_REPO/.github/scripts/hook-fixture-verdict.sh"
  echo '# hook fixture' > "$TEST_REPO/.github/scripts/hook-status-fixture.sh"
  echo '# ci workflow' > "$TEST_REPO/.github/workflows/ci.yml"
  echo '# brew audit workflow' > "$TEST_REPO/.github/workflows/brew-audit.yml"
  echo '1' > "$TEST_REPO/.shell-coverage-floor"
  echo 'skills: []' > "$TEST_REPO/Agentfile.yaml"
  echo '# update-tooling' > "$TEST_REPO/skills/update-tooling/SKILL.md"
  echo '# tooling-checkup' > "$TEST_REPO/skills/tooling-checkup/SKILL.md"
  echo 'lint-tasks: ; @true' > "$TEST_REPO/Makefile"

  # Distinct sources for the inferred-name and literal path controls.
  mkdir -p "$TEST_REPO/tools"
  for name in survey-sample-extras signal-export-revision side-record mixed-export; do
    printf '# fixed fixture source\n' > "$TEST_REPO/tools/$name.sh"
  done
  for name in tools-survey-sample-extras-fast survey-sample-extras signal-export-fast tools-newly-created \
              tools-mixed-export-run bin-archive-worker-run; do
    printf '# fixed fixture test\n' > "$TEST_REPO/tests/$name.bats"
  done
  printf 'command="$REPO_ROOT/tools/side-record.sh"\n' > "$TEST_REPO/tests/direct-reference.bats"
  printf '# fixed fixture binary\n' > "$TEST_REPO/bin/archive-worker"
  printf 'command="$REPO_ROOT/tools/mixed-export.sh"\n' > "$TEST_REPO/tests/mixed-path-reference.bats"

  # Initial commit (--no-verify to skip pre-commit hooks in test repos)
  git -C "$TEST_REPO" add -A
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: init"

  # Copy the real bats-affected script and its doc-path list into the test repo
  cp "$SCRIPT" "$TEST_REPO/bin/bats-affected"
  chmod +x "$TEST_REPO/bin/bats-affected"
  cp "$DOTFILES_DIR/tests/verify-counts-doc-paths.sh" "$TEST_REPO/tests/verify-counts-doc-paths.sh"
  git -C "$TEST_REPO" add bin/bats-affected tests/verify-counts-doc-paths.sh
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: add bats-affected"
  git -C "$TEST_REPO" rev-parse HEAD > "$BATS_FILE_TMPDIR/base-sha"
}

setup() {
  # The caller's base must not reach the fixture repo. A hosted push run sets
  # BATS_AFFECTED_BASE to a commit that the fixture repo does not have.
  unset BATS_AFFECTED_BASE
  # Reset index and working tree to the committed state (no per-test git init).
  # Unstaging matters: a file a test stages stays a changed file in every
  # later selector run, and each changed file costs a scan of every test.
  # A test may commit or add an origin ref; go back to the setup_file commit.
  git -C "$TEST_REPO" reset -q --hard "$(cat "$BATS_FILE_TMPDIR/base-sha")" 2>/dev/null
  git -C "$TEST_REPO" update-ref -d refs/remotes/origin/feat/chezmoi 2>/dev/null || true
  git -C "$TEST_REPO" clean -fdq 2>/dev/null
}

teardown() {
  :
}

# Helper: modify a file and check which tests are affected
affected_for() {
  local file="$1"
  echo "# change" >> "$TEST_REPO/$file"
  (cd "$TEST_REPO" && bash bin/bats-affected)
}

# Helper: extract just test basenames from output
basenames() {
  while IFS= read -r line; do
    [ -n "$line" ] && basename "$line" .bats
  done
}

assert_affected_includes() {
  local file="$1" expected="$2" result
  result=$(affected_for "$file")
  echo "$result" | basenames | grep -qx "$expected"
}

# ── Script hygiene ───────────────────────────────────────────────────

@test "bats-affected is executable" {
  [ -x "$SCRIPT" ]
}

@test "bats-affected has correct shebang" {
  head -1 "$SCRIPT" | grep -q '#!/bin/bash'
}

@test "bats-affected uses strict mode" {
  grep -q 'set -euo pipefail' "$SCRIPT"
}

@test "--help shows usage and exits 0" {
  run bash "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"bats-affected"* ]]
}

@test "-h shows usage and exits 0" {
  run bash "$SCRIPT" -h
  [ "$status" -eq 0 ]
}

# ── No changes → no output ──────────────────────────────────────────

@test "no changes produces no output" {
  run bash -c "cd '$TEST_REPO' && bash bin/bats-affected"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "clean branch ahead of the base tests its committed changes" {
  local orig
  orig=$(git -C "$TEST_REPO" rev-parse HEAD)
  git -C "$TEST_REPO" update-ref refs/remotes/origin/feat/chezmoi "$orig"
  echo "# change" >> "$TEST_REPO/bin/dotfiles-doctor"
  git -C "$TEST_REPO" commit -qam "fix: doctor" --no-verify
  echo "# change" >> "$TEST_REPO/bin/dotfiles-audit"
  run bash -c "cd '$TEST_REPO' && bash bin/bats-affected"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tests/doctor.bats"* ]]
  [[ "$output" == *"tests/audit.bats"* ]]
}

@test "explicit HEAD still includes untracked files" {
  echo "# new" > "$TEST_REPO/bin/dotfiles-stats"
  git -C "$TEST_REPO" rm -q --cached bin/dotfiles-stats
  run bash -c "cd '$TEST_REPO' && bash bin/bats-affected HEAD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"tests/stats.bats"* ]]
}

@test "deleted test file is not emitted as an affected test" {
  rm "$TEST_REPO/tests/smoke.bats"
  git -C "$TEST_REPO" add tests/smoke.bats

  run bash -c "cd '$TEST_REPO' && bash bin/bats-affected"
  [ "$status" -eq 0 ]
  [[ "$output" != *"tests/smoke.bats"* ]]
}

# ── bin/ → test mapping ─────────────────────────────────────────────

@test "bin/dotfiles change triggers cli.bats" {
  result=$(affected_for "bin/dotfiles")
  echo "$result" | basenames | grep -q "cli"
}

@test "bin/cheat change triggers cli.bats" {
  result=$(affected_for "bin/cheat")
  echo "$result" | basenames | grep -q "cli"
}

@test "bin/dotfiles-doctor change triggers doctor.bats" {
  result=$(affected_for "bin/dotfiles-doctor")
  echo "$result" | basenames | grep -q "doctor"
}

@test "bin/dotfiles-audit change triggers audit.bats" {
  result=$(affected_for "bin/dotfiles-audit")
  echo "$result" | basenames | grep -q "audit"
}

@test "bin/dotfiles-sync change triggers dotfiles-sync.bats" {
  result=$(affected_for "bin/dotfiles-sync")
  echo "$result" | basenames | grep -q "dotfiles-sync"
}

@test "bin/dotfiles-validate change triggers validate.bats" {
  assert_affected_includes "bin/dotfiles-validate" "validate"
}

@test "bin/dotfiles-defaults-preview change triggers defaults-preview.bats" {
  assert_affected_includes "bin/dotfiles-defaults-preview" "defaults-preview"
}

@test "bin/dotfiles-quickstart change triggers quickstart.bats" {
  assert_affected_includes "bin/dotfiles-quickstart" "quickstart"
}

@test "bin/dotfiles-upgrade change triggers dotfiles-upgrade.bats" {
  assert_affected_includes "bin/dotfiles-upgrade" "dotfiles-upgrade"
}

@test "bin/dotfiles-new-module change triggers scaffolding.bats" {
  result=$(affected_for "bin/dotfiles-new-module")
  echo "$result" | basenames | grep -q "scaffolding"
}

@test "bin/dotfiles-new-module change triggers focused dotfiles-new-module.bats" {
  assert_affected_includes "bin/dotfiles-new-module" "dotfiles-new-module"
}

@test "bin/dotfiles-brew-add change triggers scaffolding.bats" {
  result=$(affected_for "bin/dotfiles-brew-add")
  echo "$result" | basenames | grep -q "scaffolding"
}

@test "bin/dotfiles-brew-add change triggers focused dotfiles-brew-add.bats" {
  assert_affected_includes "bin/dotfiles-brew-add" "dotfiles-brew-add"
}

@test "bin/dotfiles-defaults-add change triggers focused dotfiles-defaults-add.bats" {
  assert_affected_includes "bin/dotfiles-defaults-add" "dotfiles-defaults-add"
}

@test "bin/dotfiles-profile change triggers focused dotfiles-profile.bats" {
  assert_affected_includes "bin/dotfiles-profile" "dotfiles-profile"
}

@test "bin/dotfiles-stats change triggers stats.bats" {
  assert_affected_includes "bin/dotfiles-stats" "stats"
}

@test "bin/dotfiles-enterprise change triggers enterprise.bats" {
  result=$(affected_for "bin/dotfiles-enterprise")
  echo "$result" | basenames | grep -q "enterprise"
}

@test "bin/dotfiles-uninstall change triggers uninstall.bats" {
  result=$(affected_for "bin/dotfiles-uninstall")
  echo "$result" | basenames | grep -q "uninstall"
}

@test "bin/cleanup change triggers cleanup.bats" {
  result=$(affected_for "bin/cleanup")
  echo "$result" | basenames | grep -q "cleanup"
}

@test "bin/cached-run change triggers cached-run.bats" {
  result=$(affected_for "bin/cached-run")
  echo "$result" | basenames | grep -q "cached-run"
}

@test "bin/gh change triggers gh-wrapper.bats and smoke.bats" {
  result=$(affected_for "bin/gh")
  echo "$result" | basenames | grep -q "gh-wrapper"
  echo "$result" | basenames | grep -q "gh-wrapper-leak-guard"
  echo "$result" | basenames | grep -q "smoke"
}

@test "bin/git change triggers git-wrapper.bats and smoke.bats" {
  result=$(affected_for "bin/git")
  echo "$result" | basenames | grep -q "git-wrapper"
  echo "$result" | basenames | grep -q "smoke"
}

@test "bin/ changes always include smoke.bats" {
  result=$(affected_for "bin/cleanup")
  echo "$result" | basenames | grep -q "smoke"
}

# ── lib/ → test mapping (transitive) ────────────────────────────────

@test "lib/output.sh change triggers output.bats" {
  result=$(affected_for "lib/output.sh")
  echo "$result" | basenames | grep -q "output"
}

@test "lib/stats.sh change triggers stats.bats" {
  result=$(affected_for "lib/stats.sh")
  echo "$result" | basenames | grep -q "stats"
}

@test "lib/colors.sh change triggers tests for scripts that source it" {
  result=$(affected_for "lib/colors.sh")
  echo "$result" | basenames | grep -q "cleanup"
}

@test "lib/stats.sh change triggers tests for scripts that source it" {
  result=$(affected_for "lib/stats.sh")
  echo "$result" | basenames | grep -q "morning"
}

# ── test file itself ─────────────────────────────────────────────────

@test "changing a test file triggers that test file" {
  result=$(affected_for "tests/cli.bats")
  echo "$result" | basenames | grep -q "cli"
}

@test "update-tooling skill changes trigger its focused contract test" {
  assert_affected_includes "skills/update-tooling/SKILL.md" "update-tooling-skill"
}

@test "tooling-checkup skill changes trigger its focused contract test" {
  assert_affected_includes "skills/tooling-checkup/SKILL.md" "tooling-checkup-skill"
}

@test "Agentfile changes trigger agent artifact and skill contract tests" {
  result=$(affected_for "Agentfile.yaml")
  echo "$result" | basenames | grep -qx "agent-artifact-coverage"
  echo "$result" | basenames | grep -qx "update-tooling-skill"
  echo "$result" | basenames | grep -qx "tooling-checkup-skill"
}

# ── test_helper triggers all ─────────────────────────────────────────

@test "test_helper.bash change triggers all tests" {
  result=$(affected_for "tests/test_helper.bash")
  local count
  count=$(echo "$result" | wc -l | tr -d ' ')
  # Should return all .bats files
  local total
  total=$(ls "$TEST_REPO"/tests/*.bats | wc -l | tr -d ' ')
  [ "$count" -eq "$total" ]
}

# ── modules/, home/, macos, git-hooks ────────────────────────────────

@test "modules/ change triggers doctor.bats, modules.bats and smoke.bats" {
  result=$(affected_for "modules/git/doctor.sh")
  echo "$result" | basenames | grep -q "doctor"
  echo "$result" | basenames | grep -q "modules"
  echo "$result" | basenames | grep -q "smoke"
}

@test "home/ change triggers chezmoi.bats and smoke.bats" {
  result=$(affected_for "home/zshrc")
  echo "$result" | basenames | grep -q "chezmoi"
  echo "$result" | basenames | grep -q "smoke"
}

@test "git-hooks/ change triggers pre-commit.bats" {
  result=$(affected_for "git-hooks/pre-commit")
  echo "$result" | basenames | grep -q "pre-commit"
}

@test "git-hooks/commit-msg change triggers commit-msg.bats" {
  result=$(affected_for "git-hooks/commit-msg")
  echo "$result" | basenames | grep -q "commit-msg"
}

@test "commitlint config changes exercise validation and both hook chains" {
  result=$(affected_for "config/commitlint.cjs")
  for suite in commit-msg commit-msg-chain git-hook-chain; do
    echo "$result" | basenames | grep -qx "$suite"
  done
}

@test "git-hooks/pre-push change triggers pre-push.bats" {
  result=$(affected_for "git-hooks/pre-push")
  echo "$result" | basenames | grep -q "pre-push"
}

@test "a launcher change triggers the two suites that name only the folder" {
  mkdir -p "$TEST_REPO/launchagents/bin"
  assert_affected_includes launchagents/bin/dotfiles-x launchagents
  assert_affected_includes launchagents/bin/dotfiles-x dotfiles-launchagent-drift
}

@test "macos.sh change triggers smoke.bats" {
  result=$(affected_for "macos.sh")
  echo "$result" | basenames | grep -q "smoke"
}

# ── CI helpers, coverage floor, and Makefile gates ──────────────────

@test "brew audit helper change triggers brew-audit.bats" {
  assert_affected_includes ".github/scripts/brew-audit-manifest.sh" "brew-audit"
}

@test "brew audit workflow change triggers brew-audit.bats" {
  assert_affected_includes ".github/workflows/brew-audit.yml" "brew-audit"
}

@test "hook fixture script changes trigger hook-fixture-verdict.bats" {
  assert_affected_includes ".github/scripts/hook-fixture-verdict.sh" "hook-fixture-verdict"
  assert_affected_includes ".github/scripts/hook-status-fixture.sh" "hook-fixture-verdict"
}

@test "coverage helper change triggers coverage.bats" {
  assert_affected_includes ".github/scripts/check-shell-coverage.sh" "coverage"
}

@test "coverage floor change triggers coverage.bats" {
  assert_affected_includes ".shell-coverage-floor" "coverage"
}

@test "coverage workflow change triggers coverage.bats" {
  assert_affected_includes ".github/workflows/ci.yml" "coverage"
}

@test "ci workflow task lint changes trigger tasks-lint.bats" {
  assert_affected_includes ".github/workflows/ci.yml" "tasks-lint"
}

@test "any workflow change triggers the workflow safety tests" {
  assert_affected_includes ".github/workflows/ci.yml" "github-workflows"
  echo '# release workflow' > "$TEST_REPO/.github/workflows/release.yml"
  assert_affected_includes ".github/workflows/release.yml" "github-workflows"
}

@test "release code and push workflow changes select the release gate" {
  assert_affected_includes ".github/scripts/release.py" "release"
  assert_affected_includes ".github/workflows/ci.yml" "release"
  assert_affected_includes ".github/workflows/release.yml" "release"
}

@test "Makefile changes trigger task lint focused tests" {
  assert_affected_includes "Makefile" "tasks-lint"
}

@test "Makefile changes trigger count focused tests" {
  assert_affected_includes "Makefile" "verify-counts"
}

@test "Makefile changes trigger scheduler regression tests" {
  assert_affected_includes "Makefile" "makefile-bats-jobs"
}

@test "README.md changes trigger verify-counts.bats" {
  echo "# readme" > "$TEST_REPO/README.md"
  git -C "$TEST_REPO" add README.md
  assert_affected_includes "README.md" "verify-counts"
}

@test "AGENTS.md changes trigger verify-counts.bats" {
  echo "# agents" > "$TEST_REPO/AGENTS.md"
  git -C "$TEST_REPO" add AGENTS.md
  assert_affected_includes "AGENTS.md" "verify-counts"
}

@test "docs/faq.md changes trigger verify-counts.bats" {
  mkdir -p "$TEST_REPO/docs"
  echo "# faq" > "$TEST_REPO/docs/faq.md"
  git -C "$TEST_REPO" add docs/faq.md
  assert_affected_includes "docs/faq.md" "verify-counts"
}

@test "CONTRIBUTING.md changes trigger verify-counts.bats" {
  echo "# contributing" > "$TEST_REPO/CONTRIBUTING.md"
  git -C "$TEST_REPO" add CONTRIBUTING.md
  assert_affected_includes "CONTRIBUTING.md" "verify-counts"
}

@test "human-blocked-actions doc changes trigger verify-counts.bats" {
  mkdir -p "$TEST_REPO/docs/human-blocked-actions"
  echo "# sample" > "$TEST_REPO/docs/human-blocked-actions/sample.md"
  git -C "$TEST_REPO" add docs/human-blocked-actions/sample.md
  assert_affected_includes "docs/human-blocked-actions/sample.md" "verify-counts"
}

@test "user-story doc changes trigger verify-counts.bats" {
  mkdir -p "$TEST_REPO/docs/user-stories"
  echo "# sample" > "$TEST_REPO/docs/user-stories/sample.md"
  git -C "$TEST_REPO" add docs/user-stories/sample.md
  assert_affected_includes "docs/user-stories/sample.md" "verify-counts"
}

@test "TASKS.md changes trigger verify-counts.bats" {
  echo "# Tasks" > "$TEST_REPO/TASKS.md"
  git -C "$TEST_REPO" add -f TASKS.md
  assert_affected_includes "TASKS.md" "verify-counts"
}

@test "CHANGELOG.md changes trigger verify-counts.bats" {
  echo "# Changelog" > "$TEST_REPO/CHANGELOG.md"
  git -C "$TEST_REPO" add CHANGELOG.md
  assert_affected_includes "CHANGELOG.md" "verify-counts"
}

@test "Agentfile.yaml changes trigger verify-counts.bats" {
  echo "version: 1" > "$TEST_REPO/Agentfile.yaml"
  git -C "$TEST_REPO" add Agentfile.yaml
  assert_affected_includes "Agentfile.yaml" "verify-counts"
}

@test "every verify-counts doc path list entry triggers verify-counts.bats" {
  # One selector run per doc path, in a small repo that holds only
  # verify-counts.bats: a run there costs a fraction of a run in TEST_REPO,
  # because the selector scans every test file for each changed file.
  # shellcheck source=verify-counts-doc-paths.sh
  source "$DOTFILES_DIR/tests/verify-counts-doc-paths.sh"
  local docs_repo="$BATS_TEST_TMPDIR/docs-repo" result
  mkdir -p "$docs_repo/bin" "$docs_repo/tests"
  cp "$TEST_REPO/bin/bats-affected" "$docs_repo/bin/bats-affected"
  cp "$TEST_REPO/tests/verify-counts-doc-paths.sh" "$TEST_REPO/tests/verify-counts.bats" "$docs_repo/tests/"
  git -C "$docs_repo" init -q
  git -C "$docs_repo" add -A
  git -C "$docs_repo" -c user.email=test@test.com -c user.name=Test commit -q --no-verify -m "chore: init"
  for doc in "${VERIFY_COUNTS_DOC_FILES[@]}"; do
    mkdir -p "$(dirname "$docs_repo/$doc")"
    echo "# doc" > "$docs_repo/$doc"
    result=$(cd "$docs_repo" && bash bin/bats-affected)
    [ "$result" = "$docs_repo/tests/verify-counts.bats" ] || {
      echo "missing verify-counts mapping for: $doc (got: $result)"
      return 1
    }
    rm -f "$docs_repo/$doc"
  done
}

@test "Makefile changes trigger coverage focused tests" {
  assert_affected_includes "Makefile" "coverage"
}

@test "make test uses repo-local selector so untracked bats files run" {
  mkdir -p "$TEST_REPO/tmp/fake-bin"
  printf '#!/bin/sh\nexit 0\n' > "$TEST_REPO/tmp/fake-bin/bats-affected"
  chmod +x "$TEST_REPO/tmp/fake-bin/bats-affected"
  cat > "$TEST_REPO/tests/untracked-proof.bats" <<'EOF'
#!/usr/bin/env bats
@test "untracked proof runs" {
  [ -n "${PROOF_FILE:-}" ]
  touch "$PROOF_FILE"
}
EOF
  cat > "$TEST_REPO/Makefile" <<'EOF'
test:
	@affected=$$(./bin/bats-affected); \
	if [ -z "$$affected" ]; then \
	  echo "No affected test files"; \
	else \
	  echo "$$affected" | xargs bats; \
	fi
EOF

  proof_file="$TEST_REPO/tmp/untracked-proof-ran"
  # Start nested Bats through its public launcher, outside the outer run's libexec PATH.
  run env PROOF_FILE="$proof_file" PATH="$TEST_REPO/tmp/fake-bin:${BATS_SAVED_PATH:-$PATH}" make -C "$TEST_REPO" test
  [ "$status" -eq 0 ]
  [ -f "$proof_file" ]
  [[ "$output" != *"No affected test files"* ]]
}

# ── Output is deduped and sorted ─────────────────────────────────────

@test "output has no duplicate lines" {
  result=$(affected_for "bin/cleanup")
  local lines dupes
  lines=$(echo "$result" | wc -l | tr -d ' ')
  dupes=$(echo "$result" | sort | uniq -d | wc -l | tr -d ' ')
  [ "$dupes" -eq 0 ]
}

@test "output is sorted" {
  result=$(affected_for "lib/colors.sh")
  local sorted
  sorted=$(echo "$result" | sort)
  [ "$result" = "$sorted" ]
}

@test "a changed file selects every test that reads it by repo path" {
  # A test that reads "$REPO_ROOT/AGENTS.md" must run when AGENTS.md changes,
  # even with no mapping rule; a fixture that only names TASKS.md must not.
  printf '# agents\n' > "$TEST_REPO/AGENTS.md"
  printf '# tasks\n' > "$TEST_REPO/TASKS.md"
  printf '@test "x" { grep -q agents "$REPO_ROOT/AGENTS.md"; }\n' > "$TEST_REPO/tests/reads-agents.bats"
  printf '@test "y" { printf x > "$TEST_DIR/TASKS.md"; }\n' > "$TEST_REPO/tests/fixture-tasks.bats"
  git -C "$TEST_REPO" add -f AGENTS.md TASKS.md tests/reads-agents.bats tests/fixture-tasks.bats
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: path fixtures"
  assert_affected_includes AGENTS.md reads-agents
  result="$(affected_for TASKS.md | basenames)"
  ! grep -qx fixture-tasks <<<"$result"
}

@test "a changed test fixture selects every test that reads it" {
  mkdir -p "$TEST_REPO/tests/fixtures"
  printf 'stub\n' > "$TEST_REPO/tests/fixtures/mock-tool.sh"
  printf '@test "z" { bash "$BATS_TEST_DIRNAME/fixtures/mock-tool.sh"; }\n' > "$TEST_REPO/tests/uses-fixture.bats"
  git -C "$TEST_REPO" add tests/fixtures/mock-tool.sh tests/uses-fixture.bats
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: fixture"
  assert_affected_includes tests/fixtures/mock-tool.sh uses-fixture
}

@test "tests in subfolders are selected when they read a changed fixture" {
  mkdir -p "$TEST_REPO/tests/plugin" "$TEST_REPO/tests/fixtures/plugin-fixtures"
  printf 'x\n' > "$TEST_REPO/tests/fixtures/plugin-fixtures/p.txt"
  printf '@test "p" { cat "$BATS_TEST_DIRNAME/../fixtures/plugin-fixtures/p.txt"; }\n' > "$TEST_REPO/tests/plugin/reads-plugin-fixture.bats"
  git -C "$TEST_REPO" add tests/plugin tests/fixtures/plugin-fixtures
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: plugin fixture"
  assert_affected_includes tests/fixtures/plugin-fixtures/p.txt reads-plugin-fixture
}

@test "make test-all and test-force also run tests/plugin" {
  local make_fixture="$BATS_TEST_TMPDIR/make-plugin"
  mkdir -p "$make_fixture/tests/plugin"
  cp "$DOTFILES_DIR/Makefile" "$make_fixture/Makefile"
  cp "$DOTFILES_DIR/.tasks-lint-version" "$make_fixture/.tasks-lint-version"
  touch "$make_fixture/tests/doctor.bats" "$make_fixture/tests/plugin/example.bats"
  for target in test-all test-force; do
    run make -C "$make_fixture" -n --no-print-directory "$target"
    [ "$status" -eq 0 ]
    [[ "$output" == *tests/plugin/example.bats* ]]
  done
}

@test "a test that reads a changed file through any repo-root variable is selected" {
  printf 'x\n' > "$TEST_REPO/.chezmoiignore"
  cat > "$TEST_REPO/tests/reads-via-real.bats" <<'BATS'
REAL_DOTFILES="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
@test "r" { grep -q x "$REAL_DOTFILES/.chezmoiignore"; }
BATS
  cat > "$TEST_REPO/tests/reads-via-filename.bats" <<'BATS'
ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
@test "s" { grep -q x "$ROOT/.chezmoiignore"; }
BATS
  cat > "$TEST_REPO/tests/fixture-only.bats" <<'BATS'
@test "f" { printf x > "$TEST_DIR/.chezmoiignore"; }
BATS
  git -C "$TEST_REPO" add -f .chezmoiignore tests/reads-via-real.bats tests/reads-via-filename.bats tests/fixture-only.bats
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: var fixtures"
  result="$(affected_for .chezmoiignore | basenames)"
  grep -qx reads-via-real <<<"$result"
  grep -qx reads-via-filename <<<"$result"
  ! grep -qx fixture-only <<<"$result"
}

@test "a file inside a fixture folder selects tests that read the folder" {
  mkdir -p "$TEST_REPO/tests/fixtures/pkg-fixtures/simple/doctor"
  printf 'x\n' > "$TEST_REPO/tests/fixtures/pkg-fixtures/simple/doctor/check.sh"
  cat > "$TEST_REPO/tests/reads-folder.bats" <<'BATS'
FIX="$DOTFILES_DIR/tests/fixtures/pkg-fixtures/simple"
@test "d" { ls "$FIX"; }
BATS
  git -C "$TEST_REPO" add tests/fixtures/pkg-fixtures tests/reads-folder.bats
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: folder fixture"
  assert_affected_includes tests/fixtures/pkg-fixtures/simple/doctor/check.sh reads-folder
}

@test "a test that reads a file by a plain relative path is selected" {
  mkdir -p "$TEST_REPO/agent-hooks" "$TEST_REPO/launchagents"
  printf 'x\n' > "$TEST_REPO/agent-hooks/guard.sh"
  printf 'HOOK=./agent-hooks/guard.sh\n@test "h" { bash "$HOOK"; }\n' > "$TEST_REPO/tests/reads-relative.bats"
  printf '@test "k" { cat "launchagents/x.plist.tmpl"; }\n' > "$TEST_REPO/tests/reads-bare.bats"
  printf 'x\n' > "$TEST_REPO/launchagents/x.plist.tmpl"
  git -C "$TEST_REPO" add agent-hooks tests/reads-relative.bats tests/reads-bare.bats launchagents/x.plist.tmpl
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: relative fixtures"
  assert_affected_includes agent-hooks/guard.sh reads-relative
  assert_affected_includes launchagents/x.plist.tmpl reads-bare
}

@test "a test that reads a file through a folder variable built from a repo root is selected" {
  mkdir -p "$TEST_REPO/launchagents"
  printf 'x\n' > "$TEST_REPO/launchagents/com.x.plist.tmpl"
  cat > "$TEST_REPO/tests/reads-folder-var.bats" <<'BATS'
REPO_ROOT="$BATS_TEST_DIRNAME/.."
LAUNCHAGENTS="$REPO_ROOT/launchagents"
@test "l" { grep -q x "$LAUNCHAGENTS/com.x.plist.tmpl"; }
BATS
  git -C "$TEST_REPO" add launchagents/com.x.plist.tmpl tests/reads-folder-var.bats
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: folder var"
  assert_affected_includes launchagents/com.x.plist.tmpl reads-folder-var
}

# ── --pairs (make test skips tests whose changed inputs did not change) ──

# Print the pairs as "test-basename<TAB>changed-file".
pairs_now() {
  (cd "$TEST_REPO" && bash bin/bats-affected --pairs) | while IFS=$'\t' read -r t f; do
    printf '%s\t%s\n' "$(basename "$t" .bats)" "$f"
  done
}

@test "--pairs names the changed file behind each affected test" {
  echo "# change" >> "$TEST_REPO/bin/cleanup"
  echo "# change" >> "$TEST_REPO/lib/colors.sh"
  run pairs_now
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qxF "$(printf 'cleanup\tbin/cleanup')"
  printf '%s\n' "$output" | grep -qxF "$(printf 'cleanup\tlib/colors.sh')"
  printf '%s\n' "$output" | grep -qxF "$(printf 'smoke\tbin/cleanup')"
  # smoke runs for the bin change only, not for the lib change.
  ! printf '%s\n' "$output" | grep -qxF "$(printf 'smoke\tlib/colors.sh')"
}

@test "--pairs lists the same tests as the plain output" {
  echo "# change" >> "$TEST_REPO/bin/morning"
  echo "# change" >> "$TEST_REPO/tests/cli.bats"
  echo "# change" >> "$TEST_REPO/modules/git/doctor.sh"
  local plain paired
  plain="$(cd "$TEST_REPO" && bash bin/bats-affected)"
  paired="$(cd "$TEST_REPO" && bash bin/bats-affected --pairs | cut -f1 | LC_ALL=C sort -u)"
  [ -n "$plain" ]
  [ "$(printf '%s\n' "$plain" | LC_ALL=C sort -u)" = "$paired" ]
}

@test "--pairs pairs a run-all file with every test and keeps the other pairs" {
  echo "# change" >> "$TEST_REPO/tests/test_helper.bash"
  echo "# change" >> "$TEST_REPO/bin/cleanup"
  run pairs_now
  [ "$status" -eq 0 ]
  local all
  all="$(find "$TEST_REPO/tests" -name '*.bats' -not -path '*/e2e/*' | wc -l | tr -d ' ')"
  [ "$(printf '%s\n' "$output" | grep -c "$(printf '\ttests/test_helper.bash$')")" -eq "$all" ]
  printf '%s\n' "$output" | grep -qxF "$(printf 'cleanup\tbin/cleanup')"
}

@test "--pairs with no changes prints nothing" {
  run bash -c "cd '$TEST_REPO' && bash bin/bats-affected --pairs"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a fixture path that only ends in a root name (\$TEST_REPO/x) does not select the test" {
  printf 'notes\n' > "$TEST_REPO/notes.md"
  cat > "$TEST_REPO/tests/reads-fixture-repo.bats" <<'BATS'
@test "f" { printf 'x' > "$TEST_REPO/notes.md"; cat "${MY_root}/notes.md"; }
BATS
  cat > "$TEST_REPO/tests/reads-real-root.bats" <<'BATS'
REPO_ROOT="$BATS_TEST_DIRNAME/.."
@test "g" { cat "$REPO_ROOT/notes.md"; }
BATS
  git -C "$TEST_REPO" add notes.md tests/reads-fixture-repo.bats tests/reads-real-root.bats
  git -C "$TEST_REPO" commit -q --no-verify -m "chore: fixture repo var"
  result="$(affected_for notes.md | basenames)"
  printf '%s\n' "$result" | grep -qx reads-real-root
  ! printf '%s\n' "$result" | grep -qx reads-fixture-repo
}


@test "new stories and source workflows select the cross-host acceptance gate" {
  local file
  for file in docs/user-stories/99-fixture.md commands/new-workflow.md skills/new-workflow/SKILL.md Agentfile.yaml; do
    mkdir -p "$(dirname "$TEST_REPO/$file")"
    printf '# fixture\n' > "$TEST_REPO/$file"
    git -C "$TEST_REPO" add "$file"
    assert_affected_includes "$file" user-stories || return 1
  done
}


@test "an added workflow in a previously committed Agentfile directory selects acceptance" {
  mkdir -p "$TEST_REPO/new-commands"
  printf 'commands: [./new-commands]\n' > "$TEST_REPO/Agentfile.yaml"
  git -C "$TEST_REPO" add Agentfile.yaml
  git -C "$TEST_REPO" commit -q --no-verify -m 'test: register command source'
  printf '# New workflow without acceptance\n' > "$TEST_REPO/new-commands/future.md"
  git -C "$TEST_REPO" add new-commands/future.md
  [ "$(git -C "$TEST_REPO" diff --cached --name-only)" = new-commands/future.md ]
  assert_affected_includes new-commands/future.md user-stories
}


@test "a committed individual command source selects acceptance only for that file" {
  mkdir -p "$TEST_REPO/custom"
  printf 'commands: [./custom/selected.md]\n' > "$TEST_REPO/Agentfile.yaml"
  printf '# Initial selected workflow\n' > "$TEST_REPO/custom/selected.md"
  git -C "$TEST_REPO" add Agentfile.yaml custom/selected.md
  git -C "$TEST_REPO" commit -q --no-verify -m 'test: register individual command source'
  printf '# Changed selected workflow\n' > "$TEST_REPO/custom/selected.md"
  assert_affected_includes custom/selected.md user-stories
  git -C "$TEST_REPO" restore custom/selected.md
  printf '# Unselected sibling\n' > "$TEST_REPO/custom/sibling.md"
  git -C "$TEST_REPO" add custom/sibling.md
  run bash "$TEST_REPO/bin/bats-affected"
  [ "$status" -eq 0 ]
  [[ "$output" != *'/user-stories.bats'* ]]
}

@test "custom skillDirectories select future skills after the declaration was committed" {
  mkdir -p "$TEST_REPO/custom-skills/future"
  printf 'skillDirectories: [./custom-skills]\n' > "$TEST_REPO/Agentfile.yaml"
  git -C "$TEST_REPO" add Agentfile.yaml
  git -C "$TEST_REPO" commit -q --no-verify -m 'test: register skill directory'
  printf '# Future skill\n' > "$TEST_REPO/custom-skills/future/SKILL.md"
  git -C "$TEST_REPO" add custom-skills/future/SKILL.md
  [ "$(git -C "$TEST_REPO" diff --cached --name-only)" = custom-skills/future/SKILL.md ]
  assert_affected_includes custom-skills/future/SKILL.md user-stories || return 1
  git -C "$TEST_REPO" add custom-skills/future/SKILL.md
  git -C "$TEST_REPO" commit -q --no-verify -m 'test: add declared skill'
  assert_affected_includes custom-skills/future/SKILL.md user-stories || return 1
  git -C "$TEST_REPO" restore custom-skills/future/SKILL.md
  mkdir -p "$TEST_REPO/unselected/future"
  printf '# Unselected skill\n' > "$TEST_REPO/unselected/future/SKILL.md"
  git -C "$TEST_REPO" add unselected/future/SKILL.md
  run bash "$TEST_REPO/bin/bats-affected"
  [ "$status" -eq 0 ]
  [[ "$output" != *'/user-stories.bats'* ]]
}

@test "custom skillDirectories select owned symlink retargets but exclude external targets" {
  mkdir -p "$TEST_REPO/owned-a/future" "$TEST_REPO/owned-b/future"
  printf '# First skill\n' > "$TEST_REPO/owned-a/future/SKILL.md"
  printf '# Second skill\n' > "$TEST_REPO/owned-b/future/SKILL.md"
  ln -s owned-a "$TEST_REPO/custom-skills"
  printf 'skillDirectories: [./custom-skills]\n' > "$TEST_REPO/Agentfile.yaml"
  git -C "$TEST_REPO" add Agentfile.yaml custom-skills owned-a owned-b
  git -C "$TEST_REPO" commit -q --no-verify -m 'test: register owned skill pointer'
  rm "$TEST_REPO/custom-skills"
  ln -s owned-b "$TEST_REPO/custom-skills"
  git -C "$TEST_REPO" add custom-skills
  [ "$(git -C "$TEST_REPO" diff --cached --name-only)" = custom-skills ]
  run bash "$TEST_REPO/bin/bats-affected"
  [ "$status" -eq 0 ]
  [[ "$output" == *'/user-stories.bats'* ]]
  mkdir -p "$BATS_TEST_TMPDIR/external-skills/future"
  printf '# External owner skill\n' > "$BATS_TEST_TMPDIR/external-skills/future/SKILL.md"
  rm "$TEST_REPO/custom-skills"
  ln -s "$BATS_TEST_TMPDIR/external-skills" "$TEST_REPO/custom-skills"
  git -C "$TEST_REPO" add custom-skills
  run bash "$TEST_REPO/bin/bats-affected"
  [ "$status" -eq 0 ]
  [[ "$output" != *'/user-stories.bats'* ]]
}

@test "inferred names prefer a folder-prefixed test" {
  result="$(BATS_AFFECTED_INFER_NAMES=1 affected_for tools/survey-sample-extras.sh | basenames)"
  [ "$result" = tools-survey-sample-extras-fast ]
}

@test "inferred names shorten a source stem at its last dash" {
  result="$(BATS_AFFECTED_INFER_NAMES=1 affected_for tools/signal-export-revision.sh | basenames)"
  [ "$result" = signal-export-fast ]
}

@test "inferred names include untracked source files" {
  result="$(BATS_AFFECTED_INFER_NAMES=1 affected_for tools/newly-created.sh | basenames)"
  [ "$result" = tools-newly-created ]
}

@test "a literal path can select a test with an unrelated name" {
  result="$(affected_for tools/side-record.sh | basenames)"
  [ "$result" = direct-reference ]
}

@test "a selected missing base fails before producing test pairs" {
  printf '# change\n' >> "$TEST_REPO/tools/side-record.sh"
  BATS_AFFECTED_BASE=missing-fixture-base BATS_AFFECTED_REQUIRE_BASE=1 run "$TEST_REPO/bin/bats-affected" --pairs
  [ "$status" -eq 2 ]
  [ "$output" = "Cannot resolve the selected affected-test base." ]
}

@test "an inferred test and a literal path reference retain the same source pair" {
  printf '# change\n' >> "$TEST_REPO/tools/mixed-export.sh"
  BATS_AFFECTED_INFER_NAMES=1 run pairs_now
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'mixed-path-reference\ttools/mixed-export.sh\ntools-mixed-export-run\ttools/mixed-export.sh')" ]
}

@test "an inferred bin test keeps the generic smoke test" {
  result="$(BATS_AFFECTED_INFER_NAMES=1 affected_for bin/archive-worker | basenames)"
  [ "$result" = "$(printf 'bin-archive-worker-run\nsmoke')" ]
}

@test "default selector output does not add inferred name matches" {
  result="$(affected_for tools/survey-sample-extras.sh | basenames)"
  [ -z "$result" ]
}

@test "a changed file with a Perl timer selects the alarm guard" {
  result="$(affected_for tests/direct-reference.bats | basenames)"
  [ "$result" = direct-reference ]
  printf '# alarm\n' >> "$TEST_REPO/tests/direct-reference.bats"
  result="$(affected_for tests/direct-reference.bats | basenames)"
  [ "$result" = "$(printf 'direct-reference\nperl-alarm')" ]
}
