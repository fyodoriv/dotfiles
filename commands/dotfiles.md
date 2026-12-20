---
description: Start dotfiles on this Mac (what is missing, what changed, what needs you) and walk the user through it
allowed-tools: Bash(dotfiles:*)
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

Run `dotfiles` with no arguments. If `dotfiles` is not on PATH, run `bin/dotfiles` from the dotfiles checkout (`chezmoi source-path` prints it; a new Mac uses `~/apps/dotfiles`). It is safe and fast: no sudo, and it applies or installs nothing without a yes. It prints one line each for set up, applied, background jobs, health, and updates, then a numbered "Needs you" list and a `Next:` line.

Then, answer first:

1. One line: is dotfiles up to date on this Mac? Use the ✓, !, ✗, and ? lines.
2. Each "Needs you" item: say in plain words what the command does and what changes for the user. Run it only after the user says yes:
   - `dotfiles apply --if-changed`: applies the waiting changes; it can take minutes, and macOS may show permission prompts.
   - `dotfiles install run --yes`: installs on a new Mac; it backs up first. Show `dotfiles install plan` before you ask.
   - `dotfiles update`: pulls, applies, updates agents and packages, then runs the doctor. Run it as `dotfiles update --yes` after the user says yes: without a terminal it refuses without `--yes`.
   - `dotfiles doctor --fix`: repairs the failing health checks.
   - `dotfiles-reload-launchagents`: reloads the background jobs; some of them start Chrome or a local model.
3. A step that needs sudo or a password: give the user the exact command to run in their own terminal. Never run sudo.

For a fresh health check, run `dotfiles --health` (1 to 2 minutes).

For the weekly work-session receipt, run `dotfiles maintenance status`.
Use `dotfiles maintenance retry` when the owner asks to retry a failed pass.
For report paths and eligibility, see [work-session maintenance](../docs/what-gets-changed.md#work-session-maintenance).

To attach after a slow browser start, run `dotfiles browser-connect <session>`
with your own session name. Keep using that name for later browser commands.

When a person must sign in to a disposable browser, run `temp-browser acquire --headed --owner "$AGENT_BROWSER_SESSION" --reason "sign-in"`. It opens a visible window in the background and prints the CDP port. Follow the [browser policy](../docs/agent-browser-policy.md#the-temporary-browser) for release and lease reuse.

To change a setting the user asks for, run `dotfiles config` (every setting, its value, its source, and the allowed values) or `dotfiles config <key>` (what one setting does). Then run `dotfiles config set <key> <value>`: it checks the value and saves it. Apply it with `dotfiles apply --if-changed` after the user says yes. Never hand-edit `~/.config/chezmoi/chezmoi.yaml` or generated agent config under `~/.claude/`.

To stop unattended uv Python downloads, run `dotfiles config set uv_python_downloads_never true`. Follow the apply step above, then verify with `dotfiles doctor --module security`.

To stop new shells from starting MLX, run `dotfiles config set shell_mlx_autostart false` and follow the apply step above. To check the installed launcher and package, run `dotfiles doctor --module local-llm`.

To stop a local Podman VM after an idle window, list machine names with `podman machine list`. Set the chosen name with `dotfiles config set podman_idle_machine <name>` and the window with `dotfiles config set podman_idle_minutes <minutes>`. An empty name disables the job. Follow the apply step above.

Every other command: run `dotfiles actions --json`. It lists every top-level `dotfiles` command, generated from `bin/dotfiles`: its usage `forms` and arguments, what it does, `subforms` (the sub-commands from the command's own usage header, for example `dotfiles config get <key>`), and four notes. `terminal_only`: why an agent cannot run it; give the user the command to run in their own terminal. `confirm`: what it changes that is hard to undo; say that in plain words and run it only after the user says yes. Each form with `needs_yes: true` takes `--yes`; pass it after the yes (without a terminal such a form refuses without `--yes`). `unattended`: why a confirm command takes no `--yes` (`apply`, `sync`); still ask first. `agent_note`: what to do differently. `dotfiles actions <name>` shows one command with its sub-forms; `dotfiles <name> --help` shows the rest.

If dotfiles fails, surprises you, or could clearly work better, offer once to report it (CONTRIBUTING.md "Report problems and ideas"). Show the user the exact text, and post only after they say yes.

For Glove80 keyboard profiles or pairing, run `dotfiles glove80 --help`. Ask before `dotfiles glove80 pair --yes`; the default keymap is a factory-layout assumption.

On a full-profile Mac with Ghostty or WebStorm, the first LaunchAgent setup
during `dotfiles apply` tries the native App Priority install. To retry a
failed setup or enable it manually, run `dotfiles priority-native install`.
To stay on the verified previous native build, run `dotfiles priority-native rollback`.
To pause priority changes until a manual install, run `dotfiles priority-native rollback --disable`.
A successful manual install enables automatic refresh again.

To enable the native status guard, run `dotfiles hook-native install`. To
restore the shell guard, run `dotfiles hook-native rollback`.

For "what does dotfiles send?", "is telemetry on?", or "stop sharing my numbers", run `dotfiles telemetry status` (the answer, pending events, last send) and `dotfiles telemetry example` (what is sent, an example event, the privacy promise). Neither sends anything. `dotfiles telemetry off` records a no. Run `dotfiles telemetry on` only after the user says yes: it records their yes. An agent run never shows the consent question; never answer it for the user.

For "how much does dotfiles help me?" or "is dotfiles worth it?", run `dotfiles metrics --gains` (shell start before the install, now, and with an empty zsh config; time to configured; with no install receipt it prints now and the empty-config start only) and `dotfiles stats` (runs and estimated time saved). Say which numbers are measured and that saved time is an estimate: runs times a fixed number of seconds per task.
