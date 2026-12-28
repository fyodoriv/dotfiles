# Security Policy

This document covers two distinct topics:

1. **Vulnerability reporting** — how to report a security issue you find in
   this repo.
2. **Public-repo privacy contract** — how this repo guarantees that
   `github.com/fyodoriv/dotfiles` (the only canonical home) never receives configured private identifiers,
   `@company.example` author emails, or hardcoded secrets.

## Reporting a Vulnerability

If you discover a security issue in this dotfiles repo (e.g., a leaked secret
in a template, a permission escalation, an unsafe default, or a leak that
slipped past the privacy gates documented below), please report it
**privately**:

1. **Do not open a public issue.** Security issues should not be disclosed
   publicly until a fix is available — especially on
   `github.com/fyodoriv/dotfiles`, where a public issue amplifies the leak.
2. Email the repo maintainer (<fyodor@sent.com>) directly, or use GitHub's
   [private vulnerability reporting][gh-private-vuln] if enabled on this
   repository.
3. Include:
   - A description of the issue
   - Steps to reproduce (if applicable)
   - The affected file(s) and line numbers
   - Suggested fix (optional but appreciated)

[gh-private-vuln]: https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability

## What Counts as a Security Issue

- Secrets (API keys, tokens, passwords) committed to tracked files
- Unsafe file permissions on sensitive files (`~/.ssh/`, `~/.zshenv.secrets`)
- `sudo` commands that could be exploited or are unnecessarily broad
- LaunchAgents that expose attack surfaces (e.g., open CDP ports)
- Unsafe `defaults write` settings that weaken macOS security posture
- Template rendering that could leak secrets into plaintext files
- **Any leak on `github.com/fyodoriv/dotfiles`**: an `@company.example` author or
  committer email in `git log`, a configured private identifier in a tracked file
  outside the configured private-reference gate, a hardcoded secret anywhere. Treat any of these
  as a P0.

## Security Model

For a detailed description of trust boundaries, privilege escalation, secrets
handling, and audit capabilities, see [docs/security-model.md](docs/security-model.md).

## Telemetry

Asked at install; on only after you say yes (Enter counts as yes at the
install question).

