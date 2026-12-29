# Multi-Machine Synchronization

Guide for using these dotfiles across multiple machines — common for engineers with a work machine and a personal machine, or teams sharing a fork.

## How Sync Works

The `dotfiles-sync` LaunchAgent runs every 30 minutes when `auto_sync` is on.
That setting defaults to off. Enable it on a Mac with
`dotfiles config set auto_sync true`, then run `dotfiles apply`.

- The separate applied checkout fast-forwards from its upstream. Local changes
  or divergence stop the sync for review. It reapplies on a new revision, a
  stale apply record, or file drift. If the checkout is ahead of upstream
  or has diverged,
  sync exits with an error and applies nothing. Review the unpublished
  commits with `git log @{u}..HEAD` before retrying.
- If sync cannot identify the applied checkout, run `chezmoi source-path`
  and check that the directory exists. If the applied checkout cannot fetch,
  check the remote. Both errors fail the run. Retry with `dotfiles sync`.
- In the canonical source checkout, sync can commit existing tracked edits and
  staged files. Review and stage new files. Commit deletions explicitly. Background
  sync skips pushes to protected public remotes. Publish those changes through
  your normal reviewed Git workflow.
- Sync asks the remote for its default branch before it commits. It repairs
  a missing or stale `origin/HEAD` and reports a change of branch. A dry run
  checks the remote and leaves the local reference alone.
- Offline, sync reports the recorded branch and leaves `origin/HEAD` in place.
  The record alone cannot authorize a commit. On other branches, including
  a branch that tracks a different upstream branch, sync only fetches and
  reports. Work in progress stays uncommitted.
- When sync cannot tell the default branch (for example offline with
  `origin/HEAD` unset), it commits nothing, logs the `default_unknown` error
  code and exits nonzero. Fix it with `git remote set-head origin --auto`.
- A failed apply exits nonzero and is retried on a later run. On a second Mac,
  enable sync or update manually to pick up a published change.
