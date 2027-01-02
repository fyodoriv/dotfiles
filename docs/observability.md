# Observability

The former `com.dotfiles.app-priority` LaunchAgent ran every 60 seconds.
[Its retirement](https://github.com/fyodoriv/dotfiles/pull/1391) stopped
the scheduled calls. Old entries stay in the usage log. Compare recent
counts before attributing a large share of the log to an active job.
Set `DOTFILES_STATS_FILE` to the path of your `.dotfiles-stats.jsonl` log.

```bash
tail -n 2000 "$DOTFILES_STATS_FILE" | jq -s '
  def counts: {total: length, priority: map(select(.task == "app-priority")) | length};
  {window: counts, last_day: (map(select((.timestamp | fromdate? // 0) >= now - 86400)) | counts)}'
```

If new entries keep appearing, run `dotfiles-launchagent-drift` to check
for a retired job. Manual calls and custom schedules still record runs.

`app-priority` timing records include an allowlisted `runtime` value (`rust`
or `shell`). It identifies the path selected for that run. It does not record
process names or command contents.

`app-priority` marks valid monotonic millisecond samples with
`timing_source: monotonic-ms`. If the clock fails, it still records the run
without that marker. Filter on the marker for performance comparisons: older
samples were rounded to whole seconds. The interval excludes the first clock
process startup and the final stats write; assess both clock processes when
measuring total job cost.

The window command prints the run count, mean and zero count for the valid
samples from 7 days ending `$to` days ago (`tests/app-priority.bats` runs it):

```sh
jq -c -s --argjson to 0 '(now - ($to + 7) * 86400 | todate) as $a | (now - $to * 86400 | todate) as $b | [.[] | select(.task == "app-priority" and .timing_source == "monotonic-ms" and .timestamp >= $a and .timestamp < $b) | .duration_ms] | {runs: length, mean: (if length > 0 then add / length else null end), zeros: (map(select(. == 0)) | length)}' ~/.dotfiles-stats.jsonl
```

The [same-day experiment](https://github.com/fyodoriv/dotfiles/blob/293cf8af88f4648020c9c2562d1eb855419a2874/docs/plans/app-priority-same-day.md) uses a controlled
process-table fixture when the in-use baseline is unstable. Its benchmark
runs on a GitHub-hosted macOS runner and compares reviewed source trees
with mock priority commands. An explicit hosted Linux preflight checks the
comparison path only. Neither proves an in-use speedup.

How to see what dotfiles did on this Mac, what failed, and how healthy it is.
Everything stays on the Mac, with one exit that needs your yes:
`dotfiles telemetry` (see [Telemetry](#telemetry)). `dotfiles metrics --share` writes an aggregate-only
snapshot only when you ask for one.

## Logs

For a full apply, read the `chezmoi apply` seconds on the final
`Apply timing` line separately from the doctor time. Compare two full
runs from the same checkout with no edits between runs. Omit
`--if-changed` so the second run exercises the lifecycle scripts.

| Log | Written by | What one entry holds | Read it with |
|---|---|---|---|
| `~/.dotfiles-stats.jsonl` | `lib/stats.sh` `log_run`, and the doctor | One JSON line per automation run: `task`, `timestamp`, `seconds_saved`, `units`, `ok` (true or false), `duration_ms`; doctor runs add `pass`, `fail`, `fixed`, `warn`, `skip` counts. `bin/dotfiles-install run` adds one `install` line per real run, with the heal doctor's `fail` count. An interactive zsh adds one `shell-start` line a day (`duration_ms` from `~/.zshrc` start to the first prompt). No paths or messages. | `dotfiles stats`, `dotfiles doctor --trends`, [metrics.md](metrics.md) |
| `~/.local/state/dotfiles/commands.jsonl` | `bin/dotfiles` through `lib/stats.sh` `log_command` | One JSON line per `dotfiles <command>` run: `command` (the top-level command name from the dispatch list, never an argument), `timestamp`, `ok`, `duration_ms`. Nothing else. | `jq`, [Telemetry](#telemetry) |
| `~/.local/state/dotfiles/errors.jsonl` | `lib/errors-log.sh` `log_error` | One JSON line per failure (see [Errors](#errors)) | `jq` (below) |
| `~/.local/state/dotfiles/load-samples.tsv` (mode `600`) | `bin/dotfiles-load-sampler` (every 30 s) | Load, CPU, memory, swap, process count, top 3 process names, and who owns each (PID, parent PID, parent name, executable basename and an optional known subcommand), and the number of `heavy-run` holders | `dotfiles-load-sampler --report 24` (also the processes that recur under overload), `dotfiles metrics`, the `load` dataset of the tooling health dashboard |
| `~/.local/share/netdata/` (dbengine `home`) and `~/.local/state/netdata/` (`cache`, `lib`, `lock`, `log`; mode `700`) | `com.dotfiles.netdata` (`/opt/homebrew/sbin/netdata -D`, unprivileged user, at boot) | Per-second CPU, load, memory, swap, disk I/O and space (no per-process metrics: `apps.plugin` is off); 2 days at 1 s (Tier 0) + 30 days at 1 min (Tier 1) | `http://127.0.0.1:19999/api/v1/charts`, `dotfiles-netdata-setup --verify` |
| `~/.local/state/dotfiles/gate-timings.jsonl` | `scripts/gate-timed.sh` (each `make check` step) | `ts`, `step`, `seconds`, `status` | `dotfiles metrics --table`, the speed review in `/tooling-checkup`, the `gate` dataset of the tooling health dashboard |
| `~/.local/state/dotfiles/scorecard.json` | `scripts/benchmark-run.sh` (full runs) | The latest competitive scorecard | `dotfiles metrics --table` |
| `~/.agentsview/` | `com.dotfiles.agentsview` (only with the `dashboards` setting) | A local copy of agent session files and their usage numbers; telemetry off; it can download model price lists (LiteLLM, genai-prices) from GitHub | `http://127.0.0.1:8080/`, `agentsview session list` |
| `~/.local/share/dotfiles/logs/*.log` | each LaunchAgent | Free-text job output, trimmed by each job (the three dashboard viewers keep the last 500 lines and trim at start and every hour; `pmset-drift.log` keeps its newest whole records, at most 1 MiB) | `tail`, `rg` |

Netdata is local-only: it binds to `127.0.0.1:19999` with read-only charts/data
API permissions (the Homebrew bottle omits the web dashboard), sends no
telemetry or crash reports, and disables the registry. Setup requires an
unclaimed agent and runs Netdata as your user. Agents query `http://127.0.0.1:19999/api/v1/charts`
and `/api/v1/data?chart=<name>` first. The 30-second `load-sampler` stays
enabled until Netdata proves equivalent reboot-surviving history on the Mac,
and `pmset-drift-watch` stays permanently because it also records
`pmset -g custom` diffs and the processes alive when power settings change — a
gap Netdata does not cover.

The load sampler holds one lock while it appends and trims history. If it
cannot get the lock within 10 seconds, it skips the sample and exits with
an error. This keeps a concurrent trim from silently dropping a new row.

The JSON logs are content-free on purpose: counts, fixed codes, and check IDs,
never file contents, paths, or command output. Only the LaunchAgent text logs
hold free text, and they never leave the Mac. The load samples name processes,
so `dotfiles metrics --share` keeps only their numeric lines.

`log_run` allow-lists its fields too: a task is a short lowercase name and
`units` a number; anything else is written as `invalid` and `1`. The outcome
(`log_run <task> [units] [ok|error] [duration_ms]`) becomes `ok` true or false,
and a non-number duration falls back to the script run time (`$SECONDS`).

Tests never write the real errors or stats logs: both logs stay off inside
any bats test unless the test sets `DOTFILES_ERRORS_LOG=1` or
`DOTFILES_STATS_LOG=1`, and the Makefile and `tests/test_helper.bash` also
export both as `0`. `tests/errors-log.bats` fails if any of this goes away.

## Errors

`log_error <story> <source> <code> [check]` appends one line to
`~/.local/state/dotfiles/errors.jsonl`:

```json
{"ts":"2026-10-16T21:10:00Z","story":"US05","source":"doctor","code":"check_failed","check":"git.user_name"}
```

- Every field is allow-listed: `story` is `US01`–`US99`, `source` is
  `doctor`, `sync`, or `morning`, `code` is a short fixed code, and `check` is
  a check ID. Any other value is written as `invalid`, so no free text can
  leak into the log.
- `story` names the user story the failure breaks, so failures map to
  [user stories](user-stories/README.md) and [metrics](metrics.md).
- The log keeps the last 2000 lines. `DOTFILES_ERRORS_LOG=0` turns it off.

| Source | Code | Story | When |
|---|---|---|---|
| `doctor` | `check_failed` (with `check`) | US05 | a check still fails at the end of a run |
| `sync` | `apply_failed`, `default_unknown`, `fetch_failed`, `local_commits`, `pull_failed`, `push_failed`, `source_unknown`, `unmerged`, `untracked_files` | US05 | The 30-minute sync job could not finish a step. `unmerged` indicates conflicts or an unfinished merge. `default_unknown` means sync could not tell the default branch. `source_unknown` means sync could not identify the applied checkout. `local_commits` means the applied checkout is ahead or diverged. `untracked_files` means untracked files blocked the fast-forward. Move the listed files and retry `dotfiles sync`. |
| `morning` | `pull_failed` | US02 | `morning` could not pull a repo |

Read it:

```bash
jq -s 'group_by(.story) | map({story: .[0].story, failures: length})' ~/.local/state/dotfiles/errors.jsonl
jq -r 'select(.source == "doctor") | .check' ~/.local/state/dotfiles/errors.jsonl | sort | uniq -c | sort -rn | head
```

There is no external error reporter by default. dotfiles is a local tool, and
its privacy contract keeps machine data on the machine (accepted push back,
agentbrew new-project requirements map, 2026-10-16). One opt-in exception: an
org overlay can forward new error log lines to its own log system (see
[Org log sink](#org-log-sink)); never to a public service.

## Telemetry

Asked at install; on only after you say yes (Enter counts as yes).

`bin/dotfiles-telemetry` is the one sender. It can send two content-free
local logs to PostHog EU (`https://eu.i.posthog.com/batch/`): the stats log
and the commands log (see [Logs](#logs)). It also sends two events built
from the install receipt (see [Gain events](#gain-events)). The numbers feed
a performance dashboard (p50 and p95 per command, version, and runtime) and a
regression gate. The dashboard is private to the maintainer, who reads the
totals and averages.

### The question

`bin/dotfiles-install run` asks it on a terminal, right after the
prerequisite check. It cannot be missed: a blank line, a banner ("Help make
dotfiles faster: share anonymous performance numbers?"), what is sent, one
example event as JSON, the privacy promise, where the numbers go, how to change
the answer, then `Share anonymous performance numbers? [Y/n]`.

- **No key, no question.** With no key nothing could be sent, so nobody is
  asked and the installer prints nothing about telemetry. The committed
  `config/telemetry-key` holds the project's write-only key since 2026-11-10;
  a fork that empties it gets no question.

- Enter or `y` records **yes**. `n` records **no**. One line confirms the
  answer and names the command that changes it.
- Keys typed before the question shows are thrown away, so a stray Enter is
  never an answer.
- **A yes covers only later events.** Both cursors move to the end of the
  logs, so nothing recorded before the yes is ever sent. One exception: the
  shell start time before the install and the install day are a baseline,
  measured before the yes. They leave in the `dotfiles.gains` event (see
  [Gain events](#gain-events)), next to the `dotfiles.install` event.
- **No terminal** (an agent, a script, `CI` set): no question. The answer
  stays **unset** and nothing is sent. The first normal `dotfiles` command on
  a terminal asks. It asks only when stdin, stdout, and stderr are a
  terminal, so never in a pipe, a hook, a scheduler, or an agent run. This
  question shows `[y/n]`: only a typed `y` or `n` is an answer, because the
  person did not expect a question there.
- **It does not nag.** It never shows before `help`, `version`, `cd`,
  `actions`, or a command with `--help`, `--json`, or `--quiet`. With no
  answer it comes back at most once a day and 3 times in all; then it stays
  silent until you run `dotfiles telemetry ask`, `on`, or `off`. A run that
  does not ask starts no new process. After a dismissed question the day is
  kept as a file time (`telemetry.asked-until`, set to the next UTC midnight),
  because bash 3.2 has no clock: a run compares it with the time of a bash
  here-string, which is "now". Bash removes that itself, so no extra file
  stays on disk. Only after that midnight, or with a state file from before
  the marker existed, does a run start one `date`.
- An answer is never asked again. A later install never changes a no. An
  explicit opt-out at a later install (see [Turn it off](#turn-it-off))
  records no, also over an earlier yes.
- A Mac that had dotfiles before the question has no answer: it is unset, and
  is asked once. If telemetry was turned off there, the answer is no.

### What is sent

Per log line: the event name (`dotfiles.run` or `dotfiles.command`), its
time, the task or command name, `ok`, `duration_ms`, and the count fields
(`seconds_saved`, `units`, `pass`, `fail`, `fixed`, `warn`, `skip`). Added at
send time: `app_version` (the short SHA of the last upstream commit in the
checkout, so a local commit never makes a per-machine value; a checkout whose
`origin` is not the upstream repo sends `unknown`), `os` (`darwin`
or `linux`),
`arch`, and `runtime` (`shell`). All keyed by a random install id.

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

### What is never sent

A path, file name, host name, user name, argument, message, or content. No
person profile (`$process_person_profile: false`). No replay, flags, or
surveys.

**Your IP address.** PostHog receives the request IP address, like any web
server. GeoIP lookup is disabled (`$geoip_disable: true`) and no location is
stored.

How the code enforces it:

- The sender builds each event from an allowlist. A field that is not on the
  list is dropped. A task name must be on the fixed list `TASK_NAMES` in the
  sender, and a command name on the fixed list `COMMAND_NAMES` there (the
  upstream dispatch arms; a fork's own command name is never sent); any
  other word sends no name. A number field must be a number; a time must be
  a UTC timestamp; the version must be a git short SHA.
- The commands log gets only names from the dispatch list of `bin/dotfiles`.
  A mistyped command is not recorded.
- `tests/telemetry.bats` seeds the logs with a home path, a user name, a
  plain lowercase word, a plain uppercase word, an email, a URL, and a long
  token, and fails if any reaches the request body.
- `tests/telemetry-gains.bats` does the same for the install receipt: a path
  where a number belongs, a profile name that is not on the list, and a time
  that is not a UTC timestamp never reach the request body.

### Gain events

These events show how much dotfiles helps against the same Mac before the
install, and against the same Mac with a default shell. The install receipt
(`~/.local/state/dotfiles/install-receipt.json`, written by
`bin/dotfiles-install run`; see `lib/mac-baseline.sh`) holds the numbers from
before the install. With no receipt the install event is not sent, and the
gains event carries only the three numbers measured in the send. A receipt that is
too large, is not JSON, or has no real before time counts as no receipt for
the gains event.

| Event | When | Properties (plus the common ones) |
|---|---|---|
| `dotfiles.install` | Once per receipt. A new install run writes a new end time, and that sends a new event. Never for an install that finished more than 30 days ago (the age cap of the logs) or in the future. | `seconds` (time to configured, measured), `ok`, `profile` (`core` or `full`; any other value is dropped). The event time is the end of the install. |
| `dotfiles.gains` | At most once a day, with the daily send. | `zsh_ms_before` (receipt `.before.zsh_ms`, measured), `zsh_ms_now` (measured), `zsh_min_ms_now` and `zsh_min_ms_stock` (measured: the fastest of 7 runs, now and with an empty zsh config), `days_since_install` (days since receipt `.before.taken_at`). With no receipt: `zsh_ms_now`, `zsh_min_ms_now` and `zsh_min_ms_stock` only. With no number at all: no event. |

- `dotfiles.run` carries `seconds_saved` as a whole number. It is an
  estimate: runs times the per-task table in `lib/stats.sh`
  (`_task_estimate`).
- **Two pairs of shell numbers.** All are the full run time of
  `zsh -i -c 'exit 0'` (`baseline_zsh_ms` in `lib/mac-baseline.sh`).
  `zsh_ms_before` and `zsh_ms_now` are the median of 3 runs, as in the
  receipt. `zsh_min_ms_now` and `zsh_min_ms_stock` are the fastest of 7
  runs. Compare a number only inside its pair.
- **Why the fastest run.** Other work on the Mac only adds time to a run.
  Measured on 2026-11-10: 9 medians of 3 at a load of 20 to 30 ran from 13
  to 54 ms for the stock shell. 9 minimums of 7 at a load of 12 ran from 12
  to 14 ms (stock, spread 15%) and from 136 to 159 ms (now, spread 16%).
  A very busy Mac still raises the fastest run: one send taken while a test
  suite ran measured 234 ms (now) and 23 ms (stock). So the dashboard tile
  takes, for each install, the lowest value of its last 14 days.
- **The default-Mac baseline.** `zsh_min_ms_stock` is the shell start of the
  same Mac with an empty zsh config. zsh gets a new empty temp folder as
  `ZDOTDIR`, so it reads no user file. The folder is removed afterwards,
  also when the run is stopped. `/etc/zshrc` still loads, as on a default
  Mac. dotfiles adds shell features, so `zsh_min_ms_now` can be higher than
  `zsh_min_ms_stock`. The number shows that cost honestly.
- **When the three send-time numbers are measured.** In the send that
  builds the gains event: at most once a day, in the background daily send
  or a manual `dotfiles telemetry send`. A normal command never measures.
  `dotfiles telemetry status` never measures. A `send --dry-run` measures
  each once when a gains event is due. Each measurement has its own limit of
  5 seconds, so a gains event adds at most 15 seconds. When one fails or
  takes longer, it is stopped. A fastest-of-7 number then uses the runs that
  finished; with none, that field is left out. The send goes on.
  This time does not count against the 30-second budget of the daily send,
  and it never leaves the request after it a shorter limit (see the daily
  send rules below).
- **No number, no event.** With no receipt and no measurement there is no
  gains event. The gains day is still set, so the measurements are tried at
  most once a day. The pending count of `status` counts a gains event that
  is due before it is known whether a number can be measured.
- **Consent.** The install event is sent only when the install finished at or
  after the exact time of the yes. The state file keeps that time as
  `consent_time`, next to the day (`consent_at`). The time stays on the Mac
  and is never sent. A state file from before `consent_time` existed has the
  day only, so for that file the install must have finished on or after the
  day of the yes. `zsh_ms_before` and `days_since_install` are a
  baseline from before the yes. This is the one exception to "a yes covers
  only later events", and the consent text says so. `zsh_min_ms_now` and `zsh_min_ms_stock` are not
  part of that exception: they are measured at send time, after the yes.
- **Older yes answers.** Both events need a yes given on or after
  `2026-11-10` (`GAINS_SINCE` in the sender), the day they shipped. A person
  who said yes before that day agreed to a text without the baseline
  exception, so that yes does not cover them. `dotfiles telemetry on` gives
  a new yes: it shows the text again and records today as the day, and now as
  the time.
- **Switches.** Without a stored yes, or with `CI`, `DO_NOT_TRACK`, or
  `DOTFILES_TELEMETRY=0` set, the events are not built at all: not in a
  send, not in a dry run, and not in the pending count.
- **Checks.** A receipt number must be a number from 0 to 999,999,999 and
  leaves as a whole number (a negative zero leaves as 0). `ok` must be a
  boolean. A time must be a real UTC time; a day such as month 13 drops only
  the event that needs it. Any other value is dropped. A receipt over 64 KB
  is not read.
- **Cursors.** The state file keeps `install_sent` (the end time of the last
  install that was sent) and `gains_day`. Each moves only after the endpoint
  answers 2xx for a request that held its event. One exception: when a gains
  event was due and no number could be measured, the gains day is still set.
- The local view is `dotfiles metrics --gains`. It prints the default shell
  start next to before and now. With no receipt it prints now and the
  default shell start. It sends nothing.

### Product tiles on the dashboard

The private dashboard has one tile for each product question. Each tile is a
HogQL query over the anonymous events. Tool names come from the event name
(`dotfiles.*` or `agentbrew.*`).

| Tile | Question | Kind |
|---|---|---|
| Active installs per week | How many installs sent an event each week? | counted |
| New installs per week | How many installs sent their first event each week? | counted |
| Week-1 retention | Which share of installs is seen again in days 7 to 13? | counted |
| Time to configured and success rate | Per `profile`: median and p95 of `seconds` on `dotfiles.install`, and the share of installs with `ok` true | measured |
| agentbrew time to a clean status, first installs | Median and p95 of `duration_ms` on `agentbrew.install` where `ok` is true, and the share of first installs with `ok` true | measured |
| Saved minutes, last 30 days | Sum of `seconds_saved`, in total and per install | estimated |
| Shell start: default Mac, before, and now | Median over installs of `zsh_min_ms_stock` and `zsh_min_ms_now` (the default-Mac pair; per install the lowest value of the last 14 days), and of `zsh_ms_before` and `zsh_ms_now` (latest `dotfiles.gains` per install) | measured |

Known gaps on 2026-11-10: the retention tile is empty until an install is 14
days old. The time-to-configured tile and the before column of the shell tile are empty
until a Mac with an install receipt sends its events. The default-Mac pair
needs no receipt, so every install fills it. The agentbrew install tile is empty
until a first real agentbrew install whose user said yes to telemetry; a
re-run of its installer sends no install event.

### Org log sink

**Rule (owner, 2026-11-29): corporate machines never send to PostHog.** On a
machine in the corporate role, dotfiles, agentbrew and careerbrew send no
usage data to PostHog. Usage data goes only to the company's own dashboards,
through the `<org-overlay>` sink below (or `kind: off`). The base repos never
name the company.

dotfiles enforces this in code. A machine is corporate when enterprise mode is
on (`is_enterprise: true` in `~/.config/chezmoi/chezmoi.yaml`; see
`dotfiles enterprise`). There, `bin/dotfiles-telemetry` turns the PostHog
destination off:

- With no sink file, or a sink file with `kind: posthog`, nothing is sent and
  nobody is asked. `dotfiles telemetry status` says
  `telemetry: off (corporate machine: enterprise mode is on, so PostHog is never used)`
  and `endpoint: none`.
- With an org sink (`splunk-hec` or `file`), events go only to that sink.
- Events recorded while enterprise mode is on never go to PostHog later, even
  after you turn enterprise mode off.

agentbrew and careerbrew need the same rule in their own repos.

An org overlay can send the same events to a company log system instead of
PostHog. The overlay drops one settings file. The base repo holds only this
generic setting. With no file, nothing changes: the request is the same as
before.

A company plugin ships the file with `contributes.telemetry_sink` and the
capability `telemetry_sink: true`. `dotfiles apply` checks the policy and
installs it with mode 600; a `splunk-hec` host must also be in the plugin's
`network_hosts` ([plugins.md](plugins.md#extension-points)). The steps for a
company are in [the plugin update plan](https://github.com/fyodoriv/dotfiles/blob/293cf8af88f4648020c9c2562d1eb855419a2874/docs/plans/plugin-update-plan.md).

**Not tested against a real Splunk server.** The tests use a fake receiver
and follow Splunk's public HTTP Event Collector (HEC) format.

The file is `~/.config/dotfiles/telemetry-sink.json`. It must not be writable
by group or others. Example:

```json
{
  "version": 1,
  "kind": "splunk-hec",
  "consent": "managed",
  "error_logs": true,
  "url": "https://splunk.example.com:8088/services/collector/event",
  "token": { "keychain": { "service": "org-telemetry", "account": "hec_token" } },
  "index": "devtools",
  "sourcetype": "dotfiles:telemetry",
  "source": "dotfiles"
}
```

| Field | Meaning |
|---|---|
| `version` | Must be `1`. |
| `kind` | `posthog` (the public default), `splunk-hec`, `file`, or `off`. |
| `consent` | `ask` (default) or `managed`. `managed` needs `splunk-hec` or `file`. |
| `error_logs` | `true` forwards error log lines (see below). Default `false`. Needs `splunk-hec` or `file`. |
| `url` | `splunk-hec` only, required. `https`, no user info in it. |
| `token` | `splunk-hec` only, required. Exactly one of `{"keychain":{"service","account"}}`, `{"file":"~/path"}`, `{"env":"NAME"}`. 1 to 512 characters, no space or control character. A token file must be a regular file that group and others cannot read. |
| `index`, `sourcetype`, `source` | Optional. Each matches `^[A-Za-z0-9_:.-]{1,64}$`. Defaults: sourcetype `dotfiles:telemetry`, source `dotfiles`, no index. |
| `path` | `file` only, required. Absolute or `~/`-relative, inside your home folder, no `..`, and neither the file nor a folder on the way is a symlink. |

An unknown key, a missing field, a bad value, invalid JSON, or a file that
group or others can write makes the policy **invalid**. Then nothing is sent
anywhere (not to PostHog either), no question is asked, and
`dotfiles telemetry status` says `off (sink policy invalid: <reason code>)`.
It never prints the file content. `kind: off` sends nothing and asks
nothing. Status says `off by org policy` and explains why it has not asked
for consent. If you already answered, it still shows your recorded answer.

**`splunk-hec`.** One POST to `url` with `Authorization: Splunk <token>` and
`content-type: application/json`. The body is one JSON object per event,
joined by newlines (the HEC batch format):

```json
{"time":1794402251,"source":"dotfiles","sourcetype":"dotfiles:telemetry","index":"devtools","event":{"event":"dotfiles.command","install_id":"0f3c9a1e5b7d4c2a8e6f1b3d5a7c9e0f","app_version":"f6006d0","os":"darwin","arch":"arm64","runtime":"shell","command":"doctor","duration_ms":1840,"ok":true}}
```

The event carries the same event name and properties as the PostHog body (the
same fixed lists), without the PostHog-only `$` flags, plus the install id.
A 2xx answer is success. The PostHog key is never read on this path, and no
request goes to the public default.

**`file`.** One JSON line per event is appended to `path`: the same `event`
object, plus `time` as an ISO string and `sourcetype`. The folder gets mode
700 and the file mode 600. A file over 10 MB is renamed to `<path>.1`
(replacing an old one) and a new file starts. No network request.

**Consent.** With `consent: ask` the stored answer decides, as before, and
the question names the destination ("to your organization's log system at
splunk.example.com") instead of the public dashboard. With
`consent: managed` the tool sends with no stored answer and never asks;
status says `managed by org policy`. A stored no (`dotfiles telemetry off`)
still stops it, and `dotfiles telemetry on` clears that no. The
`dotfiles.install` and `dotfiles.gains` events still need a real stored yes.
`DO_NOT_TRACK`, `CI`, and `DOTFILES_TELEMETRY=0` stop every sink, managed
too.

**Sink change.** The state file keeps a fingerprint of the sink (kind plus
URL host or file path, never the token). When it differs from the stored one
(the first sight of a policy, a changed policy, a removed one), the send
cursors move to the end of the logs first. Events recorded under one
destination never go to another. Every run of `dotfiles-telemetry` except
`status`, `example`, and `send --dry-run` notes the change, also when the
policy says `off` or is invalid (an invalid policy has the fingerprint
`invalid`). So events recorded while the policy said `off` are not sent after
the file is removed. `dotfiles apply` is such a run. One limit: a policy that
was added and removed with no run in between leaves no trace.

**Error logs** (`error_logs: true`, org sinks only). New lines of two local
files that dotfiles itself writes are forwarded, one event per line, named
`dotfiles.error_log`, with sourcetype `dotfiles:error_log` and the fields
`file` and `line`:

| `file` | Path |
|---|---|
| `telemetry.log` | `~/.local/state/dotfiles/telemetry.log` (the sender's own failure lines) |
| `errors.jsonl` | `~/.local/state/dotfiles/errors.jsonl` (the [errors log](#errors)) |

Gitleaks checks each batch before it leaves. A scan error stops the send
and keeps the cursor in place. Flagged lines become `REDACTED`. The sender
also masks URL credentials and bearer values. Your home
path becomes `~`, and a line is cut at 2000 characters. One send takes at
most 200 lines. A cursor per file lives in the state file; a file that shrank
(the tool trimmed it) restarts at its top, and a file seen for the first time
(or after a sink change) starts at its end, so old history never leaves. With
`kind: posthog` or no policy this path does not run: error lines never go to
the public default.

**Token safety.** The token never appears in `status`, `--dry-run` (it shows
`<token>`), the log, an error line, or a process argument list: curl reads the
header from a config on a file descriptor. Status shows the token source
kind only (`keychain`, `file`, or `env`). The Keychain read is
`security find-generic-password -s <service> -a <account> -w`.

**The apply and scheduled path.** With `consent: managed` the
`com.dotfiles.telemetry` LaunchAgent is installed and sends (unless a stored
no); with `kind: off` or an invalid policy it is not installed. The agent does
not see your shell env, so the policy is read from the file
(`dotfiles-telemetry agent-wanted`, used by `dotfiles apply`). For now a
managed Mac with no stored answer also sends from a terminal run: the two
gates in `lib/stats.sh` read the policy file in plain bash, with no new
process. The detached daily send starts for a managed org sink with no stored
answer (a stored no still stops it). The first-run question needs no public
key when an org sink is set, and a managed policy never asks. The gates read
`kind` and `consent` only as top-level keys that appear once (braces and
quotes inside string values are skipped); a key inside a
nested object, a repeated key, or text that is not one JSON object counts as
"not sure", and then the question is asked. With no policy
file a run adds only one file test to each gate. The script checks every
rule again, so a policy that fails a check sends nothing.

**Check it.** `dotfiles telemetry status` shows the sink (kind and host, or
the file path with `~`), the consent source, error logs on or off, and the
token source. `dotfiles telemetry send --dry-run` prints the exact request
(URL, `Authorization: Splunk <token>`, body) and sends nothing.

### Turn it off

- `dotfiles telemetry off` records no. `dotfiles telemetry on` records yes
  and prints the example and the promise again. A fresh yes skips earlier
  error lines even when the org sink stays the same.
- At install, each of these records no and prints one line that says so:
  `bin/dotfiles-install run --yes --no-telemetry`, `DOTFILES_TELEMETRY=0`,
  `DO_NOT_TRACK=1`.
- At run time, `DO_NOT_TRACK` (any value except empty or `0`),
  `DOTFILES_TELEMETRY=0`, and `CI` stop every send, whatever the stored
  answer is.

**An answer that cannot be saved** (a full disk, a folder with no write
permission): `on` and `off` say so, name the file, and exit non-zero. After a
failed `off`, either marker blocks every send and keeps terminal commands
from starting the daily sender. The markers are `telemetry.off` next to the
state file and `dotfiles/telemetry-off` under the config folder
(`XDG_CONFIG_HOME`, by default `~/.config`). The next answer that is saved
removes both. An `on` then counts as a new yes, so events of the blocked time
are never sent. When a marker cannot be removed, `on` names it and exits
non-zero. If neither marker can be written, `off` says that a later run
may still send.

The two local logs are still written when telemetry is off. They never leave
the Mac. `DOTFILES_STATS_LOG=0` turns the logs off too.

### Inspect it

- `dotfiles telemetry status`: on or off and why, your answer and its day,
  the key source (`env`, `keychain`, `default`, or `none`; never the value),
  pending events (log lines, and the install and gains events that are due),
  the last send, and the last problem.
- `dotfiles telemetry send --dry-run`: the exact request body of each log and
  of the install and gains events, with the key shown as `<posthog_key>`. It
  sends nothing and changes nothing.

### The key

The project key is write-only: it can add events and cannot read them. Lookup
order: `DOTFILES_POSTHOG_KEY`, then the committed one-line file
`config/telemetry-key`, then the macOS Keychain item (service `dotfiles`,
account `posthog_key`). The committed file is the project's key for everyone.
The env variable is the override: a fork or a test sets it to send to its own
PostHog project. The Keychain item is the owner's key from before the file
existed. The Keychain is read only when the first two hold no
key, and with no key at all the daily path looks at most once an hour. A
value that is not `phc_` plus letters and digits is no key. No key means
nothing is sent. The key is never printed or logged.

### Reliability

- A send never fails a command. Every error is swallowed and one content-free
  line goes to `~/.local/state/dotfiles/telemetry.log` (at most 200 lines).
  The commands log keeps its newest 10,000 lines once it passes 20,000. The
  cut moves the send cursor back by the number of dropped lines, under the
  state lock, so a line that was not sent yet is still sent. The cut drops
  the counted lines only, so a line that a command appends during the cut is
  kept and sent once. While a send runs, the log is left alone until a later
  run. With no state file (nobody answered the question) there is no cursor,
  so `lib/stats.sh` cuts the log by itself with `tail` and `mv`. That path
  needs no jq and works for root, and the log keeps its owner and mode. With
  a state file and no jq the log is not cut until jq is back. A state file
  that you cannot read is treated like no state file: `lib/stats.sh` cuts the
  log by itself, because `cap-commands` could not read the cursor.
- **Never as root.** With `sudo`, the state file, the lock, and the plist
  would become root-owned, and your own runs could not read them afterwards.
  So as root nothing is saved, loaded, or sent, and one line says so. A
  `sudo dotfiles …` run starts no question and no send. An install opt-out
  as root (`--no-telemetry`, `DOTFILES_TELEMETRY=0`, `DO_NOT_TRACK`) cannot
  be saved either: one line says so and names the fix, `dotfiles telemetry
  off` as your user.
- The daily send happens at most once a day. It has a budget of 30 seconds
  in total, and each request may take up to 10. No request starts with less
  than 5 seconds of the budget left: the send stops with no failure and what
  is left goes on a later run. (Until 2026-11-16 the budget was 3 seconds in
  total, so a late request got a limit of 1 or 2 seconds and timed out on a
  busy Mac.) A request that hangs is killed. After a try it waits one hour. After
  a failed one it waits longer each time in the same UTC day: 10 minutes, then
  an hour, then 6 hours. An HTTP 4xx answer (the server refused the request)
  waits for the next UTC day. A changed sink (a fixed policy file) clears
  the wait and the count, so a repaired config is tried at once. A good send ends the run of failures; there is
  at most one good send a day. A manual `dotfiles telemetry send` allows
  10 seconds per request.
- **A failed send names its cause.** The line in `telemetry.log` is
  `send failed (http 000) curl exit 28 (timed out) limit 10s after 4s`: curl's
  own exit code (6 could not resolve host, 7 could not connect, 28 timed out,
  35 TLS handshake failed, 143 killed by the watchdog after the limit), the
  limit of that request, and the seconds into the run. An HTTP answer that is
  not 2xx has no curl exit code: `send failed (http 503)`. The line holds
  numbers only: no payload, key, or URL.
- Every way out of the daily path marks the clock hour in the state file, so
  for the rest of that hour a `dotfiles` run starts no process for the send.
  With `DO_NOT_TRACK`, `CI`, or `DOTFILES_TELEMETRY=0` set, a run never
  starts one.
- **Who starts it.** The LaunchAgent `com.dotfiles.telemetry` (every 15
  minutes and at load; the script sends at most once a day, and tries at
  most once an hour; after failed tries it waits 10 minutes, then an hour, then 6 hours). Also a `dotfiles` run on a
  terminal, as a fully detached child (its own process group, SIGHUP ignored,
  no open terminal), so it lives on when the run ends. A scheduled job never
  starts a send: launchd kills what a job leaves behind when it exits, and
  that could stop a send half way.
- **The LaunchAgent exists only while your answer is yes.** A yes (at the
  question or with `dotfiles telemetry on`) renders its plist and loads it.
  `dotfiles telemetry off` unloads it and removes the plist. `dotfiles apply`
  installs it only when the state file says yes, and removes an installed
  copy otherwise. `dotfiles uninstall` removes it with the other agents. A
  wake never creates a state file or an install id for someone who never
  answered.
- A repeat `dotfiles telemetry on` leaves a loaded job with an unchanged
  plist alone. When a reload is needed and launchd refuses the first load
  (it can, right after an unload), the load is tried once more.
- The apply script for LaunchAgents has the answer (yes or not yes) in its
  change hash. So when the answer changes outside `on` and `off` (a restored
  or hand-edited state file), the next `dotfiles apply` installs or removes
  the agent.
- **A state file that cannot be read.** An old `sudo` run can leave the
  state file root-owned. `dotfiles apply` then reads the answer as "not yes"
  and goes on: it never fails on that file, and the agent stays off. The
  doctor check `chezmoi.telemetry_state_readable` reports a state file that
  another user owns or that you cannot read or write, and prints the fix
  (`sudo chown` and `chmod 600`). It also fails when the state folder itself
  cannot be entered (for example mode 000): the file then looks absent, but
  telemetry can read and write nothing. The fix is `chmod 700` on the folder
  (with `sudo chown` first when another user owns it).
- **Custom state folder.** The job gets `XDG_STATE_HOME` only when that
  variable is set where its plist is rendered (`dotfiles telemetry on` or
  `dotfiles apply`). Set it in the shell that runs them. A background apply
  with no such variable renders the plist without it and looks for the
  answer in `~/.local/state`. The path is XML-escaped in the plist, so a
  folder name with `&` or `<` is safe.
- Each state write takes a short lock, reads the file again, and changes
  only its own fields. The send path never writes the answer. A
  `dotfiles telemetry off` during a send is kept, and the send stops before
  the next request. After 3 seconds another writer can take over the lock.
  Taking over removes the first writer's temporary folder and pending state
  file. The first writer must read again under a new lock or its write fails.
- The key is never an argument of a process: jq gets it through its
  environment and curl on stdin.
- A first send is small. One send takes at most the newest 2,000 events of
  the last 30 days per log, 500 per request. Older events are skipped for
  good.
- The cursor moves only after the endpoint answers 2xx.
- Recording a command costs a few milliseconds and never throws.
- **State**: `~/.local/state/dotfiles/telemetry.json` (install id, answer and
  its day, two log cursors, the install event cursor, the last gains day,
  last send day, last try; mode 600, written with a temp
  file and a rename). A file whose content is not valid means unset, never
  yes, and the cursors start at the end of the logs. When `jq` itself fails,
  the file is left as it is and nothing is sent, so a stored no is never
  lost. Only an answer or a question creates the file; `status` and the
  hourly wake never do. A log that was cut moves the
  cursor to its end, not to zero. With an org policy the file also keeps the
  sink fingerprint (`sink`) and the error log cursors (`err_cursors`); see
  [Org log sink](#org-log-sink). Delete the file to reset.

## Scheduled agent jobs

These jobs start an agent on a timer. They are set in the Orca app, not in
this repo.

| Job | State | Why |
|---|---|---|
| Orca bot "Look around" (read-only, every 4 hours) | **Off** since 15 December 2026 | Its sandbox refused the Orca CLI, and no one can confirm a call in a scheduled run. It needs more than one new permission, so it stays off. |

To check that it stays off, run the command below. The newest start must not
be after 15 December 2026.

```sh
sqlite3 -readonly "file:$HOME/.agentsview/sessions.db?mode=ro" \
  "select count(*), max(started_at) from sessions where agent='claude' and (session_name='Look around' or first_message like 'Look around:%')"
```

## Mac workload snapshots

`dotfiles-mac-dashboard json` and the Mac viewer's `/data` endpoint use the
same snapshot. Netdata charts keep their `labels` and `rows`. On macOS, a
failed chart can add a current reading under `native`, with a `source` field
on each reading. Load uses `os.getloadavg` (`oslo`). CPU uses the second,
one-second `iostat` sample. `vm_stat` gives memory page counts converted to
bytes, `sysctl vm.swapusage` gives swap used in bytes, and `df /` gives bytes
available to the root filesystem. The memory fields name page categories.
Free pages alone do not measure all available RAM.

When a Netdata chart is missing, its viewer card can show a current macOS
reading with the source and unit. The viewer shows CPU busy as a percent,
free memory pages and swap used in byte units, and free space on `/` in
byte units. These cards have no history plot. If the reading is missing,
the card stays out of the layout. A recovered Netdata chart takes over on
the next refresh.

Each native command can run for up to three seconds. The commands can run
in parallel and only run for failed charts. A failed chart stays absent and
its error stays in `errors`. If a native command also fails, `errors` names
that source and the reading stays absent. Disk I/O history has no fallback.
Top program and queue readings have their own probes. `check` reports
viewer health separately from snapshot coverage.

The existing Netdata request also reads the last database sample time and
the last complete bucket time. A chart is stale if its last database sample
is older than 30 seconds or three collection intervals, whichever is longer.
The complete bucket can be one bucket interval older to account for query
alignment. A stale chart stays absent and reports `StaleChartError`. Native
readings can still appear. A future timestamp beyond one collection interval
for the database sample or one aligned bucket for the chart also fails.
Disk I/O is unknown when its chart is old or lacks either direction.

### Background services

Open **Background services** on the Mac workload page or run
`dotfiles-mac-dashboard json --background-services`. The page reads the
same snapshot as the command and groups jobs by project, with exceptions
first. Reload the page for a new service snapshot. The five-second workload
updates use their own endpoint.

The service view checks the user's LaunchAgents directory for known plist
names, reads `launchctl list` for the current login's loaded jobs and running
state, and uses `launchctl print-disabled` for GUI-domain overrides. A
disabled job can still be running. A missing override in a readable list
means there is no explicit disable override. A failed or unrecognized probe
yields **Unknown**. Use the command within the Mac's GUI login for comparable
launchd evidence. The view covers the known user jobs and retired labels in
the catalog. System domains and arbitrary jobs are outside that scope.

Approved mode reflects readable settings. It stays **Unknown** for jobs
whose prerequisites or consent are held elsewhere. An idle job may have a
launchd exit status without an associated timestamp. On an owner Mac, the
weekly row uses the [work-session receipt](what-gets-changed.md#work-session-maintenance)
for the last attempt, last success and next eligible time. A receipt records
an attempt or result. Live process state for that pass is **Unknown**.
The page and CLI use the absolute `XDG_STATE_HOME` recorded by
`dotfiles apply`, or `~/.local/state` by default. Use the same folder for
work-session maintenance. Apply again when you move the state folder.

The page and command use local read-only evidence. They omit plist contents,
PIDs, arguments, unknown labels, and maintenance report text. Reversal is
reference text. Both views read the config recorded in the installed
dashboard definition. `dotfiles apply --config PATH` uses that file for
apply and automatic LaunchAgent repair. Repair renders from the verified
applied checkout, even when the selected config names another source directory.
They read YAML, JSON, or TOML data directly, so a refresh never runs chezmoi
hooks. Enterprise profiles leave the details off. A missing, invalid, or
unreadable binding leaves the details unknown. Both cases skip launchd
queries.

If launchd disables an installed Mac dashboard, apply can update its saved
definition while leaving the running process alone. After you re-enable the
job, the next apply loads the new definition. If that load fails, a later
apply retries it.

## Session sync delays

For the plan, run `dotfiles-mac-dashboard session-counts` every 30 minutes.
It returns two numbers for non-deleted sessions started in the past 24 hours.
`sessions` includes child and automated sessions. `abandoned` counts the
viewer’s outcome label, which can be wrong. Neither number includes session
text. A sync in progress can leave both numbers behind until it commits.

The reader uses one read-only SQLite query on the active WAL database.
It makes no copy. It honors `AGENTSVIEW_DATA_DIR`. To select another
active database, give its filename as the last argument. Both `-wal` and
`-shm` must already exist. A standalone backup does not meet this condition.

The parent stops the reader after three seconds, including file checks,
open, query and close. A timeout, missing sidecar, open failure or incompatible
schema means unknown. The command exits 1 with empty stdout and only
`session counts unavailable` on stderr. Keep running
`dotfiles-mac-dashboard check` separately to measure actual page health.

### Session snapshot triage

If a small AgentsView metadata page still times out, run
`dotfiles-mac-dashboard session-triage`. This uses the same read-only WAL
snapshot and three-second reader timeout as `session-counts`. It needs the
AgentsView 0.52 recency index and reads up to 100 rows with activity in the
past two hours. It includes committed child, automated and one-shot sessions.
It can miss work that has yet to sync, older quiet sessions, and rows beyond
the cap. `truncated` signals that the cap excluded more matching rows.

When triage needs a day of history, use `dotfiles-mac-dashboard session-triage
--day`. The same deadline applies. One indexed query reads up to 2,048
committed rows, ordered by last activity and then session ID for ties. The
result gives millisecond UTC timestamps for the samples and `window.start`
and `window.end` of the rolling 24-hour
activity window. `truncated: true` means the oldest matches were omitted.
A complete page of committed matches still has `status: partial` because
sync can lag and sessions without usable activity timestamps are excluded.
An unavailable day snapshot has `window: null`.

The result has `status: partial` and `freshness: recent` when the newest
returned activity is less than 15 minutes old. `stale` means the newest row
is older. `empty` means no rows matched the window. A failed or incompatible
snapshot exits 1 with `status: unavailable` and `freshness: unknown`.

Only metadata leaves the reader. `stalled_candidate` means the archive
recorded a pending tool call and at least 15 minutes without activity in
the two-hour mode, or at least three hours in day mode.
Compare with live Orca state and time before drawing a conclusion. For an
exact worktree hint, compute the lowercase SHA-256 hex digest of the
normalized absolute worktree path, using UTF-8 and no trailing newline.
Compare it with `worktree_ref` locally. An Orca `worktreeId` ending in
`::/absolute/path` provides the path after `::`. A matching worktree can have
several sessions. A missing digest or unmatched row leaves the association
unknown. Keep the metadata and digests local.

### Measure persistence privately

1. On a complete normal day, use the [daily sync measurement](../skills/mac-dashboards/SKILL.md#agent-sessions).
   Count stats replies in ten tries spaced 30 minutes apart. If the maximum
   stays at or above 60 seconds, investigate before changing the scheduler.
2. Use SQLite backup to make a consistent copy in a private directory with
   sufficient space. A plain copy of an open database can omit committed WAL
   pages. Keep the live database, transcripts and installed version unchanged.
3. On the isolated copy, use this read-only comparison to bound the cost of
   finding the largest session’s messages. Record just counts and elapsed
   times. Run the two counts twice to separate cold reads from warm reads.

   ```sql
   .timer on
   SELECT count(*) FROM sessions WHERE deleted_at IS NULL;
   EXPLAIN QUERY PLAN SELECT count(*) FROM messages WHERE session_id =
     (SELECT id FROM sessions ORDER BY message_count DESC LIMIT 1);
   SELECT count(*) FROM messages WHERE session_id =
     (SELECT id FROM sessions ORDER BY message_count DESC LIMIT 1);
   ```

4. A slow count alone cannot establish a write bottleneck. Replay a changed
   session in an isolated test profile with a disposable database copy.
   Collect SQLite profile durations by statement type and table only. Never
   log bound values or expanded SQL. Compare the sum for each table with
   persistence time. Report the leading operation and its share, or mark
   the cause unknown if the replay does not reproduce the delay.

### Upstream draft for owner approval

> **Long persistence phase blocks stats in agentsview 0.52.0 on macOS**
>
> During a sync of 33 changed files, the sync took 39 minutes 59 seconds,
> mostly in persistence. The stats endpoint did not respond in 25 seconds.
> The CLI returned exit 69. Changing the job from Background to Standard
> restored 10 of 10 stats replies, but the longest of 39 syncs still took
> 584 seconds. Seven exceeded 60 seconds. The database was about 11 GB.
> Repeated full reads after subagent title changes may be relevant.
> Can the sync expose per-table write timings without session content?
> Can a stats reader keep serving the last committed snapshot during writes?

Keep this draft local to the project until the owner approves the exact
upstream text. See [#1578](https://github.com/fyodoriv/dotfiles/issues/1578).

## Session history retention

**Rule**: a Claude Code transcript (`*.jsonl` under `~/.claude/projects`) that
did not change for N days moves into a zstd pack under
`~/.local/share/dotfiles/agent-history`, only when agentsview holds that session
at the same size. The session stays searchable in agentsview. Every other file
stays.

A pack is many transcripts joined into one stream (about 1 GB before
compression), because sessions repeat each other's text. On real sessions a
joined stream kept about 11% of the size, one gzip copy per file 34% to 43%.

```sh
agent-history                       # dry run: counts, sizes, expected total
agent-history --days 7              # try another age (default 14, at least 7)
agent-history --days 7 --apply      # pack, verify each pack, remove the originals
agent-history --restore <session>   # put one session back
du -sh ~/.claude/projects ~/.agentsview ~/.local/share/dotfiles/agent-history  # monthly
```

- **Weekly packing** uses a separate LaunchAgent because the owner requested
  a weekly run to replace the six-hour scratch trigger.
  It checks daily at 04:30 local time and packs once per owner week after
  the first complete snapshot. The success marker prevents later nightly
  snapshots from triggering another pack that week. For example, a Mac in
  Tokyo can retry on Monday after Sunday's snapshot in Toronto.
  The named launcher runs at nice 15 with low-priority
  I/O. The six-hour scratch job does no packing. The log contains counts,
  sizes and a fixed skip reason. The job makes the snapshot itself: when
  this week's snapshot is missing or old, it runs `owner-time snapshot
  --prompts` from agentbrew's checkout (`revamp/bin/owner-time`), else from `PATH`, for at
  most 30 minutes. A failed or missing command packs nothing and the line
  names the failed step. It needs no Full Disk Access, because packing moves
  chat files only and `--prompts` saves the prompts without reading macOS app
  usage. An agentbrew without `--prompts` packs nothing: update it.
  A snapshot that is already running is not a missing one: the job waits up
  to 10 minutes for it, then checks the proof again. If it still runs, the
  job starts no second snapshot and exits 2. `agent-history.lock` beside the
  snapshot lock lets one run of the job at a time make that choice.
  If a project scan fails, the job still recovers staged files and packs
  readable chats. It exits 1 without marking the week complete and retries
  the rest the next morning. Missing files and folders are harmless.
  A `history scan incomplete` warning names the affected area (chats, viewer
  data or packs), folder count and error type. Check folder access rights.
  A dry run still reports the available totals.
  The weekly job reports how many closed chats it skipped because they have
  multiple hard links. It leaves all their names in place. The week counts
  as complete when the other eligible chats have been packed successfully.
  A chat that opens after the job listed it can reach a pack. Its original
  stays when it grew or is open, and a later run packs the whole chat.
  On wake, the job takes a shared lock on
  `owner-time.lock` for the run. It requires a `prompts_through` time in
  `owner-time-meta.json` since Sunday midnight in the owner's time zone; the
  app usage mark does not count. Set `agent_history_owner_timezone` to an IANA
  zone if it differs from the Mac's system zone. An empty setting uses the
  system zone even when the shell overrides `TZ`. If the Mac reaches Sunday
  first, packing waits until the owner's Sunday starts. A linked lock, a
  lock that stays busy, an invalid zone or missing, incomplete or old proof means exit 2.
- **Settings** use the same base configuration on personal and work Macs.
  Owner Macs default to seven days. Other Macs default to off. Explicit
  settings take precedence. Set `dotfiles config set agent_history_days 0`
  to disable the job or select 7–365 days to enable it. Existing values below
  seven stay off. The next configuration deployment removes a disabled job.
  Old templates wrote zero even without a choice. On an owner Mac with
  that legacy value, the next init asks once about weekly packing. The
  default answer enables seven days. Answer no or set zero with the config
  command before unattended init to keep it off. Both record
  `agent_history_configured` so later upgrades keep the choice.
- **Safety** requires a running viewer and its readable WAL index. If either
  is missing, the job exits 2 without touching history. It checks open files
  before packing and again before removal. Manual apply does this too.
  Both move originals into private `.agent-history-stage-*` directories
  beside the chats after pack verification. They check device, inode, size,
  timestamps, open handles and bytes there. Changed or open files go back.
  The next apply recovers interrupted moves. If a new chat took the old
  name, the staged copy stays in a private `.agent-history-conflict-*`
  folder beside the chat. Recovery reports the count once and continues
  packing unrelated chats. Compare the two versions before removing either.
  If both names point to the same file, recovery removes only the staging
  name. A final open-handle check follows readback before each deletion.
  A successful run, even with zero eligible chats, updates the archive’s
  `.last-weekly-success` marker. Linked markers fail the check. After two missed Sundays, the workflow
  doctor warns under `disk.agent_history`. Until the first success it uses
  the installed plist time.
- **Restore** (needed to resume an old session): the session ID is the file
  name without `.jsonl`. Its subagent files come back too, each from the newest
  pack that has it, with its file mode. A file that is already there is never
  overwritten: one with that content is skipped, so a restore that stopped can
  be run again; other content stops the whole restore. When an older packed copy
  holds content that the newest (the latest pack) does not, it comes back
  beside it as `<session>.jsonl.older-<hash>`. A pack with a damaged or missing
  index makes the command exit 1, because the copy it restored can be old.
  `--apply` clears a pack that a killed run did not finish.
- **Dry run**: it sends about 2 GB of old transcripts through `zstd` to measure
  the copies. It keeps nothing and prints no file name or text.
- **Needs `zstd`** (in both Brewfiles). Without it nothing changes.
- **Manual runs** can use a closed viewer index. Without a readable index
  nothing moves and the command exits 2.
- **Claude Code's own cleanup** can delete a transcript after
  `cleanupPeriodDays` (30 by default), so keep N below it.
- **The agentsview database is the larger part**: the rule never shrinks it,
  because it keeps the text of every session. `agentsview session prune` does
  shrink it, but it deletes the history, so dotfiles never runs it.

## Performance gate

`make perf-gate` (also a step of `make check`) stops a PR that makes a tracked
command slower. `scripts/perf-gate.sh` times each command in
`config/perf-budget.tsv` in two trees in the same run: your working tree and a
checkout of the merge-base with the default branch. It needs no stored
baseline, so it works the same on every machine.

When the working tree has ignored executable links in `bin/`, the gate puts
the same absolute external links in a disposable base clone. It keeps its
shared base cache clean. It rejects unsupported files, relative links, links
into the working tree, conflicting base paths and links that change during a
run. It checks executable content before and after timing; this detects a
persistent change, not every possible change to an external dependency.

- **Fails when** two rules agree that a command is slower, or when it is
  above its ceiling in the budget file. Rule 1: the fastest run in your tree
  is more than 10% and more than 3 ms slower than the fastest run at the
  base. Rule 2: the median of the paired differences (your tree minus the
  base, pass by pass) is over the same limit. Load noise moves one rule; a
  real slowdown moves both. When only rule 1 fires, the gate passes and
  prints `load noise, not a slowdown`.
- **Ceiling at the base**: when the command is over its ceiling at the base
  too, your tree did not cause it. The verdict is `over-ceiling-at-base`, the
  gate prints a note, and it does not fail. The 10% rule still applies to
  that command. An allow line does not lift the ceiling: a command that is
  slower by both rules and over its ceiling fails, with or without an allow
  line. A limit of this verdict: on a machine where the base is always over
  the ceiling, the ceiling does not stop drift under 10% per PR. Lower the
  load, or set a ceiling that fits the machine.
- **How it times**: 2 warmups, then 15 runs per tree, base and head in turn,
  with an empty environment and a scratch HOME. A command that looks slower
  by both rules is timed again, up to two more rounds.
- **Skips** when the diff touches no runtime path: `perf gate: skipped (no
  runtime change)`. The path list is the `PERF_GATE_PATH` lines of the budget
  file at the base and in your tree together, so a PR cannot shrink its own
  scope. `scripts/perf-gate.sh --force` times anyway.
- **Exit codes**: `scripts/perf-gate.sh` exits 0 on a pass or a skip, 1 on a
  slowdown (or a stale allow line), and 2 on a setup error. `make perf-gate`
  and `make check` exit 2 for every failure: that is make's own code for a
  failed step. So a caller of `make` reads "non-zero", and reads the printed
  lines for the reason.
- **Setup errors exit 2, never pass**: no base commit (run `git fetch origin`,
  or set `PERF_GATE_BASE=<ref>`; `PERF_GATE_NO_BASE=1` checks the ceilings
  only), a command that fails in your tree or in the base checkout, a git
  failure, a budget file with no path line or no command, an allow line that
  names no command, a bad `PERF_GATE_RUNS`, an unknown argument, no perl, a
  cache folder that is not an absolute path or cannot be written, a folder
  at the base checkout path that the gate did not build. The gate
  prints the base ref and the date of its last commit, so a stale ref shows.
- **A change to the gate itself**: a PR that changes `scripts/perf-gate.sh`,
  `scripts/perf-gate.pl`, or `tests/perf-gate.bats` changes its own judge.
  The gate prints a warning and exits 2 unless the budget file has a new line
  `PERF_GATE_ALLOW=perf-gate:<reason>`. Review such a PR by hand.
- **Allow lines**: an allow line counts when the base budget file does not
  have the same line (same name and same reason); a line that the base has
  unchanged is stale. On a stale line the gate stops before any timing, exits
  1, and prints `remove this line from config/perf-budget.tsv: <line>`. A PR
  that needs the allow again writes the line with its own reason.
- **Queue**: timing runs through `heavy-run --exclusive` and prints a line
  while it waits for the slot. Inside a heavy-run slot (`heavy-run make
  check`) it runs directly.
- **On a failure**: make the command faster. If the cost is intended, raise
  the ceiling and give the reason in the PR. A step above 10% in one PR also
  needs a `PERF_GATE_ALLOW=<name>:<reason>` line in the budget file; the next
  PR removes it or gives its own reason.
- **Setting a ceiling**: hosted macOS runners vary about 2x from run to run
  for the same tree (`hook-block-dangerous-git-repo-query`: 46-104 ms over
  20 runs). Set a ceiling from the base timings of many CI runs
  (`gh run view <id> --log | rg ' base '`), with room above the slowest one,
  never from one run. A ceiling at the CI median fails unrelated PRs (#976).
- **New hot-path command**: add its row to the budget file in the same PR.
  A new name whose file the base commit does not have gets the ceiling check
  only. A name that the base budget file has is never new: the base runs its
  own row, so a PR cannot avoid the comparison by pointing the row at another
  file or a wrapper. A row removed from the budget file fails the gate unless
  an allow line names it.
- **Machine output**: `scripts/perf-gate.sh --json` prints `base_min`,
  `head_min`, `ratio`, `paired_delta_ms`, `verdict`, and
  `over_ceiling_at_base` per command, and `estimator`, `problems`, and the
  `over_ceiling_at_base` count at the top. A stale allow line gives
  `{"skipped":false,"ok":false,"problems":[…]}` and exit 1.
- **Base checkouts**: detached worktrees under
  `~/.cache/dotfiles/perf-gate.noindex/<commit>`; the newest two are kept.
  Before each use the gate checks that a checkout is at its commit and has no
  changed, new, or ignored file; if not, it builds the checkout again. It
  builds and removes checkouts under a lock, and removes only its own: a
  folder with the marker `<commit>.ready` next to it. It unlinks a symlink
  without following it. A checkout from before the marker existed has none:
  the prune removes it when it is over 7 days old and git lists it as a
  worktree of this repo, detached at the commit in its name, with a clean
  tree. Any other unmarked folder stays (a worktree on a branch, at another
  commit, or with a changed file can hold your work), and the gate prints a note
  with its path.
- **Field numbers**: the gate measures one machine before a merge. Numbers
  from real installs go to the telemetry dashboard. That dashboard is private
  to the maintainer.

## Health check

`dotfiles doctor` is the health check. It runs every module's checks and
prints one line per check. Every failing line ends with its fix:

```text
  ✗ pull.rebase = true — fix: dotfiles doctor --fix --module git
  ✗ /Users/you/.gitconfig → dotfiles (not managed) — fix: chezmoi apply '/Users/you/.gitconfig'
  ✗ git user.name is set — fix: no auto-fix; follow docs/module-reference.md (git)
```

- `dotfiles doctor --fix` applies every automatic fix; `--module NAME` limits
  the run; `--json` gives each check's status and fix command for scripts.
- If `chezmoi doctor` exits with an error before returning check results,
  `dotfiles doctor` fails the `chezmoi.doctor` check even in quiet mode.
  Run `chezmoi doctor` directly to see its error.
- The install ends with it (README quick start), so a new Mac starts with a
  health report.
- `tests/errors-log.bats` fails when a `fail` line in `bin/dotfiles-doctor`
  has no fix.
- Each check has a time limit of 60 seconds. Change it with
  `DOTFILES_CHECK_TIMEOUT` (seconds; `0` turns it off). A check that runs
  longer says `timed out`, and `--fix` does not repair it. Checks in company
  plugins run in their own process and have no limit from this setting.
- The end of the output names every failing check ID (`Failing checks: …`).
