# Verify Your Setup

Post-install checklist. Run through these steps after completing the [onboarding guide](onboarding.md) to confirm everything is working. Enterprise users should also follow their organization's overlay verification steps.

## Quick Check

Run the quick health checks:

```bash
dotfiles doctor --quiet
```

Expected output: `✓ N passed  ⊘ M skipped` with exit code 0. On failure the line is `✓ N  ✗ F  ⊘ M  failing: <check IDs>` (up to 5 IDs, then `+N more`) with exit code 1. Run `dotfiles doctor --fix` first, then re-check.

## Step-by-Step Verification

### 1. Shell Configuration

```bash
# Verify symlinks
ls -la ~/.zshrc    # → ~/apps/dotfiles/home/zshrc
ls -la ~/.zshenv   # → ~/apps/dotfiles/home/zshenv

# Verify shell startup is fast
time zsh -i -c exit   # should be <200ms

# Verify PATH includes Homebrew
which brew   # /opt/homebrew/bin/brew (Apple Silicon) or /usr/local/bin/brew (Intel)
```

### 2. Git Configuration

```bash
# Verify gitconfig is managed by chezmoi (copy-mode, not a symlink)
chezmoi verify   # exit 0 means all managed files are up to date

# Verify personal config exists
cat ~/.gitconfig.local   # should show [user] name and email

# Verify hooks are active
git config --global core.hooksPath   # ~/apps/dotfiles/git-hooks

# Verify recommended settings
git config --global pull.rebase          # true
git config --global push.autoSetupRemote # true
```

### 3. SSH Access

```bash
# Verify SSH key loaded
ssh-add -l

# Test GitHub access
ssh -T git@github.com

# Test GitHub Enterprise (requires VPN)
ssh -T git@<your-ghe-host>
```

### 4. Homebrew Packages

```bash
# Verify Homebrew is functional
brew doctor

# Check the tools applicable to this Mac
dotfiles doctor --full --module tools
```

### 5. LaunchAgents

```bash
# Check the jobs expected for this Mac
dotfiles doctor --module workflow
launchctl list | rg com.dotfiles
```

The [job inventory](what-gets-changed.md#4-launchagents) lists schedules
and activation conditions. Profile, settings, and installed tools determine
which jobs you should see.

### 6. macOS Defaults

```bash
# Verify key repeat speed (should be 2 or lower)
defaults read NSGlobalDomain KeyRepeat

# Verify Finder shows hidden files
defaults read com.apple.finder AppleShowAllFiles

# Run the full macOS module check
dotfiles doctor --module macos
```

### 7. Security

```bash
# Verify SSH permissions
dotfiles doctor --module security

# Verify no secrets in tracked files
dotfiles audit
```

## Enterprise-Only Checks

Skip this section if `is_enterprise: false` in your chezmoi config.

### 8. Enterprise Tools

```bash
dotfiles doctor --module enterprise

# Expected: all checks pass for aws, kubectl, gradle, java
```

### 9. Age Encryption (if enabled)

```bash
# Verify key exists
ls -la ~/.config/chezmoi/key.txt

# Verify encrypted files decrypt correctly
chezmoi cat <path/to/encrypted_file>.age   # any encrypted_*.age from your overlay
```

## Understanding Doctor Output

`dotfiles doctor` uses these status indicators:

| Symbol | Meaning | Action |
|--------|---------|--------|
| ✓ | Check passed | None needed |
| ✗ | Check failed | Run with `--fix` or investigate |
| ⊘ | Check skipped | Module not enabled or check overridden |
| ↻ | Auto-fixed | Was broken, now repaired |

### Severity Levels

| Level | Meaning | Example Modules |
|-------|---------|-----------------|
| critical | Must fix — security or data risk | security |
| important | Should fix — affects daily workflow | git, shell, ssh |
| performance | Nice to fix — affects speed | macos, terminal |
| cosmetic | Optional — appearance or polish | prompt, editor |

Run only critical/important checks: `dotfiles doctor --severity important`

## Module Reference

Use the [module reference](module-reference.md) for the current check
inventory and the [ranked feature guide](feature-guide.md) for the benefit and
upkeep of each workflow.

- Check one module with `dotfiles doctor --module <name>`.
- List check IDs with `dotfiles doctor --list`.

## Common First-Run Issues

| Symptom | Cause | Fix |
|---------|-------|-----|
| Missing symlinks | First apply didn't run | `dotfiles apply` |
| Git hooks not active | `core.hooksPath` not set | `dotfiles doctor --fix --module git` |
| LaunchAgents not loaded | Plists not registered | `dotfiles doctor --fix --module workflow` |
| Shell startup slow (>200ms) | Caches not generated | `dotfiles doctor --fix --module shell` |
| Brew packages missing | Brew lifecycle script didn't run | `dotfiles apply` (triggers brew install) |

## Full Diagnostic Report

Generate a shareable markdown report of all checks:

```bash
dotfiles doctor --report > ~/Desktop/dotfiles-report.md
```

Or output as JSON for scripting:

```bash
dotfiles doctor --json
```

## Further Reading

- [Troubleshooting](troubleshooting.md) — symptom-first guide for specific issues
- [Onboarding](onboarding.md) — full setup walkthrough
- [Security model](security-model.md) — trust boundaries and audit capabilities
- [Module reference](module-reference.md) — detailed module documentation