- Sync stops, exits nonzero and logs the `unmerged` error code before any
  apply, commit or push when the checkout has unmerged paths or an unfinished
  merge, cherry-pick, revert or rebase. `git pull --autostash` exits 0 even
  when re-applying the stash conflicts, so without this check `git add -u`
  would commit and push the conflict markers. See
  [Handling Merge Conflicts](#handling-merge-conflicts).

An apply never unloads the `dotfiles-sync` LaunchAgent while a sync runs, because unloading kills the run. This covers the sync's own `chezmoi apply` and a manual `chezmoi apply` that starts while launchd runs a sync (the sync holds `~/.dotfiles.lock`). The apply writes a marker in `~/.local/state/dotfiles/pending-reload/`, and the sync reloads the agent once after it ends.

---

## Setting Up a Second Machine

### 1. Clone the repo

```bash
git clone git@github.com:<your-org>/dotfiles.git ~/apps/dotfiles
```

Use the same clone path on every machine — the default is `~/apps/dotfiles`.

### 2. Initialize chezmoi

```bash
chezmoi init --source ~/apps/dotfiles --apply
```

Chezmoi will prompt you for configuration values. These are stored per-machine in `~/.config/chezmoi/chezmoi.yaml` and are **not** synced via git — each machine has its own config.

> **Tip:** You can use different settings per machine. For example, `core` profile on a work machine and `full` on a personal machine. See [Per-Machine Differences](#per-machine-differences) below.

### 3. Set up personal config

These files are machine-local and not tracked in git:

```bash
# Git identity (required). Keep any file created during initialization.
cp -n ~/apps/dotfiles/gitconfig.local.example ~/.gitconfig.local
# Edit ~/.gitconfig.local in place with your name and email

# Personal shell config (optional)
(umask 077 && touch ~/.zshrc.local)

# Secrets (optional — different credentials per machine)
[ -e ~/.zshenv.secrets ] || install -m 600 ~/apps/dotfiles/home/zshenv.secrets.example ~/.zshenv.secrets
```

### 4. Verify

```bash
dotfiles doctor --fix
```

---

## Per-Machine Differences

Each machine has its own chezmoi config (`~/.config/chezmoi/chezmoi.yaml`). Common variations:

| Setting | Work machine | Personal machine |
|---------|-------------|-----------------|
| `profile` | `core` | `full` |
| `is_enterprise` | `true` | `false` |
| `use_ai_tools` | `true` | `false` |
| `auto_upgrade` | `false` | `true` |
| `use_encryption` | `true` | `false` |

For a profile change alone, run `dotfiles profile full` or
`dotfiles profile core`. This also applies the profile.

A normal init reuses saved answers. To repeat the setup questions on this
machine, use `--prompt`. For encryption, also [check the recipient](faq.md#how-do-i-enable-age-encryption).

```bash
chezmoi init --prompt --source ~/apps/dotfiles
dotfiles apply
```

Or edit directly:

```bash
$EDITOR ~/.config/chezmoi/chezmoi.yaml
dotfiles apply
```

### Machine-Local Shell Config

Use `~/.zshrc.local` for machine-specific aliases, PATH additions, or tool config. This file is gitignored and sourced at the end of `.zshrc`.

```bash
# Example: work machine only
export KUBECONFIG=~/.kube/config-work
alias vpn="networksetup -connectpppoeservice 'Work VPN'"
```

---

## Handling Merge Conflicts

The applied checkout requires a fast-forward. A canonical checkout can rebase its local work during sync. If both machines edit the same file, inspect where the divergence occurred before resolving it.

### When conflicts happen

The sync agent logs a warning and stops. It never applies, commits or pushes a file with conflict markers. When the autostash could not be re-applied, your local edits are in the files as conflict markers and also stay in `git stash list` (`autostash`); drop that entry after you resolve. Check the log:

```bash
cat ~/.local/share/dotfiles/logs/dotfiles-sync.log | tail -20
```

### Resolving conflicts

```bash
cd ~/apps/dotfiles

# See what's conflicted
git status

# Fix conflicts in your editor
$EDITOR <conflicted-file>

# Mark resolved and continue
git add <conflicted-file>
git rebase --continue

# Verify and push
dotfiles doctor --fix
git push
```

### If rebase is stuck

The sync agent detects stuck rebases and aborts them automatically. If you need to do it manually:

```bash
cd ~/apps/dotfiles
git rebase --abort
git pull --rebase
```

### Preventing conflicts

- **Edit on one machine at a time** — make changes, wait for sync, then edit on the other
- **Use `.zshrc.local`** for machine-specific config instead of editing tracked files
- **Commit frequently** — smaller commits merge more cleanly

---

## Multiple Remotes

You can push to multiple git remotes (e.g., GitHub.com and GitHub Enterprise):

```bash
cd ~/apps/dotfiles
git remote add ghe git@<your-ghe-host>:<org>/dotfiles.git
```

The sync agent automatically discovers all remotes and pushes to each one. It pulls from `origin` by default.

---

## Monitoring Sync Status

### Check last sync

```bash
tail -5 ~/.local/share/dotfiles/logs/dotfiles-sync.log
```

### Verify LaunchAgent is running

```bash
launchctl list | grep dotfiles-sync
```

### Manual sync

```bash
dotfiles sync              # commit + push + pull
dotfiles sync --dry-run    # preview what would happen
```

### Sync frequency

The LaunchAgent runs every 30 minutes (`StartInterval: 1800`). To change the interval, edit `launchagents/com.dotfiles.dotfiles-sync.plist.tmpl` and run `dotfiles apply`.

---

## Protected Files

Some files are excluded from auto-sync to prevent accidental commits. List them in `.sync-protect`:

```bash
cat ~/apps/dotfiles/.sync-protect
```

Protected files require manual `git add && git commit` to sync. This is useful for files that need careful review before sharing across machines (e.g., `TASKS.md`).

---

## Troubleshooting

### Changes not appearing on the other machine

1. Check sync is running: `launchctl list | grep dotfiles-sync`
2. Check for errors: `tail -20 ~/.local/share/dotfiles/logs/dotfiles-sync.log`
3. Try manual sync: `dotfiles sync`
4. If offline, sync resumes automatically when network returns

### Sync keeps failing

Most common cause: stuck rebase from a conflict.

```bash
cd ~/apps/dotfiles
git status                # look for "rebase in progress"
git rebase --abort        # clear it
dotfiles sync             # retry
```

### Different Homebrew packages per machine

Brew packages are managed by chezmoi lifecycle scripts. Both machines get the same packages for their profile (`core` or `full`). To install something on only one machine, use `brew install <package>` directly — it won't be tracked in the dotfiles.

### Age encryption on multiple machines

If you use age encryption, each machine needs the same age key:

```bash
# On the first machine, copy your key
cat ~/.config/chezmoi/key.txt
# On the second machine, paste it
mkdir -p ~/.config/chezmoi
# Paste key content into key.txt
chmod 600 ~/.config/chezmoi/key.txt
```

The age key is never tracked in git. Transfer it securely (e.g., AirDrop, encrypted message, or password manager).

---

## Personal Agent Files

dotfiles moves shell and git config, and agentbrew rebuilds the shared agent
config from its sources (`agentbrew sync`). Neither moves the files you wrote
for your own agent: memory, personal skills, and hand-edited rules or
settings. Keep those in a **private** git repo of their own.

| Part | In the private repo? |
|---|---|
| Memory, personal skills, personal rules and settings | yes |
| Files agentbrew generates (synced skills, deployed rules, MCP config) | no: `agentbrew sync` rebuilds them |
| Secrets (OAuth client files, MCP URLs with keys, API tokens) | never: keep them in your password manager |
| Logins, tokens, sessions, caches, transcripts | no: log in again on each Mac |

### Back up

1. Use an allow-list `.gitignore` in the agent folder (`*` first, then `!`
   lines for the folders you keep), so a new cache never lands in git.
2. Before each commit, scan the staged files for secrets and stop on a hit
   (for example a refresh token, an OAuth client secret, or a key in a URL).
   Use `gitleaks protect --staged --redact`, so it prints file names only,
   never the matched value.
3. Commit with a conventional message. The `commit-msg` hook (installed
   globally by dotfiles) rejects others. Push only to a private remote. Check with
   `gh repo view <repo> --json visibility`.

### Restore on a new Mac

1. Install dotfiles (see [onboarding.md](onboarding.md)), then agentbrew
   (`agentbrew sync`).
2. Clone the private repo into the agent folder.
3. Put the secret files back from your password manager.
4. Re-register each MCP server or connector and log in to each account.
5. Run `dotfiles doctor` and `agentbrew status`, then start a session and
   confirm that the memory and personal skills load.

### Share with another person

Share skills, never memory or secrets. Package the skills as an agent plugin
or a skill source repo they add with agentbrew. Each person logs in with
their own accounts, so actions show under their name.

## Further Reading

- [Onboarding guide](onboarding.md) — full setup walkthrough
- [Key rotation](key-rotation.md) — rotating age and SSH keys
- [Troubleshooting](troubleshooting.md) — symptom-first fixes
- [Security model](security-model.md) — how secrets and encryption work

## Keep agent workflows consistent

`dotfiles apply` merges shared, plugin, owner, local, and model layers into
`~/.config/agentbrew/Agentfile.yaml`. `dotfiles update` selects that merged file
after apply, including when apply creates it during the update. It uses the
base `Agentfile.yaml` only when no merged file exists. The PATH command,
checkout shim, and dry-run use the same rule. Owner settings stay local.

Agentbrew deploys those sources to Claude Code and ChatGPT Work/Codex. Run
`dotfiles actions --json` for the current CLI surface and follow the
[agent workflow acceptance](user-stories/README.md#agent-workflow-acceptance)
for shared recall and missing-memory behavior. Each host authenticates its
own accounts. File sync does not copy login state, opt into memory privacy
settings, transfer private records, or create account schedules.
