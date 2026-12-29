# Install dotfiles (and agentbrew) with your AI agent

This file is a playbook for an AI coding agent (Claude Code, Codex).
A person starts it with one sentence:

> Install dotfiles by following https://github.com/fyodoriv/dotfiles/blob/feat/chezmoi/INSTALL.md

It sets up the Mac (shell, git, Homebrew packages, macOS settings, health
checks) and then agentbrew (skills, rules, and MCP servers for AI agents).

Agent: follow the steps below in order. Do not skip the plan or the
questions. Use your structured question tool (`AskUserQuestion` in Claude
Code) when you have one. Give every question its full context: what the
choice is, what each option does, and what changes for the person.

Use the [ranked feature guide](docs/feature-guide.md) to explain which
optional jobs or integrations are worth enabling for this person.

## 1. Choose where the code goes

Ask: "Where should I put the dotfiles code? It is a git clone; your config
links point into it, so keep it in place. agentbrew goes next to it."
Options:

- `~/apps/dotfiles` (recommended; the default the config expects)
- `~/code/dotfiles`
- `~/dotfiles`
- Another folder (let the person type a path)

Then clone it (or update an existing clone):

```bash
git clone https://github.com/fyodoriv/dotfiles.git <DIR>   # or: git -C <DIR> pull --ff-only
```

## 2. Explain the plan

```bash
bash <DIR>/bin/dotfiles-install plan
```

Show the person, in your own short words:

- what they need: Xcode Command Line Tools, Homebrew, git, Homebrew jq
  (not `/usr/bin/jq`), chezmoi; 10-20 minutes (core) or 30-60 (full); their
  Mac password once or twice; power and network. A line with `→ … will be
  installed` is a tool that `run` installs with Homebrew; `plan` installs
  nothing,
- their Mac today, from the "Your Mac today" lines: zsh start median, free
  disk, LaunchAgents, and the disk the chosen profile will use. `run` saves
  the same numbers before it changes anything, in an install receipt
  (`~/.local/state/dotfiles/install-receipt.json`, with the time to
  configured); later, `dotfiles metrics --gains` prints before vs now,
- what will change: shell and git config, Homebrew packages, macOS settings,
  background jobs, then agentbrew,
- that a backup is made first: config files, LaunchAgents, the chezmoi
  config, the listed macOS settings domains, Spotlight, and per-host
  preferences such as AirPlay Receiver,
- that restore replaces whole saved domains. It removes keys added since
  backup, including later edits by the user or an app. It does not undo
  power settings, login items, or App Nap changes in apps outside the saved
  domains (Slack, Outlook, Ghostty, and WebStorm),
- that a critical error restores the backup by itself and removes the files
  the install created, then each new folder that is empty. A folder that holds
  other files stays, so keys and settings made after the install are safe. A
  folder the install made that is now a link stays too, with everything behind
  it.
  Homebrew packages, caches and tools stay too (restore lists new paths),
- how to undo later: `bash <DIR>/bin/dotfiles-install restore` (it asks first; an agent passes `--yes` after the user says yes); to undo only the macOS defaults, `restore --group macos-defaults`.

If a prerequisite is missing, help install it first. Homebrew and the Xcode
tools ask for the person's password or show a dialog: tell them, and let
them type it. Then show the plan again.

If you just installed Homebrew, `plan` and `run` can find it in
`/opt/homebrew` or `/usr/local` before it is on your PATH. If the installer
prints a `brew shellenv` line, add it to `~/.zprofile` for future zsh
sessions. You can continue the install in the current terminal.

## 3. Ask for preferences

Ask these together, in one round:

1. "Which profile? **core** sets up the essentials: shell, git, and the main
   developer tools. **full** adds more apps and more background jobs (and,
   if you say yes to question 3, visual and app preferences)." core
   (recommended) / full.
2. "What name and email should your git commits use?" (free text; suggest
   the values from `git config --global user.name` / `user.email` if set).
3. "May I also change your macOS preferences? This covers keyboard repeat,
   Finder, Dock, animations, power settings (asks for your Mac password),
   login items, and trackpad gestures. Review the restore limits above.
   Without them, your Mac keeps its own settings." No, keep my
   settings (default) / Yes. Before the person answers, you can show each
   change as current → new: `bash <DIR>/bin/dotfiles-install plan --with-preferences`
   (it leaves out keys that already match). In a terminal the person can see,
   `run` also shows a checklist of each group, permission, and optional
   background job, with a "you lose" line for each unchecked item; say so
   before you start it, and let them answer it.
4. "Also install agentbrew? It gives your AI agents a shared set of skills,
   rules, and MCP servers, and keeps them in sync." Yes (recommended) / No.
   If yes, also ask agentbrew's three questions from
   https://github.com/fyodoriv/agentbrew/blob/main/INSTALL.md step 3
   (recommended set, background repair job, shell hook).
