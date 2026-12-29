# What Gets Changed

## TL;DR

Running `chezmoi apply` (or `dotfiles apply`) will:

- Symlink shell config files (`~/.zshrc`, `~/.zshenv`, and other shell files) to the repo's `home/` directory
- Deploy config files to `~/.config/` (ghostty, starship, lazygit, atuin, fastfetch)
- Deploy `~/.gitconfig` via chezmoi template (with machine-specific hooksPath)
- Deploy `~/.ssh/config` with restricted permissions (0600)
- Apply macOS `defaults write` settings (keyboard, Finder, Dock, animations, etc.), only when `macos_preferences` is on (off for a new user; see below)
- Install the Homebrew bundle for the selected profile
- Load LaunchAgents into `~/Library/LaunchAgents/com.dotfiles.*`
- Cache shell tool init scripts to `~/.cache/zsh/`
- Create directories: `~/.cache/zsh`, `~/.cache/node-compile`, `~/.notes`

> **Preview before applying.** Run `dotfiles install plan` for the install
> overview, `dotfiles diff` for pending managed-file changes, and
> `dotfiles defaults-preview` for managed preferences. These previews
> cover different parts of apply.

### Review file differences without applying

Compare templates from the branch under review with the installed files.
Run `chezmoi execute-template` with the template on standard input and
keep the installed source directory in the template data. Pointing
`--source` at a temporary worktree changes Git’s hooks path in the preview.
Report only filenames and whether the settings match.

| File | Which settings to keep |
|---|---|
| `netdata.conf` | Use the template’s disabled apps collector. The load sampler already records the busiest processes. |
| `.gitconfig` | Keep the installed checkout’s hooks path. Review any local maintenance registrations before replacing the file. |
| `.npmrc` | Compare the output of `modify_private_dot_npmrc` with its input in memory. Keep local credentials and mode `0600`. Formatting alone needs no repair. |
| `com.dotfiles.*.plist` | Compare each installed job with its rendered template. Leave matching jobs alone. A file match does not prove that launchd loaded it. |

> **Undo.** Run `dotfiles uninstall --dry-run` to review job and symlink
> removal. Use the installer’s `restore` command for backed-up files and
> macOS preferences. Packages and other lifecycle side effects can remain.

See the [ranked feature guide](feature-guide.md) for the benefit and upkeep of
each workflow.

---

## 1. Shell Config (Symlinked Files)

These files in the repo's `home/` directory are symlinked into `~/`:

