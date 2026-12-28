# Orca on macOS

Orca is optional. [Download Orca](https://orca.dev/) and move the app to
`/Applications/Orca.app`. The bare Homebrew cask `orca` installs Plotly software.
Use Orca’s built-in updater for the downloaded app.

The bundled CLI is `/Applications/Orca.app/Contents/Resources/bin/orca`.
On the next apply, dotfiles links it as `.local/bin/orca` under your home directory and keeps
any existing `orca` entry. Reopen the shell and run `command -v orca`.

## Bundled skills

Let Orca manage these skills for Claude and Codex. Preview the links first.

```sh
orca skills install --agent claude,codex --skill orca-cli --skill orchestration --skill orca-computer-use --dry-run
```

Review skipped copies before repeating without `--dry-run`. Keep one copy
per skill. Use `orca-cli` for the embedded browser. Agentbrew’s
`agent-browser` is separate. After app updates, run `orca skills update --all`.

## Worktrees and socket

Edit the checkout under `orca/workspaces/<repo>/<name>` in your home directory.
Never edit the live checkout. `dotfiles-sync` commits it automatically. Review
[Codex account and trust settings](agentbrew-setup.md#use-the-terminal-codex-setup-in-orca)
before opening an unfamiliar repository.

A sandbox can deny access to Orca’s runtime socket (`EPERM`). Retry the
command in a regular terminal with Orca running. Keep socket permissions
intact. Never share the runtime file.

Run `dotfiles doctor --module orca` for
[version, PATH, hooks, runtime file mode 600 and Codex trust](module-reference.md#orca-conditional).
For duplicate hooks, see [hook diagnostics](agent-hooks.md#orca-hooks-in-the-shared-hook-files).
