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
| CLI exists but is not on `PATH` | `command -v orca` prints nothing; binary at `/Applications/Orca.app/Contents/Resources/bin/orca` |
| Orca adds 15 hook entries to `~/.claude/settings.json` | `rg -c ORCA_AGENT_HOOK ~/.claude/settings.json` |
| Orca adds 18 lines to `~/.codex/hooks.json` | `rg -c -i orca ~/.codex/hooks.json` |
| Orca runs Codex with its own home and trust list | `~/Library/Application Support/orca/codex-runtime-home/home/config.toml` trusts `~`, dotfiles, agentbrew; not `~/orca/workspaces/*` |
| Orca puts worktrees under `~/orca/workspaces/<repo>/<name>` | this session runs in `~/orca/workspaces/dotfiles/salp` |
| Orca ships 11 bundled skills (`orca-cli`, `orchestration`, …) | `orca skills list` |
| The runtime socket is refused inside the agent sandbox | `orca skills installed` prints `Permission denied connecting to Orca (EPERM)` |
| Runtime file holds an auth token in plain JSON | `~/Library/Application Support/orca/orca-runtime.json` (never print it) |

## Work items

Order: risk first. Items 1 and 2 can break existing setup; the rest add value.

### 1. Hook ownership: agentbrew and Orca both write agent hooks (#926)

- **Change**: decide one owner per hook file. Recommended: agentbrew keeps `~/.claude/settings.json` and `~/.codex/hooks.json`; Orca hooks reach Claude through its plugin (`claude-hook-plugin/orca-status-hooks`) and agentbrew sync preserves entries marked `ORCA_AGENT_HOOK`. Add a bats test that a sync keeps them and runs them once.
- **Hypothesis**: after a sync, Orca status hooks still fire and no hook is duplicated.
- **Measurement**: `rg -c ORCA_AGENT_HOOK ~/.claude/settings.json` before and after `agentbrew sync`; Orca agent status pane shows "working" during a turn.
- **Success**: count unchanged (15) and no duplicate event entries. **Pivot**: if agentbrew must rewrite the file, move Orca hooks to a plugin path and file an agentbrew task.
- **Anchor**: AGENTS.md "Ownership boundary" ("Never have both repos write to the same target path").

### 2. Worktree location and the `dotfiles-sync` auto-commit (#927)

- **Change**: teach the worktree rules and `dotfiles-sync` about `~/orca/workspaces/*`. Document Orca workspaces as an allowed worktree root next to `~/apps/tooling/wt/`. Make sure `dotfiles-sync` only commits the live checkout.
- **Hypothesis**: Orca-created worktrees are never auto-committed or flagged as strays.
- **Measurement**: `dotfiles-sync --dry-run` while an Orca worktree has edits; `git worktree list`.
- **Success**: dry run touches 0 Orca worktrees. **Pivot**: if Orca's root can be configured, point it to `~/apps/tooling/wt/` instead.
- **Anchor**: AGENTS.md Gotchas "Worktrees".

### 3. `orca` CLI on `PATH` (#928)

- **Change**: link `/Applications/Orca.app/Contents/Resources/bin/orca` into `~/.local/bin` from a chezmoi script, only when the app exists.
- **Hypothesis**: agents and the bundled `orca-cli` skill can call `orca` with no full path.
- **Measurement**: `command -v orca` in a new login shell.
- **Success**: resolves on every machine with Orca. **Pivot**: if Orca adds its own shell install, use that and delete ours.
- **Anchor**: Rule 0 (GET before IMPLEMENT); `orca --help` output.

### 4. Install and update (#929)

- **Change**: install Orca as opt-in (`config/settings.yaml` key `orca: false` default). Warning: Homebrew's `orca` cask is a different app ("Generate images of interactive plotly charts", `brew info --cask orca`, 2026-12-03). Never add `cask "orca"`. Use the app's own updater (`app-update.yml` in the bundle) and document the download.
- **Hypothesis**: a new Mac gets Orca in one `dotfiles apply`.
- **Measurement**: install e2e (`tests/e2e/`) with the setting on.
- **Success**: app present after apply. **Pivot**: no cask → doc-only item.
- **Anchor**: Rule 7; Rule 15 (heavy things opt-in).

### 5. Doctor module `modules/orca/doctor.sh` (#930)

- **Change**: read-only checks: app version, CLI on PATH, hooks present once (item 1), runtime file mode is 600, Codex trust covers Orca workspaces (item 6).
- **Hypothesis**: drift shows up in `dotfiles doctor` before an agent hits it.
- **Measurement**: `dotfiles doctor --module orca`; bats test per check.
- **Success**: all checks pass on this Mac after items 1–6. **Pivot**: if a check needs the runtime socket, skip it with a clear note.
- **Anchor**: Rule 6.

### 6. Codex inside Orca sees the same setup as Codex outside (#931)

- **Change**: compare `codex-runtime-home/home/config.toml` with `~/.codex/config.toml` (MCP servers, model, skills, trust). Fix the gap through agentbrew or an Orca setting; add `~/orca/workspaces` to trust.
- **Hypothesis**: Codex started by Orca has the same MCPs, skills and model as `codex` in a terminal.
- **Measurement**: inside an Orca Codex pane, list MCPs and skills; diff with a terminal session.
- **Success**: 0 missing MCPs or skills. **Pivot**: if Orca cannot read our config, file the gap upstream with Orca.
- **Anchor**: docs/repo-map.md "Claude Code and Codex are equal first-class agents".

### 7. Orca bundled skills vs agentbrew skills (#932)

- **Change**: declare the Orca skills we want (`orca-cli`, `orchestration`, `orca-computer-use`) through `Agentfile.yaml` pointing at `orca skills get`, or document `orca skills install`. Check for name clashes with agentbrew skills (for example `agent-browser` vs Orca browser).
- **Hypothesis**: both agents load one version of each Orca skill.
- **Measurement**: `agentbrew status --verbose | rg orca`; skill list in Claude and Codex.
- **Success**: each Orca skill installed once, matched to the app version. **Pivot**: if `orca skills update` must own them, mark them unmanaged in agentbrew.
- **Anchor**: AGENTS.md Rule 8.

### 8. Sandbox access to the Orca runtime (#933)

- **Change**: document and, if safe, allow the Orca socket in the Claude sandbox (`~/Library/Application Support/orca/*.sock`) so `orca` commands work without turning the sandbox off.
- **Hypothesis**: `orca skills installed` works from a sandboxed agent.
- **Measurement**: run it in a sandboxed Bash call.
- **Success**: exit 0. **Pivot**: if allowing the socket is too wide, keep it blocked and say so in the doctor note.
- **Anchor**: the EPERM line in Evidence.

### 9. Docs and agent guide (#934)

- **Change**: add `docs/orca.md` (what dotfiles does for Orca, opt-in, doctor) and one Gotchas line in AGENTS.md about Orca worktrees and the sandboxed socket.
- **Hypothesis**: the next agent in an Orca worktree does not rediscover items 1–8.
- **Measurement**: `tests/docs-contract.bats` passes; docs/README.md row present.
- **Success**: both. **Pivot**: none (docs gate).
- **Anchor**: Rule 5.

## Out of scope

- Writing integration code (this file is the plan).
- Orca plugins and themes (personal taste, not setup).
- Anything that prints Orca auth tokens.
