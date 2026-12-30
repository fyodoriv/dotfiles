# Doctor Module Reference

`dotfiles doctor` runs health checks across modules. This document lists every module, what it checks, and what `--fix` can auto-repair.

**Profile and gate legend:**
- Modules under **Critical / Important / Performance / Cosmetic** headings reflect severity, not profile.
- Core modules run in both `core` and `full` profiles.
- Full-only modules run only when `profile: full`.
- On `profile: core`, checks for tools that only `full` installs are skipped unless the tool is installed: tmux and Ghostty (`terminal`), JetBrains IDEs and `~/.ideavimrc`, VS Code, agent-browser, Dock folders (`macos`), and the `extras` configs. A fresh core Mac then shows no failure for a tool it never installed.
- `enterprise` — requires `dotfiles enterprise on` (`is_enterprise: true`).
- `ai-tools` — requires `use_ai_tools: true` in chezmoi config.

## Quick start — most impactful checks

New to this repo? These checks deliver the highest value for team onboarding:

| Check ID | Module | Why it matters |
|----------|--------|---------------|
| `git.pull_rebase` | git | Sets `pull.rebase = true` — avoids merge commits on `git pull` |
| `macos.key_repeat` | macos | Fastest key repeat speed — essential for vim-style navigation |
| `ssh.agent_keychain` | ssh | macOS Keychain stores SSH passphrases — no re-typing after restart |
| `tools.fd` | tools | `fd` replaces `find` — faster, respects `.gitignore` |
| `tools.ripgrep` | tools | `rg` replaces `grep` — fast code search across large repos |
| `workflow.launchagent_sync` | workflow | Auto-commits dotfiles changes every 30 min — no manual syncing |
| `git.delta_pager` | git | `delta` as git pager — syntax-highlighted, side-by-side diffs |
| `macos.spotlight_exclusions` | macos | Stops Spotlight from indexing `node_modules`, `.git`, caches |

Repeat `--module` to run the selected modules in order. The same selection applies to `--fix` and each `--watch` pass.

`dotfiles doctor --module git --module macos --module ssh --module tools --module workflow`

## How checks work

| Function | What it does | Auto-fix |
|----------|-------------|----------|
| `check id desc test_cmd fix_cmd` | Runs `test_cmd`; if it fails, runs `fix_cmd` in fix mode | Only if `fix_cmd` is non-empty |
| `check_advisory id desc test_cmd` | Runs `test_cmd`; if it fails, reports a warning | None |
| `check_symlink id src dst` | Verifies symlink `dst → src` | Replaces stale links in place. Moves a regular file to the first free path (`dst.backup`, `dst.backup.1`, …) and reports the backup path. |
| `check_managed id src dst` | Verifies chezmoi manages the file | `chezmoi apply` on the target |
| `check_defaults id desc domain key expected type` | Verifies macOS `defaults` value | `defaults write` with the expected value |

If `chezmoi diff` fails during a managed-file audit, text and JSON
report its exit code. Repair mode leaves that file in place. Run
`chezmoi doctor` to inspect the setup.

When the first successful managed-file comparison reports a stale chezmoi
config template, Doctor shows one `chezmoi.config_template_stale` warning.
Run `chezmoi init` when you are ready to regenerate the config. Doctor
leaves regeneration to you, including in repair mode.

`fix_cmd` runs in a new process (`bash -c`). Use `export -f` for functions the repair calls, including helpers inside `$(...)` and their dependencies. Export the variables they read too. The doctor already exports `DOTFILES_DIR`.

For example, the local AI repairs export both `_opencode_bin` and `opencode_resolve_binary` so they use the same managed executable as the check. `tests/doctor-fix-functions-exported.bats` checks direct calls and deferred command substitutions in repair strings.

After a repair command succeeds, doctor runs the check again. It reports
`fixed` only when that check passes. A no-op command or a printed hint leaves
the check failed with `fix ran but the check still fails`. This applies to
command, symlink, managed-file, and macOS-default checks. The repair
verification call has a scoped `DOCTOR_VERIFY_REPAIR=true` flag; the
Amphetamine policy helper uses it to bypass its module-run preference
snapshot after a child process writes the preferences.

Read values that a repair can change inside `test_cmd`. For example,
use `'[ "$(git -C "$repo_dir" config --local core.fsmonitor)" = false ]'`.
The single quotes defer the Git query until each check runs. Saving the
value before calling `check` would make verification reuse the old setting.

