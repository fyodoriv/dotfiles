# FAQ

Common questions about setup, customization, and daily use.

---

## Setup

### Will this overwrite my existing config files?

No. Chezmoi uses symlink mode for most files — your `~/.zshrc` becomes a symlink to `home/zshrc` in the dotfiles repo. If a regular file already exists, `chezmoi diff` shows you what would change before `chezmoi apply` does anything. Your personal config lives in `~/.zshrc.local` and `~/.gitconfig.local`, which are never tracked or overwritten.

### Will this overwrite my SSH keys?

No. The dotfiles only manage `~/.ssh/config` (connection settings). Your private keys (`id_ed25519`, `id_rsa`, etc.) are never touched, tracked, or overwritten.

### What's the difference between `core` and `full` profiles?

| Dimension | `core` | `full` |
|-----------|--------|--------|
| Brew packages | essentials set — run `make count` on `core` | full profile set — run `make count` on `full` |
| macOS defaults | 89 (system) | 148 (+visual, +app prefs) |
| LaunchAgents | Essentials (gui-path, network-resilience, load-sampler, scratch-prune; sync and telemetry when opted in) | Essentials + agent Chrome, keep-awake, morning and weekly upgrade when opted in |
| Config files | zshrc, zshenv, gitconfig, starship, ssh | +tmux, Ghostty, lazygit, JetBrains |
| Best for | Team-wide baseline | Power users |

Start with `core`. Upgrade anytime: `dotfiles profile full && dotfiles apply`.

### What if I don't enable enterprise mode?

Everything works fine. Enterprise mode adds AWS CLI, kubectl, Gradle, Java 21, and enterprise SSH config. Skip it if you don't need those tools. Enable later with `dotfiles enterprise on && dotfiles apply`.

### Do I need to be on VPN during setup?

Only if cloning from a GitHub Enterprise host (e.g. `<your-ghe-host>`). Disconnect VPN before running `chezmoi init` — Homebrew downloads may time out behind the corporate proxy. Reconnect after setup.

---

## Customization

### Where do I put personal aliases and shell config?

`~/.zshrc.local` — sourced at the end of `.zshrc`, gitignored. Create it with `(umask 077 && touch ~/.zshrc.local)`.

### Where do I put API keys and secrets?

