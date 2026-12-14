# CI Setup Guide for Team Forks

How to enable and configure CI (continuous integration) on your team's fork of this dotfiles repo.

---

## Tests run on CI only (owner decision 2026-11-16)

"Lint local, tests on CI." An agent on a dev Mac runs only `make lint`,
`shellcheck` and `bash -n`. The hook `agent-hooks/block-local-tests.sh`
refuses `bats`, `bin/bats-affected`, `make check`, `make test*` and `make e2e`
inside a dotfiles checkout and tells the agent to push and read CI
([agent-hooks.md](agent-hooks.md#block-local-tests-dotfiles-hook)). Only a
human sets `DOTFILES_ALLOW_LOCAL_TESTS=1` in a terminal to run tests by hand.
The hook runs only in an agent session, so CI is not affected.

The loop for an agent: `make lint`, push the branch, then watch the CI run
by its ID. `gh run list --repo fyodoriv/dotfiles --workflow CI --commit "$(git rev-parse HEAD)"`
gives the ID of the `CI` run for your head commit. `--commit` needs the full
40-character SHA; a short one lists nothing. The `OSS Readiness`
workflow runs too and goes green in seconds, so never take the first run of
the branch. If the list is empty, the run does not exist yet: wait and list
again. Then run
`timeout 1800 gh run watch <id> --repo fyodoriv/dotfiles --exit-status`
and, on red, `gh run view <id> --log-failed`. Do not start
`gh pr checks <n> --watch` right after a push: GitHub can list only the fast
leak check before the main CI run exists, and the watch then exits green
while `lint` and `test` have not started (seen on 2026-11-22, PR #831).
`gh pr checks <n>` without `--watch` is fine for a one-time look. To prove a bug, push the failing test first (a
red run is the proof), then push the fix. This also retires the task
`speed-up-make-check`: agents no longer run `make check` locally, so its
local-gate speed has no consumer.

Both lint targets include shell scripts in `skills/*/scripts/*.sh`,
`agent-hooks/*.sh`, `scripts/*.sh`, and `tests/fixtures/*.sh`. CI runs
some of these, such as `scripts/pr-macos-smoke.sh` (#1042). The local gate reuses per-file ShellCheck passes.

The per-file ShellCheck cache from [PR #257](https://github.com/fyodoriv/dotfiles/pull/257)
met the follow-up target. Across 42 recorded `make lint` calls in the seven
days ending Nov 17, 2026, the daily total averaged 29 seconds. The target
was under 60 seconds. CI still uses `make lint-full`.

## How CI works in this repo

Draft PRs run Linux only. Mark ready to start one macOS job, `CI / test`. It runs the affected gate and smoke-tests changed native integrations. The selector benchmark, standalone Git guard, migration inventory, portable Rust builds, and fixtures run on Ubuntu for PRs. The Linux guard suite supplies the two Apple JSON extraction calls it needs. The macOS smoke checks the actual Apple parser.

On a push to `feat/chezmoi`, each of the nine path-filtered workflows runs only when a changed file matches its PR path list. Nightly and manual runs can exercise their native checks regardless of changed paths. Comparison modes that require two reviewed SHAs still take their inputs through manual dispatch. Use one manual repro run per branch. The Linux lint job runs `ruby scripts/lint-workflow-runners.rb` across all PR workflows and fails if a draft could start a macOS job or a ready PR could start more than one.

The workflow (`.github/workflows/ci.yml`) runs on every pull request to `feat/chezmoi`, on every push to `feat/chezmoi`, nightly, weekly, and by hand (`gh workflow run ci.yml --ref <branch>`; a manual run starts every job):

| Job | Runner | When | What it does |
|-----|--------|------|-------------|
| **lint** | ubuntu-latest | every run | `make lint-full` + `make lint-tasks` -- shellcheck scripts and check the task source (GitHub issues, no `TASKS.md`) |
| **test** | macos-latest | ready PR, push, nightly, manual | Restores the per-file gate cache, installs the tools, writes a chezmoi config (`chezmoi init --promptDefaults`), adds the checkout's `heavy-run` to PATH. A pull request runs the repository-wide Perl alarm guard, the affected native smoke checks, then `make check` (lint, perf gate, the affected tests). A push to `feat/chezmoi`, the nightly run and a manual run run `make test-all` (the full Bats suite) and not `make check`, which the full suite covers. The job does not run on the weekly coverage cron, which traces the full suite already. No test file is skipped. A step prints the test tool versions first |
| **doctor** | macos-latest | push, nightly, manual | `chezmoi init`, `chezmoi apply --exclude=scripts` (files only: lifecycle scripts install packages and change macOS settings, which `tests/e2e` covers in a sandbox), `dotfiles-doctor --report` for the modules a files-only apply can satisfy (security, ssh, workflow, agent-browser, chezmoi, chrome, editor, memory, personal-machine, plugins, shell, sync, upgrade; the others check an installed machine: git identity, gh login, brew tools, LaunchAgents, power settings, and failed 50 checks on the first runner), shell startup benchmark |
| **audit** | ubuntu-latest | every run except the weekly one | `DOTFILES_AUDIT_REPO_ONLY=1 dotfiles-audit`: the repo-content checks (secrets in tracked files, tracked `.env` files). Checks of an installed machine (shims, LaunchAgents, `~/.ssh` rights) are skipped and listed as skipped |
| **coverage** | macos-latest | weekly (Sunday), manual | `bin/dotfiles-coverage` + the full Bats suite under `set -x` tracing, with the shell coverage floor check, as a report artifact |

### What the hosted gate leaves out

- The private-pattern leak gates (see "Cost, limits" below).
- Anything that needs `sudo` or a login session: the lifecycle scripts run in `tests/e2e` only, inside a sandbox.
- A ready pull request runs the affected tests, not the full suite. The full suite runs on every push to `feat/chezmoi` and nightly, so a gap shows within a day.

### Step cache (like nx)

When `rust/` changes, `make check` also tests and builds the locked
app-priority crate through `heavy-run`. The Rust candidate is not installed
or active until its behavior, resource and delivery gates pass.

`bin/cached-run` records each test or lint file that passed, keyed on its content and on every file it reads. A later run skips a file whose inputs did not change. Lint files, the bash 3.2 plugin suites and the install e2e gain most. The key of a test file also holds the commit, so a test is skipped only when the same commit runs again (a re-run of a job). On a new pull request commit the lint entries are reused and the affected tests run. The `test` job keeps that record between runs with `actions/cache` (`~/.cache/cached-run`). A cache entry cannot be changed, so each run saves a new entry and restores the newest one. A pull request can read the entries of `feat/chezmoi` and its own; it cannot write to the entries of `feat/chezmoi`. The summary line shows the effect: `cached-run: N files: M unchanged (passed before), K checked`. To run everything, delete the entries: `gh cache delete --all`.

### Homebrew download cache (removed 2026-11-16)

#722 added a per-job `actions/cache` of `~/Library/Caches/Homebrew` to the
macOS jobs. Its pre-registered pivot (task `ci-homebrew-cache-decision`): keep
it only if the median warm "Install dependencies" step of the `test` job is
17 s or less (10 s under the 27 s pre-cache median). Five warm runs measured
19, 28, 32, 33 and 38 s (runs 43960078481, 43960297055, 43945434513,
43941323950, 43943199905): median 32 s, slower than without the cache. Bottles
are still poured, so the download the cache saves is a small part of the step,
and the restore and save cost about as much. The cache steps were removed.
In the same window (2026-11-16, 12 `ci.yml` runs) 5 runs were cancelled, all
by the concurrency group when a newer push to the same pull request arrived;
0 were cancelled for lack of a macOS runner. The plugin template's CI
(`data/plugin-template`) keeps its download cache: it runs on company runners
with no numbers yet.
The `cached-run` cache above is unchanged.

### Hosted timing and the perf gate

`tests/perf-gate.bats` runs on every hosted run: its timer uses a virtual clock
(`tests/helpers/perf-gate-clock`, a stand-in for `Time::HiRes` that
`PERF_GATE_PERL` puts first in `@INC`). A fixture tool "takes" N seconds by
writing N to a file, so no verdict depends on the speed of the runner. One test
runs the real clock with wide margins (a 5 s and a 10 ms ceiling around a 0.3 s
sleep). The real `make perf-gate` step of `make check` times real commands on
the hosted runner: it passed on the hosted runner in every green run of this branch, so the gate stays on and the hosted skip of `tests/perf-gate.bats` is gone. Its rule (fastest run and paired median both over the limit) filters runner load noise.

### Cost, limits, and what stays local

- **Cost: zero.** Standard GitHub-hosted runners are free and unlimited for public repositories, macOS included ([GitHub docs](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)). Never switch a job to a larger runner: those are billed.
- **Limits on the free plan** ([GitHub docs](https://docs.github.com/en/actions/reference/limits)): 20 jobs at a time, of which 5 on macOS; 6 hours per job; 10 GB of cache per repository. In ci.yml, a ready pull request uses one macOS job (`test`); a push to `feat/chezmoi` or a manual run adds `doctor`; the weekly run adds `coverage`. A push that changes only ordinary documentation uses two macOS jobs across the repository, `test` and `doctor`. A push that matches a deferred workflow’s paths adds its macOS job. Ready PRs can each occupy one of the five account slots. **Runner capacity:** macOS runners are scarce at times. On 2026-11-16 three macOS jobs lost to "not acquired by Runner of type hosted" (a cancel or a failure after the queue wait, with no steps run). That is no result, not a pass or a regression: read the job annotation (`gh api repos/fyodoriv/dotfiles/check-runs/<job-id>/annotations`) and rerun it with `gh run rerun <run-id> --failed`. For that reason `audit` runs on ubuntu-latest: it reads only tracked files (secret and `.env` checks), so it needs no macOS. `test`, `doctor` and `coverage` need macOS. Each PR-triggered workflow groups runs by workflow and PR number. A new push cancels older work for that PR. Other events use the Git ref, so a newer push, schedule, or manual run can supersede an older run of that workflow on the same ref. `ci.yml` is the exception, because it has two crons: each cron has its own group, and only a pull request cancels a run in progress. So the nightly run, the weekly coverage run and a push run never cancel each other. A second push run waits for the first; a third replaces the waiting one. `scripts/lint-workflow-runners.rb` requires this form for every PR workflow with more than one cron (#1022). Hosted Bats tests in `tests/github-workflows.bats` run the linter on one- and two-cron fixtures. For each count they check the accepted group and the diagnostic for the rejected group.
- **No secrets.** No workflow reads a secret. A pull request from a fork gets a read-only token.
- **Leak gates stay local.** The private-pattern file lives only on the owner's machine and is never uploaded. A hosted runner cannot run that gate, so the pre-commit hook, the pre-push hook, and `bin/gh` stay the authority ([privacy-gates.md](privacy-gates.md)). No step prints the environment.
- **Actions and cloned code are pinned.** Every `uses:` names a full commit SHA, and only GitHub-owned actions are used. A workflow that runs `git clone` must also check out a full commit SHA. The coverage job uses the Homebrew Bats, not a clone. `tests/github-workflows.bats` enforces all of this. Dependabot proposes the SHA updates.
- **Also armed when Actions is on**: `brew-audit.yml` runs on the 1st of each month and may open a public issue. [Release on need](../README.md#releases) publishes eligible changes after green push CI. `release.yml` handles manual `v*` tags.
- **Bot commits to `feat/chezmoi`**: `inventory-ledger-refresh.yml` runs daily (and by hand: `gh workflow run inventory-ledger-refresh.yml`). It runs `scripts/inventory-ledger-refresh.sh`, which regenerates the Rust inventory ledgers and commits them until `--check` passes; the job pushes only when they changed. It refuses to commit any file other than the three generated ledgers (`rust/migration-inventory/inventory.tsv`, `observations.tsv`, and `reviews/rust-embedded-discovery-review.json`), and it has no pull request trigger, so fork code never gets its write token. New Rust port work is frozen (#987); existing binaries and this inventory check keep working. Branch protection is off and Actions cannot open pull requests here, so this is the one exception to the PR-only rule.
- **Local only**: the leak gates above, and anything that needs `sudo` or a login session.
- **Turn it off**: `gh api -X PUT repos/fyodoriv/dotfiles/actions/permissions -F enabled=false`. Tests then run nowhere unless a human sets `DOTFILES_ALLOW_LOCAL_TESTS=1` and runs `make check` by hand.

Organization-specific branch-protection / approval workflows belong in your private overlay (see your overlay's `.github/workflows/`).

On matching PRs, the app-priority fixture runs its isolated mock-action checks on Linux.
For ready PRs, `CI / test` runs one same-source timing pair on macOS when the app-priority smoke paths change.
On matching default-branch pushes and nightly runs, the fixture runs both checks on macOS.
One pair checks the harness; it is not the 30-pair performance decision.
The same mock-action tests also run on hosted Linux as an early preflight;
an explicit same-source Linux preflight checks the comparison path. Only
hosted macOS supplies the decision timing result.
A manual dispatch with two reviewed full commit IDs runs the 30-pair decision
and enforces the registered ratio and time limits. Review both source trees
before dispatch: the fixture PATH is not an operating-system sandbox.
For the fixture-only batched selector, set `fixture_candidate=true`; the
workflow copies it into a disposable candidate tree, not the installed path.

The native hook fixture (`hook-status-fixture.yml`) runs
`.github/scripts/hook-status-fixture.sh` on hosted macOS for matching pushes, nightly,
and manual runs. A ready PR that touches `rust/hook-status/**` runs the same
script in the `CI / test` macOS smoke, so the check runs before merge. The
script installs the native shortcut, runs the guard suites, and times the
perf-gate rows. It judges the step check only for `hook-block-dangerous-git`
(the native row must take at most half the shell time). With the shortcut
installed, every other command pays a fixed dispatch cost before the shell
guard runs again. That cost is about +17-22% on the repo-query row (#1020).
`make check` times every row without the shortcut, so it still catches a real
slowdown. Ceilings, setup errors, and other gate problems still fail the fixture.
The verdict lives in `.github/scripts/hook-fixture-verdict.sh <report.json>`
(exit 0 pass, 1 fail with each reason on stderr, 2 unreadable report). It needs
only jq, so `tests/hook-fixture-verdict.bats` pins every verdict path. The
fixture workflow runs that file in its Linux PR job, before the build. The native row needs a measured ratio: a row with no base
(`ratio: null`) fails, and so does a skipped gate run or a missing row (#1030).
The owned benchmark (`scripts/hook-status-owned-benchmark.py`) runs its base
with `DOTFILES_NATIVE_GUARD_BYPASS=1`. The default-branch guard also dispatches
to the shortcut, so without that switch it would compare native with native.
Every base sample (parity, timing, and both memory baselines) runs the
default-branch guard copy; one `is_base` test picks both the file and the
switch (#1029).

The bats suite includes `tests/docs-links.bats`, which validates local Markdown
links in `README.md` and `docs/*.md` so onboarding links fail fast in CI.

### Shell coverage harness

The coverage job runs bats through `bin/dotfiles-coverage`, which writes
`coverage/bats/coverage.json` (kcov-compatible shape) and enforces the shell
coverage floor from `.shell-coverage-floor`. The job runs weekly (Sunday) and by hand, on macOS. It is a weekly job by the pivot of task hosted-coverage-job-time: serial tracing of all 5073 tests took 69 minutes on a free macOS runner (run 43880935397), far over the 20 minute pull request target. The job limit is 150 minutes. The tracing step does not fail on a test that fails only under tracing: the `test` job gates test results and this job gates the floor. Run 43908030125 aggregated in 1m26s with the path cache, and 54 of 5073 tests failed under tracing (most read pinned older commits that the shallow clone lacked). With full history (run 43925646342) coverage passed in 76m38s at 29.26% against a floor of 26.5%, and 13 tests failed under tracing only (the `test` job passed them). The aggregation step caches path resolution per trace path; before that it ran past 20 minutes without finishing. To see the same floor check, run `gh workflow run ci.yml --ref <branch>` and read the `coverage` job. `.shell-coverage-floor` must be a measured ratchet:
set it from the current full `make coverage` percentage with up to a 1.0 point
buffer for runner noise, then raise it only after adding tests that keep CI
green at the new threshold.

**Why not kcov?** Earlier revisions of this repo used `kcov` for coverage,
but kcov 43 fails on macOS Tahoe (26.x) and any later macOS where SIP
restricts `DYLD_INSERT_LIBRARIES`: kcov can't follow the `bash CMD`
subprocesses that bats spawns for `run bash "$CMD"` patterns, so
`coverage/bats/coverage.json` ends up with `"files": []`. Every local
`make coverage` reported 0% regardless of which tests ran, blocking any
agent that tried to raise the floor. The full reproduction + kcov flag
matrix is documented in `git log --grep='shell coverage'`.

The replacement (`bin/dotfiles-coverage` + `lib/coverage-trap.sh` +
`lib/coverage-report.py`) uses bash's built-in `set -x` instrumentation
through `BASH_ENV`. Bash subprocesses with `BASH_XTRACEFD` support source the
trap helper on startup, open an append-only fd to a per-PID trace file, and
write a `COV@<file>@<lineno>@<command>` marker for every executed line. The
harness then walks the trace files, filters paths under `bin/`, `lib/`,
and `modules/`, and emits a kcov-compatible JSON report so
`.github/scripts/check-shell-coverage.sh` keeps working unchanged. macOS's legacy `/bin/bash` 3.2 does not support `BASH_XTRACEFD`, so
those subprocesses are left uninstrumented instead of leaking xtrace into
stderr and corrupting output-sensitive tests. The same `.shell-coverage-floor`
is enforced locally and in CI; set it from the lower full-suite baseline if
local and runner percentages differ.

**Ratchet policy.** Treat the floor as a one-way ratchet:

1. Run `make coverage` locally and read the reported percentage.
2. Set `.shell-coverage-floor` to a value at most 1.0 percentage point below
   the observed baseline so transient runner noise doesn't flap CI. Do not
   commit a placeholder value.
3. When new tests land that lift the percentage by >= 2 points, raise the
   floor in the same PR — the goal is to never let it slip back.
4. Never raise the floor in a PR that doesn't add or strengthen tests; the
   floor should track *measured* coverage, not aspiration.

### Monthly Homebrew audit

The separate `.github/workflows/brew-audit.yml` workflow runs on the first day
of each month and can be triggered manually:

```bash
gh workflow run brew-audit.yml
gh run list --workflow brew-audit.yml --limit 1
```

The audit parses every `brew` and `cask` entry from
`.chezmoiscripts/run_onchange_brew.sh.tmpl`, refreshes Homebrew metadata once in
the workflow setup, and checks Homebrew metadata and livecheck via
`brew info --json=v2 --formula/--cask`.

Packages do not need to be installed on the runner. Missing formulae/casks,
disabled entries, deprecated entries, renamed tokens, and upstream livecheck
update signals are reported instead of being skipped. If manifest problems are
found, the workflow creates or updates the `brew-audit` issue with the
actionable entries.

Run the same audit locally when editing the Brew manifest:

```bash
.github/scripts/brew-audit-manifest.sh .chezmoiscripts/run_onchange_brew.sh.tmpl
BREW_AUDIT_METADATA_TIMEOUT=10 .github/scripts/brew-audit-manifest.sh .chezmoiscripts/run_onchange_brew.sh.tmpl
BREW_AUDIT_LIVECHECK_TIMEOUT=10 .github/scripts/brew-audit-manifest.sh .chezmoiscripts/run_onchange_brew.sh.tmpl
BREW_AUDIT_SKIP_LIVECHECK=1 .github/scripts/brew-audit-manifest.sh .chezmoiscripts/run_onchange_brew.sh.tmpl
```

Each `brew info` metadata lookup is bounded by
`BREW_AUDIT_METADATA_TIMEOUT` seconds (default: 20) and runs with
`HOMEBREW_NO_AUTO_UPDATE=1`, so Homebrew cannot unexpectedly auto-update once
the per-entry audit starts. Metadata timeouts are reported against the affected
formula or cask without blocking the rest of the manifest.

Each `brew livecheck` call is bounded by `BREW_AUDIT_LIVECHECK_TIMEOUT`
seconds (default: 20) and also runs with `HOMEBREW_NO_AUTO_UPDATE=1`. A
livecheck timeout is reported against the affected formula or cask without
suppressing missing, disabled, deprecated, or renamed metadata findings from
the same run. Use `BREW_AUDIT_SKIP_LIVECHECK=1` for a metadata-only audit when
VPN or Homebrew network issues make livecheck unreliable, then retry the full
audit when the network is healthy.

### tasks-lint pin freshness

The `lint` job also runs `make lint-tasks-freshness`, which compares the
pinned `@tasks-md/lint` version in `.tasks-lint-version` with the latest
release published to npm. The audit is intentionally **advisory**:
`continue-on-error: true` lets it warn without breaking CI, and the script
itself returns 0 even when the pin is behind so commit hooks stay
unblocked on offline machines.

Run it locally before bumping the pin:

```bash
make lint-tasks-freshness
```

Possible outcomes:

- `✓ tasks-lint pin X.Y.Z is current` — nothing to do
- `⚠ tasks-lint pin X.Y.Z is behind registry latest A.B.C` — update with the
  printed remediation (`echo A.B.C > .tasks-lint-version` + `make lint-tasks`)
- `↷ tasks-lint freshness check skipped: …` — registry, curl, or jq was
  unavailable; rerun later

The script reads from environment-variable stubs in tests
(`TASKS_LINT_LATEST` / `TASKS_LINT_LATEST_FAIL`) so the audit can be
verified without the network — see `tests/tasks-lint.bats`.

---

## Enabling CI on a fork

### GitHub.com (public)

1. **Fork the repo** on GitHub.com
2. **Enable Actions**: Go to your fork > Settings > Actions > General > Allow all actions
3. **Push a commit** -- the workflow runs automatically

### GitHub Enterprise (GHE)

1. **Fork or import** the repo on your GHE instance
2. **Enable Actions**: Settings > Actions > General > Allow all actions (or restrict to specific actions)
3. **Configure runners**: GHE needs self-hosted macOS runners for the `test` and `doctor` jobs. If your org doesn't have macOS runners, change the `runs-on` to your available runner labels.

---

## Required secrets and environment variables

**None required.** The CI workflow uses no secrets or environment variables beyond what's on the runner. All dependencies are installed via `brew install` during the workflow.
The macOS test job installs ripgrep for the isolated configuration canary.

If you add team-specific secrets (e.g., for enterprise tool testing), add them in Settings > Secrets and variables > Actions.

---

## Adding team-specific validation

Add new jobs or steps to the workflow for your team's needs:

```yaml
  # Example: check that no team-specific secrets are committed
  secrets-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Scan for secrets
        run: ./bin/dotfiles-audit
```

Common additions:
- **Custom doctor modules**: The `doctor` job already runs all modules. Add your module to `modules/<name>/doctor.sh` and it's automatically included.
- **Additional linters**: Add a step to the `lint` job (e.g., `shfmt -d` for format checking).
- **Branch protection**: Settings > Branches > Add rule > Require status checks > Select `lint`, `test`, `doctor`.

---

## GHE Actions vs github.com differences

| Feature | github.com | GHE |
|---------|-----------|-----|
| macOS runners | `macos-14`, `macos-15` available | Need self-hosted macOS runners |
| `actions/checkout@v4` | Works out of the box | May need to mirror actions to your GHE |
| Org-specific approval actions | Not available on public GitHub | Available per your overlay's workflows |
| Runner brew cache | Pre-installed (fast) | Depends on runner setup |
| Concurrency | GitHub-hosted limits apply | Depends on runner pool |

### Adapting runner labels for GHE

If your GHE has custom runner labels:

```yaml
# Change this:
runs-on: macos-14
# To your label:
runs-on: [self-hosted, macOS]
```

---

## Troubleshooting CI failures

**`lint` job fails**: Run `make lint` for shellcheck errors and `make lint-tasks` for task-source errors (for example a `TASKS.md` that came back). Fix and push.

**`test` job fails**: Read the log first: `gh run view <id> --log-failed`. Compare the "Show test tool versions" step with what the test expects. A test that reads the owner's `~/.config`, or that writes into the real `HOME`, fails only on the runner. A human who must reproduce it by hand sets `DOTFILES_ALLOW_LOCAL_TESTS=1` in a terminal and runs the failing files with an empty config folder (`XDG_CONFIG_HOME=$(mktemp -d) bats <files>`).

**A bats test fails only sometimes**: Walk this ladder before you change code.
1. Isolate: does it fail alone (`bats --filter '<name>' <file>`) on the runner? If yes, it is a real bug, not a flake.
2. Serial: does it fail only under `bats --jobs`? Look for shared temp paths, ports, or fixtures; give each test its own `BATS_TEST_TMPDIR` path.
3. Load: does it fail only on slow runners? Raise in-test deadlines to 30 s or more, and replace real tools with fakes that answer at once (a fake backend must answer `--version`).
Count calls with a counter file in the fixture, not with timing; startup probes and preflight calls can bump the counter too, so assert on the calls you mean.

**`doctor` job fails**: The doctor job runs `chezmoi apply` first, then `dotfiles doctor --report`. Failures usually mean a module check assumes something about the environment that CI runners don't have. The `DOTFILES_CI=1` env var is set so modules can skip CI-incompatible checks.

**Shell startup exceeds 200ms**: The doctor job measures shell startup time. CI runners are slower than local machines. If this fails, check for slow tool inits in `home/zshrc`.

**A `perl -e 'alarm N; exec ...'` timeout hangs under `bats --jobs`**: GNU parallel starts every job with SIGALRM ignored, and `exec` keeps an ignored signal ignored, so the alarm never fires. Reset the handler first: `perl -e '$SIG{ALRM} = "DEFAULT"; alarm N; exec @ARGV'`. `tests/perl-alarm.bats` fails any `perl ... alarm` line in `bin/`, `lib/`, or `tests/` that lacks the reset, and checks that the `bin/morning` and `bin/dotfiles-doctor` wrappers still time out with SIGALRM ignored.
