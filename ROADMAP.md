# Roadmap

> Capability tracker for dotfiles. See [`VISION.md`](VISION.md) for the strategic frame, [`docs/user-stories/`](docs/user-stories/) for per-capability acceptance criteria, and [GitHub issues](https://github.com/fyodoriv/dotfiles/issues?q=is%3Aissue+is%3Aopen+label%3Atasks.md) for active work.

This file is the root-level milestone summary the `load-project-context` rule expects. Calendar-driven sweeps and quarterly reviews are tracked separately — see the agentbrew-managed shared rules under `~/.config/agentbrew/shared-rules.md`.

## Capability tracker (per user story)

The 10 numbered user stories under [`docs/user-stories/`](docs/user-stories/) are the contract. Status at 2026-05-23:

| US | Capability | Status |
|---|---|---|
| 01 | Fully configured Mac from clean image | ✅ Stable |
| 02 | Start day ready to code | ✅ Stable |
| 03 | Add and maintain config (chezmoi flow, doctor checks) | ✅ Stable |
| 04 | Switch profiles and customize (per-host / per-context layers) | ✅ Stable |
| 05 | Config heals itself (`dotfiles doctor --fix`) | ✅ Stable |
| 06 | Stay safe from damage (no-leak contract, multi-agent git safety) | ✅ Stable — three nested guards |
| 07 | Git workflow helpers | ✅ Stable |
| 08 | Time saved by automation | ✅ Stable — `bin/dotfiles-stats` |
| 09 | Run local models fast (Ollama + qwen3-coder) | 🟡 In progress — watching Ollama PRs #8134, #15980 (speculative decoding for qwen3-coder) |
| 10 | Fork for your company | ✅ Stable — signed, pinned company plugins ([docs/plugins.md](docs/plugins.md)); v1 overlay until the next major |

## Infrastructure tracker

| Capability | Status | Where |
|---|---|---|
| chezmoi-based source-to-target sync | ✅ Stable | `.chezmoi*`, `home/*`, `dot_*` |
| Shell startup < 200ms | ✅ Stable | tracked by `modules/shell-startup/doctor.sh`; regression = P1 |
| bats test suite, cached | ✅ Stable | `make test` (cached, git-aware), `make test-all` (full) |
| `dotfiles-doctor` self-healing audit | ✅ Stable | Modules under `modules/<name>/doctor.sh` |
| Single canonical repo on github.com with pre-push privacy gate | ✅ Stable | `github.com/fyodoriv/dotfiles` on `feat/chezmoi`; `git-hooks/pre-push` |
| `Agentfile.yaml` ↔ agentbrew sync | ✅ Stable | `.chezmoiscripts/run_after_agentbrew-sync.sh` |
| Global git hooks (secret scan + commit-msg) | ✅ Stable | `git-hooks/pre-commit`, `git-hooks/commit-msg`, `git-hooks/pre-push` |
| Company plugin contract (#145) | ✅ Stable | Replaced the `EXTRA_*` overlay hooks (removed; see docs/plugins.md) |
| Endpoint-policy compliance for python venvs | ✅ Stable | `modules/security/doctor.sh` flags `Python.framework` paths |
| Adoption checklist for fresh contributors | ✅ Stable | [`docs/adoption-checklist.md`](docs/adoption-checklist.md) |
| Team onboarding flow | ✅ Stable | [`docs/team-onboarding.md`](docs/team-onboarding.md) |

## Active focus

The repo is feature-stable for the documented user stories. Current operating mode is **hardening + drift detection**:

1. **Doctor-check coverage on recurring issues.** Every manually-fixed drift becomes a `modules/<name>/doctor.sh` check. The bar is "you should never fix the same thing twice." Tracked in [GitHub issues](https://github.com/fyodoriv/dotfiles/issues?q=is%3Aissue+is%3Aopen+label%3Atasks.md) (P2 unless the drift is user-visible regularly, then P1).
2. **Local-LLM watch list.** [`docs/local-ai-roadmap.md`](docs/local-ai-roadmap.md) tracks upstream Ollama PRs that would unlock qwen3-coder MLX support and structured tool-call decoding. Reviewed monthly.

## Road to June 2027

Scored safety limits for coding agents ([VISION.md](VISION.md#strategy-the-floor-first-then-scored-agent-limits), [#1455](https://github.com/fyodoriv/dotfiles/issues/1455)). The blocking floor rows come first.

| By | Number | What a visitor can see or run |
|---|---|---|
| 2027-05-15 | The owner has labelled the set of 100 | `scripts/guard-score.sh` on a small public example set |
| 2027-05-31 | Baseline and result: wrong decisions of 100 | The counts in `docs/agent-hooks.md`; missed commands only after their fix |
| 2027-06-30 | At most 1 wrong of 100 | The labelled set, and the score on every change to the guard |

## Out-of-scope (won't do)

Per [`VISION.md` § "Non-goals"](VISION.md#non-goals):
- Linux / non-macOS support (forks' problem)
- Other shell ecosystems (fish, nu)
- AI features of its own
- Becoming a secrets manager (defer to 1Password / age)
- Hosting org-internal tooling (overlay repos like `dotfiles-<org>/` do that)

## Decision log

Each entry below that shapes the repo has a full record in [docs/decisions/](docs/decisions/README.md).

- **2026-05-13 — Canonical branch is `feat/chezmoi`**. Legacy `main` preserved for history; do not push to it. Rationale + future move-to-`main` plan in [`docs/architecture.md` § "Canonical branch"](docs/architecture.md#canonical-branch-featchezmoi).
- **2026-05-21 — Standing approval for tasksmd.** The `tasksmd/tasks.md` repo gets standing push + merge approval per the global agentbrew rule (see `~/.config/devin/AGENTS.md` § "Standing approvals").
- **2026-05-23 — Canonical doc structure adopted.** The `load-project-context` rule lands, and VISION/ARCHITECTURE/ROADMAP live at repo roots.
- **2026-09-29 — Single canonical home.** `github.com/fyodoriv/dotfiles` is the canonical home, on `feat/chezmoi`. The pre-push hook blocks private emails and private-pattern matches before they reach github.com.

## Where work happens

| Surface | Authoritative file | Cadence |
|---|---|---|
| Open tasks | [GitHub issues, label `tasks.md`](https://github.com/fyodoriv/dotfiles/issues?q=is%3Aissue+is%3Aopen+label%3Atasks.md) | Continuous |
| User stories | [`docs/user-stories/`](docs/user-stories/) (10 numbered) | New US per shipped capability |
| Architecture | [`ARCHITECTURE.md`](ARCHITECTURE.md) + [`docs/architecture.md`](docs/architecture.md) | Updated in same commit as behavior changes |
| Privacy contract | [`SECURITY.md`](SECURITY.md) | Each new identifier → overlay pattern + bats coverage; each new contributor → public-safe `user.email` |
| Local-LLM upstream watch | [`docs/local-ai-roadmap.md`](docs/local-ai-roadmap.md) | Monthly |
