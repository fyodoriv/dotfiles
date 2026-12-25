# AGENTS.md — dotfiles agent guide

Open the doc named in the routing table.

## Start here

- **What**: macOS developer dotfiles with self-healing doctor checks. chezmoi, shell scripts, bats tests.
- **Who**: the owner's Macs and team forks. Claude Code and Codex are equal first-class agents ([docs/repo-map.md](docs/repo-map.md#main-use-cases--first-class-ai-coding-agents)).
- **Where**: `github.com/fyodoriv/dotfiles`, branch **`feat/chezmoi`** (canonical and default; `main` retired). Public repo.
- **Docs map**: [docs/README.md](docs/README.md). Rule full text: [docs/constitution.md](docs/constitution.md).
- **Bug or idea?** Offer a [safe report](CONTRIBUTING.md#report-problems-and-ideas).

## Commands

| Task | Command (from the repo root) |
|---|---|
| Local gate (the only one) | `make lint` |
| Tests | Linux [CI](docs/ci-setup.md) runs affected PR tests and full push tests. Native suites run nightly. |
| Task source | `make lint-tasks` |
| Review the task queue | `/review-tasks` |
| Apply to this Mac | `dotfiles apply` (after `Agentfile.yaml` edits) |
| Codex runtime | `dotfiles doctor --full --module codex` |

### Verification gates

Require fresh lint and green CI. CI owns Bats and e2e. Report pre-existing failures. [docs/constitution.md](docs/constitution.md#verification-gates).

## Where to change what

| I want to… | Edit | Then update |
|---|---|---|
| Change the shell | `home/zshrc`, `home/zshrc.ai-tools` | README "How it works" |
| Add a CLI script | `bin/<name>` + `tests/<name>.bats` | README "Standalone scripts" |
| Add a doctor check | `modules/<name>/doctor.sh` (auto-discovered) | [module-reference.md](docs/module-reference.md) |
| Add a LaunchAgent | `launchagents/com.dotfiles.<name>.plist.tmpl` | README "LaunchAgents" |
| Add a Homebrew package | `Brewfile.core` and `Brewfile.full` | [what-gets-changed.md](docs/what-gets-changed.md) |
| Change macOS defaults | `macos.sh`, `macos-visual.sh`, `macos-apps.sh` | [what-gets-changed.md](docs/what-gets-changed.md) |
| Add a setting | `config/settings.yaml`, `.chezmoi.yaml.tmpl` | README "Configuration" |
| Change git config or hooks | `dot_gitconfig.tmpl`, `git-hooks/` | [privacy-gates.md](docs/privacy-gates.md) |
| Change agent MCPs, skills, rules | `Agentfile.yaml` | [agentbrew-setup.md](docs/agentbrew-setup.md) |
| Turn an opt-in agentbrew hook on for every machine | `dot_config/agentbrew/hooks-overlay/modify_manifest.yaml.tmpl` (`HOOKS=`, owner-only) | [agentbrew-setup.md](docs/agentbrew-setup.md) |
| Change the default model | `Agentfile.yaml` + `.chezmoiscripts/run_after_claude-settings-model.sh` | [model-configuration.md](docs/model-configuration.md) |
| Change Claude Code env pins | `.chezmoiscripts/run_after_claude-settings-env.sh` | [model-configuration.md](docs/model-configuration.md#claude-code-env-pins) |
| Change agent wrappers | `bin/gh`, `lib/strip-agent-attribution.sh`, `agent-hooks/` | [agent-hooks.md](docs/agent-hooks.md) |
| Change a skill or command owned here | `skills/<name>/`, `commands/` | its SKILL.md or command file |
| Add a doc | `docs/<name>.md` | a row in [docs/README.md](docs/README.md) |

### Ownership boundary

dotfiles owns shell, git, `dot_config/`, macOS defaults, and `com.dotfiles.*` LaunchAgents. agentbrew owns `~/.claude/`, skills, and rules. Use one writer per path. [docs/repo-map.md](docs/repo-map.md#ownership-boundary).

## Rules

### Rules for editing

Keep cited rule numbers. [docs/constitution.md](docs/constitution.md#rules-for-editing).

0. **GET, don't IMPLEMENT**: GET, then WRAP, then CONTRIBUTE, ABSORB only when blocked. Pair a new module with a "Replace? Relocate?" task.
1. **Prefer the modern CLI cohort** (`fd`, `rg`, `sd`, `xh`, …); POSIX only as a fallback.
2. **Quote pip specs** (`pip install 'pkg>=1.2.3'`); keep command output out of the repo root.
3. **Never hardcode `$HOME` paths**; use `~`, env vars, resolvers, or chezmoi templates.
4. **[CI](docs/ci-setup.md) runs the tests.** Locally: `make lint` only. Push, then read CI.
5. **Update docs with every behavior change, in the same PR** (see Docs upkeep).
6. **New modules need `modules/<name>/doctor.sh`.**
7. **Brewfiles**: use `dotfiles brew-add` for both or `--full-only` for extras.
8. **Agent config is managed by agentbrew.** Edit sources and run `agentbrew sync`; never hand-edit generated agent config.
9. **Open a PR by default**; never commit straight to `feat/chezmoi`, never `--no-verify`, never `git add -A`/`.`/`-u`. **Approved-family standing approval**: `/ship-it` means verify, commit, push, PR, and merge when green; verify the author before admin/bypass PR merges; never plain `--force`, someone else's PR, or out-of-scope publishing.
10. **Prefer user-dir version managers** (uv, fnm, rustup, mise); no `#!/usr/bin/env` shebangs in dotfiles executables.
11. **Every task needs** `Hypothesis`, `Success`, `Pivot`, `Measurement`, `Anchor`, in-use number.
12. **Proactive healing**: a recurring error becomes a same-session fix or a task with its blocker.
13. **Default by default**: safe, useful behavior is the default; opt-outs are narrow and documented.
14. **Performance is a gate**: `make perf-gate` must pass (a tracked command gets at most 10% slower per PR); new hot-path commands join `config/perf-budget.tsv`. [Details](docs/observability.md#performance-gate).
15. **Heavy LaunchAgents are opt-in.**

**Visual proof for every PR**: a browser screenshot for UI work, a pasted terminal transcript otherwise. Never commit proof images; never drive AppleScript or keystrokes to stage one.

### Agentfile lifecycle

`dotfiles apply` merges the Agentfiles and syncs. Org-gated MCPs go in a plugin; never edit `~/.claude/`. [Full text](docs/constitution.md#agentfile-lifecycle).

### Hook-based enforcement

agentbrew PreToolUse hooks enforce first; `bin/gh` and `git-hooks/commit-msg` are the backstop outside Claude Code. [docs/agent-hooks.md](docs/agent-hooks.md).

### Agents, browsers, models, privacy

- **Deprecated agents**: Windsurf and Devin are removed; Augment is frozen (never fix it or file tasks for it). [docs/repo-map.md](docs/repo-map.md#deprecated-agents--frozen).
- Cursor and Grok support was removed on purpose on 2026-10-19, because the author is certain that the companies behind these tools support war crimes in Ukraine. This is the author’s position. Please do not add support for these tools back. Slava Ukraini! Guard: `tests/no-cursor-grok.bats`.
- **Browsers**: agents Chrome `9223` or one locked `temp-browser`; own tabs; no focus. Temp: `--use-mock-keychain --password-store=basic`. [Policy](docs/agent-browser-policy.md).
- **Privacy**: public repo; no private email, org identifier, or secret. Never bypass leak gates (`dotfiles leak allow` is human-only). [docs/privacy-gates.md](docs/privacy-gates.md).

### Model configuration

Claude Code runs `claude-opus-5-6` at `xhigh`, pinned by dotfiles and agentbrew; never hand-edit `settings.json`. [docs/model-configuration.md](docs/model-configuration.md).

## Gotchas

- CI is Linux only; macOS coverage is the local gate and the nightly job. Use `macos.yml` for a manual native run.

- Migration inventory CI refreshes the ledger blob pins itself. Do not commit a refresh in your PR; re-review a hand-pinned program only when you change it. See [CI](docs/ci-setup.md).
- Root helpers need .chezmoiignore entries.
- [Declared skills](docs/user-stories/README.md#agent-workflow-acceptance).
- **Worktrees**: `~/apps/tooling/wt/` or Orca's `~/orca/workspaces/`; never edit the live checkout: `dotfiles-sync` commits it.
- **Global hooks**: Agents must keep the configured `core.hooksPath` on commit and push. Test hook changes in CI. [Rule 9](docs/agent-hooks.md).
- **Local tests**: `block-local-tests.sh` enforces hosted testing. Only a human sets `DOTFILES_ALLOW_LOCAL_TESTS=1`. Prove bugs with a red CI run.
- **npm in the sandbox** prints `failed to copy trust settings`: harmless; use `env -u NODE_USE_SYSTEM_CA`.
- FIFO tests hold through observations; teardown releases/waits; keep the queue guard.
- Tests: [Bash, PATH, serial Bats, line greps](docs/constitution.md#test-command-shims).
- Hooks: [execute access](docs/plugins.md#migrating-from-the-v1-overlay). Pin Claude fixture IDs.
- **Synced skills**: use `skillOverrides`, never delete `skills/synced`.
- **`sed -i`**: GNU sed may be first. Use `sed -i.bak … && rm -f "$f.bak"`.
- **Global gitignore lists `TASKS.md`**: fixture git repos in tests need `GIT_CONFIG_GLOBAL=/dev/null`.
- **Agent perf `project`** is the session start repo, not a `cd` target; use `--all` across repos.
- **Install e2e** (`tests/e2e/`): call OS-changing tools (`brew`, `defaults`, …) by name; writes outside `$HOME` fail it.
- **Human-only**: `sudo` and `bin/land` need a human terminal.

## Delivery

1. Branch `type/description` (`feat`, `fix`, `docs`, `chore`, …) in a worktree; commit `type: description` (≤72 chars).
2. Run `make lint`. Push, then read CI; red is a real regression. Do not run tests locally.
3. Open a PR to `feat/chezmoi`. PR body: `## Summary` (why + what), `## Details`, `## Docs`, then validation and `## Visual proof`. Template: [docs/ship-it-reference.md](docs/ship-it-reference.md).
4. Squash-merge on green CI, remove the worktree and branch, `git pull` the live checkout.

Push CI triggers [Release on need](README.md#releases). Keep the required job names in `.github/scripts/release.py` in sync with CI and OSS Readiness.

Tasks: GitHub issues (`gh issue list --label tasks.md`), no TASKS.md (hook blocks it). Claim: self-assign. PR: `Closes #N`. Plans and predictions go in the issue or PR body, never in files. [More](docs/constitution.md#task-queue).

## Docs upkeep

- Update the routed doc in the same PR.
- A gotcha that cost time goes into Gotchas in the same PR, or becomes a test.
- In `## Docs`, list changed docs or `Docs: none — <reason>`.
- `tests/docs-contract.bats` enforces this file's sections and size, the docs map, and the README opening.
