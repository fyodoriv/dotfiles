# Dotfiles constitution (full text)

This text moved here from `AGENTS.md` so the always-loaded file stays short. `AGENTS.md` keeps a summary and links here. The text is unchanged.

## Rules for Editing

These are the dotfiles constitutional rules: the repo-local projection of
the archived orchestrator constitution and agentbrew's global agent rules. They do
not redefine agentbrew; they map those rules onto dotfiles-owned
surfaces (`home/*`, `bin/*`, `modules/*/doctor.sh`, `.chezmoiscripts/*`,
`Agentfile.yaml`, docs, tests, and git hooks). Numbering starts at 0 to
preserve the long-standing GET rule. Rules 11-13 are the explicit imports
from that constitution.

0. **GET, don't IMPLEMENT.** Before writing any new script, lint, doctor module, or workflow, ask "how do I GET this outcome?" — not "how do I implement this in dotfiles?" Decision order: (1) GET it (install / call existing tool); (2) WRAP it (small adapter); (3) CONTRIBUTE upstream; (4) ABSORB only when 1-3 are blocked. Pair every new module with a "Replace? Relocate?" research [issue in the task queue](#task-queue). Concrete examples: `lefthook` is wrapped (don't reinvent git-hook runners); `chezmoi` is wrapped (don't reinvent dotfile templating); the `bats` test framework is delegated (don't reinvent bash testing). When you must IMPLEMENT, the new code is small, lives under a clear path, and is designed to be extractable to OSS from day one. **Agentbrew counterpart**: `templates/AGENTS.md` § "Reuse before implementation" and `VISION.md` § "Strategy: delegate, contribute, absorb". **Orchestrator-constitution anchor**: `vision.md` rule #1 "Don't reinvent the wheel". **Gate/status**: advisory-only decision discipline today; `bin/add-task` checks the required fields when filing the issue, but no deterministic GET-evidence lint exists in dotfiles yet.

1. **Prefer the modern CLI cohort over POSIX defaults** in all scripts and ad-hoc commands — `fd` over `find`, `rg` over `grep`, `sd` over `sed`, `xh` over `httpie`/`curl` (for JSON APIs), `bottom`/`btm` over `top`/`htop`, `dust` over `du`, `procs` over `ps aux`, `bandwhich` over `nettop`, `hexyl` over `xxd`, `tealdeer` over `man`-snippets, `glow` over `cat README.md`, `git-absorb` over `git commit --fixup`+`rebase --autosquash`, `git-cliff` over hand-curated CHANGELOGs. Every entry is installed via this repo's profile Brewfiles. Fall back to POSIX tools only when (a) `command -v <modern-tool>` returns nothing, (b) you're editing a strictly-POSIX `/bin/sh` script for portability, or (c) you're scripting against a CI / customer environment where the modern tool isn't guaranteed. **Agentbrew counterpart**: none; this is dotfiles-local tool policy. **Anchor**: "tools shape workflow" ergonomics; `.gitignore`-aware search keeps agent loops smaller and safer. **Gate/status**: advisory only; `make check` catches syntax and missing managed-tool drift but does not lint `find`/`grep` usage by itself.

2. **Quote pip specs and keep command-output debris out of repo root.** Use `pip install 'pkg>=1.2.3'`, not an unquoted shell token that redirects `>=` output into files like `=5.5.0`. Never redirect exploratory command output to the repo root. **Agentbrew counterpart**: global "Scope discipline" / "smallest change" rules. **Orchestrator-constitution anchor**: rule #10 deterministic enforcement — recurring debris becomes a scanner. **Gate/status**: partially gated by `dotfiles audit` / `tests/audit.bats` for known root-level pip redirect artifacts; pip-quote discipline is otherwise advisory.

3. **Never hardcode `$HOME` paths** — use `~`, environment variables, helper resolvers, or chezmoi templates. Absolute operator paths make the repo non-forkable and can leak private layout. **Agentbrew counterpart**: global source-routing and generated-output boundary rules. **Orchestrator-constitution anchor**: rule #2 "Every dependency behind an interface" applied to filesystem locations. **CS anchor**: Twelve-Factor config separation and portability-by-configuration. **Gate/status**: `make check` runs `tests/smoke.bats` and `tests/chezmoiscripts.bats`, which catch hardcoded operator paths in scripts and chezmoi lifecycle files.

