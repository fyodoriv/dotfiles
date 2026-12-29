# Model configuration

This text moved here from `AGENTS.md` so the always-loaded file stays short. `AGENTS.md` keeps a summary and links here. The text is unchanged.

## Model Configuration

Each agent keeps its own default model. Do not infer a cross-agent model change from a change to one agent.

| Agent | Default tier | Identifier string | Config location | Owner |
|-------|--------------|-------------------|-----------------|-------|
| **Claude Code** | XHigh | `claude-opus-5-6` + `effortLevel: "xhigh"` (per-machine override below) | `~/.claude/settings.json` | **dotfiles** (`.chezmoiscripts/run_after_claude-settings-model.sh` + `modules/claude/doctor.sh` → `claude.model_default`; `Agentfile.yaml` `defaultModel`/`defaultEffort` for agentbrew model sync) |
| **Codex** | _carve-out_ | n/a — Codex is OpenAI-first (default `o3` / `gpt-5.X`); Anthropic isn't a first-class provider in `~/.codex/config.toml` | `~/.codex/config.toml` `model = "..."` (TOML top-level) | **operator** (carve-out — Codex defaults to OpenAI models; routing Codex through an Anthropic provider is out of scope for the tier-1 default) |
| **Gemini CLI** | _carve-out_ | n/a — Gemini CLI uses Gemini-family models only, not Anthropic | `~/.gemini/settings.json` | **operator** (carve-out — different model family entirely; "Opus 5.6 XHigh" doesn't translate) |
| **OpenCode** (CLI + Desktop) | per run | ordinary local default is `ollama/qwen3:32b`; goal runs pick `kimi-code-plan-global/k3.1-pro-highspeed` with `-m` or the Desktop model picker | `~/.config/opencode/opencode.json` | **agentbrew** owns the file; dotfiles never writes it. Goal runs pass the model per run |

The plugin, environment and shadowed skill updates preserve the existing
settings file mode with either GNU or macOS `stat` first on `PATH`.

If `~/.claude/settings.json` is a symlink, the model pin and MCP grant sync
update its target and leave the link in place. Both preserve the existing
file mode. A new settings file starts with mode `600`.

**Identifier-string gotchas (these have bitten us before — verify before changing):**

- **Claude Code** rejects effort suffixes such as `-max` outright — `claude-opus-5-6-max` errors at startup. Claude Code's CLI separates the base model id from the thinking level: model = `claude-opus-5-6` (with optional `[1m]` suffix for 1M context), thinking level = `effortLevel` in `~/.claude/settings.json` (persistable values are `low`, `medium`, `high`, `xhigh`; `max` is only available in-session via `/effort max`). The `~/bin/claude` wrapper installed by `.chezmoiscripts/run_after_claude-wrapper.sh` strips any leaked `ANTHROPIC_MODEL` env var so Claude Code uses its own configured selection — don't try to pin Claude Code's model via env var, it won't take. The settings.json pin is installed by `.chezmoiscripts/run_after_claude-settings-model.sh` (idempotent `jq` merge that preserves every other key Claude Code writes — hooks, MCPs, plugins, etc.). agentbrew writes the same two keys from `Agentfile.yaml` `defaultModel`/`defaultEffort`; `tests/claude-model-agentfile-consistency.bats` keeps both sources equal.
- **Per-machine override** (an org overlay or one Mac): set chezmoi data `claude_model` / `claude_effort` in `~/.config/chezmoi/chezmoi.yaml` (kept across `chezmoi init`), or export `DOTFILES_CLAUDE_MODEL` / `DOTFILES_CLAUDE_EFFORT`. Env wins over chezmoi data, key by key. Use chezmoi data for a lasting override: the scheduled sync LaunchAgent does not read your shell env. An unset key keeps the base default. The effort must be one Claude Code can persist (`low`, `medium`, `high`, `xhigh`); any other value keeps the base default and prints a warning. `claude.model_default` asks the pin script for the resolved pair (`--print-desired`), so it follows the override. `run_after_agentbrew-sync.sh` merges the overridden keys last into the global agentbrew Agentfile (`lib/claude-model-layer.sh`, from `--print-override`), so agentbrew sync writes the same values. With no override, an overlay `Agentfile.yaml` `defaultModel` / `defaultEffort` still applies. `run_after_agentbrew-sync.sh` and `dotfiles update` run `agentbrew sync` from `$HOME`: agentbrew also applies `./Agentfile.yaml` last, so a sync from the dotfiles folder would put the base model back.
- **Codex** is a Cognition / OpenAI CLI — its `-c model="..."` example uses `o3` and the `--oss` flag routes through the selected local provider (Ollama for this setup). Routing Codex through an Anthropic provider would require a custom `model_providers` config + an Anthropic API key + a translation layer; it's not in scope for the tier-1 "Opus 5.6 XHigh" default (`Agentfile.yaml` sets `modelOverrides.codex: null`). Codex stays at its built-in OpenAI default; the user picks the model per-invocation with `-m gpt-5.5` / `-m o3` / etc.
- **Gemini CLI** isn't installed on the M3 Max box (`command -v gemini` returns nothing). It would use Google's Gemini family natively; the Anthropic-shaped Opus tier doesn't apply. Carve-out documented; revisit if the user starts using Gemini regularly.
- **OpenCode local Qwen** uses a 40,960-token context and 4,096-token output limit. Automatic compaction is off because fixed instructions and tool schemas can trigger a character-based estimate before the first answer; manual compaction remains available. A cold 31,068-token prefill exceeded 120 seconds on the M1 Max, so keep Ollama warm for the readiness budget. Three later fresh CLI sessions passed in 38, 17, and 22 seconds with no compaction.

**Debugging:** wrong model? Check, in order:
1. For Claude Code: `cat ~/.claude/settings.json | jq '.model, .effortLevel'` → `"claude-opus-5-6"` and `"xhigh"` (or this machine's override). The fix path is `dotfiles-doctor --module claude --fix` (which sources `.chezmoiscripts/run_after_claude-settings-model.sh`) — never hand-edit settings.json, Claude Code rewrites it on shutdown.

## Claude Code MCP grants

With `claude_permissions: manage`, the model pin appends a missing `mcp__<server>__*` grant for each top-level server in `~/.claude.json`.
It validates and extracts the server names in one read. Changes after that
read take effect on the next apply.
If that file is truncated or its server list is invalid, apply warns and skips
the grant merge. The model pin still runs. Existing grants and the damaged
file stay intact. Repair the file before the next apply to resume grant sync.
The model pin and the grant merge each validate and merge one snapshot.
Before replacing the file, each compares it with its snapshot. If the file
changed, the script retries once with a fresh snapshot. If the file changes
again, the script warns, keeps the latest file and lets apply continue.
Finish editing and retry `dotfiles apply`.
The grant merge takes a fresh snapshot. If that read finds an empty,
truncated or multi-object file, the merge stops without replacing it. Restore
one JSON object in `settings.json` and retry.
It keeps existing entries in order, including plugin, connector, project and single-tool grants.
If you remove a server, remove its grant separately if you no longer want it.
With `claude_permissions: keep`, the pin leaves permissions alone.

## Invalid Claude Code settings

If a nonempty `~/.claude/settings.json` does not contain exactly one JSON object,
the plugin, env, model and shadowed skill scripts warn and leave the file
unchanged. Apply continues with later scripts. Missing and empty files still
get defaults.

Run `dotfiles doctor --module claude` to check the file. If
`claude.settings_json` fails, restore a valid copy from backup, then run
`dotfiles apply`. Doctor cannot recover settings from broken JSON.

## Claude wrapper links

If `~/bin/claude` links to `~/.local/bin/claude`, `dotfiles apply` replaces
only the outer link with the wrapper. It leaves the CLI and its versioned
binary intact. If the CLI points back to the wrapper, installation stops
to prevent a loop. Restore the real CLI at `~/.local/bin/claude` and run
`dotfiles apply` again.

A `~/bin/claude` that dotfiles did not write is kept, a script or a link to
another file. `dotfiles doctor --module claude` names the command that
replaces it: `.chezmoiscripts/run_after_claude-wrapper.sh --replace`. It keeps
your copy at `~/bin/claude.before-dotfiles` (then `.1`, `.2`).

## Claude Code env pins

`.chezmoiscripts/run_after_claude-settings-env.sh` merges `AGENT_GUARD_DEPTH_MAX=2` into the `env` object of `~/.claude/settings.json` on every apply. This lets the agent-usage-guard plugin allow nested subagents up to depth 2 instead of its default depth 1. It also pins `AGENT_GUARD_AGENT_MAX=10` by default, the guard's limit on agents running at once on this Mac (owner choice 2026-11-06; to raise it, see [Raising the guard limits](#raising-the-guard-limits-owner-approval)); it also pins `AGENT_GUARD_AGENT_TOKENS_MAX=25000000`, the guard's subagent token budget per window. It pins `AGENT_GUARD_LIMIT_ASK_PERCENT=95` and `AGENT_GUARD_LIMIT_DENY_PERCENT=98`: the guard starts subagents until a Claude plan window is 95% used, not its default 80%. In a `/goal` run nobody can approve its "ask", so 80% refused every subagent for hours while Claude still had 16% left (2026-11-08). In a `/goal` run the 95% ask still refuses (nobody can answer it), and the burn rule (`AGENT_GUARD_BURN_PERCENT`, 20 points) can refuse earlier. It pins `AGENT_GUARD_ROLLING_MAX=40`, the cap on agent starts per 10 minutes, instead of the default 12. The guard's "wind down" notice to the main session moves to 98% with the deny cutoff. Its other agent limits keep their defaults. It writes through a symlink, keeps the file mode, and refuses to touch a settings file that is not valid JSON. The doctor check `claude.env_pins` warns on drift (`dotfiles doctor --module claude --fix` repairs it). It also pins `CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000` ([env vars](https://code.claude.com/docs/en/env-vars)), so Claude Code compacts a conversation before it reaches 200k tokens, also on a model with a 1M window (whose default window is 400k, [model configuration](https://code.claude.com/docs/en/model-config)). Every turn reads the whole context again: a trial at 200000 read 37% fewer tokens per turn (2026-12-29, [agentbrew#2848](https://github.com/fyodoriv/agentbrew/issues/2848)). It also stays below the guard's lines: a warning at 300k and, at 400k, refused tool calls that nobody can approve in a `/goal` run. An apply replaces any other value of this key in the user `settings.json` `env`, and the variable wins over `autoCompactWindow` and `/autocompact`. Both settings below outrank user settings ([settings precedence](https://code.claude.com/docs/en/settings)):

- For one project, on every start there: set the variable in `env` in that project's `.claude/settings.local.json`.
- For one start: `claude --settings '{"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"250000"}}'`.

It also pins `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`, which turns on [agent teams](https://code.claude.com/docs/en/agent-teams): ask for a team in plain words ("spawn three teammates: …") and the lead starts teammates that share a task list. In an interactive session a named subagent then starts as a teammate. To turn teams off, set the value to `"0"` in the script. Check all of them with `jq .env ~/.claude/settings.json`. Test: `tests/claude-settings-env.bats`.

### Raising the guard limits (owner approval)

The four guard limits `AGENT_GUARD_AGENT_MAX` (default 10), `AGENT_GUARD_AGENT_TOKENS_MAX` (25000000), `AGENT_GUARD_DEPTH_MAX` (2) and `AGENT_GUARD_ROLLING_MAX` (40) are defaults. The owner can approve other values; agents can only propose them.

- **See them**: `dotfiles guard-limits` shows each value, its default, its hard ceiling, and its source (`default`, `approved`, or `ignored`).
- **Propose a change**: `dotfiles guard-limits set AGENT_GUARD_AGENT_MAX 20`. Several `<KEY> <value>` pairs may go in one call.
- **Approve**: the owner types `approve` at their own terminal, or clicks **Approve** in the macOS dialog the command opens. There is no `--yes` flag, env var, or file that approves.
- **Refusal**: in an agent shell (an agent env marker such as `CLAUDECODE`, an agent process above it, or a process tree it cannot read) the terminal prompt is off. With no dialog answer either, `set` exits 3, changes nothing, and prints the command for the owner.
- **Ceiling**: each limit stops at 4x its default (40, 100000000, 8, 160). A value above it is refused before anyone is asked. A hand-edited value above it is ignored and the default applies.
- **Where it goes**: an approval saves `~/.config/dotfiles/guard-limits.env` (mode 600), then runs `run_after_claude-settings-env.sh`, which writes the values into `~/.claude/settings.json`. The save takes a lock, reads the file again and changes only the approved names, so two open dialogs do not undo each other. Later applies keep them. `claude.env_pins` checks against the approved values.
- **Log**: each proposal and its decision is one line in `~/.local/state/dotfiles/guard-limits.log` (time, id, decision, key names and numbers only). `dotfiles guard-limits log` prints it. If the dialog closes after 10 minutes without an answer, the log shows `decision=refused-timeout`. Choosing **Deny** logs `decision=denied-dialog`. Both leave the limits unchanged and exit 1.
- **No hand edits by agents**: the `block-guard-limits-edit` hook refuses an agent `Edit`, `Write` or `MultiEdit` of `guard-limits.env` or `guard-limits.log`, and a shell command that names either file and writes (a redirect, `cp`, `mv`, `tee`, `sed -i`, an interpreter). The refusal names `dotfiles guard-limits set`. Reading the files still works. [Details](agent-hooks.md#block-guard-limits-edit-dotfiles-hook).
- **Check**: `dotfiles guard-limits check` replays the `decision=approved-*` log lines from the defaults and compares the result with the file. It exits 1 and names each key whose value no approval gave. A default value or a missing file passes. The doctor check `claude.guard_limits_approved` runs it and warns; it has no auto-fix.
- **Limits of the gate**: it stops an agent that follows the rules. A process that runs as the owner can still write any file, so the ceiling is also enforced when the values are read. In CI, or with `DOTFILES_GUARD_LIMITS_NO_DIALOG=1`, the dialog is off; this can only refuse.

`tests/dotfiles-guard-limits.bats` simulates process trees and dialog replies without opening a macOS dialog. It runs the real `claude.env_pins` check against approved values and detects drift in `settings.json`. It also runs the real `claude.guard_limits_approved` check against approved, refused and hand-edited files. `tests/agent-hooks-block-guard-limits-edit.bats` covers the hook.

## Kimi Code plan in OpenCode

OpenCode Desktop (cask `opencode-desktop`) and the `opencode` CLI run Kimi through the built-in `kimi-code-plan-global` provider (endpoint `https://api.kimi.ai/coding/v1`, billed to the Kimi Code membership). The desktop cask is opt-in: run `dotfiles config set opencode_desktop true` and then `dotfiles apply`. A failed optional cask install does not stop apply. agentbrew syncs the same rules, skills, commands, and MCP servers (memory included) to OpenCode as to Claude Code.

Use `oc` to open OpenCode. Version 2 uses its own authenticated shared
service; version 1 keeps the existing local attach path. On the next
`dotfiles apply`, the obsolete version 1 launch agent is removed for version 2.
The local-AI doctor checks the matching service and its API. An unrecognized
major version fails instead of guessing an interface. `oc --dir <path>` opens
a project, and `oc run --dir <path> <prompt>` runs in that project. Global
options may precede `run`. The `oc` executable also works in
noninteractive shells when the dotfiles `bin` directory is on `PATH`. It takes
precedence over another program named `oc` when that directory comes first.
The launcher and doctor prefer the managed `~/.opencode/bin/opencode` install,
then fall back to the executable on `PATH`.
If the version is unknown or macOS cannot unload the old job, apply preserves
its existing configuration and reports the failure.

1. Buy the Kimi Code plan and create a key in the Kimi Code Console. A platform API key bills per token instead.
2. Store the key: `opencode auth login` (pick Kimi Code Plan). For headless or LaunchAgent runs, also save it to the Keychain: `security add-generic-password -a "$USER" -s kimi-code-api-key -w`.
3. Check: `opencode auth list` shows the Kimi Code Plan.
4. GUI: open OpenCode Desktop and pick `Kimi Code Plan / k3.1-pro-highspeed` for goal work. The ordinary model default stays local.
5. Headless run: `opencode run -m kimi-code-plan-global/k3.1-pro-highspeed --dir <path> "<goal>"`.
6. Remaining subscription quota: run `kimi-usage`, or type `/kimi-usage` in an agent. It reads `https://api.kimi.com/coding/v1/usages` with the same environment or Keychain credential and prints only quota fields. Weekly limits appear first when the plan reports them; reported 5-hour and monthly windows are also shown. If no weekly limit is reported, it says so instead of inventing a weekly total. For worker dispatch, `/kimi-usage` pairs each reported percentage with its reset time. Wait for all windows below 10% to reset before assigning a new task.

   If Kimi omits the used count, the tool subtracts the remaining units from the 5-hour limit. If the limit is missing, it prints `no 5-hour limit reported`.

   Add `--forecast` to compare the current 5-hour average burn rate with the reset time. The estimate requires a valid reset time. It accepts UTC timestamps with or without fractional seconds. The tool does not forecast monthly usage.

Gaps against Claude Code: Claude Code hooks (agentbrew PreToolUse gates) do not run in OpenCode, so the git and gh wrappers in `bin/` are the only backstop.

## Kimi Code in Orca

Orca runs Kimi chats over ACP (`kimi acp`). Do not start Kimi's native goal mode (`CreateGoal`, or "Set the goal: …" / `/goal` prompts that trigger it) inside an Orca chat: goal-continuation turns cannot be cancelled or steered over ACP (`turn.agent_busy`), and Orca silently retries them forever instead of delivering follow-ups. `agent-hooks/kimi-orca-goal-guard.sh` blocks `CreateGoal` and `UpdateGoal` (`active`) only when `ORCA_STRUCTURED_SESSION=1` or `ORCA_AGENT_SESSION_ID` is set, so Orca chats stay steerable. Run unattended goals in a terminal `kimi` session. See [agent-hooks.md](agent-hooks.md#kimi-orca-goal-guard-dotfiles-hook).
