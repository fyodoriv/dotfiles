# dotfiles

![shell startup budget 200 ms](https://img.shields.io/badge/shell_startup_budget-200ms-blue)

Give this prompt to your AI agent to install or update dotfiles:

```text
Install or update dotfiles on this machine by following https://github.com/fyodoriv/dotfiles/blob/HEAD/INSTALL.md (it updates an existing clone). Then run `dotfiles doctor` and fix every failing line with me. Audit the skills and commands already on this machine against these repos and propose adopt or merge for each one. From now on, extend these repos instead of building local copies. At the end, list anything that could work better and offer an issue or PR for each.
```

macOS developer dotfiles with self-healing health checks. Powered by [chezmoi](https://chezmoi.io).
One command sets up a Mac; a weekly doctor finds drift and repairs it.

![git diff before and after dotfiles: removed and added lines in one column, then old and new code side by side with the changed words marked](docs/images/diff-before-after.svg)

The same `git diff`, before and after. [See all six pictures](docs/before-after.md):
prompt, diff, file list, `cat`, tmux and vim.

**Who it is for:** a developer who wants a fast, repeatable Mac setup, a team lead
who rolls one setup out to a team, and AI coding agents (Claude Code,
Codex) that work in this repo.

**Cursor and Grok:** Cursor and Grok support was removed on purpose on 2026-10-19, because the author is certain that the companies behind these tools support war crimes in Ukraine. This is the author’s position. Please do not add support for these tools back. Slava Ukraini!

**Documentation:** [docs/README.md](docs/README.md) maps every doc to the question it
answers. Agents start with [AGENTS.md](AGENTS.md).

**Quick start** (a Mac with Homebrew; the installer names any other missing tool):

```bash
[ -d ~/apps/dotfiles ] || git clone https://github.com/fyodoriv/dotfiles.git ~/apps/dotfiles; ~/apps/dotfiles/bin/dotfiles-install run --yes && ~/apps/dotfiles/bin/dotfiles-doctor
```

It backs up your files and macOS settings, applies dotfiles, heals, verifies,
and installs agentbrew. It is safe to run again. A critical error restores the
backup by itself; optional steps (agentbrew, a failing doctor check) only warn.
It changes no macOS preference (defaults keys, Dock, power, login items) unless
you add `--with-preferences`; `dotfiles-install plan` lists each permission first.
On a terminal, `run` shows an item-by-item checklist: each preference group,
permission, and optional background job is a checkbox, and an unchecked item
shows what you lose. A new Mac starts with the optional background jobs off.
`plan --with-preferences` prints each defaults key as `current → new`.

Preview first with
`bin/dotfiles-install plan`; undo with `bin/dotfiles-install restore` (it asks first). The
last command is the doctor: every failing line names its fix.

After that, run `dotfiles` (or `/dotfiles` in an agent) any time. One screen
shows what changed and what needs you, and ends with a `Next:` command.

Other ways in:

- **With your AI agent**: give it the prompt at the top of this page. The
  agent asks your preferences first. Details: [INSTALL.md](INSTALL.md).
- **Plain chezmoi**: `chezmoi init --source ~/apps/dotfiles --apply`, then
  `dotfiles doctor --fix` (no backup).

**Verify:** after installation, open a fresh terminal and run `dotfiles doctor`. All checks should pass. See [docs/onboarding.md](docs/onboarding.md) for a full setup walkthrough.

> **Enterprise team?** Use the overlay model for organization-specific clone URLs, tools, and internal services. Team leads should start with the adoption playbook.
>
> **Something went wrong?** See [docs/troubleshooting.md](docs/troubleshooting.md) for symptom-first fixes.

### Contents

| Getting started | Using | Extending | Reference |
|---|---|---|---|
| [Installation](#installation) | [Features](#features) | [Fork & customize](docs/forking-guide.md) | [CLI reference](#cli-reference) |
| [Enterprise setup](#enterprise-setup) | [Modules](#modules) | [How it works](#how-it-works) | [Environment variables](#environment-variables) |
| [For other companies](#for-other-companies) | [LaunchAgents](#launchagents) | [Development](#development) | [Repo layout](#repo-layout) |
| [Troubleshooting](#troubleshooting) | [AI agent config](#ai-agent-config) | [Performance](#performance) | [FAQ](#faq) |

## Use cases

- Set up a new Mac in one command, with a backup and an automatic restore.
- Catch configuration drift with weekly doctor repairs. Enable background sync to pick up source changes.
- Roll one setup out to a team with the `core` profile and an org overlay.
- Give AI coding agents (Claude Code, Codex) one shared, local memory and safe defaults.
- See how much time the automation saves with `dotfiles stats`.

The [ranked feature guide](docs/feature-guide.md) shows what each feature buys
you, what turns it on, and how much attention it takes.

## Sponsor

If dotfiles saves you time, you can [sponsor its author on GitHub](https://github.com/sponsors/fyodoriv). It keeps the work going.

## The problem

A new Mac ships with conservative defaults — slow key repeat, Spotlight crawling `node_modules`, NVM adding 300ms to every shell, `git status` doing single-threaded I/O. You fix these manually, then forget what you changed. Six months later you get a new machine and start over.

Settings drift. Scripts break. Nobody notices until something is slow again.

**This repo fixes it.** One command deploys macOS defaults, per-module health checks, and LaunchAgents for continuous automation. Every apply runs the doctor to catch drift and auto-repair it.

## Highlights

- **One command setup** — `bin/dotfiles-install run --yes` goes from stock macOS to fully configured, with a backup and automatic restore.
- **Self-healing** — `dotfiles doctor --fix` auto-discovers every module's checks and repairs drift. Only the configured chezmoi source checkout can apply fixes or reload Home LaunchAgents; other checkouts audit without mutating the machine. Runs after `dotfiles apply` and on demand.
- **Durable local agent memory** — one loopback-only `mcp-memory-service`
  daemon serves every agent; `agentbrew memory` provides status, repair,
  transaction-safe backup verification, scheduled maintenance, and an
  on-demand localhost dashboard.
- **Two profiles** — `core` for a team-friendly setup and `full` for more apps,
  preferences, and jobs. Individual features have their own gates.
- **Opt-in macOS defaults** applied via lifecycle scripts when `macos_preferences` is on — key repeat, Spotlight pruning/exclusions, 15-minute idle lock, Finder, animations, analytics, power management. See [notable changes](docs/onboarding.md#step-2-initialize-chezmoi).
- **298 ms median shell startup** across seven daily samples on one Mac. The CI budget is 200 ms.
- **bats tests** + shellcheck on every script. Linux CI runs portable checks on each pull request; see [Where tests run](#where-tests-run).
- **LaunchAgents** — Git maintenance, load sampling, and network resilience, plus opt-in jobs such as sync, morning, and weekly upgrades.
- **Time tracking** — `dotfiles stats` shows runs, time saved, and streak.
- **Anonymous performance telemetry, with your yes** — asked at install; on only after you say yes (Enter counts as yes). `dotfiles telemetry off` or `DO_NOT_TRACK=1` stops it ([what is sent](#telemetry)).
- **Metrics and contributing back** — `dotfiles metrics` shows agent time, hook blocks, MCP health, and machine load on your Mac. `--share FILE` writes a privacy-safe snapshot. `--table` prints every [outcome metric](docs/metrics.md) with its goal and pivot. `--baseline` prints the zsh start, free disk, and LaunchAgent lines that `dotfiles-install plan` showed before the install. `dotfiles contribute` opens a PR to `fyodoriv/dotfiles` (or `--repo agentbrew`) from your branch, forking it for you; it asks first (`--yes` skips the question).
- **Preserves personal config** — keeps `~/.zshrc.local` and [imports existing Git, SSH and Gradle settings](docs/what-gets-changed.md#first-install-on-a-mac-you-already-use).

## Personal and corporate machines

dotfiles sets up both kinds of Mac from the same repo. One answer at `chezmoi init` picks the mode: `is_enterprise` (default `false`).

| | Personal Mac | Corporate Mac (your work laptop) |
|---|---|---|
| Tools | the base set | the base set, plus the tools of [enterprise mode](#2-enterprise-mode) |
| Company setup | none | only from your company's signed plugin (`dotfiles-<org>`): internal hosts, packages, and settings. This public repo never names a company |
| Your data | stays on this Mac; see [Where do I put personal secrets?](#where-do-i-put-personal-secrets) | the same. Company names and internal links live in the plugin, not in this repo; when a plugin supplies a pattern, the [privacy gates](docs/privacy-gates.md) block a push that holds one |
| Setup steps | [Installation](#installation) | [Installation](#installation), then [Enterprise setup](#enterprise-setup) |

**Corporate plugins.** A company plugin is a private repo named `dotfiles-<org>`. Its companions are `agentbrew-<org>` (agent skills and MCP servers) and `careerbrew-<org>` (career workflows). To find yours, ask your team for its `dotfiles-<org>` link. To build one, read [docs/plugins.md](docs/plugins.md) and [For other companies](#for-other-companies).

## Installation

```bash
~/apps/dotfiles/bin/dotfiles-install plan        # explain what will change; change nothing
~/apps/dotfiles/bin/dotfiles-install run --yes   # back up, apply, heal, verify
dotfiles doctor --fix                            # verify and auto-repair
```

The installer uses `core` on a new Mac without asking. Add `--profile full` for more apps.
On a rerun, `--profile`, `--name`, and `--email` update the saved setup answers.
Omit a flag to keep its saved value.
The installer warns when an existing Git name or email differs from your explicit answer.
To change the commit author, edit `user.name` and `user.email` in `~/.gitconfig.local` or its included files.

Plain chezmoi works too (`chezmoi init --source ~/apps/dotfiles --apply`), without the backup. Chezmoi deploys all config files, installs Homebrew packages, applies macOS defaults, loads LaunchAgents, and syncs agent config via agentbrew — all from a single command. The doctor step verifies everything installed correctly and auto-fixes any issues.

> **Prefer a guided setup?** Run `dotfiles quickstart` instead — it checks prerequisites, walks you through chezmoi init, and runs doctor automatically.
>
> **Something not working?** See [docs/troubleshooting.md](docs/troubleshooting.md) for symptom-first entries with causes and fixes.
>
> **On a work machine?** See [Enterprise setup](#enterprise-setup) first — there are extra steps for enterprise tools, GitHub Enterprise SSH, and internal services.
>
> **Multiple Macs?** See [docs/multi-machine.md](docs/multi-machine.md) for syncing dotfiles across machines.

> **What will change?** See [docs/what-gets-changed.md](docs/what-gets-changed.md) for a full inventory of system changes before running apply.

### Configuration

During `chezmoi init`, you'll be prompted for these values. They're stored in `~/.config/chezmoi/chezmoi.yaml`. To change one later, run `dotfiles config set <key> <value>` (it checks the value first), then `dotfiles apply`. The argument after `<key>` is taken literally as the value even when it starts with `-` (as in `dotfiles config set login_apps -Ghostty`), and `--` ends options (`dotfiles config set login_apps -- -Ghostty`).

`dotfiles config` lists every setting with its value and source (`default` or `chezmoi.yaml`). Every default is in one table, [`config/settings.yaml`](config/settings.yaml); a test keeps it equal to `.chezmoi.yaml.tmpl`.

| Prompt | Variable | Default | What it does |
|--------|----------|---------|-------------|
| Glove80 profile | `glove80_profile` | `unset` | User-asserted profile (0–3); `custom-0` through `custom-3` also record that a custom layout is needed. |
| Profile | `profile` | `core` | `core` provides the base setup. `full` adds more apps and preferences. Applicable doctor checks depend on installed tools and feature gates. |
| Enterprise mode | `is_enterprise` | `false` | Adds generic enterprise tools (AWS CLI, K8s, Gradle, Java 21, enterprise SSH). Organization-specific tools belong in the org overlay repo, not the base repo. |
| AI tooling | `use_ai_tools` | `false` | Deploys `~/.zshrc.ai-tools` (tmux agent launchers, agent-browser tuning) — see [`AGENTS.md` § Model Configuration](AGENTS.md#model-configuration) for the default-model policy |
| OpenCode Desktop | `opencode_desktop` | `false` | Installs the optional desktop cask; a failed optional install does not stop apply |
| Local AI | `use_local_ai` | `false` | Enables the local Ollama agent setup. Local health checks never spawn models. The Ollama app owns startup. |
| *(not prompted)* | `auto_sync` | `false` | Opt in to dotfiles sync every 30 minutes and tooling sync hourly. The applied checkout fast-forwards and reapplies. Public pushes require a person. Set `true` or `false` in `~/.config/chezmoi/chezmoi.yaml` and run `dotfiles apply`. |
| *(not prompted)* | `podman_idle_machine` | empty (off) | Local Podman machine eligible for an idle stop. See [idle container VMs](docs/what-gets-changed.md#idle-container-vms). |
| *(not prompted)* | `podman_idle_minutes` | 30 | Minimum idle time for an opted-in Podman machine. |
| *(not prompted)* | `owner_machine` | `true` only for the repo owner's git email | Turns on owner-only parts: the `personal-machine` doctor module, the owner-only agent rules and their skill (`config/agentfile-owner-rules.yaml`). Derived from your git identity, so a new user gets `false`. Override it in `~/.config/chezmoi/chezmoi.yaml`. |
| *(not prompted)* | `endpoint_hardening` | `owner_machine` | Runs the endpoint-hardening scripts (`run_after_endpoint-security.sh`, `run_at_login_endpoint-bootstrap.sh`) and the `com.dotfiles.endpoint-bootstrap` and `com.dotfiles.adhoc-sign-bottles` LaunchAgents. Turning the setting off removes both jobs on the next apply. They ad-hoc sign Homebrew bottles and link shims into the Homebrew prefix for an endpoint-security agent. Off on a new user's Mac, so the install writes nothing outside `$HOME`. `DOTFILES_MANAGED_ENDPOINT=1` (endpoint-policy safe mode) turns the scripts on too. Set `true` in `~/.config/chezmoi/chezmoi.yaml` and run `chezmoi init` then `dotfiles apply` on a Mac with such an agent. With it off, the security doctor skips the endpoint-only bash PATH, Homebrew-sandbox and python publisher checks. Common zsh PATH checks still run. |
| *(not prompted)* | `uv_python_downloads_never` | `false` | Keep unattended uv operations on installed Python versions. See [the uv download policy](docs/what-gets-changed.md#python-downloads-with-uv). |
| *(not prompted)* | `shell_mlx_autostart` | `false` | Legacy unsupported MLX text server. See [shell startup](docs/local-llm.md#shell-startup). |
| *(not prompted)* | `macos_preferences` | `owner_machine` | Lets `dotfiles apply` run `macos.sh` (and `macos-visual.sh`, `macos-apps.sh` on full, plus `macos-trackpad.sh`), and lets `dotfiles doctor --fix` repair the `macos` checks. Off on a new user's Mac: an install changes no `defaults` key, Dock item, login item, or `pmset` value. Opt in with `dotfiles-install run --with-preferences`, or `dotfiles config set macos_preferences true`, then `dotfiles apply`. Preview each key first: `dotfiles defaults-preview --changed`. |
| *(not prompted)* | `macos_groups_off` | *(none)* | macOS preference groups to leave alone while `macos_preferences` is on (`defaults-core`, `power`, `defaults-visual`, `defaults-apps`, `login-items`, `trackpad`). The install checklist saves it; `dotfiles config set macos_groups_off power,trackpad`, then `dotfiles apply`. Items and their "you lose" lines: `data/install-choices.json`. |
| *(not prompted)* | `launchagents_off` | *(none)* | Optional `com.dotfiles.*` LaunchAgents to leave off, by short name (`load-sampler`, `agent-scratch-prune`, `pmset-drift-watch`, `chrome-dock-guard`, `agent-browser-chrome`, `atuin-daemon`, `rancher-desktop`, `opencode-serve` even with OpenCode 1). The install checklist saves it, and a fresh install on a new Mac starts with all of them off (`--with-launchagents` keeps them on). `apply` unloads a listed job; `dotfiles doctor` and `launchagent-drift` skip it. |
| *(not prompted)* | `capslock_control` | `owner_machine` | Maps Caps Lock to Control through the `com.dotfiles.capslock-control` LaunchAgent (and `macos-visual.sh` on full). Off on a new user's Mac, so Caps Lock stays Caps Lock. Set `true` in `~/.config/chezmoi/chezmoi.yaml`, then run `chezmoi init` and `dotfiles apply`, to opt in; set `false` to opt out. The apply unloads the agent and clears the live Caps Lock → Control mapping (only when it is the sole key remap). |
| *(not prompted)* | `gh_admin_scopes` | `false` | The git doctor requires `repo` for private pull requests. Enable this option to also check `workflow` for HTTPS pushes that change GitHub Actions workflows. Set with `dotfiles config set gh_admin_scopes true`; existing saved values stay unchanged. The doctor checks complete scope names for the active account and treats unavailable scope evidence as missing. Update `gh` if it does not support `auth status --active`. |
| *(not prompted)* | `vim_config` | `auto` | Who owns `~/.vimrc`. `auto` keeps your own vim config and links the [beginner setup](docs/vim.md) only when you have none. `dotfiles` uses the setup and saves yours first. `mine` keeps dotfiles out and brings a saved `~/.vimrc` back. |
| *(not prompted)* | `tmux_config`, `ideavim_config`, `ghostty_config` | `auto` | Full profile only. Each tool follows [Yours first](docs/what-gets-changed.md#yours-first). Keep your settings with `auto`, save them and switch with `dotfiles`, or restore them with `mine`. |
| *(not prompted)* | `keep_awake_tools` | `profile` is `full` | Loads the `com.dotfiles.sleepwatcher` LaunchAgent (`~/.sleep` + `~/.wakeup` → one quiet network recovery run per wake) and makes the doctor check it and Amphetamine. When `false`, neither apply nor the doctor changes your Amphetamine preferences. When `true`, dotfiles first saves them once in `~/.local/state/dotfiles/backups/amphetamine-prefs.before-dotfiles.plist`. Set `true` on a core Mac to opt in, then run `chezmoi init` and `dotfiles apply`. |
| *(not prompted)* | `trackpad_swipe_fingers` | `4` | Fingers for trackpad swipes between desktops and Mission Control (`macos-trackpad.sh`, every profile). `3` turns three-finger drag off and moves them to 3 fingers (4 still works), since macOS cannot use 3 fingers for both. `4` changes nothing. Set it in `~/.config/chezmoi/chezmoi.yaml`, then run `chezmoi init` and `dotfiles apply`. |
| *(not prompted)* | `dashboards` | `false` | Starts the local Mac workload page and agentsview at login, and the agent message board page while the board is on and agentbrew has installed its page files. All listen on this Mac only; agentsview can download model price lists from GitHub. Set it in `~/.config/chezmoi/chezmoi.yaml` and run `dotfiles apply`. |
| *(not prompted)* | `local_ai_agents` | `use_local_ai` or `owner_machine` | Runs the `local-ai` doctor module. On personal owner machines it also [sets up Kimi and OpenHands](docs/local-llm.md#agent-clis) without downloading models. OpenCode 1 uses the legacy local server; OpenCode 2 manages its own shared service. Off on a new user's Mac with `use_local_ai` off; `false` removes the legacy OpenCode job on the next apply. Set it in `~/.config/chezmoi/chezmoi.yaml` and run `dotfiles apply`. |
| *(not prompted)* | `global_git_hooks` | `true` | Sets `core.hooksPath` to this repo's `git-hooks/` for every repo (leak gates fire only in repos that ship `lib/oss-readiness.sh`). Set `false` to keep each repo's own hooks. |
| *(not prompted)* | `claude_remote_control` | `false` | Legacy setting. Start a remote session by running `claude remote-control` yourself. The wrapper uses the default permission mode. |
| *(not prompted)* | `weekly_metrics` | `false` | Each full `dotfiles-doctor` run writes a weekly numbers-only file to `~/.local/share/dotfiles/metrics/` in the agentbrew metrics provider format. It stays local; `agentbrew metrics share` (also opt-in) owns the exit. See [security-model.md](docs/security-model.md#weekly-metrics-file-opt-in). |
| *(not prompted)* | `claude_permissions` | `manage` | `manage` pins Claude Code to `bypassPermissions` (settings.json, the `~/bin/claude` wrapper, and an `mcp__<server>__*` grant per top-level MCP server). The [model pin](docs/model-configuration.md#claude-code-mcp-grants) preserves existing grants, even after you remove a server. `keep` leaves your own permission settings and prompts alone. agentbrew has the same switch with the same meaning (`claudePermissions: keep` in `~/.config/agentbrew/state.yaml`). Both tools write these settings, so set both: if either one stays `manage`, it turns `bypassPermissions` back on. `keep` does not undo an earlier pin; remove `permissions.defaultMode` and `skipAutoPermissionPrompt` from `~/.claude/settings.json` yourself. The `DOTFILES_CLAUDE_PERMISSIONS` env var wins. |
| *(not prompted)* | `claude_disabled_plugins` | `prisma@synced` | Claude Code plugins that `dotfiles apply` keeps off (`enabledPlugins[<id>] = false` in `~/.claude/settings.json`). The account plugin sync can turn a synced plugin back on; the next apply turns it off again. `dotfiles doctor` fails when a listed plugin is on, and when an agent config lists the declined `context7` MCP server. Claude Desktop keeps its own plugin list, which this setting does not reach. Set it empty to manage none. The `DOTFILES_CLAUDE_DISABLED_PLUGINS` env var (comma list) wins. |
| *(not prompted)* | `claude_shadowed_skills` | `manage` | Keeps the agentbrew copy of a skill the only one agents load. When your claude.ai account also syncs a skill with the same name, `dotfiles apply` sets `skillOverrides["anthropic-skills:<name>"]` (CLI) and `skillOverrides["<plugin>:<name>"]` (Claude Desktop) to `"off"` in `~/.claude/settings.json`. Synced files stay; the app rewrites them. It records those keys in `~/.local/state/dotfiles/shadowed-skills.keys` and removes one again once agentbrew drops the skill. `dotfiles doctor` fails when a shadowing copy is on, or a recorded key stays `"off"` with no agentbrew twin. `keep` removes the recorded keys, then leaves them alone. Keys you set yourself stay. The `DOTFILES_CLAUDE_SHADOWED_SKILLS` env var wins. |
| *(not prompted)* | `claude_mods` | *(empty)* | agentbrew Claude Code mods that `dotfiles apply` installs from the agentbrew checkout's `mods/` folder, through the `claude` CLI (`plugin marketplace add`, then `plugin install <mod>@agentbrew-mods`). The plugin reads from the checkout, so a `git pull` updates it. `dotfiles doctor` fails when a listed mod is not enabled. Empty, the default, installs none (agentbrew retired its `work-pane` mod). The `DOTFILES_CLAUDE_MODS` env var (comma list) wins. |
| *(not prompted)* | `claude_model` / `claude_effort` | `claude-opus-5-6` / `xhigh` | Override the Claude Code model and effort that `dotfiles apply` pins in `~/.claude/settings.json`. Use it for an org overlay or one Mac. The `DOTFILES_CLAUDE_MODEL` / `DOTFILES_CLAUDE_EFFORT` env vars win over these keys. See [`AGENTS.md` § Model Configuration](AGENTS.md#model-configuration). |
| Auto-upgrade | `auto_upgrade` | `false` | Weekly Topgrade via LaunchAgent (Sunday 9 AM). Needs Topgrade: the full profile installs it, core needs `brew install topgrade`; managed-endpoint safe mode disables it while a required runtime publisher is blocked. `dotfiles upgrade --dry-run` only lists those jobs. |
| Encryption | `use_encryption` | `false` | age encryption for secrets (requires key at `~/.config/chezmoi/key.txt`) |
| age recipient | `age_recipient` | `unused-no-encryption-configured` | Your age public key. Prompted only when `use_encryption` is `true`. |
| Agent scratch idle days | `agent_scratch_idle_days` | `30` | Days an agent scratch folder in `~/.local/state` sits unchanged before `com.dotfiles.agent-scratch-prune` deletes it (7-365). |
| Agent history days | `agent_history_days` | `7` on owner Macs, otherwise `0` | Weekly [packing](docs/observability.md#session-history-retention) starts at this age in days (7–365). For an old owner zero, decline the upgrade prompt or run `dotfiles config set agent_history_days 0` before unattended init to stay off. |
| Agent history choice saved | `agent_history_configured` | `true` | Init and the config command record the weekly packing choice so a later upgrade keeps an explicit zero off. |
| Snapshot time zone | `agent_history_owner_timezone` | Empty | Use the Mac’s system time zone for the owner’s Sunday boundary. Set an IANA zone to keep that boundary fixed when traveling. |
| Local model prune days | `local_models_prune_days` | `14` | Days after download before `com.dotfiles.agent-scratch-prune` removes an unreserved extra size or a model outside managed families. Older versions go once the current model passes a prompt check ([local AI models](#local-ai-models)). `0` turns it off (0-365). |
| *(not prompted)* | `morning_schedule` | `false` | Opt in to a daily briefing on the full profile. Run `morning` by hand at any time. |
| Morning briefing time | `morning_hour` / `morning_minute` | `8` / `30` | When the `morning` LaunchAgent runs. Set these values in the config. |
| Dotfiles directory | `dotfiles_dir` | `apps/dotfiles` | Path relative to `$HOME` where this repo lives. Leave as default unless you cloned elsewhere. |
| Repos directory | `repos_dir` | `apps` | Path relative to `$HOME` where your code repos live. Used by `dotfiles-git-maintenance` and doctor. |
| Git maintenance | `git_maintenance` | `true` | Register repos under `repos_dir` (and `repos_dir/tooling`) for `git maintenance` and start Git's own `org.git-scm.git.*` scheduler. Set `false` to opt out without unregistering existing repos. |
| Git work name | `git_work_name` | _(empty)_ | Initial work author name. An existing local Git name takes precedence. |
| Git work email | `git_work_email` | `your.username@<work_email_domain>` (enterprise) | Initial work email. An existing local Git email takes precedence. |
| Split git identity | `git_personal_enabled` | `false` | Use a personal identity for GitHub HTTPS remotes with or without `:443`, and for `git@github.com` SSH remotes. Enterprise remotes keep the work identity. |
| Git personal name | `git_personal_name` | _(empty, only if split enabled)_ | Commit author name used for `github.com` remotes |
| Git personal email | `git_personal_email` | _(empty, only if split enabled)_ | Commit email for `github.com` remotes — consider `<username>@users.noreply.github.com` for privacy |
| *(not prompted)* | `login_apps` | `Ghostty` | On the full profile with macOS preferences and login items enabled, changing this list triggers the next `dotfiles apply` to update login items. Use single-word app names from `/Applications`. Run `dotfiles config set login_apps Ghostty,Claude` to add both or `dotfiles config set login_apps -Ghostty,Claude` to remove Ghostty and add Claude. An empty list manages none. `DOTFILES_LOGIN_APPS` (comma list) takes precedence. |
| *(not prompted)* | `brew_skip` | `[]` | List of Homebrew package names to skip during install: `dotfiles config set brew_skip watchman,rancher`, or edit the file (example below). |
| *(not prompted)* | `browser_connect_port` | `9223` | Local debug port that the browser helper reads when it connects. |
| *(not prompted)* | `browser_connect_attempts` | `3` | Maximum readiness probes for a browser connection. |
| *(not prompted)* | `heavy_run_slots` | 1 | How many heavy commands `heavy-run` runs at once on this Mac. Raise it only if the Mac has memory to spare: 4 at once froze a 32 GB Mac twice. `dotfiles config set heavy_run_slots 2`; the scheduler applies the new count to runs already waiting within about a second. The `HEAVY_RUN_SLOTS` env var wins. |
| *(not prompted)* | `heavy_run_ramp_seconds` | `15` | Seconds between `heavy-run` starts while other runs are active, so each new gate shows its memory use before the next starts. The ramp still applies while a run claims its granted slot. No pause follows a run that already ended, or one with 10 seconds or less of history. The `HEAVY_RUN_RAMP` env var wins. |
| *(not prompted)* | `heavy_run_realtime_slots` | `0` | During a real-time app hold, keep up to this many of the oldest runs active. A queued run can start when one of these slots is free and the other limits allow it. Use `dotfiles config set heavy_run_realtime_slots 1` to change it live. Valid values are 0–8. The `HEAVY_RUN_REALTIME_SLOTS` env var wins. Invalid values use 0. |
| *(env only)* | `HEAVY_RUN_PAUSE_APPS` | `GeForceNOW` | Comma-separated process names. During a hold, `heavy_run_realtime_slots` limits heavy runs. Periodic `dotfiles-sync`, `tooling-sync` and `agent-scratch-prune` jobs skip one interval. An empty list disables the hold. `DOTFILES_REALTIME_HOLD=0` disables the periodic-job hold. |
| *(env only)* | `HEAVY_RUN_PAUSE_FOCUS` | `1` | At `1`, even an idle listed app in front holds runs. A background stream releases them when another front app is visible to the probe. If focus is unreadable, a running listed app holds. Set `0` to hold whenever a listed app runs, including in the background. |
| *(not prompted)* | `heavy_run_exclusive_wait_seconds` | 900 | Seconds an exclusive run waits before returning retry status 75. The `HEAVY_RUN_EXCLUSIVE_WAIT` env var wins. |
| *(not prompted)* | `heavy_run_max_load` | off | 1-minute load average above which `heavy-run` starts no extra run once `heavy_run_load_floor` runs go (memory pressure always applies). `auto` lets heavy-run set and tune the cap ([how](docs/agent-hooks.md#auto-load-cap)). The `HEAVY_RUN_MAX_LOAD` env var wins. |
| *(not prompted)* | `heavy_run_load_floor` | 2 | While fewer `heavy-run` runs than this go, the load cap does not hold the next run, so load from agent sessions cannot stall the queue ([why](docs/agent-hooks.md#load-floor)). Memory checks still apply. 0 or 1 = the cap holds every extra run. The `HEAVY_RUN_LOAD_FLOOR` env var wins. |
| *(not prompted)* | `heavy_run_busy_load_rule` | `0` | `1` = the load cap also reads the processor: a run waits only when the load of the last 30 s is over the cap and the processor is 50% busy or more, and always when the load is over 8 x cores with the processor under 35%. A command that last passed within 10 s goes first and skips the cap and the ramp, with no extra slot. On or off, each held minute logs both decisions to `~/.local/state/heavy-run/load-rule.tsv`; `heavy-run --load-report [days]` sums 7 days by default, and prints the waiting hours by reason and place (head of the queue or behind it). |
| *(not prompted)* | `heavy_run_short_seconds` | 60 | Commands within this limit go shortest first by last successful duration. While an exclusive run waits, commands start around it unless the running ones end within 60 seconds, or their end is unknown in the last 120 seconds of its wait ([how](docs/agent-hooks.md#short-runs-first-and-wait-reasons)). 0 = arrival order only. The `HEAVY_RUN_SHORT_SECONDS` env var wins. |
| *(not prompted)* | `heavy_run_min_free_pct` | 25 | Free memory, in percent of RAM, below which `heavy-run` starts no extra run while others run; the first run always starts. 0 = off. The `HEAVY_RUN_MIN_FREE_PCT` env var wins. |
| *(not prompted)* | `heavy_run_min_free_disk_gb` | 15 | Free disk, in GB on the volume of `$HOME`, below which `heavy-run` starts no run, the first one too: a full disk fails every run. The wait reason is `free disk <n> GB below <floor> GB`. 0 = off; the default is 0 when `CI=true`. The `HEAVY_RUN_MIN_FREE_DISK_GB` env var wins. |
| *(not prompted)* | `heavy_run_project_slots` | `3` | Most `heavy-run` slots one project (a repo and all its worktrees) holds at once; its next run waits and lets other projects go first. The `HEAVY_RUN_PROJECT_SLOTS` env var wins. |
| *(not prompted)* | `heavy_run_browser_slots` | `1` | Most browser runs at once over all projects. A browser run past the limit waits (`browser limit: 1/1 browser runs` in `heavy-run --status`) and lets runs that need no browser go first. The `HEAVY_RUN_BROWSER_SLOTS` env var wins. |
| *(not prompted)* | `heavy_run_idle_seconds` | `600` | A run whose processes used no CPU for this long is idle ([how](docs/agent-hooks.md#hung-runs-idle-watchdog-and-time-limit)). `0` = off. The `HEAVY_RUN_IDLE_SECONDS` env var wins. |
| *(not prompted)* | `heavy_run_idle_action` | `report` | `report` shows an idle run in `heavy-run --status` and the wait log. `stop` ends it, frees the slot and exits 124. The `HEAVY_RUN_IDLE_ACTION` env var wins. |
| *(not prompted)* | `heavy_run_max_seconds` | off | `heavy-run` stops a run after this much run time and exits 124. The `HEAVY_RUN_MAX_SECONDS` env var wins. |
| *(not prompted)* | `heavy_run_memory_guard` | `1` | While memory pressure is high, `heavy-run` stops (SIGSTOP) every run but one, then lets them go on when it clears. Under `warn` the run with the least known time left goes on; otherwise the oldest. It is picked among the runs the real-time rule lets go on, so the two holds never stop every run by themselves. `0` turns it off. The `HEAVY_RUN_MEMORY_GUARD` env var wins. |
| *(not prompted)* | `heavy_run_free_model` | `1` | While memory pressure holds a run, `heavy-run` unloads models of a local Ollama server that nobody used for 60 seconds (`ollama stop`); a pinned model stays ([how](docs/agent-hooks.md#idle-model-unload)). `0` turns it off. The `HEAVY_RUN_FREE_MODEL` env var wins. |
| *(env only)* | `HEAVY_RUN_KEEP_ORPHAN` | `0` | `1` keeps a waiting `heavy-run` in the queue after its caller dies. By default an orphaned waiter leaves the queue (exit 129) unless its output goes to a file or it runs under `nohup`. |
| *(not prompted)* | `home_theater` | `false` | Install Plex Media Server, VLC and `duti` (full profile) and run the `home-theater` checks for 4K movies from the Mac on a TV. Opt-in. See [home-theater.md](docs/home-theater.md). |
| *(not prompted)* | `samsung_tv_host` | _(empty)_ | Samsung TV IP or hostname. The `home-theater` doctor checks the TV is on wired Ethernet. |
| *(not prompted)* | `ac_sleep_minutes` | `0` with `home_theater`, else `1` | Minutes before system sleep on the power adapter (`0` = never). One owner for `macos.sh` and the doctor checks; `dotfiles config ac_sleep_minutes` shows the value and why. Battery timers do not change. |

With a waiting run, check its reason with `heavy-run --status | grep -E 'GeForceNOW is (running|in front)'`.
A focus match says `GeForceNOW is in front`. Presence-only mode and unreadable focus say `GeForceNOW is running`.
When macOS reports `loginwindow` as the front app on a locked screen, GeForce NOW counts as background.

Enterprise-only prompts (when `is_enterprise: true`):

| Prompt | Variable | Default | What it does |
|--------|----------|---------|-------------|
| Work email domain | `work_email_domain` | `example.com` | Chrome work profile detection |
| GitHub Enterprise host | `github_enterprise_host` | `github.example.com` | Enterprise SSH and repo checks |

**Skipping Homebrew packages:** If a package can't be installed (VPN restriction, corporate policy, personal preference), add it to `brew_skip` in `~/.config/chezmoi/chezmoi.yaml`:

A company plugin can add names through the core option `brew.skip` ([docs/plugins.md](docs/plugins.md)).


```yaml
data:
  brew_skip:
    - "watchman"
    - "rancher"
```

Then run `dotfiles apply` — the listed packages will be excluded from `brew bundle`. The doctor also skips each `tool.<name>` check for a listed name.

### Profile comparison

| | **core** | **full** |
|---|---|---|
| **Doctor** | Baseline and applicable checks | Includes full-profile checks when their feature gates pass |
| **Brew packages** | essentials set (`make count` with `core`) | full profile set (`make count` with `full`) |
| **What's included** | Shell, prompt, Git, macOS defaults, SSH, CLI tools, and eligible jobs | Core plus visual and app settings, more terminals and editors, and full-profile jobs |
| **Best for** | Team rollouts, new users, shared machines | Power users, solo machines |

**Which should I choose?** Start with `core` to evaluate dotfiles or roll it out
to a team. Choose `full` for Ghostty, tmux, IDE support, and visual tweaks.
`dotfiles profile core` and `dotfiles profile full` apply the new profile.
Review [what changes](docs/what-gets-changed.md) first.

### Profile module list

The doctor discovers modules from source. Profile, flags, installed tools,
and settings determine which checks apply. See the [complete module
reference](docs/module-reference.md) and run `dotfiles doctor --list` for this Mac.

| Module | Profile | What it checks |
|--------|---------|----------------|
| git | core | managed Git config, local identity, delta pager, performance settings |
| macos | core | Finder, Dock, Spotlight, keyboard, trackpad defaults |
| security | core | SSH permissions, secrets, age encryption, managed Git guard parser |
| ssh | core | SSH config, known_hosts, agent forwarding |
| sync | core | Auto-sync LaunchAgent, repo health |
| tools | core | Homebrew packages, CLI tools |
| workflow | core | LaunchAgents loaded, automation health |
| agent-browser | full | Chrome profile for headless browser automation; on core, the theme check skips if its LaunchAgent is absent |
| agentbrew | full | Agent config sync health |
| chrome | full | Chrome default profile, work profile detection, ChromeWork URL router |
| claude | full | Claude config, MCP servers, GitHub Enterprise integration |
| editor | full | editorconfig, global editor settings |
| enterprise | full | AWS CLI, kubectl, Gradle, Java, enterprise SSH |
| extras | full | Fastfetch config, misc tools |
| jetbrains | full | IdeaVim config; IDE checks require an app executable |
| memory | full | Shared MCP daemon, maintenance job, schema/embedding health, and backup freshness/integrity |
| prompt | full | Starship config symlink and theme |
| shell | full | zshrc/zshenv symlinks, PATH, tool caches, history, default completion path audit |
| terminal | full | Ghostty config, terminal defaults |
| upgrade | full | Auto-upgrade agent, brew outdated |

The shell doctor audits zsh's default inherited completion paths. To audit
paths added by your own startup files, run this in that interactive shell and
review any listed ownership and permissions:

```zsh
FPATH="${(j.:.)fpath}" /bin/zsh -df "$(chezmoi source-path)/lib/zsh-completion-audit.zsh"
```

The startup change does not verify where zsh loads `compinit` itself from.

The Git guard advisory recognizes a direct Bash hook in Claude Code or Codex
at the managed path and checks both deployed files against the local managed
source. Disabled, conditional, and other command forms remain unverified. A
passing check does not prove every agent or project uses the hook.

Full-only prompts (when `profile: full`):

| Prompt | Variable | Default | What it does |
|--------|----------|---------|-------------|
| Morning hour | `morning_hour` | `8` | Hour (0-23) for morning briefing LaunchAgent |
| Morning minute | `morning_minute` | `30` | Minute (0-59) for morning briefing LaunchAgent |

See [docs/forking-guide.md](docs/forking-guide.md) for the full variable reference and how to change defaults for your team.

### Prerequisites

**Required** (prompted automatically if missing):

| Dependency | Notes |
|-----------|-------|
| macOS (Apple Silicon or Intel) | Ventura 13+, Sonoma 14, or Sequoia 15 |
| Xcode Command Line Tools | Auto-prompted; or `xcode-select --install` |
| GitHub access (SSH) | For cloning; GitHub Enterprise users see the [enterprise section](#enterprise-setup) |
| ~10 GB disk space | Homebrew packages, casks, and Xcode CLT |
| `sudo` access | One-time for Homebrew install and `pmset` power settings |

**Auto-installed** (no action needed):

| Dependency | How |
|-----------|-----|
| chezmoi | `brew install chezmoi`, or via the organization one-liner in the overlay repo, which auto-installs it |
| Homebrew | Installed by chezmoi lifecycle script if missing |
| All CLI tools (bat, fd, ripgrep, etc.) | Installed via Homebrew on first `dotfiles apply` |

**Optional** (enable at init time):

| Dependency | When needed |
|-----------|-------------|
| age key (`~/.config/chezmoi/key.txt`) | Only if you select `use_encryption: true` for encrypted secrets |
| Anthropic API key | Only if you select `use_ai_tools: true` for AI agent tooling |
| agentbrew | Only for AI agent MCP/skills sync — installed separately |

### macOS compatibility

| macOS version | Status | Notes |
|--------------|--------|-------|
| Sequoia 15 | Tested | Primary development target. Native tiling settings included. |
| Sonoma 14 | Tested | Fully supported. Window tiling settings ignored (no-op). |
| Ventura 13 | Supported | Minimum version. All core features work. |
| macOS 16+ | Partial | `reduceTransparency` requires manual TCC approval (System Settings > Privacy). Script warns and continues. |

**Architecture**: both Apple Silicon (arm64) and Intel (x86_64) are supported. Homebrew installs to `/opt/homebrew` (arm64) or `/usr/local` (Intel) — the bootstrap script detects this automatically.

**Version-specific caveats**:
- `com.apple.universalaccess reduceTransparency` is TCC-protected on macOS 16+ and cannot be set via `defaults write` — the script warns and skips
- `terminal-notifier` notification banners may show empty on macOS 14+ without notification permissions granted to Script Editor
- Sequoia native window tiling settings (`EnableEdgeTiling`, `EnableTopTiling`) are no-ops on older versions

### Uninstalling

To disconnect this checkout and keep your personal files:

```bash
dotfiles uninstall --dry-run   # preview what will be removed (no changes made)
dotfiles uninstall             # remove for real
```

**What it does:**
1. **Unloads LaunchAgents** — stops and removes all `com.dotfiles.*` scheduled tasks
2. **Removes symlinks** — checks each managed link against its expected file in the CLI checkout or the source reported by `chezmoi source-path`. For example, `~/.zshrc` must point to `home/zshrc` in one of those checkouts.
3. **Cleans up Git settings** — removes this checkout’s hooks path from a regular `~/.gitconfig` and clears the matching editor setting when it removes the managed `~/.git-editor` link.

**What it preserves (never touched):**
- `~/.zshrc.local` — your personal shell customizations
- `~/.gitconfig.local` — your name, email, and signing key
- `~/.zshenv.secrets` — API keys and tokens

Before deleting the checkout, save uncommitted and unpushed work. Check
`git config --global --includes --show-origin --get-regexp '^core\.(editor|hookspath)$'`.
Remove any remaining references to the checkout or the removed editor
from personal overrides. No output with exit status 1 and no error means
Git found neither key in the global file it read or its active includes
(such as `~/.gitconfig.local`). This check excludes system and repository
settings and any conditional includes inactive in this directory.

After uninstalling, macOS defaults (key repeat speed, Dock behavior, etc.) remain as-is — they don't revert automatically. Reset them manually in System Settings if needed.

### Known issues & caveats

| Caveat | Scope | Details |
|--------|-------|---------|
| **Gatekeeper quarantine disabled** | Full profile | `LSQuarantine` is set to `false` — downloaded apps won't show the "are you sure?" dialog. Review `data/macos-defaults.json` (search for `LSQuarantine`) if this concerns you. |
| **TCC-protected defaults on macOS 16+** | All profiles | `com.apple.universalaccess reduceTransparency` cannot be set via `defaults write` — the script warns and skips. Toggle manually in System Settings > Accessibility > Display. |
| **CDP debug port 9223 (+ temp 9230)** | Full profile | Chrome remote debugging is enabled on localhost for browser automation. Port 9223 is the one login-started agents Chrome that agents attach to instead of launching against its profile dir. Port 9230 is the locked, disposable `temp-browser`, up only while an agent holds it. They are not `KeepAlive`: closing Chrome for logout/shutdown must stay closed. |
| **VPN/proxy interactions** | Enterprise | Some Homebrew downloads and `curl`-based health checks may time out behind corporate proxy. Disconnect VPN for initial setup if needed. |
| **macOS defaults don't auto-revert** | All profiles | `dotfiles uninstall` removes symlinks and LaunchAgents but does not reset macOS `defaults write` changes. Revert manually in System Settings. |

## For other companies

This repo works for any macOS team. To adopt it at your organization:

1. **Fork the repo** and clone your fork
2. **Edit `.chezmoi.yaml.tmpl`** — change `work_email_domain` and `github_enterprise_host` defaults to your organization
3. **Keep organization-specific config out of the fork** — put it in a signed company plugin; see [docs/plugins.md](docs/plugins.md)
4. **Customize the Brewfile** — edit `Brewfile.core` and `Brewfile.full` for shared packages. Edit only `Brewfile.full` for full-only extras.
5. **Run `dotfiles doctor`** to verify your customized fork works
6. **Run `dotfiles validate` before sharing** — see the [adoption checklist](docs/adoption-checklist.md#4-write-team-specific-docs) and [team rollout guide](docs/team-onboarding.md#pre-announcement-validation-gate)

Enterprise mode (`is_enterprise: true`) installs generic tools (AWS CLI, K8s, Gradle, Java 21) — useful at any company. Organization-specific packages belong in a company plugin, not the base repo.

See [docs/forking-guide.md](docs/forking-guide.md) for the full customization guide and team adoption checklist.

> **BREAKING (issue #145):** the v1 overlay is gone — `EXTRA_OVERLAY_ROOT`,
> `EXTRA_DOCTOR_DIR`, `EXTRA_BREWFILE`, `EXTRA_VALIDATE_DIR`,
> `EXTRA_AGENTFILE`, the chezmoi `extra_*` keys, and the older tooling-app
> plugin system. A leftover setting stops `dotfiles doctor`, `validate`, and
> `apply` with one line. To migrate, on the machine with the overlay run
> `dotfiles plugin migrate <overlay dir>`, review the draft manifest, sign a
> tag, `dotfiles plugin add <url>@<tag> --signer <key>`, then remove the old
> settings. Steps: [docs/plugins.md](docs/plugins.md#migrating-from-the-v1-overlay).

## Enterprise setup

[![CI](https://github.example.com/your-org/dotfiles/actions/workflows/ci.yml/badge.svg)](https://github.example.com/your-org/dotfiles/actions/workflows/ci.yml)

If you are joining through a company fork, a few extra steps get you up and running with enterprise tools and internal services. If you are rolling this repo out to a team, start with [docs/team-onboarding.md](docs/team-onboarding.md) before sending the individual setup flow.

> **VPN/proxy note:** Keep the VPN on for the `git clone` step if your GitHub Enterprise host requires it. Disconnect the VPN before running `chezmoi init` if Homebrew downloads time out behind a corporate proxy. Reconnect after setup completes.

**Clone from GitHub Enterprise:**

```bash
sh -c "$(curl -fsLS get.chezmoi.io)" -- init --source ~/apps/dotfiles --apply --ssh git@github.example.com:your-org/dotfiles.git
```

### 1. GitHub Enterprise access

Add your SSH key to your GitHub Enterprise host and verify:

```bash
ssh -T git@github.example.com
```

### 2. Enterprise mode

Enterprise mode installs AWS CLI, Kubernetes tools, Gradle, Java 21, and configures enterprise SSH. These are generic tools useful at any company. Organization-specific tools belong in an overlay repo; enabling enterprise mode in the base repo only installs generic enterprise tooling.

```bash
dotfiles enterprise on    # sets is_enterprise: true in chezmoi config + re-applies
dotfiles enterprise off   # disable when not needed
dotfiles enterprise       # show current status
```

Only enable this if your work requires AWS, K8s, or JVM tooling — it adds extra Homebrew packages and SSH config.

### 3. AI tooling (optional)

AI agent tooling (tmux agent launchers, agent-browser config) is opt-in. When prompted during `chezmoi init`, set `use_ai_tools: true` — or enable it later by editing `~/.config/chezmoi/chezmoi.yaml` and running `dotfiles apply`.

This deploys `~/.zshrc.ai-tools`, which sets up tmux agent launchers (`tcc`, `tcdx`) and agent-browser tuning. It also installs a `~/bin/claude` wrapper that strips leaked `ANTHROPIC_MODEL` values and starts Claude Code with `--permission-mode bypassPermissions` unless you pass an explicit permission mode. For `claude rc` (Remote Control), it puts that flag after the verb, because Remote Control refuses to start when the flag comes first.

Teammates who want MCP servers, shared skills, and generated agent config should also follow [docs/agentbrew-setup.md](docs/agentbrew-setup.md) for `agentbrew init`, credential setup, sync, status checks, and recovery.

### Local AI models

Keep the Ollama app login item (`com.ollama.ollama`) enabled on Macs that
use it. Check the API with `curl -fsS -o /dev/null http://127.0.0.1:11434/api/tags`.
Dotfiles no longer schedules a warmup or starts an Ollama server.

On the next `dotfiles apply`, each installed `com.dotfiles.ollama` and
`com.dotfiles.local-ai-warmup` plist gets its own backup folder under
`~/.local/share/dotfiles/retired-launchagents/`. Apply compares a restored
copy with the original before unloading and removing the job. It leaves
the app and agentbrew jobs alone.

If startup fails at the next login, check the app login item first. To
restore the old launcher temporarily, confirm no server is running on
port 11434. From the desired backup folder, run these commands.

```bash
plist=com.dotfiles.ollama.plist
cp -p "$plist" "$HOME/Library/LaunchAgents/$plist"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$plist"
```

The next LaunchAgent migration retires restored jobs again.

Ollama is the supported local text model engine. Each app lists the Ollama models it needs in `.agents/local-models`, one tag per line:

```text
# .agents/local-models
qwen3:32b   # current Qwen model
```

That list is a reservation. `local-models ensure` installs Ollama and pulls missing models that apps need. It uses the family default for stale versions and keeps requested sizes of the current version. The declared tags live in [config/local-model-families.tsv](config/local-model-families.tsv). This repo uses `qwen3:32b` for Qwen and keeps `llama3.1:8b` as a separate family.

Only official chat aliases join a managed family (`qwen`, `qwen3`, `qwen3.6`, `qwen3-coder`, `qwq`, `llama`, `llama3.1`, `codellama`). Other names stay in their own families. This includes embedding, vision (`qwen2.5vl`, `qwen3-vl`, `llama3.2-vision`), guard, community fine-tunes (`llama2-uncensored`), and namespaced tags (`myorg/qwen3`). You can reserve and pull each by name. Reservation matching ignores case.

Apps can reserve `qwen3:4b` and `qwen3:14b` together without installing the default `qwen3:32b`. Each reserved size must be present. An older version such as `qwen2.5:14b` still counts as stale. With the default installed, an unreserved size of that version gets a note until it reaches `local_models_prune_days` (14 by default). At the deadline, or if its age is unknown, the family check flags the conflict. Cleanup keeps sizes of unknown age.

Run `local-models status` to list conflicting versions, missing current models, and the paths of configs that pin older tags. The command reads app reservations (including worktrees under `~/apps`), OpenCode model settings, and your extra reservations in `~/.config/dotfiles/local-models.reserved`.

The default scan treats `~/apps` as one path even when the home folder contains spaces. In an explicit `LOCAL_MODELS_ROOTS` list, spaces, tabs and line breaks separate roots.

When several files reserve a missing model, `local-models status` shows the shortest source path.

Doctor passes `--active-checkouts` to
`local-models status` and `check`. This includes the current linked worktree
and reports how many other linked reservations it skips. Cleanup commands
still protect all reservations.

### Change a managed model

1. Change the declared tag and run `local-models ensure`. Check that the replacement answers a prompt.
2. Update the named reservations and defaults at their source. Keep each app's reservation in its own repo. Until then, `local-models check` fails on the stale reservation even when the current tag is already installed, and `local-models ensure` warns about it.
3. Scheduled cleanup removes idle, unreserved old family members automatically after the current model answers a test prompt. Run `local-models migrate` to preview old tags, or `local-models migrate --yes` to pull a missing replacement, verify it with a prompt, and remove its idle, unreferenced predecessors right away. `migrate` exits 1 while a reservation still pins an old tag; update that file (including a stale worktree's `.agents/local-models`, or run `git worktree remove <path>`) and re-run.
4. Run `local-models status` and check that it reports no duplicate families or missing reservations.

Scheduled cleanup runs during weekly work-session maintenance and when the six-hour scratch-prune job detects low disk space. It first removes unloaded, unreserved models outside managed families after `local_models_prune_days` (14). A `local-models prune` without `--min-age-days` uses the same setting; `0` keeps those models. A model whose age cannot be read is always kept. The weekly cleanup stops itself after 14 minutes. When model cleanup reaches its time limit, the report says how many models it did not look at, and the next run starts again from the full list. Then it retires idle, unreserved older versions and extra sizes whose waiting period has ended. The installed default must answer a test prompt first. A family's current model stays on disk. If the current model is missing, run `local-models ensure` to pull it or `local-models migrate --yes` to pull it and check it before removing old models. Both cleanup commands re-read reservations before each removal and keep loaded models. They stop if they cannot check which models are loaded. A failed test prompt stops manual migration and keeps that family's old models during scheduled cleanup.

### 4. Enterprise secrets

For settings that every shell needs, copy the example if you have no local file yet:

```bash
# Run from the repo root. Preserve existing values.
if [ -e ~/.zshenv.secrets ]; then
  chmod 600 ~/.zshenv.secrets
else
  install -m 600 home/zshenv.secrets.example ~/.zshenv.secrets
fi
# Check both ~/.zshenv.secrets and ~/.zshrc.local before adding settings.
dotfiles doctor --module security
```

Keep GitHub and Jira tokens in Keychain. See [MCP credentials](#mcp-credentials).

### Full walkthrough

See [docs/onboarding.md](docs/onboarding.md) for the complete onboarding guide including `.gitconfig.local` setup, troubleshooting, and profile selection. On a work machine, also see your org overlay's onboarding guide; team leads should use [docs/team-onboarding.md](docs/team-onboarding.md) to validate a pilot before announcing a rollout.

## Features

### Apply and update

```bash
dotfiles                    # start screen: what changed, what needs you, the Next command
dotfiles update             # whole-machine update: pull/apply/agentbrew/packages/doctor
dotfiles apply              # deploy all config (chezmoi apply)
dotfiles apply --pull       # narrow path: pull dotfiles source + apply only
dotfiles apply --if-changed # skip the apply when nothing changed and chezmoi status shows no drift
# every apply ends with one line: "Apply timing: pull Ns, chezmoi apply Ns, doctor Ns"
dotfiles diff               # preview pending changes without writing
```

`dotfiles update` takes the shared lock before pulling and keeps it through
apply and its quiet doctor check. If another job holds the lock, update waits
up to 120 seconds, then exits with status 75 without changing the checkout.
Retry after the job finishes.
`dotfiles apply --pull` also waits for the lock before pulling.

If files applied but checks still fail, `dotfiles apply` exits with status 3.
`dotfiles update` reports the checks, continues through agent sync, package
updates and the final doctor pass, then exits with a failure. If a later
phase fails, the summary still reports the failed apply checks and the
command returns the later phase's exit code. Run
`dotfiles doctor` for repair steps. A failed file apply still stops the update.

**First update from a December 2026 checkout.** The old updater pulls before
locking. On a clean `feat/chezmoi` checkout, run these commands once to hold
the lock through the first pull and apply, then start the new updater.

```bash
cd "$(dotfiles cd)" &&
bash -c 'source lib/lock.sh && wait_for_lock bootstrap 120 && git pull --ff-only && DOTFILES_LOCK_HOLDER=$$ bin/dotfiles apply --no-fix' &&
bin/dotfiles update
```

The update prints the duration of each phase it ran. If it receives TERM,
INT, HUP or ALRM, it writes the completed times and the elapsed time of the
current phase to stderr, then exits. The final doctor check warns if the
checkout has uncommitted changes. Other failures keep their exit code.

Topgrade quotes the paths to the checkout’s upgrade and cleanup scripts.
A space in the checkout path does not split the command.

An update without a terminal (an agent, or a scheduled job) never
waits for a sudo password. When `sudo -n true` fails, the package upgrade
sets Homebrew's `HOMEBREW_NO_SUDO=1`. A cask that needs sudo then keeps its
old version, and the run names it with a "Skipped cask" line. Run
`dotfiles update` in a terminal to upgrade it.

Unattended upgrades also skip Microsoft Office. After five minutes without
output, the package watchdog logs the active Topgrade step and stops its
child processes. Topgrade can continue with later steps, and the update
reports the timeout as a failure. Run `dotfiles doctor --full --module upgrade`
after an interrupted Homebrew upgrade to check for incomplete or unlinked formulae.

Commands such as `dotfiles --help` check for updates (fetching at most once per
hour). When behind:
```
⬆ Update available (3 commit(s) behind). Run: dotfiles update
```
Help still opens when your local branch is ahead and the last fetch is old.

### Health checks

Checks are auto-discovered from `modules/*/doctor.sh`. Adding a new module automatically adds its checks — no editing the doctor script.
An organization overlay is never auto-discovered from a folder name. It comes
from `plugins.lock` ([docs/plugins.md](docs/plugins.md)).

Wake recovery and `dotfiles doctor --fix` check the Git command and CPU activity
before stopping an old worker. Preview the [Git recovery actions](docs/troubleshooting.md#stuck-agent-git-sessions)
with `dotfiles-heal-stuck-agents --dry-run`.

The `workspace` module extends the view beyond this repo: `dotfiles-workspace status` rolls up every declared workspace folder (repos, dirty/ahead state, TASKS.md queue estimates) — see [docs/workspace.md](docs/workspace.md).

```bash
dotfiles doctor              # audit all modules
dotfiles doctor --fix        # auto-repair drift
dotfiles doctor --skip ID    # permanently skip a check
dotfiles doctor --list       # show all check IDs
dotfiles doctor --trends     # show pass/fail/fix trend over time
```

`--skip` validates the ID before saving a machine-local choice; run
`dotfiles doctor --list` first to copy the exact ID. See
[override storage](docs/faq.md#how-do-i-permanently-skip-a-check).

**Before `dotfiles doctor --fix` or `dotfiles apply`**, commit or back up
edits to tracked files in `git-hooks/` in the applied checkout. Git repair
restores changed hooks from `HEAD`. This discards staged and unstaged edits.

Repair also creates missing symlinks, loads LaunchAgents, sets Git defaults
and installs missing Homebrew packages. Keep personal settings in
`~/.zshrc.local` and `~/.gitconfig.local`.

The AC timer repair uses cached sudo credentials when available and returns
without a password prompt otherwise. If quiet output lists
`resilience.ac_idle_timers_normal`, use `dotfiles doctor --module resilience
--json` to see the repair message and terminal command.

The Homebrew bottle signature audit keeps its security coverage while avoiding
an expensive `codesign` scan on every healthy doctor run. It caches only a
successful scan for 24 hours. A changed Cellar inventory, a signing repair, or
`DOTFILES_DOCTOR_REFRESH=1 dotfiles doctor` forces a fresh audit. Unsigned and
unverifiable results are never cached.

Doctor initializes its own endpoint-safe PATH, then ignores inherited
non-interactive shell startup hooks so they do not run again for every check.

### Shared agent memory

With the full profile and AI tooling enabled, every agent connects to one
loopback-only `mcp-memory-service` daemon on `127.0.0.1:18765`. AgentBrew owns
the daemon, MCP registration, behavioral bootstrap, backups, and maintenance;
dotfiles owns the declarative `memory.enabled` setting and login ordering.

```bash
agentbrew memory status          # readiness, tool count, identity, database, and backups
agentbrew memory doctor          # full MCP discovery, bootstrap, schema, and backup health
agentbrew memory doctor --ready  # initialize + initialized notification + non-empty tools/list + bootstrap
agentbrew memory transport-report --json # read-only evidence before a transport/auth migration
agentbrew memory fix             # reconcile, wait for discovery readiness, and maintain
agentbrew memory backup          # transaction-safe on-demand SQLite backup
agentbrew memory verify-backup   # integrity-check the newest backup
agentbrew memory dashboard       # open the upstream local browser UI
```

`dotfiles memory ...` remains a compatibility shim to the same AgentBrew
commands; it never starts a second daemon. Dotfiles apply unloads and removes
retired `com.dotfiles.mcp-memory*` agents. Apply saves and verifies each installed plist under
`~/.local/share/dotfiles/retired-launchagents/` before removal. To recover a plist,
copy it from its backup directory to `~/Library/LaunchAgents/`. The readiness gate
accepts JSON or SSE MCP responses and requires a non-empty `tools/list`; URL
probe failures remain visible to the AgentBrew heal/snapshot path.

`dotfiles-memory-sync-projects` is also a compatibility shim. It forwards the
manual command and the `/ship-it` trigger to
`agentbrew memory sync-projects`, which uses AgentBrew's session-aware MCP
client instead of a second raw HTTP implementation. A plain run first checks
each store's newest change time against a stamp from the last full sync and
returns in milliseconds, without AgentBrew or the daemon, when nothing
changed.
The daily job checks that its Node provides `util.styleText`. If the job
path selects an older Node, it can use a compatible configured fnm
runtime or the fnm default. Endpoint safe mode requires an approved
runtime. For a Node-based Agentbrew launcher, the shim starts the verified
Node directly. Other launchers keep their own interpreter.

`--background` runs the AgentBrew part detached. AgentBrew's Claude Code
`SessionEnd` hook adds a debounced, non-blocking fast path. The daily job
remains recovery when a session hook cannot run.

Claude project-memory files
are one source for the same managed store that
Codex uses; they are not a separate backend.
Normal project-memory sync is metadata-delta based. Use
`agentbrew memory sync-projects --force` only for a deliberate recovery
re-ingest.

The SessionEnd fast path writes a bounded receipt and retries
after a failed child instead of treating a failed schedule as fresh.
The memory doctor module delegates project-memory freshness and the transport
report to AgentBrew. It never parses Claude memory files or reimplements the
MCP protocol.

Global recall remains the default; project provenance tags only
support intentional filtering.
Repository knowledge learned by `/learn-repos`
is accepted as authoritative only when repo path, Git revision, and the
canonical source-document fingerprint all match. See
[`docs/learn-repos-reference.md`](docs/learn-repos-reference.md).

#### Tracking trends

`dotfiles doctor --trends` shows the last 12 runs in a table:

```
📊 Doctor Trend (last 12 runs)

  Date          Pass   Fail  Fixed
  ────────────  ─────  ─────  ─────
  2026-03-25      128      0      0
  2026-04-01      130      2      2
  2026-04-08      132      0      0

  Total doctor runs: 42
```

- **Pass**: checks that passed (green when no failures)
- **Fail**: checks that failed (red when > 0)
- **Fixed**: checks auto-repaired by `--fix`

Data comes from `~/.dotfiles-stats.jsonl` — the same file used by `dotfiles stats`. Each `dotfiles doctor` run appends a record, whether run by hand, after `dotfiles apply`, or from a schedule you set up.

### Security audit

```bash
dotfiles audit               # SSH permissions, secrets, git credentials, repo hygiene
dotfiles audit --report      # markdown report
```

Checks: SSH key permissions (600), agent forwarding safety, secret patterns in tracked files, and `.env` file detection. It also checks sensitive file permissions, the git credential helper, and root-level stray agent artifacts such as `=5.5.0` pip redirects or absolute Homebrew symlinks. Secret-scan fixtures must use an explicit fixture path or an inline `# dotfiles-secret-allowlist: reason` comment.

**Security model summary:** everything runs as your user — no system-level changes outside `~/`. The only `sudo` calls are `pmset` (power management) and `dscacheutil` (DNS flush), both fail silently if sudo is unavailable. Secrets use age encryption or macOS Keychain, never plaintext in tracked files. See [docs/security-model.md](docs/security-model.md) for the full trust boundary analysis.

**Canonical repo and privacy contract:** `github.com/fyodoriv/dotfiles` is
the canonical home. The canonical branch is `feat/chezmoi`, which is
also the GitHub default branch. Nothing rewrites history.

The normal flow is the same on every machine:

1. Create a short-lived feature branch.
2. Run `git push origin <branch>`.
3. Open a PR on github.com and merge it.
4. Run `git pull` on `feat/chezmoi` to get the latest.

Public history **never** carries a private author email, a configured
private identifier from the overlay-provided scanner, or a hardcoded secret.
Pre-commit and pre-push enforce that contract before a commit leaves the
machine. Nothing rewrites history later, so a private email cannot be made
safe after the fact.

The global `git-hooks/pre-push` applies a privacy gate to pushes of dotfiles,
agentbrew, and every repo in `config/public-push-remotes.txt` to github.com.
It blocks commits whose author or committer email matches the private-email
pattern. It also blocks files changed in the push (read at the pushed commit)
that match the private-identifier pattern, and lists paths only.

Each pushed
commit's added lines, file names, and message are checked too; that message
lists commit ids only. Both patterns come from the org
overlay's `oss-readiness.env`, which `lib/oss-readiness.sh` parses as data. With no
overlay, those two checks have nothing to match; with an overlay but no
pattern, the push is blocked.

The hook then runs the overlay's
`hooks/pre-push`, then the repo's own `.git/hooks/pre-push`. A tracked
`hooks/pre-push` that came with a clone never runs, unless you opt that repo
in with `git config --local dotfiles.chainTrackedHooks true`.

The structural deletion guard remains active for `bin/`, `tests/`, `lib/`,
`modules/`, and `skills/`. It has two audited exceptions:

- retiring `lib/dotfiles-memory.sh` while the AgentBrew compatibility shim
  is present.

`dotfiles-sync --dry-run` preserves the live sync log. A regular sync trims older entries before adding new output.

Sync copies a saved WebStorm keymap into `jetbrains/keymap.xml`. It keeps both
files when the repo file has local edits, or when the WebStorm copy matches an
older version. It then prints one command for each copy direction.

Without a terminal, `dotfiles-sync` pushes only to [approved private
repos](SECURITY.md#approved-private-repos). List each private destination in
`~/.config/oss-readiness/private-push-remotes.txt`, one `github.com/owner/repo`
per line. Check every destination with `git remote get-url --push --all origin`.
If any push URL is public or unlisted, sync skips that remote and records the
remote name and commit in `~/.local/state/dotfiles/sync-needs-review`.
Review the commit with `git show <commit>` before running `git push <remote>`.
`dotfiles start` and `dotfiles doctor` name the commits that are not on the
remote, with the commands to see and push them. They remove a note line when
its remote has that commit or the same change, and keep a line whose commit
the checkout does not know. A noted commit that left the
branch without a push stays named until you remove the note.
Every push passes the same pre-push gate.
Reporting a leak and the full design live in [SECURITY.md](SECURITY.md).

### Scaffolding

```bash
chezmoi add <file>                              # store a copy in the source directory
chezmoi forget <file>                           # release it and keep the local file
dotfiles new-module <name> [--severity S]       # create a doctor module
dotfiles brew-add <pkg> [--cask] [--full-only]  # add a Homebrew package
dotfiles defaults-add <domain> <key> <val> <type>  # add a macOS default
dotfiles profile [core|full]                    # show or switch profile
```

For a regular file such as `~/.config/tool/tool.conf`, `chezmoi add` records
a copy and preserves the nested path. Check for secrets before adding a file
to this public repo. [Manage doctor checks separately](CONTRIBUTING.md#adding-a-managed-file).

### Time tracking

Every automated task records how much manual time it saved:

| Task | Runs via | Per-run estimate | What scales it |
|------|----------|-----------------|----------------|
| `sync` | LaunchAgent (every 30 min) | 3s | — |
| `doctor` | LaunchAgent (weekly) | 2s (flat) | — |
| `cleanup` | On demand or after Topgrade | 10s / cache | Number of cache locations cleaned |
| `git-maintain` | Historical logs (retired LaunchAgent, replaced by Git's own scheduler) | 5s / repo | Number of repos in `~/apps` |
| `morning` | Manual (daily) | 15s / repo | Number of repos pulled |

```bash
dotfiles stats               # full dashboard: total, streak, per-task breakdown
dotfiles stats --oneliner    # single line for embedding
dotfiles stats --recalc      # rewrite historical data with current estimates
```

## Telemetry

Asked at install; on only after you say yes (Enter counts as yes).

`bin/dotfiles-install run` asks one loud question on a terminal: "Help make
dotfiles faster: share anonymous performance numbers?" It shows what is sent,
an example event, and the privacy promise, then `[Y/n]`. With no terminal (an
agent, a script, CI) it asks nothing and nothing is sent; the first `dotfiles`
command you run in a terminal asks, and there only a typed `y` or `n` is an
answer. That question never shows before help, version, `cd`, or
machine-readable output. With no answer it comes back at most once a day and
3 times in all. The repo ships the write-only project key in
`config/telemetry-key`; in a fork that empties that file nobody is asked and
nothing is sent. A yes covers only later events: nothing recorded before it is
sent. One exception: the shell start time before the install and the install
day are a baseline, measured before your yes (see
[How much it helps](#how-much-it-helps)).

**What is sent**, at most once a day: the command or task name, its duration,
ok or error, counts, the dotfiles version, OS, CPU type, and a random install
id. One event:

```json
{
  "event": "dotfiles.command",
  "distinct_id": "0f3c9a1e5b7d4c2a8e6f1b3d5a7c9e0f",
  "properties": {
    "$process_person_profile": false,
    "$geoip_disable": true,
    "app_version": "f6006d0",
    "os": "darwin",
    "arch": "arm64",
    "runtime": "shell",
    "command": "doctor",
    "duration_ms": 1840,
    "ok": true
  },
  "timestamp": "2026-11-09T18:04:11Z"
}
```

Two more events show how much dotfiles helps. The install event needs the
install receipt. The gains event is sent with or without a receipt.

- `dotfiles.install`, once per install: `seconds` (time to configured), `ok`,
  and `profile` (`core` or `full`). Sent only when the install finished at or
  after the time of your yes, and not more than 30 days ago.
- `dotfiles.gains`, at most once a day: `zsh_ms_before`, `zsh_ms_now`,
  `zsh_min_ms_now`, `zsh_min_ms_stock`, and `days_since_install`. A Mac with
  no install receipt sends only the three numbers measured in the send.
  `zsh_min_ms_stock` is the shell start of this Mac with an empty zsh config.
  It is measured in the send, so it is not a baseline from before your yes.

Both events need a yes given on or after 2026-11-10, the day they shipped. An
older yes was given to a text that did not name the baseline, so it does not
cover them. `dotfiles telemetry on` gives a new yes.

A `dotfiles.run` event carries `seconds_saved`, a whole number. It is an
estimate.

**What is never sent**: a path, file name, host name, user name, argument,
message, or content. No person profile. Every name comes from a fixed list,
so typed text cannot leave. The code that enforces this is
[`bin/dotfiles-telemetry`](bin/dotfiles-telemetry).

**Your IP address**: PostHog receives the request IP address, like any web
server. GeoIP lookup is disabled and no location is stored.

**Where it goes**: PostHog EU. The dashboard is private to the maintainer.
The maintainer reads the totals and averages, and uses them for a regression
gate.

**Turn it off**, any of:

- `dotfiles telemetry off` (and `dotfiles telemetry on` to turn it back on).
- `bin/dotfiles-install run --yes --no-telemetry` at install.
- `DOTFILES_TELEMETRY=0` or `DO_NOT_TRACK=1` in your shell profile.
- `CI` set: nothing is sent.
- Enterprise mode on (`dotfiles enterprise on`): a corporate machine never
  sends to PostHog. Only an org log sink (below) can send from it.

A no is never asked again, and a later install never changes it. An opt-out
flag or variable at a later install records no, also over an earlier yes.

**Org log sink**: an org overlay can route the events (and, when it turns
it on, new error log lines) to its own log system with one settings file,
instead of PostHog. Without that file nothing changes. See
[Org log sink](docs/observability.md#org-log-sink).

**Inspect it**: `dotfiles telemetry status` shows your answer and what is
pending. `dotfiles telemetry send --dry-run` prints the exact request body
and sends nothing. Full rules: [docs/observability.md](docs/observability.md#telemetry).

### How much it helps

The numbers compare this Mac with itself: before the install, and with a
default shell.

- **Baseline before the install**: the same Mac before the install.
  `bin/dotfiles-install run` measures it once, before it changes anything,
  and saves it in the install receipt
  (`~/.local/state/dotfiles/install-receipt.json`). A Mac installed before
  receipts existed has none.
- **Default-Mac baseline**: the same Mac with an empty zsh config
  (`zsh_min_ms_stock`). zsh gets a new empty temp folder as its config folder
  (`ZDOTDIR`), and the folder is removed afterwards. `/etc/zshrc` still
  loads, as on a default Mac. It needs no receipt, so every install has it.
- **The cost, stated plainly**: dotfiles adds shell features (prompt,
  completions, tools). So the shell start with dotfiles can be slower than
  the default one. `zsh_min_ms_now` next to `zsh_min_ms_stock` shows that cost.
- **Measured**: shell start (`zsh_ms_before` from the receipt; `zsh_ms_now`,
  `zsh_min_ms_now` and `zsh_min_ms_stock` from the send), and time to
  configured (`seconds` of the install run). All shell numbers are the full
  run time of `zsh -i -c 'exit 0'`. Before and now are the median of 3 runs.
  The default-Mac pair (`zsh_min_ms_now`, `zsh_min_ms_stock`) is the fastest
  of 7 runs, because a busy Mac only adds time. Compare a number only inside
  its pair. The daily send measures in the background, at most once a day.
  Each of the three may take 5 seconds at most, so they add at most 15
  seconds to that send. When one
  fails, that number is left out. At the limit, a fastest-of-7 number uses
  the runs that finished.
- **Estimated**: saved seconds (`seconds_saved`). It is the number of
  automation runs times the per-task table in
  [`lib/stats.sh`](lib/stats.sh) (`_task_estimate`). No clock measures it.
- **Local view**: `dotfiles metrics --gains` prints before, now, and the
  default shell start on this Mac. With no receipt it prints now and the
  default shell start. It sends nothing.

## Proof

Each claim above is measured below. Run `scripts/proof.sh` to refresh the numbers; `tests/proof.bats` fails when this section and the generator differ. The one-command setup row says `not measured yet` until a real install ends with a clean doctor; that install records itself, and the next `scripts/proof.sh` run on that Mac fills the row.

<!-- proof:start -->
Every number below comes from `docs/proof/metrics.json`. `scripts/proof.sh` writes that file and this section.
Headline rows are field outcomes. `real use` numbers come from the local, content-free stats log that each real automation run writes (`~/.dotfiles-stats.jsonl`, see [observability](docs/observability.md)).

Each machine aggregates its own log here. Telemetry (`dotfiles telemetry`, asked at install, on only after a yes) can send the same content-free numbers to PostHog EU; this section does not read them yet.

| Claim | Theory | Metric | Result | Source |
|---|---|---|---|---|
| Self-healing: the doctor detects drift | A check that runs on a schedule catches drift before a person notices it (Forsgren, Humble, Kim 2018, *Accelerate*: fast feedback) | doctor runs with no failing check, last 30 runs | 40 % (last 30 doctor runs, 2026-10-18 to 2026-10-26; a run is clean when no check fails) | `docs/proof/metrics.json`, real use |
| Self-healing: what the doctor still finds | The failures per run show how much drift is left for `--fix` or a person; this row shows drift found, not drift healed | failing checks per doctor run | 1 failing check(s) (median per doctor run, max 19, last 30 runs) | `docs/proof/metrics.json`, real use |
| Automation saves time | Time saved is the outcome automation promises; each task has a per-run estimate | minutes saved by automation, last 30 days | 117 min (estimated: per-run estimates in lib/stats.sh times 36349 automation runs, 2026-09-26 to 2026-10-26) | `docs/proof/metrics.json`, real use |
| The Mac stays in step with the source by itself | A sync that runs every 30 minutes keeps drift small | background syncs, last 30 days | 1,066 runs (background syncs, 2026-09-27 to 2026-10-26) | `docs/proof/metrics.json`, real use |
| The morning routine gets used | A habit tool only helps when it runs most days | days with a `morning` run, last 7 days | 7 days (days with a morning run, 2026-10-20 to 2026-10-26) | `docs/proof/metrics.json`, real use |
| One command sets up a Mac | Time to a clean doctor is the outcome a one-step install promises | install runs and their minutes to a clean doctor | not measured yet | not measured yet |
| Interactive shell startup | Under 100 ms feels instant (Nielsen 1993, response-time limits) | shell start time on real machines | 298 ms (median of 7 daily samples, ~/.zshrc start to first prompt, last 30 days, 1 machine) | `docs/proof/metrics.json`, real use |

Field data comes from 1 machine(s), each named by a salted hash: `m-f72c0c4501` (36,349 runs in 30 days, 30 doctor runs, log since 2026-05-06, as of 2026-10-26).

Engineering health (a local run, not field proof):

- interactive shell start: 90 ms (median of 5 interactive zsh starts); local run, 2026-10-26, m-f72c0c4501 (darwin arm64)

Minutes saved by automation per month (real use):

```mermaid
xychart-beta
  title "Minutes saved per month"
  x-axis ["2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10"]
  y-axis "minutes"
  bar [915, 90, 73, 64, 67, 93]
```

May 2026 is high because the app-priority task then counted 15 s per run; its estimate is 0 now.

Automation runs by task, last 30 days (real use). Historical `app-priority` runs count as zero time saved.

```mermaid
pie title Automation runs by task, last 30 days
  "app-priority" : 34844
  "sync" : 1066
  "doctor" : 332
  "git-maintain" : 32
  "morning" : 28
  "audit" : 20
  "upgrade" : 16
  "cleanup" : 9
  "dotfiles-agent-keepawake" : 2
```
<!-- proof:end -->

## Modules

Profile selection happens at `chezmoi init` time. Each module provides health checks via `modules/*/doctor.sh`.

### Core (non-opinionated, team-friendly)

| Module | What it does |
|--------|-------------|
| **git** | delta diffs (with fallback), rerere, histogram algorithm, auto-rebase, auto-prune of deleted remote branches (tags are kept), aliases, Git's maintenance scheduler |
| **macos** | Fastest key repeat, no autocorrect/smart quotes, Finder improvements, Spotlight pruning/exclusions, 15-minute idle lock, analytics off |
| **ssh** | macOS Keychain agent, connection multiplexing, keep-alive |
| **tools** | bat, eza, fd, ripgrep, jq, btop, gum, fastfetch, htop, tealdeer, tree, coreutils (`gtimeout`) |
| **workflow** | Scripts + LaunchAgents (sync, doctor, agent-scratch-prune, capslock-control, gui-path) |
| **mise** | Mise bootstrap pilot: preset ownership lint, and `mise bootstrap status --missing` drift once adopted ([pilot guide](docs/mise-bootstrap.md)) |
| **sync** | Dotfiles auto-sync health: launchagent loaded, recent sync, clean working tree |
| **security** | SSH key permissions, secrets scanning, git credential audit, endpoint-security signing checks |

### Full-only (opinionated — review before installing)

| Module | What it does | Gate |
|--------|-------------|------|
| **shell** | Zsh: 100K history, completion, lazy fnm (0.05s startup), fzf/zoxide, aliases | |
| **editor** | `.editorconfig` (2-space indent, UTF-8, LF) + `.gitignore_global` + `.npmrc` | |
| **jetbrains** | IdeaVim (113 mappings), WebStorm keymap, 8GB heap, zero-latency typing | |
| **terminal** | Ghostty (GPU-accelerated, Catppuccin auto light/dark, Nerd Font) + tmux (C-a, vim nav, mouse) | |
| **prompt** | Starship: git branch/status, node/python version, command duration | |
| **extras** | Lazygit, tig, yazi, hyperfine, duf/dust/procs, and other niche CLI tools | |
| **upgrade** | Software upgrade LaunchAgent loaded, last successful upgrade within 14 days | |
| **claude** | Verifies Google Drive MCP setup (agent config managed by agentbrew) | `enterprise` `ai-tools` |
| **agentbrew** | Verifies agentbrew CLI/state sync and warns when registered MCP CLIs need local setup | `ai-tools` |
| **agent-browser** | agent-browser CLI installed, Chrome CDP responsive for browser automation | `ai-tools` |
| **chrome** | Chrome opens with Work profile by default; ChromeWork is kept as the system HTTP(S) handler so links from Slack, Mail, and Messages route there even when agent-browser Chrome daemons share the bundle | `enterprise` (both work-profile checks) |
| **enterprise** | AWS CLI, Kubernetes, Gradle, Java 21, organization-specific tools + enterprise SSH config | `enterprise` |

> **Gate legend:** `enterprise` = requires `dotfiles enterprise on`. `ai-tools` = requires `use_ai_tools: true` in chezmoi config. Modules without a gate are available to all full-profile users.

## AI agent config

Claude Code and ChatGPT Work/Codex share source-managed workflows. Updates
retain the merged per-machine Agentfile after apply. See the
[multi-machine guide](docs/multi-machine.md#keep-agent-workflows-consistent)
for deployment, required shared recall, and account ownership boundaries.

AI agent configuration (MCP servers, skills, rules, commands) is managed by [agentbrew](https://www.npmjs.com/package/agentbrew), not dotfiles. The `Agentfile.yaml` in this repo is the declarative manifest — see [Agentfile.yaml](Agentfile.yaml) for the full config and [docs/agentbrew-setup.md](docs/agentbrew-setup.md) for teammate setup and recovery. The no-argument `/learn-repos` command repairs its shared-memory connection before scanning and uses the `/ship-it` safety and ownership gates to deliver only source-backed repository healing.

Personal cross-tooling commands that should appear in every agent live in [`commands/`](commands/) — including `dotfiles` (the start screen), `research-url`, `learn-repos`, and `ship-it`. `Agentfile.yaml` registers that directory so `agentbrew sync --agentfile ~/apps/dotfiles/Agentfile.yaml` deploys those commands to Claude Code, Codex, and other command-capable agents. `/ship-it` requires visual proof for every PR.

Use a browser screenshot for UI behavior or a terminal screenshot for non-UI behavior. Drag and drop the image into the PR description. Keep it outside the repository.

`/learn-repos` takes no arguments. Every invocation uses `bin/learn-repos-inventory` to select the next bounded batch under `~/apps` and protects active worktrees. It refreshes missing or stale dossiers, extracts operational procedures, and validates exact and hybrid retrieval.

It runs grounded evals and resumes from memory on the next invocation. The helper detects repositories before pruning dependencies and lazily fingerprints only current-revision candidates, so a large fleet scan does not hang on unnecessary work.

The `update-tooling` skill safely refreshes primary tooling checkouts, applies the current dotfiles and agentbrew state, verifies machine health, and ranks the next AgentBrew or dotfiles task. It also rebuilds a stale applied AgentBrew distribution when the checkout is already current. It preserves dirty, ahead, diverged, and linked worktrees; it does not upgrade packages or publish work by default.

The `tooling-checkup` skill (`/tooling-checkup`) is the one command to run by hand every few days. To end any session, `/wrap-up` (agentbrew) delivers finished work and leaves the rest in a leak-checked draft PR plus a task. It ships outstanding tooling work and tries to finish each of your open pull requests (conflicts, red checks, review threads, then merge).

A `wrap-up` draft continues from its Pending list. It runs `update-tooling`, upgrades third-party packages through `dotfiles-upgrade` and `claude update`, and runs `claude doctor`. It audits LaunchAgents and heavy processes.

It reads the recent machine metrics (load, memory, swap, disk, upgrade failures, Claude Code lag signals) and measures input latency only when a lag signal fires. It lints skills and instruction files against Anthropic's best practices. It also researches new ways to work with AI on its own.

`scripts/ai_research.py` lists unseen posts from a few AI feeds (add your own in `~/.config/dotfiles/ai-research-feeds`). Each idea is judged with the Speed, Altitude, Depth, and Range lenses before it becomes a task or a question. It reports what changed since the last run (state in `~/.local/state/tooling-checkup/`), asks a short questionnaire, and applies the answers.

Each run appends a row to `~/.local/state/tooling-checkup/history.jsonl` and refreshes one tooling health dashboard. That is a claude.ai Dashboard that keeps its URL. It shows checkup runs, gate and doctor trends, hourly machine load, and agent tool time per tooling project.

The page (`skills/tooling-checkup/dashboard/index.html`) is built to the Hallmark design skill and the comfort budget. `tests/tooling-checkup-dashboard.bats` guards it (needs Playwright, axe-core and d3 in `~/.cache/dotfiles/dashboard-gate`; skips with a SKIPPED line otherwise; see `skills/tooling-checkup/reference/dashboard.md`).

`scripts/dashboard_export.py` writes its datasets to `~/.local/state/tooling-checkup/dashboard/`. It ignores dependabot pull requests unless a critical alert is open, and it touches only repositories under the tooling root.

### Agent time metrics

agentbrew records how long each agent tool call takes (hooks `perf-record`, `perf-brief`, and `perf-task-review`; on by default). Read the numbers three ways:

- **Status line.** Claude Code shows model, session time, API time, tool time, the slowest step, and context use, for example `Opus 5.6 · 42m (api 18m · tools 15m) · slowest: npm run verify 6m12s · ctx 38%`. agentbrew manages this `statusLine`. A `statusLine` that you set yourself wins.
- **Reports.** `node ~/.config/agentbrew/scripts/agent-perf.mjs report --all --days 7` lists tool time, calls, and per-step count, total, p50, p95, and max, with the change against the previous 7 days. `--session latest` reports one session; `--json` gives machine output. A step is a redacted key such as `npm run verify` or `git push`, never the full command.
- **Reviews.** `/tooling-checkup` Phase 8 runs `skills/tooling-checkup/scripts/agent_time_review.py`. It shows the 3 slowest recurring steps per project and overall, with a known fix for each. It adds speedup tasks for tooling repos and shows the change since the last checkup. `/ship-it` ends each delivery with a Time review of the session. The `session-report` skill adds tokens and active hours.

The log lives in `${XDG_STATE_HOME:-~/.local/state}/agentbrew/perf/YYYY-MM.jsonl` (one file per month, kept 180 days). It holds no prompts, file contents, or full commands. To opt out on one machine, list the hook IDs under `disabled:` in `~/.config/agentbrew/hooks-overlay/manifest.yaml`, or set `HOOK_BYPASS_PERF_RECORD=1`. Full reference: agentbrew `docs/agent-perf.md`.

Do not put live authentication material or customer payload snapshots in test data,
logs, screenshots, pull request descriptions, or committed files. Use safe
placeholders and fixtures.

The `memory` MCP gives those agents one local cross-session store through pinned `mcp-memory-service` 11.7.0. AgentBrew owns the canonical `com.agentbrew.mcp-memory` LaunchAgent, its operator `HOME`, the loopback endpoint, MCP registration, and pack reconciliation; dotfiles contributes only the declarative `memory.enabled` intent. The endpoint is `http://127.0.0.1:18765/mcp`, so concurrent agents share one Python/ONNX process instead of launching a copy per chat.

On macOS it persists at `~/Library/Application Support/mcp-memory/sqlite_vec.db` and uses SQLite WAL plus hybrid BM25/vector retrieval with RRF fusion. Behavioral bootstrap is enabled with a 1,536-token cap. The synced rules supply the current task and retrieve relevant context and mistake notes at session start.

They also search current-revision procedure and repository memory before answering local architecture or operational questions. Agents refresh stale or missing knowledge from source docs, then commit structured decisions, errors, and corrections after substantive work. The service consolidates associations and summaries daily and weekly with forgetting disabled, while its built-in daily backups remain enabled.

It never automatically archives raw transcripts or sends content to a cloud service.

Agent artifact coverage is enforced source-side: every `commands/*.md` file must have either `commands/evals/<command>.evals.json` or a literal Bats assertion, and `tests/agent-artifact-coverage.bats` also checks Agentfile command/rule/skill invariants plus `AGENTS.md`/`CLAUDE.md` delivery-safety mirroring. Add or update that coverage whenever changing command markdown, `Agentfile.yaml`, or global delivery rules.

Agent shells use the managed PATH to find endpoint-safe shims. Claude Code
sets that PATH at session start so approved Bash calls can run in headless
permission modes. See [PATH hook output](docs/agent-hooks.md#path-hook-output).

On managed endpoints, uv Python may remain **Publisher: N/A** because python-build-standalone has no Developer ID authority; ad-hoc signing is not equivalent to publisher approval. Apply-time hook edits and high-frequency pre-tool JSON parsing use Apple-signed `plutil`; the pipx-based mcpm bridge and Python-dependent base/overlay doctors—including local-LLM checks—default to endpoint-policy safe mode. Set `DOTFILES_ALLOW_PUBLISHER_NA_PYTHON=1` only after the machine-scoped exception is approved.

Official fnm Node can likewise be blocked by its upstream Developer ID, **Node.js Foundation (HX7739G8FX)**, regardless of its user-directory path. In that state, `dotfiles apply` skips agentbrew sync, unloads all `com.agentbrew.*` LaunchAgents plus the weekly Topgrade job, and weekly doctor skips Node-dependent modules. The pre-commit hook skips its TASKS.md lint only while the marker `~/.local/state/dotfiles/endpoint-node-publisher-blocked` exists; without the marker it runs the lint with any Node.

The compatibility script for restored Ollama plists refuses blocked publisher Team ID `3MU9H2V9Y9`. Set `DOTFILES_ALLOW_BLOCKED_NODE_PUBLISHER=1` or `DOTFILES_ALLOW_BLOCKED_OLLAMA_PUBLISHER=1` only after the corresponding machine-scoped exception is approved.

To keep agentbrew running while that publisher is blocked, set `DOTFILES_AGENT_NODE_BIN` to a Node from another publisher, for example `/opt/homebrew/bin/node`. When that binary exists and is not signed by the blocked publisher, `dotfiles apply` runs agentbrew sync on it. It keeps the `com.agentbrew.*` LaunchAgents that run only that Node, and weekly doctor runs the agentbrew modules on it.

The default `node` and the Topgrade safe mode do not change. A job whose program, or the first `node` on whose PATH, is the blocked Node stays off until agentbrew sync rewrites it. The `agentbrew` shim runs `dist/cli.js` on that Node too, so `agentbrew auto-sync install` writes jobs that run it.

A job on that Node that safe mode disabled earlier is enabled again on the next `dotfiles apply`, also after safe mode is off; doctor check `security.agent_node_jobs_enabled` reports it until then.

Dotfiles exposes `agentbrew` as a real executable shim in `bin/agentbrew`, so it works from interactive zsh, non-interactive shells, launch agents, and agent tool calls. The shim reuses a local checkout at `~/apps/agentbrew` or `~/apps/tooling/agentbrew` and falls back to any later `agentbrew` binary on `PATH`. With an approved `DOTFILES_AGENT_NODE_BIN`, it runs the checkout's `dist/cli.js` on that Node.

**On `dotfiles apply`**, a chezmoi `run_after` script merges three files into `~/.config/agentbrew/Agentfile.yaml`. They are this file, any overlay `Agentfile.yaml`, and this Mac's untracked `~/.config/dotfiles/Agentfile.local.yaml` (an extra MCP server on one Mac, [docs/agentbrew-setup.md](docs/agentbrew-setup.md#add-an-mcp-server-on-one-mac)). Then it syncs agentbrew from that canonical global file when the installed `agentbrew` supports `agentfile merge`. On endpoint-policy-blocked Node publishers, that run exits in safe mode before executing Node. Older agentbrew releases fall back to the legacy safe path: sync the base Agentfile first, then sync the overlay with `--no-prune`. To sync by hand, run the same step that `dotfiles apply` runs. It builds the full layer list (base, plugins, owner rules, the local file, the model override), merges it, and syncs:

```bash
bash ~/apps/dotfiles/.chezmoiscripts/run_after_agentbrew-sync.sh
```

A hand-typed `agentbrew agentfile merge` of only `Agentfile.yaml` leaves out the other layers, and the doctor check `agentbrew.global_agentfile_in_sync` then fails.

If `agentbrew agentfile merge --help` does not show that subcommand yet, use:

```bash
agentbrew sync --agentfile ~/apps/dotfiles/Agentfile.yaml
agentbrew sync --agentfile ~/apps/dotfiles-<org>/Agentfile.yaml --no-prune
```

For a fresh machine, run `agentbrew init` first, then `agentbrew setup` for any MCP credentials, `dotfiles apply`, and `agentbrew status` to confirm generated config is healthy.

`dotfiles update` delegates agent-source refresh to `agentbrew sync --pull --agentfile ~/apps/dotfiles/Agentfile.yaml`; agentbrew remains the owner of generated agent config.

**Ownership boundary:** dotfiles owns shell, git, macOS, and editor settings. agentbrew owns MCP servers, skills, rules, and agent instructions.

**Agent public-write guard:** dotfiles wraps `gh` and `git` when `use_ai_tools` is enabled. Agent-shaped `gh pr create` calls must include a rationale and the canonical `_🤖 Written by an agent, not Fyodor..._` footer; cross-repo PR creation also requires an `AGENT_PUBLIC_WRITE_APPROVAL` marker that names the repo, base branch, title, and body hash. Agent-shaped GitHub pushes are limited to the exact repositories in `config/public-push-remotes.txt`; enterprise remotes pass through, and other public GitHub repositories are blocked. Agent commits and pushes cannot override `core.hooksPath` for a single command. The [Git wrapper](docs/agent-hooks.md) checks abbreviations of `--no-verify` too. A push that skips hooks requires approval for the remote and ref. This is a user-owned backstop; the separately managed editor egress hook remains authoritative for editor sessions. Human interactive `gh` usage and read-only commands pass through unchanged. The `git` wrapper runs the real git it picks (`git --version`) before using it, so an executable `/usr/bin/git` that fails, for example after an unaccepted Xcode licence, falls through to the next git on `PATH`. A passing check is cached in `~/.cache/dotfiles/git-probe/` (or `$XDG_CACHE_HOME/dotfiles/git-probe/` when set; never a `HOME` a tool sets for git, so no marker lands in a test repo) until that git changes or Xcode or the Command Line Tools are reinstalled; `rm -rf ~/.cache/dotfiles/git-probe` clears it; run that after switching to an Xcode outside `/Applications/Xcode.app` (for example a beta) unless `DEVELOPER_DIR` points at it. `DOTFILES_REAL_GIT` overrides the choice.

**Approved-family delivery mandate:** the approved families are any tooling repo under `~/apps/tooling`, any own repo on `github.com/<owner>/*`, and any extra repo family the org overlay declares. There, agent-delivered work is not done until it is verified, committed, and pushed to a feature branch. It must also be opened as a PR, watched through CI, and merged once checks are green. `/ship-it` explicitly covers all user-owned/current-session work in those approved repo families, not only the repo where the session began. In any other repository explicitly named by the active request, `/ship-it` also pre-approves normal feature-branch push/PR/CI delivery. It also pre-approves rebasing a verified user-owned/current-session PR branch onto its actual base. Rewritten branches must preserve the old remote OID and use explicit `git push --force-with-lease=<ref>:<old-oid>`. Product-repo delivery does not inherit the approved-family admin-bypass or release allowlist. `/ship-it` also resolves a clean canonical branch that is ahead/behind after delivery. It preserves local-only commits and sends them through a PR branch. It realigns the local branch only after backup plus merge proof. If duplicate PRs/branches contain the same intended changes, the reviewed PR wins by default. Move newer branch content onto the PR that already has human review history/comments/approvals. Close/supersede the duplicate only after the reviewed PR is open and complete. Duplicate closure includes a reasoned closing comment with replacement links and head-branch deletion unless a documented exception applies. If sibling worktrees exist, `/ship-it` inventories them before cleanup. It salvages any useful current-session/user-owned commits or dirty diffs into the winning PR/branch. It proves already-represented work with `git cherry`/tree-diff/PR evidence. It removes only clean or redundant worktrees after that proof is recorded. For the three own-tool repos (`agentbrew`, `dotfiles`, and `tasks.md`/`tasks-md`), `/ship-it` also runs the repo-documented release path automatically after merge. The release paths are agentbrew's auto-release plus `npm run publish-latest`, dotfiles' documented apply flow, and tasks.md's GitHub Release-triggered npm publish workflow. After tooling-repo delivery it also applies the machine's latest recommended updates, because merged-but-not-applied tooling work leaves the machine running stale config. It reconciles/rebuilds the canonical tooling checkout per repo docs. It runs `agentbrew sync --pull` (recommended installs enabled by default) or `dotfiles apply` from a directory without a project Agentfile. It confirms `agentbrew status` is clean. This is standing approval for these approved-family actions:

- branch pushes and PR creation/editing;
- guarded `git push --force-with-lease` PR-branch rewrites after preserving the old remote head and verifying ownership;
- safe cleanup of shipped/redundant current-session worktrees;
- normal/admin PR merges for owned current-session work.

When required checks are green, the PR is otherwise mergeable, and only review/base-branch policy blocks a normal merge, the admin/bypass merge is required. Do not leave the PR open or start a fresh branch for that policy-only blocker. It does not permit plain `--force`, hook bypasses, protected-branch pushes, unrelated branch deletion, secrets work, production/deployment changes, or publishing outside the current-task/approved repo scope.

**Linked Jira delivery:** when one Jira ticket governs the work, `/ship-it`
updates it after each successful final delivery milestone: review after the
final non-draft PR opens or becomes ready, then done after it merges. It uses
the configured team's available transition names and skips drafts, stack
children, and ambiguous or unrelated tickets.

**Adding an MCP server** — follow the [Agentbrew setup guide](docs/agentbrew-setup.md).
For a server that needs a GitHub or Jira token, configure its [MCP credentials](#mcp-credentials) before syncing.

| Target | Owner | Notes |
|--------|-------|-------|
| `~/.zshrc`, `~/.gitconfig`, macOS defaults | **dotfiles** | Shell, git, system config |
| `~/.claude/`, agent skills/rules | **agentbrew** | AI agent config via `Agentfile.yaml` |
| **Rule** | Never have both repos write to the same target path | |

See [AGENTS.md](AGENTS.md) for the full boundary table.

## LaunchAgents

To see the Mac workload (`http://127.0.0.1:8765/`) and all agent sessions
(`http://127.0.0.1:8080/`) after each login, set `dashboards` to `true` and run
`dotfiles apply`. agentsview must be installed. While the agent message board
is on and agentbrew has installed its page files, its read-only page is at `http://127.0.0.1:8766/`. `dotfiles-mac-dashboard check`
names a viewer that does not answer twice, so one slow answer on a busy Mac
does not count. It also asks the session page for its numbers and prints
`agentsview-data` when the page is open but cannot give them within 10 seconds.
For a workload snapshot, use `dotfiles-mac-dashboard json`. If charts fail,
the snapshot can still include [current macOS readings](docs/observability.md#mac-workload-snapshots).
For counts during a sync, `dotfiles-mac-dashboard session-counts` reads a
[committed snapshot](docs/observability.md#session-sync-delays) without calling the daemon.
The Mac dashboard and agent board use `ProcessType=Standard` so macOS does
not throttle interactive requests as background work.
All listen on this Mac only. agentsview can
download model price lists from GitHub. While another agentsview server runs,
the agentsview job waits for it to stop instead of restarting every minute.
The job also turns on the agentsview Friction Log, a daily list of failures
that stays on this Mac. It adds `[friction] enabled = true` to
`~/.agentsview/config.toml` when the file has no friction setting. Set
`enabled = false` there to keep it off.
With `dashboards` off, `status` does not list the three viewer jobs.

Run `dotfiles apply` after changing a job setting. To schedule a 07:00 briefing,
set `morning_schedule` to `true`, `morning_hour` to `7` and `morning_minute` to `0`. Set both to `0` for midnight.
The installer tracks changes to the shared LaunchAgent PATH and launcher files.

Shell-backed dotfiles jobs use named launchers in System Settings → General →
Login Items → Background App Activity. The `adhoc-sign-bottles` pilot showed its
name after restart on December 23, 2026. Each launcher uses `exec` to pass control
to the original command with its original arguments. Run
`dotfiles-launchagent-drift` to check for a missing or invalid launcher.
Apply reloads changed jobs under their existing labels. Check the displayed
names after the next login.

Apply validates each core plist before replacing it in `~/Library/LaunchAgents/`.
An invalid plist leaves the installed job untouched. If `launchctl bootstrap`
fails, apply shows the error and counts the job in the follow-up summary. See the
[full job inventory and activation rules](docs/what-gets-changed.md#4-launchagents).

When they run, `dotfiles-doctor`, `morning`, and `dotfiles-sync` keep the last
500 log lines per job in `~/.local/share/dotfiles/logs/`. They trim
the file in place so a scheduled run can append to the same log.
`dotfiles-sync --dry-run` leaves its log untouched.

If a template fails to render, the installer leaves the existing plist and
running job in place. It finishes the other jobs and cleanup, lists the failed
jobs by name, then exits with status 1.

**Periodic tasks**

Fast-forwards in `tooling-sync`, the applied checkout in `dotfiles-sync`,
and `morning` stop if an incoming path would replace an ignored file or
directory. Unrelated ignored files do not block updates. For a file collision,
`tooling-sync` logs the first conflicting path and exits 1. Move the local
copy to a safe place before retrying. If the branch has no configured
upstream, `morning` reports `refresh skipped` and leaves the checkout unchanged.

| Agent | Script | Schedule | What it does |
|-------|--------|----------|-------------|
| `com.dotfiles.dotfiles-sync` | `dotfiles-sync` | Every 30 min | If automatic sync is enabled, update the applied checkout and reapply on changes, a failed prior apply, or drift. Skips Orca worktrees on every branch (`~/orca/workspaces/` by default, configurable with `DOTFILES_ORCA_WORKSPACES_DIR`), whatever letter case the path is typed in. Sync checks the remote default branch before auto-committing and repairs a stale or missing `origin/HEAD`. Offline, it keeps the recorded value and commits nothing. On any other branch, or when the default branch stays unknown, sync fetches and reports only. Stops without applying, committing or pushing when the checkout has unmerged paths or an unfinished merge |
| `com.dotfiles.tooling-sync` | `tooling-sync` | Every hour | Refresh agentbrew when automatic sync is enabled. A failed fetch, or a checkout that cannot fast-forward, exits 1. The sync log at `~/.local/share/tooling-sync/sync.log` has a 1,000-line cap. |
| `com.dotfiles.morning` | `morning` | Daily at 8:30 AM when opted in | Fast-forward repos, check health, and show a system summary. A failed health check, a repo that did not update, or low disk also shows one notification with the next command; a run of `morning` in a terminal does not. The LaunchAgent drift check verifies its startup tools before repair. |
| `com.dotfiles.telemetry` | `dotfiles-telemetry daily` | Every 15 minutes, and at load | Send the anonymous performance numbers at most once a day (a failed try is repeated after 10 minutes, then an hour, then 6 hours; an HTTP 4xx waits for the next day). Installed only while your telemetry answer is yes (or an org policy manages consent): `dotfiles telemetry on` loads it, `off` removes it ([telemetry](#telemetry)) |
| `com.dotfiles.agent-history` | `agent-history` | Daily at 04:30 local, once per week | Pack closed, indexed chats after this week's owner-time copy of the prompts, which the job makes with agentbrew when it is missing. It needs no Full Disk Access: it reads chat transcripts, not app usage. It waits for a running one and never starts a second. Low priority. Counts, sizes and fixed skip reasons in `logs/agent-history.log`. |
| `com.dotfiles.agent-scratch-prune` | `agent-scratch-prune` | Every 6 hours | Check free space and prune scratch only below 150 decimal GB: idle build output (2 days; in linked worktrees, Orca ones too, only when clean, pushed, unlocked and unused), package caches once a week (`cleanup --caches`, which clears the whole uv cache unless a running `uv` or `uvx` process locks it), clean pushed agent worktrees (7 days, includes worktrees registered by repos under `~/apps` or `~/apps/tooling` except Orca workspaces under `~/orca/workspaces/` or the configured `DOTFILES_ORCA_WORKSPACES_DIR`; ignored files keep the worktree unless they are in ignored `node_modules/`, `target/`, or `.venv/` directories, and any git clone inside them is finished too), build output in Claude session scratchpads (`/private/tmp/claude-<uid>`), old scratch folders (`agent_scratch_idle_days`, 30), and temp-folder entries (3 days, by content and change time). A folder that a program uses or works in stays ([limits](docs/what-gets-changed.md#temp-cleanup-limits)). The model age rule and [fnm link cleanup](docs/what-gets-changed.md#fnm-shell-links) run independently of free space (`logs/agent-scratch-prune.log`). The [work-session pass](docs/what-gets-changed.md#work-session-maintenance) also prunes idle scratch |
| `com.dotfiles.dotfiles-upgrade` | `dotfiles-upgrade` | Sunday 9:00 AM | Topgrade: Homebrew, casks, tools; company plugins to their newest signed release (opt-in: `auto_upgrade: true`). A run without a terminal waits up to 30 minutes for another dotfiles command (`DOTFILES_UPGRADE_LOCK_WAIT`, in seconds) |

**Git repository maintenance uses Git's own scheduler.** `bin/dotfiles-git-maintenance` registers primary checkouts under `repos_dir` and `repos_dir/tooling` (skipping worktrees, and warning about a `.git` folder Git cannot read) with `git maintenance register` (the list is kept in `~/.gitconfig.local`, so `dotfiles apply` does not drop it) and runs `git maintenance start`, which installs and loads `org.git-scm.git.hourly.plist` (plus daily and weekly jobs). The old `com.dotfiles.git-maintain` agent and `bin/git-maintain` were retired in favor of Git's built-in `prefetch`, `commit-graph`, `loose-objects`, and `incremental-repack` tasks; `dotfiles apply` unloads and deletes the old plist as an orphan. Set `git_maintenance: false` and apply to stop the scheduler and keep the registered repos.

**One LaunchAgent per job.** `dotfiles apply` unloads and deletes:

- a `com.dotfiles.*` agent that the current profile or config skips (for
  example `dotfiles-upgrade` when `auto_upgrade` is false);
- any other agent with the same command as a managed agent, or one that runs
  a script from this checkout (a legacy label prefix or a hand-installed copy).

`dotfiles doctor --module workflow` reports these as
`launchagents.no_duplicate_jobs`, and warns about other agents that only share
a managed agent's name (`launchagents.no_same_name_twins`). It also fails when
a retired label is still installed or loaded (`launchagents.no_retired_jobs`).
Run `dotfiles-launchagent-drift --fix` or `dotfiles doctor --fix --module workflow`
to back up and remove it. A failed bootout leaves the installed plist in place.

Apply keeps eligible loaded jobs with unchanged plists in place, including
telemetry. Unchanged `RunAtLoad` jobs do not run again during apply. Apply
loads missing jobs and polls for up to 20 seconds for a changed job to
unload. It retries bootstrap error 5 after waits of 1, 3, and 6 seconds.
If unloading times out or a job stays off, apply reports the label and prints
a recovery command. Apply retries failed loads on the next run, even when
launchd still lists the label.

Retired and opted-out jobs keep their plists until unload completes.
Explicit and deferred reloads and changed plugin jobs use the same wait
and bootstrap retries. A timeout leaves the installed plist in place.
Failed reloads return an error. Deferred jobs keep their marker for another
attempt, and plugins retry failed loads even if the plist has not changed.
For a plugin job disabled with `launchctl disable`, apply updates the plist,
clears any pending retry, and reports the job as disabled without starting it.

**Persistent daemons (always running)**

| Agent | What it does |
|-------|-------------|
| `com.dotfiles.atuin-daemon` | Shell history sync daemon |
| `com.dotfiles.sleepwatcher` | Run scripts on sleep/wake events |
| `com.dotfiles.chrome-dock-guard` | Event-driven: when a hidden agent Chrome takes the front (Dock click, Cmd-Tab), raise or start your own Chrome (`logs/chrome-dock-guard.log`). If Swift is unavailable or a rebuild fails, the launcher runs the last cached guard and retries the build at the next start. Off with core option `chrome.dock_guard: false` and a headed purpose Chrome |
| `com.dotfiles.pmset-drift-watch` | Records power-settings changes and the names of running programs (no arguments) in `logs/pmset-drift.log`, which only you can read. The drift check verifies its tools before repair. |
| `com.dotfiles.load-sampler` | Read-only: append load, memory, swap, and top CPU processes every 30s (`~/.local/state/dotfiles/load-samples.tsv`) |

**Login-time (run once at login)**

| Agent | What it does |
|-------|-------------|
| `com.dotfiles.capslock-control` | Remap CapsLock to Control |
| `com.dotfiles.gui-path` | Export PATH to GUI session environment |
| `com.dotfiles.rancher-desktop` | Start Rancher Desktop, keep Kubernetes off, wait until the Docker API answers (one restart if it does not) |

**Browser automation (started at login, not kept alive — attach via CDP)**

| Agent | What it does |
|-------|-------------|
| `com.dotfiles.agent-browser-chrome` | The one agents Chrome on port 9223, run through `dotfiles-quit-relay` so a macOS restart can quit it |

At most three browsers run: your own Chrome, the agents Chrome on `9223`, and one locked temporary browser (`temp-browser acquire|status|release`, fresh profile each time). `~/.agent-browser/config.json` sets `"cdp": "9223"`, so agent-browser attaches by default and fails instead of starting its own browser. Keep own-tab discipline (`agent-tab` records it): open your own tab, work only there, and close extra tabs at task end.

The old `chrome-debug` (9222), `debug-chrome` (9224), and `tooling-chrome` (9225) agents are retired; `dotfiles apply` removes them. See [docs/agent-browser-policy.md](docs/agent-browser-policy.md).

The managed agents Chrome is `RunAtLoad` only, with `KeepAlive=false`. If you quit Chrome while shutting down or logging out, launchd and `dotfiles doctor --fix` must not reopen it. They come back on the next login, or you can restart one explicitly with `launchctl start <agent-label>`.

**Disabling an agent:**

```bash
launchctl unload ~/Library/LaunchAgents/<agent-label>.plist
```

To re-enable: `launchctl load ~/Library/LaunchAgents/<agent-label>.plist`. Browser automation agents can also be restarted explicitly with `launchctl start <agent-label>`; `dotfiles doctor --fix` does not reopen them after a manual close.

**Open-file limit for LaunchAgent jobs (one sudo step).** Interactive shells get `ulimit -n 65535` from `.zshrc`. Jobs that launchd starts get launchd's soft default of 256 instead. Parallel node, git, and browser work (for example a parallel agent worker host) runs out of file descriptors at 256. Run this once in a human terminal:

```bash
dotfiles-launchd-maxfiles            # installs /Library/LaunchDaemons/com.dotfiles.maxfiles.plist (sudo)
dotfiles-launchd-maxfiles --check    # exit 0 when the launchd soft limit is >= 4096
```

The root daemon runs `launchctl limit maxfiles 65536 <kern.maxfilesperproc>` at every boot. `dotfiles doctor --module resilience` warns (`resilience.launchd_maxfiles`) until it is in place. Remove it with `dotfiles-launchd-maxfiles --uninstall`.

## Fork & customize

This repo is designed for team adoption. Fork it, then run through the setup:

> **Adopting for your team?** See the [Forking & Adoption Guide](docs/forking-guide.md) for what to keep, remove, and customize.
>
> **Adopting inside your company?** Use [docs/team-onboarding.md](docs/team-onboarding.md) for pilot sizing, GitHub Enterprise, VPN, and support-channel checks.
>
> **Already have dotfiles?** See the [migration guide](docs/migration.md) for moving from plain symlinks, Stow, yadm, or bare git repos.

1. **Fork and clone:**
   ```bash
   git clone https://github.com/<your-org>/dotfiles.git ~/apps/dotfiles
   ```

2. **Initialize chezmoi:** You'll be prompted for profile (`core` or `full`), enterprise toggle, AI tooling opt-in, and optional age encryption.
   ```bash
   chezmoi init --source ~/apps/dotfiles --apply
   ```

3. **Set up personal git config:** The first apply asks for your name and email when the file is missing or still holds the example values, and writes it after your answers. For manual setup, copy the example only if the file is missing. Then edit your details in place.
   ```bash
   cp -n ~/apps/dotfiles/gitconfig.local.example ~/.gitconfig.local
   # Edit ~/.gitconfig.local with your details
   ```

4. **Add personal shell config** (optional):
   ```bash
   (umask 077 && touch ~/.zshrc.local)
   # Add personal aliases, tokens, organization-specific PATH entries
   ```

5. **Run doctor to verify:**
   ```bash
   dotfiles doctor --fix
   ```

### Common customizations

**Add a Homebrew package:**

```bash
dotfiles brew-add broot                    # CLI tool
dotfiles brew-add firefox --cask           # GUI app
dotfiles brew-add maven --full-only        # only in full profile
```

This updates both profile Brewfiles by default. Use `--full-only` for full extras or `--enterprise` for the enterprise block in the installer. Run `dotfiles apply` to install.

**Add a macOS default:**

```bash
dotfiles defaults-add com.apple.dock tilesize 48 int
```

This adds the `defaults write` to `macos.sh` and a `check_defaults` entry in the macos doctor module.

**Create a new doctor module:**

```bash
dotfiles new-module mytools --severity important
```

This scaffolds `modules/mytools/doctor.sh` with a template. Add `check` calls and they're auto-discovered by `dotfiles doctor`.

**Disable a specific health check:**

```bash
dotfiles doctor --skip chrome.devtools     # permanently skip this check
dotfiles doctor --skip enterprise.aws      # skip if you don't use AWS
```

`--skip` stores choices for this machine in `~/.config/dotfiles/overrides`
(`DOTFILES_LOCAL_OVERRIDES` changes the path). The tracked source `.overrides`
remains a shared/legacy input. Unknown IDs change neither file; run
`dotfiles doctor --list` to discover valid IDs. To re-enable a check, remove its
ID from every input that contains it. Each doctor process snapshots both
inputs once. Edits apply on the next invocation; watch mode reloads them
through each new child audit. No cache file is created.

If a work identity intentionally matches your private-email pattern, you can
run `dotfiles doctor --skip git.user_email_is_public_safe` on that machine.
This skips the doctor check for all future identities there, not only the
current email. The separate public push guard still rejects private commit
emails. Remove the override to restore the check.

**Filter by severity (CI / fast feedback):**

```bash
dotfiles doctor --severity critical       # only critical-tier modules — fast, gating
dotfiles doctor --severity important      # critical + important (default sweet spot)
dotfiles doctor --severity cosmetic       # everything (default)
```

Each module declares a tier via a one-line `modules/<name>/severity` file (default: `cosmetic`). Tiers cascade: `--severity critical` runs only critical-tagged modules; `--severity cosmetic` runs every tier. Useful for CI jobs that want to block on `critical` only without skipping the rest of the suite. See [docs/module-reference.md](docs/module-reference.md#severity-tiers) for what each tier means.

See [docs/onboarding.md](docs/onboarding.md) for the full onboarding guide.

## How it works

Both the fast and full Zsh startup paths load `.sh` files from
`/etc/profile.d` and silently skip an empty directory.

### Node versions in zsh

Each full interactive shell gets its own fnm link. Running `fnm use` in
one terminal leaves other terminals alone. Changing directories still
selects the project version. Zsh caches the setup script separately from
the early startup script and refreshes it when fnm changes. It ignores
the old `~/.cache/zsh/fnm.zsh` and leaves existing links alone because
other processes may still use them.

### MCP credentials

Every zsh reads `~/.zshenv.secrets`. Its exports reach unrelated child processes.
Remove old GitHub and Jira token exports there and restart affected shells and agents.
Use `gh auth login` for the GitHub CLI. With AI tools enabled, `jira-token`
reads the `jira-personal-token` Keychain item only when called. It prints the
token, so keep its output out of logs.

For an MCP server, store the token as a Keychain generic password. Set
`dotfiles-mcp-launch` as the server command. Put the secret reference before
`--` and the original command and arguments after it. For example, replace
`<server>` with the Jira command and use the variable name that server expects:

```text
dotfiles-mcp-launch --secret JIRA_PERSONAL_TOKEN=keychain:jira-personal-token -- <server>
```

For GitHub, use `--secret GITHUB_TOKEN=keychain:github-token` if the server
expects `GITHUB_TOKEN`. The item names are examples. The launcher supplies
the token to the server and its descendants.

### One command to start

`dotfiles` with no arguments (or `/dotfiles` in Claude Code or Codex, from
[`commands/dotfiles.md`](commands/dotfiles.md)) is the start screen. It runs in
about 2 seconds and prints one line each:

- **Set up**: is dotfiles installed here (chezmoi and its config), and which profile.
- **Applied**: the same test as `dotfiles apply --if-changed`: files that wait to be applied, or a source that moved since the last full apply.
- **Background jobs**: how many `com.dotfiles.*` LaunchAgents are loaded.
- **Health**: the last doctor run (`--health` runs a fresh `dotfiles-doctor --quiet`). Unreadable history or an incomplete report makes the start screen exit 1 and ask you to run `dotfiles doctor`.
- **Update**: commits behind the remote (a background fetch at most once an hour).

Then a numbered "Needs you" list and a `Next:` line with the exact command.
It never uses sudo and never starts LaunchAgents (some start Chrome or a local
model). It applies or installs only with a yes: `y` at the prompt in a
terminal, or `dotfiles --yes`. Run it from a worktree and it reports the
checkout that this Mac applies, and never applies from the worktree.

Settings: `dotfiles config` shows every setting with its value and source,
`dotfiles config <key>` explains one, and `dotfiles config set <key> <value>`
checks the value against [`config/settings.yaml`](config/settings.yaml) and
saves it under `data:` in `~/.config/chezmoi/chezmoi.yaml`. Agents change
settings the same way. Then run `dotfiles apply`.

Actions: `dotfiles actions` lists every top-level command, and agents read
the same list with `dotfiles actions --json` (`/dotfiles` points them at it).
It is generated from `bin/dotfiles` itself: the dispatch `case` gives the
names, the `--help` text gives the usage, arguments, and what each one does,
the "Usage:" header of the script an arm runs gives the sub-forms
(`subforms`, for example `dotfiles config get <key>`), and comments in a
dispatch arm add the notes. `terminal_only` says why an agent cannot run it
(an editor, a wizard, a person-only step).

`confirm` says what it changes that
is hard to undo, so agents ask first. Each form that needs a yes
(`needs_yes`; `# yes-for:` narrows it to some sub-commands, such as `plugin
remove`) asks y/N on the terminal and refuses without one unless you pass
`--yes` ([`lib/confirm.sh`](lib/confirm.sh): `contribute`, `init`, `update`,
`upgrade`, `uninstall`, `install run` and `restore`, and `plugin add`,
`remove`, and `trust`; `plugin update` asks only when the capabilities
changed). The gate lives in each script, so `dotfiles-update` and `dotfiles
update` ask the same way. Only `apply` and `sync` run without a yes, and
their `unattended` note says why (skills run `apply`; when `auto_sync` is on,
the `com.dotfiles.dotfiles-sync` LaunchAgent runs the same sync script every 30
minutes).

`gated` means a `confirm_*` call is on the form's code path; a
script may still skip the question on some branches. dotfiles
has no UI, so parity covers the CLI and agents. `dotfiles actions --check`
([`tests/dotfiles-actions.bats`](tests/dotfiles-actions.bats)) fails when a
command has no `--help` line, a `--help` line names no command, a usage runs
into its description, or a form that needs a yes takes no `--yes` or has no
`confirm_*` call on its code path (`gated`). It reads the code with a small
shell lexer, so quoted text and heredocs do not count.

`cheat` builds its dotfiles lines from the same list
(without jq it reads the `--help` text in `bin/dotfiles`), and
[`tests/cheat.bats`](tests/cheat.bats) fails when an action is missing from
it. The start screen footer points at `dotfiles actions`.

### File modes

| Source naming | Mode | Deployed as |
|--------------|------|-------------|
| `symlink_dot_*.tmpl` + `home/*` | Symlink | `~/.<name>` → `home/<name>` (edit in place) |
| `dot_*` | Copy | `~/.<name>` (run `dotfiles apply` after editing) |
| `private_dot_*` | Private copy (0700) | `~/.<name>` |
| `encrypted_*.age` | Encrypted | Decrypted at apply time |
| `*.tmpl` | Template | Rendered with chezmoi data |

### Personal overrides

Files you should customize are kept separate and never overwritten:

- `~/.gitconfig.local` — your name, email, org-specific URLs
- `~/.zshrc.local` — personal aliases, tokens, organization-specific PATH entries

### How config is stored

| | **Dotfiles repo** | **Deployed config** |
|---|---|---|
| **Path** | `~/apps/dotfiles/` | `~/.*`, `~/.config/*` |
| **What's in it** | Source of truth — all config, scripts, modules, tests | Symlinks or copies managed by chezmoi |
| **Who edits it** | You — edit source files, run `dotfiles apply` | Chezmoi — deploys from source on apply |
| **Commit to git?** | **Yes** — this is your portable config | **No** — regenerated on every apply |

## How dotfiles compares

| Feature | This repo | Plain chezmoi | GNU Stow | Nix/home-manager |
|---------|-----------|---------------|----------|-----------------|
| **Self-healing** | Checks auto-discovered per module | No health checks | No health checks | Nix guarantees state |
| **macOS defaults** | 148 `defaults write` via lifecycle scripts | Not included | Not included | Via nix-darwin (separate tool) |
| **Profile picker** | Interactive prompt at init time | Manual `.chezmoiignore` editing | Manual stow/unstow | Declarative config file |
| **Time tracking** | Automated stats (runs, time saved, streak) | Not included | Not included | Not included |
| **LaunchAgents** | Doctor, sync, maintenance | Not included | Not included | Via launchd module |
| **Secrets** | age encryption (builtin, zero deps) | age/gpg encryption | Not included | agenix/sops-nix |
| **Cross-platform** | macOS only (focused) | Linux + macOS + Windows | Linux + macOS | Linux + macOS |

**Our niche:** chezmoi handles file management; we add macOS tuning, self-healing health checks, and automation tracking on top.

### Measured scorecard

`scripts/benchmark-run.sh --json` runs dotfiles, chezmoi, GNU Stow, yadm, and
dotbot on one shared workload in temporary HOME directories. It reports cold
apply time, no-op re-apply time, drift detection time, reproducibility, and
manual bootstrap steps. A tool that cannot run (home-manager without nix) is
listed as blocked with a reason. The latest results, sources, and the gaps
where dotfiles is behind are in
[docs/competition/scorecard.md](docs/competition/scorecard.md).

## Performance

Shell startup must stay under 200ms. The nightly `doctor` job benchmarks it. [Run the macOS workflow](https://github.com/fyodoriv/dotfiles/actions/workflows/macos.yml) for a manual check.

Measured on M3 Max, 64GB RAM, 300+ package JS/TS monorepo:

| Operation | Before | After | What changed |
|---|---|---|---|
| `git status` (monorepo) | ~500ms | ~80ms | histogram diff, parallel index, maintenance strategy |
| TypeScript incremental build | ~15s | ~3s | FSEvents watch, Babel cache, UV_THREADPOOL=16 |
| `npm install` (warm cache) | ~45s | ~20s | maxsockets=50, IPv4-first DNS |
| WebStorm GC pauses | 100–500ms random | <1ms | ZGC replaces G1GC |
| Background CPU at idle | ~30% | ~5–8% | Spotlight pruning/exclusions, analytics off, AirPlay off |

### Interactive terminal responsiveness

Ghostty keeps scrollback in memory for every terminal surface. The managed
config uses Ghostty's upstream 10 MB cap to prevent verbose commands from
retaining 100 MB per tab.

`heavy-run` runs heavy commands in a few shared slots (see the `heavy-run` row in
[Standalone scripts](#standalone-scripts)) and sets an absolute nice level of 15.
A nested call reuses a numbered slot or exclusive lock only while the
original run holds it. A helper that outlives the run joins the queue
even if another run has taken the same slot.
`HEAVY_RUN_NICE` selects another absolute level from 0 to 20, including for
nested calls that reuse the lock. An inherited level above the target fails
with status 2 before running the command; it never attempts a priority increase.
Restart a process that still has a higher nice value from an older App
Priority build. The current build clears background CPU and I/O tiers.

The `load-sampler` LaunchAgent writes load, free memory, swap, the top CPU
processes, CPU busy %, and the number of `heavy-run` holders to
`~/.local/state/dotfiles/load-samples.tsv` every 30 seconds. Load also counts threads blocked in the kernel, so high load with
low CPU busy % points to a kernel or I/O stall, not CPU saturation.
A forced power-off loses the macOS log buffer; this file survives it. Run
`dotfiles-load-sampler --report 24` to see the peak load, overload rows, the
processes that recur in those rows, and
the last row before each gap (a freeze, sleep, or reboot).

For per-second metrics and charts, dotfiles installs [Netdata](https://www.netdata.cloud/)
from Homebrew in **local-only** mode: it binds to `127.0.0.1:19999` with
read-only access to the local charts and data API. Telemetry, crash reports,
and the registry are off. Setup requires an unclaimed agent. `dotfiles apply` writes the
config (to both `~/.config/netdata/netdata.conf` and Homebrew's default
`etc/netdata/netdata.conf`) plus `.opt-out-from-anonymous-statistics` in both config directories
before any start, so even a manual start never opens a public listener or
sends anonymous statistics. It backs up a changed Homebrew config first.
Netdata reads its config only at start, so apply also restarts a boot daemon
that is older than its config.
The unprivileged daemon skips the four `powermetrics` probes.
The separate macOS sensors and GPU collectors stay on.

Setup and the 30-minute `dotfiles-sync` job check the Netdata launchd log.
Above 40 MB they keep the newest 5 MB in the same file. The open writer
can keep appending without a restart. The log can grow between checks.
If sync is off, only setup trims it. Run `dotfiles doctor --module workflow`
to see managed launchd logs over 100 MB.

Boot start runs as your unprivileged user (never
root) through `/Library/LaunchDaemons/com.dotfiles.netdata.plist`; run
`dotfiles-netdata-setup --boot-steps` for the numbered one-time `sudo` steps,
and `dotfiles-netdata-setup --verify` to check loopback listeners, the charts
API (`/api/v1/charts`), freshness, reboot-surviving history (2 days at 1s plus
30 days downsampled), and CPU/RSS overhead. Agents query
`http://127.0.0.1:19999/api/v1/charts` first. The `load-sampler` and
`pmset-drift-watch` jobs stay on until Netdata proves equivalent history on
your Mac; `pmset-drift-watch` also records power-settings changes and their
writer processes, which Netdata does not track.

WebStorm terminals identify themselves as `JetBrains-JediTerm`. Their default
fast shell resolves the default fnm Node directly and loads only the
Claude-facing environment. It skips fnm's per-directory setup, full interactive
helpers, completion, and local-MLX startup so Claude Code can open without
competing work. Run `dotfiles-full-shell` in that terminal if you need aliases,
interactive completion, or Node switching after changing directories.

If you create `~/.config/dotfiles/priority-apps.txt`, it replaces the
default lift list. Include each app or tool you want to lift.

## CLI reference

Run `dotfiles <command> --help` or `-h` to see usage without running the
command, checking for updates, or recording a run. For example,
`dotfiles apply --pull --help` shows the options without pulling or applying.
An unknown option stops the command. Pass file targets after `dotfiles apply`.
Use `dotfiles apply --dry-run` to preview them without running doctor.
Leave out `--pull` for a preview. For `dotfiles config set <key> <value>`,
the value after `<key>` is taken literally even when it starts with `-`,
and `--` ends options.

```
dotfiles [--yes] [--health]                       Start screen: set up, applied, jobs, health, updates, Next
dotfiles glove80 [<command>] [--yes]              Check or pair a Glove80 keyboard
dotfiles hook-native <install|rollback>           Enable or roll back the native status guard
dotfiles browser-connect <session>                Wait for the local browser and pin the named session
browser-connect <session>                         Standalone form of the same browser action
dotfiles config [<key>]                           Every setting (value, source, allowed values), or one
dotfiles config get <key>                         Print one value
dotfiles config set <key> <value>                 Check a value against config/settings.yaml and save it
dotfiles actions [<name>] [--json]                Every command: usage, arguments, terminal-only and confirm notes
dotfiles actions --check                          Fail when a command has no --help line (the parity test)
dotfiles apply [--pull] [--no-fix] [--if-changed] Apply dotfiles and run doctor unless you pass --no-fix
dotfiles init [--yes]                             Initialize on new machine (chezmoi init --apply); asks first
dotfiles diff                                     Show pending changes (chezmoi diff)
dotfiles update [--dry-run] [--verbose] [--yes]   Whole-machine update (pull/apply/agentbrew/packages/doctor); asks first
dotfiles maintenance work-session|retry|status     Start the personal Mac pass, retry, or show its receipt
dotfiles upgrade [--dry-run] [--yes]              Upgrade all software (brew, casks, macOS, tools); asks first
dotfiles doctor [--fix] [--fix-all] [--skip ID] [--list] [--quiet] [--report] [--full]
                [--module X] [--severity LEVEL] [--json] [--watch] [--validate-overrides] [--trends]
                                                              Audit configs, optionally auto-fix drift
dotfiles audit [--report]                         Security audit (SSH, secrets, permissions, git)
dotfiles validate [--quick]                       Pre-share verification (paths, secrets, lint, test)
dotfiles defaults-preview [--changed]             Preview macOS defaults changes (no writes)
dotfiles sync                                     Commit tracked/staged local changes + pull remote
dotfiles managed                                  List all managed files
dotfiles status                                   Git status of dotfiles repo
dotfiles stats [--oneliner] [--recalc]            Automation stats (runs, time saved, streak)
dotfiles telemetry [status|on|off|send --dry-run] Anonymous performance numbers to PostHog EU (asked at install)
dotfiles install plan|run|restore                 One-step install with backup and auto-restore (see INSTALL.md)
dotfiles metrics [--days N] [--share FILE]        Agent time, hook blocks, MCP health, machine load (local only)
dotfiles metrics --table                         Every docs/metrics.md metric: value, goal, pivot ((stub) if no data)
dotfiles metrics --baseline                      zsh start median, free disk, LaunchAgent count (same lines as install plan)
dotfiles metrics --gains                         Before vs now from the install receipt, the default shell start, time to configured, minutes saved (estimate)
dotfiles background-parity [--compare FILE] [--stale] Snapshot the background setup; --compare lists each difference from another Mac with its fix
dotfiles contribute [--repo agentbrew|PATH] [--yes] Open a PR upstream from your branch; forks the repo for you; asks first
dotfiles edit                                     Open dotfiles repo in $EDITOR
dotfiles cheat                                    Command reference card
dotfiles plugin <subcommand>                      Company plugins: add, update, remove, list, verify, trust (docs/plugins.md)
dotfiles guard-limits [set <KEY> <value>]         Agent-usage-guard limits; agents propose, only the owner approves (docs/model-configuration.md)
dotfiles leak allow --once [<sha>]                A person allows one leak-gate bypass (needs a terminal; never an agent)
dotfiles memory <subcommand>                      Deprecated: forwards to `agentbrew memory`
dotfiles --help                                   Show the command list
dotfiles --version                                Show the dotfiles commit and date

dotfiles new-module <name> [--severity S]         Create a doctor module
dotfiles brew-add <pkg> [--cask] [--full-only]    Add a Homebrew package
dotfiles defaults-add <domain> <key> <val> <type> Add a macOS default
dotfiles profile [core|full]                      Show or switch profile
dotfiles enterprise [on|off]                      Toggle enterprise mode
dotfiles quickstart [--check]                     Interactive first-run wizard (guided setup)
dotfiles uninstall [--dry-run] [--yes]            Remove dotfiles from this machine; asks first
dotfiles cd                                       Print dotfiles directory (use: cd $(dotfiles cd))
```

For `browser-connect`, start the session name with a letter or digit.
Use only letters, digits, hyphens and underscores. For example, run
`dotfiles browser-connect my-build`. A name like `my.build` exits with
status 2 before the first browser probe.

If another command holds the lock, `dotfiles upgrade` and `dotfiles doctor` exit 75. `doctor` takes the lock when `--fix` is among its arguments, except with `--watch`, which only reads. One command at a time takes over a stale lock, through `~/.dotfiles.lock.guard`.
Wait for the lock owner to finish, then retry. The upgrade logs the skip so
`dotfiles-lock-checked --log` ignores earlier Summary sections.

The weekly upgrade skips Topgrade’s major-release prompt and writes the release notes link to `~/.local/share/dotfiles/logs/dotfiles-upgrade.log`. After every real run, a failed one too, it signs the bottles and the uv Pythons and links the jq shim; the exit status stays the upgrade’s.
Topgrade updates pnpm globals only when a global manifest exists. Run `dotfiles apply` after pulling to replace the old helper path in the [managed config](dot_config/topgrade.toml.tmpl).
If Topgrade or a plugin update fails, the stats log records `"ok":false` and the last successful upgrade date stays unchanged. Dry runs update neither record.


### Glove80 keyboard

Use `dotfiles glove80 keys`, `status`, or `switch` for guidance. The bundled
factory keymap is an assumption; pass `--keymap FILE` for a custom layout.
For a saved custom layout, pass `--keymap FILE` to later `status` and `switch`
calls. They refuse to guess without it. `dotfiles glove80 pair` asks before
opening Bluetooth settings. Clearing an existing keyboard profile removes its
pairing and needs separate approval.

The connection wait is best effort. A stalled system operation may add
shutdown time. A connection does not prove which profile was selected. An
interactive confirmation records the user's assertion after a new connection
only when prior state was known. If state is unknown, or `--yes` is used,
settings can open but the profile is not saved automatically. Diagnostics
record only the Glove80 state in a private local log.

### Standalone scripts

These scripts are added to `PATH` via `bin/` and can be run directly. Scripts marked with a schedule run automatically via LaunchAgent.

**Automation (LaunchAgent-driven)**

| Script | Description | Schedule |
|--------|-------------|----------|
| `cleanup` | Reclaim disk from caches, logs, and build artifacts (`--caches`: package caches only). If removing a cache directory, Node compile cache or user logs fails, cleanup names it, continues and exits 1. If fd is missing, cleanup skips the Node compile cache, user logs and old snapshots. Run `brew install fd` and retry. Gradle caches and `/tmp` `node_modules` folders [in use stay](docs/what-gets-changed.md#temp-cleanup-limits) | On demand, after Topgrade, or from the disk guard (`--caches`) |
| `local-models` | Track the Ollama models your apps reserve in `.agents/local-models`: `status`, `check`, `ensure` (installs Ollama and pulls missing reserved models only when needed), `prune --yes` (removes unreserved old family members after a prompt check and aged unreserved models; dry run without `--yes`), `migrate [--yes]` (retires old family tags; exits 1 on a stale reservation). See [local AI models](#local-ai-models) | On demand; prune every 6 hours |
| `agent-scratch-prune` | Prune unused fnm links older than 72 hours, keeping links named by live programs and saved shell snapshots. Reclaim disk that AI agents leave behind: idle `node_modules`/`.venv`/Cargo `target`, clean pushed worktrees in `~/.codex/worktrees`, old scratch folders in `~/.local/state`, and agent temp entries in the macOS per-user temp folder idle 3 days. The scratch and temp build scans print `Kept build output: tracked files present` if an enclosing checkout tracks files in the folder, or `Kept build output: Git could not check the folder` if the check fails. Both scans still remove idle untracked builds in a new repository with no refs or index. Scratch, goal and temp entries stay if any checkout inside is dirty, locked, recently used, protected, or has commits missing from remote-tracking refs. The check includes local branches and stashes and needs no network. `--dry-run` lists what would go | Every 6 hours (scratch below 150 GB, fnm at any free space) and during [work-session maintenance](docs/what-gets-changed.md#work-session-maintenance) |
| `agent-history` | Keep Claude Code session history small without losing it: transcripts unchanged for `--days` (14) that agentsview holds move into verified zstd packs. A dry run by default that prints counts and sizes only; `--apply` moves, `--restore <session>` puts one back ([rule](docs/observability.md#session-history-retention)) | On demand or weekly with `agent_history_days` |
| `hook-status-native` | Build or roll back the [native status guard](docs/agent-hooks.md) | On demand |

| `dotfiles-git-maintenance` | Register primary checkouts in `~/apps` and `~/apps/tooling` for `git maintenance` and start Git's own scheduler (`org.git-scm.git.*`). `--check` verifies registration and that the loaded scheduler matches its plist. | On `dotfiles apply` and via `git.maintenance_scheduler` doctor fix |
| `morning` | Fast-forward active repos, check health, and summarize notes, disk and CPU. If doctor fails, the briefing finishes and exits nonzero without saying you are ready. A macOS update check with no answer reads "not checked" | Manual or daily at 8:30 AM when opted in |
| `network-watchdog` | Verify and restore connectivity with signed native TCP probes; `--check-only` is a fast silent 0/1 check. One answering endpoint counts as connected | Once per wake (from `~/.wakeup`) or on demand |
| `rancher-desktop` | Start Rancher Desktop and wait until the Docker API answers | At login |
| `dotfiles-quit-relay` | Run a LaunchAgent Chrome so a restart, shut down, or log out can quit it: a small accessory app (`lib/quit-watcher.swift`) gets the quit request that Chrome ignores, and the relay sends Chrome SIGTERM (issue #298). It also runs `agent-tab-window` for a `--silent-launch` Chrome, and `agent-browser-1password` for a Chrome with a profile folder and a CDP port | Inside the agent Chrome LaunchAgent |
| `agent-browser-chrome-quiet` | Start the agent Chrome without reopening old windows: empty `<profile>/Default/Sessions`, then run Chrome in its place (core option `chrome.quiet_launch`, #913) | Inside the agent Chrome LaunchAgent, when the option is on |
| `dotfiles-chrome-dock-guard` | Hand a Chrome Dock click from a hidden agent Chrome to your own Chrome (`--classify ARGV`, `--decide WINDOWS ARGV`, and `--selfcheck AUTO WIN OWNER FRONT MISSED` for tests; re-checks the front app every 15s and hands off a missed windowless agent Chrome in place, restarting only when `NSWorkspace` loses its frontmost app while the window server has a front window; never terminates a browser) | Always running (LaunchAgent) |
| `dotfiles-netdata-setup` | Configure and validate the local-only Netdata monitor: loopback-only read API, telemetry off, unprivileged boot plist; `--check`, `--verify`, `--boot-steps` | On `dotfiles apply` and on demand |
| `dotfiles-retire-keepawake` | Stop the retired manager's recorded `caffeinate` children, remove its jobs and leave active Amphetamine sessions for review; `--check`, `--dry-run` | On `dotfiles apply`, `doctor --fix`, and on demand |
| `dotfiles-pmset-drift-watch` | Log who changed power settings (read-only) | On power-plist write + every 5 min |
| `dotfiles-updates-landed` | Say once a day that background updates landed (tooling-sync, dotfiles-upgrade record them) and the checkup should run; `--ack` marks them seen (#301) | An agent session-start hook; the checkup runs `--ack` |
| `dotfiles-launchagent-drift` | Check loaded arguments, KeepAlive jobs, rendered log paths, and [required tools in a clean Bash environment](docs/module-reference.md#workflow-dynamic) for registered jobs. `--fix` repairs jobs after the safety checks pass. | After `dotfiles apply` (update-tooling) |
| `dotfiles-background-parity` | Print a machine-independent snapshot of the background setup (each LaunchAgent with its state, plist hash and launcher name, retired and unexpected jobs, power settings). `--compare FILE` lists each difference from another Mac's snapshot with its one fix command and marks setting-driven differences "intended"; `--stale` lists installed jobs older than their template. Read-only (`dotfiles background-parity`, [#1424](https://github.com/fyodoriv/dotfiles/issues/1424)) | On a second Mac, after `dotfiles apply` and `agentbrew sync` |
| `dotfiles-post-refresh <applied-agentbrew-checkout>` | Check the applied AgentBrew version, sync, shared memory, and stale LaunchAgents. Repair memory only after a failed check. Confidence repair requires a successful dry run and verified backup. Exit 1 on a failed check and list any project-memory sync advisory for the owner. | From the applied dotfiles checkout after a tooling refresh |
| `dotfiles-agentfile-resync` | Rewrite `~/.config/agentbrew/Agentfile.yaml` from the merge apply writes, then the apply-time sync script in the background (the fix of `agentbrew.global_agentfile_in_sync` and `agentbrew.claude_model_in_sync`) | `dotfiles doctor --fix --module agentbrew` |
| `dotfiles-load-sampler` | Keep at least 7 days of load history on disk (cut when 10% over); `--report [hours]` shows peaks, top processes under overload, and gaps | Every 30 seconds |

**Git workflow**

| Script | Description |
|--------|-------------|
| `oc` / `dotfiles-opencode` | Open the shared service supported by the installed OpenCode version, including from noninteractive shells |
| `git-safe` | Guard destructive git commands in multi-agent repos |
| `hotfix` | Branch from the default branch, stash current work, prep a quick hotfix |
| `land` | Human-only: push feature branches of github.com checkouts whose push URL is `DISABLED`, and open their PRs |
| `pr` | Commit tracked/staged changes, push, and open a draft GitHub PR |
| `review` | Check out a PR and list changed files. Optional tests use the Makefile test target first, then a package test script with npm or, if unavailable, Yarn. A failed suite returns its exit code and skips the browser prompt. |

`dotfiles sync` and `pr` never auto-stage untracked files. Stage a new file
explicitly with `git add <path>` when you want those helpers to include it;
otherwise untracked files are left alone to avoid committing another agent's
scratch work. If an untracked file blocks a fast-forward, move the files
that Git lists outside the checkout and retry `dotfiles sync`.

**Development setup**

| Script | Description |
|--------|-------------|
| `new-project` | Scaffold a react/node/lib/python project with best-practice defaults |
| `setup-chrome` | Apply dev-friendly Chrome settings and performance flags |
| `temp-browser` | One locked, disposable agent browser: `acquire --owner <id> --reason <text>` prints the CDP port (fresh headless profile); add `--wait [--timeout <seconds>]` to queue (default 30); `status`; `release --owner <id>` stops it and deletes the profile. `acquire --headed` (or `TEMP_BROWSER_HEADED=1`) opens a visible window in the background for sign-in; headless mode warns on stderr. `TEMP_BROWSER_LAUNCH=<cmd>` receives the selected mode. The fresh profile gets the 1Password extension (`agent-browser-1password`). [Lease and launcher contract](docs/agent-browser-policy.md#the-temporary-browser). Exit 3 = busy or wait timeout |
| `agent-tab` | Owner, reason, and lease per tab of the agents Chrome (9223): `open --owner --reason [--lease] <url>`, `list`, `close --owner <id> <tab>`, `renew`; owner-only page commands `text`, `eval` (`-` reads the script from stdin), `nav`, `shot`, `upload` (file into a file input; refuses key, keychain, credential files and hard links unless `--force`); `health [--fix]`; `clear-cookies <domain>`; `window` (one background window when Chrome has none). `AGENT_TAB_OWNER` sets the default owner. Acting on another owner's live tab exits 3 |
| `agent-browser-1password seed <user-data-dir>` / `enable <cdp-port>` | Put the 1Password extension in a browser that code starts, with no click: `seed` (before Chrome starts) makes Chrome install it from the Web Store and copies the native messaging manifest; `enable` (beside a running Chrome) turns the installed extension on over CDP. `dotfiles-quit-relay` and `temp-browser acquire` run both. Does nothing without 1Password on the Mac or with `AGENT_BROWSER_1PASSWORD=0`. [Details](docs/agent-browser-policy.md#1password-in-the-agent-browsers). Exit 3 = not installed in time |
| `agent-tab-window <port>` | Wait up to 30 s for a purpose Chrome's CDP port, then run `agent-tab window`, so a `--silent-launch` Chrome has one background window and opening a tab takes no focus (#911). `dotfiles-quit-relay` runs it at every windowless Chrome start. Exits 1 if CDP never answers |
| `slack-draft` | [Manage Slack drafts](docs/agent-browser-policy.md#slack-drafts-slack-draft) in an owned tab. Use `open`, `attach <tab> <file> [--channel <id> [--thread <ts>]]`, `read <tab> <channel> [thread_ts] [--show-text]`, `clear <tab> <channel> [thread_ts] [--yes]`, `count <tab> <text> --to <name>`, `delete <tab> <text> --to <name> [--all] [--yes]`. Redirected `read` requires `--show-text`. `clear` and `delete` ask first unless you pass `--yes`. `SLACK_DRAFT_URL` holds your workspace URL for `open`; no URL is stored in the repo. [Drafts readiness and retry](https://github.com/fyodoriv/dotfiles/blob/293cf8af88f4648020c9c2562d1eb855419a2874/docs/plans/slack-draft-readiness-retry.md). |
| `agent-browser-temp-route` | Routes agent-browser calls with `--session-name`, `--profile`, or `--extension` to `temp-browser` through its lock; fails with the holder and reason when held |
| `dotfiles-defaults-reapply` | Restore managed preferences once per major macOS upgrade. Use `--profile core` for core only or `--undo` to restore the previous values. [Details](docs/what-gets-changed.md#major-macos-upgrades) |
| `dotfiles-mise` | Opt-in `mise bootstrap` pilot (pinned mise 2026.12.2): `ensure`, `adopt`, `plan`, `status`, `apply`, `heal`, `undo`. chezmoi stays authoritative until cutover. [Pilot guide](docs/mise-bootstrap.md) |

**Utilities**

| Script | Description |
|--------|-------------|
| `kimi-usage` | Show remaining Kimi subscription quota and an optional 5-hour exhaustion forecast; see [model-configuration.md](docs/model-configuration.md#kimi-code-plan-in-opencode) |
| `dotfiles-lock-checked` | Run a dotfiles command; treat a `[lock] Skipping`/`Timed out` run as not applied, wait, re-run, exit 75 if still locked. `--log FILE` checks a `dotfiles-upgrade` log (lock skip or no Summary = did not run) |
| `cheat` | Quick cheatsheet for all custom commands and shortcuts; the `dotfiles` commands come from `dotfiles actions` |
| `orca-hook-check` | Check Orca hooks in `settings.json` under `CLAUDE_CONFIG_DIR` (default `~/.claude`) and `hooks.json` under `CODEX_HOME` (default `~/.codex`). Allow at most one Orca hook per event. Each must fail open within 2 s by default, even when Orca quits or crashes. The check repeats both cases with the root set for commands that read `ORCA_AGENT_HOOK_ROOT`. Use `--budget` to change the timeout or `--no-probe` to skip execution. See [agent-hooks.md](docs/agent-hooks.md#orca-hooks-in-the-shared-hook-files) |
| `note` | Append timestamped notes to a daily markdown file |
| `status` | Show system info, dotfiles version and agent status. Bash counts modules when `fd` is unavailable. The port scan uses `lsof -w` where supported and pipes results without temporary files. An empty `lsof` result means no listening ports. If `lsof` fails, the dashboard keeps any ports it found, marks the list unknown and exits 1. |
| `timer` | Pomodoro-style countdown timer with macOS notification |
| `graceful-restart` | Wait for active processes to finish. Stop if uncommitted changes remain, even with `--now` |
| `dotfiles-install-aws-gcloud` | Install AWS CLI v2 (`~/.local/aws-cli`) and the Google Cloud SDK (`~/google-cloud-sdk`) as user-dir installs linked into `~/.local/bin`, without brew Python. Runs on every apply on enterprise machines; skips tools already installed. `--aws`, `--gcloud`, `--dry-run` |
| `dotfiles-python-tls-relax` | Opt one Python venv (`<venv>`, `--remove` to undo) into clearing only OpenSSL `VERIFY_X509_STRICT`, for a TLS-inspection proxy whose root CA marks basicConstraints non-critical (Python 3.13 rejects it). Chain, hostname, and expiry checks stay on; it also patches urllib3 and points httplib2 at `SSL_CERT_FILE` |
| `dotfiles-mcp-launch` | Start an MCP server with secrets read by reference (`--secret NAME=keychain:<item>`), an optional CA bundle and minimal PATH; refuses `@latest` and unpinned `npx -y`. Secrets never go into shell profiles |
| `dotfiles-mas-upgrade` | Upgrade App Store apps one at a time and skip Xcode. If `mas outdated` fails, report the error and stop before upgrading any app. |
| `dotfiles-install-codex` | Install the npm Codex CLI and restore `~/.local/bin/codex`; `--upgrade` updates it. ChatGPT.app keeps its separate bundled CLI. See [Codex health checks](docs/module-reference.md#codex) |
| `dotfiles-node-upgrade` | Switch Node (latest LTS or a version) in one step: fnm default, `~/.node-version`, `~/.local/bin/{node,npm,npx,codex}`, and the `com.agentbrew.*` plists. Reinstalls the managed Codex CLI on the new Node. Old versions stay installed. Also `dotfiles upgrade --node [VERSION]` |

**Build and test infrastructure**

| Script | Description |
|--------|-------------|
| `bats-affected` | Print bats test files affected by current git changes (`--pairs`: with the changed file behind each) |
| `heavy-run` | Run heavy commands (full suite, e2e, timing) on this Mac at `nice 15`, one at a time by default, in shared slots under `~/.local/state/heavy-run` (private to you: the folder is mode 0700). The slot count is 1 (set `heavy_run_slots` to run more at once). The first run always starts; another starts only when a slot is free, memory pressure is normal, and the last start was `heavy_run_ramp_seconds` ago (15). Under memory `warn`, one run of 30 seconds or less may start beside it. `heavy-run --exclusive <command>` runs alone once no job is active. `heavy-run --browser <command>` is a normal queued run that also counts toward `heavy_run_browser_slots` (1), and a browser test command (`playwright test`, `e2e*`/`ui*` scripts, `make e2e`, `e2e.sh`) [counts without the flag](docs/agent-hooks.md#browser-runs-heavy-run---browser): browser tests from every project share that limit, and a browser run that waits only for it never holds back runs that need no browser. A nested `heavy-run` inside a slot runs at once, so start the outer run with `--browser` to count it. It returns status 75 if the wait limit expires while it is still waiting. Once it takes the lock, the command starts even if the last scheduler pass crossed the deadline. A crashed run frees its slot at once (the kernel drops its flock). An idle run (no CPU for `heavy_run_idle_seconds`, 600) is [reported, or stopped if you ask](docs/agent-hooks.md#hung-runs-idle-watchdog-and-time-limit). The command sees `HEAVY_RUN_SLOT`. Waiters run in arrival order, except that a command which last passed in `heavy_run_short_seconds` (60) or less goes ahead of longer ones ([how](docs/agent-hooks.md#short-runs-first-and-wait-reasons)) (numbered ticket files in `queue/`; a ticket nobody holds is dropped; a waiter whose caller died leaves the queue and exits 129 unless its output goes to a file, it runs under `nohup`, or `HEAVY_RUN_KEEP_ORPHAN=1`). One `heavy-run` process at a time is the scheduler: it reads the settings live and decides for every waiter, and older `heavy-run` waiters keep their place through a gate ticket (known limits: a stopped Ctrl-Z scheduler holds the queue until resumed, and a scheduler keeps its code until it exits). If slot or queue access fails, the status report and Mac dashboard mark the affected part unknown. The command exits 1 even with a load cap. `heavy-run status` and `heavy-run --status` list running slots with elapsed time and show why each queued run waits (no free slot, memory pressure, free disk below `heavy_run_min_free_disk_gb`, ramp, an exclusive run); `scripts/heavy-run-bench.sh` measures the median wait of 1 slot vs. N; each run appends `waited=<seconds>` to `~/.local/state/dotfiles/heavy-run-waits.log` (`HEAVY_RUN_WAIT_LOG` moves it). The agent hook `agent-hooks/require-heavy-run.sh` blocks unwrapped full suites and builds, project gate scripts (`check.sh`, `e2e.sh`, `public-readiness.sh --first-run`) and parallel or whole-suite `pytest`, and prints the exact `heavy-run` command to run instead (single-file runs pass; `HEAVY_RUN_HOOK=off` turns it off). `headless-chrome-unlocked` counts headless Chrome runs outside the lock and names the command, project and git hook that started each one; the resilience doctor warns above 3 |
| `cached-run` | Skip commands when the git working tree hasn't changed; `--per-file` skips each file that already passed unchanged (`make lint`, `make test`, the install e2e) |
| `check-all` | Run cached lint and tests across `~/apps` repos. An empty folder reports `Passed: 0` on macOS Bash. |

## Environment variables

User-configurable variables that customize dotfiles behavior. Set them in `~/.zshrc.local` or your shell profile.

| Variable | Default | Purpose |
|----------|---------|---------|
| `DOTFILES_REPOS_DIR` | `$HOME/apps` | Directory containing git repos for `morning`, `dotfiles-git-maintenance`, and doctor checks |
| `DOTFILES_GIT_MAINTENANCE` | `true` | Set to `0` to skip registering repos and starting Git's maintenance scheduler |
| `DOTFILES_STATS_FILE` | `$HOME/.dotfiles-stats.jsonl` | JSON Lines file tracking automation statistics (time saved, runs) |
| `DOTFILES_TELEMETRY` | *(unset)* | Set to `0` to send no [telemetry](#telemetry). At install it records your answer as no. |
| `DO_NOT_TRACK` | *(unset)* | Any value except empty or `0` sends no [telemetry](#telemetry). At install it records your answer as no. |
| `DOTFILES_CI` | `false` | Set to `true` in CI to skip macOS-specific checks (spotlight, pager, etc.) |
| `DOTFILES_DOCTOR_NOTIFY` | `0` | Set to `1` to enable macOS notification banners after `dotfiles-doctor` runs (failures and `--fix` successes). Default off; logs and exit codes unchanged. |
| `DOTFILES_NETWORK_TARGETS` | Anthropic, GitHub URLs | Space-separated URLs for network watchdog connectivity checks |
| `TERMINAL_LOG` | (unset) | Set to `1` to enable terminal session logging to `~/.local/share/terminal-logs/` |
| `DOTFILES_UPGRADE_IDLE_SECONDS` | `300` | Seconds without Topgrade output before interrupting an unattended upgrade step. Accepts 1 to 3600. |
| `FIX_TIMEOUT` | `30` | Seconds to wait for each auto-fix command in `dotfiles doctor --fix` |
| `EDITOR` | `vim` | Default editor for git commits and `dotfiles edit` |
| `GIT_SAFE_BYPASS` | (unset) | Set to `1` to bypass git-safe guards: `GIT_SAFE_BYPASS=1 git reset --hard` |
| `NO_COLOR` | (unset) | Disable ANSI colors in all dotfiles output ([no-color.org](https://no-color.org/)) |
| `FORCE_COLOR` | (unset) | Force ANSI colors even when stdout is not a TTY |

**AI tooling** (available when `use_ai_tools: true` in chezmoi config):

| Variable | Default | Purpose |
|----------|---------|---------|
| `AGENT_BROWSER_IDLE_TIMEOUT_MS` | `600000` | Keep agent-browser daemon alive (ms) between commands |
| `AGENT_BROWSER_DEFAULT_TIMEOUT` | `15000` | Page load timeout (ms) for agent-browser |
| `AGENT_BROWSER_SESSION` | (auto-set for agents) | Stable daemon/session identity. Dotfiles-assigned agent sessions attach to `--cdp 9223` by default; a caller-provided value is the explicit isolation escape hatch for non-SSO work. |
| `AGENT_BROWSER_PROFILE` | (unset) | Optional custom profile for non-managed launches. Must not point at launchd-owned profiles under `~/.agent-browser/{chrome-profile,debug-profile,tooling-profile}`; the shell wrapper converts those to `--cdp` attach or refuses. |
| `AGENT_BROWSER_NO_AUTO_CDP` | (unset) | Opt out of default/implicit-session auto-attach to port 9223. Does not permit launching against launchd-owned profiles. |
| `AGENT_BROWSER_ALLOW_FOCUS` | (unset) | When set (or with `--headed`), skip post-command focus-steal logging. Headless CDP is the default; dotfiles never hides Chrome or re-activates your prior app. |
| `AGENT_BROWSER_ARGS` | (unset globally) | Optional launch args for cold-path agent-browser Chrome spawns only. The shell wrapper sets `--headless=new` inline on the cold path; it is cleared on `--cdp` attach so launchd Chromes never inherit extra flags. |

**Enterprise secrets** (set in `~/.zshenv.secrets`, never tracked in git):

| Variable | Purpose |
|----------|---------|
| `SPLUNK_MCP_URL` | Splunk MCP server endpoint |
| `JENKINS_URL` / `JENKINS_USER` / `JENKINS_TOKEN` | Jenkins CI credentials |

## Repo layout

```
dotfiles/
├── home/                        Actual config content (symlinked to ~/)
├── bin/                         Scripts (38+ — added to PATH)
├── modules/                     Health check modules
│   └── */doctor.sh              Per-module checks using check(), check_symlink(), check_managed()
├── lib/                         Shared libraries (colors.sh, stats.sh, output.sh)
├── macos.sh                     Core macOS defaults
├── macos-visual.sh              Visual prefs, full only
├── macos-apps.sh                App-specific prefs, full only
├── launchagents/                macOS scheduled task templates
├── .chezmoiscripts/             Lifecycle scripts (brew, macos, launchagents, agentbrew)
├── dot_*                        Copy-mode config files (→ ~/.<name>)
├── private_dot_ssh/             SSH config (restricted permissions)
├── symlink_dot_*.tmpl           Symlink templates (→ ~/.<name>)
├── tests/                       bats test suite
├── docs/                        User stories, RFC, security model
└── .github/workflows/           Linux CI, nightly macOS checks and Brew audit
```

See [AGENTS.md](AGENTS.md) for the detailed repo layout with ownership boundaries and data flow.

## Development

```bash
make lint           # shellcheck all scripts (skips scripts that passed unchanged), plus grep -q pipe tails in libs and templates
make lint-full      # the same checks, no cache
make lint-tasks     # one task source: tasks are GitHub issues, so no TASKS.md
make test           # affected tests only; skips a test that passed with the same inputs
make test-all       # full suite (cached)
make test-force     # full suite, no cache
make check          # lint + task-source check + perf gate + test + e2e when needed
make perf-gate      # fail when a tracked command got over 10% slower than the merge-base (part of make check)
make install-deps   # install dev dependencies (required + optional tools)
make fmt            # format shell scripts with shfmt
make count          # show test, module, and check counts
make coverage       # run tests via bin/dotfiles-coverage and enforce .shell-coverage-floor
make clean          # remove test cache and tmp artifacts
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for architecture and editing rules. The backlog is [GitHub issues with the `tasks.md` label](https://github.com/fyodoriv/dotfiles/issues?q=is%3Aissue+is%3Aopen+label%3Atasks.md).

### Where tests run

CI is Linux only; macOS coverage is the local gate and the nightly job.

- **Your machine**: `make lint` before a commit. Agents run nothing else here: the hook `agent-hooks/block-local-tests.sh` refuses Bats and `make check`/`test*`/`e2e` in a dotfiles checkout (a human sets `DOTFILES_ALLOW_LOCAL_TESTS=1` to run tests by hand). The private-pattern leak gates (pre-commit, pre-push, `bin/gh`) run only here.
- **PRs and pushes** run lint, repository audits and affected Rust checks on Ubuntu. PRs run the Bats files selected by `bin/bats-affected`. Pushes run the full Bats suite. Native tests report a skip reason on Linux. New commits cancel superseded PR runs only.
- **Nightly macOS** runs doctor and the full suite including macOS-only tests, install e2e, performance checks and native integrations. Sunday coverage uses a separate schedule. These jobs do not block merges or releases. Run `gh workflow run macos.yml --ref <branch>` for native results before merge. See [CI setup](docs/ci-setup.md).

So push, watch the hosted `CI` run by its ID (`ci-watch-fail-fast.sh`, see [docs/ci-setup.md](docs/ci-setup.md)), and merge only when the hosted checks are green.

`make install-deps` installs the Homebrew tools used by local validation:
required for `make check`/tests (`shellcheck`, `bats-core`, `parallel`,
`chezmoi`, `commitlint`, `fd`, `gitleaks`, `jq`) plus the optional `shfmt` helper
for `make fmt`.
`make coverage` is served by the in-tree `bin/dotfiles-coverage` harness, so
no extra Homebrew formula is required there. The shared coverage floor lives
in `.shell-coverage-floor`; set it from the latest full `make coverage`
percentage with at most a 1.0 point buffer, then raise it only in changes that
add or strengthen tests. In a fork that keeps a `TASKS.md`, `make lint-tasks` uses the pinned
`@tasks-md/lint` version from `.tasks-lint-version` and then enforces
single-line `Hypothesis`, `Success`, `Pivot`, `Measurement`, and `Anchor`
fields on every task, so keep Node/npm available through your normal
Node manager.

The monthly Brew manifest audit can be rerun locally without installing every
package:

```bash
.github/scripts/brew-audit-manifest.sh
BREW_AUDIT_SKIP_LIVECHECK=1 .github/scripts/brew-audit-manifest.sh
```

Livecheck calls have a per-entry timeout; use the skip mode for metadata-only
reruns when Homebrew networking is slow.

### For developers

| Document | Contents |
|----------|----------|
| [AGENTS.md](AGENTS.md) | Codebase guide, repo layout, ownership boundaries (for AI agents and contributors) |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Development workflow, architecture, and editing rules |
| [docs/ci-setup.md](docs/ci-setup.md) | CI configuration for team forks (GH Actions, GHE, branch protection) |
| [docs/architecture.md](docs/architecture.md) | End-to-end system architecture, data flow, module discovery |
| [docs/security-model.md](docs/security-model.md) | Trust boundaries, privilege escalation, secrets handling |
| [docs/module-reference.md](docs/module-reference.md) | Every health check, by module |
| [docs/forking-guide.md](docs/forking-guide.md) | How to fork and adapt for your team |
| [docs/migration.md](docs/migration.md) | Migrating from plain symlinks, Stow, yadm, bare git repos |
| [docs/workspace.md](docs/workspace.md) | Multi-workspace discovery and the `dotfiles-workspace status` rollup |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Symptom-first troubleshooting with causes and fixes |

## Troubleshooting

> **Full guide**: [docs/troubleshooting.md](docs/troubleshooting.md) — symptom-first entries with causes and fixes.

Quick fixes for the most common issues:

| Symptom | Fix |
|---------|-----|
| Shell takes >200ms to start | `dotfiles doctor --fix --module shell` (regenerates caches) |
| `command not found: brew` | Install Homebrew, then `source ~/.zshrc` |
| `dotfiles doctor` fails on first run | `dotfiles doctor --fix` (auto-repairs most checks) |
| `chezmoi init` fails with age error | Re-run init with `use_encryption: false`, or generate a key first |
| LaunchAgents not loading | `dotfiles doctor --fix --module workflow` |
| Git is slow | `dotfiles doctor --fix --module git` (disables fsmonitor) |
| `~/.gitconfig.local` not found | Create it with your `[user] name` and `email` |

> For organization-specific issues (SSH to github.example.com, enterprise module failures), see your org overlay's onboarding guide.

## FAQ

### Will `chezmoi apply` overwrite my changes?

No. Symlinked files point directly to `home/*` in this repo — chezmoi only manages the symlink. Copy-mode files are overwritten, but `dotfiles diff` always shows what would change.

### Where do I put personal secrets?

Keep [MCP credentials](#mcp-credentials) in Keychain. Only put settings needed by every shell in the gitignored `~/.zshenv.secrets`. See `home/zshenv.secrets.example` for the template. For encrypted secrets, use chezmoi's age encryption (`encrypted_*.age`).

### Where do I put personal aliases?

`~/.zshrc.local` — sourced at the end of `.zshrc`, gitignored, never overwritten. When an installer appends lines to `~/.zshrc` (a link to the tracked `home/zshrc`), `dotfiles-sync` and `dotfiles doctor --fix` move them to `~/.zshrc.local`. The OpenCode upgrade step does not append at all: `home/zshrc` and `dotfiles-upgrade` put `~/.opencode/bin` on `PATH` when it exists, so its installer skips the edit.

### How do I add a new tool?

```bash
dotfiles brew-add <package>              # adds to both profile Brewfiles
dotfiles brew-add <package> --cask       # GUI app
dotfiles brew-add <package> --full-only  # only in full profile
```

### How do I switch profiles?

```bash
dotfiles profile full    # switch to full
dotfiles profile core    # switch to core
dotfiles profile         # show current
```

Then `dotfiles apply` to deploy.

### What's the difference between dotfiles and agentbrew?

| Concern | Owner |
|---------|-------|
| Shell, git, macOS, SSH, editor config | **dotfiles** |
| AI model defaults (Claude Code model pin) | **dotfiles** (opt-in via `use_ai_tools`) |
| AI agent MCP servers, skills, rules, commands | **agentbrew** |

Rule: never have both repos write to the same target path.

### `dotfiles doctor` shows failures — is that bad?

Not always. Common benign failures: `enterprise.*` checks (only if enterprise enabled), `claude.*` (run `agentbrew sync`), `agent.*` (run `dotfiles doctor --fix`). Use `--skip <id>` to permanently dismiss.

### How do I check just one module?

```bash
dotfiles doctor --module git         # only git checks
dotfiles doctor --fix --module ssh   # fix SSH checks only
```

### How do I see all check IDs?

```bash
dotfiles doctor --list               # all check IDs across all modules
```

Each ID follows the pattern `<module>.<check>` (e.g., `tool.delta`, `ssh.agent_keychain`). Use these IDs with `--skip` to permanently dismiss individual checks; typos are rejected without changing either override input.

### What if I don't enable enterprise mode?

Everything works fine without it. Enterprise mode adds AWS CLI, Kubernetes tools, Gradle, Java 21, and enterprise SSH config — tools needed for backend/infrastructure work. If you're a frontend developer or don't need cloud tooling, skip it. You can enable it later with `dotfiles enterprise on`.

### How do I permanently skip a check?

```bash
dotfiles doctor --skip tool.delta     # skip the delta check forever
```

See [override storage](docs/faq.md#how-do-i-permanently-skip-a-check) for the
machine-local file, shared input, and steps to re-enable a check.

## Releases

**Release on need** runs after push CI on `feat/chezmoi`. It checks that the commit is still the branch tip and that push checks passed, including OSS Readiness. A stale, missing or failed check stops publication. Retry with `gh workflow run release-on-need.yml --ref feat/chezmoi` after the checks pass.

The largest change since the highest reachable `vMAJOR.MINOR.PATCH` tag sets the [version](https://semver.org/). The first release starts from `v0.0.0`.

- `fix` or `perf` bumps the patch.
- `feat` bumps the minor version.
- A breaking change (`!`, `BREAKING CHANGE:` or `BREAKING-CHANGE:`) bumps the major version, or the minor version before 1.0.
- Other changes alone do not trigger a release.

The job pushes an annotated tag and publishes a GitHub Release with commit subjects. It never commits to the branch. A manually pushed `v*` tag still runs `release.yml`. If publication fails after the automatic tag push, inspect that tag and finish its release with `gh release create <tag> --verify-tag --generate-notes`.

## License

MIT