| Source (in repo) | Target | Purpose |
|---|---|---|
| `home/zshrc` | `~/.zshrc` | Shell config: aliases, PATH, completions, fzf, plugins |
| `home/zshenv` | `~/.zshenv` | Pre-shell env: fnm (Node), dotfiles env, secrets loading |
| `home/gitignore_global` | `~/.gitignore_global` | Global gitignore: macOS, Node, Python, IDE artifacts |
| `home/git-editor` | `~/.git-editor` | Smart git editor: detects VS Code/nano, skips in non-interactive |
| `home/gitcommit_template` | `~/.gitcommit_template` | Conventional commit template |
| `home/vimrc` | `~/.vimrc` | [Beginner vim](vim.md): lessons, Python keys, six pinned plugins. [Yours first](#yours-first) |
| `home/tmux.conf` | `~/.tmux.conf` | tmux config: Ctrl-A prefix, vim keys, Dracula theme (full only) |
| `home/ideavimrc` | `~/.ideavimrc` | IdeaVim config: 275 keybindings for JetBrains IDEs (full only) |
| `home/sleep` | `~/.sleep` | Sleepwatcher hook: logs sleep events when sleepwatcher runs |
| `home/wakeup` | `~/.wakeup` | Sleepwatcher hook: runs wake recovery when sleepwatcher runs |
| `home/zshrc.ai-tools` | `~/.zshrc.ai-tools` | AI agent tooling: tmux launchers, agent-browser tuning (opt-in) |

`home/zshenv` and `home/zshrc` save the output of `fnm env` and `brew shellenv` in `~/.cache/dotfiles/shell-init/` (mode 600), through `home/shell-init-cache.zsh`. A shell uses a saved file only while the program's path, size and time are the same. A missing or damaged file means a direct call. So does a linked file, or a folder or file that another user can write. A relative `XDG_CACHE_HOME` is not used. Delete the folder at any time.

Chezmoi renders [the Git template](../dot_gitconfig.tmpl) as `~/.gitconfig`. It includes your local identity file and can set `core.hooksPath` to the managed hooks.

### Yours first

Some tools are personal, so your own settings win. dotfiles sets these up only
on factory settings: no config, or a config with only comments.

| Tool | Setting | Config |
|---|---|---|
| vim | `vim_config` | `~/.vimrc` with local changes in `~/.vimrc.local` (type `:Settings` in vim) |
| tmux (full) | `tmux_config` | `~/.tmux.conf` |
| IdeaVim (full) | `ideavim_config` | `~/.ideavimrc` |
| Ghostty (full) | `ghostty_config` | `~/.config/ghostty/config` |

- `auto` (default): your own config stays. Apply tells you once that there is
  another one to try.
- `dotfiles`: save your file or link beside the original with the suffix
  `.before-dotfiles`, then use the dotfiles config. Later saves add a date.
- `mine`: dotfiles stays out, and the file saved last comes back.

For example, run `dotfiles config set tmux_config dotfiles`, then `dotfiles apply`.
To switch back, set `tmux_config` to `mine` and apply again.

Auto keeps unreadable files and links to other locations. It leaves current
dotfiles links and the current Ghostty copy in place. Apply records the link
targets and Ghostty checksum so it can recognize them after a checkout move
or update. A new shipped Ghostty config replaces the old shipped copy without
creating an archive. Your personal backup stays available for `mine`.

### First install on a Mac you already use

Before replacing an unmanaged config, `dotfiles install run` saves the original
and its local file in the install backup. Restore puts both back.

- **Git** reads your old settings from `~/.gitconfig.local`, including signing,
  credential helpers and URL rewrites. Existing local entries follow the imported
  entries. The managed template still sets its own defaults, including hooks.
- **SSH** reads your old hosts from `~/.ssh/config.local` before the managed
  defaults. A new `Host *` separates the imported hosts from existing local settings.
- **Gradle** keeps your properties and adds only missing JVM, cache and parallel
  defaults. Chezmoi keeps `~/.gradle/gradle.properties` private (0600).

If a local destination is a symlink or the old SSH config already includes
`config.local`, the installer stops and restores the backup. Merge the old settings
into the local file by hand, remove any self-include and move the old main file
aside before retrying. After installation, edit the local files for Git and SSH.

---

## 2. macOS Defaults

Applied via `defaults write` in chezmoi lifecycle scripts. All settings are defined in `data/macos-defaults.json` and split into three tiers.

Leave app-written window state out of the managed list. Activity Monitor stores `false` in `OpenMainWindow` when you close its main window. Dotfiles leaves that value to the app. [S13 drift report](https://github.com/fyodoriv/dotfiles/issues/1492)

The menu bar clock text is also yours. macOS keeps 12-hour or 24-hour time in its own keys and can remove the old `DateFormat` key when they change. Dotfiles sets only the seconds.

**Opt-in.** Every tier below, plus power (`sudo pmset`), login items, and trackpad gestures, runs only when the `macos_preferences` setting is on. It is off on a new user's Mac (default `owner_machine`), so a default install changes none of them, and `dotfiles doctor --fix` skips the `macos` module. Opt in with `dotfiles-install run --with-preferences` or `dotfiles config set macos_preferences true`, then `dotfiles apply`. The choice is saved in `~/.config/chezmoi/chezmoi.yaml` and in the script's change hash, so turning it on re-runs the script on the next apply.

**Choose item by item.** The installer checks for jq and yq and installs missing tools before asking for choices. Homebrew cannot read the checklist answers from stdin. If the checklist is empty or cannot load, the installer stops before saving answers or applying settings. On a terminal, `dotfiles-install run` shows a checklist (`data/install-choices.json` is its one source). Each preference group (core defaults, power, visual, app preferences, login items, trackpad), each permission, and each optional background job is a checkbox. An unchecked item prints what you lose, at once. The choices save as settings: `macos_preferences`, `macos_groups_off`, `launchagents_off`, and the existing `auto_sync`, `auto_upgrade`, `morning_schedule`, `capslock_control`, `keep_awake_tools`. With no terminal, use flags (`--with-preferences`, `--with-launchagents`) or `--checklist` to answer on stdin. `dotfiles-install plan --with-preferences` prints each defaults key as `current → new` and skips keys that already match.

**Permissions are explained first.** Before macOS asks, dotfiles prints a "Why macOS asks next" line: the Mac password for power settings (`macos.sh`, every run), Automation for login items (`macos-apps.sh`), and Full Disk Access for the Amphetamine sync (`dotfiles-amphetamine-sync`). The last two show once per Mac (a marker in `~/.local/state/dotfiles/permission-explained/`). Unchecking the item removes the prompt.

**Undo one group.** `dotfiles-install restore --group macos-defaults [BACKUP_ID]` puts back only the macOS defaults from a backup. Files, LaunchAgents, and the chezmoi config stay as they are. Power settings and login items are not in the backup, so this cannot restore them.

To keep one of your own settings, list it in `~/.config/dotfiles/macos-defaults-skip`, one `domain key` per line (for example `com.apple.screencapture show-thumbnail`; the key may contain spaces). Applies never write a listed key. Run `defaults delete <domain> <key>` once to get the macOS default back. If `dotfiles doctor` checks that key, also add its check ID to the doctor overrides.

### Major macOS upgrades

With preferences enabled, each apply checks `sw_vers -productVersion`.
It skips groups listed in `macos_groups_off` before taking the upgrade
snapshot or writing preferences. Excluding `defaults-visual` also leaves
the Dock folders alone.
The first check records the major version. On the full profile it also adds
missing Dock folders for Applications, `~/apps` (or `DOTFILES_REPOS_DIR`)
and Downloads. Existing apps and other tiles stay in place. Skip
`com.apple.dock persistent-others` to keep the folder list unchanged.

After a major upgrade the next apply restores the selected profile's JSON
keys and checks the folders again. Minor updates and repeat checks write
nothing. Changes to the setup scripts or data still trigger normal setup.
To check manually, run `dotfiles-defaults-reapply --profile core` or
`--profile full`. Running the command without a profile selects all tiers.
`DOTFILES_MACOS_DEFAULTS_SKIP` can point to a different skip file.

Before upgrade writes, the command saves the affected keys in
`~/.local/state/dotfiles/macos-defaults/undo.json` for this user on this Mac.
A failed read stops the upgrade. Retry a failed write with the same command.
Run `dotfiles-defaults-reapply --undo` to restore recorded keys and delete
those previously absent. Undo respects the current skip list. It leaves the
major version recorded after a successful upgrade. The next major upgrade
replaces the snapshot. This snapshot does not cover initial setup.

### Core defaults (all profiles)

| Category | Count | Key changes |
|---|---|---|
| Keyboard | 8 | Fast key repeat (1/15), disable autocorrect, auto-capitalization, smart quotes |
| Finder | 12 | Show hidden files, path bar, status bar, all extensions; column view; folders first |
| Dock performance | 10 | Zero autohide delay, fast animations, scale minimize, disable launch bounce and automatic Space switching |
| Dialogs & app behavior | 7 | Save to disk (not iCloud), expanded Save/Print dialogs, quit closes windows |
| Activity Monitor | 5 | Show all processes, sort by CPU, 1s refresh, CPU history icon |
| Screenshots | 4 | Save to Desktop as PNG, no shadow, no thumbnail |
| Window management | 4 | Sequoia native tiling (edge drag, top drag, Option accelerator) |
| Safari dev tools | 4 | Enable Develop menu, WebKit developer extras |
| Siri | 3 | Hide from menu bar, decline enable, disable assistant |
| Analytics & diagnostics | 3 | Disable auto-submit, crash reports, Siri data sharing |
| Menu bar | 2 | Show seconds on clock, battery percentage |
| TextEdit | 3 | Plain text by default, UTF-8 encoding |
| Prevent .DS_Store | 2 | Disable on network and USB volumes |
| Terminal.app | 2 | Hide line marks, focus follows mouse |
| App Store | 2 | Show debug menu, developer extras |
| Disk Utility | 2 | Show all devices, debug menu |
| Mission Control | 2 | Group apps in Expose, independent spaces per display |
| Security | 3 | Require password immediately after screensaver/display sleep; start screen saver at 15 min |
| Crash reporter | 1 | Suppress dialog |
| App Nap | 1 | Globally disabled |
| Time Machine | 1 | Don't prompt for new backup disks |
| AirPlay Receiver | 1 | Disabled |
| Transparency | 1 | Reduce transparency |
| Notifications | 1 | Content visibility set to minimal |

### Visual defaults (full profile only)

| Category | Count | Key changes |
|---|---|---|
| Hot corners | 8 | Top-right: Mission Control, bottom-left: Start Screen Saver, bottom-right: no action |
| Dock appearance | 6 | Auto-hide, 44px tiles, magnification to 56px, hide recents, hide indicators |
| Trackpad | 5 | Speed 3.0, tap to click, three-finger drag (`trackpad_swipe_fingers: 3` turns drag off and moves desktop and Mission Control swipes to 3 fingers, on every profile) |
| Finder sidebar | 3 | 180px sidebar, show desktop icons |
| Font rendering | 3 | No subpixel AA (Retina), reduce desktop tinting, scrollbars when scrolling |
| Accessibility | 2 | Reduce transparency, reduce motion |
| Accent & highlight | 2 | Orange accent and highlight color |
| Sidebar icon size | 1 | Medium |
| Mouse | 1 | Speed 3.0 |

### App-specific defaults (full profile only)

| Category | Count | Key changes |
|---|---|---|
| Zoom | 16 | Disable auto-update, start muted + no video, show elapsed time, hide non-video participants, disable spell check |
| Chrome | 10 | Disable background mode, freeze tabs, no swipe navigation, show full URLs, always-open checkbox for protocols |
| Maccy | 2 | 200-item history, paste by default |
| Download quarantine | 1 | Disable the managed download-quarantine preference (`LSQuarantine = false`) |

---

## 3. Homebrew Packages

Run `brew bundle list --all --file=Brewfile.core` or substitute `Brewfile.full`
to see the required packages for that profile. Full includes all core packages.
The [installer](../.chezmoiscripts/run_onchange_brew.sh.tmpl) adds selected
options and enterprise tools, applies skips and runs the bundle when inputs change.
Use `dotfiles apply` to honor those settings.
These tables show representative packages. The [uv lifecycle script](../.chezmoiscripts/run_after_uv-tools.sh) provisions Python tools such as Poetry, HTTPie and jrnl.

### Core packages (all profiles)

| Category | Packages |
|---|---|
| Git | `git-delta`, `gh`, `commitlint`, `gitleaks` |
| Shell | `atuin`, `direnv`, `fnm`, `fzf`, `pyenv`, `uv`, `yarn`, `zoxide`, `zsh-autosuggestions`, `zsh-fast-syntax-highlighting`, `zsh-history-substring-search`, `zsh-syntax-highlighting` |
| Tools | `bat`, `bats-core`, `btop`, `coreutils`, `eza`, `fastfetch`, `fd`, `fswatch`, `gum`, `htop`, `jq`, `ripgrep`, `ruff`, `shellcheck`, `shfmt`, `sleepwatcher`, `terminal-notifier`, `tealdeer`, `tree`, `yq`, `zstd` |
| Prompt | `starship` |
| Backups | `restic` for careerbrew backups |

careerbrew manages the backup repository, password, and schedule.

On Apple Silicon, every profile adds `fyodoriv/tap` and trusts only the
`fyodoriv/tap/agentbrew-hook` formula from that tap. Installing the native
binary leaves Claude's hook selection unchanged. To skip the formula, add
`fyodoriv/tap/agentbrew-hook` to `brew_skip`. The tap has no Intel Mac build.

### Full profile additions

| Category | Packages |
|---|---|
| Terminal | `tmux`, `ghostty` (cask), `font-jetbrains-mono-nerd-font` (cask) |
| Extras | `difftastic`, `dockutil`, `duf`, `dust`, `duti`, `git-trim`, `hyperfine`, `lazygit`, `poppler`, `procs`, `tig`, `watchexec`, `yazi`, `hiddenbar` (cask), `maccy` (cask) |
| AI tools | With `use_ai_tools: true`, Homebrew installs [Rulesync](https://github.com/dyoshikawa/rulesync#installation) from its project tap. Agentbrew uses `rulesync` to check that each agent can render a rule. |
| Checked tools | `agent-browser`, `visual-studio-code` (cask): the agent-browser and vscode doctor modules run on full and need them |

Before the bundle, dotfiles checks unregistered app casks using Homebrew
metadata. If an existing app belongs to another account, dotfiles defers
only that cask and continues with the other packages. It prints the cask
name and a terminal command for adoption, or you can add it to `brew_skip`
if Homebrew should not manage it. The warning replaces the usual all-up-to-date
message for that run.

Registered casks, same-owner apps, and missing apps remain in the bundle.
Other bundle errors still stop apply. If metadata or the core `jq` tool is
unavailable, the bundle stays unchanged. This preflight changes only a
temporary Brewfile; it changes no app ownership or saved settings. Use the
printed terminal install command to retry adoption after the account issue
is resolved; a successful `run_onchange` apply does not itself schedule a
retry for the deferred cask.

### Enterprise additions (when `is_enterprise: true`)

| Category | Packages |
|---|---|
| Cloud & infra | `cloudflared`, `kubernetes-cli`, `tailscale` |
| JVM | `gradle`, `openjdk@21`, `temurin@21` (cask) |
| Tap | `cloudflare/cloudflare` |

An [apply-time installer](../.chezmoiscripts/run_after_aws-gcloud.sh.tmpl) sets up AWS CLI v2 and Google Cloud SDK separately when enterprise mode is on.

Packages can be excluded via the `brew_skip` config in `~/.config/chezmoi/chezmoi.yaml`.

---

## 4. LaunchAgents

### Work-session maintenance

On a personal Mac with `owner_machine: true` and `is_enterprise: false`,
`dotfiles maintenance work-session` starts a background pass from the applied checkout. Careerbrew
owns the work-session caller ([careerbrew#1167](https://github.com/fyodoriv/careerbrew/issues/1167)).
The next pass can start seven elapsed days after the last attempt. A lock
keeps concurrent starts to one pass. A login, wake or terminal launch does
not start a pass.

Run `dotfiles maintenance status` for the attempted, successful and next
eligible timestamps in seconds since the Unix epoch. Open `latest.html`
under `~/.local/state/dotfiles/maintenance/` for changes and follow-ups.
`XDG_STATE_HOME` can move this directory. `last-failure.html` keeps the last
failure. Run `dotfiles maintenance retry` to retry a failed or interrupted pass.
If the state directory is unsafe, look for `maintenance-startup-failure.html`
in its parent directory. Restore private permissions before retrying.

- Git visits registered checkouts. It uses cached upstream refs and keeps Git
  hooks in effect. It skips dirty, ahead, divergent, detached, missing,
  locked and protected checkouts. Use `git config dotfiles.weeklyProtect true`
  in a repository to opt it out. The applied dotfiles checkout is protected.
- Homebrew may upgrade installed packages from the selected Brewfile on
  official sources. Casks must have a checksum and app-only install actions.
  Packages that need endpoint signing, other taps and full config applies
  stay manual. The report names these follow-ups.
- The work-session pass prunes safe scratch at any free-space level. The
  150 GB threshold applies to the six-hour disk guard. The pass also runs
  report-only diagnostics and checks memory status and freshness metadata.
  The report omits memory contents and raw tool output.

Deployed to `~/Library/LaunchAgents/com.dotfiles.*` via `run_onchange_launchagents.sh.tmpl`. The [deployment template](../.chezmoiscripts/run_onchange_launchagents.sh.tmpl) resolves settings, dependencies and profile gates before loading each job.

`keep_awake_tools` (default on for `full` and off for `core`) loads
`sleepwatcher` and enables its doctor checks. Doctor repair leaves that choice
in place. Apply backs up retired keep-awake and network LaunchAgent plists to
`~/.local/share/dotfiles/retired-launchagents/` before removal. The retirement
script reconciles the old manager's recorded `caffeinate` children and ends an
active Amphetamine session only if the manager job was loaded before retirement
and the session query succeeds.

| Agent | Schedule | Profile | Purpose |
|---|---|---|---|
| `dotfiles-sync` | Every 30 min + at load | `auto_sync: true` | Refresh and reapply the applied checkout. See [sync behavior](multi-machine.md#how-sync-works) for canonical checkout commits and public push rules. |
| `tooling-sync` | Every 60 min + at load | `auto_sync: true` | Fetch agentbrew and fast-forward only a clean checkout. The job never commits or pushes local work. |
| `telemetry` | Every 15 minutes, at load | all | Sends the anonymous performance numbers at most once a day. Installed only while your telemetry answer is yes (or an org policy manages consent); `dotfiles telemetry off` removes it ([telemetry](observability.md#telemetry)) |
| `agent-history` | Daily check at 04:30 local, weekly pack | owner default or explicit opt-in | [Pack indexed session history](observability.md#session-history-retention) at low priority. |
| `agent-scratch-prune` | Every 6 hours | all | Checks free space and prunes idle scratch, idle worktree build output and (once a week) package caches below 150 decimal GB. Checks model age and [fnm shell links](#fnm-shell-links) independently of free space. [Temp cleanup limits](#temp-cleanup-limits) apply to manual runs too. |
| `org.git-scm.git.*` (Git's own jobs, via `bin/dotfiles-git-maintenance`) | Hourly / daily / weekly | `git_maintenance` (default `true`) | `git maintenance` prefetch, commit-graph, loose-objects, and incremental repack across registered repos |
| `capslock-control` | At load | `capslock_control` (default `owner_machine`) | Remap Caps Lock to Control (skipped and cleared when `capslock_control` is false) |
| `gui-path` | At load | all | Ensure GUI apps inherit shell PATH |
| `atuin-daemon` | At load | all | Background shell history daemon (if atuin installed) |
| `rancher-desktop` | At load | all | Rancher Desktop integration (if app installed); turns Kubernetes off unless `DOTFILES_RANCHER_KUBERNETES=1` |
| `podman-idle-stop` | Every 10 minutes | opt-in | Stops one named local Podman machine after a verified idle window |
| `chrome-dock-guard` | At load, always running | all | Raises or starts your own Chrome when a hidden agent Chrome takes the front; never touches the agent Chromes; skips without `swiftc` |
| `pmset-drift-watch` | On power-plist write + every 5 min | all | Read-only log of power-settings changes and the processes alive at that moment |
| `load-sampler` | Every 30s | all | Read-only 7-day load, memory, and top-process history in `~/.local/state/dotfiles/load-samples.tsv` |
| `morning` | Configurable (default 8:30 AM) | full with `morning_schedule: true` | Morning briefing |
| `sleepwatcher` | At load | `keep_awake_tools` and sleepwatcher installed | Run `~/.sleep` and `~/.wakeup` (one quiet `network-watchdog` run per wake). |
| `agent-browser-chrome` | At load, not kept alive | full | The one agents Chrome with remote debugging on port 9223; manual close for logout/shutdown is respected |
| `dotfiles-upgrade` | Sunday 9:00 AM | opt-in | Topgrade upgrade of Homebrew, casks and tools, and company plugins to their newest signed release (requires `auto_upgrade: true`) |
| `adhoc-sign-bottles` | At load and daily | Script checks `endpoint_hardening` | Sign eligible Homebrew tooling for the approved endpoint setup. |
| `endpoint-bootstrap` | At load | `endpoint_hardening` | Prepare endpoint-safe command paths for jobs. |
| `chrome-profile` | At load and hourly | enterprise | Check and heal Chrome’s work-profile setup. |
| `opencode-serve` | At load | `local_ai_agents` and OpenCode 1 | Start the legacy OpenCode 1 server for local attach. |

Scheduled doctor repairs, the daily project memory fallback, periodic App Priority, and the Remote Control background service retired. Run doctor, project memory sync, and Remote Control by hand. If an old label is still installed or loaded, `dotfiles doctor` (`launchagents.no_retired_jobs`), `dotfiles-launchagent-drift`, and `dotfiles start` report it and exit non-zero. Run `dotfiles-launchagent-drift --fix` or `dotfiles doctor --fix --module workflow` to remove it. Repair verifies a copy of each retired plist in `~/.local/share/dotfiles/retired-launchagents/` before removal and keeps the live plist if bootout fails or the job still appears in launchd after 20 seconds. A retired job that is running the repair defers its own removal. Run `dotfiles-launchagent-drift --fix` after that job exits. For the old keep-awake manager and cascade jobs, use `dotfiles-retire-keepawake` so the manager’s recorded assertions are reconciled before its plists are removed.

**Make a second Mac match the main Mac.** `dotfiles background-parity > main.snap` on the main Mac prints a snapshot. It lists each expected LaunchAgent with its state (`loaded`, `unloaded`, `disabled`, `missing` or `off`), the SHA-256 of its plist with home paths written as `~`, and the launcher name that macOS shows in Background App Activity. It also lists retired jobs that are still installed, unexpected `com.dotfiles.*` jobs, `com.agentbrew.*` jobs, the power settings that `macos.sh` manages, and the settings that choose which jobs run. It holds no secret, no environment value and no host name, and it changes nothing. Copy the file to the other Mac, run `dotfiles apply` and `agentbrew sync`, then run `dotfiles background-parity --compare main.snap`. Each line says `drift` with the one command that fixes it, or `intended` when a setting or a missing tool on that Mac turns a job on or off (the same rules `apply` uses, so a core profile, an opt-out in `launchagents_off` or a missing tool is not drift). The exit code is 1 while any line says `drift`. A plist hash that differs only because a plist setting differs (`dotfiles_dir`, the morning time, the CPU architecture) is `intended`. Org-specific jobs come from the org overlay and show up as drift until both Macs have the same overlay.

If chezmoi schedule settings cannot be read, the checks report the error and skip preference-gated jobs. Reload exits before changing jobs when it can identify the applied checkout. Without a usable applied checkout, reload and PATH repair only report. Installer restore checks both the current and backed-up settings before touching files. Run `chezmoi doctor` to diagnose the settings before retrying.

**Netdata (system LaunchDaemon, owner password once):** Homebrew installs
`netdata` without starting it. `run_after_netdata-setup.sh.tmpl` writes
`~/.config/netdata/netdata.conf` and Homebrew's `etc/netdata/netdata.conf`
(loopback `127.0.0.1:19999` read-only charts/data API; Homebrew omits the web
dashboard), plus `.opt-out-from-anonymous-statistics` in both config directories
and `[registry] enabled = no` with an empty announce URL. Setup requires an
unclaimed agent and backs up any differing Homebrew config beside the original.
It keeps dbengine in
`~/.local/share/netdata`, and cache/lib/lock/log in `~/.local/state/netdata`.
It also renders `~/.local/share/dotfiles/netdata/com.dotfiles.netdata.plist`.
Installing that plist into `/Library/LaunchDaemons/` to run as your
unprivileged user at boot needs your password: follow
[netdata-boot-start.md](human-blocked-actions/netdata-boot-start.md).

The Ollama app owns startup. Apply [backs up and removes the retired
Ollama and warmup jobs](../README.md#local-ai-models).

Agentbrew owns the live shared memory daemon and its maintenance job. Apply
retires `com.dotfiles.mcp-memory` and `com.dotfiles.mcp-memory-maintain`.
The standalone `cleanup` command runs on demand or after Topgrade. Below 150 GB free, the disk guard also runs `cleanup --caches` once a week. Each cache command there gets 300 seconds. When Docker runs, a normal `cleanup` removes dangling images and build cache older than seven days. It never removes a container, a network or a volume.

Logs are written to `~/.local/share/dotfiles/logs/<agent-name>.log`.

### Idle container VMs

For Docker Desktop, enable Resource Saver under **Settings → Resources** and
set the idle window to 30 minutes. Docker Desktop stops its Linux VM and
starts it again when needed. [Docker Resource Saver](https://docs.docker.com/desktop/use-desktop/resource-saver/)
`dotfiles doctor` warns (`tools.docker_resource_saver`) when Resource Saver
is off or its timer is longer than 30 minutes. It only reads the Docker
settings file; it never changes it.

For Podman, use `podman machine list` to find the local machine you control.
Run `dotfiles config set podman_idle_machine <name>` and `dotfiles apply`.
The idle window defaults to 30 minutes. Change it with
`dotfiles config set podman_idle_minutes <minutes>` and apply again. To turn
off the job, set the name to `""` and apply.

The job looks for `podman` on the LaunchAgent's PATH first. It then checks
`/opt/podman/bin`, where the official macOS installer puts the CLI.

The job requires both the current boot system journal and the managed
user's journal to cover the window. It checks both Podman stores for recent
events and active containers. It leaves the VM running if a check fails or
if either store lists an external container. This protects long `podman build`
steps. A leftover Buildah container can also prevent idle shutdown.

Podman checks activity and stops the VM in separate commands, so use this on a machine
you control. Successful stops appear in `~/.local/share/dotfiles/logs/podman-idle-stop.launchagent.log`.

---

## 5. XDG Config Files

Deployed to `~/.config/` via chezmoi's `dot_config/` source directory:

| Source | Target | Purpose |
|---|---|---|
| `dot_config/ghostty/config` | `~/.config/ghostty/config` | Ghostty terminal: Dracula theme, JetBrains Mono, splits, keybindings (full only) |
| `dot_config/starship.toml` | `~/.config/starship.toml` | Starship prompt: git, node, python, java, docker, k8s modules |
| `dot_config/lazygit/config.yml` | `~/.config/lazygit/config.yml` | Lazygit: Dracula theme, delta pager, custom commands (full only) |
| `dot_config/atuin/config.toml` | `~/.config/atuin/config.toml` | Atuin shell history: fuzzy search, secrets filter, daemon mode |
| `dot_config/fastfetch/config.jsonc` | `~/.config/fastfetch/config.jsonc` | Fastfetch system info display (full only) |
| `dot_config/dotfiles/env.sh.tmpl` | `~/.config/dotfiles/env.sh` | Chezmoi-generated env vars (DOTFILES_REPOS_DIR) |
| `dot_config/agentbrew/hooks-overlay/modify_manifest.yaml` | `~/.config/agentbrew/hooks-overlay/manifest.yaml` | agentbrew hook overlay. Keeps the machine's own content and adds missing opt-in hooks to `enabled:`: on the owner's Macs only (`owner_machine`), the owner-workflow hooks (`gh-pr-body-requires-docs`, `perf-task-review`, and others); none on a new user's Mac. The next `agentbrew sync` in `dotfiles apply` deploys them. |

---

### Scratch cleanup roots

The scratch scan and deletion guard treat each default path as one folder,
even when the home path contains spaces. Only explicit lists in
`AGENT_SCRATCH_WORKTREE_ROOTS` and `AGENT_SCRATCH_REPO_ROOTS` use whitespace
between roots, including line breaks. An empty repository list disables that scan.

### fnm shell links

Every six hours and during weekly maintenance, `agent-scratch-prune`
checks `fnm_multishells` under `~/.local/state`, `XDG_STATE_HOME` and
`XDG_RUNTIME_DIR`. It also checks the parent of `FNM_MULTISHELL_PATH`
when that folder is named `fnm_multishells`. Missing folders need no
setup. The job does not run fnm.

The job removes only symbolic links named `<pid>_<milliseconds>` whose own
modification time is more than 72 hours old. A live PID protects the link,
even if another program now uses that PID. A child can still use a link
after the shell exits. The job checks running programs' environments once
per run in memory and keeps links they name. It never logs or saves those
environments. It also keeps links named in `~/.claude/shell-snapshots`
and `~/.codex/shell_snapshots`. Missing snapshot folders are fine.

The job keeps all links if it cannot read the process list, environments
or a snapshot file, or if it finds no `PATH=` in the environments. It never
follows link targets. It pauses between batches of 512 under the same lock and time
limit as temp cleanup. If interrupted, the next run scans what remains.
The log reports a count. Use `agent-scratch-prune --dry-run` to preview it.

### Temp cleanup limits

`cleanup` removes Node compile cache folders and user `.log` files older
than 14 days. Both searches accept spaces in the home path.

On macOS and Linux, manual, weekly, low-space and dry runs share one
per-user lock. Only the supervisor holds it. Child processes cannot
keep the lock after the supervisor exits. By default,
cleanup stops starting removals after 20 minutes
(`AGENT_SCRATCH_TIMEOUT_SECONDS=1200`). All workers use the same system
monotonic clock. A late worker gets only the time left. At the deadline
the supervisor stops a read such as Git status and its child processes.
Before a removal, the worker asks the supervisor to let that operation
finish even if it crosses the deadline. The weekly maintenance caller
waits up to five minutes. If the caller exits, the supervisor stops
outstanding reads and lets an active removal finish before releasing
the lock. For models, `ollama list` and `ollama ps` are reads. Only
`ollama rm` can continue past the deadline. If the process that requested
a removal exits, the supervisor stops waiting for its completion signal.
Low-space runs clear package caches when due before starting model cleanup.
If model cleanup fails or stops unexpectedly, the job exits with status 1
and releases the lock.

Temp cleanup checks open paths and running commands again before removing
each batch. A warning, failed filter, unresolved working directory or
missing answer keeps the entries, even if `lsof` reports success.
Commands using a shortened `.noindex` path protect nested checkouts too.
Cleanup skips an entry if another user owns it or anything inside it.
It checks identity again after the last scan, moves the entry into a
private `.agent-scratch-trash-*` folder under the same root and verifies
the moved inode before deletion. Later runs skip these folders. Inspect
any leftovers manually, since a stopped removal can leave only part of
a checkout or a changed entry there.

Linux needs `lsof` and an explicit
`AGENT_SCRATCH_TMP_DIR`. It never defaults to the shared system temp folder.
The count left includes protected entries. On timeout, the next deleting
run starts at the saved batch offset and wraps around. The lock file stores
only this number. A dry run leaves the offset unchanged.

A folder in use stays:

- Worktrees, build output, scratch folders and `/tmp` folders: the lists of
  open paths and running commands are read again just before each removal.
  If that read fails, the folder stays.
- Temp-folder entries: the lists are read once before each batch is removed,
  not before each entry.
- Build output stays while a program works in its project folder.
- A temp-folder entry needs 3 idle days by content time and by change
  time. A folder unpacked or moved in today therefore stays.
  `AGENT_SCRATCH_CTIME_IDLE_DAYS` changes the change-time limit; `0` turns
  it off.
- A refused macOS setting gives a warning that names it. The apply writes all
  other settings and goes on. After a macOS major upgrade, a refused setting
  outside `com.apple.universalaccess` makes the upgrade step run again at the
  next apply.
- `cleanup` removes a `node_modules` folder in `/tmp` only through
  `agent-scratch-prune --tmp-node-modules`, with the same checks. Just before
  the removal it must still be the same folder (device and inode) and idle.
- `cleanup` removes a folder in `~/.gradle/caches` only when nothing inside
  it changed for 30 days. It keeps every cache while a Gradle daemon or build
  runs, or when the process check fails.

## 6. Other Home Directory Files

Deployed directly to `~/` via chezmoi:

| Source | Target | Purpose |
|---|---|---|
| `dot_editorconfig` | `~/.editorconfig` | EditorConfig: indent style, trailing whitespace, final newline |
| `modify_private_dot_npmrc` | `~/.npmrc` | Each apply sets `save-exact`, `package-lock`, `prefer-offline`, `fund`, `audit`, and `loglevel`. It builds `allow-scripts` from `data/npm-global-allow-scripts.json` for global CLI updates. All other local settings survive (the doctor names each one by key, also a quoted key or a common bare flag; any other bare line shows as `(other)`), including scoped and default registries, credentials, CA certificates, `strict-ssl`, and `ignore-scripts`. File mode stays 0600. |
| `dot_biome.json` | `~/.biome.json` | Biome linter/formatter config |
| `dot_hushlogin` | `~/.hushlogin` | Suppress "Last login" message in terminal |
| `dot_gradle/modify_private_gradle.properties` | `~/.gradle/gradle.properties` | Gradle build config |

---

## 7. SSH Config

Deployed from `private_dot_ssh/` with restricted permissions (chezmoi's `private_` prefix ensures 0700 on the directory, 0600 on files):

| Source | Target | Purpose |
|---|---|---|
| `private_dot_ssh/private_config.tmpl` | `~/.ssh/config` | SSH config: GitHub, keychain agent, connection multiplexing, keepalive |

The SSH config includes:
- `AddKeysToAgent yes` and `UseKeychain yes` for macOS keychain integration
- `ControlMaster auto` with `ControlPath ~/.ssh/sockets/` for connection multiplexing
- `ServerAliveInterval 60` to prevent dropped connections
- GitHub-specific host entry with ed25519/RSA identity files
- `Include ~/.ssh/config.local` for user overrides

A headless apply preserves one extra `Include` line at the top of the existing
SSH config. Other edits still go through chezmoi's normal drift check.

---

## 8. Lifecycle Scripts

Chezmoi runs temporary copies of scripts during `chezmoi apply`, including
both `run_at_login_*` scripts. Endpoint signing, uv Python setup, JetBrains,
agent hooks and agentbrew sync use helpers from `CHEZMOI_SOURCE_DIR`.
If a helper is missing, these scripts do not borrow it from another checkout.
Standalone runs without that variable keep their existing search paths.

| Script | Trigger | Purpose |
|---|---|---|
| `run_once_bootstrap.sh` | First run only | Install Xcode CLT, Homebrew, chezmoi; prompt for git identity |
| `run_onchange_brew.sh.tmpl` | When the rendered script changes | Run `brew bundle`. With `endpoint_hardening` on, use the applied checkout’s `bin/` to sign jq, curl and ggrep before the full bottle scan. |
| `run_onchange_macos.sh.tmpl` | When defaults or `macos_preferences` change | Apply macOS `defaults write` settings (skipped while `macos_preferences` is off) |
| `run_after_macos-upgrade.sh.tmpl` | Every apply with preferences enabled | Check for a major upgrade and restore the selected tiers once |
| `run_onchange_launchagents.sh.tmpl` | When plist files, shared PATH or job settings change | Deploy and load enabled LaunchAgents and remove retired ones. |
| `run_before_30-vim-config.sh.tmpl` | Every apply | Save or restore [Yours first](#yours-first) settings for vim and, on full, tmux, IdeaVim and Ghostty |
| `run_after_vim-plugins.sh` | Every apply where `~/.vimrc` is the dotfiles one | Install six vim plugins, each at a pinned commit (non-fatal) |
| `run_after_cache-inits.sh` | Every apply | Cache fzf, zoxide, starship init scripts to `~/.cache/zsh/` |
| `run_after_endpoint-security.sh` | Every apply where `endpoint_hardening` is true (default: `owner_machine`) or `DOTFILES_MANAGED_ENDPOINT=1` | Re-sign Homebrew bottles, uv pythons, and dotfiles endpoint shims (managed-endpoint drift) |
| `run_after_aws-gcloud.sh.tmpl` | Every apply (enterprise only) | Install AWS CLI v2 and the Google Cloud SDK into user dirs with `bin/dotfiles-install-aws-gcloud`; skips tools already installed |
| `run_after_agentbrew-sync.sh` | Every apply | Sync agent config from `Agentfile.yaml` (non-fatal) |
| `run_after_jetbrains-plugins.sh` | Every apply where a JetBrains IDE is in `/Applications` | Install the plugins in `jetbrains/recommended_plugins.txt` with `bin/jetbrains-install-plugins --if-changed` (non-fatal). Each install starts a headless IDE JVM, so a stamp per IDE in `~/.local/state/dotfiles/jetbrains-plugins/` records the IDE build and plugin list. A no-change apply starts no JVM. A list change, an IDE upgrade, or a new IDE re-runs it. Open IDEs are skipped and get no stamp. |

### Python downloads with uv

`dotfiles apply` ignores active and project virtual environments when it
sets up Python 3.13. It updates the Python links, shims and cache only
when the executable and its resolved path are inside `uv python dir`.
If an old link points to a deleted environment, run `dotfiles apply`
again with uv-managed Python 3.13 installed.

Run `dotfiles config set uv_python_downloads_never true` and apply to keep
unattended Dotfiles operations on installed Python versions. Apply can create
`~/.config/uv/uv.toml` with `python-downloads = "never"` if the file is missing.
An existing file stays in place. If you set a custom `XDG_CONFIG_HOME`,
set the policy in its `uv/uv.toml` yourself. `dotfiles doctor --module security`
checks the selected config when the option is on.

Topgrade still upgrades uv tools. The Dotfiles Brew update covers uv itself.
Doctor still checks the existing Poetry command. With this policy on,
it leaves migration to uv for a separate manual repair.
For an explicit Python install, run `UV_PYTHON_DOWNLOADS=manual uv python install 3.13`.
Set the Dotfiles option to `false` to restore its default operations. Adjust
the uv user file separately if you also want to change that persisted policy.
User and project settings outside the unattended Dotfiles operations follow
[uv configuration precedence](https://docs.astral.sh/uv/concepts/configuration-files/).

`dotfiles apply --if-changed` skips the whole apply, scripts and doctor pass
included, when nothing changed. A successful full apply (by `dotfiles apply`
or `dotfiles-sync`) from a clean source writes
`~/.local/state/dotfiles/last-apply`: the source path and commit, plus hashes
of `~/.config/chezmoi/chezmoi.yaml` and `~/.config/dotfiles/plugins.lock`.
The flag skips only when that record still matches, the source has no
uncommitted change, and `chezmoi status --exclude=always` prints nothing.
Otherwise it prints the reason or the drift lines and runs the full apply.
Delete the file to force a full apply.

If files apply but checks still fail, apply exits with status 3. Run
`dotfiles doctor` to see each repair, including manual steps. Apply keeps a
per-user `last-apply.repairs-pending` marker beside the file record until
its own repair pass succeeds. With unchanged files and no drift, the next
`dotfiles apply --if-changed` retries only repairs. `--no-fix` leaves them pending.

---

## 9. What is NEVER Touched

The following files and data are explicitly preserved and never created, modified, or deleted by dotfiles:

| Path | Purpose |
|---|---|
| `~/.zshrc.local` | Personal shell overrides (sourced at end of `.zshrc`) |
| `~/.agent-board/` | This machine's agent message board. agentbrew writes it. chezmoi ignores it and the global gitignore lists it, so it is never synced or committed. `dotfiles doctor` reads only its status and counts |
| `~/.vimrc.local` | Your vim settings, loaded after the dotfiles ones |
| `~/interview-practice/` | Your answers from `vim-interview`. Made on first use, never changed by dotfiles |
| `~/.zshenv.secrets` | API keys, tokens, enterprise credentials |
| `~/.ssh/id_ed25519`, `~/.ssh/id_rsa` | SSH private/public keys |
| `~/.config/chezmoi/key.txt` | age encryption key |
| Existing browser profiles | Chrome/Safari profiles, bookmarks, extensions |
| macOS iCloud settings | iCloud Drive, Photos, Keychain sync |
| macOS user account settings | Login items (macos-apps.sh adds the `login_apps` setting, default Ghostty; a leading `-` removes one, as in `dotfiles config set login_apps -Ghostty,Claude` or `dotfiles config set login_apps -- -Ghostty,Claude`; other items untouched), wallpaper, screen resolution |
| `~/Library/` (except LaunchAgents) | Application data, preferences not in `defaults write` scope |

`dotfiles uninstall` only removes symlinks pointing into the dotfiles repo and unloads `com.dotfiles.*` LaunchAgents. It does not revert macOS defaults -- those persist until manually changed in System Settings.

## Codex setup

With `use_ai_tools: true`, apply installs the npm terminal CLI and links
`~/.local/bin/codex` to that npm prefix. A full profile also installs the
`chatgpt` cask, the GUI host. Node upgrades reinstall the CLI on the selected
Node and move the link. This does not replace ChatGPT.app's bundled CLI or
write agent config. See [Codex health checks](module-reference.md#codex).

If the Codex CLI installer fails, apply prints a warning and continues with
the remaining steps. Run `dotfiles doctor --full --module codex` to check the
installation.

## Orca CLI

[Orca setup](orca.md) covers the optional CLI link. Override its source
with `DOTFILES_ORCA_CLI`. See `tests/orca-cli.bats`.

## OpenCode Desktop

The `opencode-desktop` cask is opt-in. Run
`dotfiles config set opencode_desktop true`, then `dotfiles apply`. The default
and an `opencode` entry in `excludeAgents` do not install it. Its install
failure is advisory and does not stop later apply steps. dotfiles does not
write OpenCode config (agentbrew owns it) or a Kimi key.
See [Kimi Code plan in OpenCode](model-configuration.md#kimi-code-plan-in-opencode).
