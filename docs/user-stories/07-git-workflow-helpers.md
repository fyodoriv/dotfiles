# User Story: Git Workflow Helpers

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

Follow the [agent workflow acceptance](README.md#agent-workflow-acceptance) before context-dependent work.

> Create PRs, hotfixes, and code reviews — one command each, no ceremony.

**Metric:** Git helper runs (`pr`, `hotfix`, `review`) in the last 30 days — see [docs/metrics.md](../metrics.md#metrics).

**Tests:** tests/pr.bats, tests/hotfix.bats, tests/review.bats. Unit bats only (accepted push back: `pr`, `hotfix`, and `review` need GitHub).

## Create a PR

```bash
pr "feat: add login flow"   # commit, push, draft PR via gh
pr                           # uses last commit message as title
```

Stages tracked changes (`git add -u`), commits, pushes, and creates a draft PR via `gh pr create --draft` (or opens the existing PR in your browser if one already exists). Refuses to run from `main`/`master`.

## Agent delivery in tooling repos

For any git repo under `~/apps/tooling`, an agent-owned change is complete only after the agent has run relevant verification, committed the scoped files, pushed the feature branch, opened a PR, watched/read CI, and merged the PR once checks are green. Stopping at "verified but uncommitted" or "PR opened" is incomplete unless a blocker is documented.

## Hotfix from Main

```bash
hotfix "fix: resolve crash on startup"
```

Asks origin for its current default branch, even when the local `origin/HEAD` points elsewhere. It fetches that branch and creates `hotfix/fix-resolve-crash-on-startup` from the fetched commit. If origin has no default, the command stops before moving your work.

`hotfix` restores stashed work on the new branch. If the restore conflicts, it exits with status 1 and keeps the conflicted files and the stash. Run `git status` to find the files. Resolve the conflicts before running `pr`.

## Review a PR

```bash
review 123    # checkout PR #123, list changed files, prompt to run tests
review        # list open PRs to pick from
```

Checks out the PR branch, lists changed files, then prompts before running the test suite (`make test` or `npm test`) and before opening the PR page in your browser. Press `n` (or wait 30s) to skip either step.

## Other Helpers

| Command | What it does |
|---------|-------------|
| `new-project <template> <name>` | Scaffold a project (templates: `react`, `node`, `lib`, `python`) with `git init` + `.gitignore` |
| `note [text]` | Quick timestamped notes (daily files in `~/.notes/<date>.md`) |
| `timer <duration>` | Pomodoro-style timer with notification |

## Files Involved

| File | Purpose |
|------|---------|
| `bin/pr` | PR creation helper |
| `bin/hotfix` | Hotfix branch workflow |
| `bin/review` | PR checkout + review |
| `bin/new-project` | Project scaffolding |
| `bin/note` | Quick notes |
| `bin/timer` | Timer utility |