`~/.zshenv.secrets` — sourced by `.zshenv` on every shell startup, gitignored. Follow the [private setup instructions](../README.md#4-enterprise-secrets).

### How do I add a Homebrew package?

```bash
dotfiles brew-add <package>              # core formula
dotfiles brew-add <package> --cask       # GUI app
dotfiles brew-add <package> --full-only  # full profile only
```

### How do I switch profiles?

```bash
dotfiles profile full    # switch to full
dotfiles profile core    # switch back to core
dotfiles apply           # deploy the change
```

### How do I add a config file to be managed?

```bash
# Check for secrets before copying a regular file into the public repo.
chezmoi add ~/.config/tool/tool.conf
# To stop managing it later and keep the local file:
chezmoi forget ~/.config/tool/tool.conf
```

### I already have a dotfiles setup. Can I migrate?

Yes. See the [migration guide](migration.md). Chezmoi shows diffs before applying — you can review every change. Your personal config survives in `.local` files.

### How do I fork this for my team?

See the [forking guide](forking-guide.md). Key steps: fork the repo, update `.chezmoi.yaml.tmpl` prompts for your org, customize the Brewfile, remove modules you don't need.

---

## Daily Use

### How do I update when the repo changes?

```bash
dotfiles update   # pulls latest + re-applies
```

Automatic sync is off by default. Set `auto_sync: true` in the chezmoi
configuration and run `dotfiles apply` to install the sync LaunchAgent.
It runs at load and every 30 minutes. This setting also enables hourly
tooling sync. See [sync behavior](multi-machine.md#how-sync-works).

Run `launchctl print "gui/$(id -u)/com.dotfiles.dotfiles-sync"`.
Check `runs` and `last exit code`. Zero means the last run succeeded.

### What does `dotfiles doctor` actually check?

Health checks across modules: shell config, git settings, SSH permissions, macOS defaults, LaunchAgents, security posture, and more. Run `dotfiles doctor --list` to see all check IDs.

### `dotfiles doctor` shows failures — is that bad?

Not always. Some checks are informational (cosmetic severity). Run `dotfiles doctor --fix` to auto-repair what it can. For checks that don't apply to your setup, skip them permanently:

```bash
dotfiles doctor --skip <CHECK_ID>
```

`--skip` validates the ID first, so run `dotfiles doctor --list` to copy the
exact check ID. Typos are rejected without changing any overrides file.

### How do I check just one module?

```bash
dotfiles doctor --module git      # only git checks
dotfiles doctor --module security # only security checks
```

### How do I see all check IDs?

```bash
dotfiles doctor --list
```

### How do I permanently skip a check?

```bash
dotfiles doctor --skip <CHECK_ID>
```

`--skip` stores the skip for this machine only, in
`~/.config/dotfiles/overrides` (set `DOTFILES_LOCAL_OVERRIDES` to move it).
The tracked `.overrides` in the repo holds skips meant for every machine;
edit it by hand in a PR. Doctor reads both files. `--skip` avoids duplicate
entries and rejects unknown IDs; verify both files with
`dotfiles doctor --validate-overrides`.

### Where are doctor logs?

The proactive repair for stuck agent Git sessions logs to
`~/.local/share/dotfiles/logs/dotfiles-doctor.log` during `doctor --fix`
outside JSON and list modes. Interactive check results go to your terminal.

---

## Enterprise & Security

### How do I enable age encryption?

If you already have encrypted files, use their matching identity. For a
new setup without a key, run `age-keygen -o ~/.config/chezmoi/key.txt`.
Keep the private key safe. Print only its public recipient with
`age-keygen -y ~/.config/chezmoi/key.txt`.

Run `chezmoi init --prompt --source ~/apps/dotfiles` to repeat the questions.
Enable age encryption. Enter the public recipient if asked. The template
can reuse a saved placeholder and skip that question.

Before running `dotfiles apply`, check `~/.config/chezmoi/chezmoi.yaml`.
Set `data.use_encryption` to `true` and both `age.recipient` and
`data.age_recipient` to the public recipient.

See [key-rotation.md](key-rotation.md) for rotation procedures.

### What's the difference between runtime secrets and encrypted files?

Two layers:
1. **Runtime secrets** (`~/.zshenv.secrets`) — plaintext, gitignored, sourced at shell startup. For API tokens, passwords.
2. **Encrypted files** (`encrypted_*.age`) — tracked in git, decrypted by chezmoi using your age key. For secrets shipped by an org overlay (for example enterprise SSH config).

See [security-model.md](security-model.md) for details.

### What macOS defaults does this change?

89 system defaults (all profiles) plus 59 more on `full`. Categories: keyboard speed, Finder settings, Spotlight pruning/exclusions, 15-minute idle lock, animation removal, privacy/analytics opt-outs, power management. Review `macos.sh` for the full list. All changes are user-scoped except power management (`sudo pmset`).

### Are git hooks blocking or advisory?

- **Blocking**: secret scanning, forbidden file types, shellcheck, protected path deletions, excessive deletions
- **Advisory**: JIRA ticket reference, branch naming convention

To confirm a staged module deletion, run `DOTFILES_INTENDED_DELETIONS="modules/mymodule/" git commit` with your module name. All other checks still run. See [security-model.md](security-model.md#git-hooks) for details.

---

## Troubleshooting

### Shell startup is slow (>200ms)

Tool init caches are stale. Fix: `dotfiles doctor --fix --module shell`. Verify: `time zsh -i -c exit`.

### `command not found: brew`

Homebrew not on PATH. Check: `ls /opt/homebrew/bin/brew`. If missing, install Homebrew. If present, verify `~/.zshrc` is a symlink: `dotfiles doctor --fix --module shell`.

### `chezmoi apply` shows unexpected diffs

A tracked file was edited directly. Preview: `chezmoi diff`. Accept dotfiles version: `chezmoi apply --force`. Or keep your version: `chezmoi re-add ~/.zshrc`.

### LaunchAgents not running

Check that you enabled the job first. See the
[sync checks](troubleshooting.md#dotfiles-not-auto-updating-sync-launchagent-fails-silently).

```bash
dotfiles doctor --fix --module workflow
launchctl list | grep com.dotfiles
```

### `brew upgrade` fails with "same file: /opt/homebrew/bin/python3"

An old dotfiles script (removed 2026-10-27) linked `/opt/homebrew/bin/python3`
to the uv shim. Homebrew owns that path. Remove the link with
`rm /opt/homebrew/bin/python3 /opt/homebrew/bin/python3.13` (only when
`ls -l` shows them pointing at a uv or dotfiles path), then run
`brew link --overwrite python@3.15` or upgrade again.
`tests/brew-bin-python-ownership.bats` keeps it from coming back.

### How do I completely uninstall?

```bash
dotfiles uninstall          # removes symlinks and LaunchAgents
dotfiles uninstall --dry-run  # preview first
```

Personal files (`~/.gitconfig.local`, `~/.zshrc.local`, `~/.zshenv.secrets`) are preserved.

For the full symptom-first troubleshooting guide, see [troubleshooting.md](troubleshooting.md).

---

## What's the difference between dotfiles and agentbrew?

| | dotfiles | agentbrew |
|--|----------|-----------|
| **Manages** | Shell config, git, SSH, macOS defaults, LaunchAgents | AI agent config (MCP servers, skills, rules) |
| **Config files** | `~/.zshrc`, `~/.gitconfig`, `~/.ssh/config` | `~/.claude/` |
| **Tool** | chezmoi | agentbrew CLI |
| **Source** | `~/apps/dotfiles` | `Agentfile.yaml` in each repo |

Rule: never have both write to the same target path.

---

## Further Reading

- [Onboarding guide](onboarding.md) — full setup walkthrough
- Your organization's overlay onboarding doc — enterprise-specific steps
- [Troubleshooting](troubleshooting.md) — symptom-first fixes
- [Forking guide](forking-guide.md) — how to adopt for your team
- [Security model](security-model.md) — trust boundaries and audit
- [Key rotation](key-rotation.md) — age and SSH key procedures
- [Verify setup](verify-setup.md) — post-install checklist