4. **Require green Linux checks on each pull request.** Native tests run nightly and on manual dispatch. **Lint local, tests on CI (owner decision 2026-11-16):** agents run only `make lint` (and `shellcheck`, `bash -n`) on this Mac. The hook `agent-hooks/block-local-tests.sh` refuses Bats, `bin/bats-affected`, `make check`, `make test*` and `make e2e` inside a dotfiles checkout and tells the agent to push and read CI. Only a human sets `DOTFILES_ALLOW_LOCAL_TESTS=1`. Never merge on a pending or red hosted check. **Agentbrew counterpart**: global "Verification" rule. **Orchestrator-constitution anchor**: rule #3 "Test-first, metric-first, doc-first" and rule #10 deterministic enforcement. **CS anchor**: red/green/refactor and continuous integration. **Gate/status**: hosted CI runs portable checks on every pull request and push to `feat/chezmoi` (see README "Where tests run").

5. **Update docs with every behavior change, in the same PR.** Doc drift is a bug: the README is the front door for setup, troubleshooting, and adoption, and `AGENTS.md` is the front door for agents. Behavior changes that affect user-facing commands, modules, LaunchAgents, safety gates, or agent config update the doc that the `AGENTS.md` routing table names, in the same PR. A gotcha that cost time goes into `AGENTS.md` § Gotchas or becomes a test. Every PR body has a `## Docs` section (the docs changed, or `Docs: none — <reason>`), and a new top-level `docs/*.md` gets a row in `docs/README.md`. **Agentbrew counterpart**: global "Output quality is UX" belief. **Orchestrator-constitution anchor**: rule #3 doc-first. **CS anchor**: executable documentation / living documentation discipline. **Gate/status**: `tests/docs-contract.bats` (agent guide sections and size, docs map, README opening) and the agentbrew `gh-pr-body-requires-docs` hook; partially gated by `tests/user-stories.bats` for claim drift; docs carry no counts to keep in sync; semantic README drift is reviewer/advisory until a deterministic assertion exists.

6. **New modules need `modules/<name>/doctor.sh`.** A documented recurring issue that can be detected belongs in a doctor module, not only in prose. Doctor modules are auto-discovered; adding one should require no central registry edit. **Agentbrew counterpart**: `agentbrew sync` auto-repair philosophy, but this implementation is dotfiles-owned. **Orchestrator-constitution anchor**: rule #6 "Stay alive" and rule #17 "Proactive healing". **CS anchor**: IBM autonomic-computing MAPE-K loop (monitor/analyze/plan/execute over shared knowledge) and convention-over-configuration. **Gate/status**: `make check` runs module Bats coverage; `dotfiles doctor` proves discovery at runtime.

7. **Profile Brewfiles**: `.chezmoiscripts/run_onchange_brew.sh.tmpl` includes either `Brewfile.core` or `Brewfile.full` according to the selected profile. This keeps package selection tied to chezmoi profile / enterprise / overlay data and lets one `chezmoi apply` converge the machine. **Agentbrew counterpart**: agentbrew's "Auto-fix by default" sync convergence belief. **Orchestrator-constitution anchor**: rule #16 "Default by default" for sane setup behavior. **CS anchor**: idempotent configuration convergence. **Gate/status**: `make check` runs `tests/chezmoiscripts.bats`; `.github/workflows/brew-audit.yml` and `.github/scripts/brew-audit-manifest.sh` audit both profiles and the conditional additions.

8. **Agent config is managed by agentbrew, not dotfiles.** Dotfiles owns `Agentfile.yaml`, shell environment, git wrappers/hooks, and doctor checks around agent tooling. agentbrew owns generated files under `~/.claude/`, `~/.codex/`, and similar agent dirs. Edit sources, then run `agentbrew sync`; never hand-edit generated mirrors to make a dotfiles change. **Agentbrew counterpart**: `templates/AGENTS.md` opening rule and `VISION.md` § "Curator, not host". **Dotfiles vision anchor**: `VISION.md` G2. **Orchestrator-constitution anchor**: rule #2 dependency boundaries. **Gate/status**: `tests/agent-artifact-coverage.bats`, `Agentfile.yaml` comments, `make check`, and `dotfiles doctor --module agentbrew` catch source/generated drift.