5. "Help make dotfiles faster: share anonymous performance numbers?" First
   run `bash <DIR>/bin/dotfiles-telemetry example` and show the person its
   output: what is sent, an example event, and the privacy promise (never a
   path, file name, host name, user name, argument, message, or content; no
   person profile; it goes to PostHog EU, where the maintainer reads the totals
   and averages; the shell start time before the install is a baseline
   measured before the yes; PostHog
   receives the request IP address, like any web server, but GeoIP lookup is
   disabled and no location is stored). Yes (recommended) / No. Never answer for the person. With no
   answer, pass no flag: the install records nothing, nothing is sent, and
   dotfiles asks the person on their next run in a terminal. Skip this
   question when `bash <DIR>/bin/dotfiles-telemetry status` shows
   `key: none`: with no key nothing is sent and nobody is asked.

Map the answers to flags: `--profile core|full`, `--name "<name>"`,
`--email "<email>"`, `--with-preferences` (for a yes to question 3; with
no flag the install changes no macOS preference), `--with-launchagents` (keep
every optional background job on; a new Mac starts with them off),
`--no-checklist` (never show the checklist), `--no-agentbrew`,
`--no-telemetry` (for a no to question 5; for a yes, run
`bash <DIR>/bin/dotfiles telemetry on` after the install), and
`--agentbrew-flags "<agentbrew flags>"` (for example `"--no-auto-repair"`).
To install another tool repo in the same run, add `--tool <git URL>` (repeat
it for more) and, after it, `--tool-flags "<its installer flags>"` (for
example `"--plugin acme"`). Each one is cloned read-only next to this repo
(push URL `DISABLED`) and its `scripts/install.sh run --yes` runs. The
install ends with a feedback step: `agentbrew contribute` for a fix PR and
`agentbrew report` for an issue.

## 4. Install

Get a clear yes to the plan, then run it in a terminal the person can see
(Homebrew may ask for the password):

```bash
bash <DIR>/bin/dotfiles-install run --yes --profile core --name "..." --email "..." [more flags]
```

Measure first. The first thing `run` does, before preflight or any change,
is save this Mac's "before" numbers to the install receipt: zsh start, free
disk, LaunchAgents, and the agent setup already there (Claude Code skills,
hooks, CLAUDE.md size, permission mode). Do not install anything by hand
before `run`, or the "before" numbers stop being before.

When the installer needs to save choices, it installs missing `yq` with
Homebrew first. If saving fails, the installer stops before apply and puts
back the previous chezmoi configuration.

The chezmoi configuration is `chezmoi/chezmoi.yaml` below `XDG_CONFIG_HOME`,
or below `~/.config` when that variable is not set. The backup records the
place, and restore writes there.

The script backs up, runs `chezmoi apply`, heals with `dotfiles doctor
--fix`, verifies with `chezmoi verify` and that zsh runs (errors zsh prints
while starting are a warning), and then runs
agentbrew's installer. On a critical error it restores the backup by itself
and exits 1. Tell the person what failed and whether restore succeeded.
Show any domains that failed and paths kept. Offer to open an issue
with the output. If the backup itself fails (for example on a file they
cannot read, such as a root-owned `~/.npmrc`), the script stops before any
change, restores nothing, and says "Nothing was changed"; help them fix the
file's owner and run again. A run that stops before the backup is complete
(Ctrl-C too) removes its backup folder, and `restore` without an id takes the
newest backup that holds files. A restore deletes only the files its backup holds. It stops before changing
files or LaunchAgents if chezmoi cannot read the current or backed-up schedule
settings.

A restore keeps files behind a folder that became a link after the install. It
also keeps them if the link now points elsewhere. It names each path and says
where the backup holds copies of them. A folder that was a link at install is
restored through the link. An older backup does not record its links, so restore
keeps every file behind a folder link.

Full restore also puts back the personal Vim, tmux, IdeaVim and Ghostty
files saved by that install. If you wrote a new config, restore keeps it
and prints both its path and the saved file's path. If you had no file,
restore removes the installed link or unchanged Ghostty copy.
If a tool's config fails to restore, the installer names the tool,
continues restoring the other files and settings, then exits with an error.
Older backups lack this record. Check for a `.before-dotfiles` file
beside each config before restoring these settings by hand.

## 5. Finish

Tell the person:

- open a new terminal to load the new shell,
- where the backup is and how to undo (`dotfiles-install restore`),
- `dotfiles` (or `/dotfiles` in an agent) shows what needs them any time and
  ends with the next command; `dotfiles config set <key> <value>` changes a
  setting,
- `dotfiles doctor` checks health; `dotfiles metrics` shows how the tools
  behave on their Mac,
- what the install changed: run `dotfiles metrics --gains` now (time to
  configured, before vs now), and again in about a week, when the automation
  minutes have had time to add up. Share it with the owner if they ask,
  for example in the install feedback issue,
- if anything in the install was wrong or confusing, they can fix it and
  send it upstream from their own fork. Offer to do it with them: create a
  branch, make the fix, add or update a test (`tests/*.bats`) and the docs,
  run `make check`, then show them `dotfiles contribute --dry-run`. After
  they say yes, run `dotfiles contribute --yes` (it forks the repo and opens
  a public PR; `--repo agentbrew` does the same for agentbrew; without
  `--yes` and without a terminal it refuses).
  `dotfiles metrics --share metrics.md` is a privacy-safe snapshot to attach.
