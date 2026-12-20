# Mise bootstrap pilot

Issue [#977](https://github.com/fyodoriv/dotfiles/issues/977) pilots
[`mise bootstrap`](https://mise.jdx.dev/bootstrap.html) (pinned **mise
2026.12.2**, commit `0fcd81954543cce79e4777fda01ad3d32872efcf`) as one engine
for dotfiles, macOS defaults, LaunchAgents, Homebrew packages, git settings,
and scheduled self-healing.

**Status: shadow pilot.** chezmoi, `Brewfile.core` / `Brewfile.full`, and
topgrade stay authoritative. Nothing in `dotfiles apply` runs `mise bootstrap`,
and `dotfiles doctor` skips the drift check until you adopt the preset. The
live heal loop (LaunchAgent loads, drifted preference goes `0 → 1 → 0`
unattended, and `--self-update` exits 0) is proven on a disposable GitHub-hosted
Mac by `scripts/ci-mise-heal.sh` (#979; run `gh workflow run macos.yml -f
mise_heal_only=true`). Managed-Mac MDM and endpoint-tool gates stay in #981,
and cutover happens one area per PR after those pass.

## What is in the preset

| File | Selects | Contents |
|---|---|---|
| `mise/config.toml` | default (`core`) | 83 `core` macOS defaults, shell/git symlinks (`~/.zshrc`, `~/.zshenv`, …), core LaunchAgents, `Brewfile.core` formulae, universal git settings, hooks |
| `mise/config.full.toml` | `-E full` | 58 `visual`/`apps` defaults, full-only symlinks, `Brewfile.full` formulae and casks, full-profile agents (`agent-keepawake`, `atuin-daemon`, `chrome-dock-guard`) |
| `mise/config.owner.toml` | `-E owner` | Opt-in agents that need an explicit yes today: telemetry consent, `capslock_control`, `endpoint_hardening`, agent-browser Chrome (9223), `sleepwatcher`, `pmset-drift-watch` |

Chezmoi owns the optional sync, upgrade, and morning schedules. The mise presets leave them alone. Run `dotfiles-mise heal` by hand.

Layer order follows the 2026-12-04 research: base `--adopt` (or `--config-dir
mise`), then a company `--from` repo (#978), then the machine's uncommitted
`~/.config/mise/mise.local.toml`.

**Ownership boundary:** agentbrew owns `~/.claude`, `~/.codex`, `~/.kiro`,
`~/.config/agentbrew`, `~/.config/opencode`, and MCP server configuration.
`scripts/lint-mise-preset.sh` runs in `make lint` and fails if any preset file
or hook declares or writes one of those paths or an MCP table.

## Commands

```bash
dotfiles-mise ensure       # install the pinned standalone mise into ~/.local/bin/mise
dotfiles-mise adopt        # link ~/.config/mise to this checkout's mise/ and bootstrap
dotfiles-mise plan         # dry run (mise bootstrap --dry-run)
dotfiles-mise status       # mise bootstrap status --missing + settings status git --missing
dotfiles-mise apply        # snapshot, track existing targets, then bootstrap --yes --force-dotfiles
dotfiles-mise heal         # apply --update --upgrade --self-update
dotfiles-mise undo         # mise dot undo --yes: restore tracked files changed by the last run
```

Pass `-E full` (or `MISE_ENV=full`) to include the full layer. `dotfiles
doctor --module mise` checks preset ownership and, once adopted, runs
`dotfiles-mise status`; `--fix` runs `dotfiles-mise apply`.

## Why four hooks and workarounds exist

All 150 rows in `data/macos-defaults.json` parse as mise defaults. 142 are
declarative (`[bootstrap.settings.macos.defaults."<domain>"]` plus one
`host = "current"` entry). The remaining 8 are written and verified by
`mise/hooks/post-defaults.sh` through `/usr/bin/defaults`, the same path as
`lib/macos_defaults.py`:

- **3 float32 keys** (`com.apple.dock` `autohide-time-modifier` and
  `expose-animation-duration`, `NSGlobalDomain` `com.apple.springing.delay`):
  macOS stores `0.12` as float32 `0.11999999731779099`, so mise 2026.12.2
  reports exact float64 drift forever. The hook compares with a `1e-6`
  tolerance and writes only on real drift.
- **`$HOME` expansion** (`com.apple.screencapture location`): mise writes
  strings literally, so the hook expands `$HOME/Desktop`.
- **4 container-gap keys** (`com.apple.Siri` `StatusMenuVisible` and
  `UserHasDeclinedEnable`, `com.apple.appstore` `ShowDebugMenu` and
  `WebKitDeveloperExtras`): when `~/Library/Containers/<domain>/` exists
  without `<domain>.plist`, mise reads only that container and reports `unset`,
  while `cfprefsd` (`/usr/bin/defaults read`) returns the real value. The hook
  checks any such container domain through `/usr/bin/defaults` with the same
  permissions as the current applier.

The other hooks:

- `mise/hooks/track-targets.sh` (`pre-dotfiles`) runs `mise dot track` on
  every existing declared target so `mise dot undo` can restore it (F8b), and
  refuses agentbrew-owned paths.
- `mise/hooks/pre-defaults.sh` runs `snapshot.sh --macos` once per apply,
  because `mise bootstrap unapply` removes files but never deletes a
  preference. Restore a snapshot from `~/.dotfiles-snapshots/` with
  `defaults write` if you roll back the defaults cutover.

## Verified against mise 2026.12.2 (gotchas)

These were measured with the pinned binary in a throwaway HOME and are pinned
by `tests/dotfiles-mise.bats` and `tests/mise-config.bats`:

1. **`mise dot track` inside `pre-dotfiles` needs `mise dot capture`.** A bare
   `mise bootstrap` holds the history operation lock across hooks, so a nested
   `mise dot track` waits 30 s and fails with `another history operation is
   running`. `dotfiles-mise apply` tracks existing targets *before* opening
   `mise dot capture -- mise bootstrap`, so even the first overwrite has a
   pre-bootstrap checkpoint and `mise dot undo` restores the original file.
2. **Whole-file entries need `--force-dotfiles` on first adopt.** Unlike
   `template` mode (which warns and overwrites), `symlink` and `copy` refuse
   to replace an existing regular file without `--force-dotfiles`. Because
   every target is tracked first, the overwrite is reversible with
   `dotfiles-mise undo`.
3. **Float keys must be TOML floats.** `autohide-delay = 0.0` and
   `com.apple.mouse.scaling = 3.0` are stored as plist `float`; writing `0` or
   `3` (TOML integers) causes a type-mismatch rewrite on fresh Macs.
4. **Scratch HOMEs must not sit behind symlinks.** On macOS `/tmp` →
   `/private/tmp` and `/var` → `/private/var`; mise history matches
   canonical paths, so `mise dot undo` cannot match `~` when `HOME` is under a
   symlinked temp dir. Bats canonicalizes the rehearsal HOME with `pwd -P`.
5. **Quote `~` in Bash `case` guards.** Unquoted `~/.claude` in a `case`
   pattern expands to `$HOME/.claude` and misses the literal `"~/.claude"`
   string returned by `mise dot status --json`.
6. **`WatchPaths` is not in mise 2026.12.2.** `pmset-drift-watch` keeps its
   300 s `StartInterval`; `WatchPaths` support is tracked as upstream
   contribution X08 in agentbrew's revamp plan.

## Running the rehearsal test

`tests/dotfiles-mise.bats` runs hermetically against a stub `mise` on CI. To
also run the real end-to-end rehearsal (adopt → drift → heal → undo) against a
pinned binary:

```bash
DOTFILES_TEST_REAL_MISE=/path/to/mise bats tests/dotfiles-mise.bats
```
