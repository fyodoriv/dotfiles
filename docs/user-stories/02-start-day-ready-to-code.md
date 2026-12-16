# User Story: Start the Day Ready to Code

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

Follow the [agent workflow acceptance](README.md#agent-workflow-acceptance) before context-dependent work.

> Everything is already pulled, healthy, and visible — one command or fully automatic.

**Metric:** `morning` runs in the last 7 days — see [docs/metrics.md](../metrics.md#metrics).

**Tests:** tests/e2e/stories-e2e.bats, tests/morning.bats.

## How It Works

```bash
morning
```

Runs these steps in sequence:

1. **Pull latest on active repos** — fast-forward each `main` or `master` branch in `~/apps/`. If a refresh fails, show the command to review that checkout.
2. **Health check** — `dotfiles doctor` (report only, no fixes)
3. **Today's notes** — shows today's entries from `~/.notes/` (written via `note` command)
4. **Calendar** — today's meetings via `icalBuddy` (or just the date)
5. **Disk space** — warns if below 20GB free
6. **Pending macOS / Xcode updates** — non-blocking `softwareupdate -l` check, warns if updates are queued
7. **Top resource usage** — top 3 CPU consumers
8. **Time saved summary** — how much dotfiles automation has saved

Also runs automatically via `com.dotfiles.morning` LaunchAgent at 8:30 AM.

## Example Output

```
☀ Good morning! Setting up your dev environment...

→ Pulling latest code...
  ✓ dotfiles
  ✓ agentbrew

→ Health check...
  N passed, 0 failed, N skipped

→ Schedule:
  Monday, March 15, 2026

  ✓ Disk: 142GB free
  ✓ macOS: up to date

→ Top resource usage:
  PID  %CPU %MEM COMMAND
  412  12.3  4.2 /Applications/Ghostty.app
  891   8.1  2.1 node

  ⏱  Dotfiles: ~4h 23m saved across 847 runs (12 day streak)

Ready to code! 🚀
```

## What Runs in the Background

Even without running `morning`, managed LaunchAgents keep things healthy:

| LaunchAgent | What | Frequency |
|-------------|------|-----------|
| `dotfiles-sync` | Git commit + push + pull (never commits deletions) | Every 30 min |
| `tooling-sync` | Fetch agentbrew and fast-forward only a clean checkout. Leave local edits and the remote unchanged. | Every hour |
| `dotfiles-doctor` | Health check + auto-fix | Weekly |
| `app-priority` | Keep terminal/desktop Claude Code and Codex interactive; background agents without an interactive ancestor | Every 60s |
| `morning` | Morning startup routine | 8:30 AM daily |
| `capslock-control` | Caps Lock → Control remapping | At login |
| `gui-path` | Sync shell PATH to GUI apps | At login |
| `pmset-drift-watch` | Log who changed power settings (read-only) | On power-plist write + every 5 min |
| `rancher-desktop` | Start Rancher Desktop; wait until the Docker API answers | At login |
| `podman-idle-stop` | Stop the selected Podman VM after the idle window when enabled | Every 10 minutes |
| `network-resilience` | Network watchdog for marathon sessions | Every 5 min + after wake |
| `sleepwatcher` | Run hooks on sleep/wake events | At login |
| `agent-browser-chrome` | The one agents Chrome CDP for browser automation; manual close respected | At login, not kept alive |
| `chrome-dock-guard` | Hands a Chrome Dock click from an agent Chrome back to your own Chrome | At login, restarted only after a crash |
| `chrome-profile` | Heal Chrome Work profile + reassert ChromeWork as default browser (Slack/Outlook links); enterprise Macs only | At login + every 1 hour |
| `claude-remote-control` | Keep this Mac reachable from Claude mobile and claude.ai/code (opt-in: `claude_remote_control: true`) | At login, kept alive |
| `atuin-daemon` | Atuin shell history sync daemon | At login |
| `opencode-serve` | Run OpenCode IDE server on localhost:4096 | At login |
| `endpoint-bootstrap` | Sign uv Pythons and core tools, link shims, and publish the ready sentinel before other agents start | At login |
| `agent-keepawake` | Keep the Mac awake while Claude Code runs on AC or battery ≥20%; release protection when it exits | At login + every 5s |
| `dotfiles-upgrade` | Upgrade all installed software through topgrade (opt-in: `auto_upgrade: true`) | Sundays 9:00 AM |
| `memory-sync-projects` | Ingest Claude project memory into AgentBrew shared memory | 5:30 AM daily |
| `adhoc-sign-bottles` | Ad-hoc sign Homebrew bottles and uv Pythons so endpoint security does not flag unsigned binaries | At login + daily |
| `load-sampler` | Append one system-load row to `~/.local/state/dotfiles/load-samples.tsv`, so a freeze leaves evidence | At login + every 30s |
| `agent-scratch-prune` | Prune idle agent build output, clean pushed worktrees, and old scratch folders | At login + every 6 hours |
| `telemetry` | Send anonymous performance numbers at most once a day; installed only while the telemetry answer is yes | At login + every hour |

Git repository maintenance runs through Git's own `org.git-scm.git.{hourly,daily,weekly}` LaunchAgents, registered and loaded by `bin/dotfiles-git-maintenance` (`git maintenance register` + `git maintenance start`) instead of a `com.dotfiles.*` agent.

### Scheduling acceptance

Claude Code and Codex follow the same interactive-ancestor policy. ChatGPT and
Codex desktop sessions and terminal sessions stay off background QoS. Agents
without an interactive ancestor still yield as background workers. Custom app
lists keep their existing override behavior. The unit tests in
[`rust/app-priority/src/main.rs`](../../rust/app-priority/src/main.rs)
cover these scheduling rules.

`tests/app-priority-isolation.bats` runs the config test with a different
inherited app list. The native fixture must read the list from the test's
private config directory and leave the inherited file unchanged.

Heavy commands share the `heavy-run` slots at absolute nice 15. Nested commands
use the same priority contract. An inherited level above the configured target
returns status 2 and runs no command. `tests/heavy-run.bats` checks these limits.
See [Priority limits](../../README.md#interactive-terminal-responsiveness).

## Files Involved

| File | Purpose |
|------|---------|
| `bin/morning` | Morning startup script |
| `lib/colors.sh` | Shared colors and time-tracking helpers |
| `launchagents/com.dotfiles.morning.plist.tmpl` | LaunchAgent template |
