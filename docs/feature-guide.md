# Dotfiles features ranked by attention cost

Start with the installer preview, the core profile, and the doctor. Together
they make a Mac repeatable, show what changed, and catch drift. Add features
that solve a problem you already have.

## How to read the ranking

The baseline is a macOS developer who uses Git and the terminal on one Mac.
Scores are editorial judgments from the source and its activation rules.
The [proof section](../README.md#proof) and [metrics reference](metrics.md)
have measured results and distinguish estimates from observations.

| Score | Usefulness (U) | Attention (A) |
|---|---|---|
| 1 | Narrow, occasional convenience | Automatic after install or one quick command |
| 2 | Helps with an occasional, specific task | One choice or occasional review |
| 3 | Helps a recurring workflow or a specific audience | Fresh setup, a change with side effects, or periodic triage |
| 4 | Saves substantial recurring work or prevents costly errors | Dependencies, credentials, hardware, or ongoing decisions |
| 5 | Core to a repeatable, healthy developer Mac | Sustained administration across users or machines |

Priority is **U − A**, highest first. Features with the same difference share a
rank. Higher usefulness comes first within that rank. Attention counts setup,
prompts, review, maintenance, and recovery. The initial installation is counted
in the installer row. Disk space, battery use, and CPU matter here when they
create choices or repair work for the user.

The table describes checked-in behavior at `1b46eb65`, the default branch reviewed on
2026-12-03. Installed apps, profile, machine settings, and plugins determine
what actually runs. Use [configuration](../config/settings.yaml),
[the deployment rules](../.chezmoiscripts/run_onchange_launchagents.sh.tmpl),
and [the doctor reference](module-reference.md) for the exact gates.

## Rank 1 · score +4

| Feature | U/A | Benefit | Activation and attention | Source |
|---|---|---|---|---|
| Start screen | 5/1 | See installation, apply, job, health, and update status in one place. Get a next command. | Run `dotfiles` to see the summary. `--health` requests a fresh check. Apply or install requires consent. | [Start command](../bin/dotfiles-start) |
| Doctor and repair | 5/1 | Find broken settings, tools, and jobs. Use a targeted repair when a check provides one. | `dotfiles doctor` reports current health. `--fix` repairs eligible checks from the applied source. The weekly job runs repair. Review remaining failures or save a machine-specific skip. | [Doctor](../bin/dotfiles-doctor), [checks](module-reference.md) |
| Shell and command-line defaults | 5/1 | Get consistent PATH, runtime selection, useful completions, searchable history, fuzzy search, faster directory switching, and a ready prompt. | Core provides zsh config and tools such as fnm, direnv, Atuin, fzf, zoxide and Starship. Put personal additions in `~/.zshrc.local`. | [Shell](../home/zshrc), [environment](../home/zshenv), [Atuin](../dot_config/atuin/config.toml) |

## Rank 2 · score +3

| Feature | U/A | Benefit | Activation and attention | Source |
|---|---|---|---|---|
| Installer and backup restore | 5/2 | Set up or refresh a Mac with a baseline, backup, and critical-error recovery. | Preview with `plan`, choose a profile, then run the installer. Quickstart offers a guided path. Restore covers backed-up settings and files. Review packages and lifecycle tools separately after a restore. | [Installer](../bin/dotfiles-install), [install guide](../INSTALL.md) |
| Managed files and personal overrides | 5/2 | Reproduce shared config across Macs and keep identity, aliases, and secrets specific to a machine. | Use `managed` and `diff` to review files, then `apply`. Review lifecycle changes too. Use `--if-changed` for a guarded skip. | [Dispatcher](../bin/dotfiles), [change inventory](what-gets-changed.md) |
| Git defaults and publishing safeguards | 5/2 | Use a consistent diff, merge, commit, and credential setup. Catch accidental secrets, private references, and unsafe Git operations early. | Set your local Git identity. Global hook installation defaults on. Hook and wrapper enforcement depends on the route, target, and local policy. Investigate a block before retrying. A one-time leak-gate exception requires a person at a terminal. | [Git template](../dot_gitconfig.tmpl), [Git and GitHub wrappers](agent-hooks.md), [privacy gates](privacy-gates.md) |
| Package and runtime provisioning | 4/1 | Replace manual tool installs with a repeatable package set. | Apply runs the profile's Homebrew bundle and other lifecycle installers. Use `brew_skip` for exceptions. A foreign-owned app can require cask adoption. | [Brew manifest](../.chezmoiscripts/run_onchange_brew.sh.tmpl), [uv tools](../.chezmoiscripts/run_after_uv-tools.sh), [Python setup](../.chezmoiscripts/run_after_uv-python-setup.sh) |
| LaunchAgent and PATH health | 4/1 | Detect job drift, preserve intended launchd disables, and give GUI jobs a usable tool path. | Apply reconciles selected jobs. Use the workflow doctor check when a job is absent or stopped. | [Job reconciliation](../.chezmoiscripts/run_onchange_launchagents.sh.tmpl), [drift check](../bin/dotfiles-launchagent-drift), [GUI PATH](../bin/dotfiles-ensure-gui-path) |
| Routine disk and Git care | 4/1 | Recover space and keep Git repositories prefetched and packed. Protect active agent work during pruning. | Scheduled agent scratch pruning and Git's own maintenance scheduler (`org.git-scm.git.*`) run in the background. Use `agent-scratch-prune --dry-run` or `cleanup --dry-run` to review. Cleanup is manual or a Topgrade post-hook. | [Scratch pruning](../bin/agent-scratch-prune), [Git maintenance](../bin/dotfiles-git-maintenance), [cleanup](../bin/cleanup) |

## Rank 3 · score +2

| Feature | U/A | Benefit | Activation and attention | Source |
|---|---|---|---|---|
| Profiles and preferences | 4/2 | Start with a smaller team-friendly toolset. Add app and visual settings when needed. | Core is the default for a fresh install. Full adds apps, preferences, and eligible jobs. Inspect `dotfiles config` for resolved settings. A profile switch applies immediately. Prior packages or preferences can remain. | [Settings](../config/settings.yaml), [managed file gates](../.chezmoiignore), [profile command](../bin/dotfiles-profile) |
| macOS productivity and privacy defaults | 4/2 | Get faster key repeat, useful Finder and screenshot settings, tiling, reduced analytics, and idle screen locking. | Applies with core. Review OS-level effects such as Spotlight restrictions and power settings. Use install-time opt-out or supported per-key skips. | [Defaults data](../data/macos-defaults.json), [macOS setup](../macos.sh), [what changes](what-gets-changed.md#2-macos-defaults) |
| Security audit and SSH | 4/2 | Surface weak permissions, missing credentials, and unsafe repo settings. Use a consistent SSH configuration. | Run `dotfiles audit` for findings. Review flagged items. Set up keys and credentials as needed. Optional age encryption requires key management. | [Audit](../bin/dotfiles-audit), [SSH config](../private_dot_ssh), [security model](security-model.md) |
| Background sync | 4/2 | Pull and apply changes without remembering to revisit the config checkout. Track tooling updates. | `auto_sync` defaults to owner machines. The applied checkout fast-forwards and reapplies as needed. Check for local divergence or an apply error. | [Sync](../bin/dotfiles-sync), [tooling sync](../bin/tooling-sync), [multi-Mac guide](multi-machine.md) |
| Common agent configuration | 4/2 | Give Claude Code and Codex a versioned starting point for skills, commands, rules, hooks, and MCP tools. | Install Agentbrew, then apply. Agentbrew generates runtime files. Support for specific hooks varies by agent. Doctor can flag a stale merge. | [Agentfile](../Agentfile.yaml), [apply-time sync](../.chezmoiscripts/run_after_agentbrew-sync.sh), [setup](agentbrew-setup.md) |
| Agent workflow guardrails | 4/2 | Catch unsafe Git actions, wrong task backends, unqueued heavy runs, and repo-specific test commands that belong in CI. | Installed with the agent workflow. Check which runtime and operation a hook covers. Resolve the cause if a hook fails closed. Only the owner can approve proposed changes to managed agent usage limits. | [Agent hooks](../agent-hooks), [hook guide](agent-hooks.md) |
| Build and app responsiveness | 4/2 | Queue expensive jobs and give interactive work CPU priority over background work. | Use `heavy-run` and check its queue when a run waits. Full profile App Priority needs Ghostty or WebStorm and a verified native binary. | [Build queue](../bin/heavy-run), [App Priority](../bin/app-priority), [native lifecycle](../bin/app-priority-native) |
| Wake and network recovery | 4/2 | Check connectivity and recover eligible stalled agent sessions after a Mac wakes. | Network monitoring runs as a job. Wake recovery uses sleepwatcher when the feature is enabled and the dependency is present. VPN and DNS recovery depend on the machine. | [Network watchdog](../bin/network-watchdog), [wake hook](../home/wakeup), [agent wake recovery](../bin/dotfiles-agent-wake-recover) |
| Shared memory and repo learning | 4/2 | Carry decisions between sessions and reuse repo knowledge with source freshness checks. | Agentbrew owns memory, readiness, backup, and maintenance. Dotfiles declares integration and schedules project-memory sync. Recheck stale source fingerprints and failed syncs. | [Memory forwarder](../bin/dotfiles-memory), [project sync](../bin/dotfiles-memory-sync-projects), [repo learning](learn-repos-reference.md) |
| CLI and command discovery | 3/1 | Find usage, confirmation rules and terminal-only actions in one place. | Use `dotfiles actions`, `dotfiles cheat`, or `--help`. Use `edit`, `cd`, and `status` for source checkout navigation. | [Action registry](../bin/dotfiles-actions), [CLI reference](../README.md#cli-reference) |
| Personal productivity helpers | 3/1 | Capture a dated note, get a timed reminder, or see basic machine and agent status. | Run `note`, `timer`, or `status` when needed. Notes and terminal logs can contain private content. Full terminal I/O logging is opt-in. | [Notes](../bin/note), [timer](../bin/timer), [status](../bin/status), [shell](../home/zshrc) |

## Rank 4 · score +1

| Feature | U/A | Benefit | Activation and attention | Source |
|---|---|---|---|---|
| Whole-machine updates | 4/3 | Coordinate source, config, agent, package, and health updates in one workflow. | Preview with `update --dry-run`. Review package and tool changes. Topgrade `upgrade` and its opt-in schedule are separate. Use `upgrade --node` for a Node version transition. | [Update](../bin/dotfiles-update), [upgrade](../bin/dotfiles-upgrade), [Node](../bin/dotfiles-node-upgrade) |
| Browser isolation and tab leases | 4/3 | Keep agent automation in a dedicated profile. Avoid tab conflicts and reuse a signed-in agent session. | Full profile uses a dedicated Chrome job when available. Use `browser-connect` and `agent-tab` for managed browsing or a temporary lease for a fresh profile. Sign-in and lease ownership require attention. | [Browser policy](agent-browser-policy.md), [attach helper](../bin/browser-connect), [temporary browser](../bin/temp-browser) |
| Full-profile editors and terminals | 3/2 | Share keybindings, terminal appearance, IDE defaults and editor extensions. | Full adds Ghostty, tmux and VS Code. JetBrains integration requires an installed IDE. Keep personal editor changes in the supported local overrides. | [VS Code](../vscode), [JetBrains](../jetbrains), [tmux config](../home/tmux.conf), [Ghostty config](../dot_config/ghostty/config) |
| Full-profile desktop and app behavior | 3/2 | Get a configured Dock, trackpad, hot corners, login apps, and common app preferences. | Full changes visual and app settings. Review gesture changes, app preferences and the download-quarantine preference. Caps Lock remapping has a separate machine gate. | [Visual settings](../macos-visual.sh), [app settings](../macos-apps.sh), [trackpad](../macos-trackpad.sh), [settings](../config/settings.yaml) |
| Git delivery shortcuts | 3/2 | Prepare a PR, review one, or start an isolated hotfix with fewer commands. | Review branch and staged changes before running `pr`, `review`, `hotfix`, or `contribute`. The `land` helper requires a person. | [PR helper](../bin/pr), [review](../bin/review), [hotfix](../bin/hotfix), [contribute](../bin/dotfiles-contribute), [land](../bin/land) |
| Local observability | 3/2 | Explain a slow or unhealthy Mac with health trends, load history, hook counts, and local timing. | Use `stats`, `metrics --gains`, `metrics --table`, or `doctor --trends`. Check baselines and gaps. Stats report estimated automation savings. Review numeric exports before sharing. | [Metrics](metrics.md), [observability](observability.md), [load sampler](../bin/dotfiles-load-sampler) |
| Morning and update summaries | 3/2 | See easy-to-miss repo updates, doctor issues, notes, load, and disk status in one report. | Run `morning` on demand or use the full-profile job. Read the report and resolve actionable items. | [Morning summary](../bin/morning), [updates notice](../bin/dotfiles-updates-landed) |
| Scaffold and maintain config | 3/2 | Create consistent configs, modules and project skeletons with fewer manual steps. | Use `chezmoi add`, `chezmoi forget`, `brew-add`, `defaults-add`, `new-module`, or `new-project`. Review the patch and use pre-share validation. | [Commands](../bin/dotfiles), [project scaffold](../bin/new-project), [contributing](../CONTRIBUTING.md) |
| Code and agent runtime setup | 3/2 | Find Claude and Codex reliably from terminals and launchd. Use the OpenCode launch path that matches the installed version. | Agent-specific gates apply. Claude setup pins model and environment choices, including agent teams in a managed runtime. Codex install uses `use_ai_tools`. OpenCode 1 can attach to its managed server. OpenCode 2 uses its native CLI path. Desktop is opt-in. | [Model configuration](model-configuration.md), [Codex installer](../bin/dotfiles-install-codex), [OpenCode launcher](../bin/oc) |
| Task and workspace navigation | 3/2 | Get a local view of dirty repos and ahead commits. Route repo tasks to the declared backend. | Define workspaces or inspect a declared one. Workspace task counts cover local files where available. This repo uses GitHub issues. | [Workspace](workspace.md), [workspace command](../bin/dotfiles-workspace), [task helper](../bin/add-task) |
| Dotfiles agent commands and skills | 3/2 | Start the Mac workflow, update tooling, diagnose issues, learn repos, research a source, and ship changes through repo gates. | Load the relevant skill or command. Review outcomes that need input or publication. | [Commands](../commands), [skills](../skills), [ship-it](ship-it-reference.md), [research workflow](research-url-reference.md) |
| Container VM control | 2/1 | Stop a configured idle Podman VM or bring up the Rancher Docker API when available. | Rancher requires an installed app. Podman needs the machine name and an idle-window choice. Its scheduled monitor checks elapsed inactivity. | [Podman](../bin/dotfiles-podman-idle-stop), [Rancher](../bin/rancher-desktop) |

## Rank 5 · score 0

| Feature | U/A | Benefit | Activation and attention | Source |
|---|---|---|---|---|
| Company overlays and deployment | 4/4 | Share a public base config and keep organization-specific packages, hosts, hooks, managed settings and agent files inside a signed plugin. | Enterprise mode is opt-in. Admins provision a trust root, review capabilities, pin and sign updates, and test company changes. Users need corporate access and credentials. | [Plugins](plugins.md), [team onboarding](team-onboarding.md), [enterprise command](../bin/dotfiles-enterprise) |
| Local inference and local agent workflows | 4/4 | Use on-device models for suitable tasks and reserve shared Ollama models across projects. Benchmark and observe which workloads fit. | Local-AI jobs depend on `local_ai_agents`. The Aider and MLX lifecycle is separately gated by `use_local_ai`. Model downloads and storage need a further choice. Tune and check output quality. | [Local models](local-llm.md), [model reservations](../bin/local-models), [agent runner](../bin/local-ai-agent), [local loop](../bin/local-ai-loop), [benchmark](../bin/local-ai-bench) |
| Endpoint compatibility | 3/3 | Keep approved tool shims, automation paths, and runtimes usable under endpoint restrictions. | Endpoint hardening defaults to owner machines. Privileged signing and managed Python changes can require a human terminal. | [Signing](../bin/dotfiles-adhoc-sign-bottles), [endpoint bootstrap](../.chezmoiscripts/run_at_login_endpoint-bootstrap.sh), [enterprise checks](../modules/enterprise/doctor.sh) |
| Wake recovery, local metrics, and controlled restarts | 3/3 | Recover network and stuck agent sessions once per wake, keep per-second local system metrics, and reduce interruption during a requested restart. | Full defaults to keep-awake tools (`sleepwatcher`). Core can opt in. Netdata starts at boot after a one-time owner password step and binds to loopback only. Lid-close persistence is manual (Amphetamine or `pmset disablesleep`); check battery and heat before leaving sustained work running. | [Netdata setup](../bin/dotfiles-netdata-setup), [boot-start steps](human-blocked-actions/netdata-boot-start.md), [controlled restart](../bin/graceful-restart), [sleepwatcher template](../launchagents/com.dotfiles.sleepwatcher.plist.tmpl) |
| Upgrade and repair extensions | 3/3 | Reconcile tool-specific setup such as cloud CLIs, app stores, pnpm globals, Python runtimes and plugin extensions. | These depend on profile, enterprise mode, installed package managers, or local policy. Most users meet them during apply, upgrade or a targeted doctor fix. | [Cloud CLIs](../bin/dotfiles-install-aws-gcloud), [App Store](../bin/dotfiles-mas-upgrade), [pnpm](../bin/dotfiles-pnpm-global-update), [plugin extensions](../.chezmoiscripts/run_after_plugin-extensions.sh) |
| Obsidian and home theater | 2/2 | Install a supported note-taking or media setup and check it with doctor. | Both settings are off by default and require full. Media setup may also need local device details. | [Obsidian](obsidian.md), [home theater](home-theater.md) |
| Glove80 pairing and layout help | 2/2 | Look up keys, inspect connection state, and record a known Bluetooth slot. | Owners need the correct keymap and a human pairing step. The factory layout is the default assumption. | [Glove80 command](../bin/dotfiles-glove80), [keyboard reference](../README.md#glove80-keyboard) |
| Slack draft and Chrome work-profile helpers | 2/2 | Prepare and find draft attachments or route work URLs into the intended Chrome profile. | Slack needs a signed-in, owned tab and configured workspace URL. ChromeWork depends on enterprise configuration. | [Draft helper](../bin/slack-draft), [ChromeWork](../bin/chromework-open-url), [Chrome checks](../modules/chrome/doctor.sh) |
| Telemetry | 2/2 | Give maintainers aggregate performance signals from consenting installations. | Runs after consent and policy checks. Corporate deployments require an organization sink or a policy that disables telemetry. Opt-outs stop sending. Local metrics remain available. | [Telemetry command](../bin/dotfiles-telemetry), [consent and data](../README.md#telemetry), [org policy](observability.md#org-log-sink) |
| Uninstall and managed-file removal | 2/2 | Detach managed links and jobs or stop managing a particular file. | Review the dry run. For backed-up settings use installer restore. Review packages and other install side effects independently. | [Uninstall](../bin/dotfiles-uninstall), [chezmoi forget](../CONTRIBUTING.md#removing-a-managed-file), [restore](../INSTALL.md#2-explain-the-plan) |

## Rank 6 · score −1

| Feature | U/A | Benefit | Activation and attention | Source |
|---|---|---|---|---|
| Claude remote access and Kimi workflows | 2/3 | Access a Claude session from the mobile app or monitor and batch Kimi Code work. | Remote Control is opt-in and needs a working Claude runtime. Kimi needs its own service credentials or plan. Verify quotas and session access before relying on either. | [Remote Control job](../launchagents/com.dotfiles.claude-remote-control.plist.tmpl), [Kimi goal](../bin/kimi-goal), [Kimi usage](../bin/kimi-usage) |
| Native status guard trial | 1/2 | Route an eligible local status shortcut through a verified native helper. | Use the explicit install or rollback workflow. Review its proof and supported routes when evaluating it. | [Native guard](../bin/hook-status-native), [agent hooks](agent-hooks.md) |

## When your ranking changes

- **New Mac or several Macs.** Move installer, backup and configuration review
  to the top. The benefit is consistency and recovery across rebuilds. See the
  [multi-machine guide](multi-machine.md).
- **Daily Claude Code and Codex use.** Move shared config, memory, guardrails
  and the build queue to the top. Browser isolation moves up when your agents
  regularly use authenticated sites. See [Agentbrew setup](agentbrew-setup.md)
  and [browser policy](agent-browser-policy.md).
- **Team onboarding.** Move core, the security gates, and signed overlays above
  visual preferences. The overlay earns its upkeep when it keeps multiple Macs
  on an approved toolset. See [team onboarding](team-onboarding.md).
- **Local AI or sustained workloads.** Move model reservations, readiness and
  load monitoring up if they reduce repeat downloads, stalled work, or resource
  contention for your workloads. See [local AI](local-llm.md).

## Coverage by workflow

This cross-reference shows which ranked workflows cover each doctor module.
Use [the module reference](module-reference.md) for check IDs, repair commands
and severity. A module can check parts of more than one workflow.

| Feature group | Doctor modules |
|---|---|
| Managed config, profiles and packages | `chezmoi`, `local-bin`, `personal-machine`, `tools` |
| Shell, prompt, editors and desktop | `chrome`, `editor`, `extras`, `jetbrains`, `macos`, `prompt`, `shell`, `terminal`, `vscode` |
| Git, SSH and privacy | `git`, `security`, `ssh` |
| Jobs, sync, recovery and updates | `resilience`, `sync`, `upgrade`, `workflow` |
| Agents, browser and local AI | `agent-browser`, `agentbrew`, `claude`, `codex`, `local-ai`, `local-llm`, `memory` |
| Company, workspace and optional apps | `enterprise`, `home-theater`, `obsidian`, `plugins`, `workspace` |

The [job inventory](what-gets-changed.md#4-launchagents) gives each job its
schedule and gate, including retired jobs. The [CLI reference](../README.md#cli-reference)
pairs the user-facing routes with their commands. Use the sources below to
look up the file, setting, or maintainer helper behind a ranked workflow.

### CLI actions by workflow

| Workflow | Actions |
|---|---|
| Start and discover | `start` (also bare `dotfiles`), `quickstart`, `help`, `version`, `actions`, `cheat` |
| Install and manage | `install`, `init`, `apply`, `diff`, `defaults-preview`, `managed`, `config`, `profile`, `uninstall` |
| Protect and diagnose | `doctor`, `audit`, `validate`, `leak`, `guard-limits`, `hook-native` |
| Update and maintain | `sync`, `update`, `upgrade`, `priority-native`, `stats`, `metrics`, `telemetry` |
| Find and edit source | `status`, `cd`, `edit`, `brew-add`, `defaults-add`, `new-module`, `contribute` |
| Use optional integrations | `plugin`, `enterprise`, `memory`, `browser-connect`, `glove80` |

## Source inventories

| Surface | Current inventory |
|---|---|
| Public commands and argument variants | Run `dotfiles actions` or `dotfiles actions --json`. The registry reads help and dispatch from the [CLI](../bin/dotfiles). |
| Standalone tools and support entry points | See [standalone scripts](../README.md#standalone-scripts) and the tracked [bin directory](../bin). Support entry points such as signing, link shims, job healing, and CI tooling are ranked with the workflow they enable. |
| All doctor modules and check IDs | See [doctor modules](../modules) and the [reference](module-reference.md). Run `dotfiles doctor --list` on your Mac for its applicable check IDs. |
| Job templates, conditions and retirements | See [job templates](../launchagents), [job activation code](../.chezmoiscripts/run_onchange_launchagents.sh.tmpl) and [job reference](what-gets-changed.md#4-launchagents). The old dotfiles memory service templates are retired. Agentbrew owns the live service. |
| Installed files, apps, settings and lifecycle | See [apply effects](what-gets-changed.md), [settings](../config/settings.yaml), and [lifecycle scripts](../.chezmoiscripts). Use `dotfiles config` and `dotfiles managed` for machine-specific results. |
| Maintainer and contributor workflows | See [contributing](../CONTRIBUTING.md), [CI](ci-setup.md), and [the repo map](repo-map.md). Cached lint, affected-test selection, performance budgets, releases and inventory ledgers support maintenance. |
| Outcome measurements and roadmap | See [metrics](metrics.md), [the README proof](../README.md#proof), [user stories](user-stories/README.md), and [roadmap](../ROADMAP.md). The ranked rows cover implemented workflows. |

When a feature changes, update its activation and user tradeoffs here and keep
command syntax and complete setting lists in their source references.
