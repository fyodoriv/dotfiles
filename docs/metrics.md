# Metrics

These are the numbers that say whether dotfiles works for the people who use
it. Each row has a goal, a pivot, and the exact command that measures it.
`dotfiles metrics --table` runs every command in the table below and prints
the current value next to its goal and pivot.

Rules:

- A metric is an outcome that a user creates or feels: runs, rates, time,
  drift. A count of passing tests is a guard, not a metric.
- The goal is where we want to be. The pivot is the value at which we change
  the approach, not only retry. A dated pivot that is missed triggers the
  matching kill criterion in [VISION.md](../VISION.md#kill-criteria).
- Commands run from the repo root with `bash -o pipefail`. Missing data, a
  missing tool, or a source that would answer 0 for something that does not
  exist makes the command fail, and the table prints `(stub)`. It never
  prints a made-up 0.
- Baselines were measured on the owner's Mac on 2026-10-16.

## Metrics

| Metric | Goal | Pivot | Command | Story |
|---|---|---|---|---|
| North star: scorecard metrics where dotfiles beats the best competitor (of 5) | ≥ 2 by 2027-04-30 (baseline 0) | 0 on 2027-04-30 | `jq '.north_star.metrics_beaten \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` (refresh: `scripts/benchmark-run.sh`) | all |
| Interactive shell startup, median of 5 (ms) | < 200 (baseline 80) | ≥ 300 | `for i in 1 2 3 4 5; do /usr/bin/time -p zsh -i -c exit 2>&1 >/dev/null \| awk '/^real/{print int($2*1000)}'; done \| sort -n \| sed -n 3p \| grep .` | US01, US02 |
| Commands a person types on a fresh Mac | 1 by 2027-01-31 (baseline 4; 1 since 2026-10-16) | ≥ 3 on 2027-01-31 | `jq '.dotfiles.metrics.manual_bootstrap_steps \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` | US01 |
| `morning` runs in the last 7 days | ≥ 5 (baseline 6) | < 3 | `jq -s --arg s "$(date -u -v-7d +%FT%TZ)" '[.[] \| select(.task=="morning" and .timestamp>=$s)] \| length' ~/.dotfiles-stats.jsonl` | US02 |
| Managed files that drifted from the source (`chezmoi status` lines) | ≤ 5 by 2027-01-31 (baseline 19) | > 25 | `chezmoi status \| wc -l \| tr -d ' '` | US03 |
| `.overrides` entries that name no known check | 0 (baseline 0) | ≥ 3 | `{ bin/dotfiles-doctor --validate-overrides \|\| true; } \| awk '/^All overrides are valid/ \|\| /^No .overrides file found/{print 0; f=1} /unknown override/{print $1; f=1} END{exit !f}'` | US04 |
| Doctor runs with no failure, last 30 runs (%) | ≥ 95 (baseline 93) | < 80 | `jq -se '[.[] \| select(.task=="doctor" and .fail!=null)] \| .[-30:] \| if length==0 then error("no runs") else (map(select(.fail==0)) \| length) * 100 / length \| floor end' ~/.dotfiles-stats.jsonl` | US05 |
| Private-reference matches on the public branch | 0 (baseline 0) | ≥ 1 (purge history the same day) | `. lib/oss-readiness.sh && oss_readiness_load_private_env dotfiles && oss_readiness_check_private_env >&2 && git rev-parse -q --verify origin/feat/chezmoi >/dev/null && counts=$(oss_readiness_with_pattern "$OSS_READINESS_INTERNAL_PATTERN" git grep -icE -f /dev/fd/3 origin/feat/chezmoi -- . 2>/dev/null \|\| [ "$?" -eq 1 ]) && awk -F: '{s+=$NF} END{print s+0}' <<< "$counts"` | US06 |
| Git helper runs (`pr`, `hotfix`, `review`) in the last 30 days | ≥ 10 by 2027-01-31 (baseline 0; logged since 2026-10-16) | < 2 on 2027-01-31 | `jq -s --arg s "$(date -u -v-30d +%FT%TZ)" '[.[] \| select((.task=="pr" or .task=="hotfix" or .task=="review") and .timestamp>=$s)] \| length' ~/.dotfiles-stats.jsonl` | US07 |
| Minutes saved by automation in the last 30 days | ≥ 90 (baseline 94) | < 30 | `jq -se --arg s "$(date -u -v-30d +%FT%TZ)" '[.[] \| select(.timestamp>=$s) \| .seconds_saved] \| (add // 0) / 60 \| floor' ~/.dotfiles-stats.jsonl` | US08 |
| Local-AI health checks that found an engine, last 2000 log lines (%) | ≥ 80 by 2027-01-31 (baseline 25) | < 50 on 2027-01-31 | `tail -2000 ~/.local/share/dotfiles/logs/local-ai-warmup.log \| awk '/health check start/{n++} /no inference engine reachable/{w++} END{if(n==0) exit 1; print int((n-w)*100/n)}'` | US09 |
| Public forks of dotfiles | ≥ 3 by 2027-06-30 (baseline 0) | 0 on 2027-06-30 | `gh api repos/fyodoriv/dotfiles --jq .forks_count` | US10 |
| Hosted CI time per pull request, median of the last 10 green PR runs (min) | ≤ 15 (baseline 13 on 2026-11-16) | > 30 | `gh run list --repo fyodoriv/dotfiles -w ci.yml -e pull_request -s success -L 10 --json startedAt,updatedAt --jq '[.[] \| ((.updatedAt\|fromdate)-(.startedAt\|fromdate))/60\|floor] \| if length==0 then error("no runs") else sort \| .[length/2\|floor] end'` | contributors |
| Days since the last successful telemetry send | ≤ 1 (baseline 5 on 2026-11-16) | ≥ 2 | `echo $(( ($(date -u +%s) - $(date -u -j -f %F "$(jq -r .last_send ~/.local/state/dotfiles/telemetry.json)" +%s)) / 86400 ))` | contributors |
| Git guard wrong decisions out of 100 labelled commands (not measured yet) | ≤ 1 by 2027-05-31 | > 5 after one round of fixes | `scripts/guard-score.sh` | US06 |

## Guards

Guards must not get worse, but they are not goals:

- Hosted CI passes on every pull request (`ci.yml`: lint, affected Bats, install e2e when needed) and on every push to `feat/chezmoi` (the full suite). Tests run on CI, not locally ([ci-setup.md](ci-setup.md)).
- `bash ~/.claude/skills/new-project/scripts/check-setup.sh . --profile tool` stays at 100%.

## Where the data comes from

| Source | Written by | Read by |
|---|---|---|
| `~/.dotfiles-stats.jsonl` | `lib/stats.sh` `log_run` (one JSON line per automation run) | `dotfiles stats`, `dotfiles doctor --trends`, this table |
| `~/.local/state/dotfiles/scorecard.json` | `scripts/benchmark-run.sh` (full runs only) | this table, [competition/scorecard.md](competition/scorecard.md) |
| `~/.local/state/dotfiles/gate-timings.jsonl` | `scripts/gate-timed.sh` (each `make check` step) | the monthly speed review in `/tooling-checkup` |
| GitHub Actions run history | hosted CI (`ci.yml`) | this table (CI time row) |
| `~/.local/state/dotfiles/load-samples.tsv` | `bin/dotfiles-load-sampler` | `dotfiles metrics` |
| `~/.local/state/dotfiles/errors.jsonl` | `lib/errors-log.sh` (see [observability.md](observability.md#errors)) | `jq`, the monthly audit |
| `~/.local/share/dotfiles/logs/*.log` | each LaunchAgent | this table (local-AI row) |
| `docs/proof/metrics.json` | `scripts/proof.sh` (aggregates `~/.dotfiles-stats.jsonl` per machine under a salted hash label; the salt stays in `~/.local/state/dotfiles/proof-salt`) | the README Proof section, `tests/proof.bats` |
