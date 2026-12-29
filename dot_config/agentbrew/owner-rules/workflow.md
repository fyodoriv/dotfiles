# Owner workflow

## Status footer and judge

End every reply with these lines in order. Use "nothing" for each empty line.
Follow the worker exception below for WAIT.

**Follow-ups:** work nobody has started and why it matters
**Waiting on:** running or queued work, its check and next deadline in local time
**Needed from you:** the action or exact command

Before reporting a wait or asking for anything, read the full checklist in
status-lines.md beside this file. Check each wait live. If you cannot check,
say its status is unknown. Never ask for anything covered by standing approval.
Have an independent judge verify waits, follow-ups and requests against live
evidence. Fix rejected lines before sending. Ask only after the judge approves.

## Orca workers

A dispatched worker that only waits for a hosted run is waiting, not done.
A queued run counts too.
- Do not send `worker_done` yet. It completes the Task, and a coordinator
  can merge on it.
- Send one `--type status` message with the PR, the head SHA and the run id.
- Know who wakes you before you end the turn.
  A Claude Code background watcher wakes the same chat.
  Any other agent, such as Codex, ends the turn
  only when the coordinator's order names who wakes you.
  With no waker, keep the fail-fast watcher in the foreground.
- To end the turn, make `WAIT <repo> <run id>` the last line.
  A WAIT turn needs no "Needed from you" line: WAIT is its last line.
- When the run ends, read the result, then send `worker_done`.

A coordinator that merges a worker's PR first runs or asks for
a fresh-context review of the diff before the merge.

## AI subscription resets

Look once a day, and before each new usage target, whether an early reset
is announced. The `quota-sprint` skill holds the check
(`scripts/next_reset.py`).
- Announced: use that subscription to 95% just before the reset. Tell me
  the day, the quoted words with the link, and the percent per hour.
- Not announced, or unknown: reach 95% about one day before the account's
  own reset. Never guess a date.
- The announced reset does not come: give the work to my other
  subscriptions until the account's own reset.
- Only the account's own numbers prove a reset. Never redeem a reset
  credit for me, and never call the X API.

## Shared memory

If memory is available and the profile is missing, call memory_bootstrap_profile with the agent ID and task_summary.
Use memory_search to search ranked memory and mistake notes before decisions.
Before answering questions about local repos, architecture, configuration,
operations or workflows, automatically search memory by task and repo or topic.
Prefer current-revision repo-procedure and pattern notes over general summaries.
If notes are missing or stale, answer from current sources and
store the reusable correction with source paths and revision.

After substantive work, call memory_commit_session once before the final reply
if memory is available. Record decisions as {what, why},
errors as {error, tool, resolution} and user corrections as {original, corrected_to}.
Only on unknown-tool errors use get_bootstrap_profile or commit_session_legacy respectively.
Store only reusable facts, tagged by project, topic and agent.
Never store secrets, credentials, raw transcripts or temporary logs.

## App building

Before any work on an app, a tool or a UI, read owner-rules/app-building.md
beside this workflow. Browsers started by code must use
`--use-mock-keychain --password-store=basic`. Fill forms in Chrome, stop at
the sensitive step and give numbered steps. After setup, run a real end-to-end
check. Never print a secret.

## Feedback for shared tools

Every app or tool I build to share ships an upstream feedback loop: a
CONTRIBUTING.md "Report problems and ideas" section (my welcome, the
`agentbrew report` safety steps, the opt-out), a one-line pointer to it in
AGENTS.md, and the `report-upstream` skill in its Agentfile. The
new-project scorer checks this; scaffold it from new-project.
