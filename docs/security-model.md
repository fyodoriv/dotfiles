# Security Model

This document describes the trust boundaries, privilege escalation, secrets handling, and audit capabilities of this dotfiles repo. It is intended for teams evaluating adoption in an enterprise environment.

## Overview

All configuration runs as the current user. The repo makes no system-level changes outside the user's home directory, with two exceptions: power management (`sudo pmset`) and DNS cache flush (`sudo dscacheutil`). Both are opt-in via profile selection and fail silently if sudo is unavailable.

## Privilege Escalation

### Commands that use `sudo`

| Command | Script | When | Purpose |
|---------|--------|------|---------|
| `sudo pmset -c powermode 2` | `macos.sh` | `chezmoi apply` (onchange) | High-performance mode on AC power |
| `sudo pmset -c sleep <ac_sleep_minutes>` | `macos.sh` | `chezmoi apply` (onchange) | AC idle sleep timer: 1 min, or never (0) with `home_theater` |
| `sudo pmset -c disksleep 10` | `macos.sh` | `chezmoi apply` (onchange) | Normal AC disk-sleep timer outside tracked agent work |
| `sudo pmset -c womp 0` | `macos.sh` | `chezmoi apply` (onchange) | Disable Wake-on-LAN |
| `sudo pmset -a tcpkeepalive 1` | `macos.sh` | `chezmoi apply` (onchange) | Keep network alive during sleep |
| `sudo pmset -a displaysleep 15` | `macos.sh` | `chezmoi apply` (onchange) | Display sleep after 15 min on AC and battery |
| `sudo pmset -b sleep 15` | `macos.sh` | `chezmoi apply` (onchange) | Battery system sleep after 15 min |
| `sudo pmset -b disksleep 15` | `macos.sh` | `chezmoi apply` (onchange) | Battery disk sleep after 15 min |
| `sudo dscacheutil -flushcache` | `bin/network-watchdog` | After 15s of DNS failure | Flush DNS resolver cache |
| `sudo killall -HUP mDNSResponder` | `bin/network-watchdog` | After 15s of DNS failure | Restart mDNS daemon |

All `sudo` calls are wrapped in `2>/dev/null || true` and fail silently. No `sudo` calls exist in `.chezmoiscripts/` lifecycle scripts.

### Homebrew bootstrap

`run_once_bootstrap.sh` fetches the official Homebrew installer via `curl | bash`. The Homebrew installer itself uses `sudo` internally (standard macOS behavior). This runs exactly once on first setup.

## Secrets Handling

### Pushed-history privacy checks

The pre-push hook checks added lines, file names and commit messages across
the pushed range. History matchers consume the full Git stream, so an early
match cannot close the pipe and hide that match under `pipefail`. Diagnostics
identify commits without printing matching text. Regression controls use only
synthetic markers and include large matching streams with clean pushed tips.
This guard does not prove that every possible Git producer error fails closed.

### Two-layer strategy

| Layer | File | Tracked? | Encryption | Purpose |
|-------|------|----------|------------|---------|
| Runtime env | `~/.zshenv.secrets` | Never (gitignored) | None (plaintext) | API tokens, enterprise URLs |
| File encryption | `encrypted_*.age` | Yes (encrypted) | age (asymmetric) | Org-overlay secrets (for example enterprise SSH host config) |

### Runtime secrets (`~/.zshenv.secrets`)

