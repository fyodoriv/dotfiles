# Agentbrew Setup and Recovery

Agentbrew owns AI agent configuration: MCP servers, skills, rules, commands,
and generated agent files. Dotfiles owns the declaration in
[`Agentfile.yaml`](../Agentfile.yaml), the shell environment that exposes AI
tools, and doctor checks that verify the sync is healthy.

Use this guide when onboarding a teammate, enabling AI tooling on a new Mac, or
recovering from an `agentbrew sync` failure.

## What Gets Managed

| Source | Owner | Target |
|--------|-------|--------|
| `Agentfile.yaml` | dotfiles | Declarative list of MCP servers, skills, sources, and shared rules |
| `config/agentfile-owner-rules.yaml` | dotfiles | Owner-only session instructions, and the skill that they name (`quota-sprint`). At session entry, agents read `~/.config/agentbrew/owner-rules/workflow.md` for the short status rules, Orca worker waiting and pre-merge review, shared memory, and feedback for shared tools. Before reporting a wait or asking for action, read the full judge checklist in [status-lines.md](../dot_config/agentbrew/owner-rules/status-lines.md). Chezmoi installs both files from `dot_config/agentbrew/owner-rules/` on the owner's machine only: `.chezmoiignore` skips `.config/agentbrew/owner-rules` when `owner_machine` is false, so a guest home has no such folder. Keeping these procedures outside the inline rules saves space in the deployed rules file. `dotfiles apply` merges this layer into `~/.config/agentbrew/Agentfile.yaml` only when `owner_machine` is true (or `DOTFILES_OWNER_MACHINE=true`), so a new user's agents get only the general rules in `Agentfile.yaml`. The sync script and the `agentbrew.global_agentfile_in_sync` doctor check both get this layer from `lib/agentfile-layers.sh`, so they cannot drift. `tests/stranger-readiness.bats` checks the pointer in the owner's merged Agentfile, the rule text in the deployed `workflow.md`, and that a guest render has no `owner-rules/` folder. The affected-test gate may skip that file when you move rule text, so update it with the other owner-rule tests. |
| `~/.config/dotfiles/Agentfile.local.yaml` | you | Optional, untracked Agentfile layer for this Mac only, for example an extra MCP server. See [Add an MCP server on one Mac](#add-an-mcp-server-on-one-mac). |
| `~/.config/agentbrew/state.yaml` | agentbrew | Local registry of installed items and detected agents |
| `~/.claude/` | agentbrew or the agent | Generated agent config; do not edit by hand |
| `~/.zshenv.secrets` | you | Settings shared by all shells |
| `~/.config/agentbrew/hooks-overlay/manifest.yaml` | you, plus dotfiles | Per-machine hook overlay. Your `disabled:` list and unrelated comments stay. The modify template adds missing owner-workflow hooks (`gh-pr-body-requires-docs`, `perf-task-review`, `poll-loop-hint`, `no-home-crawl`, and others) only when `owner_machine` is true. It also removes the retired `usage-tip` and `async-human-comms-blocks` IDs from existing enabled lists and refuses to restore it through a custom override. This retires usage-tips and the unused communication-file guard, not ordinary compaction. List a supported hook under `disabled:` to opt out on one machine. |

For app, tool and UI work, the workflow points to the owner's existing
`owner-rules/app-building.md`. Keep that full guide in place. Dotfiles does
not install or overwrite it. When switching to this workflow, remove the old
app summary from the local shared rules so agents read the summary once.

Configs that predate `owner_machine` keep the owner layer, hooks and the
workflow file they reference. New guest configs set `owner_machine: false`,
which skips all three. Set that value explicitly on an older guest Mac.

When endpoint policy blocks the Node publisher, apply and the later
`dotfiles update` refresh both skip agentbrew unless an approved Node or
publisher exception is available. Update continues to packages and doctor.
An approved agent Node changes the refresh PATH only for that phase.

The owner-only layer points to Agentbrew shared rules for delivery and org
routing. The shared rules name the hooks that check delivery so the owner
layer only needs to state where its standing approval applies.

The owner overlay guards Git staging, commit checks, screenshots, PR text,
agent tests and skill evaluations. After `dotfiles apply` and `agentbrew sync`,
check the seven Bash hooks without printing any commands. Expect one
registration per hook unless you opted out on this Mac.

```sh
for id in no-commit-no-verify no-git-add-all no-binary-screenshots \
  gh-pr-agent-artifacts-require-tests gh-pr-skill-requires-evals \
  gh-pr-body-no-review-response gh-pr-body-related-prs-not-first; do
  jq -r --arg id "$id" '
    [.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]
     | select(.type == "command" and (.command | endswith("/" + $id + ".sh")))]
    | "\($id) \(length)"' ~/.claude/settings.json
done
```

The overlay also turns on `reset-watch`, once agentbrew ships it. At the
start of a session it looks at a public page for an announced early Codex
reset, at most every 6 hours, and prints one line only while a reset is
announced. It sends no account data. Add `reset-watch` under `disabled:` to
opt out on this Mac.

Leave `git-commit-conventional`, `git-strip-agent-attribution` and
`no-force-push-protected` out of the overlay. Git hooks and
`block-dangerous-git` already cover them. `no-cross-workspace-publish`
conflicts with standing PR approvals. The ten retired judge hooks stay off
pending [Agentbrew's local model work](https://github.com/fyodoriv/agentbrew/issues/1389).

If `enabled:` has an inline list with entries, the renderer adds missing
owner hooks inside that list. Entries under `disabled:` still take precedence.

The shared rules ask agents to measure iteration time, use affected checks, bind relevant external state without exposing values, and keep the required final gate. While local checks wait, agents continue independent work and can use green hosted CI for equivalent checks on the current change and target base. Checks that require the local machine still need their own results.

### Agent time skills

agentbrew's perf hooks are on by default, so `dotfiles apply` needs no hook
overlay change for them. The two skills that read the perf data are not
default on a machine with an Agentfile, so `Agentfile.yaml` lists them under
`skills:`:

- `perf-review` (agentbrew): reads `agent-perf.mjs report` and turns real
  speedups into tasks.
- `session-report` (official plugin): tokens, cache, and active hours. The
  checkup runs its analyzer with `--json --since 7d` and reads only the
  `overall` totals, never the prompt list.

Check them with `ls ~/.claude/skills | rg 'session-report|perf-review'`.
README "Agent time metrics" explains how to read the numbers.

If generated config looks wrong, update `Agentfile.yaml` or agentbrew state and
sync again. Do not patch generated files directly; the next sync will overwrite
them.

After an `Agentfile.yaml` edit, `make check` parses the file as YAML
(`tests/agentfile.bats`, with `yq` or the system Ruby) and runs only the tests
that read it. It skips the install e2e: the e2e never runs agentbrew, so it
never reads the Agentfile.

## Use the terminal Codex setup in Orca

In Orca 1.4.221 or later, choose **System default** for Codex. If
`orca account select --help` lists Codex, you can also run
`orca account select --agent codex --account system`. Restart existing panes.
This account shares terminal Codex settings. Leave Orca's legacy runtime
home alone. Check launch overrides if the model or reasoning effort differs.

For repositories that must stay untrusted, set **Agent Folder Trust** to
**Let agents ask** before launching Codex. Otherwise Orca can override a
trust refusal. Trusting the workspace root alone does not cover each checkout.
Compare `/mcp`, `/skills` and `/status` in both terminals in the same worktree.

See [Orca setup](orca.md) and
[Orca's Codex account guide](https://github.com/stablyai/orca/blob/main/docs/site/content/docs/agents/codex.mdx#system-default-vs-extra-accounts).

## Add an MCP server on one Mac

Use the local layer when one Mac needs an MCP server (or a skill or rule)
that the shared `Agentfile.yaml` does not list. For example, `figma` was
removed from `Agentfile.yaml` on 2026-10-13 because it was unused, but one
Mac may still want it.

1. Create `~/.config/dotfiles/Agentfile.local.yaml` (or
   `$XDG_CONFIG_HOME/dotfiles/Agentfile.local.yaml`). It is a normal
   Agentfile, outside the repo, and never committed:

   ```yaml
   mcp:
     - figma
   ```

2. Run `dotfiles apply`. The sync merges the layers in this order: the
   shared `Agentfile.yaml`, plugin Agentfiles, the owner rules (owner
   machines only), this local file, and this Mac's model override. For
   list keys (`mcp:`, `skills:`, `sources:`, `aiderReadSkills:`,
   `skillDirectories:`, `workSteps:`, and so on), each layer adds its
   entries, and an MCP entry with the same name replaces the earlier one.
   - The local file may not hold `hooks:`, also not through a YAML anchor
     or merge key (`<<: *base`). In agentbrew's merge, a hook replaces
     every earlier hook with the same event and matcher, so one local
     `Bash` hook would drop the shared `bash-hooks.sh`, which runs
     `block-dangerous-git.sh` and the other Bash guards. A company
     plugin's Agentfile may add to the shared layer but never take from
     it (hooks, `excludeAgents:`, shared MCP servers, `recommended:`, `skillsOff:`); apply skips one that
     would ([plugins.md](plugins.md#extension-points)). This local file may
     use `excludeAgents:`, because it is your own choice on this Mac. Taking
     an agent out of `excludeAgents:` again does not bring it back by
     itself: agentbrew marks it not detected and only `agentbrew init`
     detects it again. The doctor check `agentbrew.installed_agents_synced`
     names such an agent. To ignore an installed agent on purpose, list it
     under `excludeAgents:` here (the owner's Mac does this for
     `openhands`), and the check skips it.
   - Before the merge, agentbrew reads the file alone with its own parser.
     A file it cannot read (bad YAML, a duplicate key, an unknown `!tag`,
     a second `---` document) or one whose result has hooks is skipped
     with a warning that names the problem. The other layers still sync.
     If the check itself cannot run (no temp file), the file is skipped
     too: it is never trusted unchecked.
   - With mikefarah `yq` installed (the Brewfile has it), apply also warns
     about a list key written as a single value (for example
     `mcp: figma`; write `mcp:` then `- figma`), a `rules:` that is not
     text, a `jira_project:` that is not a project key such as `PROJ`, and
     a key agentbrew's merge does not use. agentbrew ignores those keys.
   - `skillsOff:` is a map of skill name to reason, or a list of skill
     names. agentbrew refuses the whole file for any other shape, so apply
     skips the local file.
3. Check: `dotfiles doctor --module agentbrew`.
   `agentbrew.local_agentfile_valid` names the first problem in the local
   file, and says "checked with yq only" when the doctor finds no agentbrew
   that can merge. The `agentbrew.global_agentfile_in_sync` check builds the same list from
   `lib/agentfile-layers.sh`, so it passes. An entry added by hand to
   `~/.config/agentbrew/Agentfile.yaml` still fails it: that file is
   generated, and the next apply overwrites it.

`dotfiles apply --if-changed` (and plain `dotfiles`) also run the full apply
after you edit the local file, because the last-apply record includes its
hash (`lib/apply-state.sh`). To remove the server, delete its line (or the
file) and run `dotfiles apply` again.

Rules for what goes where:

- Every machine needs it, and it works for a fresh user without company
  login or network: add it to `Agentfile.yaml`.
- A company or team needs it (company login, internal network, paid
  entitlement): add it to the company plugin's Agentfile
  (`contributes.agentbrew`, [plugins.md](plugins.md)), never to
  `Agentfile.yaml`.
- Only this Mac needs it: use the local file. It can name servers that need
  a login, because it never leaves the Mac. Keep tokens in Keychain.

## First-Time Setup

1. **Install dotfiles with AI tooling enabled.**

   During `chezmoi init`, answer `true` for `use_ai_tools`. To enable it later:

   ```bash
   $EDITOR ~/.config/chezmoi/chezmoi.yaml
   dotfiles apply
   ```

   Open a new terminal so `~/.zshrc.ai-tools` and `~/.zshenv` are loaded.

2. **Install agentbrew.**

   If your team already has a local checkout at `~/apps/agentbrew`, dotfiles can
   use that checkout during `dotfiles apply`. For normal teammate setup, install
   the CLI:

   ```bash
   npm install -g agentbrew
   agentbrew init
   ```

   Dotfiles also ships a real `bin/agentbrew` shim for machines with a local
   checkout at `~/apps/agentbrew` or `~/apps/tooling/agentbrew`; it works in
   non-interactive shells and launch agents, not just interactive zsh.
   `agentbrew init` detects installed agents such as Claude Code and Codex
   config directories.

3. **Configure MCP credentials.**

   For GitHub and Jira, configure the server to run through
   [`dotfiles-mcp-launch`](../README.md#mcp-credentials). Remove the token
   from the server's inherited env mapping. The launcher reads it from
   Keychain when the server starts. Avoid wizard options that write token
   exports to `~/.zshenv.secrets`. Every zsh reads that file.

4. **Sync the canonical Agentfile.**

   ```bash
   dotfiles apply
   ```

   The lifecycle script merges `~/apps/dotfiles/Agentfile.yaml` plus any
   configured overlay Agentfile into `~/.config/agentbrew/Agentfile.yaml`, then
   runs `agentbrew sync --agentfile ~/.config/agentbrew/Agentfile.yaml` when the
   installed `agentbrew` supports `agentfile merge`. Older agentbrew releases
   fall back to syncing the base Agentfile first and the overlay Agentfile with
   `--no-prune`. Merge or sync failure is non-fatal so shell and git setup can
   still finish.

   Apply and doctor use the same CLI for plugin layer checks. They follow
   the `agentbrew` executable link to the package catalog.
   If the command is missing from `PATH`, the script uses the local checkout.
   Layer checks, merge and sync accept spaces in the Node or tsx script path.

5. **Verify health.**

   ```bash
   agentbrew status
   dotfiles doctor --module agentbrew
   ```

   `agentbrew status` shows drift and generated-config health. The dotfiles
   doctor module checks that agentbrew is available, state exists, the global
   Agentfile was generated, the global Agentfile still matches the
   dotfiles/overlay merge when the installed CLI can compute it, and registered
   MCP servers have the required env vars.

## Credential Prerequisites

Optional MCP servers may need these local credentials:

| Server | Required values | Setup command |
|--------|-----------------|---------------|
| Atlassian | `JIRA_URL`, `JIRA_USERNAME`, `JIRA_API_TOKEN` | `dotfiles-mcp-launch --secret JIRA_API_TOKEN=keychain:jira-api-token -- <server>` |
| Jenkins | `JENKINS_URL`, `JENKINS_USER`, `JENKINS_API_TOKEN` | `agentbrew setup jenkins` |
| Google Drive | OAuth browser approval for the local MCP checkout | Follow the Google-Drive MCP setup prompt |

Store tokens in a secret manager. Never commit
tokens to `Agentfile.yaml`, generated agent config, docs, or tests.

## Recovery Playbook

### `agentbrew sync` Fails During `dotfiles apply`

Run the sync directly so you can see the full error:

```bash
dotfiles apply
agentbrew status
dotfiles doctor --module agentbrew
```

If `agentbrew` is not on `PATH`, first make sure dotfiles' `bin/` directory is
on `PATH` and that a local checkout exists at `~/apps/agentbrew` or
`~/apps/tooling/agentbrew`. The shim should make this work:

```bash
command -v agentbrew
agentbrew status
```

If there is no local checkout, install the packaged CLI with
`npm install -g agentbrew`.

When the doctor warns that the PATH runtime lacks checkout hooks, follow
its command to run sync through the Dotfiles checkout shim. The command
then verifies Claude Code hook drift. A `driftCount` of `0` confirms the
sync. To use that same runtime for later shell commands, put the Dotfiles
`bin/` directory before the packaged CLI on PATH.

After fixing the CLI or manifest error, rerun `dotfiles apply` so chezmoi and
agentbrew agree about the generated state.

### MCP Server Reports Missing Credentials

Run `dotfiles doctor --module agentbrew`. For GitHub or Jira, check the
server's Keychain item and [launcher arguments](../README.md#mcp-credentials).
Run `dotfiles apply` after correcting the configuration.

### Generated Config Keeps Drifting

Generated files under agent directories are outputs, not source. Rebuild them
from agentbrew instead of editing them:

```bash
agentbrew status --fix
dotfiles apply
dotfiles doctor --module agentbrew
```

If this Mac has a Claude model override and its settings are stale, the doctor
check `agentbrew.claude_model_in_sync` fails. Its fix is
`dotfiles-agentfile-resync`, which queues a sync even when the global Agentfile
already matches the merge. The sync reads the same checkout as the check, even
when `CHEZMOI_SOURCE_DIR` names another one. While that sync runs, the doctor
says "queued"; run it again after the sync ends. A `claude-code` entry in
`modelOverrides` turns this check off. See
`~/.local/share/dotfiles/logs/agentbrew-sync-fix.log`. If that file cannot be
opened, the sync runs without a log.

If `~/.config/agentbrew/state.yaml` appears corrupt after an interrupted sync,
back it up before rebuilding:

```bash
cp ~/.config/agentbrew/state.yaml ~/.config/agentbrew/state.yaml.bak
agentbrew init
dotfiles apply
```

Do not delete generated agent directories as a first step. They may contain
agent-owned preferences outside the agentbrew-managed sections.

### A Scratch-HOME agentbrew Run Replaced This Mac's Jobs

A scratch `HOME` does not isolate launchd. `agentbrew init` or `agentbrew
sync` run with a scratch `HOME` loads its LaunchAgents (`com.agentbrew.check`,
`com.agentbrew.mcp-memory`, and others) into this Mac's real launchd domain.
That replaces the real jobs with copies whose plist and `HOME` are in the
scratch folder. When the folder is deleted, the jobs break; for example, the
memory MCP server stops answering. Check:

```bash
launchctl print "gui/$(id -u)/com.agentbrew.mcp-memory" | grep -m1 'path ='
```

A path under `/var/folders` or another scratch folder is the sign. Fix each
such job from its real plist:

```bash
launchctl bootout "gui/$(id -u)/com.agentbrew.mcp-memory"
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.agentbrew.mcp-memory.plist
```

To run agentbrew in a scratch `HOME` (tests, experiments), set
`AGENTBREW_NO_AUTO_SYNC=1` and put a `launchctl` stub first on `PATH`, as
`real_sync` in `tests/plugin-agentfile-hooks.bats` does. Run it from a scratch
folder too: a sync also applies an `Agentfile.yaml` in the working folder.

## Team Rollout Checklist

- Enable `use_ai_tools: true` only for teammates who want AI agent integration.
- Run `agentbrew init` before the first `agentbrew sync`.
- Check the [credential prerequisites](#credential-prerequisites) for each MCP server.
- Verify with `agentbrew status` and `dotfiles doctor --module agentbrew`.
- Keep all shared agent changes in `Agentfile.yaml`; never copy generated files
  between machines.

## Hook routing

`Agentfile.yaml` keeps the Shell and Task PATH handlers and the SessionStart
PATH helper scoped to `claude-code`. The session helper returns a legacy
environment response and may sign local helper binaries. Native Codex uses
the supported Bash handler instead. Its Bash policies remain available.

Agentbrew filters these entries before writing each agent's hook file. Its
module-run sync state retains all six dotfiles handlers for Claude Code and
three Bash handlers for Codex. With the PR documentation policy enabled,
Codex receives four supported handlers. The routing regression uses the real
Agentbrew parser, filter, and sync into a scratch HOME. It does not run hooks.
