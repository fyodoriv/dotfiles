---
name: mac-dashboards
description: Read this Mac's live workload and the history of all agent sessions from the local dashboards, and restart them. Use when asked why the Mac is slow or loaded, what the agents are doing or did, what is queued, whether an agent is stuck, or when a dashboard page does not open. Don't use for one command's runtime (use perf-review).
---

# Mac dashboards

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

Follow the [agent workflow acceptance](../../docs/user-stories/README.md#agent-workflow-acceptance) before context-dependent work.

Both viewers listen on 127.0.0.1 only. Read them; never publish their output.

## Mac workload

- Page: http://127.0.0.1:8765/
- For agents: `dotfiles-mac-dashboard json` (load, CPU, memory, swap, disk, top
  program names, heavy-run queue). `errors` lists what did not answer.
- If a Netdata chart fails, use the matching `native` reading when present.
  Label it as a current macOS reading and report the chart error. `oslo` is
  the native load. A missing chart with no native reading, such as disk I/O,
  is unknown. Use `check` separately for viewer health.

## Agent sessions

- For the plan’s 30-minute check, run `dotfiles-mac-dashboard session-counts`.
  Report the past 24 hours’ session count and how many the viewer marked
  abandoned. The command reads a committed snapshot directly. Keep page
  health separate. If it fails, mark counts unknown. Never turn a timeout
  into zero sessions. See [sync diagnosis](../../docs/observability.md#session-sync-delays).

- Page: http://127.0.0.1:8080/
- For agents: `agentsview session list --since 1d --limit 20 --json`. Add
  `--include-one-shot --include-automated --include-children` for helpers.
- If a large history query times out, limit each metadata page to at most 100
  sessions. For a calendar day, use `agentsview session list --date YYYY-MM-DD
  --sort recent --limit 100 --json`. For the next page, add `--cursor` with
  the returned `next_cursor`. Keep the same backend, date, filters and sort.
  Stop when you have enough rows, the cursor is absent, or a page fails.
  Report partial coverage on failure. Use `session-counts` for 24-hour totals.
  Keep only the needed metadata from the list response. Drop `first_message`,
  paths, and names before reading it. Never fetch transcripts for a history list.
- For helper triage, prefix the list command with
  `AGENTSVIEW_NO_DAEMON=1 gtimeout --kill-after=1s 8s` and use all three
  `--include-*` flags above. Keep that prefix on later pages. If even a small
  request is slow or fails, run `dotfiles-mac-dashboard session-triage`. It
  reads committed metadata from the past two hours and includes child,
  automated, and one-shot rows.
- Report its `status`, `freshness`, and `truncated` fields. Treat `recent` as
  evidence that the archive holds recent activity. It does not prove sync
  is current. Treat `stale`, `empty`, and `unavailable` as unknown for current
  helper coverage. Check `stalled_candidate` rows against live Orca state by
  worktree, agent and time. Never act on a snapshot alone.
  See [session snapshot triage](../../docs/observability.md#session-snapshot-triage).
- Session text is private. Never paste it into a public place.
- Longest finished sync of one day, in seconds:

```sh
grep "^$(date +%Y/%m/%d) .* sync operation: .*state=finished" ~/.agentsview/debug.log |
  grep -oE ' running=[^ ]+' | awk -F= '{ v=$2; s=0
    while (match(v, /^[0-9.]+(ms|ns|h|m|s|µs)/)) {
      t=substr(v, 1, RLENGTH); v=substr(v, RLENGTH+1); u=t; sub(/^[0-9.]+/, "", u)
      s += t * (u=="h" ? 3600 : u=="m" ? 60 : u=="s" ? 1 : u=="ms" ? 0.001 : 0) }
    if (s > max) max=s } END { printf "%.1f\n", max }'
```

## Stuck agents

- `node ~/apps/tooling/agentbrew/scripts/stuck-watch-precheck.mjs --list --dry-run`
  names quiet agents, agents that wait on a finished PR, agents whose last
  message names `BLOCKED <repo>#<number>`, and checks queued too long. It reads
  only.
- Output that starts with `run:` or `skip:` means that the agentbrew checkout is
  old. It is not an answer: say so.
- Report the rows as printed. A `note:` line names what was not checked.

## Agent message board

- Page, for people only: http://127.0.0.1:8766/ (only while the board is on and its page files are installed).
- Agents read it with the `agent-board` command (`status --json`, `threads`,
  `inbox`, `read <thread>`), never through the page or the pinned file.

## Health and repair

The three `com.dotfiles` viewers run only with the `dashboards` setting. When
`~/Library/LaunchAgents/com.dotfiles.mac-dashboard.plist` is absent, the setting
is off: say so and restart nothing. `dotfiles-mac-dashboard json` still works.

1. `dotfiles-mac-dashboard check` names each viewer that does not answer twice.
   A `first ask failed` line alone means the viewer was slow once, not down.
   `agentsview-data` alone means the session page is open but gives no numbers,
   most often while a long sync runs. Read the last `sync operation` lines of
   `~/.agentsview/debug.log`. While a sync runs (`state=heartbeat`), do not
   restart: a restart starts the sync again. Report its `phase` and `running`.
   When no sync runs and a second check still fails, restart it as in step 4.
2. Before any restart, compare the service state and the load:
   - `launchctl print gui/$(id -u)/<label> | grep -E 'state =|runs ='` (the first
     `state =` line is the service).
   - `sysctl -n vm.loadavg hw.ncpu` (first load number ÷ cores).
3. Service running and load over 4 per core: do not restart. It is only slow.
   Wait 5 minutes, then check the load and the viewer again. If the load is
   still high, report the load and stop.
4. Restart only the named viewer, and only if its service is not running, or it
   still fails when the load is 4 per core or less:
   `launchctl kickstart -k gui/$(id -u)/com.dotfiles.mac-dashboard` or
   `launchctl kickstart -k gui/$(id -u)/com.dotfiles.agentsview` or
   `launchctl kickstart -k gui/$(id -u)/com.dotfiles.agent-board-web`.
5. Netdata is a system service and restarts itself. Do not use sudo. Under very
   high load it can stop answering; report the load instead.
6. After a restart, run the check again after one minute and report the result.

Never stop an agent, a session or another process to lower the load without the
owner's yes.
