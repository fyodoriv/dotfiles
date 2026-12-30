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
again.

Run `bash ~/.claude/codeassist/hooks-scripts/lib/ci-watch-fail-fast.sh <id> --repo fyodoriv/dotfiles --timeout 1800`.
The watcher exits on the first failed job. Read `gh run view <id> --log-failed`
and use the same watcher with `--rest` to collect the other failures before
you push a fix. Only if the watcher is missing and the
`background-suite-fail-fast` hook is off, fall back to
`timeout 1800 gh run watch <id> --repo fyodoriv/dotfiles --exit-status`.

Do not start
`gh pr checks <n> --watch` right after a push: GitHub can list only the fast
leak check before the main CI run exists, and the watch then exits green
while `lint` and `test` have not started (seen on 2026-11-22, PR #831).
`gh pr checks <n>` without `--watch` is fine for a one-time look. To prove a bug, push the failing test first (a
red run is the proof), then push the fix. This also retires the task
`speed-up-make-check`: agents no longer run `make check` locally, so its
local-gate speed has no consumer.

Both lint targets include shell scripts in `skills/*/scripts/*.sh`,
`agent-hooks/*.sh`, `scripts/*.sh`, and `tests/fixtures/*.sh`. The local
gate reuses per-file ShellCheck passes.

Both targets require ShellCheck 0.12.0 or newer. The Linux lint job checks
the release archive's SHA-256 before use. Both targets check Bats files
under `tests/` for SC2314 and SC2315 at error severity. Bash can continue
after a failed `! command` and let a later command pass the test. Write
`! command || false` to make the failure stop the test. A final negation
already sets the test status, so the lint allows it.

Both targets then run `scripts/lint-pipefail-grep.sh`. It finds a pipe that
ends in `grep -q`, `-m` or `-L` in `lib/*.sh` and `.chezmoiscripts/*.tmpl`,
where pipefail comes from the caller or the template hides the code from
ShellCheck. Its pattern scan works with any ShellCheck. It also runs SC2337
when the installed ShellCheck has it (0.12.0 and later).

The per-file ShellCheck cache from [PR #257](https://github.com/fyodoriv/dotfiles/pull/257)
met the follow-up target. Across 42 recorded `make lint` calls in the seven
days ending Nov 17, 2026, the daily total averaged 29 seconds. The target
was under 60 seconds. CI uses `make lint-full`. It splits the uncached
script list into about 16 batches and runs up to four ShellCheck processes
at once. A failure in any batch fails the target.

## How CI works in this repo

`ci.yml` runs on Ubuntu for draft and ready PRs, pushes to `feat/chezmoi` and
manual dispatch. A PR runs `make test` with the PR base SHA after checking
that Git can resolve the merge base. This uses `bin/bats-affected --pairs`.
A push or manual run uses `make test-force e2e`, with no file exclusions or
restored passes. Tests that require Apple frameworks, code signing, launchd
or Seatbelt report the reason in Bats. Doctor and macOS-only suites run nightly.

The merged-branch hook tests use GNU `timeout` on Linux. On machines
without it, Python supervises the stub without a separate sleeping process.
The fast-reply case checks that both wrappers close the output pipe promptly.

The Linux test job summary lists up to 20 slowest Bats files, longest first.
The summary excludes `tests/e2e/dotfiles-install-e2e.bats` and
`tests/e2e/stories-e2e.bats`. The `e2e` target runs them directly through Bats.
For parallel full runs, GNU Parallel records each file's elapsed time. Its input
number identifies the file even when results arrive out of order. The
runner times serial files (including `--jobs 1`), individual PR files and the separate `tests/doctor.bats`
process directly. Doctor still runs alone after the other files.

Full runs cache file names and durations in `bats-history.tsv` for scheduling
only. They start the longest measured files first. Without cached history,
they use the [first measured ranking](https://github.com/fyodoriv/dotfiles/actions/runs/52485745756)
in `bats-seed.tsv`. The current Makefile selection always
determines which files run. To measure a branch, dispatch the CI workflow
on that branch and compare both TAP plans and the lint and test job times.

Linux runs the real hook sync from `tests/agentfile.bats` on pushes, manual
runs and PRs that change the Agentfile, its test, the checkout locator or
`ci.yml`. The step installs a pinned Agentbrew checkout outside the repository
and syncs into an isolated test directory. A missing or skipped test fails
the step. The ordinary Bats suite can still skip this integration when it
has no checkout.

The native macOS suite installs Topgrade for `tests/topgrade-config.bats`.
The test writes `16.0.0` to `$XDG_DATA_HOME/topgrade_keep` before each dry run.
With stdin closed, the first run must prompt and fail. The second must succeed
without prompting when `TOPGRADE_SKIP_BRKC_NOTIFY=true`. An empty data directory
would simulate a first install and hide a missing skip flag.

The release script requires lint, test, audit and OSS Readiness on the same
push SHA. It also checks every job of each triggered path-filtered workflow.
A missing job, skipped job, incomplete response or non-green run blocks release.
Keep both job maps in `.github/scripts/release.py` aligned with the workflows.

| Job | Checks |
|-----|--------|
| lint | Ubuntu runner labels and matrices, PR cancellation, ShellCheck, task source, then the repo audit (tracked secrets and environment files) |
| test | Affected or full Bats suite, OpenCode error categories and affected Rust crates |

The repo audit is the last group of `lint` steps (#1386). It runs even after a
lint step fails, so one run reports both. The release gate in
`.github/scripts/release.py` requires the `lint` and `test` jobs.

Path filters select additional Linux jobs for the selector, guard, hook,
app priority and migration inventory. The App Priority Linux workflow tests
and builds the lift-only Rust command. Main CI runs the process-throttling
[guard](../tests/no-process-throttling.bats) on every PR. The nightly macOS suite tests the priority transition
on owned child processes. Runner lint accepts literal `ubuntu-*` labels and
matrix axes with only Ubuntu labels, including explicit include rows.
Unresolved runner expressions fail lint. PRs group by workflow and PR number
and cancel stale runs. Pushes to `feat/chezmoi` share one group with
`cancel-in-progress: false` (#1386): one run goes, one waits, and a newer push
replaces the waiting run. Frequent merges therefore never leave more than one
queued push run, and the running one is never cancelled. Release on need
publishes the tip only, so a replaced run needs no release. Manual runs keep a
unique group.

A PR that changes only `README.md` or top-level `docs/*.md` (not `docs/*/`) is
docs-only, as `.github/scripts/ci-docs-only.sh` decides. Its `test` job still
runs and reports, so no check goes missing. It skips Gitleaks, the affected
Bats selection, the OpenCode categories and the Rust step. The affected-Bats step runs
`tests/docs-links.bats` and `tests/docs-contract.bats` instead. Pushes always
run the full suite.

Migration inventory uses the same path filter for PRs and pushes to
`feat/chezmoi`. The filter names the ledger tool and the sources that the
hand-kept reviews in `tests/fixtures/migration-receipts/` pin. Both inventory
jobs run `scripts/inventory-ledger-refresh.sh` in their own checkout before
the tests, and push nothing. The Linux CI job does the same when
`scripts/rust-affected.sh` selects the migration inventory crate. It builds
the scanner first. Local runs leave the checkout alone.
You do not refresh the ledgers in your PR. The
daily [ledger refresh](../.github/workflows/inventory-ledger-refresh.yml)
updates the committed copy.

A hand-kept pin moves by itself only when the whole source lines of the
program are unchanged and the shell scanner reports a program at exactly the
new place. Else the refresh prints the path and the job fails: review the
program, then edit its `source_object`, `start` and `end`. The cold review
check lists each stale entry in the failing receipt with its source path,
byte range and both Git object IDs.

Because the jobs refresh first, they do not fail for a new file without a
ledger row, a deleted path with no hand-kept pin, a stale generated pin or a
hand edit of a generated ledger. A deleted path with a hand-kept pin fails. To check the committed copy, run
`heavy-run python3 scripts/inventory-ledger.py --check`. It needs `shfmt`
and the release build of `migration-check`.

The lint, test, standalone guard and hook fixture jobs use
`.github/scripts/ubuntu-apt.sh`. It limits APT to the runner's signed
`/etc/apt/sources.list.d/ubuntu.sources` for updates, installs and the GNU
Parallel download. A third-party feed can return 403 without blocking Bats.
If Ubuntu changes the source file or a package goes missing, check the
runner image and package origin before adding a source. Keep signature
checks enabled.

The Linux setup installs pinned Bats, chezmoi, git-cliff and shfmt. It maps
BSD file metadata and date flags to GNU tools. Linux fixtures read the
runner's actual CPU count and memory size for the macOS sysctl keys.
The Ubuntu job clears the runner's XDG config path. Only the cleanup fixture
needs a home outside its `/tmp` allowlist. Other tests rely on normal temporary
paths to exercise privacy and install guards.
Git gets a fallback fixture identity. The guard uses the
pinned parser at its trusted path and verifies native hashes with sha256sum.
The installer test gives interactive zsh a pseudo-terminal and loads the
fixture's startup file without the runner's completion settings. The Linux plist fixture uses
Python plistlib for hook inputs and property lists. The nightly suite uses
Apple plutil. The managed OpenCode trial needs a Darwin binary and Seatbelt,
so Linux runs the diagnostic classifier on every PR and push.

To check a Linux runner change before merge, dispatch
`gh workflow run ci.yml --ref <branch>` and check the test job on that SHA.
The PR job alone only covers affected files. Compare failures with the
[full Ubuntu baseline](https://github.com/fyodoriv/dotfiles/actions/runs/49436230653)
and the [affected baseline](https://github.com/fyodoriv/dotfiles/actions/runs/49453177341).

### Measure PR test queue time

[PR #1184](https://github.com/fyodoriv/dotfiles/pull/1184) moved both PR and
push tests to Ubuntu. The [queue target](https://github.com/fyodoriv/dotfiles/issues/965)
is a median below 600 seconds across 20 distinct PRs. Measure from job creation
to runner start. A queued job can already show a start time, so count only
completed tests that passed or failed.

Run this from the checkout with `gh` and `jq`. It takes one CI test from each
of the 20 newest eligible PR heads among the last 100 PRs. It prints the PR
numbers so you can check the sample in Actions.

```bash
gh pr list --state all --base feat/chezmoi --limit 100 --json number,statusCheckRollup |
  jq -r '[.[] | .number as $pr | first(.statusCheckRollup[] |
    select(.workflowName == "CI" and .name == "test") |
    select(.conclusion == "SUCCESS" or .conclusion == "FAILURE") |
    [$pr, (.detailsUrl | split("/") | last)])][:20][] | @tsv' |
  while read -r pr job; do
    gh api "repos/{owner}/{repo}/actions/jobs/$job" |
      jq -e --arg pr "$pr" 'select(.labels == ["ubuntu-latest"] and .runner_name != "") |
        {pr: $pr, seconds: ((.started_at | fromdateiso8601) - (.created_at | fromdateiso8601))}'
  done |
  jq -cs 'if length != 20 then error("Need 20 completed Ubuntu jobs")
    else sort_by(.seconds) | {prs: map(.pr), median_seconds: ((.[9].seconds + .[10].seconds) / 2)} end'
```

Check the nightly native results for 30 days after the switch. The target
is zero macOS-only regressions on `feat/chezmoi`. If more than two get
through, review the affected paths and native coverage under the
[Linux CI policy](https://github.com/fyodoriv/dotfiles/issues/1183).

### Native checks

`macos.yml` is separate and never required. Run
`gh workflow run macos.yml --ref <branch>` for an early native check.

[PR #1184](https://github.com/fyodoriv/dotfiles/pull/1184) retired the
path-filtered PR smoke script. The nightly `integrations` job runs the
native probe, app priority fixture, Git guard, hook fixture and OpenCode
trial together. Keep these steps unconditional. `tests/github-workflows.bats`
checks their commands and verifies that the runner lint rejects native PR
jobs even behind draft guards. It also checks that PRs trigger on
`ready_for_review`.

Dotfiles shares [five GitHub Free Mac slots](https://docs.github.com/en/actions/reference/limits#job-concurrency-limits-for-github-hosted-runners)
with other repositories. Two repository-wide job groups, `dotfiles-macos-1`
and `dotfiles-macos-2`, each run one job. [`queue: max`](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency)
keeps waiting jobs from replacing each other. The delivery matrix also sets
`max-parallel: 2`. A newer run of the same workflow and ref cancels stale
work. Nightly, Sunday and manual runs of `macos.yml` have separate keys
so coverage cannot cancel the nightly suite (#1022).

All times are UTC. Each scheduled job also supports manual dispatch.
A default manual run of `macos.yml` includes the first four jobs.

| Workflow / job | Trigger | Typical duration | Native check |
|---|---|---|---|
| macos / Native suite | Daily 09:11 | 34m 38s (failed run) | Full Bats, performance, Bash 3.2 plugins and sandboxed install |
| macos / doctor | Daily 09:11 | 35s | Files-only chezmoi deployment, module checks and shell startup |
| macos / integrations | Daily 09:11 | 2m 52s | Process selection, Apple plutil, installed hook and isolated service |
| macos / coverage | Sunday 09:53 | 76m 39s | Traced native suite and coverage floor |
| macos / mise-heal | Manual only | 31s | Disposable LaunchAgent repair |
| brew-audit / audit-manifest | First of month 09:37 | 2m 09s | Homebrew casks and livecheck for the Mac manifest |
| app-priority-fixture / delivery-check | Manual only | 57s arm64, 76s Intel | Mach-O targets and rollback |
| app-priority-fixture / rust-command | Manual only | 16s | Mac-only Rust code and tests |
| app-priority-fixture / native-probe | Manual only | ~16s | Native process selection and timing |
| app-priority-native-probe / native-probe | Manual only | 16s | Native process selection and optional timing |

Durations are sample medians of successful jobs through 2026-12-16 unless
marked. The new nightly jobs have one observation each
([suite](https://github.com/fyodoriv/dotfiles/actions/runs/49702039724),
[mise](https://github.com/fyodoriv/dotfiles/actions/runs/49648025673)).
Coverage uses [the earlier traced job](https://github.com/fyodoriv/dotfiles/actions/runs/43925646342).
The fixture probe estimate uses the standalone probe. The daily 09:17
`inventory-ledger-refresh / refresh` job (also manual, previously 13m 36s
on Mac) now uses Ubuntu and the same verified shfmt as migration inventory.
Ledger writes queue across refs, and releases keep their separate writer group.

To check [#1320](https://github.com/fyodoriv/dotfiles/issues/1320), use
`gh run list -w <workflow>.yml` and `gh run view <id> --json createdAt,jobs`.
Take the newest 20 Mac jobs with executed steps by run creation time.
Subtract run creation from each job start. Compare the median with the
pre-change 596.5 seconds. Count overlapping start-to-finish intervals,
excluding the finish instant. Target under 120 seconds and at most two
simultaneous jobs. If the median exceeds 600 seconds, move all Mac jobs
except the nightly suite to manual dispatch.

Private pattern checks stay on the developer Mac. Native regressions can
surface after a merge, so use manual dispatch when changing Mac integrations.

### Test mise defaults repair on a disposable Mac

Run `gh workflow run macos.yml --ref <branch> -f mise_heal_only=true`
to run only the `mise-heal` job. Use a GitHub-hosted Apple silicon runner.
A temporary home directory alone cannot isolate a login's preferences
and LaunchAgents.

The job verifies the mise 2026.12.2 archive, then loads
`dev.mise.dotfiles-heal` in the runner's GUI login. It changes the test
preference `com.example.miseheal probe` from true to false. Look for
`mise bootstrap status --missing` to exit 0, then 1, then 0. The timer
runs every 20 seconds. The test allows 10 more seconds for scheduling
and checks both the stored value and the agent's exit code.

The job stops the agent before running `mise bootstrap --self-update`
on its temporary binary. Compare both versions in the log. This tests
one boolean key. It leaves the dotfiles defaults job in place and makes
no claim about floating-point preferences or managed Macs.

### Step cache (like nx)

When `rust/` changes, Linux CI also tests and builds the locked
`app-priority` crate through `heavy-run`. The periodic App Priority
LaunchAgent and its apply-time installer were retired; only an explicit
`bin/app-priority-native` run changes priorities.

PRs use `bin/cached-run` with file dependencies and the current commit as
the cache key on a fresh runner. Linux pushes bypass the cache. Only the
macOS job restores `~/.cache/cached-run` across runs.

In per-file mode, `source` and `.` can name libraries with spaces using
single quotes, double quotes or a backslash before the space. The cache
tracks edits to those libraries and their own dependencies. Like ShellCheck,
it treats one leading expansion before a slash as `.`. For example,
`"$D/lib/my rules.sh"` and `"$D"/lib/colors.sh` resolve from both the
working directory and the script directory. This rule also covers positional
and special parameters and backtick substitutions. The scanner follows
sources inside double-quoted command substitutions such as
`v="$(. lib/x.sh; echo ok)"`. The scanner skips other
expanded words. Use `--deps` to list inputs that a command resolves at runtime.

An unfinished quote, a `source-path=` directive or an interrupted scan
prevents reuse for affected files and their callers. Version 2 ignores
passes recorded under the original rules.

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

`tests/perf-gate.bats` runs in the nightly suite: its timer uses a virtual clock
(`tests/helpers/perf-gate-clock`, a stand-in for `Time::HiRes` that
`PERF_GATE_PERL` puts first in `@INC`). A fixture tool "takes" N seconds by
writing N to a file, so no verdict depends on the speed of the runner. One test
runs the real clock with wide margins (a 5 s and a 10 ms ceiling around a 0.3 s
sleep). The nightly `make perf-gate` compares real commands against the
previous commit. It uses the fastest run and the paired median to filter noise.

### Cost, limits, and what stays local

- **Cost: zero.** Standard GitHub-hosted runners are free and unlimited for public repositories, macOS included ([GitHub docs](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)). Never switch a job to a larger runner: those are billed.
- **Runner capacity.** See [Actions limits](https://docs.github.com/en/actions/reference/limits). PRs and pushes consume zero macOS slots. Leave native jobs out of required checks.
- **No secrets.** No workflow reads a secret. A pull request from a fork gets a read-only token.
- **Leak gates stay local.** The private-pattern file lives only on the owner's machine and is never uploaded. A hosted runner cannot run that gate, so the pre-commit hook, the pre-push hook, and `bin/gh` stay the authority ([privacy-gates.md](privacy-gates.md)). No step prints the environment.
- **Actions and cloned code are pinned.** Every `uses:` names a full commit SHA, and only GitHub-owned actions are used. A workflow that runs `git clone` must also check out a full commit SHA. The coverage job uses the Homebrew Bats, not a clone. `tests/github-workflows.bats` enforces all of this. Dependabot proposes the SHA updates.
- **Also armed when Actions is on**: `brew-audit.yml` runs weekly and on the 1st of each month and may open a public issue. [Release on need](../README.md#releases) publishes eligible changes after green push CI. `release.yml` handles manual `v*` tags.
- **Bot commits to `feat/chezmoi`**: `inventory-ledger-refresh.yml` runs daily (and by hand: `gh workflow run inventory-ledger-refresh.yml`). It runs `scripts/inventory-ledger-refresh.sh`, which regenerates the Rust inventory ledgers once. The job commits and pushes only when they change. It refuses to commit any file other than the three generated ledgers and the five hand-kept boundary reviews, and it has no pull request trigger, so fork code never gets its write token. Branch protection is off and Actions cannot open pull requests here, so this is the one exception to the PR-only rule.
- **Local only**: the leak gates above, and anything that needs `sudo` or a login session.
- **Turn it off**: `gh api -X PUT repos/fyodoriv/dotfiles/actions/permissions -F enabled=false`. Tests then run nowhere unless a human sets `DOTFILES_ALLOW_LOCAL_TESTS=1` and runs `make check` by hand.

Organization-specific branch-protection / approval workflows belong in your private overlay (see your overlay's `.github/workflows/`).

On matching PRs, the app-priority fixture runs its isolated mock-action checks on Linux.
The nightly macOS job runs the mock checks and one same-source timing pair.
One pair checks the harness; it is not the 30-pair performance decision.
The same mock-action tests also run on hosted Linux as an early preflight;
an explicit same-source Linux preflight checks the comparison path. Only
hosted macOS supplies the decision timing result.
A manual dispatch with two reviewed full commit IDs runs the 30-pair decision
and enforces the registered ratio and time limits. Review both source trees
before dispatch: the fixture PATH is not an operating-system sandbox.
For the fixture-only batched selector, set `fixture_candidate=true`; the
workflow copies it into a disposable candidate tree, not the installed path.

To check the manual App Priority binary build on arm64 and x86_64, run
`gh workflow run app-priority-fixture.yml -f delivery_check=true -f isolated_toolchain=true`.
The fixture clears `MACOSX_DEPLOYMENT_TARGET` before `ensure` and checks that
the installed binary reports macOS 13.0 as its minimum OS. The pinned build
must report no strip warning and show zero `SO` or `OSO` entries in `xcrun nm -a`.
These entries can point to external debug info even when the executable has
no `__DWARF` segment. To test the guard on a scratch branch, set
`CARGO_PROFILE_RELEASE_DEBUG=1` and `CARGO_PROFILE_RELEASE_STRIP=none`
for the build step. Both architectures should fail the symbol check. With
`isolated_toolchain=false`, the fixture supplies 13.0 to the manual install
because it uses the runner's compiler.

The nightly and manual macOS integrations job runs
`.github/scripts/hook-status-fixture.sh`. The script installs the native shortcut, runs the guard suites, and times the
perf-gate rows. It judges the step check only for `hook-block-dangerous-git`
(the native row must take at most half the shell time). With the shortcut
installed, every other command pays a fixed dispatch cost before the shell
guard runs again. That cost is about +17-22% on the repo-query row (#1020).
The nightly performance gate times affected rows without the shortcut, so it still catches a real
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
coverage floor from `.shell-coverage-floor`. The job runs weekly (Sunday) and by hand, on macOS. It is a weekly job by the pivot of task hosted-coverage-job-time: serial tracing of all 5073 tests took 69 minutes on a free macOS runner (run 43880935397), far over the 20 minute pull request target. The job limit is 150 minutes. The tracing step does not fail on a test that fails only under tracing: the `test` job gates test results and this job gates the floor. Run 43908030125 aggregated in 1m26s with the path cache, and 54 of 5073 tests failed under tracing (most read pinned older commits that the shallow clone lacked). With full history (run 43925646342) coverage passed in 76m38s at 29.26% against a floor of 26.5%, and 13 tests failed under tracing only (the `test` job passed them). The aggregation step caches path resolution per trace path; before that it ran past 20 minutes without finishing. To see the same floor check, run `gh workflow run macos.yml --ref <branch>` and read the `coverage` job. `.shell-coverage-floor` must be a measured ratchet:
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

The audit reads `brew` and `cask` entries from `Brewfile.core`, `Brewfile.full`
and `.chezmoiscripts/run_onchange_brew.sh.tmpl`. It checks shared entries once.
After a single refresh, the workflow checks Homebrew metadata and livecheck
using `brew info --json=v2 --formula/--cask` and `brew livecheck`.

Packages do not need to be installed on the runner. Missing formulae/casks,
disabled entries, deprecated entries, renamed tokens, and upstream livecheck
update signals are reported instead of being skipped. If manifest problems are
found, the workflow creates or updates the `brew-audit` issue with the
actionable entries.

Run the same audit locally when editing the Brew manifest:

```bash
.github/scripts/brew-audit-manifest.sh
BREW_AUDIT_METADATA_TIMEOUT=10 .github/scripts/brew-audit-manifest.sh
BREW_AUDIT_LIVECHECK_TIMEOUT=10 .github/scripts/brew-audit-manifest.sh
BREW_AUDIT_SKIP_LIVECHECK=1 .github/scripts/brew-audit-manifest.sh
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

## Weekly upstream check

At 09:53 UTC on Sunday, Brew Audit gives the latest Homebrew
chezmoi, Topgrade and mise seven minutes in a disposable home.
Both `HOME` and `CFFIXED_USER_HOME` point to the scratch directory.
Empty Safari and TextEdit containers let mise preview sandboxed settings.
Only the mise preview uses the read-only GitHub token to resolve taps.
A separate Linux job has two minutes to report failures. The Mac previews
the mise preset and full chezmoi profile, applies files without lifecycle
scripts in a clean home and tests headless Topgrade. The three checks run
separately. A failed check, install error or timeout creates or updates one
open bot issue with a run link and any available versions.

The issue names each failed formula and its version, or `unknown`.
`dotfiles upgrade` and the weekly upgrade job run `brew pin` for those formulas
before Topgrade. They unpin a formula on the first run after the issue closes,
or after a newer report no longer lists it because its check passed. A run that
names no formula adds a comment, so the holds stay. A pin you made yourself
before the hold stays. If you replace an automatic pin with your own, the
release removes yours too. Without network, nothing changes. Set `DOTFILES_UPSTREAM_HOLDS=0` to skip
this step. A fork sets `DOTFILES_UPSTREAM_REPO=owner/name`.
The render uses system awk. The npm modifier passes its multiline header
through the environment because macOS awk rejects newlines in `-v` values.

Run one probe at a time. Manual runs only log the report. The second
command plants an invalid template and should fail.

```sh
gh workflow run brew-audit.yml -f upstream=current
gh workflow run brew-audit.yml -f upstream=broken
```

## Enabling CI on a fork

### GitHub.com (public)

1. **Fork the repo** on GitHub.com
2. **Enable Actions**: Go to your fork > Settings > Actions > General > Allow all actions
3. **Push a commit** -- the workflow runs automatically

### GitHub Enterprise (GHE)

1. **Fork or import** the repo on your GHE instance
2. **Enable Actions**: Settings > Actions > General > Allow all actions (or restrict to specific actions)
3. **Configure runners**: Use Ubuntu for PRs and pushes. Only the separate native workflow needs macOS runners for the suite and doctor.

---

## Required secrets and environment variables

**None required.** The CI workflow uses no secrets or environment variables beyond what's on the runner. Ubuntu jobs use apt and native jobs use Homebrew.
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
- **Branch protection**: Settings > Branches > Add rule > Require status checks > Select `lint`, `test` and the OSS Readiness leak check. Keep `doctor` and all other native jobs optional.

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

For the separate `macos.yml` workflow only, map native jobs to your macOS runners.

```yaml
# Change this:
runs-on: macos-latest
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
When a stub writes its call log only on invocation (such as `launchctl`),
an absent log means zero calls: check for the missing file before grepping
for unexpected writes, and still fail on read errors or any matching write.
`grep` returns 1 for no match and 2 for a missing or unreadable file, so
`[ "$status" -eq 1 ]` on a missing log fails a zero-call run. See
`assert_no_scheduler_writes` in `tests/git-maintenance.bats` (#1306).

In `tests/telemetry.bats`, use `wait_for_command_lines` before cleanup.
The timed canary releases its held writer after both commands return.
The terminal consent test runs `stats` twice, so it waits for two records.
Unsetting `DOTFILES_TELEMETRY_SPAWN` stops the daily send, but the timing
writer can still create `commands.jsonl` during cleanup. For detached sends,
wait for the expected result and the release of the send lock. Keep cleanup
errors visible.

**`doctor` job fails**: The doctor job runs `chezmoi apply` first, then `dotfiles doctor --report`. Failures usually mean a module check assumes something about the environment that CI runners don't have. The `DOTFILES_CI=1` env var is set so modules can skip CI-incompatible checks.

**Shell startup exceeds 200ms**: The doctor job measures shell startup time. CI runners are slower than local machines. If this fails, check for slow tool inits in `home/zshrc`.

**A `perl -e 'alarm N; exec ...'` timeout hangs under `bats --jobs`**: GNU parallel starts every job with SIGALRM ignored, and `exec` keeps an ignored signal ignored, so the alarm never fires. Reset the handler first: `perl -e '$SIG{ALRM} = "DEFAULT"; alarm N; exec @ARGV'`. `tests/perl-alarm.bats` fails any `perl ... alarm` line in `bin/`, `lib/`, or `tests/` that lacks the reset, and checks that the `bin/morning` and `bin/dotfiles-doctor` wrappers still time out with SIGALRM ignored.