`--module <name>` also finds modules from verified plugins and runs only the
selected module through the existing sandbox. Use `--module <plugin>/<name>`
when plugins share a module name. Core module names take priority. The
selection lives for one doctor process. `--list` lists selected plugin checks
without running their test commands. ID discovery uses list mode even when a
module is opted out, so existing override IDs remain valid.
IDs of checks removed by the scope cut (#956) stay known too
(`RETIRED_CHECK_IDS` in `bin/dotfiles-doctor`), so a saved override needs no edit.

Modules are sorted by severity: **critical** → **important** → **performance** → **cosmetic**.

**Dynamic checks**: some modules generate checks at runtime based on what's installed. For example, the git module creates one check per discovered repo in `$DOTFILES_REPOS_DIR`, and the workflow module creates one check per expected LaunchAgent. Modules marked "dynamic" add checks based on your environment.

## Severity tiers

Every module declares one of four severity tiers in `modules/<name>/severity`. Tiers control sort order in `dotfiles doctor` output and the cascading `--severity LEVEL` filter.

| Tier | One-liner | Modules |
|------|-----------|---------|
| **critical** | Security & safety — failures need immediate attention | `security`, `ssh`, `workflow` |
| **important** | Core developer config — should be correct for daily work | `agent-browser`, `agentbrew`, `chezmoi`, `chrome`, `editor`, `git`, `local-bin`, `memory`, `mise`, `personal-machine`, `resilience`, `shell`, `sync`, `upgrade` |
| **performance** | System performance — nice to have, not blocking | `macos`, `tools` |
| **cosmetic** | Personal preference — ok to skip | `claude`, `codex`, `enterprise`, `extras`, `home-theater`, `jetbrains`, `local-ai`, `orca`, `prompt`, `terminal`, `vscode`, `workspace` |

Filter usage:

```bash
dotfiles doctor --severity critical    # only critical (CI gating, fast)
dotfiles doctor --severity important   # critical + important
dotfiles doctor --severity performance # critical + important + performance
dotfiles doctor --severity cosmetic    # everything (the default when --severity is omitted)
```

Tiers cascade: `--severity LEVEL` runs LEVEL plus everything more severe. So `--severity critical` is the smallest, gating set; `--severity cosmetic` is the full audit.

For the per-tier rationale, decision rules, and the "what severity should my new module be?" guide, see [CONTRIBUTING.md § Module severity](../CONTRIBUTING.md#module-severity).

---

## Critical

### security (no auto-fix)

If Doctor reports the python.org framework, run
`dotfiles-remove-framework-python --user-only` in your own terminal.
It uses an installed uv-managed Python for pipx repair when available
and lists active config references that still need your review.
The command exits 1 when a pipx repair or the LaunchAgent environment
update fails.
An administrator can remove the system framework.

With `endpoint_hardening` off, Doctor skips the python.org framework
check and its project and pipx scans. With it on, Doctor warns about
project environments under `~/apps` that reference the framework.
`doctor --fix` leaves those environments intact. Use the project's
package manager to build a separate environment with a non-framework
Python. Verify its dependencies before retiring the old environment.

Runs as `dotfiles audit`. Uses direct pass/fail/warn calls (no `check()` wrapper).

The security module follows symbolic links when it checks permissions on
the SSH directory, config, detected private keys and sensitive files.
It compares the target's mode with the rules below.

| What it checks | Result |
|---------------|--------|
| `~/.ssh/` directory permissions = 700 | Fail if wrong |
| Private SSH key file permissions = 600 (per key) | Fail if wrong |
| `fd` available for SSH private-key enumeration | Warn if missing |
| `~/.ssh/config` permissions (600 or 644) | Warn if wrong |
| No global `ForwardAgent yes` in SSH config | Warn if present |
| Gitleaks checks tracked files with its defaults plus `.gitleaks.toml`. Scan errors appear as `security.no_secrets` failures in JSON output. Fixtures require explicit paths or `# dotfiles-secret-allowlist: reason` | Fail if found |
| No `.env` files tracked in git | Fail if found |
| Only the owner can access `~/.zshenv.secrets` and `~/.zshrc.local` when present | Warn on group or other access. Run `chmod 600` on the reported file. |
| Sensitive files not world-readable (`.netrc`, `.npmrc`, `.aws/credentials`, etc.) | Warn if readable |
| Git credential helper is not `store` (plaintext) | Warn if set |
| Git commit GPG signing enabled | Warn if not |
| Homebrew Mach-O bottles have an ad-hoc signature | Warn if unsigned or unverifiable |
| `security.agent_node_jobs_enabled`: with an approved agent Node (`DOTFILES_AGENT_NODE_BIN`), no `com.agentbrew.*` job that runs only that Node is disabled in launchd. A failure reads `com.agentbrew.check disabled while an approved agent Node exists`. Fix: `dotfiles-disable-blocked-node-automation`. | Fail if disabled |
| `security.deployed_la_locale`: deployed LaunchAgents of other owners (not `com.dotfiles.*`) that set `PATH` also set `LANG` or `LC_ALL`. One warning names them all. Fix each in its owning repo; dotfiles never edits them. | Warn if missing |
| `security.hooks_use_bootstrap`: every agent hook in `agent-hooks/` and `~/.config/dotfiles/hooks/` that calls `jq`, `grep`, `sed` or a similar tool sources `bootstrap-endpoint-path.sh` or runs through `with-endpoint-path.sh`. A sourced library whose callers set `PATH` (for example `agent-hooks/task-backend.sh`) carries the line `# dotfiles: sourced-library` and is skipped. `tests/agent-hooks-endpoint-bootstrap.bats` runs the doctor scan on a sample hook. It verifies that the doctor skips the marked library and flags the same file without the marker. | Fail if missing |

The Homebrew signature scan caches only successful results for 24 hours.
Cellar inventory changes, `DOTFILES_DOCTOR_REFRESH=1`, and
`dotfiles-adhoc-sign-bottles` invalidate or bypass the cache. Unsigned and
unverifiable scans are always repeated.

### ssh

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `managed.ssh` | SSH config managed by chezmoi | `chezmoi apply` |
| `security.ssh_permissions` | `~/.ssh/config` permissions = 600 | `chmod 600` |
| `ssh.sockets_dir` | Fresh installs create `~/.ssh/sockets` with mode 700 for OpenSSH connection sharing | Create the directory or restore mode 700. A symlink requires manual repair. |

### workflow (dynamic)

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `agent.*` | All deployed `com.dotfiles.*` LaunchAgents loaded | `launchctl load` |
| `spotlight.*` (11 dirs) | Dev directories (`~/apps`, `~/.cache`, `~/.npm`, `~/.yarn`, `~/.docker`, `~/.pyenv`, `~/.local`, `~/.config`, `~/Library/Caches`, etc.) have a `.metadata_never_index` marker **and** are out of the Spotlight index. The marker alone is not proof: on macOS 27, `~/apps` has it and is still indexed. The probe (`lib/spotlight-probe.sh`) runs `mdls -name _kMDItemFileName` on up to 3 direct children; `(null)` means not indexed. | `touch .metadata_never_index`. If the probe still finds an indexed item, you: open System Settings → Spotlight → Search Privacy, then add the named folder. |
| `spotlight.agent_worktrees` | `~/apps/tooling/wt` is a symlink to `wt.noindex`. Spotlight skips a `.noindex` folder; it ignores the `.metadata_never_index` marker there. Runs only when `~/apps/tooling` exists. | Rename `wt` to `wt.noindex` and link `wt` to it. Existing worktree paths keep working. If repair stops, back up both paths and check for a conflicting link or second directory. Preserve the active tree and move the conflict aside before retrying `dotfiles doctor --module workflow --fix`. |
| `launchagents.log_sizes` | Lists each regular file over 100 MB once, with its path and size. Reads stdout and stderr paths from installed `com.dotfiles.*` user agents and system daemons. | Advisory only. Investigate repeated errors. Trim in place while launchd holds the file open. |
| `launchagents.no_stale_plists` | No installed `com.dotfiles.*` plist differs from what its template renders now. A plist that is still older after an apply was written by an older version and the apply did not upgrade it. Skips jobs that settings turn off, jobs disabled in launchd and the agent Chrome job. Runs `dotfiles-background-parity --stale`. | Runs the LaunchAgent installer again, from the applied checkout only |
| `disk.agent_history` (advisory) | An installed weekly history job has missed fewer than two scheduled runs | Check that agentsview is running and its index is readable. Inspect the count-only job log. |
| `disk.free_space` (advisory) | The home volume has at least 10% free space. AI agents can fill a disk with scratch copies and build output in a week. | None. Run `agent-scratch-prune --dry-run`, then without `--dry-run`; then look at the largest folders. |
| `disk.repo_worktrees` (advisory) | Repos under `~/apps` and `~/apps/tooling` hold at most 40 agent worktrees in all. The count uses the same [scratch roots](what-gets-changed.md#scratch-cleanup-roots) as cleanup. Both exclude Orca workspaces under `~/orca/workspaces/`. Set `DOTFILES_ORCA_WORKSPACES_DIR` to change that root. | None. Run `agent-scratch-prune --dry-run`, then without `--dry-run`. It removes only clean, pushed worktrees idle for 7 days. |

Spotlight check count varies based on which directories exist on your machine.

Run `dotfiles-launchagent-drift` to compare loaded jobs with their plists.
If it reports `log-path`, render `StandardOutPath` and `StandardErrorPath`
in the plist source before repair. The check names the affected fields.
If the report says `loaded`, launchd still holds an older copy with the
literal path. Confirm the rendered plist before you reload the job.
Repair mode leaves jobs with either kind of log path error alone.

The tool check looks for `chezmoi` in the managed Dotfiles sync job,
`sysctl` and `ps` in the load sampler, and `git` in the hourly tooling sync job.
It also checks the power-settings watcher's file and process utilities, including `ps` and `pgrep`.
For the morning job it checks `dirname`, `mktemp`, `rm`, `tail`,
`date`, `df` and `awk` before repair.
The Chrome Dock guard and Chrome profile jobs use `dirname` at startup.
The Chrome profile job also needs `date` and `chezmoi`. The scratch cleanup
and upgrade jobs require `dirname` and their scheduled arguments (`--low-space`
and `--yes`, respectively).
The hourly check applies when the rendered HOME
matches this user and the default Agentbrew checkout has a `.git` directory.
An explicit or inherited checkout override needs a separate check. Repair also
needs proof that the launchd user domain has no inherited Bash startup file.

For each registered command, the check starts a clean Bash shell with only
HOME and the rendered PATH. If the plist omits PATH, it uses `/usr/bin:/bin`.
Bash looks up the registered names with `type -P` and checks for executable
files. It never runs the job or the tools it finds. This checks startup
dependencies only. It cannot verify tool versions or conditional work.
A `tool-path` finding names the first missing tool.
`tool-path-unverified` means the plist uses an unsupported script, environment,
or argument form. Both findings stop repair for that job.

---

## Important

### git (dynamic)

Read-only auth and scope checks share one lazy `gh auth status` result for
that module run. Fix mode probes again after each possible change. The
temporary output and exit code are cleared after the scope checks.
The doctor checks `repo` for private pull requests. Enable `gh_admin_scopes`
to check `workflow` for HTTPS pushes that change workflow files.
In Terminal, run `gh auth login -h github.com` to sign in. Check the active
account with `gh auth status -h github.com --active`. For a missing scope,
run `gh auth refresh -h github.com -s repo` or substitute `workflow`.
The doctor never starts interactive authorization.

After [setting up your Git config](onboarding.md#step-3-set-up-personal-git-config),
install the optional driver with `brew install mergiraf` and run
`dotfiles doctor --module git --fix`. To use it, add `*.json merge=mergiraf`
to a repository’s `.gitattributes`. Select other patterns as needed. See
[Mergiraf usage](https://mergiraf.org/usage.html#registration-as-a-git-merge-driver).

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `symlink.gitconfig` | `~/.gitconfig` symlinked to dotfiles | Create symlink |
| `symlink.gitignore` | `~/.gitignore_global` symlinked | Create symlink |
| `symlink.gitcommit` | `~/.gitcommit_template` symlinked | Create symlink |
| `symlink.git_editor` | `~/.git-editor` symlinked | Create symlink |
| `git.local_config` | `~/.gitconfig.local` exists (user name/email) | You create it without overwriting an existing file; see [onboarding](onboarding.md#step-3-set-up-personal-git-config). |
| `git.gitconfig_no_user` | Git can read the managed config and it has no direct `[user]` keys | Move identity keys to the local config. Repair unreadable or damaged files manually. Named subsections stay in place. |
| `git.private_patterns_compile` | grep accepts each configured private reference and email expression. Empty settings are skipped. | Correct the local `oss-readiness.env` file. |
| `git.xcode_license` | Xcode CLT license accepted (an unaccepted one breaks git, python3, clang, make) | None (run `sudo xcodebuild -license accept` yourself) |
| `git.pull_rebase` | `pull.rebase = true` | `git config --global` |
| `git.push_autosetup` | `push.autoSetupRemote = true` | `git config --global` |
| `git.pager_delta` | `core.pager = delta` | `git config --global` |
| `git.rerere` | `rerere.enabled = true` | `git config --global` |
| `git.diff_algorithm` | `diff.algorithm = histogram` | `git config --global` |
| `git.fetch_prune` | `fetch.prune = true` | `git config --global` |
| `git.rebase_autostash` | `rebase.autoStash = true` | `git config --global` |
| `git.fsmonitor_off` | `core.fsmonitor = false` | `git config --global` |
| `git.splitindex_off` | `core.splitIndex` not set | `git config --global --unset` |
| `git.maintenance_auto` | `maintenance.auto = true` | `git config --global` |
| `git.maintenance_scheduler` | Every primary checkout in `$DOTFILES_REPOS_DIR` and its `tooling/` folder is in `git config --global --get-all maintenance.repo`, and (when `launchctl` exists) `org.git-scm.git.hourly` is loaded with the arguments in its plist | Runs `bin/dotfiles-git-maintenance` (`git maintenance register` per unregistered repo, then `git maintenance start` from inside a registered repo, because `git maintenance start` also registers its current directory). Skipped when `git_maintenance` is false or `DOTFILES_GIT_MAINTENANCE=0`; apply stops Git's scheduled jobs and keeps repo registrations when opted out. |
| `git.mergiraf` | Mergiraf driver, name, and recursive mode are available in global Git config | Registers the driver in `~/.gitconfig.local` when Mergiraf is installed. Shows an install hint when it is missing. |
| `git.safe_aliases` | Git aliases avoid `git add -A` / `git add .` all-path staging | None |
| `git.safe_guard` | `git-safe` script is executable | `chmod +x` |
| `git.hooks_path` | `core.hooksPath` points to dotfiles | Sets the path in the local include. With `global_git_hooks: false`, doctor leaves shared and per-repository hook paths alone. |
| `git.worktree_fsmon.*` | Per-repo fsmonitor off (repos with worktrees) | `git config` per repo |
| `git.gh_protocol` | `gh` uses SSH protocol (if `gh` installed) | `gh config set` |
| `git.gh_env_token` | Shell `GITHUB_TOKEN` is unset or valid; fails when it gets HTTP 401 while the `gh` keyring login works | Manual: remove the export from `~/.zshenv.secrets` and use `gh auth login` |
| `git.gh_launchctl_token` | `launchctl` `GITHUB_TOKEN` (inherited by GUI apps) is unset or valid | `launchctl unsetenv GITHUB_TOKEN` |

### shell — full-only

Doctor checks the `~/.zshrc` link. It does not start an interactive shell
to verify `PATH`, `NODE_OPTIONS`, the open-file limit or `HOMEBREW_NO_AUTO_UPDATE`.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `symlink.zshenv` | `~/.zshenv` symlinked to dotfiles | Create symlink |
| `symlink.zshrc` | `~/.zshrc` symlinked to dotfiles | Create symlink |
| `managed.hushlogin` | `.hushlogin` managed by chezmoi | `chezmoi apply` |
| `shell.fzf_cached` | fzf init cache `~/.cache/zsh/fzf.zsh` is a file that is not empty | Regenerate cache; a failed run writes nothing; a link or folder is left as is |
| `shell.zoxide_cached` | zoxide init cache `~/.cache/zsh/zoxide.zsh` is a file that is not empty | Regenerate cache; a failed run writes nothing; a link or folder is left as is |
| `shell.zshrc_no_appends` | No installer lines appended to the tracked `home/zshrc` (`~/.zshrc` links to it) | Move the appended lines to `~/.zshrc.local` |

### editor

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `managed.editorconfig` | `.editorconfig` managed by chezmoi | `chezmoi apply` |
| `managed.npmrc` | Missing or changed required settings fail. Extra local settings warn by key only. | Review required settings manually. Doctor leaves the file untouched even with `--fix`. |

### tools

`brew_skip` and `brew.skip` accept the formula name or the command name.
For example, excluding `ripgrep` skips `tool.rg`, so doctor leaves it uninstalled.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `tool.fzf` | fzf installed | `brew install fzf` |
| `tool.eza` | eza installed | `brew install eza` |
| `tool.bat` | bat installed | `brew install bat` |
| `tool.fd` | fd installed | `brew install fd` |
| `tool.rg` | ripgrep installed | `brew install ripgrep` |
| `tool.zoxide` | zoxide installed | `brew install zoxide` |
| `tool.tree` | tree installed | `brew install tree` |
| `tool.htop` | htop installed | `brew install htop` |
| `tool.jq` | jq installed | `brew install jq` |
| `tool.gum` | gum installed | `brew install gum` |
| `tool.delta` | delta installed | `brew install git-delta` |
| `tool.fastfetch` | fastfetch installed | `brew install fastfetch` |
| `tool.gtimeout` | gtimeout installed (bounds doctor and hook timeouts) | `brew install coreutils` |
| `tools.docker_resource_saver` | Warning only. When Docker Desktop settings exist, Resource Saver is on and stops the idle VM within 30 minutes. A missing key counts as Docker's default (on, 5 minutes) | None (turn it on in Docker Desktop **Settings → Resources**) |

### plugins

Checks for each company plugin in `plugins.lock` (issue #145). A plugin that no
longer matches its lock (commit, tree hash, changed files, or capabilities) is
disabled, and this check prints the difference. Dev links print a warning.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `plugins.<name>.verified` | Checkout matches its `plugins.lock` entry | None (`dotfiles plugin update <name> <ref>` reinstalls the locked tag; a `--dev` link: remove it, then add it again) |
| `plugins.<name>.launchagents` | No pending plugin jobs missing from launchd | None (update the plugin with a corrected plist and run `dotfiles apply`) |
| `plugins.<name>.lint` | No exported secrets in shell fragments; no `@latest` or unpinned `npx -y` | None (`dotfiles plugin lint <name>` lists lines) |
| `plugins.<name>.blocked_software` | No software the plugin blocks is installed | None (uninstall the listed items) |
| `plugins.staging_clean` | No `.staging.*` folder (with an `owner.pid` of a run that is gone) is left by an add or update that died without its exit handler (SIGKILL, power cut); the description names the folder | None (`dotfiles plugin list` finishes or rolls it back, or says what to move by hand) |

### sync

If the install checklist, `auto_sync`, or launchd turns off scheduled sync,
both schedule checks report it as off on purpose. Unreadable preferences
fail the schedule checks. The worktree check still runs.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `sync.launchagent` | Sync LaunchAgent loaded and running | None |
| `sync.recent` | Latest sync ran within 2 hours and did not record a failure | None |
| `sync.clean` | No uncommitted dotfiles changes | None |
| `sync.pushed` | No commit on the default branch waits for a push (warning; reads local refs, never fetches) | None |
| `sync.older_commits` | Each sync commit in the review note reached its remote (warning; closed lines leave the note) | None |

### upgrade — full-only

If the install checklist, `auto_upgrade`, or launchd turns off scheduled
upgrades, both schedule checks report it as off on purpose. Unreadable
preferences fail the schedule checks.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `upgrade.launchagent` | Upgrade LaunchAgent loaded | None |
| `upgrade.recent` | Last successful upgrade less than 14 days ago | None |
| `upgrade.brew` | Homebrew installed | None |
| `upgrade.brew_formulae` | Homebrew formula kegs have install receipts and expected links. Unlinked `python@3.13`, `python@3.14`, `python@3.15`, and agentbrew kegs are expected when their managed replacements are in use. | None. Review the reported formulae before running `brew reinstall`, `brew postinstall`, or `brew link` in Terminal. |
| `upgrade.empty_cask_app` | An empty app in `/Applications` has a matching Homebrew backup after an interrupted upgrade | None. Run the printed command in Terminal. If macOS says `Operation not permitted`, turn on your terminal in **System Settings → Privacy & Security → App Management** first. |
| `upgrade.poetry_runs` | A non-uv `poetry` (official installer) still runs `--version`; only checked when one is on PATH | Moves the binary and `~/Library/Application Support/pypoetry/venv` aside to `*.bak` (no delete), then runs `uv tool install poetry` (`lib/poetry-repair.sh`). Only for a binary under `$HOME`; no fix when `uv` is missing. A second run is a no-op. |

Run `dotfiles doctor --full --module upgrade` after an interrupted Homebrew upgrade.
The check uses the app link in the Caskroom version directory to identify the
target. It skips ambiguous versions with multiple apps. For each match, the
printed `cp -npR` command copies the newest matching `.homebrew-backup-*`
into the empty folder without overwriting files or removing the backup.
Confirm the folder is still empty before you run it. Then rerun the check.

### mise

Checks the opt-in [`mise bootstrap` pilot](mise-bootstrap.md) (pinned mise
2026.12.2). `mise.bootstrap_status` is skipped until `dotfiles-mise adopt`
links `~/.config/mise/config.toml`; chezmoi remains authoritative during the
pilot.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `mise.preset_ownership` | `mise/config*.toml` and `mise/hooks/*` declare no agentbrew-owned paths (`~/.claude`, `~/.codex`, MCP config) | None (edit the preset) |
| `mise.bootstrap_status` | Adopted preset only: `dotfiles-mise status` (`mise bootstrap status --missing` + `settings status git --missing`) exits 0 | `dotfiles-mise apply` (installs pinned mise via `dotfiles-mise ensure` when missing) |

### agentbrew (core checks + conditional MCP checks)

Conditional MCP checks only run when the MCP server is present in `~/.config/agentbrew/state.yaml`.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `agentbrew.status` | Run `agentbrew status --ci` without the calling session’s `CLAUDECODE` flag. Drift and command failures still fail the check. | You can inspect drift in Terminal with `env -u CLAUDECODE agentbrew status --ci` and repair it with `env -u CLAUDECODE agentbrew status --fix`. |
| `agentbrew.cli_available` | agentbrew CLI available | None |
| `agentbrew.agentfile_exists` | `Agentfile.yaml` in dotfiles | None |
| `agentbrew.initialized` | agentbrew state initialized | `agentbrew init` |
| `agentbrew.global_agentfile` | Global Agentfile exists | `agentbrew sync` |
| `agentbrew.global_agentfile_in_sync` | `~/.config/agentbrew/Agentfile.yaml` equals the merge that apply writes (base, kept plugin layers, owner rules, local layer, model layer) | `dotfiles-agentfile-resync`: writes that merge, then runs the apply-time sync script in the background, one at a time (log `~/.local/share/dotfiles/logs/agentbrew-sync-fix.log`) |
| `agentbrew.claude_model_in_sync` | When this Mac has a Claude model choice, `~/.claude/settings.json` uses it. Passes without a choice, or with a `claude-code` entry in `modelOverrides`. Warns when `yq` or `jq` is missing | `dotfiles-agentfile-resync`. While its sync still runs, the doctor warns "queued" instead of "fixed" |
| `agentbrew.local_agentfile_valid` | `~/.config/dotfiles/Agentfile.local.yaml`, when present, is one document agentbrew can read, has no `hooks:` (also none through a YAML merge key), and uses lists for list keys. An unused key is a warning. [Local layers](agentbrew-setup.md#add-an-mcp-server-on-one-mac) | None (edit the file) |
| `agentbrew.plugin_agentfile_shared` | No company plugin Agentfile takes from the shared layer: no hook that would drop, replace, or weaken a shared agent hook, no `excludeAgents:`, no MCP server re-defined under a shared name, no `recommended: true`, no new `skillsOff:` name, no command or agent file named like a shared one in any letter case, no local skill that a `skills:` entry asks for (checked with the real `agentbrew agentfile merge`); apply skips such an Agentfile, and the description names the plugin and what it would take ([plugins.md](plugins.md#extension-points)) | None (fix the plugin, release a new tag) |
| `agentbrew.installed_agents_synced` | Every agent whose config folder exists (the parent of its skills folder, as agentbrew detects it) is synced, or the merged Agentfile lists it under `excludeAgents` on purpose. An old `excludeAgents:` entry leaves `detected: false` in `~/.config/agentbrew/state.yaml` until `agentbrew init` runs, so the agent silently misses the shared hooks and rules. The description names each such agent. | None: run `agentbrew init` to sync it, or ignore it on purpose by listing it under `excludeAgents:` in `~/.config/dotfiles/Agentfile.local.yaml` (the owner did this for `openhands`) |
| `agentbrew.env_*` | Atlassian URL and username, plus Jenkins settings | Check server settings |
| `agentbrew.mcp_servers_ready` | Agentbrew reports no unresolved MCP variables | Check [Keychain references](../README.md#mcp-credentials) |
| `agentbrew.memory_service_http` | Shared loopback memory MCP passes AgentBrew's stateful `initialize` → `notifications/initialized` → non-empty `tools/list` readiness contract when `use_ai_tools` is on and the memory MCP is registered | `agentbrew memory fix` |
| `agentbrew.memory_launchagent_identity` | Loaded memory LaunchAgent uses the canonical `com.agentbrew.mcp-memory` plist path and operator `HOME` | `agentbrew memory fix` |
| `agentbrew.memory_service_singleton` | No duplicate per-chat `mcp-memory-service` process is running beside the shared daemon | Stop the stale stdio memory server |
| `agentbrew.launchagent_node_pinned` | Every `com.agentbrew.*` plist and `~/.local/bin/node` use the Node that `~/.node-version` names (advisory; check in `lib/node-pin.sh`) | `dotfiles-node-upgrade $(cat ~/.node-version)` |
| `agentbrew.claude_no_npm_leftover` | No stale npm global `claude-code` install | Remove the npm package only if `~/.local/bin/claude` points into `~/.local/share/claude/versions/`, differs from the npm launcher and runs `--version` successfully |
| `agentbrew.board` | The [agent message board](https://github.com/fyodoriv/agentbrew/issues/2666) works, as `agent-board status --json` reports it: on, with a database that is not broken. It shows counts, never a post. A board that is off (`agentbrew config set agentBoard off`), or an agentbrew that has no board yet, is not a failure. It fails on a missing command or a board that did not install while the setting is on, on Python older than 3.10, and on a broken database | None (the failure names the next step) |

### memory

Delegates runtime ownership to AgentBrew. The compatibility module verifies that
the owning CLI is available and that its doctor passes, including MCP discovery,
behavioral bootstrap, schema, and backup health.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `memory.agentbrew_available` | AgentBrew CLI is available for memory lifecycle | Install AgentBrew and run `agentbrew memory enable` |
| `memory.agentbrew_doctor` | AgentBrew reports daemon, bootstrap, schema, and backups healthy | `agentbrew memory fix` |
| `memory.project_sync_advisory` | Claude project-memory metadata is current; global recall remains available when drifted | `agentbrew memory sync-projects` (AgentBrew's own metadata check, without the dotfiles stamp) |
| `memory.transport_compatibility` | AgentBrew can produce read-only transport evidence before a security migration | `agentbrew memory fix; then agentbrew memory transport-report --json` |

### agent-browser

On `profile: core`, the module runs only when the `agent-browser` CLI is installed.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `agent-browser.installed` | agent-browser CLI installed | None |
| `agent-browser.chrome_cdp` | Chrome CDP responsive on port 9223 | `ensure-chrome.sh` |
| `agent-browser.no_retired_chromes` | retired agent Chromes (9222/9224/9225) not installed | Unload and delete their plists |
| `agent-browser.config_cdp` | `~/.agent-browser/config.json` sets `"cdp": "9223"` | `dotfiles apply` |
| `agent-browser.temp_browser` | `bin/temp-browser` installed (one locked disposable browser) | None |
| `agent-browser.singleton_preflight` | singleton preflight helper installed | None |
| `agent-browser.reap_strays_helper` | stray target reap helper installed | None |
| `agent-browser.no_forwarded_launches` | launchd Chrome logs have no forwarded singleton launches | None |
| `agent-browser.no_stray_newtab_targets` | managed Chromes expose no stray blank/newtab targets (one is allowed with `chrome.keep_blank_window`); on failure, the agent gets a read-only review command | None |
| `agent-browser.remote_debugging_process_count` | Chrome remote-debugging process count stays at the managed threshold; only processes whose program is Chrome itself count, not a launcher in front of it | None |
| `agent-browser.profile_preflight_guard` | zshrc.ai-tools guards launchd-owned AGENT_BROWSER_PROFILE | None |
| `agent-browser.legacy_launchers_safe` | legacy agent-browser launch scripts do not launch managed profiles | None |
| `agent-browser.profile_dir` | Chrome profile directory exists | `mkdir -p` |
| `agent-browser.dashboard_theme` | agents Chrome themed ORANGE (port 9223) | `dotfiles-set-persistent-chrome-themes 9223` |
| `agent-browser.spotlight_excluded` | `~/.agent-browser` has the marker and the index probe finds no indexed child | The fix adds the marker. If still indexed, add `~/.agent-browser` in System Settings → Spotlight → Search Privacy. |
| `agent-browser.idle_timeout` | Idle timeout env var configured | None |
| `agent-browser.env_timeout` | Default timeout env var configured | None |
| `agent-browser.cdp_wrapper` | shell wrapper auto-uses `--cdp 9223` for default and dotfiles-assigned agent sessions | None |
| `agent-browser.focus_restore_helper` | `dotfiles-restore-focus-after-chrome` helper installed | None |
| `agent-browser.chrome_dock_guard` | `com.dotfiles.chrome-dock-guard` LaunchAgent installed (skipped when `chrome.dock_guard` is off) | None |
| `agent-browser.focus_restore_wired` | zshrc.ai-tools logs focus steals after agent-browser (never hides Chrome) | None |
| `agent-browser.restore_no_activate` | focus-restore helper never osascript-activates or hides Chrome | None |
| `focus.no_steal_open_flags` | `open -a` in bin/lib/launchagents uses `-g`, `--gj`, or `--background` | Fix offending script |
| `focus.no_osascript_activate` | no `to activate` in bin/lib/launchagents/macos-apps.sh | Fix offending script |
| `agent-browser.launchagent_headless` | managed Chromes use `--headless=new` at login | Reload LaunchAgents |
| `agent-browser.launchagent_silent_launch` | managed Chromes use `--silent-launch` at login; `--no-startup-window` with a debug port ignores the quit event and halts restart (#348) | Reload LaunchAgents |
| `agent-browser.launchagent_no_offscreen_position` | managed Chromes omit `--window-position` (prevents flash-quit loop) | Reload LaunchAgents after removing off-screen flags from plist templates |
| `agent-browser.launchagent_runatload` | agent-browser-chrome LaunchAgent has `RunAtLoad=true` | None |
| `agent-browser.agent_session_isolation` | agent contexts use a named agent-browser session | None |
| `agent-browser.agent_session_wired` | zshrc.ai-tools assigns AGENT_BROWSER_SESSION in agent contexts | None |

### chezmoi

Sweeps every chezmoi-managed symlink. Catches links left behind when the repo moves. Verifies every managed file against chezmoi's target state with `chezmoi verify`. Also checks the telemetry state file that `dotfiles apply` reads.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `chezmoi.telemetry_state_readable` | The telemetry state file is yours, readable and writable, or absent ([why](observability.md#telemetry)) | `chmod 600` on your own file; a file of another user needs `sudo chown` (the check prints the command) |
| `chezmoi.installed` | advisory — `chezmoi` on PATH | — (hint: `brew bundle`) |
| `chezmoi.managed_symlinks_valid` | The source and symlink inventory are available and all links resolve | `chezmoi apply --exclude=scripts` for broken links |
| `chezmoi.managed_symlinks_inventory` | advisory — warns if the inventory is unavailable or links are broken | — |
| `chezmoi.managed_symlinks_current` | `chezmoi status` succeeds and reports no symlink drift | `chezmoi apply --exclude=scripts` for drift |
| `chezmoi.managed_files_current` | Every managed file, symlink, and directory matches its target state (`chezmoi verify --exclude=scripts`) | — (report-only; see below) |

If the repo moved, check `chezmoi source-path`. If that folder is gone,
update `sourceDir` in your chezmoi config or run `chezmoi init`.
Both `core` and `full` install symlinks, so an empty list fails validation
for either profile. If `chezmoi managed` or `chezmoi status` fails, run
the command shown by doctor to see the error. Doctor only repairs links
when it finds a broken link or confirms drift.

`chezmoi.managed_files_current` excludes scripts because `run_before_` and
`run_after_` scripts run on every apply, so an unfiltered `chezmoi verify`
would always fail here even right after `dotfiles apply`. It has no auto-fix:
chezmoi asks before overwriting a changed file, which would stall behind
`--fix`'s hidden output or discard your edits. Run `chezmoi status
--exclude=scripts` and `chezmoi diff` to inspect the drift, then `chezmoi
apply --force` to take the dotfiles version or `chezmoi re-add <file>` to
keep yours.

The doctor also adds each `chezmoi doctor` result as `chezmoi.<check>`. `chezmoi.latest-version` asks GitHub, so its error (a rate limit, no network) is only a warning.

### local-bin

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `local_bin.dir_exists` | `~/.local/bin` exists | `mkdir -p ~/.local/bin` |
| `local_bin.on_path` | `~/.local/bin` is on `$PATH` | None (hint: `chezmoi apply`, then open a new shell) |

### personal-machine

Guards the one-time setup of a personal Mac.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `personal-machine.global_email` | Global git `user.email` is the owner's personal address (not blank, not a company address) | Writes it to `~/.gitconfig.local` |
| `personal-machine.dotfiles_clone` | `~/apps/tooling/dotfiles` is a checkout of the dotfiles repo on `feat/chezmoi` | `git clone` |
| `personal-machine.agentbrew_clone` | `~/apps/tooling/agentbrew` is a checkout of the agentbrew repo on `main` | `git clone` |

### resilience

Keeps agents recovering on wake and alive through network drops and terminal close: tmux, sleepwatcher (`~/.wakeup` → one quiet `network-watchdog` run per wake), the local-only Netdata monitor, and optional manual Amphetamine sessions. Setup wizard: `dotfiles-resilience-setup` (`--lid-close` only reports whether closing the lid sleeps the Mac). Without a terminal, the wizard prints the next steps and exits before probing tools. The read-only `--lid-close` report still works.

The process-scoped keep-awake manager and the periodic `network-resilience`
LaunchAgent were removed in #1389. `bin/dotfiles-retire-keepawake` reconciles
the manager's recorded `caffeinate -ims -w <pid>` children and removes the
retired plists. An active Amphetamine session with a pending marker needs
[review](troubleshooting.md). The script never
stops a user-owned `caffeinate` or Amphetamine session, and `keep_awake_tools`
still gates `sleepwatcher`.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `resilience.tmux_installed` | tmux installed | You: run `brew install tmux` |
| `resilience.agent_tmux_executable` | `agent-tmux` wrapper is executable | `chmod +x` |
| `resilience.sleepwatcher_binary` | sleepwatcher binary present | You: run `brew install sleepwatcher` in Terminal, then run `dotfiles apply` |
| `resilience.sleepwatcher_loaded` | sleepwatcher LaunchAgent loaded | You: follow the Terminal steps shown by doctor. If the plist is missing, the steps create it without replacing an existing file before loading it. |
| `resilience.wakeup_hook_exists` | `~/.wakeup` hook fires network-watchdog | You: run `dotfiles apply` to restore the hook |
| `resilience.network_watchdog_exec` | network-watchdog is executable | `chmod +x` |
| `resilience.network_watchdog_wake_only` | Checks wake recovery when `keep_awake_tools` is enabled. `~/.wakeup` runs `network-watchdog --quiet` once per wake. | You: run `dotfiles apply` to repair the hook and retire the old network job |
| `resilience.headless_chrome_under_heavy_run` | Headless Chrome main processes outside a `heavy-run` parent stay at or under `HEADLESS_UNLOCKED_MAX` (default 3), counted by `bin/headless-chrome-unlocked` (advisory) | None (hint: start browser test runs as `heavy-run --browser <command>`; the warning names each starter command, project and git hook) |
| `resilience.keepawake_retired` | Retired keep-awake manager has no remaining job or owned assertion (`bin/dotfiles-retire-keepawake --check`) | `bin/dotfiles-retire-keepawake` |
| `resilience.netdata_config` | Netdata static config binds `127.0.0.1` read-only API, telemetry/crash reports off, no cloud claim, unprivileged boot plist (`bin/dotfiles-netdata-setup --check`) | `bin/dotfiles-netdata-setup` |
| `resilience.netdata_loopback_api` | Running Netdata is unprivileged, listens on loopback only, and serves fresh CPU/load/memory/swap/disk charts (`bin/dotfiles-netdata-setup --verify`); passes when Netdata is not started yet | None (You: `dotfiles-netdata-setup --boot-steps` in Terminal) |
| `resilience.netdata_running` | advisory — Netdata boot daemon is running as your user | — (You: `dotfiles-netdata-setup --boot-steps` in Terminal; needs your password once) |
| `resilience.mas_installed` | Optional `mas` App Store CLI installed (advisory) | You: run `brew install mas` for the CLI, or use the App Store directly |
| `resilience.amphetamine_installed` | Amphetamine.app installed (advisory) | You: install it from the App Store, then run `dotfiles-resilience-setup` in a terminal |
| `resilience.amphetamine_stale_single_use` | advisory — no stale Amphetamine Single-Use assertion (12h+) | — (hint: end the Amphetamine session) |
| `resilience.amphetamine_managed_session_policy` | Amphetamine has no generic trigger or automatic session | Saves your preferences once, then applies the managed session policy. Skipped when `keep_awake_tools` is off |
| `resilience.amphetamine_sync_tool` | `dotfiles-amphetamine-sync` executable | `chmod +x` |
| `resilience.amphetamine_sync_in_sync` | Amphetamine preferences match `data/amphetamine-prefs.json` | Skipped when `keep_awake_tools` is off. Run `dotfiles-amphetamine-sync diff`. If macOS blocks access, you can grant Full Disk Access to the app running the command in System Settings → Privacy & Security → Full Disk Access, then retry. For drift, use `export` to save local settings or `apply` to restore saved settings. A container that macOS blocks, or a read that times out, is reported as not checked, not as drift. |
| `resilience.agent_wake_recover_script` | `dotfiles-agent-wake-recover` executable | `chmod +x` |
| `resilience.wakeup_agent_recover` | `~/.wakeup` runs `dotfiles-agent-wake-recover` | `dotfiles apply` |
| `resilience.ac_idle_timers_normal` | AC sleep equals [`ac_sleep_minutes`](home-theater.md) and AC disk sleep is 10 min. Skipped when `macos_preferences` is off or `macos_groups_off` includes `power` | `sudo pmset -c ...` |
| `resilience.pmset_tcpkeepalive` | Advisory for TCP keepalive. Skipped when `macos_preferences` is off or `macos_groups_off` includes `power` | — (hint: `sudo pmset -a tcpkeepalive 1`) |
| `resilience.ulimit_sufficient` | `ulimit -n` is at least 4096, here or in a fresh interactive shell (a `launchd` job starts at 256) | None (hint: raise `ulimit -n` in `~/.zshrc`) |
| `resilience.launchd_maxfiles` | advisory — launchd maxfiles soft limit is at least 4096 | — (hint: `dotfiles-launchd-maxfiles` in a human terminal; needs sudo once) |
| `resilience.native_arm64_shell` | advisory — shell runs natively, not under Rosetta, on Apple Silicon | — |
| `resilience.node_native_arch` | advisory — active node is arm64-native on Apple Silicon | — |

---

## Performance

Power Protect readiness is reported by `resilience.amphetamine_power_protect`.
It warns on Apple Silicon when keep-awake tools and Amphetamine are in use
but either upstream installation file is absent:
`~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt` or
`/private/etc/sudoers.d/amphetamine_powerProtect`.
`AMPHETAMINE_POWER_PROTECT_CONFIG` overrides the administrator-file path for
an alternate installation or a test fixture. The check reads file presence
only. It does not install files, read the administrator policy contents, or
prove agent work continues with the lid closed. The
[upstream installer guide](https://github.com/x74353/Amphetamine-Power-Protect)
explains installation; physical uptime needs a separate controlled test.

#### CPU budget and do not oversubscribe

Parallel agent work needs one CPU budget. Idle hardware wastes money. A gridlocked Mac wastes more.

- **Target: 70% CPU.** Run up to about `floor(cores x 0.70)` heavy jobs at once. On 10 cores, that is 7.
- **Ceiling: 80%.** Go up to 80% only for a short, deliberate burst. Never above it.
- **Measure effective work, not the job count.** Count active model subprocesses and finished PRs. A rising job count with falling output means you passed the saturation point.
- **Gridlock signal:** load average at or above `cores x 4` while active subprocesses fall toward zero. Halve the job count at once.
- **No autoscaler.** Do not build a controller that ramps jobs. Use a fixed per-host number, measured once. Heavy commands go through `heavy-run`, which already queues them; never raise its slot counts without the owner's yes.
- **OS throttles make a budget unreachable.** A LaunchAgent with `ProcessType=Background` or `Nice > 0` is QoS-throttled. A launchd soft file limit of 256 starves concurrency (see `resilience.launchd_maxfiles`). Check these before you blame the budget.

### macos

`check_defaults` checks auto-fix via `defaults write`; special checks cover other system settings.

Runs only when the `macos_preferences` setting is on (default `owner_machine`), so `dotfiles doctor --fix` never changes a preference a new user did not opt into. `--list` still records its check IDs.

Doctor respects `macos_groups_off`. It matches each defaults key to the core,
visual or app group in `data/macos-defaults.json`. It also skips the corresponding
power, Dock folder and trackpad checks when their groups are off.

The macOS doctor checks `macos.dock_auto_swoosh` on every profile to keep background activation on the current Space. The full profile also checks `macos.dock_bottom_right_corner`, which keeps the bottom-right hot corner inactive.

| Category | Check IDs | Count | What it verifies |
|----------|-----------|-------|-----------------|
| Animations | `macos.window_animations`, `scroll_animations`, `resize_time` | 3 | Window/scroll animations disabled |
| Keyboard | `key_repeat`, `initial_key_repeat`, `press_and_hold`, `autocorrect`, `autocapitalize`, `smartquotes`, `smartdashes`, `period_substitution`, `text_completion` | 9 | Fastest key repeat, no auto-correct/smart-quotes |
| Dock | `dock_autohide`, `dock_autohide_delay`, `dock_launch_anim`, `dock_minimize`, `dock_mru`, `dock_recents`, `dock_expose_speed`, `dock_auto_swoosh`, `dock_bottom_right_corner` (full only) | 8-9 | Instant autohide, no animations, current Space preserved |
| Finder | `finder_hidden_files`, `finder_pathbar`, `finder_statusbar`, `finder_folders_first`, `finder_extensions`, `finder_no_anim`, `finder_ext_warning`, `finder_search_scope`, `finder_column_view`, `finder_desktop_icons` | 10 | Show hidden files, path bar, all extensions, desktop icons |
| DS_Store | `no_ds_store_network`, `no_ds_store_usb` | 2 | No .DS_Store on external volumes |
| Screenshots | `screenshot_type`, `screenshot_shadow` | 2 | PNG format, no shadow |
| Input | `mouse_speed`, `trackpad_speed`, `tap_to_click`, `three_finger_drag` | 4 | Speed settings, tap-to-click |
| System | `app_nap`, `crash_reporter`, `save_to_disk`, `expand_save`, `no_quarantine`, `password_after_sleep`, `password_after_sleep_delay`, `screensaver_idle_time`, `pmset_display_sleep_15`, `pmset_battery_sleep_15`, `pmset_battery_disk_sleep_15`, `tiling_edge` | 12 | App Nap off, save to disk, 15-minute idle lock, Gatekeeper quarantine off. On a Mac without a battery, the two `pmset_battery_*` checks say "not checked" and display sleep is checked on AC power only |
| Dock folders | `dock_applications`, `dock_downloads` | 2 | Applications grid + Downloads stack (requires dockutil; full profile only) |
| Dock reset | `dock_no_static_only` | 1 | Dock not in static-only mode |

---

## Cosmetic

### jetbrains (conditional)

On every profile, an IDE settings folder counts only when its app is in `/Applications` or `~/Applications` (`JETBRAINS_APP_DIRS` overrides the list): no profile installs JetBrains IDEs, and folders left by an uninstalled IDE can never pass the plugin checks. Recommended plugins are checked only when an IDE is installed. On `profile: core`, `symlink.ideavimrc` is skipped.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `symlink.ideavimrc` | `~/.ideavimrc` symlinked to dotfiles | Create symlink |
| `symlink.ws_vmoptions` | WebStorm vmoptions symlinked (if WebStorm installed) | Create symlink |
| `symlink.ws_properties` | WebStorm idea.properties symlinked | Create symlink |
| `jetbrains.keymap` | WebStorm keymap installed | None |

### terminal

On `profile: core`, the tmux and Ghostty checks are skipped (core installs neither).
On full, Doctor skips personal tmux, IdeaVim and Ghostty targets under
[Yours first](what-gets-changed.md#yours-first). Apply handles backups before switching.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `tool.tmux` | tmux installed | `brew install tmux` |
| `symlink.tmux` | `~/.tmux.conf` symlinked to dotfiles | Create symlink |
| `apps.no_rosetta_override` | Managed work apps lack `LSArchitecturePriority=x86_64` | Clear overrides via `chezmoi apply` / doctor `--fix` |
| `tool.ghostty.arch` | Ghostty not forced to x86_64 Rosetta | Clear Ghostty `LSArchitecturePriority` |
| `managed.ghostty` | Ghostty config managed by chezmoi | `chezmoi apply` |

### prompt

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `tool.starship` | Starship installed | `brew install starship` |
| `managed.starship` | `starship.toml` managed by chezmoi | `chezmoi apply` |

### extras — full-only

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `tool.dockutil` | dockutil installed | `brew install dockutil` |
| `managed.gradle` | Private `gradle.properties` with missing defaults added and local values preserved | `chezmoi apply` |
| `managed.lazygit` | lazygit config managed by chezmoi | `chezmoi apply` |
| `managed.tigrc` | `.tigrc` managed by chezmoi | `chezmoi apply` |

### chrome

The chrome module enforces Work-profile routing on **two complementary axes**:
`chrome.default_profile` handles **cold launches** by patching `Local State`
(`bin/chrome-enforce-profile`), while `chrome.chromework_router` +
`chrome.default_browser` handle **already-running Chrome** and system
LaunchServices by routing every http(s) URL through
`~/Applications/ChromeWork.app` (`bin/chromework-install`). Both axes are
reasserted hourly by `com.dotfiles.chrome-profile` via `bin/chrome-heal`
(and on every `/ship-it` Step 12 `dotfiles doctor --module chrome --fix`).
`dotfiles apply` installs that LaunchAgent only on an enterprise Mac
(`is_enterprise`). Enterprise-only for the Work-profile checks — they need the configured
`work_email_domain` to detect which profile dir is Work. The three `defaults`
checks skip Chrome preferences when `macos_preferences` is off. This setting
leaves profile routing unchanged.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `chrome.default_profile` | Chrome opens with Work profile on cold launch (enterprise only) | `chrome-enforce-profile` |
| `chrome.chromework_router` | ChromeWork URL router routes links to Work profile, runs open-url synchronously and survive-handoff activation (enterprise only) | `chromework-install --force` |
| `chrome.default_browser` | ChromeWork is system default browser for http(s) — auto-reasserted on apply/heal (enterprise only) | `chromework-install` |
| `chrome.devtools` | Chrome DevTools always available | `defaults write` |
| `chrome.full_urls` | Full URLs shown in address bar | `defaults write` |
| `chrome.swipe_nav` | Swipe navigation disabled | `defaults write` |

### codex

Checks the CLI executable path, the `~/.local/bin/codex` link used by
GUI apps, valid
TOML config, executable `CODEX_CLI_PATH` entries, writable hooks, and the
ChatGPT.app GUI host. A core Mac without a Codex install or config skips this module. An explicit `use_ai_tools: false`
also skips an absent CLI on a full profile; an existing broken link still gets
diagnosed. Sign-in and
the GUI app are advisory; config and hook files remain owned by agentbrew.

`codex.agent_access` checks the network settings in `~/.codex/config.toml`.
`codex.network_proxy` checks whether `features.network_proxy` is present,
including when it is set to false. It reads `$CODEX_HOME/config.toml` if you set a
custom Codex home. Both results cover local config only.

ChatGPT Work supplies a network policy for each command. If a Work
command loses network access, ask the affected chat to run this line with
the same permissions as the failed command.

```sh
printf 'CODEX_SANDBOX_NETWORK_DISABLED=%s\n' "${CODEX_SANDBOX_NETWORK_DISABLED-unset}"; curl -q -sS --max-time 10 -o /dev/null -w 'GitHub HTTP %{http_code}\n' https://github.com/
```

- `CODEX_SANDBOX_NETWORK_DISABLED=1` means Codex reports disabled
  networking for that command.
  [Codex command launcher](https://github.com/openai/codex/blob/7857ec4a9a47441a88d2b93175523b326a022291/codex-rs/core/src/spawn.rs#L104-L105).
- An HTTP status shows that curl got a response. `000` means no HTTP status
  arrived. Use curl's error message to see where the request stopped.

Use `dotfiles doctor --full --module codex` to execute the version and
sign-in probes (sign-in is bounded to two seconds). Routine audits use local
file checks to stay within the module's 500 ms budget. `--list` includes the
full-only check IDs, and overrides work for those IDs without `--full`.

The full audit reuses the installed version for `codex.update`. If npm
lists a newer stable release, the doctor suggests
`dotfiles-install-codex --upgrade`. Even with `--fix`, you choose when to
upgrade. The doctor caches a valid npm version for six hours and gives
`npm view @openai/codex version` 700 ms to respond on a cache miss.
It skips the comparison in npm offline mode (`npm_config_offline=true`)
or when either version is unavailable or unrecognized.

For native runtime diagnosis, use `codex doctor --json`. The
[upstream boundary decision](https://github.com/fyodoriv/dotfiles/blob/293cf8af88f4648020c9c2562d1eb855419a2874/docs/plans/replace-relocate-codex-readiness.md)
records its current coverage and the machine checks that remain here.

`--fix` runs `dotfiles-install-codex` for a missing CLI or link. The helper
installs `@openai/codex` into the current npm prefix and preserves owner files
at the link destination. `dotfiles apply` invokes it when `use_ai_tools` is
true; `dotfiles-node-upgrade` invokes it on the selected Node when AI tools are
enabled or the user already has a Codex link. Use
`dotfiles-install-codex --upgrade` to update. Never link the terminal CLI to
ChatGPT.app's bundled CLI. Install the GUI with `brew install --cask chatgpt`.

### orca (conditional)

Run `dotfiles doctor --module orca`. The module stays silent without
`/Applications/Orca.app`. Set `DOTFILES_ORCA_APP` for a different location.
All five checks give advice only, even with `--fix`.

| ID | What it checks |
|----|----------------|
| `orca.version` | Reports the bundle version from Info.plist without launching the app. |
| `orca.cli` | Looks for an executable `orca` on PATH. |
| `orca.hooks` | Runs [orca-hook-check](agent-hooks.md#orca-hooks-in-the-shared-hook-files) with `--no-probe`. Both Claude and Codex need Orca hooks, one per registered event. |
| `orca.runtime` | Checks for a regular file with mode 600 using metadata alone. If the runtime file is absent, start Orca and retry. |
| `orca.trust` | Counts checkouts that lack Codex trust without printing paths. Doctor ignores folders without a `.git` file or directory and skips this check if none remain. A trusted main checkout covers linked worktrees unless a worktree explicitly refuses trust. Requires Python 3.11 or later. |

Doctor respects `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and
`DOTFILES_ORCA_WORKSPACES_DIR`. Review projects before granting trust.

### claude — full-only · `ai-tools`

Doctor skips this module when `use_ai_tools` is `false`, `claude` is absent
from `PATH`, and `~/.local/bin/claude` is missing. A broken link at that
path still triggers checks.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `claude.settings_mcp_allowed` | MCP server allowed in settings | `agentbrew sync` |
| `claude.settings_json` | A nonempty `~/.claude/settings.json` contains exactly one JSON object | [Restore a valid copy and run `dotfiles apply`](model-configuration.md#invalid-claude-code-settings) |
| `claude.env_pins` | `~/.claude/settings.json` env has the owner's approved guard limits (`dotfiles guard-limits`; [details](model-configuration.md#raising-the-guard-limits-owner-approval)) or these defaults: `AGENT_GUARD_AGENT_MAX=10` (agent-usage-guard limit on agents running at once), `AGENT_GUARD_AGENT_TOKENS_MAX=25000000` (its subagent token budget per window), `AGENT_GUARD_DEPTH_MAX=2` (agent-usage-guard allows depth 2), `AGENT_GUARD_LIMIT_ASK_PERCENT=95` and `AGENT_GUARD_LIMIT_DENY_PERCENT=98` (agents run until a plan window is 95% used), `AGENT_GUARD_ROLLING_MAX=40` (agent starts per 10 minutes) and `CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000` (compact before the guard's 300k warning) and `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` (agent teams on) | `.chezmoiscripts/run_after_claude-settings-env.sh` (also runs on every apply) |
| `claude.guard_limits_approved` | Warns when `~/.config/dotfiles/guard-limits.env` holds a value that no `decision=approved-*` line in `~/.local/state/dotfiles/guard-limits.log` gave (`dotfiles guard-limits check`; [details](model-configuration.md#raising-the-guard-limits-owner-approval)). A default value or a missing file passes | None: restore the approved values or delete the file; the owner runs `dotfiles guard-limits set` |
| `claude.disabled_plugins` | Plugins in `claude_disabled_plugins` (default `prisma@synced`) are `false` in `enabledPlugins` | `.chezmoiscripts/run_after_claude-disabled-plugins.sh` (also runs on every apply) |
| `claude.shadowed_skills` | Each account-synced (`anthropic-skills:<name>`) or Claude Desktop (`<plugin>:<name>`) copy of an agentbrew skill is `"off"` in `skillOverrides`, and no key the script recorded stays `"off"` after its agentbrew twin is gone | `.chezmoiscripts/run_after_claude-shadowed-skills.sh` (also runs on every apply) |
| `claude.mods` | Mods in `claude_mods` are enabled as `<mod>@agentbrew-mods` | `.chezmoiscripts/run_after_claude-mods.sh` (also runs on every apply) |
| `claude.no_context7_mcp` | No `context7` MCP server key in `~/.claude.json`, the Claude Desktop config, `~/.codex/config.toml`, opencode, or the generated VS Code settings | No auto-fix: the line names the file; remove the entry, then `agentbrew sync` |

Organization-specific Claude checks (e.g. cloned-MCP-repo verifications) live in a company plugin's `contributes.doctor_modules` (see [plugins.md](plugins.md)).

### local-ai (conditional)

Local inference stack: Ollama (`:11434`) serves local text models. OpenCode 1 uses `opencode serve` on `:4096`. Apps reserve models in `.agents/local-models`. [`local-models`](../README.md#local-ai-models) reports stale reservations and handles model cleanup. In-process MLX for image models in other apps is outside this text-engine policy. The module runs only when `local_ai_agents` is on (default: `use_local_ai` or `owner_machine`).

OpenCode 2 starts its shared service on demand. Doctor reports a stopped
service as off on purpose and fails when the status probe reports an error.
The readiness command uses the managed service for OpenCode 2. It checks the
legacy LaunchAgent, plist, and port only for OpenCode 1 when the profile and
launchd permit it. [OpenCode service docs](https://www.open-code.ai/en/errors)

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `local-ai.engine_installed` | Ollama installed | `local-models ensure` |
| `local-ai.single_engine` | Advisory for an extra unsupported text engine | None. The owner chooses whether to remove it. |
| `local-ai.opencode_installed` | `opencode` binary present | opencode install script |
| `local-ai.opencode_signature_valid` | `opencode` code signature is valid | `codesign --force --sign -` |
| `local-ai.opencode_serve_agent_loaded` | OpenCode 1 LaunchAgent registered or OpenCode 2 shared service discovered | `launchctl bootstrap` for OpenCode 1, `opencode service start` for OpenCode 2 after a probe failure |
| `local-ai.inference_api_responding` | Ollama API responds on `:11434` | None (check the Ollama app login item) |
| `local-ai.opencode_serve_api` | OpenCode 1 responds on `:4096` or OpenCode 2 reports a ready service | `launchctl kickstart -k` for OpenCode 1, `opencode service start` for OpenCode 2 after a probe failure |
| `local-ai.reserved_models_present` | Each reserved size in the health-check scope is installed and uses the current version. | Run `local-models check --active-checkouts` for the pull command. |
| `local-ai.model_families` | Reserved sizes can coexist. An extra size of the current version gets a note before the cleanup deadline. Unknown ages, overdue sizes, older versions, missing current models and stale references still fail. Embedding, vision, guard and fine-tuned models stay outside chat families. | Review `local-models status --active-checkouts` and follow the [migration steps](../README.md#change-a-managed-model). |
| `local-ai.no_unreserved_models` | No unreserved model qualifies for scheduled cleanup. Extra sizes wait `local_models_prune_days` (default 14). Older versions skip the wait. This advisory skips checks at `0`. | Preview with `local-models prune`. |
| `local-ai.oc_alias` | Managed `oc` executable is available on the doctor's PATH | None (hint: `dotfiles apply`) |
| `local-ai.oc_legacy_alias` | Shell files contain no possible legacy attach alias (advisory; a later definition or condition may override it) | None (hint: check the effective alias) |
| `local-ai.opencode_tools_enabled` | `opencode.json` has an Ollama model with `tools: true` | None (hint: edit `~/.config/opencode/opencode.json`) |
| `local-ai.opencode_mcp_format` | `opencode.json` MCP entries use the type + command-array schema | None (agentbrew owns `~/.config/opencode/`) |
| `local-ai.kimi_orca_goal_guard` | Kimi `PreToolUse` goal-mode guard wired in `~/.kimi-code/config.toml` for Orca chats | `run_after_agent-hooks.sh` + `run_after_kimi-orca-goal-guard.sh` |

### home-theater — full-only, opt-in

Runs only when chezmoi data has `home_theater: true`. The TV check runs only when `samsung_tv_host` is set. Setup guide: [home-theater.md](home-theater.md).

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `tool.plex-media-server` | Plex Media Server installed | None (hint: `brew install --cask plex-media-server`) |
| `home_theater.plex_running` | Plex answers on `127.0.0.1:32400/identity` (`PLEX_URL` overrides) | `open -a 'Plex Media Server'` |
| `tool.vlc` | VLC installed | None (hint: `brew install --cask vlc`) |
| `home_theater.vlc_default_mkv` | `.mkv` opens in VLC | `duti` sets VLC for `.mkv`, `.avi`, `.webm` |
| `home_theater.no_sleep_on_ac` | AC sleep equals `ac_sleep_minutes`, by default `0` = never (Plex stops when the Mac sleeps) | None (hint: `sudo pmset -c sleep 0`) |
| `home_theater.tv_wired` | Samsung TV reports `networkType: wired` on `:8001/api/v2/` (advisory: never a failure) | None (plug in Ethernet) |

### vscode (dynamic)

VS Code settings, keybindings, and extensions from `vscode/`. On `profile: core`, the module runs only when the app is installed (`VSCODE_APP` overrides its path). Adds one check per extension in `vscode/extensions.txt` (plus an overlay list when present).

Read-only audits list installed extensions once for that module run. Each
extension keeps its own check. The snapshot is cleared at the end and refreshed
on the next run; fix mode rereads the list so extension packs are visible to
later checks in the same run.

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `vscode.installed` | VS Code installed | None |
| `vscode.cli` | `code` CLI available | None |
| `vscode.symlink.settings` | `settings.json` symlinked into `User/` | Symlink from dotfiles source |
| `vscode.symlink.keybindings` | `keybindings.json` symlinked into `User/` | Symlink from dotfiles source |
| `vscode.font.jetbrains_mono_nerd` | advisory — JetBrainsMono Nerd Font available | — (hint: Brewfile cask) |
| `vscode.extension.<slug>` | Each listed extension installed | `code --install-extension` |

### enterprise

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `enterprise.aws` | AWS CLI installed | `dotfiles-install-aws-gcloud --aws` |
| `enterprise.kubectl` | kubectl installed | `brew install kubernetes-cli` |
| `enterprise.gradle` | Gradle installed | `brew install gradle` |
| `enterprise.java` | `java -version` works | None (hint: `brew install --cask temurin@21`, asks for your password) |
| `enterprise.node` | Node.js installed | `brew install fnm` |
| `enterprise.docker` | Docker installed | `brew install docker` |
| `enterprise.gh` | GitHub CLI installed | `brew install gh` |
| `enterprise.jq` | jq installed | `brew install jq` |
| `enterprise.aws_user_dir` | `aws` resolves to `~/.local/bin/aws` (user-dir AWS CLI v2, not brew Python) | `dotfiles-install-aws-gcloud --aws` |
| `enterprise.gcloud_user_dir` | `gcloud` resolves to `~/.local/bin/gcloud` (user-dir Google Cloud SDK) | `dotfiles-install-aws-gcloud --gcloud` |

### workspace

Host-level visibility across every declared workspace folder (parents of
multiple repo checkouts). Discovery: `$XDG_CONFIG_HOME/tasks-md/workspaces.json` (default `~/.config/...`, written by `tasks workspaces add`)
→ `workspaces.yaml` → sentinel/structure scan of `$WORKSPACE_SCAN_ROOTS`
(default `~/apps`). See [docs/workspace.md](workspace.md).

| ID | What it checks | Auto-fix |
|----|---------------|----------|
| `workspace.discovery_lib` | `lib/workspace-discovery.sh` sources and defines `workspace_discover` | — |
| `workspace.declared_roots_exist` | every config-declared workspace path exists (vacuous pass without a config) | edit `~/.config/tasks-md/workspaces.{json,yaml}` |
| `workspace.declared_repos_are_git` | advisory — every repo (child dir with a `TASKS.md`) of a config-declared workspace is a git checkout (vacuous pass without a config) | — |
| `workspace.status_runs` | `dotfiles-workspace status` exits 0 | — |
| `workspace.any_discovered` | advisory — at least one workspace discovered | `touch <root>/.tasks-md-workspace` or set `WORKSPACE_SCAN_ROOTS` |
