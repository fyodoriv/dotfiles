---
schema: vision-v1
version: 1
last_reviewed: 2026-12-22
goals:
  - id: G1
    name: Self-healing > documented manual steps
    description: Every recurring issue becomes a doctor check; docs without an automated check are P2/P3 tasks.
  - id: G2
    name: Agent config is agentbrew's job, not dotfiles'
    description: dotfiles owns shell, git hooks, doctor, Agentfile.yaml. agentbrew owns ~/.claude/, etc.
  - id: G3
    name: Zero-leak public repo
    description: No @company.example identifier, no secret, no organization reference outside the configured private-reference gate ever reaches github.com/fyodoriv/dotfiles.
  - id: G4
    name: Forkable for any org via overlay
    description: A signed, pinned company plugin (docs/plugins.md) lets a company layer its checks, packages, and settings without forking the core repo.
  - id: G5
    name: Scored safety limits for coding agents
    description: The git guard's wrong decisions on an owner-labelled command set are counted and published. The floor comes first.
non_goals:
  - id: NG1
    name: Not a generic dotfiles framework
    description: macOS + chezmoi + the author's stack only. Linux / fish / nu are forks' problems.
  - id: NG2
    name: Not a secrets manager
    description: Secrets live in op (1Password CLI) and age. dotfiles fetches; never stores.
  - id: NG3
    name: No AI features
    description: dotfiles sets up and limits coding agents. It adds no AI feature of its own.
---

# Vision