9. **Always open a PR by default — never commit straight to a long-running branch.** For any non-trivial change, cut a short-lived feature branch (`feat/`, `fix/`, `chore/`, `docs/…`), push it, open a PR to the canonical branch, let CI go green, then squash-merge. The auto-sync LaunchAgent (`bin/dotfiles-sync`) skips Orca worktrees by path on every branch. A separate branch check allows auto-commits only on the remote default branch; on a feature branch, or when the default branch is unknown, sync fetches and reports only. `sync: auto-update` is a trunk safety net, not a substitute for a reviewed PR. Never push `main`/`master` directly, never bypass hooks (`--no-verify`), and never `git add -A`/`.`/`-u` in multi-agent worktrees. An orchestrator pipeline that carries the expected orchestrator context is the only carve-out: it may fast-forward its designated local branch after verification. **Approved-family standing approval**: in tooling repos under `~/apps/tooling/**`, in own repos on `github.com/<owner>/*`, and in any extra repo family the org overlay declares, `/ship-it` means verified, committed, feature-branch pushed, PR opened/updated, CI watched/read, and merged once substantive checks are green. In any other repo explicitly named by the active request, `/ship-it` pre-approves normal feature-branch push/PR/CI delivery plus rebasing a verified user-owned/current-session PR branch onto its actual base; preserve the old remote OID and publish rewrites only with explicit `--force-with-lease=<ref>:<old-oid>`. This does not extend approved-family admin-bypass or release permission to product repos. Prefer the reviewed PR when duplicate branches/PRs contain the same intended change; when required checks are green, the PR is otherwise mergeable, and normal merge is blocked only by review/base-branch policy, admin/bypass merge is required for the user's/current-session PR rather than leaving it open or starting a fresh branch; verify PR author/head owner before admin/bypass PR merges; never cover plain `--force`, hook bypasses, protected-branch direct pushes, unrelated branch deletion, secrets, production/deployment state, someone else's PR, or cross-workspace publication outside the current-task/approved scope. After delivery, reconcile/rebuild the canonical checkout and apply the latest recommended tooling config (`agentbrew sync --pull` or `dotfiles apply` from a directory without a project Agentfile), then confirm `agentbrew status` is clean. **Agentbrew counterpart**: global "Git Safety (Multi-Agent)" and "Public Impersonation Ban". **Orchestrator-constitution anchor**: rule #10 deterministic enforcement plus orchestrator discipline. **CS anchor**: GitHub Flow / trunk-based delivery with multi-agent isolation. **Gate/status**: `agentbrew/hooks/manifest.yaml` hooks (`no-git-add-all`, `no-commit-no-verify`, `no-force-push-protected`, `git-commit-conventional`), dotfiles `git-hooks/{pre-commit,commit-msg,pre-push}`, `bin/gh`, and Bats coverage (`tests/git-safe.bats`, `tests/commit-msg.bats`, `tests/pre-push.bats`, `tests/gh-wrapper.bats`) mechanically cover the dangerous sub-cases; the "open a PR by default" delivery norm remains reviewer/advisory outside `/ship-it` standing approval.

**Visual proof for every PR.** Before handoff or merge, attach visual proof to
the PR description. For UI work, show the changed state in a live browser. For
non-UI work, prefer a **pasted terminal transcript** — the command and its real
output in a fenced code block. A transcript is copyable, diffable, and
searchable, so it beats a picture of the same text; a terminal image is an equal
alternative, never a requirement. **Never drive AppleScript, keystrokes, or
window activation to stage a terminal image** — that steals focus from the
user's apps and can type into whatever is frontmost. Cover every changed
behavior. Drag and drop any image. Keep images outside the repository. Never
commit them. Name the case, action, expected result, and observed result. If safe
proof is blocked, record the exact blocker and do not claim the PR is ready.

