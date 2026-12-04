# Upstream consolidation research

Researched 2026-12-03 at `d47936e4`. Method: the agentbrew
[upstream-consolidation workflow](https://github.com/fyodoriv/agentbrew/pull/1605)
(skill `prefer-reuse-over-reinvent`, reference `upstream-consolidation.md`).
Input: the [feature guide](https://github.com/fyodoriv/dotfiles/blob/ce50f67b1d1d8fb70edbf2696e1986cb6b2ef288/docs/feature-guide.md).

## Answer

**No single open-source project can replace dotfiles.** The best plan
found retires about 4,800 of 53,377 owned lines net (5,800 gross, before
new glue). Most of the rest is
agent integration, the agent build queue and wake tools, company glue,
local AI, browsers, and Git privacy wrappers (about 57% of the 55,392
lines in the area table below). No upstream project does those jobs as a whole.

**Recommended: five engines.** chezmoi, Homebrew, topgrade, osquery, and
pueue. You already use the first three. Moving the listed jobs onto them,
with a few config-only tools (Finicky, keymap-drawer, mise), retires:

- **9% of owned runtime lines** (net 4,817 of 53,377);
- **21% of the commits** that touched runtime code in the last 90 days
  (89 of 430), and 20% of the fixes (44 of 218).

The retired files are small but churn a lot, so the saving in maintenance
time is about twice the saving in lines.

**The Nix route retires more, but has a hard gate.** nix-darwin plus
home-manager would replace chezmoi and the Homebrew, defaults, and launchd
glue. That lifts the saving to 13% of lines and 31% of commits. It needs
root and a `/nix` volume on every Mac. Adopt it only after a pilot on the
managed company Mac passes (task below).

**A scope cut adds the next 9 points.** Five features are not on your
must-keep list and score 0 or less in the feature guide: local AI,
telemetry, Slack drafts, Kimi, and Claude remote control. Moving them out
adds 9% of commits. With the five engines this reaches 30% of commits
(38% with Nix).

**Confidence: medium.** The line and commit counts are measured. The fixture
results are measured. The time saved per commit is an estimate.

**Result against the goal's metric.** The target was 40% of lines retired.
The best measured plan reaches 27.9% of lines gross (Nix plus the scope cut,
before glue). This misses the target. The pivot rule applies: a full merge
into one to five projects is not worth it today. Do the narrower wins in
[Rollout](#rollout-and-rollback), which remove a fifth to a third of the
maintenance commits.

## Where the code and the work are

Owned runtime is `bin`, `lib`, `modules`, `agent-hooks`, `scripts`,
`.chezmoiscripts`, `launchagents`, `home`, and `dot_config`, plus the four
root macOS scripts: 53,377 lines at `d47936e4`. The area table also counts
the defaults data and the settings file (55,392 lines, 405 files). Commits
are counted once per area over the 90 days before `d47936e4`. `areas.py`
prints this table.

| Area | Files | Lines | Commits | Fix commits |
|---|---:|---:|---:|---:|
| Doctor and repair | 79 | 8,651 | 167 | 93 |
| Agent performance (queue, priority, wake) | 41 | 6,741 | 90 | 35 |
| Shell, CLI, Git wrappers | 41 | 6,228 | 63 | 25 |
| Company overlay and endpoint shims | 51 | 5,888 | 58 | 27 |
| Agent integration (Claude, Codex, memory) | 44 | 5,722 | 81 | 40 |
| Observability, telemetry, benchmarks | 25 | 5,234 | 59 | 15 |
| Chrome browsers | 35 | 3,630 | 33 | 20 |
| Local AI | 14 | 3,553 | 9 | 1 |
| Install and backup | 21 | 2,729 | 37 | 17 |
| Update scheduler | 21 | 2,243 | 37 | 22 |
| System defaults | 11 | 1,926 | 12 | 2 |
| Other (launchd plumbing, guards) | 10 | 1,231 | 38 | 15 |
| Overrides | 4 | 811 | 47 | 16 |
| Glove80 | 2 | 434 | 2 | 1 |
| Terminal | 6 | 371 | 3 | 0 |

Runtime code is not the only cost. In the same 90 days, 581 commits touched
`tests/`, 307 touched `docs/plans/`, and 75 commits touched only
`docs/plans/` or `rust/` and no runtime file. Every retired feature also
retires its tests and plan docs, so the real saving is larger than the
runtime numbers show.

## Replacement contract

Each must-keep feature is a user journey with a hard gate. A migration that
breaks a gate is rejected.

| # | Feature | Journey | Hard gate |
|---|---|---|---|
| 1 | Doctor and repair | Run one command and see what is broken, with a fix for each failure | Every current check ID keeps a pass or fail result; `--fix` repairs at least what it repairs today |
| 2 | Stable shell and CLI | Open a terminal and get PATH, runtimes, history, and prompt | Median startup stays under the 300 ms kill criterion in [VISION.md](../VISION.md#kill-criteria) |
| 3 | Install with backup | Run one command on a new Mac; restore what it replaced | Every file the installer overwrites can be restored |
| 4 | Overrides | Keep personal and machine settings over the shared base | Machine settings win over base and company settings |
| 5 | System defaults | Get the chosen macOS defaults on apply | The 150 defaults in `data/macos-defaults.json` keep applying |
| 6 | macOS performance for agents | Run many agents and builds without the Mac freezing | Heavy runs never exceed the slot count, also after a crash |
| 7 | Stability | Jobs, network, and wake recover by themselves | No job is silently disabled |
| 8 | Terminal | Ghostty and tmux open with the shared config | Config reloads without a manual copy |
| 9 | Update scheduler | The Mac updates on a schedule | A failed update keeps the last good version |
| 10 | Observability | Explain a slow or unhealthy Mac | Load and health history stay local and exportable |
| 11 | Company overlay | A company adds its packages, hosts, and policies over the public base | The public base never contains company data; company updates are verified |
| 12 | Glove80 helper | Look up a key; check which Bluetooth slot is live | Works offline |
| 13 | Chrome browsers | Own Chrome, agents' Chrome on port 9223, a locked temporary Chrome, work-URL routing | Agents never drive the user's own Chrome |

## Candidates

Health data was fetched with `gh api` on 2026-12-03. "Branch" means the
project ships release branches, not GitHub Releases.

| Project | Stars | License | Latest release | Role |
|---|---:|---|---|---|
| [chezmoi](https://github.com/twpayne/chezmoi) | 22,445 | MIT | v2.74.2, 2026-11-22 | Files, templates, data, drift (in use) |
| [nix-darwin](https://github.com/nix-darwin/nix-darwin) | 6,118 | MIT | branch `nix-darwin-26.11`, 2026-12-01 | Declarative macOS: defaults, launchd, Homebrew |
| [home-manager](https://github.com/nix-community/home-manager) | 10,588 | MIT | branch `release-26.11`, 2026-11-30 | Declarative home files, backups |
| [Homebrew](https://github.com/Homebrew/brew) | 50,510 | BSD-2-Clause | 7.0.19, 2026-12-02 | Packages; `brew bundle` is built in (the old bundle tap is archived) |
| [topgrade](https://github.com/topgrade-rs/topgrade) | 4,875 | GPL-3.0 | v17.17.0, 2026-11-17 | Whole-machine updates (in use) |
| [osquery](https://github.com/osquery/osquery) | 23,824 | Apache-2.0 or GPL-2.0 | 5.24.1, 2026-10-29 | System state as SQL: checks, history |
| [Fleet](https://github.com/fleetdm/fleet) | 7,304 | MIT core, `ee/` separate | v4.96.0, 2026-11-24 | Company policies over osquery |
| [pueue](https://github.com/Nukesor/pueue) | 6,466 | Apache-2.0 | v4.0.5, 2026-11-18 | Persistent job queue with slot limits |
| [mise](https://github.com/jdx/mise) | 36,775 | MIT | v2026.12.2, 2026-12-03 | Runtimes and per-folder env (replaces fnm and direnv) |
| [macOS Security Compliance Project](https://github.com/usnistgov/macos_security) | 2,550 | public domain (NIST) | release_27.1, 2026-10-22 | Security baselines with check and fix scripts |
| [Finicky](https://github.com/johnste/finicky) | 5.3k | MIT | v4.2.2, 2025-10-03 | Route URLs to a Chrome profile |
| [agent-browser](https://agent-browser.dev/) | 55.4k | Apache-2.0 | v0.45.0, 2026-11-25 | Agents attach to a Chrome by port and profile (in use) |
| [keymap-drawer](https://github.com/caksoylar/keymap-drawer) | 1.4k | MIT | v0.23.0, 2026-03-17 | Read and draw a ZMK keymap |
| [blueutil](https://github.com/toy/blueutil) | 1.3k | custom | v2.14.0, 2026-09-09 | Bluetooth connection state |
| [Ghostty](https://ghostty.org/docs/config) | 64.8k | MIT | v1.4.0, 2026-10-27 | Terminal (in use) |
| [homebrew-autoupdate](https://github.com/Homebrew/homebrew-autoupdate) | 1,547 | BSD-2-Clause | none (commit 2026-11-10) | Brew-only launchd schedule |
| [Nudge](https://github.com/macadmins/nudge) | 1,286 | Apache-2.0 | v2.1.4, 2026-09-08 | Company macOS-update enforcement |

Considered and dropped:

- **Ansible:** good layering, but Python and slow small applies.
- **yadm:** no release since 2025-03.
- **dotbot:** symlinks only.
- **Mackup:** link mode breaks macOS preferences, per its own README.
- **goss:** macOS support is alpha.
- **InSpec:** license acceptance needed, and Ruby.
- **Netdata:** the UI is closed source.
- **AppPolice:** no release since 2016.
- **sleepwatcher:** unmaintained. **Hammerspoon** is the maintained option,
  but it needs a GUI session and Accessibility permission.

## Feature matrix

Labels follow the workflow:

- **verified**: a quoted run against a pinned release on this Mac (see [Fixtures](#fixtures));
- **documented**: the versioned docs say so;
- **requires adaptation**: works with owned glue;
- **missing**: no upstream does it.

| # | Feature | Plan B pick (chezmoi stack) | Label | Stays owned | Better than today |
|---|---|---|---|---|---|
| 1 | Doctor and repair | osquery SQL for checks; `chezmoi verify`; `brew bundle check` | **requires adaptation**. launchd, preferences, and Homebrew checks verified (F1); security checks assumed, not run. osquery has no repair. | Runner, the check-to-fix map, about 110 agent checks | Defaults checks are generated from the same JSON the apply uses, so the check and the apply cannot drift. The company layer reuses the same SQL in Fleet. |
| 2 | Stable shell and CLI | zsh config plus Starship, Atuin, fzf, zoxide (in use); mise replaces fnm and direnv | **documented** ([mise direnv guide](https://mise.jdx.dev/direnv.html)) | `home/zshrc`, Git and GitHub wrappers (privacy gates) | One runtime manager instead of two. Running both direnv and mise is unsupported, so switch both at once. |
| 3 | Install with backup | chezmoi `init --apply` | **missing** in chezmoi. F3-B: `apply --force` kept no backup. | Backup step before apply, restore command | Back up every target that `chezmoi status` reports as changing, not a fixed list |
| 4 | Overrides | `.chezmoidata` layers plus local `chezmoi.toml` data | **verified** (F3: machine config won over company data, and company data won over base data) | `~/.zshrc.local`, precedence docs | One written order: base, then company, then machine |
| 5 | System defaults | Keep `data/macos-defaults.json` and the one applier; adopt mSCP rules for security defaults | **verified** for reading the state (F1 `preferences` table); mSCP **documented** | The JSON and the applier | The NIST baseline replaces hand-picked security defaults |
| 6 | Performance for agents | pueue group `heavy` with N slots | **requires adaptation**. Limit verified (F2). A crash case failed (F2 negative). | Memory-pressure pause and start, orphan check after a daemon restart, `app-priority` (no maintained upstream) | Persistent queue, JSON status, slot count changed live |
| 7 | Stability | launchd `KeepAlive` and osquery `launchd` table checks | **requires adaptation** | Network watchdog, wake recovery | One SQL check for every job instead of a drift script |
| 8 | Terminal | Ghostty and tmux config files (in use) | **documented** (installed: Ghostty 1.4.0 per its app bundle, tmux 3.8; no fixture ran them) | Config only | Pin one Ghostty config path. The macOS app-support file silently overrides `~/.config/ghostty`. |
| 9 | Update scheduler | topgrade, run by the existing upgrade LaunchAgent | **verified** for brew formulas (F4 dry run); App Store, npm, pnpm, and mise steps **documented**; no built-in scheduler | One LaunchAgent, one status file | Run the doctor after each upgrade and hold the version (`brew pin`) when it fails |
| 10 | Observability | osquery scheduled queries; macmon for power and heat | **documented** | Hook counters and stats | Standard export (osquery JSON logs) instead of custom formats |
| 11 | Company overlay | Second chezmoi source with its own config; `.chezmoidata` layering; signed Git tags; Fleet in the company | **requires adaptation**. Data layering verified (F3). A shared target is refused (F3-A). | Trust check, endpoint shims, one owner per target | No custom signer format: Git signs the company source |
| 12 | Glove80 helper | keymap-drawer for key lookup; blueutil for connection state | **documented** | About 60 lines that map a Bluetooth device to a ZMK profile slot | Key lookup renders from the real keymap file |
| 13 | Chrome browsers | agent-browser (`connect 9223`, `--profile`); Finicky for work URLs; Chrome for Testing for the locked browser | **documented**; not run in the fixtures | Tab leases (no upstream has cross-agent locks) | Routing becomes one `finicky.js` rule. Chrome 136+ blocks remote debugging on the default profile, so the separate `--user-data-dir` per use [is now required](https://developer.chrome.com/blog/remote-debugging-port). |

**Plan A (Nix) changes rows 3, 5, 7, 11:**

- **Row 3:** home-manager `backupFileExtension` and generation rollback give
  backup and restore.
- **Row 5:** nix-darwin `system.defaults` replaces the applier.
- **Row 7:** `launchd.user.agents` replaces the launchd script.
- **Row 11:** a company flake imports the public base flake as an input.

All four are **documented** only. Nix could not be installed here: it needs
root, and the Docker daemon was not running.

## Fixtures

All runs used a throwaway HOME and state directory in a `mktemp`
directory under `$TMPDIR`. The real HOME was read but never written. Pinned artifacts:

- pueue 4.0.5 (`pueue` sha256 `7b3bedb2…`, `pueued` sha256 `18c377cd…`);
- osquery 5.24.1 macOS arm64 tarball (sha256 `318c722a…`), run unprivileged
  as `osqueryd -S`;
- chezmoi 2.74.1 and topgrade 17.16.0 (installed). These are one release
  behind the candidate table; the fixtures ran the installed versions.
- The pueue runtime directory is a short `/tmp` path, because macOS caps
  socket paths at 104 bytes and `$TMPDIR` is long.

**F1. osquery as a doctor (verified).**
`select count(*) as dotfiles_jobs from launchd where label like 'com.dotfiles.%' and path like '%/LaunchAgents/%'` returned
`{"dotfiles_jobs":"25"}`. The `preferences` table returned
`{"domain":"com.apple.dock","key":"autohide","value":"true"}` and
`{"domain":"com.apple.dock","key":"tilesize","value":"44"}`.
`homebrew_packages` returned `{"name":"atuin","version":"18.24.8"}`,
`{"name":"chezmoi","version":"2.74.1"}`, and
`{"name":"starship","version":"1.27.0"}`.

Negative case: a check for a job that does not exist returned
`{"present":"0"}` with exit 0. A missing item is a failed row, not an error,
so a runner must treat an empty or zero result as a failure.

**F2. pueue as the heavy-run queue.**

- Slot limit: group `heavy` was set to `parallel 2`, and four 30-second jobs
  were added. Status was
  `[('job1', 'Running'), ('job2', 'Running'), ('job3', 'Queued'), ('job4', 'Queued')]`. **Verified.**
- Negative case, a daemon crash: a fresh daemon with `parallel 1` ran one
  job (`crashprobe`) that saved its PID, slept 6 seconds, and touched
  `finished`. The script printed `before crash: [('crashprobe', 'Running')]`
  first, so the job really ran. Then the daemon got `kill -9`. After the
  restart, status was `[('crashprobe', 'Done')]`. A second job
  added then printed
  `orphan pid … alive=yes, queue: [('crashprobe', 'Done'), ('second', 'Running')]`,
  and the orphan later created `finished`. **Failed.**

  So after a crash, pueue frees the slot while the work still runs. The
  fixture shows a second job starting next to the orphan, so the slot
  limit breaks. The adapter
  must check for live orphans before admitting new work, or launchd must
  keep `pueued` alive with a cleanup step. This is the
  [contribution](#upstream-contribution) below.

**F3. chezmoi layering, overrides, and backup.**

- Data layering: `00-base.yaml` (`theme: base`) and `50-company.yaml`
  (`theme: company`, `proxy`) rendered `theme=company history=1000` plus
  the proxy line. Later files win, and keys merge. **Verified.**
- Machine override: `[data.shell] theme = "personal"` in the local
  `chezmoi.toml` rendered `theme=personal`. **Verified.**
- Negative case A: a company external that writes `.zshrc` while the base
  also manages it failed with
  `chezmoi: .zshrc: inconsistent state (…dot_zshrc.tmpl, …ext/zshrc …)`,
  exit 1. This is good: two owners of one file are refused. The company
  layer must own separate files or feed data into the base templates.
- Negative case B: a hand-edited `~/.zshrc` was overwritten by
  `apply --force`. A list of every file under the scratch HOME, taken before
  and after, showed no new file (`new files after apply: none`). **Missing**
  backup, so dotfiles keeps its backup step.

**F4. topgrade dry run (verified).** The config was
`only = ["brew_formula"]`, `assume_yes`, `no_retry`. The output was
`Dry running: /opt/homebrew/bin/brew update`, then
`… brew upgrade --formula -y`, then `Brew (ARM): OK`, with exit 0. topgrade
has no scheduler of its own, so the LaunchAgent stays.

To reproduce, run `docs/upstream-consolidation/fixtures.sh`; see
[Appendix: reproduce](#appendix-reproduce).

## Options and owner time

The saving is the work these files caused in the last 90 days. The added
work is the glue each plan keeps, plus upstream update reviews.

| Option | One-time migration (estimate) | Runtime commits avoided per 90 days (measured) | Added recurring work (estimate) | Net (estimate) |
|---|---|---|---|---|
| Keep as is | 0 | 0 | 0 | 430 runtime commits per 90 days, 218 of them fixes |
| Plan B: five engines | about 11 PRs, one per row in the retirement map | about 89 (21%) | about 10 to 15 update reviews per 90 days for pueue, osquery, and Finicky, plus glue fixes | **saves about 75 commits per 90 days** |
| Plan B plus scope cut | plus 5 PRs to remove or move features | about 127 (30%) | same | **saves about 110** |
| Plan A: Nix | 25 to 40 PRs plus a pilot; learning the Nix language | about 133 (31%) | flake input updates, and repair after each major macOS upgrade (`/etc/zshrc` is rewritten): about 2 to 4 fixes per upgrade | **saves about 100**, if the pilot passes |
| Plan A plus scope cut | as above, plus 5 PRs | about 162 (38%) | same | **saves about 135** |

Assumptions:

- Commit counts stand in for owner attention. Most commits are agent-made,
  but each one needs review and a CI wait.
- At an assumed 15 to 45 minutes of owner attention per commit, plan B saves
  about 19 to 56 hours per 90 days.
- What would overturn this: if most of the avoided commits were one-off
  migrations (for example the Rust inventory work) rather than steady fixes,
  the saving would be about half.

### Retirement map

Measured with `retire_map.py` (see the appendix). "Removed" is measured:
the file lines at `d47936e4`. "Added" is an estimate of the glue, SQL, or
config that replaces them, so "Net" is an estimate too.

| Feature | Removed | Added | Net | Takes the job |
|---|---:|---:|---:|---|
| Doctor: security checks | 1,410 | 350 | 1,060 | osquery SQL pack (Fleet in the company) |
| Doctor: macOS defaults checks | 127 | 40 | 87 | osquery `preferences`, generated from the defaults JSON |
| Doctor: launchd drift and duplicates | 326 | 40 | 286 | osquery `launchd` table |
| Doctor: managed-file and tool checks | 200 | 20 | 180 | `chezmoi verify`, `brew bundle check` |
| Heavy-run queue | 955 | 140 | 815 | pueue, plus the memory and orphan adapter |
| Work-URL Chrome routing | 493 | 30 | 463 | Finicky |
| App Store, npm, pnpm updates | 186 | 15 | 171 | topgrade steps |
| Node pin and upgrade | 198 | 10 | 188 | mise |
| Glove80 helper | 434 | 60 | 374 | keymap-drawer, blueutil |
| Load sampler | 131 | 20 | 111 | osquery scheduled query |
| Company plugin loader and signers | 1,332 | 250 | 1,082 | second chezmoi source, signed Git tags |
| **Plan B total** | **5,792** | **975** | **4,817** | 9.0% of 53,377 lines |
| Nix: defaults scripts | 630 | 120 | 510 | `system.defaults` |
| Nix: launchd scripts | 715 | 60 | 655 | `launchd.user.agents` |
| Nix: brew, apply state, uninstall | 520 | 80 | 440 | `homebrew` module, generations |
| Nix: plugin extensions | 626 | 40 | 586 | flake inputs |
| **Plan A total** | **8,283** | **1,275** | **7,008** | 13.1% |

The scope cut removes 6,602 lines in 30 files:

- local AI and its jobs;
- `dotfiles-telemetry`, at 1,811 lines the largest single file;
- `slack-draft`, the Kimi tools, the Claude remote-control job, and the
  native status guard;
- the Obsidian and home-theater modules.

These are cuts of features, not swaps to an upstream. Each one needs your
yes.

## What would change the recommendation

1. **The Nix pilot passes on the managed company Mac.** If the installer and
   `sudo darwin-rebuild` work under the endpoint tools, and the setup
   survives one major macOS upgrade, plan A becomes the pick. It retires the
   defaults, launchd, brew, and overlay glue for good.
2. **The chezmoi overlay cannot carry a company edit to a shared file.**
   Today the company layer edits shell and managed settings. If feeding data
   into the base templates is not enough, the owned overlay code stays large,
   and Nix flakes win on that row.
3. **osquery covers fewer checks than estimated.** The estimate assumes most
   of the 148 security checks map to osquery tables or mSCP rules. Sample
   five modules first. Below half, row 1 stays mostly owned.
4. **Fleet remediation is Premium only.** The free tier gives policies and
   webhooks, not fix scripts. The company layer then keeps the fix map too.

## Rollout and rollback

Move one row at a time. The old path stays authoritative until the new one
passes its gate. Each step is one PR.

1. **Topgrade steps and mise** (lowest risk). Switch the App Store, npm,
   pnpm, and Node jobs to topgrade steps and `mise.toml`. Gate: a
   `topgrade --dry-run` lists every step the old scripts ran, and `node -v`
   matches the old pin. Rollback: revert the PR. The old scripts are still in
   history.
2. **Finicky for work URLs.** Install Finicky, generate `finicky.js` from the
   current routing settings, and keep the old router for one week. Gate: 20
   work URLs open in the work profile. Rollback: switch the default browser
   back.
3. **pueue under `heavy-run`.** Keep the `heavy-run` command name. Make it a
   thin client that adds to a pueue group, plus the memory and orphan
   adapter. Gate: the F2 tests, including the crash case, pass in CI. The
   `heavy-run --status` output keeps its fields. Rollback: an environment
   switch sends runs to the old queue for 30 days.
4. **osquery for the doctor.** Add an osquery runner next to the shell
   checks. Run both for two weeks and compare results by check ID. Gate:
   identical pass and fail sets on this Mac. Then delete the shell checks
   module by module.
5. **Glove80.** Swap to keymap-drawer and blueutil, and keep the slot glue.
6. **Company overlay.** Prototype a second chezmoi source with signed tags in
   a fork. Gate: a company fixture applies packages, hosts, and policies with
   no file owned twice (F3-A stays green). Only then retire the plugin loader.
7. **Nix pilot** (plan A, optional). Run a separate account or VM on the
   managed Mac. Gate: install, rebuild, and one OS upgrade all pass.

Retirement gate for each old path: 30 days without a rollback. Then delete
the files, keep a pointer in the CHANGELOG, and remove their tests and plan
docs.

## Scheduled updates

- **Upstream binaries:** Homebrew installs and updates them. The existing
  `com.dotfiles.dotfiles-upgrade` LaunchAgent runs topgrade on its schedule.
- **Discovery and promotion are separate steps:**
  1. a weekly CI job installs the latest Homebrew versions of pueue,
     osquery, chezmoi, and topgrade on a macOS runner and runs the fixture
     tests (F1 to F4, negative cases included);
  2. when a fixture fails, the job opens an issue, and the local upgrade
     holds that formula with `brew pin <formula>` until it is fixed.
- **No auto-merge:** Homebrew updates are not PRs, so there is nothing to
  merge. Dependabot keeps its current GitHub Actions scope.
- **The company layer** pins the base by Git tag and moves the pin after its
  own CI passes.

## Upstream contribution

**pueue: after a daemon crash, a task marked `Done` can still be running.**

- **Repro:** the F2 negative case. It takes 10 seconds and needs no root.
- **Prior work:** issue
  [#372](https://github.com/Nukesor/pueue/issues/372) gave child processes a
  group ID for kill. No open issue covers state recovery after a crash
  (searched 2026-12-03).
- **Proposal:** on restart, if a `Running` task's process group still
  exists, either adopt it (keep `Running` and watch the PID) or kill the
  group before marking it done.
- **Acceptance case:** after `kill -9` of the daemon, the slot stays taken
  until the old command really ends.
- **Why maintainers benefit:** every user with `parallel` limits gets a
  correct limit after a crash.
- **Status:** this is a draft. Posting it needs your yes.

## Follow-up tasks

Filed 2026-12-03 in this repo's GitHub issues (label `tasks.md`). Each has
Hypothesis, Measurement, Success, Pivot, and Anchor.

| Issue | Step |
|---|---|
| [#953](https://github.com/fyodoriv/dotfiles/issues/953) | Replace upgrade scripts with topgrade steps and mise (rollout 1) |
| [#957](https://github.com/fyodoriv/dotfiles/issues/957) | Swap the Glove80 helper and work-URL router (rollout 2 and 5) |
| [#951](https://github.com/fyodoriv/dotfiles/issues/951) | Run heavy-run on pueue with a thin adapter (rollout 3) |
| [#952](https://github.com/fyodoriv/dotfiles/issues/952) | Pilot osquery as the doctor's check engine (rollout 4) |
| [#954](https://github.com/fyodoriv/dotfiles/issues/954) | Prototype the company overlay as a second chezmoi source (rollout 6) |
| [#955](https://github.com/fyodoriv/dotfiles/issues/955) | Pilot nix-darwin on a managed company Mac (rollout 7, human step) |
| [#956](https://github.com/fyodoriv/dotfiles/issues/956) | Decide the scope cut for five low-value features (owner decision) |
| [#958](https://github.com/fyodoriv/dotfiles/issues/958) | Test new upstream releases weekly before the Mac upgrades |

## Appendix: reproduce

Run these from the repo root. They are research tools, not runtime code.

- **Retirement map**: `python3 docs/upstream-consolidation/retire_map.py`
  ([source](upstream-consolidation/retire_map.py)). It counts the named
  files at `d47936e4`, subtracts the estimated glue, and divides by the
  53,377-line baseline. The anchor commit, the 90-day window, and the
  baseline file list live in [`common.py`](upstream-consolidation/common.py),
  so reruns on a later checkout give the same numbers.
- **Area table**: `python3 docs/upstream-consolidation/areas.py`
  ([source](upstream-consolidation/areas.py)).
- **Churn**: `python3 docs/upstream-consolidation/churn.py`
  ([source](upstream-consolidation/churn.py)). It counts commits in the last
  90 days that touch each file set, and counts subjects that start with
  `fix` as fix commits.
- **Fixtures F1 to F4**: `bash docs/upstream-consolidation/fixtures.sh`
  ([source](upstream-consolidation/fixtures.sh)). It needs an Apple Silicon
  Mac with chezmoi and topgrade. It downloads the pinned pueue and osquery
  releases, checks their sha256 values, and runs every case under a
  throwaway HOME.

Fresh run on 2026-12-03, crash case:

```text
### F2 negative: daemon crash while a task runs (fresh daemon and state)
before crash: [('crashprobe', 'Running')]
after restart: [('crashprobe', 'Done')]
slot check: orphan pid 66872 alive=yes, queue: [('crashprobe', 'Done'), ('second', 'Running')]
RESULT: over-admission: 'second' runs while the orphan still holds the only slot
RESULT: the orphaned command kept running and finished
```