- **What is sent**: anonymous performance numbers, at most once a day. See
  the [example event](README.md#telemetry) in the README.
- **What is never sent**: a path, file name, host name, user name, argument,
  message, or content. No person profile.
- **Where it goes**: PostHog EU. PostHog receives the request IP address,
  like any web server; GeoIP lookup is off.
- **Turn it off**: `dotfiles telemetry off`, `DOTFILES_TELEMETRY=0`,
  `DO_NOT_TRACK=1`, or `--no-telemetry` at install.
- **The key**: the shipped key file `config/telemetry-key` holds the
  write-only project key. It can add events and cannot read them, so it is
  safe to publish. With an empty file nobody is asked and nothing is sent.

Detail: [docs/security-model.md](docs/security-model.md#what-this-repo-does-not-do)
(the full statement) and [docs/observability.md](docs/observability.md#telemetry)
(every rule).

## Built-in Security Checks

This repo includes automated security auditing:

```bash
dotfiles audit            # Check security posture (SSH perms, secrets, git config)
dotfiles audit --report   # Markdown report for sharing
dotfiles doctor           # Includes security + git modules in weekly health checks
```

The `security` module checks SSH permissions, secret scanning, credential
storage, and GPG signing. The `git` module additionally checks the
public-repo privacy contract (`user.email`, hook self-tests). See [docs/security-model.md](docs/security-model.md#audit-capability)
for the full list of checks.

---

## Public-repo privacy contract

`github.com/fyodoriv/dotfiles` is the only canonical home of this repo.
Nothing rewrites history. The repo has a strict
**no-leak** contract: nothing about an organization's internal
infrastructure, no hardcoded secrets, and no @company.example identities
ever reach it. Every gate runs before a commit leaves the machine.

### Contract

Three independent leak categories are blocked, in order of how easy they
are to commit by accident:

1. **Content leaks** — configured private identifiers in tracked files (company
   names, internal product names, internal hostnames, ticket
   project codes). Source of truth: the regex in `lib/oss-readiness.sh`
   (`OSS_READINESS_INTERNAL_PATTERN`).

2. **Identity leaks** — git commits authored or committed by an
   `@company.example` email. These appear in `git log` on github.com and identify
   both the company and the individual. Source of truth:
   `OSS_READINESS_PRIVATE_EMAIL_PATTERN`, supplied by the org overlay's
   `oss-readiness.env`. No mapping can make a private email safe, because
   nothing rewrites history.

3. **Secret leaks** — hardcoded API keys, OAuth tokens, AWS keys, private
   keys. Source of truth: `OSS_READINESS_SECRET_PATTERNS` in
   `lib/oss-readiness.sh`, for Git hooks. It covers GitHub (`ghp_`,
   `github_pat_`), AWS, Slack, Stripe, npm, Anthropic, OpenAI, Google
   (`AIza`), GitLab (`glpat-`), Hugging Face (`hf_`), and private key blocks.
   Pre-commit reads the staged copy, and pre-push reads every pushed commit.
   Only the listed fixture paths skip the scan; any other file needs the
   inline `# dotfiles-secret-allowlist: <reason>` comment. Audit, security doctor and
   validate use [Gitleaks](https://github.com/gitleaks/gitleaks) with
   [the repository rules](.gitleaks.toml). A failed scan fails the check.

### Gates (defense in depth)

The same rule is enforced at more than one layer, so a leak has to slip
past each of them to land on github.com. Each layer is intentionally
redundant — losing one (e.g. a contributor disables a hook) still leaves
the others.

| Layer | Where | What it catches | Bypass |
|-------|-------|-----------------|--------|
| **L1** Pre-commit hook | `git-hooks/pre-commit` | Forbidden files, content, secrets (read from the staged copy; during a merge, not a line the same file holds at a parent on a remote), and private committer email on staged files. In a repo that pushes to one of the owner's public repos, it runs the secret scan alone. In dotfiles it also blocks protected-directory deletions and lints TASKS.md | `git commit --no-verify` |
| **L2** Pre-push hook | `git-hooks/pre-push` | For pushes of dotfiles, agentbrew, and every repo in `config/public-push-remotes.txt` to github.com: blocks commits whose author or committer email matches the private-email pattern, blocks files changed in the push (read at the pushed commit) that match the private-identifier pattern, and blocks pushed commits whose added lines, file names, or message match. It also scans every file version that a pushed commit adds for hardcoded secrets, so a token that a later commit removed still blocks the push. It also runs the generic markers (`lib/private-ref-markers.awk`: home paths, enterprise-style and signed-in enterprise hosts, `git@` remotes on other hosts) on the lines each pushed commit adds and on its message; these need no pattern file. The hook excludes the reported branch tip. For merges with a known default tip, it also excludes locally available heads advertised by the push destination. New or unfetched branches use those heads alone. A merge skips lines already held by a scanned parent or one reachable from an excluded tip. An advertisement proves only that this destination has the commit. It does not prove a successful scan or establish trust at another destination. Local refs alone grant no trust. An empty commit list still triggers whole-tree private-reference and reachable email checks. For the owner's public repos it fails closed: a missing or outdated pattern file blocks the push (see "Private pattern file"). The messages list paths, commit ids, or classes only. Then delegates to the repo's own `.git/hooks/pre-push` | `git push --no-verify` |
| **L2b** gh leak guard | `bin/gh` + `lib/gh-public-leak.sh` | Text that git hooks never see, read raw before any other `bin/gh` step (so `MINSKY_PIPELINE` and pass-through calls are covered): PR, issue, and release titles, bodies, and comments (flags, files, and stdin), squash-merge messages, release asset names, gist files and file names, repo and label descriptions, and `gh api` write fields (`@file`, `@-`) and `--input` JSON. For a public github.com target it blocks the private-identifier and private-email patterns, home paths (this machine's and other users'), enterprise-style and signed-in enterprise hosts, `git@` remotes on other hosts, and token-shaped secrets. The message names the field and the class only. GitHub Enterprise hosts and private repos are not scanned. A missing lib blocks writes. When the signed-in owner writes to one of their own public repos, a missing or outdated pattern file blocks the write | `dotfiles leak allow --once` (a person, in a terminal) |
| **L3** Local test gate | `make check` | Shellcheck, task-source check, and affected Bats tests. Hosted CI repeats this gate on each PR but has no private-pattern file, so the local gates L1 to L2b stay the only leak gates | skipping the run |

Nothing rewrites history after a push. A private email that passes L1 and
L2 lands on github.com as-is. That is why L2 blocks instead of warning, and
why L0 below guards the hook files themselves.

If the public leak guard blocks a write with an unqualified `--repo OWNER/REPO`
and can identify a different checkout origin host, it points out the mismatch.
If you meant the origin host, confirm it and use
`--repo HOST/OWNER/REPO`. The message keeps the origin name private.

### Hook integrity (L0 — protects L1 + L2 from silent overwrite)

L1 and L2 only work if the hook files themselves are the canonical ones we
committed. PR #59 (2026-05-20) demonstrated the failure mode: a sister
repo's transitive `pnpm install` ran `lefthook install --force` against
the globally-configured `core.hooksPath` (pointing at this repo's
`git-hooks/`) and silently replaced `pre-commit` + `pre-push` with stubs.
None of this repo's CI, commit hooks, or tests caught it because the
swap happens during a package install in a sibling repo — no commit
involved here. The result: 8 commits with `@company.example` author emails
leaked to `github.com/fyodoriv/dotfiles` over a week.

The `git.hook_integrity.<name>` checks in `modules/git/doctor.sh` close
the gap. On every doctor run they compare each tracked hook's working-tree
blob SHA against its HEAD tree-entry SHA. Any mismatch — lefthook stub,
manual edit-without-commit, husky, you-name-it — produces a loud `fail`.
`--fix` mode restores the canonical file via `git checkout HEAD --
git-hooks/<name>` (scoped to the single file; not `git checkout .`, which
the multi-agent git-safety rules forbid).

This is L0 because it runs BEFORE the commit hooks fire — `dotfiles-doctor`
(weekly launchagent + manual) catches the overwrite before the next push
attempt would silently bypass L1 + L2. If the hook is somehow restored
before doctor runs again, the layers below still hold.

Test coverage: `tests/git-doctor-hook-integrity.bats` — five scenarios
including the exact lefthook stub pattern that triggered the 2026-05-20
leak.

### How to commit safely

By default, every dev should set `user.email` to a public-safe address in
this repo:

```
git -C ~/apps/tooling/dotfiles config user.email <your-public@email>
```

The `git` doctor module verifies this on every `dotfiles doctor` run.
Valid public-safe choices:

- Your personal email (Gmail / Fastmail / sent.com / etc.)
- A GitHub noreply address: `123456+username@users.noreply.github.com`

A new contributor with an @company.example email must set one of these
before their first commit here.

The pre-commit hook blocks a commit under an @company.example identity.
`ALLOW_PRIVATE_EMAIL=1` allows a local-only commit:

```
ALLOW_PRIVATE_EMAIL=1 git commit -m "feat: …"
```

The pre-push hook still blocks that commit from reaching github.com. Fix
the author on the local commit before you push.

### Private-reference scanner configuration

The base repo does not hardcode private identifiers or a permanent allowlist.
Private overlays provide `oss-readiness.env`, which defines:

- `OSS_READINESS_INTERNAL_PATTERN` — content identifiers that must not appear in
  the base repo
- `OSS_READINESS_PRIVATE_EMAIL_PATTERN` — author/committer emails that must
  never reach github.com

`lib/oss-readiness.sh` checks the local file
`${XDG_CONFIG_HOME:-$HOME/.config}/oss-readiness/oss-readiness.env` first,
then the overlay root. It ignores `OSS_READINESS_ENV_FILE`. Keep the local
file out of every repo.

The file is data. `oss_readiness_parse_env_file` reads `KEY=VALUE` lines for
the `OSS_READINESS_*` keys only; it never runs the file. A value in double
quotes may start with `${KEY:-}` to append to the same key. Folders found by
glob are never read.

The reader accepts CRLF line endings and spaces around assignments. Quoted
values keep their spaces. An unterminated quote blocks the load. An append
to an empty value drops a leading `|` separator. A gate that requires a
pattern reads it from the file. The owner's public push and GitHub write
gates require both patterns and a current version from the selected file.

With no overlay, both patterns are empty and those checks have nothing to
match. That is allowed only for other people's pushes and posts, such as a
contributor pushing to a fork. With an overlay installed and no pattern
loaded, the pre-commit, pre-push, and `gh` guards block instead.

After the gates pass, the hooks run the overlay's own `hooks/pre-commit` or
`hooks/pre-push`, then the repo's own `.git/hooks/<name>`. A failing overlay
hook blocks. A tracked `hooks/<name>` that came with a clone runs only after
`git config --local dotfiles.chainTrackedHooks true` in that repo; a clone
cannot set that, so cloning a repo never runs its code at commit or push
(#1136).

### Company plugin trust (preview)

A company plugin runs only when it is listed in
`~/.config/dotfiles/plugins.lock` and still matches it: commit, tree hash, no
changed files, approved capabilities, and a signer that is still trusted.
Release tags must be SSH-signed by a key in
`~/.config/agent-plugins/allowed_signers` for that plugin name. This file is
shared with agentbrew. Folder names never make code trusted. Details:
[docs/plugins.md](docs/plugins.md).

### Approved private repos

A private repo has no public history to protect. List it in the local file
`~/.config/oss-readiness/private-push-remotes.txt` (or the file named by
`DOTFILES_PRIVATE_PUSH_ALLOWLIST`), one `github.com/owner/repo` per line.
Never commit that list. For a listed repo, `bin/git` allows the agent push
and the pre-push hook skips only the approved-root check. Every other gate
still runs. A repo in `config/public-push-remotes.txt` is never treated as
private, whatever the local list says.

The Git wrapper and leak gates ignore `DOTFILES_PUBLIC_PUSH_ALLOWLIST`
outside Bats. With `BATS_TEST_FILENAME` set, a fixture list can add
destinations but cannot remove committed entries. Without a terminal,
`dotfiles-sync` requires every push URL for a remote to be on the local
private list and absent from the committed public list. If either list is
unreadable or Git cannot resolve the push URLs, sync keeps the commit
local and records the remote for review.

The [one-use grant](docs/privacy-gates.md) for a reviewed push or post
lives under `~/.local/state/dotfiles/` regardless of `XDG_STATE_HOME`.

### Private pattern file

The owner's public repos (`config/public-push-remotes.txt`) fail closed. A
push to one, or a `gh` write to one by its signed-in owner, is blocked
unless the loaded env has `OSS_READINESS_INTERNAL_PATTERN` and
`OSS_READINESS_PATTERN_VERSION` at or above `config/oss-readiness-min-version`.
An outdated pattern file on a second machine once let private references
into public PRs, so a stale file must stop the write, not skip the scan.

When you add terms to the pattern file:

1. Raise `OSS_READINESS_PATTERN_VERSION` in the local file.
2. Raise `config/oss-readiness-min-version` to the same number, in a PR.
3. Copy the folder `~/.config/oss-readiness/` to every other machine by hand.
   Never send it through a repo. Each machine stays blocked from public
   pushes and posts until it has the new file.

The version is a plain counter. It says nothing about the terms.

The generic markers in `lib/private-ref-markers.awk` need no pattern file.
Pre-push reads `.oss-readiness-allow` from the destination tip or the
advertised default branch for a new branch. It ignores replacement refs.
Tags, missing branch tips, failed lookups and relative URLs that also name
a remote grant no exemptions. Only globs under `tests/`
without `**` can exempt fixtures. If the base cannot be read, every path
gets checked. Run `tests/no-internal-refs.bats` with that env loaded before you
push. If it finds a match, move the content to the overlay or generalize it
in the base.

### Why this design

- **The hooks are the chokepoint.** Nothing rewrites history after a push,
  so a leak must stop before it leaves the machine.
- **Private patterns live in the org overlay.** The base repo stays free of
  private identifiers. Each org supplies its own patterns through
  `oss-readiness.env`.
- **Two failure modes, both loud.** Either the gates block a leak before
  it lands (red error, no push), or `~/.config/dotfiles/notify.yaml` fires
  a notification telling you a previously-OK commit now leaks. Silent
  failure is the worst outcome and we explicitly avoid it.
