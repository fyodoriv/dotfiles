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

## Optional community macOS preferences

The [community preset](../mise/presets/community/community.toml) is a separate
review file. No profile loads it. It includes system preferences and app
choices such as keyboard repeat, language order and browser behavior.
Review the entries before selecting any for a base layer. Keep organization
and personal overrides separate as described in [#978](https://github.com/fyodoriv/dotfiles/issues/978).

The converter reads [Mathias Bynens’ .macos](https://github.com/mathiasbynens/dotfiles/blob/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos)
as data under the [MIT license](../mise/presets/community/LICENSE-MIT.txt).
The [drduh guide](https://github.com/drduh/macOS-Security-and-Privacy-Guide/tree/e9e78149b113b36cb9e5f93ae9f95c63441d623c)
informed two choices and contributed no rows. Keep quarantine enabled
and require a password immediately after the screen saver starts.
The preset also keeps app updates enabled but omits permission to restart
automatically because a restart can lose unsaved work.

Of 215 active writes, 179 become entries and [36 have skip reasons](../mise/presets/community/skipped.md).
Count each domain, key, scope and host once, including repeated dictionary
edits. This gives 175 of 211 keys overall (82.9%) and 159 of 176 macOS keys
(90.3%, Apple domains, global preferences and the Spotlight volume file).
Overall coverage misses 90% but exceeds the 70% script threshold. There is
no fallback script. Never run the upstream file to fill gaps.

The line comments and skip table identify 21 matching domain and key pairs
in [Apple’s profile schemas](https://github.com/apple/device-management/tree/4247d8083a5d86f9e10df303ba5f60d7e5f48f3c/mdm/profiles).
The converter uses booleans for the password switch and three update
switches that the source writes as integers. Apple deprecates four update
keys. A schema match does not prove that an unmanaged write still works.
All other entries are marked “not checked”. See the float and container
limitations below.

Regenerate with Python 3.11 or later from the repository root. The converter
checks the SHA-256 before writing files. Review all source lines, the skip
rules and the schema matches together when changing the pin.

```sh
cd mise/presets/community
work=$(mktemp -d)
curl -fsSL https://raw.githubusercontent.com/mathiasbynens/dotfiles/b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea/.macos -o "$work/.macos"
python3 convert.py "$work/.macos"
git diff -- community.toml skipped.md
```

For a preview on a disposable Mac account with mise 2026.12.2, continue
in the same shell. Use an empty project so no pilot config participates.
Check for zero parse errors. The dry run does not confirm live behavior.

```sh
cp community.toml "$work/mise.toml"
(cd "$work" && mise trust && mise bootstrap --only macos-defaults --dry-run)
```

## What is in the preset

| File | Selects | Contents |
|---|---|---|
| `mise/config.toml` | default (`core`) | 83 `core` macOS defaults, shell/git symlinks (`~/.zshrc`, `~/.zshenv`, …), core LaunchAgents, `Brewfile.core` formulae, universal git settings, hooks |
| `mise/config.full.toml` | `-E full` | 58 `visual`/`apps` defaults, full-only symlinks, `Brewfile.full` formulae and casks, full-profile agents (`atuin-daemon`, `chrome-dock-guard`) |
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

`apply` and `heal` also remove `fetch.pruneTags = true` from your global Git
config, because an earlier preset set it and it deletes local-only tags.
`--dry-run` only names the file. Other lines stay. A run that leaves out the
`settings` part (`--only`, `--skip`) keeps it. A mise undo point holds tracked
files only, so `dotfiles-mise undo` puts this setting back itself. The record of
a removal stays until an undo uses it.

## Why four hooks and workarounds exist

All 148 rows in `data/macos-defaults.json` parse as mise defaults. 140 are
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