> **Self-healing macOS developer dotfiles with a no-leak privacy contract.** Powered by [chezmoi](https://chezmoi.io); shell startup under 200ms; automated tests; per-module doctor checks.

## Problem

A Mac drifts. Settings change by hand, tools update, LaunchAgents die, and
config files get edited in place. Setting up a new Mac takes hours of copied
commands, and the result is never quite the same as the old one. Most dotfile
managers copy files and stop there. They do not notice that the machine is
unhealthy, and they do not fix it.

dotfiles gets a new or drifted Mac to the correct state with the fewest human
steps, and keeps it there with doctor checks that find and fix drift.

## Who it's for

**Primary user: any macOS developer who wants their config to be reproducible and to heal itself.** Clone the repo, run `chezmoi init --source ~/apps/dotfiles --apply`, run `dotfiles doctor --fix`, and you have a fully-configured Mac — Homebrew + casks + tap, macOS defaults across Finder/Spotlight/keyboard, shell with starship + atuin + zoxide + fnm + uv, terminal (Ghostty), git, SSH, launch agents, AI agent tooling, and 21 self-healing module check sets that auto-detect and offer to fix drift.

**Secondary user: any team that wants to fork these dotfiles for their company.** The privacy-and-secrets architecture (see `SECURITY.md`) cleanly separates public-safe content from organization-internal content. A signed, pinned company plugin ([`docs/plugins.md`](docs/plugins.md)) lets an org layer its own checks, packages, and settings without forking the core repo. The forking guide is in [`docs/forking-guide.md`](docs/forking-guide.md).

## Strategy: the floor first, then scored agent limits

Decision, 2026-12-22. People can only trust a coding agent's limits when they
are measured. dotfiles adds no AI features.

**The floor, always first.** State on 2026-12-22, on the owner's Mac.
`dotfiles metrics --table` prints rows 1 to 3.

| Must hold | Kind | Check | Today |
|---|---|---|---|
| Shell starts in under 200 ms | watched | [shell startup row](docs/metrics.md#metrics) | No: 240 ms on a loaded Mac, idle not measured ([#1462](https://github.com/fyodoriv/dotfiles/issues/1462)) |
| At least 95% of the last 30 doctor runs have no failure, by 2027-03-31 | watched | [doctor row](docs/metrics.md#metrics) | No: 13% ([#1458](https://github.com/fyodoriv/dotfiles/issues/1458), [#1459](https://github.com/fyodoriv/dotfiles/issues/1459), [#1460](https://github.com/fyodoriv/dotfiles/issues/1460), [#1461](https://github.com/fyodoriv/dotfiles/issues/1461), [#1432](https://github.com/fyodoriv/dotfiles/issues/1432)) |
| One typed command sets up a fresh Mac | watched | [fresh Mac row](docs/metrics.md#metrics) | Yes: 1. Real installs are not counted yet ([#894](https://github.com/fyodoriv/dotfiles/issues/894)) |
| No leak: 0 private matches and no open P0 or P1 leak-gate bug | blocks | private-reference row and `gh issue list --label priority/P1` | 0 matches. [#1452](https://github.com/fyodoriv/dotfiles/issues/1452) is open. [#1453](https://github.com/fyodoriv/dotfiles/issues/1453) and [#1457](https://github.com/fyodoriv/dotfiles/issues/1457) are closed. |
| The default branch is green | blocks | `gh run list -w ci.yml -b feat/chezmoi -e push -L 5` | Yes: last 5 runs passed |

Only the rows marked `blocks`, and anything broken that a user meets today,
hold the track; tasks for `watched` rows come first in the queue but do not
hold it.

**The AI quality track, next in line.** Prove that the git guard stops
dangerous commands and lets safe ones pass
([#1455](https://github.com/fyodoriv/dotfiles/issues/1455)). When nothing
holds it, this track comes before every other improvement.

- Number: wrong decisions out of 100, on a command set that the owner labels (half to block, half to allow).
- Baseline: not measured. Target: at most 1 wrong by 2027-05-31.
- Stop: under 3 wrong at baseline means publish the number and change nothing. Over 5 wrong after one round of fixes means stop adding word patterns and compare a parser-based upstream guard.
- A missed dangerous command is published only after it is fixed.

**What stops.** Work that serves neither the floor nor the track waits at P3:
new Orca integration, mise preparation, and growth of the local agent loop.
Kill criteria and their dates do not change. [#1463](https://github.com/fyodoriv/dotfiles/issues/1463) answers the
`dotfiles apply` rule; the mise and consolidation tasks do not move its number.

## Strategy: self-healing > documented manual steps

The repo's bet is that **documentation rots; check scripts don't.** Every "you should configure X this way" instruction either becomes a `modules/<name>/doctor.sh` check (which auto-detects drift and offers to fix) or it gets deleted. The doctor checks in `modules/*/doctor.sh` are the source of truth; the docs explain why each check exists (`make count` and `dotfiles doctor --list` show the live set).

Three derived rules:

1. **Every recurring issue earns a doctor check.** If you fixed it manually once, the next person should never have to — wire the detection + fix into a module's `doctor.sh`.
2. **No documented "you should" lines.** If a doc says "you should set X" without an automated check, that's a doctor-check task in [GitHub issues](https://github.com/fyodoriv/dotfiles/issues?q=is%3Aissue+is%3Aopen+label%3Atasks.md) (P2 or P3 depending on impact).
3. **README drift is a bug.** Every behavior change updates the README in the same commit. The README is the front door; if it's wrong, contributors solve the wrong problem.

## Strategy: agent config is agentbrew's job, not dotfiles'

dotfiles owns the **shell environment, git hooks, doctor checks, and the `Agentfile.yaml` manifest** that tells `agentbrew` what MCP servers / skills / rules the machine should have. dotfiles does NOT own the deployed config under `~/.claude/`, `~/.config/devin/`, etc. — those are agentbrew-managed. The split keeps each repo's blast radius small. Detail in [`AGENTS.md` § "Agentfile Lifecycle"](AGENTS.md#agentfile-lifecycle) and [`docs/agentbrew-setup.md`](docs/agentbrew-setup.md).

## Strategy: zero-leak public repo

`github.com/fyodoriv/dotfiles` is the only canonical home. Nothing rewrites history. The repo has a **strict no-leak contract**: no `@company.example` email, no configured private identifier outside the configured private-reference gate, no hardcoded secret ever reaches github.com. The contract is enforced by `git-hooks/pre-commit` (secret + identifier + private committer email scan), `git-hooks/pre-push` (blocks private author and committer emails on pushes to github.com), and `bats tests/no-internal-refs.bats` + `oss-readiness-lib.bats`. The private patterns come from the org overlay. Full design in [`SECURITY.md`](SECURITY.md).

Every machine uses the same flow: feature branch, `git push origin <branch>`, PR on github.com, merge. A task is a GitHub issue with the `tasks.md` label. Add one from a phone in the github.com web UI, or from any clone with `bin/add-task`.

## Capability frame (per user-story numbering)

User stories under [`docs/user-stories/`](docs/user-stories/) are the contract:

| US | Capability |
|---|---|
| 01 | Fully configured Mac from a clean image |
| 02 | Start day ready to code (shell + agents + workflows) |
| 03 | Add and maintain config (chezmoi flow, doctor checks) |
| 04 | Switch profiles and customize (per-host / per-context layers) |
| 05 | Config heals itself (`dotfiles doctor --fix`) |
| 06 | Stay safe from damage (no-leak contract, multi-agent git safety) |
| 07 | Git workflow helpers (`dotfiles-git-maintenance`, `gh-wrapper`, custom hooks) |
| 08 | Time saved by automation (tracked via `bin/dotfiles-stats`) |
| 09 | Run local models fast (Ollama) |
| 10 | Fork for your company (overlay model, secrets architecture) |

New capabilities earn a new user story; new user stories carry a numeric threshold and an SLI source per the constitution.

## Strategy: measured speed, with consent

Decision, 2026-11-09: dotfiles asks every install to share anonymous
performance numbers. It replaces the earlier rule that telemetry was off until
the owner stored a key.

- **Why.** One Mac cannot show whether a command got slower for everyone.
  Numbers from all installs feed a dashboard that is private to the
  maintainer (p50 and p95 per command,
  version, and runtime) and a regression gate.
- **Asked at install; on only after you say yes** (Enter counts as yes). The
  installer shows what is sent, an example event, and the privacy
  promise. With no terminal it asks nothing, and nothing is sent until a
  person answers.
- **The promise.** Never a path, file name, host name, user name, argument,
  message, or content. No person profile. PostHog receives the request IP
  address, like any web server; GeoIP lookup is disabled and no location is
  stored. A yes covers only later events. One exception: the shell start
  time before the install and the install day are a baseline, measured
  before the yes. They leave in the `dotfiles.gains` event, next to the
  `dotfiles.install` event (install time, ok or error, profile).
  `bin/dotfiles-telemetry` is the one sender and enforces it with an
  allowlist; `tests/telemetry.bats` pins it.
- **Opting out is reliable.** `dotfiles telemetry off`,
  `dotfiles-install run --no-telemetry`, `DOTFILES_TELEMETRY=0`,
  `DO_NOT_TRACK=1`, and `CI`. A no is never asked again and never changed by
  an install.
- **It never costs the user.** A send runs in the background, at most once a
  day, and never fails or slows a command.

Details: [`docs/observability.md`](docs/observability.md#telemetry).

## Non-goals

- **Not a generic dotfiles framework.** dotfiles is macOS + chezmoi + the author's stack. Linux support and other shell ecosystems (fish, nu) are forks' problems.
- **Not a secrets manager.** Secrets live in `op` (1Password CLI) and `age`-encrypted files. dotfiles fetches; it never stores.
- **Not an agent config tool.** `agentbrew` owns `~/.claude/`, etc. dotfiles owns only the `Agentfile.yaml` manifest.
- **Not a system for sharing org-internal tooling.** Org-gated MCPs / skills / scripts live in an overlay repo (e.g. `~/apps/dotfiles-<org>/`) and are loaded as a company plugin ([`docs/plugins.md`](docs/plugins.md)). The litmus test: if a fresh contributor outside the org runs `dotfiles apply`, does the MCP work? If no, it's overlay content.

## Success

Success is measured, not felt. [`docs/metrics.md`](docs/metrics.md) holds every
metric with its goal, pivot, and exact command; `dotfiles metrics --table`
prints them all. The headline ones:

| Metric | Baseline (2026-10-16) | Goal | Pivot | Command |
|---|---|---|---|---|
| North star: scorecard metrics where dotfiles beats the best competitor | 0 of 5 (2026-10-12) | ≥ 2 by 2027-04-30 | 0 on 2027-04-30 | `jq '.north_star.metrics_beaten \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` (refresh: `scripts/benchmark-run.sh`) |
| Interactive shell startup, median (ms) | 80 | < 200 | ≥ 300 | `for i in 1 2 3 4 5; do /usr/bin/time -p zsh -i -c exit 2>&1 >/dev/null \| awk '/^real/{print int($2*1000)}'; done \| sort -n \| sed -n 3p \| grep .` |
| Commands a person types on a fresh Mac | 4 (1 since 2026-10-16) | 1 by 2027-01-31 | ≥ 3 on 2027-01-31 | `jq '.dotfiles.metrics.manual_bootstrap_steps \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |

## Kill criteria

dotfiles is a set of wrappers around tools that exist without it. The rule:
we always must be a wrapper on top of the best tool that fits us. Never a
rebuild.

- Each capability names the upstream tool it wraps (chezmoi for files,
  Homebrew for packages, Ollama for local text models). It delegates
  to that tool and adds only what the tool lacks.
- Code that duplicates the wrapped tool is a defect.
- Re-check each choice every quarter or when a stronger tool appears.
  Use the [review by capability](docs/competition/scorecard.md#review-by-capability).
  When a better tool fits, switch to it and delete our copy.

Each wrapper must also earn its place against the plain tool. A missed date
below means the wrapper goes, not a new deadline.

- **`dotfiles apply` (wraps chezmoi)**: if the north star is still 0 of 5 on
  2027-04-30, deprecate the wrapper and document plain `chezmoi apply` plus
  `dotfiles doctor`.
- **`bin/dotfiles-install` (wraps a backup, `chezmoi apply`, and the doctor)**:
  if a fresh Mac still needs 3 or more commands on 2027-01-31, delete it and
  document chezmoi's own one-line `init --apply` plus `dotfiles doctor --fix`.
- **The company overlay (story 10)**: if dotfiles has no public forks on
  2027-06-30, fold the overlay docs into one page and stop growing the forking
  guide.
- **Shell config**: if the median shell startup is 300 ms or more at two
  monthly audits in a row (first audit 2026-11-16), remove the slowest init block (find it with
  `zprof`) before adding anything new.

## Prior art

[`docs/competition/scorecard.md`](docs/competition/scorecard.md) compares
dotfiles with chezmoi, GNU Stow, yadm, dotbot, and home-manager on one shared
workload, with sources for every number. dotfiles is built on chezmoi (GET,
then WRAP, rule 0); the doctor checks, self-repair, macOS settings, and
LaunchAgents are what it adds on top.

## Core beliefs

- **Self-healing beats documented.** Every fixable drift becomes a doctor check; check failures become tasks.
- **Shell startup under 200ms is a hard contract.** Measured by the shell-startup row in [`docs/metrics.md`](docs/metrics.md); regressions are P1.
- **Multi-agent git safety is non-negotiable.** No `git reset --hard`, no `git checkout .`, no `git clean -fd`, no `git add -A` in any script or skill that runs in a multi-agent worktree. The class of bug — wiping another agent's changes — is too costly. Enforced by review and by the `commits-and-ci` rule synced from agentbrew.
- **Privacy is enforced by automation, not by trust.** Three nested guards (pre-commit hook, pre-push hook, bats tests) make leaks impossible by construction. Adding a new identifier or contributor follows the SECURITY.md flow.

## Reversibility

A company plugin is reversible with `dotfiles plugin remove <name>`. The doctor checks are advisory — `--fix` is opt-in per check. Nothing dotfiles does to the host system is one-way.
