# Research URL — workflow reference

## Phase 0 — Normalize input

1. Capture the full `$ARGUMENTS` string. If empty, ask for one URL, product name, or text snippet.
2. Extract URLs from the input. If URLs exist, treat them as primary sources.
3. If no URL exists, use web search with simple focused queries:
   - `<product name> official`
   - `<product name> GitHub`
   - `<product name> documentation`
4. If the name is ambiguous after search, ask one clarifying question and recommend the most likely target.
5. If the user supplied prose with several URLs, cap primary sources at the three most substantive links unless it is an aggregator/newsletter, where Phase 1.5 applies.

## Phase 1 — Research the source

For each primary source:

1. Fetch or open the URL with the available web/browser tooling. For dynamic pages, use browser automation rather than declaring it blocked. For SSO-gated pages, use isolated SSO browser handling.
2. Identify the content shape:
   - tool/library/repo;
   - docs/tutorial;
   - paper/spec;
   - incident/postmortem;
   - aggregator/newsletter/link roll;
   - discussion thread.
3. For tool/library/repo sources, verify install path, license, runtime requirements, last release/activity, and whether it is a CLI, MCP server, skill, command, hosted API, or methodology.
4. For papers/specs, read abstract/intro and related work to identify what is genuinely new.
5. For discussion threads, read high-signal comments about failure modes, limits, and competing tools.
6. Write private working notes with:
   - what this concretely is;
   - the problem it solves;
   - the cheapest test against the user's tooling stack;
   - maturity/red flags;
   - likely target repos, if any.

## Phase 1.5 — Follow inner links for aggregators

For newsletters, digests, link rolls, and other aggregators:

1. Identify up to eight substantive items. Prefer CLI tools, MCP servers, agent skills, harnesses, sandboxing patterns, workflow methods, specs, or reproducible techniques.
2. Fetch each item's underlying source. Never decide from the aggregator blurb alone.
3. Skip marketing-only blurbs, funding/news announcements, opinion posts without a concrete technique, and gated sources that cannot be verified.
4. Before treating a tool as new, run the Phase 3 duplicate check for its name and aliases in each target repo.

## Phase 2 — Repo fit assessment

Assess the two repos in this order:

1. `dotfiles` — does this improve machine bootstrap, doctor checks, shell/git safety, browser/tool setup, or agent-tool lifecycle?
2. `agentbrew` — does this belong as a cross-agent sync/catalog/deployment capability, or as a command/skill/source pattern? Prefer "curate/wrap" over "host/absorb".

For each repo, produce one verdict:

- **Strong fit** — repo file:line evidence proves a real gap and the task is small enough to file now.
- **Modest fit** — evidence shows adjacency but the right next step is a spike with explicit absorb/defer/reject outcomes.
- **Skip** — weak fit, policy conflict, duplicate existing task, no local file:line evidence, or source is too immature.

## Phase 3 — Check for duplicates and draft tasks

For each Strong or Modest fit:

1. Read the repo's `AGENTS.md` and `Agentfile.yaml`. Confirm `task_backend: github-issues` and set `repo` to the declared owner/repo for the intended target. If either check fails, report the blocker and skip that repo.
2. Search open and closed tasks for the product name and each alias. Also check docs and catalogs. Skip duplicates. If the search fails, report the blocker and do not file.

   ```sh
   gh issue list --repo "$repo" --label tasks.md --state all --search "$term in:title,body"
   ```

3. Draft one issue in the local task format. Use a descriptive title and choose one priority from P0 through P3. Include:
   - ID (unique kebab-case), Tags, Details, Files, and Acceptance.
   - The source URL, local file:line evidence, why the gap matters, and out-of-scope candidates.
   - Hypothesis, Measurement (runnable command), numeric Success and Pivot thresholds, a primary-source Anchor, and an in-use metric.
4. Check the public title and body for private data. Include the required attribution footer. Do not publish if a check fails.

## Phase 4 — File and verify issues

For each approved draft, use the selected priority in place of P2. Supply the draft as data through standard input.

```sh
printf '%s\n' "$body" | gh issue create --repo "$repo" --label tasks.md --label priority/P2 --title "$title" --body-file -
```

Use the returned URL as `issue_url`:

```sh
gh issue view "$issue_url" --json url,title,labels
```

Confirm the target repo, title, `tasks.md` and selected priority label. Report the URL and any mismatch. If creation or verification fails, report the error and any known URL. Check for an existing issue before retrying to avoid duplicates. Never fall back to file edits or a PR.

## Summary format

Always end with:

```text
Source: <input> — <one-line researched synopsis>

Per-repo verdicts:
  dotfiles  → <filed | blocked | skipped — reason>
  agentbrew → <filed | blocked | skipped — reason>

Tasks filed:
  <repo>: <issue URL> — <title>
  ...

Verification:
  <repo>: <verified labels or blocker>
```

If zero tasks were filed, give a skip reason or blocker for each repo and stop. Zero tasks is a valid outcome when the research does not clear the evidence bar.

## Anti-patterns to refuse

- Filing tasks from an aggregator blurb without fetching the underlying source.
- Filing "consider adopting X" with no local file:line evidence.
- Adding one task to every repo just because every repo was considered.
- Re-filing an already tracked product or idea.
- Adding code changes while researching; this command files tasks, not implementations.
- Treating a web UI as human-blocked before trying browser automation.
- Publishing outside the canonical target repos, force/history-rewriting, protected-branch pushing, or posting public comments/reviews by relying on the standing delivery approval. Task filing authorizes only issue creation in the approved repos.

## Invocation examples

```text
/research-url https://example.com/tool
/research-url "look into mempalace and add tooling tasks if it fits"
/research-url "This post says https://example.com/blog/agent-sandbox prevents runaway agents"
```
