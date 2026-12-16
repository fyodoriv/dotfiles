---
description: Research a URL, product name, or text and file evidence-backed tasks in the tooling repos
argument-hint: "<url | product name | text>"
---

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

**Portable agent acceptance:** Use the same CLI handlers in Claude Code and
ChatGPT Work/Codex. Before context-dependent work, use configured shared memory:
`get_bootstrap_profile`, then semantic `memory_search`. If configured recall
fails, report **shared memory unavailable** and the failed tool. Do not claim
context-dependent readiness. If memory is unconfigured, state that scope.
Deterministic CLI actions stay local and need no model. Do not copy OAuth,
credentials, privacy choices, schedules, or private records between hosts.
Save only non-sensitive reusable decisions through the memory session tool.

# Research URL / Product to Tooling Tasks

Take one raw input string. It may be:

- a direct URL;
- prose containing one or more URLs;
- a product, library, tool, paper, or technique name with no URL.

Research the source deeply, compare it against the user's active tooling repos, then file GitHub issues only where there is concrete evidence-backed fit. The command succeeds even when the result is zero filed tasks.

## Canonical target repos

Consider exactly these repos unless the user explicitly names more:

| Repo | Path | Fit boundary |
|---|---|---|
| `dotfiles` | `~/apps/tooling/dotfiles` | macOS/dev-machine config, shell/git wrappers, launchagents, doctor checks, agent-tool bootstrap. |
| `agentbrew` | `~/apps/tooling/agentbrew` | Cross-agent sync for skills, MCP servers, rules, commands, hooks, agents, instructions, catalogs. |

Do not silently expand the target list. If the source appears relevant only to another repo, say so in the summary and skip filing unless the user approves that repo.

## Iron rules

1. **No padding.** Consider every target repo, but file a task only when the fit is Strong or Modest. A clear skip reason is better than a weak task.
2. **Every filed task needs repo file:line evidence.** Cite the source URL or product research evidence plus the local repo file and line that proves the gap. If you cannot produce local file:line evidence, skip.
3. **Read-only until filing.** Research and repo assessment are read-only. The only write is a task issue after the fit and duplicate checks pass. Never edit files, stage changes, or open a PR to file a task.
4. **One task per repo per invocation.** If one repo has several possible ideas, file the highest-value one and put the rest under an explicit "Out of scope / future candidates" sentence in the task body.
5. **Respect repo rules.** Read each repo's `AGENTS.md` and `Agentfile.yaml`. Both canonical repos use `task_backend: github-issues`. Use the declared `repo` and priority rules. Stop for that repo if the backend or destination does not match.
6. **File and verify.** Use `gh issue create --repo "$repo" --label tasks.md --label priority/P2` with the title and body from Phase 3. Replace P2 with the selected priority. Verify the returned issue URL and labels before reporting success.
7. **Standing delivery approval for this command.** The user has approved this command to create task issues in the two canonical repos. Only when maintaining this command’s own source and evals may you also commit, push, open PRs, merge, and deploy/sync under this approval. The approval excludes destructive git, force/history rewrites, protected-branch direct pushes, package releases, public comments/reviews, Slack/Jira/email messages, secrets, and production data changes. File in other repos only when the user explicitly names and approves them.

When `/research-url` is active, read and follow **`~/apps/tooling/dotfiles/docs/research-url-reference.md`** end-to-end (Phases 0–4, summary format, anti-patterns, examples). Execute without re-prompting unless repo-local rules block task filing.

<!-- turbo -->

Quick index (detail in reference): normalize input → research source → repo fit → draft tasks → file and verify issues → summary.
