# User Story: Config Heals Itself Automatically

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

Follow the [agent workflow acceptance](README.md#agent-workflow-acceptance) before context-dependent work.

> After setup, config stays in sync and self-heals — no manual maintenance needed.

**Metric:** Doctor runs with no failure, last 30 runs (%) — see [docs/metrics.md](../metrics.md#metrics).

**Tests:** tests/e2e/stories-e2e.bats, tests/doctor.bats, tests/doctor-symlink-relink.bats.

## Three Layers of Automation

### 1. Auto-sync (every 30 minutes)

Opt-in with `auto_sync: true` (off by default). The `dotfiles-sync` LaunchAgent pulls remote changes and commits local modifications.
It pushes only to [approved private remotes](../../SECURITY.md#approved-private-repos).
It records other remotes in `~/.local/state/dotfiles/sync-needs-review`.

Sync commits only on the remote default branch. On a feature branch, or when it cannot tell the default branch, it fetches and reports only, so work in progress stays uncommitted.

A failed pull stops sync before it commits. If a push fails, sync tries the remaining remotes and counts only successful pushes. Either failure keeps the review note, records `"ok":false`, and exits with status 1. Check the remote and your local commits before retrying.

```bash
dotfiles sync    # In a terminal, sync can push new changes to all remotes.
```

**Safety:** auto-sync never commits file deletions. If it detects staged deletions, it unstages them and warns — deletions require a manual commit.

### 2. Self-healing doctor

`dotfiles apply` runs `dotfiles doctor --fix` after every apply, and you can run `dotfiles doctor --fix` by hand or from your own schedule. The weekly `dotfiles-doctor` LaunchAgent was retired; apply removes its old plist. Chrome Work-profile + default-browser drift is also healed hourly by `com.dotfiles.chrome-profile` (`bin/chrome-heal`) on enterprise Macs so Slack/Outlook links keep routing through ChromeWork without waiting for a manual run.

Modules check shell, git, macOS defaults, SSH, CLI tools, editors, terminals, browsers, AI tooling, security, enterprise config, and sync/upgrade infrastructure.

On managed endpoints where policy blocks the Node.js Foundation publisher,
self-healing enters a bounded safe mode: all Node-backed `com.agentbrew.*`
jobs and weekly Topgrade are unloaded, apply-time agentbrew sync is skipped,
and Node/Python publisher-dependent doctor modules remain off until their
machine-scoped exceptions are approved. Shell/macOS/security healing continues
without those runtimes.

| Severity | Modules | Meaning |
|----------|---------|---------|
| 🚨 Critical | security, ssh, workflow | Security and safety |
| ⚙️ Important | agent-browser, agentbrew, chezmoi, chrome, editor, git, local-bin, memory, mise, personal-machine, plugins, resilience, shell, sync, upgrade | Core developer config |
| ⚡ Performance | macos, tools | System performance |
| 💅 Cosmetic | claude, codex, enterprise, extras, home-theater, jetbrains, local-ai, local-llm, obsidian, orca, prompt, terminal, vscode, workspace | Personal preference |

### 3. Safe updates from upstream

Per-machine overrides live outside the repo (`~/.config/chezmoi/chezmoi.yaml`, `~/.gitconfig.local`, `~/.zshrc.local`), so `git pull` never conflicts with them. New packages, defaults, and checks from the maintainer apply automatically on the next sync cycle.

## Manual Commands (if needed)

```bash
dotfiles doctor              # audit all modules
dotfiles doctor --fix        # auto-repair everything fixable
dotfiles doctor --skip ID    # permanently skip a check
dotfiles doctor --list       # show all check IDs
dotfiles apply               # re-deploy config
dotfiles diff                # preview pending changes
dotfiles sync                # pull + commit + push
dotfiles update              # pull latest + re-apply
```

## Files Involved

| File | Purpose |
|------|---------|
| `bin/dotfiles-sync` | Auto-sync script (commit + push + pull, never commits deletions) |
| `bin/dotfiles-doctor` | Self-healing config audit |
| `modules/*/doctor.sh` | Per-module health checks (auto-discovered) |
| `.sync-protect` | Files protected from auto-sync commits |
| `launchagents/com.dotfiles.dotfiles-sync.plist.tmpl` | Sync LaunchAgent |