10. **Prefer user-dir version managers over admin-path installs for dev tools.** Some managed Macs run an endpoint-security agent that flags binaries in admin paths (`/Library/Frameworks/`, `/usr/local/Cellar/`, `/opt/`) by publisher signature. Binaries in `~/.local/` are usually treated differently. Use user-dir managers:

    | Tool    | DON'T (admin path)                                | DO (user dir, or special case)                                 |
    |---------|---------------------------------------------------|----------------------------------------------------------------|
    | python  | `brew install python@*` / python.org `.pkg`       | `uv venv --python 3.13 .venv` / `pipx install --python $(uv python find 3.13)`; uv has no publisher authority, so keep recurring automation off it and file a machine-scoped exception for explicit use |
    | node    | `brew install node`                               | `fnm install --lts` (binary lands in `~/.local/share/fnm/`); if policy blocks upstream Team ID `HX7739G8FX`, disable recurring execution and file a machine-scoped exception |
    | go      | `brew install go`                                 | `g install latest` or `asdf install golang latest`             |
    | rust    | `brew install rust`                               | `rustup` (installs to `~/.cargo/`, `~/.rustup/`)               |
    | java    | `brew install openjdk@*`                          | `sdkman install java <version>`                                |
    | ruby    | `brew install ruby`                               | `mise use ruby@<version>` or `rbenv`                           |
    | **curl**| `/usr/bin/curl` (old system version); bash `bin/curl` shim | `brew install curl` + `bin/dotfiles-link-curl-shim` → symlink `bin/curl` to adhoc-signed keg-only Homebrew curl + `HOMEBREW_CURL_PATH` |
    | **jq**  | unsigned Homebrew bottle, unsigned dotfiles shim, or wrong PATH order | `brew install jq` + `bin/jq` shim + ad-hoc sign via `dotfiles-adhoc-sign-bottles` and `dotfiles-adhoc-sign-endpoint-shims` |
    | **grep**| `/usr/bin/grep`; bare `ggrep` / bash shim | `brew install grep` + `bin/dotfiles-link-grep-shim` → symlinks `bin/grep` + `bin/ggrep` to adhoc-signed Homebrew `ggrep` |
    | **perl**| `/usr/bin/perl` (system binary) | `brew install perl` + `bin/dotfiles-link-perl-shim` → symlink `bin/perl` to adhoc-signed Homebrew perl |
    | **otool**| `/usr/bin/otool` (system binary) | `bin/dotfiles-link-otool-shim` → symlink `bin/otool` to Xcode/CLT `llvm-otool` (`Identifier=com.apple.llvm-otool`) |

    Python can trigger `Python.framework/` path matches and publisher checks. `uv` avoids the framework path, but python-build-standalone has no `Authority=` identity, so a strict policy can still flag it after ad-hoc signing. Node can trigger publisher matches too. User-dir installation reduces path-based blocks. It does not change publisher policy. When the org overlay marks the Node publisher as blocked, `bin/dotfiles-disable-blocked-node-automation` unloads `com.agentbrew.*` plus weekly Topgrade, apply-time agentbrew sync and Node-dependent doctors stay off, and npx-only commit lint is left to CI. The Ollama supervisor likewise refuses a blocked publisher until `DOTFILES_ALLOW_BLOCKED_OLLAMA_PUBLISHER=1` is set. `DOTFILES_ALLOW_BLOCKED_NODE_PUBLISHER=1` is the matching Node opt-in. `DOTFILES_AGENT_NODE_BIN` (a Node from another publisher) keeps agentbrew sync, its LaunchAgents, and its doctors running without that exception.

    **Apple Silicon (arm64):** use native Homebrew at `/opt/homebrew` (not Intel brew at `/usr/local`). Do not force work apps to Rosetta — legacy dotfiles set Ghostty `LSArchitecturePriority=x86_64`; `macos-apps.sh` now clears that override (and the same key for Chrome, Slack, Outlook, Terminal) on apply. uv python symlinks land in `~/.local/bin` on native arm64 shells. Doctor gates: `security.homebrew_native_prefix`, `apps.no_rosetta_override`, `tool.ghostty.arch`, `resilience.native_arm64_shell`. See `docs/troubleshooting.md#shell-running-under-rosetta`.

    `uv` Python binaries **and** their Mach-O companions (`libpython*.dylib`, `lib-dynload/*.so`) are ad-hoc signed by `.chezmoiscripts/run_after_uv-python-setup.sh` / `bin/dotfiles-adhoc-sign-uv-pythons`. Apply-time and agent-hook JSON mutation uses Apple-signed `/usr/bin/plutil`. The pipx-based mcpm bridge, Python installers, and Python-dependent base/overlay/local-LLM doctor modules stay disabled in endpoint-policy safe mode unless `DOTFILES_ALLOW_PUBLISHER_NA_PYTHON=1` is set. Homebrew bottles and endpoint shims stay ad-hoc signed so that none is completely unsigned. Set `DOTFILES_MANAGED_ENDPOINT=1` (or list agent app paths in `DOTFILES_ENDPOINT_AGENT_APPS`) to turn on the managed-endpoint behavior; the org overlay sets these. The Homebrew-prefix signing scripts have their own gate, `endpoint_hardening` (chezmoi data; `DOTFILES_ENDPOINT_HARDENING` in chezmoi `scriptEnv`, default `owner_machine`). Never set `DOTFILES_MANAGED_ENDPOINT` from chezmoi data: it would turn safe mode on for every lifecycle script.

    **No `#!/usr/bin/env` shebangs in dotfiles executables on a managed endpoint.** Some endpoint-security agents flag `/usr/bin/env` when high-churn `bin/*`, `git-hooks/*`, `lib/*.sh`, or `.chezmoiscripts/*` scripts run. LaunchAgent `ProgramArguments` must also avoid `/usr/bin/env` — use `/bin/bash` + a wrapper script for node/python invocations under launchd. Use `#!/bin/bash` directly. Scripts that need Bash 4+ (e.g. `declare -A` in `bin/dotfiles-stats`) must re-exec Homebrew bash (`/opt/homebrew/bin/bash` or `/usr/local/bin/bash`) — never `#!/usr/bin/env bash`. Python wrappers must call `"$SCRIPT_DIR/python3"`, not hardcoded `/usr/local/bin/python3`. **Agentbrew counterpart**: none; this is dotfiles endpoint policy. **Orchestrator-constitution anchor**: rule #6 "Stay alive" because endpoint-security prompts are recurring liveness failures. **CS anchor**: least privilege and blast-radius reduction. **Gate/status**: `modules/security/doctor.sh` (`security.endpoint_shims_adhoc_signed`, `security.uv_python_adhoc_signed.*`, `security.brew_bottles_signed`, `security.curl_shim`, `security.jq_shim`, `security.grep_shim`, `security.otool_shim`, `security.otool_not_system`, `security.no_env_shebangs`, `security.no_env_shebangs_git_hooks`, `security.launchagent_no_env`, pipx framework checks) plus `tests/remove-framework-python.bats`, `tests/chezmoiscripts.bats`, and `tests/tool-shims.bats` cover the reproducible pieces; per-machine endpoint exceptions are human-blocked.

