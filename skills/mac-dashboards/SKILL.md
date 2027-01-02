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
- For background jobs: `dotfiles-mac-dashboard json --background-services`.
  It matches the **Background services** section. Report exceptions first.
  Keep installed, disabled, loaded, and running separate. The personal owner
  profile includes the weekly work-session receipt. Treat null or unknown
  fields as missing evidence. Use the setting and reversal text as reference.
  Both views use the config recorded when the dashboard was applied.
  The [service scope](../../docs/observability.md#background-services)
  describes which local sources the reader uses.
- If a Netdata chart fails, use the matching `native` reading when present.
  Label it as a current macOS reading and report the chart error. `oslo` is
  the native load. `StaleChartError` means Netdata answered with old data.
  A missing chart with no native reading, such as disk I/O, is unknown.
  Use `check` separately for viewer health.

## Agent sessions

- For the plan’s 30-minute check, run `dotfiles-mac-dashboard session-counts`.
  Report the past 24 hours’ session count and how many the viewer marked
  abandoned. The command reads a committed snapshot directly. Keep page
  health separate. If it fails, mark counts unknown. Never turn a timeout
  into zero sessions. See [sync diagnosis](../../docs/observability.md#session-sync-delays).

- Page: http://127.0.0.1:8080/
- Define this Bash helper in the shell that runs the examples. It forces the
  local archive and prevents daemon startup. The reader gets eight seconds,
  then one second before a hard stop. It returns the reader's exit code on
  failure. The helper emits only the fields listed below after a successful
  read. Run it with shell tracing off.

```bash
list_session_page() (
  local response
  response=$(AGENTSVIEW_NO_DAEMON=1 gtimeout --kill-after=1s 8s \
    agentsview session list --local --json "$@" 2>/dev/null) || exit "$?"
  printf '%s\n' "$response" | jq -ces '
    def text_or_null: if type == "string" then . else null end;
    def bool_or_null: if type == "boolean" then . else null end;
    def number_or_null: if type == "number" then . else null end;
    if length != 1 or (.[0] | type) != "object" then empty
    else .[0]
      | if (.sessions | type) != "array"
           or ((.next_cursor | type) != "string" and .next_cursor != null)
        then empty
        else {next_cursor, sessions: [.sessions[] | {
          agent: (.agent | text_or_null),
          started_at: (.started_at | text_or_null),
          ended_at: (.ended_at | text_or_null),
          is_automated: (.is_automated | bool_or_null),
          user_message_count: (.user_message_count | number_or_null),
          termination_status: (.termination_status | text_or_null)
        }]}
        end
    end' 2>/dev/null
)
```

- Recent sessions: `list_session_page --since 1d --limit 20`.
- Calendar day: `list_session_page --date "$day" --sort recent --limit 100`,
  with `day` set to the requested YYYY-MM-DD. Keep the cursor local. If the
  previous page succeeded and returned a nonempty `next_cursor`, pass it as
  `--cursor "$next_cursor"` with the same arguments. Stop when you have
  enough rows, the cursor is absent, or a page fails. Report partial coverage
  if another page was left unread or a later page fails. A failed first page
  gives unknown coverage. Use `session-counts` for 24-hour totals.
- Helpers: `list_session_page --since 1d --limit 20 --include-one-shot
  --include-automated --include-children`. If a small helper page is slow or
  fails, run `dotfiles-mac-dashboard session-triage`. It reads committed
  metadata from the past two hours and includes child, automated, and one-shot
  rows.
- If triage needs a full day or may include helpers quiet for three hours,
  use `dotfiles-mac-dashboard session-triage --day`. It reads up to 2,048
  committed rows in one rolling 24-hour activity window. Report its UTC
  window and `truncated` flag. The archive can still be behind, so describe
  the result as partial even when it fits under the cap. Never describe it
  as live.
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
