# Orca integration plan

Status: plan only. Each item below is one GitHub task (label `tasks.md`).
Scope: make [Orca](https://github.com/stablyai/orca) (the agent IDE) a first-class host for Claude Code and Codex on machines that run these dotfiles.

## Why

Orca 1.4.287 is installed on the owner's Mac. Agent sessions run inside it today.
The repo has 0 references to Orca (`rg -il orca` outside `rust/` vendor code, 2026-12-03).
So Orca writes into files that agentbrew owns, and no doctor check sees it.

## Evidence (this Mac, 2026-12-03)

| Fact | How to see it |
|---|---|
| App at `/Applications/Orca.app`, version 1.4.287 | `defaults read /Applications/Orca.app/Contents/Info.plist CFBundleShortVersionString` |
| CLI is on `PATH` only inside Orca terminals | Inside Orca, `command -v orca` prints `/Applications/Orca.app/Contents/Resources/bin/orca`. Outside, `env -i HOME=$HOME PATH=/usr/bin:/bin zsh -lc 'command -v orca'` prints nothing |
| Orca adds 15 hook entries to `~/.claude/settings.json` | `rg -c ORCA_AGENT_HOOK ~/.claude/settings.json` |
| Orca adds its own entries to `~/.codex/hooks.json` | `rg -c -i orca ~/.codex/hooks.json` |
| Orca runs Codex with its own home and trust list | `~/Library/Application Support/orca/codex-runtime-home/home/config.toml` trusts `~`, dotfiles, agentbrew; not `~/orca/workspaces/*` |
| Orca puts worktrees under `~/orca/workspaces/<repo>/<name>` | this session runs in `~/orca/workspaces/dotfiles/salp` |
| Orca ships bundled skills (`orca-cli`, `orchestration`, …) | `orca skills list` |
| Orca's Claude status hooks also exist as a plugin folder | `ls ~/Library/Application\ Support/orca/claude-hook-plugin/orca-status-hooks/hooks` shows `hooks.json` |
| The runtime socket is `o-<pid>-<id>.sock` in the Orca support folder | `ls ~/Library/Application\ Support/orca/*.sock`; path also in `orca-runtime.json` `transports` |
| The runtime socket is refused inside the agent sandbox | sandboxed `orca skills installed` prints `Permission denied connecting to Orca (EPERM)` |
| Homebrew's `orca` cask is a different app | `brew info --cask orca` prints "Generate images of interactive plotly charts" |
| The 9 tasks exist with label `tasks.md` | `gh issue list --label tasks.md --search "orca in:title"` lists #926–#934 (exit 0, 2026-12-03) |
| Runtime file holds an auth token in plain JSON | `~/Library/Application Support/orca/orca-runtime.json` (never print it) |

## Not checked

| Claim | Why not checked | Command that settles it |
|---|---|---|
| Orca rewrites its hooks after `agentbrew sync` removes them | Running a sync would change live config during planning | `agentbrew sync && rg -c ORCA_AGENT_HOOK ~/.claude/settings.json` after reopening Orca |
| Codex in an Orca pane lacks MCPs or skills that terminal Codex has | Needs a live Orca Codex pane | item 6 Measurement |
| Orca's worktree root can be changed | No setting found in `orca --help`; app settings not read | Orca Settings → Workspaces |
| Orca hooks fail open when the socket is gone | Needs Orca quit during an agent turn | item 1 fixture "missing socket" |

## Coverage

9/9 areas from the goal map to one item each: hooks and ownership boundary → 1, worktree rules → 2, CLI on PATH → 3, install/update → 4, doctor → 5, Codex runtime home → 6, bundled skills → 7, sandbox/socket → 8, docs → 9.

## Efficiency metric (the whole plan)

- **Hypothesis**: after items 1–8, an agent in Orca spends fewer turns on setup failures than today.
- **Measurement**: count blocked or failed tool calls caused by Orca (EPERM on the socket, missing `orca`, untrusted Codex project, duplicate hooks) per session, from the agentbrew session time report (`SessionStart` "Blocked calls" line) for sessions whose cwd is under `~/orca/workspaces/`.
- **Baseline**: this planning session hit 1 Orca-caused failure (socket EPERM on `orca skills installed`). It also hit 2 sandbox failures not caused by Orca (`gh` TLS, a hook-script write); those do not count. **Target**: 0 Orca-caused failures per session over 10 sessions. **Pivot**: still ≥1 per session after items 1–8 → open an Orca upstream issue for the remaining cause.

## Work items

Order: risk first. Items 1 and 2 can break existing setup; the rest add value.

Status (2026-12-04): shipped items 1 (#942), 2 (#940), 3 (#938) and 6 (#939). Open: items 4, 5, 7, 8, 9, plus follow-ups #941 (prune deletes idle Orca worktrees), #943 (Orca setup runs `pnpm install`) and #944 (bats test for the CLI link).

### 1. Hook ownership: agentbrew and Orca both write agent hooks ([#926](https://github.com/fyodoriv/dotfiles/issues/926))

- **Change**: decide one owner per hook file. Recommended: agentbrew keeps `~/.claude/settings.json` and `~/.codex/hooks.json`; Orca hooks reach Claude through its plugin (`claude-hook-plugin/orca-status-hooks`) and agentbrew sync preserves entries marked `ORCA_AGENT_HOOK`. Add bats fixtures: (a) agentbrew and Orca hooks on the same event, (b) a resumed session, (c) Orca quit, so the socket is missing. Each Orca hook must time out within 2 s and fail open (exit 0, `{}`), never block a Stop.
- **Hypothesis**: after a sync, Orca status hooks still fire and no hook is duplicated.
- **Measurement**: `jq` the hook entries that contain `ORCA_AGENT_HOOK` from `~/.claude/settings.json` before and after `agentbrew sync`, then `diff` the two (not only the count); Orca agent status pane shows "working" during a turn.
- **Success**: empty diff, no duplicate event entries, all 3 fixtures pass. **Pivot**: if agentbrew must rewrite the file, move Orca hooks to a plugin path and file an agentbrew task.
- **Anchor**: AGENTS.md "Ownership boundary" ("Never have both repos write to the same target path").

### 2. Worktree location and the `dotfiles-sync` auto-commit ([#927](https://github.com/fyodoriv/dotfiles/issues/927))

- **Change**: teach the worktree rules and `dotfiles-sync` about `~/orca/workspaces/*`. Document Orca workspaces as an allowed worktree root next to `~/apps/tooling/wt/`. Make sure `dotfiles-sync` only commits the live checkout.
- **Hypothesis**: Orca-created worktrees are never auto-committed or flagged as strays.
- **Measurement**: `dotfiles-sync --dry-run` while an Orca worktree has edits; `git worktree list`.
- **Success**: dry run touches 0 Orca worktrees. **Pivot**: if Orca's root can be configured, point it to `~/apps/tooling/wt/` instead.
- **Anchor**: AGENTS.md Gotchas "Worktrees".

### 3. `orca` CLI on `PATH` ([#928](https://github.com/fyodoriv/dotfiles/issues/928))

- **Change**: link `/Applications/Orca.app/Contents/Resources/bin/orca` into `~/.local/bin` from a chezmoi script, only when the app exists.
- **Hypothesis**: agents and the bundled `orca-cli` skill can call `orca` with no full path.
- **Measurement**: `env -i HOME=$HOME PATH=/usr/bin:/bin zsh -lc 'command -v orca'` (a login shell outside Orca; inside Orca it already resolves). Script must run on macOS `/bin/bash` 3.2.
- **Success**: resolves on every machine with Orca. **Pivot**: if Orca adds its own shell install, use that and delete ours.
- **Anchor**: Rule 0 (GET before IMPLEMENT); `orca --help` output.

### 4. Install and update ([#929](https://github.com/fyodoriv/dotfiles/issues/929))

- **Change**: install Orca as opt-in (`config/settings.yaml` key `orca: false` default). Warning: Homebrew's `orca` cask is a different app ("Generate images of interactive plotly charts", `brew info --cask orca`, 2026-12-03). Never add `cask "orca"`. Use the app's own updater (`app-update.yml` in the bundle) and document the download.
- **Hypothesis**: a new Mac gets Orca in one `dotfiles apply`.
- **Measurement**: install e2e (`tests/e2e/`) with the setting on.
- **Success**: app present after apply. **Pivot**: no cask → doc-only item.
- **Anchor**: Rule 7; Rule 15 (heavy things opt-in).

### 5. Doctor module `modules/orca/doctor.sh` ([#930](https://github.com/fyodoriv/dotfiles/issues/930))

- **Depends on**: items 1, 3 and 6. Checks run on macOS `/bin/bash` 3.2.
- **Change**: read-only checks: app version, CLI on PATH, hooks present once (item 1), runtime file mode is 600, Codex trust covers Orca workspaces (item 6).
- **Hypothesis**: drift shows up in `dotfiles doctor` before an agent hits it.
- **Measurement**: `dotfiles doctor --module orca`; bats test per check.
- **Success**: all checks pass on this Mac after items 1–6. **Pivot**: if a check needs the runtime socket, skip it with a clear note.
- **Anchor**: Rule 6.

### 6. Codex inside Orca sees the same setup as Codex outside ([#931](https://github.com/fyodoriv/dotfiles/issues/931))

- **Change**: compare `codex-runtime-home/home/config.toml` with `~/.codex/config.toml` (MCP servers, model, skills, trust). Fix the gap through agentbrew or an Orca setting; add `~/orca/workspaces` to trust.
- **Hypothesis**: Codex started by Orca has the same MCPs, skills and model as `codex` in a terminal.
- **Measurement**: inside an Orca Codex pane, list MCPs and skills; diff with a terminal session.
- **Success**: 0 missing MCPs or skills. **Pivot**: if Orca cannot read our config, file the gap upstream with Orca.
- **Anchor**: docs/repo-map.md "Claude Code and Codex are equal first-class agents".

### 7. Orca bundled skills vs agentbrew skills ([#932](https://github.com/fyodoriv/dotfiles/issues/932))

- **Change**: declare the Orca skills we want (`orca-cli`, `orchestration`, `orca-computer-use`) through `Agentfile.yaml` pointing at `orca skills get`, or document `orca skills install`. Check for name clashes with agentbrew skills (for example `agent-browser` vs Orca browser).
- **Hypothesis**: both agents load one version of each Orca skill.
- **Measurement**: `agentbrew status --verbose | rg orca`; skill list in Claude and Codex.
- **Success**: each Orca skill installed once, matched to the app version. **Pivot**: if `orca skills update` must own them, mark them unmanaged in agentbrew.
- **Anchor**: AGENTS.md Rule 8.

### 8. Sandbox access to the Orca runtime ([#933](https://github.com/fyodoriv/dotfiles/issues/933))

- **Change**: document and, if safe, allow the Orca socket in the Claude sandbox (the `unix` endpoint in `orca-runtime.json`; today `o-<pid>-<id>.sock`, so the path changes per launch) so `orca` commands work without turning the sandbox off.
- **Hypothesis**: `orca skills installed` works from a sandboxed agent.
- **Measurement**: run it in a sandboxed Bash call.
- **Success**: exit 0. **Pivot**: if allowing the socket is too wide, keep it blocked and say so in the doctor note.
- **Anchor**: the EPERM line in Evidence.

### 9. Docs and agent guide ([#934](https://github.com/fyodoriv/dotfiles/issues/934))

- **Depends on**: items 1–8 (documents what they ship).
- **Change**: add `docs/orca.md` (what dotfiles does for Orca, opt-in, doctor) and one Gotchas line in AGENTS.md about Orca worktrees and the sandboxed socket.
- **Hypothesis**: the next agent in an Orca worktree does not rediscover items 1–8.
- **Measurement**: `tests/docs-contract.bats` passes; docs/README.md row present.
- **Success**: both. **Pivot**: none (docs gate).
- **Anchor**: Rule 5.

## Delivery evidence ([#966](https://github.com/fyodoriv/dotfiles/issues/966))

This section lets a reviewer verify the first delivery without the runner's summary.
All times are UTC. The source is `gh pr view <n> --json headRefOid,mergedAt,mergeCommit,statusCheckRollup`, read on 2026-12-12.

### Check runs per PR

Each run passed on the head SHA in its row. In the dotfiles CI run, `lint`, `test` and `audit` passed; `doctor` and `coverage` are skipped by design.

| PR | Head SHA | Merge SHA | Merged (UTC) | CI run | Leak run |
|---|---|---|---|---|---|
| [#935](https://github.com/fyodoriv/dotfiles/pull/935) plan | `179041d4` | `d3cde3fb` | 2026-12-04 09:22 | https://github.com/fyodoriv/dotfiles/actions/runs/47303308417 | https://github.com/fyodoriv/dotfiles/actions/runs/47303308359 |
| [#938](https://github.com/fyodoriv/dotfiles/pull/938) item 3 | `61c94c14` | `d47936e4` | 2026-12-04 02:47 | https://github.com/fyodoriv/dotfiles/actions/runs/47231102912 | https://github.com/fyodoriv/dotfiles/actions/runs/47231102898 |
| [#939](https://github.com/fyodoriv/dotfiles/pull/939) item 6 | `e4c97047` | `e2d0542d` | 2026-12-04 04:19 | https://github.com/fyodoriv/dotfiles/actions/runs/47255531012 | https://github.com/fyodoriv/dotfiles/actions/runs/47255530800 |
| [#940](https://github.com/fyodoriv/dotfiles/pull/940) item 2 | `74fdd27b` | `54514af5` | 2026-12-04 01:54 | https://github.com/fyodoriv/dotfiles/actions/runs/47235017187 | https://github.com/fyodoriv/dotfiles/actions/runs/47235017297 |
| [#942](https://github.com/fyodoriv/dotfiles/pull/942) item 1 | `50465939` | `17a03278` | 2026-12-04 04:19 | https://github.com/fyodoriv/dotfiles/actions/runs/47255513418 | https://github.com/fyodoriv/dotfiles/actions/runs/47255513288 |
| [agentbrew #1594](https://github.com/fyodoriv/agentbrew/pull/1594) run-goal evals | `12e676b0` | `8db65879` | 2026-12-04 07:26 | https://github.com/fyodoriv/agentbrew/actions/runs/47289151628 | https://github.com/fyodoriv/agentbrew/actions/runs/47289151595 |

agentbrew #1594 also has a prediction check. Its first run was cancelled (https://github.com/fyodoriv/agentbrew/actions/runs/47289150553).
The run that replaced it passed (https://github.com/fyodoriv/agentbrew/actions/runs/47289151806).

### Live checks, re-run outside the runner

The goal runner ran the live checks on 2026-12-04 at about 02:52 and 09:00 UTC.
A different agent session, the #966 worker, ran them again on 2026-12-12 at 15:01 UTC.
The live checkout was at `d3001b80`.

| Command | Result |
|---|---|
| `env -i HOME=$HOME PATH=/usr/bin:/bin /bin/zsh -lc 'command -v orca'` | exit 0, prints `~/.local/bin/orca` |
| `env -i HOME=$HOME PATH=/usr/bin:/bin /bin/zsh -lc 'orca --version'` | exit 0, prints `1.4.308` |
| `orca-hook-check` | exit 0, four `ok` results, below |

```text
ok claude: 16 Orca hooks on 16 events, one per event; 54 other hooks kept
ok claude: 2 Orca hook command(s) fail open on 16 event(s) within 2s (outside Orca and with Orca quit; SessionStart as a resume)
ok codex: 9 Orca hooks on 9 events, one per event; 12 other hooks kept
ok codex: 1 Orca hook command(s) fail open on 9 event(s) within 2s (outside Orca and with Orca quit, also with its root set; SessionStart as a resume)
```

Limit: the re-run session also ran in an Orca worktree. The `env -i` login shell removes Orca's own environment, so the `PATH` result does not depend on Orca.

## Out of scope

- Writing integration code (this file is the plan).
- Orca plugins and themes (personal taste, not setup).
- Anything that prints Orca auth tokens.
