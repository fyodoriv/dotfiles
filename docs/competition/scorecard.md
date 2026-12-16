# Competitive scorecard

This scorecard is the main metric for dotfiles. It answers one question: on a
shared workload, does dotfiles beat the best other dotfile manager?

Run it with one command:

```bash
scripts/benchmark-run.sh          # table
scripts/benchmark-run.sh --json   # one JSON scorecard
```

The JSON has `dotfiles`, `competitors`, `blocked`, `north_star`,
`generatedAt`, `host`, and `workload`. `north_star.metrics_beaten` counts the
metrics where dotfiles beats the best competitor that ran.

## Goal, questions, metrics (GQM)

Goal: a new or drifted machine gets to the correct state with the least time
and the fewest human steps. The metric set follows Goal-Question-Metric
(Basili, Caldiera, Rombach 1994). The metrics are outcomes, not activity
counts (Forsgren, Humble, Kim 2018, *Accelerate*).

Goal and pivot were set from the 2026-10-16 results. The "now" values are
from the 2026-11-16 run below. A metric with no measured
value prints `(stub)` in `dotfiles metrics --table`; it never counts as 0.

| Question | Metric | Better | Goal | Pivot | Command |
|---|---|---|---|---|---|
| How fast does a fresh home get the files? | `cold_apply_ms` | lower | ≤ chezmoi (2326 on 2026-10-16) by 2027-04-30 (now 2142 vs 2262, met 2026-11-16) | > 1.5 × chezmoi | `jq '.dotfiles.metrics.cold_apply_ms \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |
| How much does a no-change re-apply cost? | `noop_reapply_ms` | lower | ≤ chezmoi + 5 ms by 2027-04-30 (now 70 vs 38, 2026-11-16) | > chezmoi + 50 ms | `jq '.dotfiles.metrics.noop_reapply_ms \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |
| How fast does the tool report a hand edit? | `drift_detect_ms` (null when the tool misses the edit) | lower | ≤ chezmoi + 5 ms (now 46 vs 30, 2026-11-16) | > chezmoi + 50 ms, or null | `jq '.dotfiles.metrics.drift_detect_ms \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |
| Does the tool see the hand edit at all? | `drift_detected` | true | true | false | `jq '.dotfiles.metrics.drift_detected \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |
| Do two fresh homes get identical files? | `reproducibility_pct` | higher | 100 | < 100 | `jq '.dotfiles.metrics.reproducibility_pct \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |
| How many commands does a person type on a fresh Mac? | `manual_bootstrap_steps` | lower | 1 by 2027-01-31 (now 1, met 2026-10-16) | ≥ 3 on 2027-01-31 | `jq '.dotfiles.metrics.manual_bootstrap_steps \| if . == null then error("no value") else . end' ~/.local/state/dotfiles/scorecard.json` |

The north star (metrics where dotfiles beats the best competitor) has goal
≥ 2 of 5 by 2027-04-30 and pivot 0 of 5 on that date; a missed pivot triggers
the kill criteria in [VISION.md](../../VISION.md#kill-criteria). A full run
saves its JSON to `~/.local/state/dotfiles/scorecard.json` (`BENCH_SAVE`), and
[docs/metrics.md](../metrics.md) reads it from there.

Times are the median of `BENCH_REPS` runs (default 3). Each run uses a new
temporary HOME.

## Workload

- `BENCH_FILES` plain config files (default 120), 24 lines each.
- 12 directories with one nested level, deployed under `~/.bench`.
- The drift event replaces one deployed file with a hand-edited regular file.
- Every tool runs in an isolated temporary HOME with isolated XDG dirs and no
  global git config. The real HOME is never a deploy target.

Templates, secrets, and macOS settings are not in the shared workload. Only
some tools support them, so they cannot be compared on equal terms.

## Competitor corpus

| Tool | Version | How the script gets it | Deploy mode | Drift check used |
|---|---|---|---|---|
| dotfiles | this repo | `bin/dotfiles apply --no-fix` and `dotfiles diff` | copy | `chezmoi diff` |
| chezmoi | installed | `chezmoi` on PATH | copy | `chezmoi status` |
| GNU Stow | installed | `stow` on PATH, `--no-folding` | symlink | `stow --no` dry run reports a conflict |
| yadm | 3.3.0 | pinned script, SHA-256 checked, cached | copy (git work tree) | `yadm status` |
| dotbot | 1.21.0 | `uv` venv in the cache | symlink | a re-run refuses to overwrite and exits non-zero |
| home-manager | — | needs nix | symlink | blocked |

The cache is `~/.cache/dotfiles-benchmark` (`BENCH_CACHE_DIR`). Nothing is
installed system-wide. With `BENCH_NO_FETCH=1`, a missing tool is blocked.

A tool that cannot run is listed in `blocked` with a reason. Its measured
metrics stay `null`. Only the doc-sourced step count is kept.

### Manual bootstrap steps (sources)

Count of commands on a fresh Mac that already has Homebrew and git. The dotfiles count is measured from the README quick start by `scripts/benchmark-run.sh`; the competitor counts come from their own docs (cited below) and are set in the script.

| Tool | Steps | Commands | Source |
|---|---|---|---|
| dotfiles | 1 (measured) | the README quick-start line: clone if missing, `bin/dotfiles-install run --yes` (installs git, jq, and chezmoi with Homebrew when missing), `dotfiles-doctor` | [README quick start](../../README.md); `scripts/benchmark-run.sh` counts the command lines of its first code block |
| chezmoi | 1 | `sh -c "$(curl -fsLS get.chezmoi.io)" -- init --apply <user>` | <https://www.chezmoi.io/quick-start/> |
| GNU Stow | 3 | `brew install stow`, `git clone`, `stow <packages>` | <https://www.gnu.org/software/stow/manual/stow.html> |
| yadm | 2 | `brew install yadm`, `yadm clone <url>` | <https://yadm.io/docs/getting_started> |
| dotbot | 2 | `git clone --recursive`, `./install` | <https://github.com/anishathalye/dotbot#getting-started> |
| home-manager | 5 | nix installer, `nix-channel --add`, `nix-channel --update`, `nix-shell '<home-manager>' -A install`, `home-manager switch` | <https://nix-community.github.io/home-manager/#sec-install-standalone> |

## Latest results

Host: Darwin-arm64. Workload: 120 files, 3 runs, median. Date: 2026-11-16.

| Tool | Status | Cold apply (ms) | No-op re-apply (ms) | Drift detect (ms) | Reproducible (%) | Manual steps |
|---|---|---|---|---|---|---|
| dotfiles | ok | 2142 | 70 | 46 | 100 | 1 |
| chezmoi | ok | 2262 | 38 | 30 | 100 | 1 |
| GNU Stow | ok | 54 | 51 | 50 | 100 | 3 |
| yadm | ok | 3732 | 396 | 392 | 100 | 2 |
| dotbot | ok | 73 | 60 | 61 | 100 | 2 |
| home-manager | blocked | — | — | — | — | 5 |

Blocked: home-manager. Nix is not installed. Installing it needs admin rights
and a new APFS volume, which is outside the benchmark budget.

North star: dotfiles beats the best competitor on **0 of 5** metrics. It
ties chezmoi on manual steps (1 each). Its cold apply is now faster than
chezmoi's (2142 vs 2262 ms), but the symlink tools stay far ahead (54 ms).

## Where dotfiles is behind

- **Bootstrap steps.** dotfiles now needs 1 command (the README quick-start
  line; 2026-10-16), the same as chezmoi. A tie does not count as a win.
- **Cold apply.** Copy-mode tools (dotfiles, chezmoi, yadm) are about 30–70 times
  slower than symlink tools (stow, dotbot) on a fresh home. dotfiles uses
  chezmoi, so it shares chezmoi's cost.
- **Wrapper overhead.** A no-change `dotfiles apply` takes 70 ms against
  38 ms for plain chezmoi (lock handling and the wrapper start; 2026-11-16).
  Drift checks add about 16 ms.
- **What the workload does not show.** dotfiles adds doctor health checks,
  self-repair, macOS settings, and LaunchAgents. Competitors have no
  equivalent, so those are not in the shared metrics. They do not count as a
  win here.

## Rules

- **First-iterations bootstrap.** The first one or two agent iterations in
  this repo run `scripts/benchmark-run.sh` and refresh the results table
  above before other work. A stale baseline is not a valid baseline.
- **Every task names its metric.** Each new `TASKS.md` task states which
  scorecard metric it advances (see the policy comment in `TASKS.md`).
- **No made-up numbers.** A tool that cannot run is blocked with a reason.

## Review by capability

For each [quarterly review](../../VISION.md#kill-criteria), run the same
task with the current tool and its strongest alternative. Record the versions,
results and code each tool would let us delete. Reject a tool that fails a
required check. Among those that pass, prefer the one that leaves less code
to maintain. These comparisons do not change the five benchmark metrics.

| Capability | Tools to review | Required check |
|---|---|---|
| Files | chezmoi | Apply the same files twice, then detect a hand edit with the [shared workload](#workload). |
| Packages | Homebrew | Install the packages in the selected Brewfile and verify that a second run finds none missing. |
| Local models | Ollama and LM Studio | Load the same model on each engine and verify that it answers the same prompt offline. |
| Build queue | `heavy-run` vs pueue | Keep running jobs within the slot limit even after a crash. |
| Updates | topgrade | Simulate a failed update and verify that the last working version still runs. |

Use the [replacement contract](../upstream-consolidation.md#replacement-contract)
for other capabilities and the [fixtures](../upstream-consolidation.md#fixtures)
to reproduce earlier comparisons.
