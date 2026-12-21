# Contributing

## Report problems and ideas

**Fyodor, the author of dotfiles, is glad to get every report.** If something in
dotfiles did not work as expected, or could work better, please say so. A short
report from a real user is the most useful contribution there is, and it is
always welcome, even when you are not sure it is a bug.

### Your agent will offer to do it for you

If you use dotfiles with an AI coding agent (Claude Code, Codex, and others),
the agent is told to offer a report when dotfiles fails, surprises it, or could
clearly work better. This holds in every setup: a clone or a fork of this repo
(this repo's `AGENTS.md` says so), or dotfiles installed through agentbrew
(the always-loaded agent rules and the `report-upstream` skill say so).

The agent never posts anything on its own. It works in these steps:

1. It writes a short draft: what ran, what was expected, what happened, the
   version, and a suggested fix.
2. It runs `agentbrew report --title "<title>" --body-file <draft.md> --repo fyodoriv/dotfiles`.
   This posts nothing. It replaces private details with placeholders: your
   home folder path, your user name, email addresses, tokens and API keys,
   private keys, IP addresses, internal host names, and the private patterns
   of your local leak gate, if you have one. Then it re-scans the result and
   prints a checklist like this:

   ```
   Safety check (nothing has been posted):
     ✓ none found: tokens, API keys, and private keys
     ✓ 1 replaced with a placeholder: your home folder path
     ✓ none found: email addresses
     ✓ re-scan of the final text: nothing private left
   ```

3. It shows you the exact title and body, and any similar issue that already
   exists, and asks: "Post this issue to github.com/fyodoriv/dotfiles? It is public.
   (yes / edit / no)".
4. Only after your yes does it post (`agentbrew report ... --yes`). A refused
   or failed re-scan (`✗`) is never posted.
5. If the fix looks small, it asks a second question: "Want me to make a PR
   that fixes it?" Only after that second yes does it make the change, run
   the repo gate (`make check`), and open the PR with `agentbrew contribute`
   (it forks the repo for you).

A run with nobody at the keyboard only saves the draft
(`~/.local/state/agentbrew/reports/`) and names it in the run report.

### Do it by hand

Open an issue at https://github.com/fyodoriv/dotfiles/issues/new with the same
content: what you ran, what you expected, what happened, and the version.
Please leave out secrets, tokens, and private paths.

### Turn the offers off

Run `agentbrew report --off`. Agents then stop offering reports on this
machine. `agentbrew report --on` turns them back on.

## Labels

### `work-blocker`

- **Meaning:** the issue was filed from the work Mac, and it stops `/work` there.
- **Who adds it:** the work Mac, when it files an issue that stops `/work`
  (`agentbrew report --label work-blocker`). The owner may add it too.
- **What it does:** the `/watch-issues` loop on the other Mac lists these issues
  before all other work, above P0. It does not wait for the `triaged` label.
- **Who removes it:** the worker, when the fix is on the default branch.

## Getting started

Make your first change in five steps:

```bash
# 1. Clone (if you haven't already)
git clone https://github.com/<your-org>/dotfiles.git ~/apps/dotfiles

# 2. Verify the lint passes (tests run on hosted CI; see "Running tests")
cd ~/apps/dotfiles
make lint

# 3. Make a change — for example, add a check to a doctor module
echo 'check "mymod.test" "my test check" "true" ""' >> modules/tools/doctor.sh

# 4. Push the branch and read the CI result (or run `make test` in your
#    own terminal, see "Running tests")
git push -u origin HEAD

# 5. Apply your change and see it live
dotfiles apply
dotfiles doctor
```

The typical edit cycle: change a file in the repo, run `make test` to verify, run `dotfiles apply` to deploy. If you changed a doctor module, run `dotfiles doctor` to see it in action.

### Orca worktrees

New worktrees need no package install. [orca.yaml](orca.yaml) sets setup to
the shell no-op (`:`) because the repo has no root `package.json`.
Run `make lint` when you are ready to check your changes.

If setup still runs `pnpm install`, open **Settings → Repository** for
dotfiles. Under **Command source & orca.yaml**, select **orca.yaml only**
for setup. **Local only** ignores the shared script and **Run both** also
runs the local command. The change applies to new worktrees.

## Development

```bash
make install-deps # install local validation tools
make lint         # shellcheck all scripts
make lint-tasks   # one task source: GitHub issues here, so no TASKS.md
make test         # affected bats tests (skips tests that passed with the same inputs)
make test-all     # full bats suite (cached)
make check        # lint + task-source check + affected tests
make fmt          # format shell scripts with shfmt
make coverage     # run bats through bin/dotfiles-coverage line coverage
```

`make install-deps` installs the Homebrew tools used by those targets:
required for `make check`/tests (`shellcheck`, `bats-core`, `parallel`,
`chezmoi`, `commitlint`, `fd`, `gitleaks`, `jq`) and the optional `shfmt` helper for
formatting.
GNU `parallel` lets bats run test files side by side (`bats --jobs`). The
core profile does not install it. Without it, `make test`, `make test-all`,
and `make test-force` run the same tests in serial mode, which is slower;
the header line says `serial: GNU parallel not found`. Run
`brew install parallel` to get the faster runs.
All three targets finish the selected peer files before running the entire
`tests/doctor.bats` file alone, with no within-file parallelism. This keeps its
real-machine timing budget separate from peer-suite I/O. Selected files still
run once when a peer fails, and either phase can fail the target. Existing
caches and the serial fallback remain active. `JOBS=1` forces the same serial
route when GNU parallel is installed: the Makefile then omits the parallel flags
that Bats 1.14 rejects with one job.

Hook targets are explicit in `Agentfile.yaml`. The legacy Shell, Task, and
SessionStart PATH handlers stay Claude-only. Codex receives the Bash PATH
handler and its supported policies. See [hook routing](docs/agentbrew-setup.md#hook-routing).
Timing tests (for example "doctor --quiet completes in under 90 seconds")
skip instead of failing when the 1-minute load is above the CPU count
(`host_is_saturated` in `tests/test_helper.bash`). Run that file alone to
time it.
`make coverage` is handled by the in-tree `bin/dotfiles-coverage` harness, so
no extra Homebrew formula is required for coverage. In a fork that keeps a
`TASKS.md`, `make lint-tasks` also needs Node/npm for the pinned
`npx -y @tasks-md/lint@<version>` package in `.tasks-lint-version`; use your
normal Node manager for that.

## Architecture

This repo is a chezmoi source directory. The repo root **is** the source dir (`sourceDir: ~/apps/dotfiles`).

### File modes

| Source naming | Mode | Deployed as |
|--------------|------|-------------|
| `symlink_dot_*.tmpl` + `home/*` | Symlink | `~/.<name>` → `home/<name>` (edit in place) |
| `dot_*` | Copy | `~/.<name>` (run `dotfiles apply` after editing) |
| `private_dot_*` | Private copy (0700) | `~/.<name>` |
| `encrypted_*.age` | Encrypted | Decrypted at apply time |
| `*.tmpl` | Template | Rendered with chezmoi data |

### Lifecycle scripts

In `.chezmoiscripts/`, scripts run automatically during `chezmoi apply`. Chezmoi executes them in order: `run_once_*` first, then `run_onchange_*`, then `run_after_*` (alphabetically within each group).

#### `run_once_*` — runs exactly once (keyed to filename hash)

| Script | What it does | Re-runs when |
|--------|-------------|--------------|
| `run_once_bootstrap.sh` | Installs Xcode CLT, Homebrew, chezmoi; creates `~/.gitconfig.local` | Only on first `chezmoi apply` (or if chezmoi state is wiped) |

#### `run_onchange_*` — runs when rendered script content changes

| Script | What it does | Re-runs when |
|--------|-------------|--------------|
| `run_onchange_brew.sh.tmpl` | `brew bundle` with the selected profile Brewfile and optional packages | Brewfile content changes, or `profile`/`is_enterprise` config changes |
| `run_onchange_macos.sh.tmpl` | Runs `macos.sh` defaults, plus `macos-visual.sh`/`macos-apps.sh` on full profile | Any edit to `macos.sh`, `macos-visual.sh`, or `macos-apps.sh` (SHA256 hashes embedded), or `profile` changes |
| `run_onchange_launchagents.sh.tmpl` | Renders plist templates, loads/reloads LaunchAgents | Plist files, shared PATH, job settings or installer flags change |

#### `run_after_*` — runs on every `chezmoi apply`

| Script | What it does | Notes |
|--------|-------------|-------|
| `run_after_agentbrew-sync.sh` | Runs `agentbrew sync` if Agentfile.yaml exists | Non-fatal (uses `set -uo pipefail`, not `-euo`) |
| `run_after_cache-inits.sh` | Caches `fzf`, `zoxide`, `starship`, `fnm` init output to `~/.cache/zsh/` | Enables fast shell startup |

#### Skipping or forcing re-execution

- **Skip all scripts**: `chezmoi apply --exclude=scripts`
- **Force `run_onchange_*` re-run**: edit the source file (e.g., add a comment) to change the rendered hash
- **Force `run_once_*` re-run**: `chezmoi state delete-bucket --bucket=scriptState`
- **Skip a specific script**: no built-in mechanism; comment out the script body temporarily

## Adding a module

Each module is a directory in `modules/` with a `doctor.sh`:

```
modules/mymodule/
  doctor.sh           # health checks
```

### `doctor.sh`

Health checks are `source`d by `dotfiles-doctor`. Available functions:

| Function | What it checks |
|----------|---------------|
| `check <id> <desc> <test_cmd> <fix_cmd>` | Generic check with optional auto-fix |
| `check_symlink <id> <src> <dst>` | Symlink points to the right place |
| `check_managed <id> <src> <dst>` | Chezmoi-managed file (symlink or copy) |
| `check_defaults <id> <desc> <domain> <key> <expected> <type>` | macOS default value |

Example:

```bash
#!/bin/bash
check_symlink "symlink.myconfig" "$DOTFILES_DIR/home/myconfig" "$HOME/.myconfig"
check_managed "managed.myfile" "$DOTFILES_DIR/dot_myfile" "$HOME/.myfile"
check "mymod.tool_installed" "my-tool installed" "command -v my-tool" "brew install my-tool"
check_defaults "mymod.setting" "My setting enabled" "com.apple.finder" "ShowPathbar" "1" "bool"
```

The doctor auto-discovers your `doctor.sh` — no need to edit the doctor script itself.

Or use the scaffolding command:

```bash
dotfiles new-module mymodule --severity cosmetic
```

### Module severity

Each module declares its severity in `modules/<name>/severity` (one word). This controls sort order in `dotfiles doctor` output and filtering with `--severity`.

| Severity | Meaning | When to use |
|----------|---------|-------------|
| **critical** | Security and safety — failures need immediate attention | Checks that protect secrets, credentials, or file permissions. A failure here could expose sensitive data. |
| **important** | Core developer config — should be correct for daily work | Checks for tools and settings most developers use every day (shell, git, editor). A failure causes visible friction. |
| **performance** | System performance — nice to have | Checks that improve speed or reduce resource usage but don't block work. Failures cause slowness, not breakage. |
| **cosmetic** | Personal preference — ok to skip | Checks for optional tools, IDE settings, or appearance. Many users will legitimately skip these. |

**Examples by severity:**

| Severity | Module | Why this severity |
|----------|--------|-------------------|
| critical | `security` | Validates SSH key permissions (600), scans for leaked secrets in tracked files |
| critical | `ssh` | SSH config managed correctly — wrong config blocks git push/pull |
| critical | `workflow` | LaunchAgents loaded — auto-sync and auto-doctor depend on this |
| important | `git` | Gitconfig, hooks path, delta pager, performance settings — daily git workflow |
| important | `chrome` | Work Chrome link routing — Slack/Mail links must reach ChromeWork |
| important | `shell` | Zsh symlinks, PATH, tool caches — broken shell config blocks everything |
| important | `editor` | Default editor set — affects git commit, crontab, etc. |
| performance | `macos` | Key repeat speed, Finder settings, animation removal — faster but not essential |
| performance | `tools` | CLI tools (fd, ripgrep, jq) — useful but the system works without them |
| cosmetic | `prompt` | Starship prompt config — purely visual preference |
| cosmetic | `jetbrains` | IDE keymap and settings — only for JetBrains users |
| cosmetic | `enterprise` | AWS, kubectl, Gradle — only needed by backend/DevOps roles |

## Adding a managed file

Check the file for secrets first. This repo is public and sync can push changes automatically.
Start with a regular file. Leave existing symlink templates in place.

```bash
chezmoi add ~/.config/foo/config.toml
chezmoi source-path ~/.config/foo/config.toml
```

The source holds a separate copy. After editing the local file, use
`chezmoi re-add ~/.config/foo/config.toml` to update the copy.
For an optional health check, add a line to the relevant `modules/<name>/doctor.sh`.
Use the actual source path from the command above, relative to `$DOTFILES_DIR`.

```bash
check_managed "managed.foo" "$DOTFILES_DIR/dot_config/foo/config.toml" "$HOME/.config/foo/config.toml"
```

## Adding a Homebrew package

```bash
dotfiles brew-add my-tool                  # core profile
dotfiles brew-add my-tool --full-only      # full profile only
dotfiles brew-add my-tool --cask           # GUI app
```

Adds shared packages to `Brewfile.core` and `Brewfile.full`. Use `--full-only` for full extras. Keep `--enterprise` additions in `.chezmoiscripts/run_onchange_brew.sh.tmpl`. Update the required package rows in agentbrew’s `revamp/data/brew-profiles.tsv` when profile requirements change.

## Adding a macOS default

```bash
dotfiles defaults-add com.apple.finder ShowPathbar 1 bool
```

Adds the `defaults write` command to the appropriate macOS script and creates a doctor check.

## Adding a LaunchAgent

See the step-by-step guide in [docs/architecture.md — Adding a LaunchAgent](docs/architecture.md#adding-a-launchagent). In short: create a plist template in `launchagents/`, gate it behind a profile in `should_skip_agent()` if needed, and run `chezmoi apply`.

## Adding time-tracking to a new script

`lib/stats.sh` is the single integration point for the time-saved feature surfaced by `dotfiles stats` and the shell-prompt widget. Any new bin script or LaunchAgent that does work the user could otherwise have done manually should call `log_run` after the work succeeds.

```bash
#!/bin/bash
set -euo pipefail

# shellcheck source=../lib/stats.sh
source "$(cd "$(dirname "$0")/.." && pwd)/lib/stats.sh"

# ... do the work ...

log_run sync                # 1 run × 3s estimate = 3s
log_run cleanup 5           # 5 units × 10s estimate = 50s
```

Two public functions:

- `log_run <task> [units]` — appends a JSONL entry to `$DOTFILES_STATS_FILE` (default `~/.dotfiles-stats.jsonl`). Best-effort: if the directory can't be created, it warns and returns silently — never fails the calling script.
- `get_time_saved_summary` — reads the stats file and prints a one-line summary like `42 runs, ~12m saved`. Used by `dotfiles-stats --oneliner` and shell-prompt widgets.

Per-task estimates live in `_task_estimate` inside `lib/stats.sh`. Adding a new task: add its name + per-unit-second estimate to the `case` block, source the lib in your script, and call `log_run <name>` after the success path. The recalc command (`dotfiles-stats --recalc`) re-applies the current estimates to historical entries so existing users' totals stay correct after estimate changes.

## Removing a managed file

```bash
chezmoi forget ~/.config/myapp/config.yaml
```

Confirm removal of the source copy. The local file stays in place.
Remove any matching `check_managed` line from the doctor module yourself.

## Switching profiles

```bash
dotfiles profile              # show current profile
dotfiles profile core         # switch to core (team-friendly; run `make count` for live module totals)
dotfiles profile full         # switch to full (opinionated; run `make count` for live module totals)
```

Changes the chezmoi `profile` data key and runs `chezmoi apply` to add/remove files and packages. Requires `yq`.

## Toggling enterprise mode

```bash
dotfiles enterprise           # show current status
dotfiles enterprise on        # enable enterprise config
dotfiles enterprise off       # disable enterprise config
```

Controls the `is_enterprise` chezmoi data key. When on, enterprise-specific SSH config, Brew packages, and doctor modules are activated. Runs `chezmoi apply` after toggling. Requires `yq`.

## Profiles

Selected at `chezmoi init` time (stored in `~/.config/chezmoi/chezmoi.yaml`):

| Profile | Modules |
|---------|---------|
| `core` | git, macos, ssh, tools, workflow, sync, security |
| `full` | core + shell, editor, jetbrains, terminal, prompt, extras, upgrade, claude, agentbrew, agent-browser, chrome, enterprise |

Profile controls which files chezmoi deploys (via `.chezmoiignore` conditions) and which Brew packages are installed (via the selected profile Brewfile).

## Testing

Test files live in `tests/*.bats`:

| File | What it tests |
|------|--------------|
| `chezmoi.bats` | File deployment (symlinks, copies, XDG, permissions, profiles) |
| `doctor.bats` | Check/fix/override framework |
| `cli.bats` | `dotfiles` CLI subcommands |
| `audit.bats` | Security audit (SSH, secrets, sensitive files) |
| `smoke.bats` | Script hygiene (shebang, executable, no hardcoded paths) |
| `stats.bats` | Time-tracking stats |
| `git-maintenance.bats` | Git's own maintenance scheduler setup |
| `git-safe.bats` | Safe git operations |
| `cleanup.bats` | Cache cleanup |
| `morning.bats` | Morning startup |
| `scaffolding.bats` | add, new-module, brew-add, defaults-add |

### Running tests

Linux CI runs affected tests on PRs and the full suite on pushes. Native cases
state why Linux skips them. Doctor and macOS-only suites run nightly and on manual dispatch of `macos.yml`. AI agents never run
them on a dev Mac: the hook `agent-hooks/block-local-tests.sh` refuses `bats`,
`make check`, `make test*` and `make e2e` in a dotfiles checkout. You, a human
in a terminal, can set `DOTFILES_ALLOW_LOCAL_TESTS=1` to run them yourself.
Agents run `make lint` only.

```bash
make test                     # affected tests only (fast, git-aware)
make test-changed BASE=HEAD~1 # use another base for affected tests
make test-all                 # full suite (cached)
make test-force               # full suite (no cache)
bats tests/doctor.bats        # run a single test file
bats tests/doctor.bats -f "check passes"   # run tests matching a filter
```

`make test` uses `bats-affected` to detect which test files cover your changed files.
`make test-changed` uses the same runner and defaults to `origin/feat/chezmoi`.
It reports an error if an explicitly chosen `BASE` cannot be resolved.
Both commands check existing test mappings and literal path references.
When a source has no targeted mapping, `test-changed` tries folder
prefixes and shortens the source name at its last dash.
Changing `tests/test_helper.bash` runs every Bats file. Makefile and library
changes select their linked checks. The runner skips a test file that already passed on the same commit with the same content of the changed files that select it, so after a fix only the tests that the fixed file selects run again. The install e2e in `make check` works the same way: it reruns only when a file that `tests/e2e/needs-e2e.sh` counts changed since its last pass. Hosted CI runs `make check` on the pull request.

### Writing tests

Tests use [bats-core](https://github.com/bats-core/bats-core). Each `@test` block is an independent test case:

```bash
#!/usr/bin/env bats
load test_helper          # sets up isolated $HOME, $DOTFILES_DIR, helpers

@test "my-script does the right thing" {
  # setup: create test fixtures
  create_file "$TEST_HOME/.config/myapp/config" "key=old"

  # act: run the command under test
  run "$BATS_TEST_DIRNAME/../bin/my-script" --flag

  # assert: check exit code and output
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "expected text"
}
```

#### Test helper functions (`test_helper.bash`)

| Function | What it does |
|----------|-------------|
| `create_file <path> [content]` | Create a file with optional content |
| `assert_symlink <path> <target>` | Assert file is a symlink to expected target |
| `assert_file <path>` | Assert regular file exists |
| `assert_no_file <path>` | Assert file does not exist |

The helper sets `HOME=$TEST_HOME` and `DOTFILES_DIR=$TEST_DOTFILES` so tests never touch your real home directory.

#### Common patterns

**Structural tests** — verify a script has expected properties without running it:

```bash
@test "my-script uses strict mode" {
  grep -q 'set -euo pipefail' "$BATS_TEST_DIRNAME/../bin/my-script"
}
```

**Functional tests** — run the script in an isolated environment:

```bash
setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "my-script creates config file" {
  run "$BATS_TEST_DIRNAME/../bin/my-script" init
  [ "$status" -eq 0 ]
  [ -f "$HOME/.myconfig" ]
}
```

`smoke.bats` validates script hygiene for all `bin/` scripts automatically (shebang, executable, strict mode, no hardcoded paths).

## Forking

1. Fork the repo
2. `chezmoi init --source <your-fork-path>` to set up
3. Delete modules you don't want from `modules/`
4. Your `~/.gitconfig.local` and `~/.zshrc.local` stay private (gitignored, never overwritten)

**CI on forks** uses Ubuntu for pull requests and pushes. See [CI setup](docs/ci-setup.md) for the separate macOS schedule.

## Removing modules

The pre-commit hook protects files in `modules/`. To remove a module, list its directory with a trailing slash. This keeps secret scanning and all other checks active.

```bash
git rm -r modules/mymodule
DOTFILES_INTENDED_DELETIONS="modules/mymodule/" git commit -m "chore: remove mymodule"
```

### Cross-module dependencies

Some modules depend on others. Verify before removing:

| Module | Depended on by | Notes |
|--------|---------------|-------|
| `tools` | shell (fzf/zoxide cache), git (delta pager) | Core utilities; most other modules are fine without it |
| `shell` | git (PATH for bin/), sync (stats) | Sets up `_dotfiles_bin` PATH |
| `extras` | macos (dockutil for Dock config) | macos gracefully skips if dockutil is missing |
| `agentbrew` | claude (MCP server registration) | Only matters if you use AI coding agents |

### Safe removal steps

1. Check the table above for anything that depends on the module
2. `git rm -r modules/<name>`
3. Run `dotfiles doctor` to verify no checks fail
4. Commit with `DOTFILES_INTENDED_DELETIONS="modules/<name>/" git commit`

## Conventions

- **Commit on `main`** — no feature branches for small changes
- **Conventional commits** — `feat:`, `fix:`, `docs:`, `chore:`, `test:`, `refactor:`
- **Header ≤72 characters**
- **Run `make lint` before every commit**; hosted CI runs portable tests and the nightly native suite
- **Use `fd` instead of `find`** everywhere
- **Never hardcode `$HOME` paths**
- **No company-internal URLs** in tracked files — use `~/.zshenv.secrets` (gitignored)

## For contributors at an enterprise / employer

This repo is public. If you're contributing while working at a company, follow
these rules to prevent accidental exposure of internal information:

**Do commit:**
- Generic patterns that work for any company (e.g., `example.com` placeholders)
- Enterprise features gated behind `is_enterprise` chezmoi data
- Doctor checks using `$IS_ENTERPRISE` guards

**Do NOT commit:**
- Internal URLs, intranet hostnames, or internal IP ranges
- Credentials, API tokens, or passwords — use `~/.zshenv.secrets`
- Proprietary tool names or internal project codenames
- Internal Slack channel names or JIRA project keys
- Employee names or email addresses

**Where to put sensitive config:**
- `~/.zshenv.secrets` — environment variables, API tokens, service URLs
- `~/.zshrc.local` — internal aliases, PATH additions, tool configurations
- `~/.gitconfig.local` — enterprise credential helpers, internal git hosts

**Before committing, run:**
```bash
dotfiles audit    # checks for secrets in tracked files
make check        # lint + tests
```
