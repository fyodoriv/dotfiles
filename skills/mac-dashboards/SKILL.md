---
name: mac-dashboards
description: Read this Mac's live workload and the history of all agent sessions from the local dashboards, and restart them. Use when asked why the Mac is slow or loaded, what the agents are doing or did, what is queued, or when a dashboard page does not open. Don't use for one command's runtime (use perf-review).
---

# Mac dashboards

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

Follow the [agent workflow acceptance](../../docs/user-stories/README.md#agent-workflow-acceptance) before context-dependent work.

Both viewers listen on 127.0.0.1 only. Read them; never publish their output.

## Mac workload

- Page: http://127.0.0.1:8765/
- For agents: `dotfiles-mac-dashboard json` (load, CPU, memory, swap, disk, top
  program names, heavy-run queue). `errors` lists what did not answer.
- `oslo` is the load from macOS. Use it when Netdata does not answer.

## Agent sessions

- Page: http://127.0.0.1:8080/
- For agents: `agentsview session list --since 1d --limit 20 --json`. Add
  `--include-one-shot --include-automated --include-children` for helpers.
- Session text is private. Never paste it into a public place.

## Agent message board

- Page, for people only: http://127.0.0.1:8766/ (only while the board is on and its page files are installed).
- Agents read it with the `agent-board` command (`status --json`, `threads`,
  `inbox`, `read <thread>`), never through the page or the pinned file.

## Health and repair

1. `dotfiles-mac-dashboard check` names each viewer that does not answer twice.
   A `first ask failed` line alone means the viewer was slow once, not down.
2. Restart only the named one:
   `launchctl kickstart -k gui/$(id -u)/com.dotfiles.mac-dashboard` or
   `launchctl kickstart -k gui/$(id -u)/com.dotfiles.agentsview` or
   `launchctl kickstart -k gui/$(id -u)/com.dotfiles.agent-board-web`.
3. Netdata is a system service and restarts itself. Do not use sudo. Under very
   high load it can stop answering; report the load instead.
4. Run the check again after one minute and report the result.

Never stop an agent, a session or another process to lower the load without the
owner's yes.