11. **Hypothesis-driven metadata for every task.** Every task, at every priority, needs single-line `Hypothesis`, `Success`, `Pivot`, `Measurement`, and `Anchor` fields before it enters the queue (decided 2026-11-10, [ADR 0006](decisions/0006-rule-9-fields-on-every-task.md), which replaces ADR 0005). A change that users see also names the number that shows its effect in use: a telemetry event, a dashboard tile, or a `dotfiles metrics` command. Never invent an event to fill a tile. Do not fake metrics for tiny fixes; if a task cannot honestly state them, split out a preparation task that adds the measurement. **Agentbrew counterpart**: `templates/AGENTS.md` § "Task backend" for P0/P1 metadata. **Orchestrator-constitution anchor**: rule #9 "Pre-registered hypothesis-driven development". **CS anchor**: Basili/Caldiera/Rombach Goal-Question-Metric and pre-registration. **Gate/status**: `make lint-tasks` and `make lint-tasks-rule9` hard-fail through `.github/scripts/check-tasks-rule9-fields.sh`.

12. **Proactive healing: observed recurring errors become same-session fixes or tasks.** If you see a recurring drift, flaky test, auth-path failure, command-not-found, endpoint-security block, red CI, or broken generated config, do not merely report it. Fix the class in the same session when local and safe; otherwise file a task with the blocker and unblock path. **Agentbrew counterpart**: global "Verification" and scope-discipline rules; agentbrew can distribute the resulting rule/hook when it is cross-agent. **Dotfiles vision anchor**: G1 "Self-healing > documented manual steps". **Orchestrator-constitution anchor**: rule #17 "Proactive healing". **CS anchor**: MAPE-K feedback control and Erlang/OTP supervision mindset. **Gate/status**: advisory-only as a constitutional rule; concrete instances become deterministic gates by adding `modules/<name>/doctor.sh`, Bats tests, git hooks, or [task issues](#task-queue).