- [Install the template with mode 600](../README.md#4-enterprise-secrets). Keep passwords in macOS Keychain and look them up only when needed.
- Sourced by `~/.zshenv` on every shell startup
- Template provided: `home/zshenv.secrets.example`
- Every child process inherits exports. Keep GitHub and Jira tokens in Keychain and [scope them to the server](../README.md#mcp-credentials).
- Preserved through uninstall (never deleted by `dotfiles uninstall`)
- **Trust boundary**: any process running as the current user can read this file

### Age encryption

- **Opt-in**: requires `use_encryption: true` in chezmoi config
- **Identity key**: `~/.config/chezmoi/key.txt` (never tracked in git)
- **Recipient**: public key stored in chezmoi config data
- **Currently encrypts**: nothing in the base repo. The org overlay carries the encrypted enterprise SSH config.
- **Gating**: requires `use_encryption: true`

> **Enterprise users**: enterprise SSH config may contain sensitive host information (internal hostnames, jump hosts, bastion IPs). We recommend enabling age encryption if you use enterprise mode. Without it, this config is stored as plaintext in git. Your organization's overlay should document the recommended encryption setup.

### Age key rotation

Rotate your age key periodically or when you suspect compromise.

**When to rotate:**
- Key file (`~/.config/chezmoi/key.txt`) was exposed or copied to an insecure location
- Team member with access to the key leaves the organization
- Annual rotation as a security hygiene practice

**How to rotate:**

```bash
# 1. Generate a new key
age-keygen -o ~/.config/chezmoi/key-new.txt
# Note the public key from the output (starts with age1...)

# 2. Decrypt all encrypted files with the OLD key
chezmoi decrypt <path/to/encrypted_file>.age > /tmp/plain-file

# 3. Update chezmoi config with the new recipient (public key)
# Edit ~/.config/chezmoi/chezmoi.yaml: replace age_recipient with the new public key

# 4. Replace the old key with the new one
mv ~/.config/chezmoi/key-new.txt ~/.config/chezmoi/key.txt
chmod 600 ~/.config/chezmoi/key.txt

# 5. Re-encrypt with the new key
chezmoi encrypt /tmp/plain-file > <path/to/encrypted_file>.age
rm /tmp/plain-file

# 6. Verify decryption works
chezmoi cat <path/to/encrypted_file>.age

# 7. Commit the re-encrypted file
git add <path/to/encrypted_file>.age
git commit -m "chore: rotate age encryption key"
```

**Verify:** after rotation, run `chezmoi apply` and confirm `~/.ssh/config.enterprise` is correctly deployed.

## macOS Defaults

`chezmoi apply` runs `macos.sh` on all profiles, plus `macos-visual.sh` and `macos-apps.sh` on `full` profile only. All `defaults write` calls are user-scoped (no `sudo`).

### Security-relevant defaults

| Setting | Domain | Effect | Risk |
|---------|--------|--------|------|
| `LSQuarantine = false` | `com.apple.LaunchServices` | Disables Gatekeeper download quarantine | Downloaded apps skip "from the internet" warning |
| `DialogType = none` | `com.apple.CrashReporter` | Silent crash reports | No crash dialogs shown |
| `AutoSubmit = false` | `com.apple.DiagnosticReporting` | Opt out of analytics | Reduces telemetry |
| `AirplayRecieverEnabled = false` | `com.apple.controlcenter` | Disables AirPlay Receiver | Removes mDNS broadcast |
| `askForPasswordDelay = 0` | `com.apple.screensaver` | Immediate password on screensaver | Improves physical security |
| `idleTime = 900` | `com.apple.screensaver` | Start screen saver after 15 minutes idle | Improves physical security |

**LSQuarantine note**: disabling Gatekeeper quarantine is a deliberate developer convenience trade-off. Downloaded `.app`, `.pkg`, and `.dmg` files will not show the "downloaded from the internet" confirmation. This setting is full-profile only (tagged `"script": "apps"` in `data/macos-defaults.json`). If your team requires Gatekeeper quarantine, remove the `LSQuarantine` entry from `data/macos-defaults.json`.

### TCC-protected defaults (macOS 16+)

Starting with macOS 16 (Tahoe), some `defaults write` domains are protected by Transparency, Consent, and Control (TCC). The system will silently ignore these writes unless the calling process has explicit approval in **System Settings > Privacy & Security**.

| Setting | Domain | Key | TCC Permission Required |
|---------|--------|-----|------------------------|
| Reduce transparency | `com.apple.universalaccess` | `reduceTransparency` | Accessibility |

**What this means for users**: after running `chezmoi apply`, these settings may not take effect until you grant Terminal (or your shell app) the required TCC permission. Go to **System Settings > Privacy & Security > Accessibility** and add your terminal application.

**What this means for CI**: CI runners on macOS 16+ may not be able to apply these defaults. The doctor check will report a warning but will not fail.

### Enterprise network considerations

Enterprise environments with VPN or web proxy may affect:

- **Homebrew**: `brew install` may fail behind proxies that intercept TLS. Set `HOMEBREW_NO_AUTO_UPDATE=1` and configure proxy env vars (`http_proxy`, `https_proxy`) in `~/.zshenv.secrets`.
- **Git over SSH**: corporate firewalls may block port 22. Use `~/.ssh/config.local` to configure `ProxyCommand` for `github.com` access through the proxy.
- **age encryption**: requires internet access to fetch public keys from key servers (only if using `age-plugin-yubikey` or similar). Standard age with local keys works offline.
- **LaunchAgents**: when `auto_sync` is on (off by default), the `dotfiles-sync` agent pushes to git remotes every 30 minutes. Ensure your VPN allows outbound SSH/HTTPS to your git host.

### Categories of changes

- **Performance**: animations disabled, Dock autohide instant, App Nap off
- **Keyboard**: fastest key repeat, no auto-correct/smart-quotes/dashes
- **Finder**: show hidden files, path bar, status bar, all extensions, column view
- **Spotlight**: result categories limited to files/contacts/calendar, plus `.metadata_never_index` markers in dev directories (`~/apps`, `~/.cache`, `node_modules`, etc.). Some macOS versions ignore the marker, so `dotfiles doctor` probes the index too (see [module-reference.md](module-reference.md)).
- **Power**: AC high-performance mode, 15-minute display sleep/lock on AC and battery (via `sudo pmset`)
- **Screenshots**: Desktop location, PNG format, no shadow
- **Privacy**: Siri disabled, analytics opt-out, AirPlay off

## LaunchAgents

All dotfiles agents install to `~/Library/LaunchAgents/com.dotfiles.*`. All run as the current user (no root). Logs go to `~/.local/share/dotfiles/logs/`.

Git repository maintenance uses Git's own `~/Library/LaunchAgents/org.git-scm.git.{hourly,daily,weekly}.plist` jobs, written by `git maintenance start` (`bin/dotfiles-git-maintenance`). They also run as the current user and pass `-c credential.interactive=false -c core.askPass=true` so scheduled fetches never prompt for credentials.

### Core profile agents

| Agent | Schedule | What it does |
|-------|----------|--------------|
| `capslock-control` | At login (`capslock_control: true`, the owner default) | Maps CapsLock to Control via `hidutil` |
| `telemetry` | Every 15 minutes | Sends anonymous performance numbers to PostHog EU at most once a day. Installed only while your telemetry answer is yes, or an org policy manages consent ([observability](observability.md#org-log-sink)) |
| `agent-history` | Daily check at 04:30 local, weekly pack, owner default or explicit opt-in | Make a missing weekly prompt copy with agentbrew's `owner-time snapshot --prompts`, which needs no Full Disk Access because it never reads app usage; require it and a live index. Verify packs and recheck staged originals before deletion. Log counts, sizes and fixed skip reasons. |
| `agent-scratch-prune` | Every 6 hours when free space is below 150 GB | Deletes idle agent build output, clean fully pushed agent worktrees (`git worktree remove`), and mktemp/goal scratch folders idle 30+ days, and per-user temp entries idle 3+ days (not `com.*`), ignored build folders in clean, fully pushed, idle repo and Orca worktrees (the checkout stays); and package manager caches once a week. Every run first lists the folders and files that processes use, and their command lines (compared in memory, never printed), and skips what they name; skips symlinks |
| `gui-path` | At login | Sets PATH for GUI apps via `launchctl setenv` |
| `load-sampler` | Every 30s | Appends read-only load, memory, and swap rows to `~/.local/state/dotfiles/load-samples.tsv` |

Scheduled doctor repairs, periodic App Priority, the daily project memory fallback, and the Remote Control background service are retired. Run `dotfiles doctor --fix`, `dotfiles-memory-sync-projects`, and `claude remote-control` by hand; apply removes their old plists and fails in `dotfiles doctor` if a retired label reappears.

### Full profile agents (additional)

| Agent | Schedule | What it does | Notable |
|-------|----------|--------------|---------|
| `agent-browser-chrome` | At login, not kept alive | Dashboard / SSO Chrome with CDP on port 9223 | Localhost CDP is an attack surface; agents attach instead of launching its profile; manual close for logout/shutdown is respected |
| `morning` | Daily 08:30 when `morning_schedule: true` | Morning briefing | Off by default |
| `sleepwatcher` | Persistent | Runs `~/.sleep`/`~/.wakeup` on system events (`~/.wakeup` runs `network-watchdog --quiet`, which may `sudo -n` for a DNS flush) | |

### Local Netdata monitor (system daemon, unprivileged)

Netdata (`brew "netdata"`) starts at system boot through
`/Library/LaunchDaemons/com.dotfiles.netdata.plist` (installed once with the
owner's password) with `UserName` set to the primary user, **never root**.
Because the daemon is unprivileged, running the Homebrew binary from
`/opt/homebrew/sbin/netdata` crosses no privilege boundary, and no recursive
`chown` is used: writable state lives in `~/.local/share/netdata` (dbengine)
and `~/.local/state/netdata` (lib, lock, log, registry). Updates come from
`brew upgrade netdata`; Netdata's own updater is not installed on Homebrew.

Its config (`~/.config/netdata/netdata.conf`, mirrored to Homebrew's
`etc/netdata/netdata.conf` before any start) binds only to
`127.0.0.1:19999=dashboard` (read-only charts/data HTTP API; the Homebrew
bottle omits the web dashboard, and management, streaming, and remote claims
are refused), with `crash reports = off`, `[registry] enabled = no` and an
empty `registry to announce`, `.opt-out-from-anonymous-statistics` in each
config directory and `DISABLE_TELEMETRY=1`. The config disables
`otel`, `statsd`, `health`, and `ml`. Setup requires an unclaimed agent and
preserves existing claim files if it stops. `dotfiles-netdata-setup --check`
verifies the settings, opt-out markers, known persisted claim locations, and
the installed boot plist if present. `--verify` fails if Netdata runs as root
or opens a non-loopback listener.

### Opt-in agents

| Agent | Condition | What it does | Notable |
|-------|-----------|--------------|---------|
| `dotfiles-upgrade` | `auto_upgrade: true` | Weekly Topgrade: brew, Node, uv; company plugins (signed releases, same capabilities only) | Installs/upgrades software |
| `atuin-daemon` | `atuin` installed | Shell history sync daemon | |
| `rancher-desktop` | App installed | Starts Rancher Desktop VM | |

### Security considerations

- **CDP ports (9223, temp 9230)**: Chrome DevTools Protocol ports bind to localhost on `full` profile. 9223 is the one login-started agents Chrome. 9230 is the locked `temp-browser`, up only while an agent holds it, with a fresh profile deleted on release. The agents Chrome is deliberately not `KeepAlive`, so quitting Chrome for logout/shutdown stays closed. Any local process can attach and exfiltrate browser state. Disabled on `core` profile.
- **gui-path**: `launchctl setenv PATH` affects all GUI apps. Injects Homebrew and `fnm` Node paths into the system-wide per-user environment.
- **upgrade agent**: silently upgrades Homebrew packages, Node versions, and CLI tools. Requires explicit opt-in (`auto_upgrade: true` in chezmoi config).

## SSH Configuration

- `~/.ssh/` directory: `0700` (enforced by chezmoi `private_dot_ssh`)
- `~/.ssh/config`: rendered from template, includes:
  - `AddKeysToAgent yes` + `UseKeychain yes` (macOS Keychain integration)
  - `ControlMaster auto` with 10-minute socket persistence
  - No global `ForwardAgent yes` (the security module warns if present)
- `~/.ssh/config.local`: untracked user overrides for any host
- `~/.ssh/config.enterprise`: supplied by the org overlay (age-encrypted there), not by the base repo

OpenSSH reads the enterprise overlay first on enterprise machines. It then
reads `~/.ssh/config.local` before the managed `Host *` defaults on every machine.
For most settings, the first matching value wins. Put host-specific settings
above `Host *` in your local file. To check the result without connecting, run
`ssh -G other.example.com` with your host name.

## Git Hooks

Global git hooks are installed to `~/apps/dotfiles/git-hooks/` and activated via `core.hooksPath`. The doctor auto-configures this: `dotfiles doctor --fix` sets `git config --global core.hooksPath ~/apps/dotfiles/git-hooks`.

### What each hook does

#### `commit-msg`

The hook runs commitlint on the first line before Git creates a commit.
Setup installs it for every profile. If Git cannot find it, run
`brew install commitlint` and make sure Git has Homebrew on its PATH.

Use `type: description` or `type(scope): description`. Put `!` before the
colon to mark a breaking change: `type!:` or `type(scope)!:`. The
[rules](../config/commitlint.cjs) allow `feat`, `fix`, `docs`, `style`,
`refactor`, `perf`, `test`, `build`, `ci`, `chore`, `revert`, `hotfix` and
`release`. A valid line in the body cannot exempt a bad header.

| Check | Behavior | Enterprise-only? |
|-------|----------|-----------------|
| Conventional commits format | **Blocks** if message doesn't match `type(scope): description` | No |
| 72-character header limit | **Blocks** if header exceeds 72 chars | No |
| JIRA ticket reference | **Warns** if no `PROJ-123` pattern in header | Yes |

Merge commits, fixup commits, and `sync:`/`wip:` messages are always skipped.

#### `pre-commit`

Runs before the commit is created, after staging.

| Check | Behavior | Enterprise-only? |
|-------|----------|-----------------|
| Secret scanning | **Blocks** if known token patterns (GitHub PAT, AWS key, SSH private key, etc.) found in staged diff | No |
| Forbidden file types | **Blocks** if `.pem`, `.key`, `.env.local`, `id_rsa`, etc. are staged | No |
| Shellcheck (dotfiles repo only) | **Blocks** if `make lint` fails | No |
| Excessive deletions (>50 files) | **Blocks** as multi-agent safety guard | No |
| Protected path deletions | **Blocks** if `bin/`, `tests/`, `lib/`, `modules/`, or `skills/` files are deleted, except for paths covered by `DOTFILES_INTENDED_DELETIONS` or the verified retirement of `lib/dotfiles-memory.sh` while the AgentBrew shim remains staged | No |
| Branch naming convention | **Warns** if branch doesn't match `type/description` | Yes |

### Advisory vs blocking

- **Blocks** (`exit 1`): commit is rejected. Fix the issue and retry.
- **Warns** (prints warning, exits 0): commit proceeds but the developer sees the warning. Enterprise JIRA ticket and branch naming checks are advisory by default.

To make enterprise checks blocking, edit `git-hooks/commit-msg` and change the ticket check's implicit `exit 0` to `exit 1`.

### Opt-out mechanisms

| Scope | How | Effect |
|-------|-----|--------|
| One commit | `DOTFILES_INTENDED_DELETIONS="modules/foo/" git commit` | Allows deletions under `modules/foo/`. All other checks still run. |
| Per-repo: ticket check | `git config hooks.skipTicketCheck true` | Skips JIRA ticket enforcement |
| Per-repo: branch naming | `git config hooks.skipBranchCheck true` | Skips branch naming enforcement |
| Global | `git config --global core.hooksPath ""` | Disables all dotfiles hooks |

### Agent publication wrappers

When AI tooling is enabled, dotfiles also puts wrappers for `gh` and `git` on `PATH`:

- `gh pr create` in an agent-shaped session requires a PR body with a clear rationale section and the canonical `_🤖 Written by an agent, not Fyodor..._` footer. A `## Summary` heading counts as the rationale, because `/ship-it` requires the summary to say why the PR is needed.
- Cross-repo `gh pr create` requires `AGENT_PUBLIC_WRITE_APPROVAL` to include the target repo, base branch, title, and SHA-256 of the final body file. A `--repo` in gh's `HOST/OWNER/REPO` form is the same repo when the host and slug match the checkout's `origin`; the same slug on another host is cross-repo. A host-less `owner/repo` entry in `~/.config/agent-gh-allowlist.txt` covers only the checkout's host, never another host such as public `github.com`.
- Body-bearing `gh pr/issue/release` comment and edit commands strip vendor-specific footers and append the canonical footer in agent-shaped sessions.
- `git push --no-verify` in an agent-shaped session is blocked unless `AGENT_PUBLIC_WRITE_APPROVAL` includes `command=git push --no-verify`, the remote, and the ref.
- Human interactive usage and read-only `gh`/`git` commands pass through unchanged.

### How `core.hooksPath` works

Git's `core.hooksPath` config sets a global hooks directory that applies to every repo. When set to `~/apps/dotfiles/git-hooks`, these hooks run on every `git commit` across all repos. Git itself ignores per-repo `.git/hooks/` when `core.hooksPath` is set, so after their gates pass, the dotfiles hooks run the repo's own `.git/hooks/<name>` (lefthook, pre-commit, git-secrets keep working).

A tracked `hooks/<name>` file comes with a clone, so it never runs by default: cloning a planted repo and committing must not run its code (#1136). To chain a repo's tracked hooks, opt that repo in with `git config --local dotfiles.chainTrackedHooks true`. A clone cannot set local config. The logic lives in `lib/git-hook-chain.sh`.

The doctor check `git.hooks_path` verifies the path is correct. If the path is wrong or unset, `dotfiles doctor --fix` repairs it automatically.

## Audit Capability

Run `dotfiles audit` to check security posture:

```bash
dotfiles audit            # colored terminal output, exit 1 on failures
dotfiles audit --report   # markdown report for sharing
```

### What the audit checks

| Check | Severity |
|-------|----------|
| `~/.ssh/` directory permissions = 700 | Fail |
| Private SSH key permissions = 600 | Fail |
| No `ForwardAgent yes` in global SSH config | Warn |
| No secrets (API keys, tokens) in tracked git files | Fail |
| No `.env` files tracked in git | Fail |
| Sensitive files not world-readable (`.netrc`, `.npmrc`, `.aws/credentials`, etc.) | Warn |
| Git credential helper is not `store` (plaintext) | Warn |
| Git commit GPG signing enabled | Warn |
| No root-level stray agent artifacts (`=5.5.0`, absolute Homebrew symlinks) | Fail |

The security module runs at `critical` severity in `dotfiles doctor` and is checked automatically after `dotfiles apply`.

## Uninstall Safety

`dotfiles uninstall` safely removes dotfiles without affecting personal config:

- **Removes**: symlinks pointing to the dotfiles repo, LaunchAgent plists
- **Preserves**: `~/.zshrc.local`, `~/.gitconfig.local`, `~/.zshenv.secrets`
- **Does not delete**: the dotfiles repo itself, any regular (non-symlink) files
- **Dry-run mode**: `dotfiles uninstall --dry-run` shows what would be removed

## Weekly Metrics File (opt-in)

Off by default. Set `weekly_metrics: true` in `~/.config/chezmoi/chezmoi.yaml`
(or `DOTFILES_WEEKLY_METRICS=true`). Then each full `dotfiles-doctor` run
writes `~/.local/share/dotfiles/metrics/weekly-<YYYY-Www>.json`.

- Format: the shared provider schema `config/weekly-metrics.schema.json`
  (copied from agentbrew). Only `tool`, `version`, `week`, and `machine_id`
  are strings. Every metric is a number: doctor checks passed and total,
  doctor runs, heal fixes applied, sync and upgrade runs, and failed
  `com.dotfiles.*` LaunchAgents. No paths, names, or content.
- `machine_id` is random and local (`machine-id`, mode 600). It reuses
  agentbrew's id when one exists.
- The file is local. dotfiles never sends it. agentbrew owns the exit
  (`agentbrew metrics share`, also opt-in).
- `AGENTBREW_EVENTS=0` turns the file off.
- Test: `tests/weekly-metrics.bats`.

## What This Repo Does NOT Do

- Does not install kernel extensions or system extensions
- Does not modify `/etc/` or `/Library/` (system-wide) directories
- Does not run any daemons as root
- Does not modify other users' files or configuration
- Does not phone home without your yes. Telemetry is asked at install; it is on only after you say yes (Enter counts as yes). It then sends anonymous performance numbers to PostHog EU: command or task name, duration, ok or error, counts, version, OS, CPU type, and a random install id. Two more events use the install receipt: `dotfiles.install` (how long the install took, ok or error, the profile) and `dotfiles.gains` (the shell start time before the install, now, and with an empty zsh config, and the days since the install; with no receipt, the now and empty-config times only). Never a path, file name, host name, user name, argument, message, or content; no person profile. PostHog receives the request IP address, like any web server; GeoIP lookup is disabled and no location is stored. A yes covers only later events. One exception: the shell start time before the install and the install day are a baseline, measured before the yes. `dotfiles telemetry off`, `--no-telemetry` at install, `DOTFILES_TELEMETRY=0`, `DO_NOT_TRACK=1`, or `CI` stops it ([observability](observability.md#telemetry)). An org overlay can route the same events to its own log system with a settings file, and can turn on forwarding of new local error log lines (`telemetry.log` and `errors.jsonl`, redacted) to that system only; with no such file, error lines never leave the Mac ([org log sink](observability.md#org-log-sink)). The opt-in weekly metrics file (below) stays local; only `agentbrew metrics share` can send it, and only after you opt in there too.
- Does not store passwords or tokens in tracked files
