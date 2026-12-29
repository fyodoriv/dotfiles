# User Story: Add and Maintain Config

**Agent contract:** Claude Code + ChatGPT Work/Codex; shared memory required when configured; regression: tests/user-stories.bats.

Follow the [agent workflow acceptance](README.md#agent-workflow-acceptance) before context-dependent work.

> Manage regular files with chezmoi. Use dotfiles to add packages, defaults and health checks.

**Metric:** Managed files that drifted from the source (`chezmoi status` lines) — see [docs/metrics.md](../metrics.md#metrics).

**Tests:** tests/e2e/stories-e2e.bats, tests/scaffolding-help.bats, tests/chezmoi-enrollment.bats.

## Add a Config File

Check for secrets before adding a regular file to this public repo.

```bash
chezmoi add ~/.my-tool-config
chezmoi add ~/.config/tool/tool.conf
```

Chezmoi records a copy and keeps the nested path. The file in your home
directory stays a regular file. Use `chezmoi re-add` with the file path after
local edits. Use `chezmoi apply` with the path after editing the source copy.
[Add a doctor check separately](../../CONTRIBUTING.md#adding-a-managed-file) if needed.

## Add a Homebrew Package

```bash
dotfiles brew-add broot                          # core package
dotfiles brew-add iina --cask --full-only        # full-only GUI app
dotfiles brew-add helm --enterprise              # enterprise-only
```

Adds the package to both Brewfiles, just the full Brewfile, or the enterprise section of the install script. Prints `Next: dotfiles apply` — run that yourself; the `run_onchange` trigger detects the content hash changed and runs `brew bundle`.

## Add a macOS Default

```bash
dotfiles defaults-add com.apple.finder ShowMountedServersOnDesktop 1 bool
```

This adds a setting to `data/macos-defaults.json` and a matching doctor
check. For `bool`, use `1` or `true` to enable the setting and `0` or
`false` to disable it. The JSON stores a Boolean. The check expects the
number that `defaults read` returns.

## Add a Health Check Module

```bash
dotfiles new-module mymodule --severity important
```

Creates `modules/mymodule/doctor.sh` with skeleton checks and registers severity. The doctor auto-discovers it — no registration needed.

### Available check functions

| Function | What it verifies |
|----------|-----------------|
| `check` | Run a test command, optionally auto-fix |
| `check_advisory` | Warning-only check (audit advisory, never fails the run) |
| `check_not_checked` | A check that could not run: prints the reason and counts as skipped |
| `check_symlink` | Symlink exists and points correctly |
| `check_managed` | Chezmoi-managed file exists |
| `check_defaults` | macOS default matches expected value |

## Remove Managed Config

```bash
chezmoi forget ~/.my-tool-config
```

Confirm removal of the source copy. Your local file stays in place.
Remove any related doctor check from its module.

## Files Involved

| Location | Purpose |
|----------|---------|
| `home/*` | Existing symlink targets |
| `symlink_dot_*.tmpl` | Symlink template pointers |
| `dot_*`, `private_dot_*` | Copy-mode files |
| `modules/*/doctor.sh` | Health checks (auto-discovered) |
| `Brewfile.core` and `Brewfile.full`, `.chezmoiscripts/run_onchange_brew.sh.tmpl` | Profile packages and install script |