13. **Default by default.** If new behavior is safe and useful for the documented user story, make it the default rather than hiding it behind an opt-in flag. Keep opt-outs narrow, documented, and for debugging or resource-heavy carve-outs only. **Agentbrew counterpart**: `VISION.md` belief "Simple beats clever" and "Auto-fix by default". **Orchestrator-constitution anchor**: rule #16 "Default by default". **CS anchor**: convention-over-configuration and paved-road platform design. **Gate/status**: advisory-only at the constitutional level; when behavior changes, `make check`, README/user-story updates, and doctor checks must make the default visible and reversible.

14. **Performance is a gate.** `make perf-gate` (a step of `make check`) must pass. A tracked command may not get more than 10% slower in one PR, and never slower than its ceiling in `config/perf-budget.tsv`. A new hot-path command joins the budget file in the PR that adds it. An intended larger step needs a `PERF_GATE_ALLOW=<name>:<reason>` line in that file, which counts only while the base does not have the same line. A PR that changes the gate's own scripts or tests needs `PERF_GATE_ALLOW=perf-gate:<reason>`. Details: [observability.md](observability.md#performance-gate). **CS anchor**: Mytkowicz et al. 2009 (measurement bias); Chen and Revels 2016 (minimum estimator). **Gate/status**: `scripts/perf-gate.sh`, `scripts/perf-gate.pl`, `tests/perf-gate.bats`.
15. **Heavy jobs start only on the owner's say-so.** A LaunchAgent that holds much RAM or CPU, or calls an LLM between runs, is opt-in. Setup and `dotfiles apply` never bootstrap it or set `RunAtLoad` unless an owner setting turns it on. This came from minsky, whose auto-started daemon drove load to 38. **CS anchor**: Nygard 2007 (Release It!, stability patterns: steady state). **Gate/status**: review rule; the module's `doctor.sh` must report the setting that gates the job.

## Task Queue

One repo has one task source. dotfiles keeps all pending work in **GitHub
issues** on `fyodoriv/dotfiles` with the label `tasks.md`. `Agentfile.yaml`
declares it (`task_backend: github-issues`, `repo: fyodoriv/dotfiles`).
There is no `TASKS.md` here. Parallel agent sessions that edit one shared
file conflict; issues do not.

- List: `gh issue list --repo fyodoriv/dotfiles --label tasks.md --state open`.
- Add: `bin/add-task --title "…" --priority P2 …` (it runs
  `gh issue create`), or by hand:
  `gh issue create --title "<title>" --label tasks.md --label priority/P2 --body "<field lines>"`.
- If `gh issue create` fails, `bin/add-task` shows the error and returns
  the same exit code. It saves no offline copy. If the connection drops,
  check the issue list before retrying to avoid a duplicate.
- The issue title is the task title. The body holds the task's field lines,
  one per line: `- **ID**: …`, `- **Tags**: …`, `- **Details**: …`,
  `- **Files**: …`, `- **Acceptance**: …`.
- Every task also needs single-line `- **Hypothesis**:`, `- **Success**:`,
  `- **Pivot**:`, `- **Measurement**:`, and `- **Anchor**:` lines (rule 11).
  `bin/add-task` refuses a task without them.
- Priority is a label: `priority/P0` to `priority/P3`.
- Claim: assign yourself (`gh issue edit <N> --add-assignee @me`).
- Done: the fix PR body says `Closes #<N>`; the merge closes the issue.
- Never create or edit `TASKS.md` here. The agent hook
  `block-tasks-md-edit.sh` refuses the edit, and `make lint-tasks` fails
  when the file comes back
  (`.github/scripts/check-one-task-source.sh`).
