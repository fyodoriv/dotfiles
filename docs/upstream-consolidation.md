# Upstream consolidation research

> **Update (2026-12-15):** the follow-up 2026-12-04 research picked `mise
> bootstrap` (pinned 2026.12.2) as a single setup engine. The shadow pilot
> from [#977](https://github.com/fyodoriv/dotfiles/issues/977) lives in
> `mise/config*.toml` and `bin/dotfiles-mise`; see
> [mise-bootstrap.md](mise-bootstrap.md). chezmoi, Brewfiles, and topgrade
> stay authoritative until the per-area cutover PRs.

Researched 2026-12-03 at `d47936e4`. Method: the agentbrew
[upstream-consolidation workflow](https://github.com/fyodoriv/agentbrew/pull/1605)
(skill `prefer-reuse-over-reinvent`, reference `upstream-consolidation.md`).
Input: the [feature guide](https://github.com/fyodoriv/dotfiles/blob/ce50f67b1d1d8fb70edbf2696e1986cb6b2ef288/docs/feature-guide.md).

## Answer

**Verdict: do not merge dotfiles into 1 to 5 projects today.** The goal's
target was 40% of owned lines retired. The best measured plan reaches 24.4%
of lines gross (Nix plus a scope cut, before new glue). The pivot rule
applies, so this doc recommends narrower wins instead: keep the chezmoi base
and move single jobs onto engines that already do them.

**No single open-source project can replace dotfiles.** About 57% of the
55,392 lines in the area table below are agent integration, the agent build
queue and wake tools, company glue, local AI, browsers, and Git privacy
wrappers. No upstream project does those jobs as a whole.

**The narrower wins: five engines.** chezmoi, Homebrew, topgrade, osquery,
and pueue. This meets your cap of five, and you already use the first
three. Each feature has one owner: one of these engines, or a named piece
that dotfiles keeps (see [Feature matrix](#feature-matrix)).

Four small tools each replace one script inside a feature and own no
feature: Finicky, keymap-drawer, blueutil, and mise. Ghostty and
agent-browser are already in use and stay. So the full count is five engines
plus four small tools. Without the four small tools, the plan retires
1,025 fewer net lines (1.9 points).

Moving the listed jobs retires:

- **6.3% of owned runtime lines** (net 3,384 of 53,377). Fixture-backed
  rows account for 3.6% (net 1,897). The other rows rely on documentation.
- **14% of the commits** that touched runtime code in the last 90 days
  (60 of 430), and 13.3% of the fixes (29 of 218).

The retired files are small but churn a lot, so the saving in maintenance
time is about twice the saving in lines.

**The Nix route retires more, but has a hard gate.** nix-darwin plus
home-manager would replace chezmoi and the Homebrew, defaults, and launchd
glue. That lifts the saving to 10.4% of lines and 25.6% of commits. It needs
root and a `/nix` volume on every Mac. Adopt it only after a pilot on the
managed company Mac passes (task below).

**A scope cut adds nearly 10 points to plan B.** Five features are not on your
must-keep list and score 0 or less in the feature guide: local AI,
telemetry, Slack drafts, Kimi, and Claude remote control. Moving them out
adds 42 distinct commits to plan B. That brings its share to 23.7%
(32.6% with Nix).

**Confidence: medium.** The line and commit counts are measured. The fixture
results are measured. The time saved per commit is an estimate.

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
| 5 | System defaults | Get the chosen macOS defaults on apply | The managed defaults in `data/macos-defaults.json` keep applying |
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
project ships release branches, not GitHub Releases. The last three columns
come from `health.py`: human commits on the default branch in the last 365
days, the top author's share of them (a bus-factor signal), and GitHub
releases in the last 90 days.

| Project | Stars | License | Latest release | Role | Commits 365d | Top author share | Releases 90d |
|---|---:|---|---|---|---:|---|---:|
| [chezmoi](https://github.com/twpayne/chezmoi) | 22,445 | MIT | v2.74.2, 2026-11-22 | Files, templates, data, drift (in use) | 550 | 92% (twpayne) | 8 |
| [nix-darwin](https://github.com/nix-darwin/nix-darwin) | 6,118 | MIT | branch `nix-darwin-26.11`, 2026-12-01 | Declarative macOS: defaults, launchd, Homebrew | 193 | 28% | 0 (branches) |
| [home-manager](https://github.com/nix-community/home-manager) | 10,588 | MIT | branch `release-26.11`, 2026-11-30 | Declarative home files, backups | 1,706 | 39% | 0 (branches) |
| [Homebrew](https://github.com/Homebrew/brew) | 50,510 | BSD-2-Clause | 7.0.19, 2026-12-02 | Packages; `brew bundle` is built in (the old bundle tap is archived) | 6,399 | 47% | 21 |
| [topgrade](https://github.com/topgrade-rs/topgrade) | 4,875 | GPL-3.0 | v17.17.0, 2026-11-17 | Whole-machine updates (in use) | 377 | 45% | 14 |
| [osquery](https://github.com/osquery/osquery) | 23,824 | Apache-2.0 or GPL-2.0 | 5.24.1, 2026-10-29 | System state as SQL: checks, history | 286 | 18% | 2 |
| [Fleet](https://github.com/fleetdm/fleet) | 7,304 | MIT core, `ee/` separate | v4.96.0, 2026-11-24 | Company policies over osquery | 10,434 | 12% | 16 |
| [pueue](https://github.com/Nukesor/pueue) | 6,466 | Apache-2.0 | v4.0.5, 2026-11-18 | Persistent job queue with slot limits | 66 | 91% (Nukesor) | 1 |
| [mise](https://github.com/jdx/mise) | 36,775 | MIT | v2026.12.2, 2026-12-03 | Runtimes and per-folder environment variables | 5,363 | 65% (jdx) | 61 |
| [macOS Security Compliance Project](https://github.com/usnistgov/macos_security) | 2,550 | public domain (NIST) | release_27.1, 2026-10-22 | Security baselines with check and fix scripts | 775 | 44% | 2 |
| [Finicky](https://github.com/johnste/finicky) | 5.3k | MIT | v4.2.2, 2025-10-03 | Route URLs to a Chrome profile | 43 | 72% (johnste) | 0 |
| [agent-browser](https://agent-browser.dev/) | 55.4k | Apache-2.0 | v0.45.0, 2026-11-25 | Agents attach to a Chrome by port and profile (in use) | 846 | 51% | 18 |
| [keymap-drawer](https://github.com/caksoylar/keymap-drawer) | 1.4k | MIT | v0.23.0, 2026-03-17 | Read and draw a ZMK keymap | 18 | 83% (caksoylar) | 0 |
| [blueutil](https://github.com/toy/blueutil) | 1.3k | custom | v2.14.0, 2026-09-09 | Bluetooth connection state | 1 | 100% (toy) | 1 |
| [Ghostty](https://ghostty.org/docs/config) | 64.8k | MIT | v1.4.0, 2026-10-27 | Terminal (in use) | 5,314 | 54% | 0 (ships outside GitHub Releases) |
| [homebrew-autoupdate](https://github.com/Homebrew/homebrew-autoupdate) | 1,547 | BSD-2-Clause | none (commit 2026-11-10) | Brew-only launchd schedule | 79 | 92% (DomT4) | 0 |
| [Nudge](https://github.com/macadmins/nudge) | 1,286 | Apache-2.0 | v2.1.4, 2026-09-08 | Company macOS-update enforcement | 59 | 92% (erikng) | 2 |

### Shortlist per feature

Each feature was checked against one to five candidates. The owner is the
pick in the [Feature matrix](#feature-matrix).

| # | Feature | Candidates checked | Owner |
|---|---|---|---|
| 1 | Doctor and repair | osquery, mSCP, Fleet, goss, InSpec | Keep the shell doctor after the [coverage sample](#osquery-coverage-sample) |
| 2 | Stable shell and CLI | mise, fnm (in use), direnv, Starship, Atuin | dotfiles `home/zshrc` |
| 3 | Install with backup | chezmoi, home-manager, Mackup, yadm, dotbot | dotfiles backup step |
| 4 | Overrides | chezmoi, home-manager, Ansible | chezmoi |
| 5 | System defaults | nix-darwin, mSCP, osquery, Mackup | dotfiles defaults applier |
| 6 | Performance for agents | pueue, AppPolice, Hammerspoon | pueue |
| 7 | Stability | launchd `KeepAlive`, osquery, Hammerspoon, sleepwatcher | dotfiles watchdog |
| 8 | Terminal | Ghostty (in use), tmux (in use) | dotfiles config |
| 9 | Update scheduler | topgrade, homebrew-autoupdate, Nudge, Munki, mise | topgrade |
| 10 | Observability | osquery, macmon, Netdata | osquery |
| 11 | Company overlay | chezmoi second source, Nix flakes, Fleet, Munki, Santa | chezmoi |
| 12 | Glove80 helper | keymap-drawer, blueutil | dotfiles slot glue |
| 13 | Chrome browsers | agent-browser, Finicky, Chrome for Testing | dotfiles tab leases |

**Bus factor.** pueue (91%), Finicky (72%), keymap-drawer (83%), blueutil
(100%), and chezmoi (92%) are mostly one maintainer. chezmoi is already in
use, and its maintainer has shipped 8 releases in 90 days. pueue is the only
new engine with this risk: if it stops, the queue falls back to the old
`heavy-run` through the rollout switch, and the four small tools are each
one script that can come back from Git history.

Considered and dropped:

- **Ansible:** good layering, but Python and slow small applies.
- **yadm:** no release since 2025-03.
- **dotbot:** symlinks only.
- **Mackup:** link mode breaks macOS preferences, per its own README.
- **goss:** macOS support is alpha.
- **InSpec:** license acceptance needed, and Ruby.
- **Netdata:** the UI is closed source.
- **AppPolice:** no release since 2016.
- **Munki:** a company software-install and update server. It needs a
  hosted repo and admin rights, so it belongs to company IT, not to the
  public base. The company layer can call it.
- **Santa:** a binary allow-list for company Macs. It enforces policy but
  does not configure a Mac, so it does not replace the overlay.
- **Nudge:** kept in the table for company macOS-update reminders only. It
  does not run updates, so topgrade stays the update owner.
- **sleepwatcher:** unmaintained. **Hammerspoon** is the maintained option,
  but it needs a GUI session and Accessibility permission.

## Feature matrix

Labels follow the workflow:

- **verified**: a quoted run against a pinned release on this Mac (see [Fixtures](#fixtures));
- **documented**: the versioned docs say so;
- **requires adaptation**: works with owned glue;
- **missing**: no upstream does it.

"Owner" is the one project or owned piece accountable for the feature.
"Uses" lists the upstreams it depends on.

| # | Feature | Owner (one) | Uses | Label | Stays owned | Better than today |
|---|---|---|---|---|---|---|
| 1 | Doctor and repair | dotfiles | Shell checks, with `chezmoi verify` and `brew bundle check` proposed for managed files and tools | **Stopped** the osquery pilot at 28.2% coverage | Runner, repair map, security, preferences and job checks | Preserves command resolution and live job checks |
| 2 | Stable shell and CLI | dotfiles (`home/zshrc`) | zsh config plus Starship, Atuin, fzf, zoxide (in use); mise replaces fnm for Node.js | **documented** ([mise direnv guide](https://mise.jdx.dev/direnv.html)) | `home/zshrc`, Git and GitHub wrappers (privacy gates) | Homebrew installs direnv, but dotfiles adds no shell hook for it. There is no direnv hook to migrate. |
| 3 | Install with backup | dotfiles (backup step) | chezmoi `init --apply` | **missing** in chezmoi. F3-B: `apply --force` kept no backup. | Backup step before apply, restore command | Back up every target that `chezmoi status` reports as changing, not a fixed list |
| 4 | Overrides | chezmoi | `.chezmoidata` layers plus local `chezmoi.toml` data | **verified** (F3: machine config won over company data, and company data won over base data) | `~/.zshrc.local`, precedence docs | One written order: base, then company, then machine |
| 5 | System defaults | dotfiles (defaults applier) | Keep `data/macos-defaults.json` and the one applier; adopt mSCP rules for security defaults | **verified** for reading the state (F1 `preferences` table); mSCP **documented** | The JSON and the applier | The NIST baseline replaces hand-picked security defaults |
| 6 | Performance for agents | pueue | pueue group `heavy` with N slots | **requires adaptation**. Limit verified (F2). A crash case failed (F2 negative). | Memory-pressure pause and start, orphan check after a daemon restart, `app-priority` (no maintained upstream) | Persistent queue, JSON status, slot count changed live |
| 7 | Stability | dotfiles (watchdog) | launchd `KeepAlive` and shell checks | **Keep** the drift script | Network watchdog, wake recovery, drift and duplicate detection | A loaded job and a plist on disk remain distinct |
| 8 | Terminal | dotfiles (config) | Ghostty and tmux config files (in use) | **documented** (installed: Ghostty 1.4.0 per its app bundle, tmux 3.8; no fixture ran them) | Config only | Pin one Ghostty config path. The macOS app-support file silently overrides `~/.config/ghostty`. |
| 9 | Update scheduler | topgrade | topgrade, run by the existing upgrade LaunchAgent | **verified** for brew formulas, dry run only (F4); App Store, npm, pnpm, and mise steps **documented**; no built-in scheduler | One LaunchAgent, one status file | Run the doctor after each upgrade and hold a formula (`brew pin`) when it fails. Casks cannot be pinned, and casks that update themselves are skipped unless `--greedy` |
| 10 | Observability | osquery | osquery scheduled queries; macmon for power and heat | **documented** | Hook counters and stats | Standard export (osquery JSON logs) instead of custom formats |
| 11 | Company overlay | chezmoi | Second chezmoi source with its own config; `.chezmoidata` layering; signed Git tags; Fleet in the company | **requires adaptation**. Data layering (F3), signed-tag checks, and rollback (F5) verified. Inside one source a shared target is refused (F3-A), but two sources that write one file are not detected (F5-E). | Trust check, endpoint shims, a one-owner check across both sources | No custom signer format: Git signs the company source |
| 12 | Glove80 helper | dotfiles (slot glue) | keymap-drawer for key lookup; blueutil for connection state | **documented** | About 60 lines that map a Bluetooth device to a ZMK profile slot | Key lookup renders from the real keymap file |
| 13 | Chrome browsers | dotfiles (tab leases) | agent-browser (`connect 9223`, `--profile`); Finicky for work URLs; Chrome for Testing for the locked browser | **documented**; not run in the fixtures | Tab leases (no upstream has cross-agent locks) | Routing becomes one `finicky.js` rule. Chrome 136+ blocks remote debugging on the default profile, so the separate `--user-data-dir` per use [is now required](https://developer.chrome.com/blog/remote-debugging-port). |

**Plan A (Nix) changes rows 3, 5, 7, 11:**

- **Row 3:** home-manager `backupFileExtension` and generation rollback give
  backup and restore.
- **Row 5:** nix-darwin `system.defaults` replaces the applier.
- **Row 7:** `launchd.user.agents` replaces the launchd script.
- **Row 11:** a company flake imports the public base flake as an input.

All four are **documented** only. Nix could not be installed here: it needs
root, and the Docker daemon was not running.

## macOS limits per pick

These limits decide where each pick can run. Labels follow the matrix.

| Pick | Limit | What the plan does |
|---|---|---|
| osquery | A production `osqueryd` is a root LaunchDaemon. Some tables need root or Full Disk Access, which a managed Mac grants only through an MDM privacy profile (**documented**, osquery macOS deployment docs). F1 ran unprivileged with `-S`, so it shows only what a user process sees. | Keep osquery out of the doctor. The separate load sampler proposal still needs a permissions check. |
| osquery and the defaults applier | MDM configuration profiles can lock a preference. A `defaults write` to a managed key has no effect, and the doctor would report a false failure (**documented**, Apple configuration profile reference). | Keep the existing defaults checks. Managed preference detection remains outside this pilot. |
| topgrade | A LaunchAgent gets a minimal PATH and no interactive prompts. Casks that need a password, and `mas` without a signed-in App Store, fail (**documented**, launchd.plist(5) and topgrade docs). | The existing upgrade LaunchAgent sets PATH from the `launchagent-path` template; keep it. Mark password-needing casks to skip in `topgrade.toml`. |
| Homebrew | `brew pin` works for formulae only. Casks with `auto_updates true` update themselves and are skipped by `brew upgrade` unless `--greedy` (**documented**, `brew pin` and `brew upgrade` help). | Hold formulae with `brew pin`. Leave self-updating casks to their own updater, and track their versions in the doctor. |
| chezmoi | Runs as the user; it cannot write root-owned paths without `sudo`. SIP-protected paths are out of reach for every pick (**documented**). | Keep the `sudo pmset` power settings in [`macos.sh`](../macos.sh). The script skips them if `sudo -v` fails. |
| pueue | `pueued` runs in the user's launchd domain, so it needs no root. After a `kill -9` it loses track of running work (F2). | launchd keeps `pueued` alive, and the adapter checks for orphans before admitting work. |
| Nix (plan A) | Needs root, a `/nix` APFS volume, and the `nix-daemon` LaunchDaemon. Endpoint tools on a managed Mac may block all three. A macOS upgrade rewrites `/etc/zshrc` (**documented**, Nix installer docs). | Gate plan A on the managed-Mac pilot (#955). |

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

**F4. topgrade dry run (verified).** The fixture uses
`only = ["brew_formula"]`, `assume_yes = true`, and `ask_retry = false`.
The output was
`Dry running: /opt/homebrew/bin/brew update`, then
`… brew upgrade --formula -y`, then `Brew (ARM): OK`, with exit 0. topgrade
has no scheduler of its own, so the LaunchAgent stays.

**F5. Company overlay as a second chezmoi source (verified).** A company
source in its own Git repo wrote `~/.config/company/env.zsh`, with its own
config and state file. Tags were signed with a throwaway SSH key.

- `git tag -v v2` with the company key in the allowed signers: `exit=0`.
- Negative C, a tag signed by an unknown key: `exit=1`. Negative D, an
  unsigned tag: `exit=1`.
- Apply at `v2`: `apply v2: exit=0 -> export COMPANY_PROXY=v2`. The base
  file stayed `# theme=personal history=1000 editor=vim`.
- Rollback: checking out `v1` and applying again printed
  `rollback to v1: exit=0 -> export COMPANY_PROXY=v1`.
- Negative E, both sources write `.zshrc`: the company apply printed
  `company apply exit=0`, and `.zshrc` became `company zshrc`. Only the base
  `chezmoi verify` noticed, with `base verify exit=1`.

So signed tags and rollback work with plain Git and chezmoi, and the custom
signer code can go. Two sources do not see each other's files, so the
overlay needs a one-owner check: run the base `chezmoi verify` after the
company apply, and fail on any file both sources manage.

To reproduce, run `docs/upstream-consolidation/fixtures.sh`; see
[Appendix: reproduce](#appendix-reproduce).

## Options and owner time

The saving is the work these files caused in the last 90 days. The added
work is the glue each plan keeps, plus upstream update reviews.

| Option | One-time migration (estimate) | Runtime commits avoided per 90 days (measured) | Added recurring work (estimate) | Net (estimate) |
|---|---|---|---|---|
| Keep as is | 0 | 0 | 0 | 430 runtime commits per 90 days, 218 of them fixes |
| Thin mediator: pueue and company overlay | 2 PRs, about 4 to 8 owner hours | 38 (8.8%) | 1 pueue release per 90 days and glue maintenance | **saves about 32 commits per 90 days** |
| Adopt, plan B: five engines | 8 PRs, one per migration, about 16 to 32 owner hours | 60 (14.0%) | 65 upstream releases per 90 days from the six new upstreams (61 of them mise), checked by the weekly fixture job: at most 13 review runs, with owner time only when a fixture fails; plus glue fixes | **saves about 46 commits per 90 days** |
| Plan B plus scope cut | plus 5 PRs to remove or move features | 102 (23.7%) | same | **saves about 88** |
| Adopt, plan A: Nix | 22 to 37 PRs plus a pilot, about 54 to 148 owner hours; learning the Nix language | 110 (25.6%) | flake input updates, and repair after each major macOS upgrade (`/etc/zshrc` is rewritten): about 2 to 4 fixes per upgrade | **saves about 77**, if the pilot passes |
| Plan A plus scope cut | as above, plus 5 PRs | 140 (32.6%) | same | **saves about 107** |

Assumptions:

- Commit counts stand in for owner attention. Most commits are agent-made,
  but each one needs review and a CI wait.
- At an assumed 15 to 45 minutes of owner attention per commit, plan B saves
  about 12 to 35 hours per 90 days, and the thin mediator about 8 to 24.
- For net estimates, retain the original quarterly maintenance allowances
  of 6 commits for the thin mediator, 14 for plan B and 33 for plan A.
  Apply the same allowance with or without the scope cut.
- One-time hours assume 2 to 4 owner hours per migration PR (review, CI
  waits, one fix round). The Nix range adds the pilot and learning time.
- Update reviews count each upstream release in the last 90 days as one
  review (`health.py`, see the appendix).
- What would overturn this: if most of the avoided commits were one-off
  migrations (for example the Rust inventory work) rather than steady fixes,
  the saving would be about half.

### Retirement map

Measured with `retire_map.py` (see the appendix). "Removed" is measured:
the file lines at `d47936e4`. "Added" is an estimate of the glue, SQL, or
config that replaces them, so "Net" is an estimate too. Two rows have
fixture evidence, the heavy-run queue (F2) and the company plugin loader
(F3, F5). Together they retire an estimated 1,897 lines, 3.6% of 53,377.
F1 showed that queries work, but the coverage sample ruled out replacing the doctor.

| Feature | Removed | Added | Net | Takes the job |
|---|---:|---:|---:|---|
| Doctor: security checks | 0 | 0 | 0 | Keep the shell checks |
| Doctor: macOS defaults checks | 0 | 0 | 0 | Keep the existing preferences checks |
| Doctor: launchd drift and duplicates | 0 | 0 | 0 | Keep the drift script and duplicate detection |
| Doctor: managed-file and tool checks | 200 | 20 | 180 | `chezmoi verify`, `brew bundle check` |
| Heavy-run queue | 955 | 140 | 815 | pueue, plus the memory and orphan adapter |
| Work-URL Chrome routing | 493 | 30 | 463 | Finicky |
| App Store, npm, pnpm updates | 186 | 15 | 171 | topgrade steps |
| Node pin and upgrade | 198 | 10 | 188 | mise |
| Glove80 helper | 434 | 60 | 374 | keymap-drawer, blueutil |
| Load sampler | 131 | 20 | 111 | osquery scheduled query |
| Company plugin loader and signers | 1,332 | 250 | 1,082 | second chezmoi source, signed Git tags |
| **Plan B total** | **3,929** | **545** | **3,384** | 6.3% of 53,377 lines |
| Nix: defaults scripts | 630 | 120 | 510 | `system.defaults` |
| Nix: launchd scripts | 715 | 60 | 655 | `launchd.user.agents` |
| Nix: brew, apply state, uninstall | 520 | 80 | 440 | `homebrew` module, generations |
| Nix: plugin extensions | 626 | 40 | 586 | flake inputs |
| **Plan A total** | **6,420** | **845** | **5,575** | 10.4% |

The scope cut removes 6,602 lines in 30 files:

- local AI and its jobs;
- `dotfiles-telemetry`, at 1,811 lines the largest single file;
- `slack-draft`, the Kimi tools, the Claude remote-control job, and the
  native status guard;
- the Obsidian and home-theater modules.

These are cuts of features, not swaps to an upstream. Each one needs your
yes.

The owner decided on 2026-12-28
([#956](https://github.com/fyodoriv/dotfiles/issues/956)). Removed: the local
AI agent and loop, the pipx and aider module, the Obsidian module, and
`kimi-goal`. Kept: `slack-draft`, the local model manager, `kimi-usage`, the
Kimi goal guard, home theater, the native status guard, and telemetry.

## What would change the recommendation

1. **The Nix pilot passes on the managed company Mac.** If the installer and
   `sudo darwin-rebuild` work under the endpoint tools, and the setup
   survives one major macOS upgrade, plan A becomes the pick. It retires the
   defaults, launchd, brew, and overlay glue for good.
2. **The chezmoi overlay cannot carry a company edit to a shared file.**
   Today the company layer edits shell and managed settings. If feeding data
   into the base templates is not enough, the owned overlay code stays large,
   and Nix flakes win on that row.
3. **Reconsider the doctor only with new evidence.** The [coverage sample](#osquery-coverage-sample)
   fell below 50%. Reopen the pilot if equivalent queries reach 70%
   and a 14-day comparison can establish parity.
4. **Fleet remediation is Premium only.** The free tier gives policies and
   webhooks, not fix scripts. The company layer then keeps the fix map too.

## Upgrade script inventory

The five files in [#953](https://github.com/fyodoriv/dotfiles/issues/953)
totalled 389 lines before this change and 365 after it. The Topgrade template
grew by 9 lines, so the net reduction is 15 lines. The retirement map above
and `retire_map.py` measure the earlier research snapshot.

| File | Lines before → after | Caller | Replacement or reason to keep | Bats coverage in `tests/` |
|---|---:|---|---|---|
| `bin/dotfiles-pnpm-global-update` | 24 → 0 | Topgrade commands | The custom command checks the global manifest before updating. The built-in step can fail on an empty install. | `pnpm-global-update.bats` |
| `bin/dotfiles-mas-upgrade` | 98 → 98 | Topgrade commands | The bulk App Store step loses per-app exclusions, including plugin IDs, and cannot skip just the apps that need sudo. | `mas-xcode-upgrade.bats`, `plugin-extensions.bats` |
| `bin/dotfiles-npm-global-scripts` | 69 → 69 | Topgrade commands | Topgrade updates npm globals. A current but broken CLI still needs a version probe, an allowed reinstall and a second probe. | `npm-global-allow-scripts.bats` |
| `bin/dotfiles-node-upgrade` | 160 → 160 | `dotfiles upgrade --node` and the agentbrew doctor repair hint | A mise version pin cannot move the fnm default, CLI links, LaunchAgent plists and GUI PATH together or enforce publisher safe mode. | `dotfiles-node-upgrade.bats` |
| `lib/node-pin.sh` | 38 → 38 | Node switch and agentbrew doctor | Selecting Node in mise does not detect a stale plist or local Node link. | `dotfiles-node-upgrade.bats`, `module-agentbrew.bats` |

The existing schedule and runtime stay in place. The weekly plist calls
`launchagents/bin/dotfiles-upgrade` (2 lines) to exec the same
`bin/dotfiles-upgrade` (362 lines) used by `dotfiles upgrade` and
`dotfiles update`. It wraps Topgrade with locking, signed plugin updates
and success tracking. It calls `lib/topgrade-watchdog.py` (161 lines) to
stop a silent child and continue the run. See `tests/dotfiles-upgrade.bats`
and `tests/dotfiles-upgrade-plugins.bats`.

Git removes the old pnpm script on pull. Chezmoi ignores the source
`bin` directory. It replaces the old command in the managed Topgrade file
on apply. There is no separate pnpm job or installed copy to delete.
Keep fnm and direnv unchanged. No second Node manager or shell hook is needed.

## Rollout and rollback

Move one row at a time. The old path stays authoritative until the new one
passes its gate. Each step is one PR.

1. **Topgrade steps and mise** ([#953](#upgrade-script-inventory)). Topgrade
   now owns the guarded pnpm command. Keep the other scripts until the
   replacements pass their behavior tests. After pulling, run `dotfiles apply`
   and check `topgrade --dry-run` and the existing `node -v` pin. To roll
   back, revert the change and apply again.
2. **Finicky for work URLs.** Install Finicky, generate `finicky.js` from the
   current routing settings, and keep the old router for one week. Gate: 20
   work URLs open in the work profile. Rollback: switch the default browser
   back.
3. **pueue under `heavy-run`.** Keep the `heavy-run` command name. Make it a
   thin client that adds to a pueue group, plus the memory and orphan
   adapter. Gate: the F2 tests, including the crash case, pass in CI. The
   `heavy-run --status` output keeps its fields. Rollback: an environment
   switch sends runs to the old queue for 30 days.
4. **osquery for the doctor. Stop here.** Only 92 of 326 call sites (28.2%)
   have candidate SQL. Keep the shell checks and close [#952](https://github.com/fyodoriv/dotfiles/issues/952).
   The [coverage sample](#osquery-coverage-sample) fell below the 50% stop
   threshold, so skip the runner and the 14-day comparison.
5. **Glove80.** Swap to keymap-drawer and blueutil, and keep the slot glue.
6. **Company overlay.** Build the second chezmoi source with signed tags in
   a fork, as in F5. Gate: a company fixture applies packages, hosts, and
   policies; `git tag -v` passes; and the base `chezmoi verify` exits 0 after
   the company apply, so no file has two owners (F5-E). Rollback: check out
   the previous signed tag and apply (F5). Only then retire the plugin
   loader.
7. **Nix pilot** (plan A, optional). Run a separate account or VM on the
   managed Mac. Gate: install, rebuild, and one OS upgrade all pass.

Retirement gate for each old path: 30 days without a rollback. Then delete
the files, keep a pointer in the CHANGELOG, and remove their tests and plan
docs.

### osquery coverage sample

The 2026-12-28 sample covered 326 call sites (314 distinct ID templates).
It missed the 70% target. Preferences account for 52 of the 92 candidates.
The largest module, security, often checks which
command a shell selects under a specific PATH. File metadata cannot answer
that question. Likewise, a launchd plist on disk does not prove that a job
is loaded. The three proposed doctor migrations now contribute zero savings.

Counting the 79 PATH cases as matches would raise coverage to 171/326
(52.5%), above the 50% stop threshold. A file can exist while a shell
selects a different executable earlier in its search path. Some checks
also start a new shell or use a LaunchAgent’s PATH. Passing the resolved
command to SQL would leave the actual check in the shell. These 79 sites
therefore stay outside the numerator.

| Module | SQL candidates | Pass/fail sites | Share |
|---|---:|---:|---:|
| security | 31 | 184 | 16.8% |
| macos | 52 | 59 | 88.1% |
| resilience | 2 | 27 | 7.4% |
| git | 5 | 43 | 11.6% |
| workflow | 2 | 13 | 15.4% |
| **Total** | **92** | **326** | **28.2%** |

Run `python3 docs/upstream-consolidation/osquery-coverage.py` from the
repository root with commit `c70206961f17ba2b66acb055b612b1a82ec36bf5`
in the local Git history. The counter reads the five files at that commit
with `git show`, so later changes cannot alter the sample. The
[inventory](upstream-consolidation/osquery.tsv) has
three tab-separated fields per row — module, ID template and SQL or reason.
Rows follow each module's `doctor.sh` in source order. Count each call to
`check`, `check_advisory`, `check_defaults`, `check_managed` or
`check_symlink` once. Count loop bodies once regardless of installed tools.
Keep separate branches, including opposite three-finger drag settings.
Exclude `check_not_checked` because it reports a skip. For literal
pass/fail reports, evaluate the condition that led to the report.

This measures candidate coverage on osquery 5.24.1. It does not establish
live parity. Keep the doctor's eligibility checks. Bind named parameters
to the corresponding shell operands (paths, link target, Homebrew prefix,
mount point and policy flags) before evaluating SQL. Assume an unprivileged
user, readable metadata and scalar preferences of the declared type in the
any-host domain. Numeric comparison assumes a float preference, so a
string such as `03` is outside this sample. Map NSGlobalDomain to
`.GlobalPreferences`. F1 shows why
boolean rules accept `true` and `false` as well as `1` and `0`.
Each query returns one `pass` value. An expected false preference must
return **1** when it matches. A zero result or no row fails.

The optional `--verify` flag uses synthetic SQLite tables. It checks the
absent-item result for each query and exercises matching, wrong and missing
values for every `check_defaults` call. See the pinned upstream
[table definitions](https://github.com/osquery/osquery/tree/5.24.1/specs)
and [preference conversion](https://github.com/osquery/osquery/blob/5.24.1/osquery/tables/system/darwin/preferences.cpp).

## Scheduled updates

- **Upstream binaries:** Homebrew installs and updates them. The existing
  `com.dotfiles.dotfiles-upgrade` LaunchAgent runs topgrade on its schedule.
- **[Weekly compatibility check](ci-setup.md#weekly-upstream-check):** a
  hosted Mac tests chezmoi, Topgrade and mise. A failure updates one issue
  with the formula and version. The local upgrade pins that formula until the
  issue closes. pueue and osquery join this check when they are adopted.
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
| [#952](https://github.com/fyodoriv/dotfiles/issues/952) | Close the doctor pilot after the coverage sample (rollout 4) |
| [#954](https://github.com/fyodoriv/dotfiles/issues/954) | Prototype the company overlay as a second chezmoi source (rollout 6) |
| [#955](https://github.com/fyodoriv/dotfiles/issues/955) | Pilot nix-darwin on a managed company Mac (rollout 7, human step) |
| [#956](https://github.com/fyodoriv/dotfiles/issues/956) | Decide the scope cut for five low-value features (owner decision) |
| [#958](https://github.com/fyodoriv/dotfiles/issues/958) | Test new upstream releases weekly before the Mac upgrades |

## Appendix: reproduce

Run these from the repo root. They are research tools, not runtime code.
The retirement map and churn report match filenames and wildcards against
the Git tree at `d47936e4`. Later additions and deletions do not change the
totals. Use a clone that includes that commit and the preceding 90 days of history.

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
- **Maintainer health**: `python3 docs/upstream-consolidation/health.py`
  ([source](upstream-consolidation/health.py)).
- **Fixtures F1 to F5**: `bash docs/upstream-consolidation/fixtures.sh`
  ([source](upstream-consolidation/fixtures.sh)). It needs an Apple Silicon
  Mac with chezmoi and topgrade. It downloads the pinned pueue and osquery
  releases, checks their sha256 values, and runs every case under a
  throwaway HOME.

Fresh run on 2026-12-03, crash case:

```text
### F2 negative: daemon crash while a task runs (fresh daemon and state)
before crash: [('crashprobe', 'Running')]
after restart: [('crashprobe', 'Done')]
slot check: orphan pid 72724 alive=yes, queue: [('crashprobe', 'Done'), ('second', 'Running')]
RESULT: over-admission: 'second' runs while the orphan still holds the only slot
RESULT: the orphaned command kept running and finished
```