- A fork that wants the file back sets `task_backend: tasks-md` and adds a
  `TASKS.md` in the [tasks.md](https://github.com/tasksmd/tasks.md) shape.
  Then `make lint-tasks` also runs the pinned
  `npx -y @tasks-md/lint@<version>` (`.tasks-lint-version`) and the rule-9
  field gate.
- Non-trivial tasks (`/next-task` queue mode) need a plan in the issue or
  PR body, built from
  [`docs/templates/plan-template.md`](templates/plan-template.md), and
  reviewer approval before implementation.
- Plans and predictions live only in the issue or PR body. Never add a
  file under `docs/plans/`; `tests/no-docs-plans.bats` fails when one comes
  back. Old plans stay in git history.
## Agentfile Lifecycle

`Agentfile.yaml` is the declarative source for dotfiles' AI-agent setup. The
chezmoi lifecycle script `.chezmoiscripts/run_after_agentbrew-sync.sh` merges
this file plus any overlay Agentfile into
`~/.config/agentbrew/Agentfile.yaml`, then runs `agentbrew sync --agentfile`
against that canonical global file after `dotfiles apply` when the installed
agentbrew supports `agentfile merge`. Older agentbrew releases fall back to the
legacy safe sequence: base Agentfile sync, then overlay sync with `--no-prune`.
It falls back to
`~/apps/agentbrew/node_modules/.bin/tsx ~/apps/agentbrew/src/cli.ts ...` when
`agentbrew` is not on `PATH`. The `agentbrew` doctor module verifies the CLI,
this Agentfile, `~/.config/agentbrew/state.yaml`, and the generated global
Agentfile copy; the canonical drift check skips when the installed CLI cannot
compute the merge.

Whole-machine update boundary: `dotfiles update` may invoke
`agentbrew sync --pull --agentfile ~/apps/dotfiles/Agentfile.yaml` as a
delegation to the owner CLI, but dotfiles must not edit generated agent config
directly.

- Edit `Agentfile.yaml` when dotfiles should request MCP servers, skills,
  sources, or shared rules for all agents on this machine.
- For one Mac only, list the addition in the untracked
  `~/.config/dotfiles/Agentfile.local.yaml`. The sync and the doctor drift
  check merge it through `lib/agentfile-layers.sh`
  ([agentbrew-setup.md](agentbrew-setup.md#add-an-mcp-server-on-one-mac)).
- **Org-gated MCPs DO NOT belong here.** Any MCP whose runtime depends on
  org-internal infrastructure (corporate identity provider, internal API
  gateway, behind-VPN endpoint, marketplace entitlement) goes into the
  org's company plugin Agentfile (`contributes.agentbrew`, see
  `docs/plugins.md`). The litmus test: if a fresh
  contributor outside the org runs `dotfiles apply`, does the MCP work?
  If no, it goes in the overlay. The `tests/no-internal-refs.bats` guard
  catches configured private identifiers when a private overlay supplies
  `oss-readiness.env`; keep this base Agentfile generic so a fresh fork can
  layer its own private identifiers without editing the base.
  **The full cross-agent rule (routing table, detection regex, per-class
  disposition, before-I-edit checklist) is codified in
  `agentbrew/templates/AGENTS.md` under "Org-overlay routing (agentbrew +
  dotfiles family) — IRON LAW" and synced to every agent's instruction
  file via `agentbrew sync`. That's the canonical reference; this rule
  is the dotfiles-repo-specific elaboration.**
- Keep entries explicit; hidden recommended sets can introduce required env vars
  and make unattended `dotfiles apply` fail noisily.
- After Agentfile changes, run `dotfiles apply` (or the lifecycle script above),
  then `make check`.
- Never edit generated agent config under `~/.claude/`, or other agent directories to make a dotfiles change.
## Verification Gates

- Locally, the gate is `make lint`. Linux CI runs affected tests on PRs and full tests on pushes.
  The macOS suite runs nightly and on manual dispatch. Agents do not run tests on this Mac; the hook
  `block-local-tests.sh` refuses them (`docs/agent-hooks.md`).
- The macOS runner installs the newest Homebrew ShellCheck, which can be
  ahead of this Mac's. Under `set -o pipefail`, never end a pipe in
  `grep -q` or `grep -m`: grep exits early, the writer gets SIGPIPE, and the
  pipe fails even on a match (SC2337, ShellCheck 0.12.0). Write
  `grep -q pat < <(cmd)` or `grep -q pat <<<"$var"` instead (issue #1005).
  This also applies to `lib/*.sh` (callers set pipefail) and chezmoi
  templates, where plain ShellCheck cannot see it. A POSIX `sh` lib has no
  `<<<`: capture the text and count with `grep -c`. Both lint targets run
  `scripts/lint-pipefail-grep.sh` for these files (issue #1047).
- `make lint-tasks` checks that the repo has one task source (GitHub issues
  here, so no `TASKS.md`). In a fork that uses the file, it also runs the
  pinned `npx -y @tasks-md/lint@<version>` from `.tasks-lint-version` and
  the rule-9 metadata gate (every priority).
- Prove a bug with CI: push the failing test first (a red run is the proof),
  then push the fix.
- For `Agentfile.yaml` edits, also run `dotfiles apply` or the lifecycle fallback
  so generated config drift is caught.
- Doctor CLI fixtures load `test_helper` and use a per-test scratch HOME.
  This keeps their log-trim files separate from the owner's logs and other
  fixtures. Perl timer fixtures reset SIGALRM even for a safety deadline.
- The Agentbrew PATH hook test sets `DOTFILES_REPOS_DIR` to the temporary
  `$HOME/apps`. Otherwise, `agentbrew_locate` checks the developer's configured
  checkout root first and can read a different hook manifest.
- `tests/perl-alarm.bats` checks complete literal Perl snippets, including
  line continuations. It ignores comment lines, not whole test files; its
  own seeded negative cases are excluded. It does not interpret variable
  Perl programs or prove control flow inside a snippet.
- State any known pre-existing failure explicitly; do not claim completion
  without fresh command output.

### Test command shims

Host `BASH_ENV` puts live `bin/` shims first on `PATH`;
`tests/setup_suite.bash` unsets it without removing the coverage trap.
Scripts sourcing `lib/dotfiles-endpoint-paths.sh` re-add those shims. Use a
temporary `DOTFILES_DIR` in tests.
Doctor fixtures must put their `chezmoi` stub first on PATH before doctor
starts. Doctor resolves the source path before it adjusts PATH. Telemetry
test diagnostics print only bounded counts and fixed status labels. A sender
marker proves it reached that marker, not that it exited.

A suite must set `HOME` (and any config dir it reads) to a temp folder
before it runs a shim linker, installer or `chezmoi`. A shim linked into the
real `~/.local/bin` breaks every later suite in a full run; on 2026-11-15 one
such `jq` stub caused most of the hosted full-suite failures. Never read the
machine's own `~/.config` (chezmoi data, private patterns): a runner has none.

Interpreter test wrappers must resolve and export the original interpreter
before prefixing `PATH`. Check staged fixtures for rewritten machine paths.

Ordinary Bats suites need Homebrew Bash 5. Keep owner security shims first;
insert Homebrew tool directories before the OS fallback directories rather
than appending them after `/bin`. The explicit plugin target still selects
`tests/bash32/bash`. Check the resolved interpreter before treating harness
syntax errors as product failures. Use a fresh cache after an interpreter
correction when prior cache provenance is uncertain.

Rule-text tests (`grep -Fq '<phrase>'` on a rules file or merged
Agentfile) match one line at a time. Rewrapping a rule moves words to the
next line and breaks the test, though the rule still says the same thing.
Pin a phrase that sits inside one line, and after you edit the rule, check
each pinned phrase against the file before you push. On 2026-11-22 a
rewrapped owner rule cost one red CI run (PR #831).

In Bats loops, use `if grep …; then` and `return 1` to reject an unexpected
match. Bash exempts `! grep` from `set -e`, so a later iteration can hide a
failure. Name the failing case as in [the Podman idle-stop test](../tests/podman-idle-stop.bats).

Bats 1.14 rejects `--jobs 1` with its file-parallel flags. `JOBS=1 make check`
selects plain serial Bats and retains every gate step (the Makefile omits the
parallel flags at one job). This invocation does not raise the
shared heavy-job limit or prove that consumer worker budgeting is complete.

### Doctor test contracts

Module tests must pin the current registered IDs, not a stale aggregate
count. Claude includes its mods check even when the configured list is
empty. JetBrains settings folders do not prove an IDE is installed on
either profile; create the app in a scratch fixture when its checks should
run, and retain an absent-app control.

The repair export guard reads the shell syntax tree with the already
managed `shfmt` dependency. A three-argument `check` has no repair command;
its predicate runs in the module process and needs no child-process
export. Only the fourth argument is a repair. Planted controls keep both
missing-export detection and report-only predicate acceptance covered.
The scanner keeps a dynamic command suffix unknown; a literal helper name
followed by an argument separator still needs export when its arguments
are dynamic.

The missing-timeout branch-proof fixture asserts no GitHub invocation
before classifying timing. Its ten-second bound stays unchanged. If an
overrun coincides with the existing saturated-host policy, report timing
as inconclusive, not passed; deterministic security controls still run.
Perl fixture safety alarms reset SIGALRM to `DEFAULT` before arming. Keep the
existing safety deadlines and acceptance assertions unchanged.
