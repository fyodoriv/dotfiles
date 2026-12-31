# Agent hooks and wrappers

This text moved here from `AGENTS.md` so the always-loaded file stays short. `AGENTS.md` keeps a summary and links here. The text is unchanged.

## Hook-based enforcement (post-2026-05-27)

`dotfiles apply` links the hooks into `~/.config/dotfiles/hooks/`. A file or
folder there that is not a link is your own. The installer first moves it into
a new `saved.*` folder next to the hooks and prints that path.

`dotfiles hook-native install` builds the status shortcut offline and enables
it for the dangerous-Git guard. `dotfiles hook-native rollback` restores the
shell guard. The guard checks the binary digest before use and blocks if a
selected native execution cannot provide a valid completion receipt. Other
commands fall back to the existing guard. Fallback input is stored locally in
an owner-only temporary file, unlinked before it is written and closed on exit.
The guard uses the calling process’s `TMPDIR`. It uses `/tmp` only when
`TMPDIR` is unset or empty. An unwritable directory stops the fallback.

`bin/gh` and `git-hooks/commit-msg` are **backstop** enforcement now. The
primary enforcement happens via agentbrew Claude Code hooks deployed to
`~/.claude/codeassist/hooks-scripts/` and wired into `~/.claude/settings.json`.

For public writes, `bin/gh` blocks a failed private pattern scan without
printing the expression. On the owner’s public repos, it also checks that
each configured pattern compiles before scanning the text. See the
[privacy gates](privacy-gates.md) for the local check. Both wrappers use
the committed public repository list. The hook and `bin/gh` share the
same pattern lookup and one-use grant path.

Use `-F file` or `-F -` (stdin) in place of `--body-file` for PR and
issue creation, edits, comments, and PR reviews. Both forms apply the
same attribution rules. For regular body and release notes files, the
wrapper passes the privacy scan's copy to the attribution filter or directly
to GitHub CLI. Replacing the original file cannot change the checked input.
When the wrapper passes that copy directly to GitHub CLI, it forwards
TERM, INT and HUP to the child. It waits for the child to exit, removes
the copy and returns the child's exit status. Calls that need no cleanup
still replace the wrapper with GitHub CLI.

In `gh api`, `-F` still supplies a field.
A `gh api -F body=@file` value (also `@-`) of a comment, issue or pull
request call goes through the same attribution filter. A file without an
attribution line keeps its typed reference and bytes. Other calls stay
unchanged. The call is read from the path after `repos/<owner>/<name>/`, so a
repository named `issues` or `pulls` changes nothing. For `gh api graphql`,
the filter also reads a mutation in `-F query=@file`, on github.com targets.

For API writes, use a literal owner and repository when the checkout
cannot resolve them. Supply literal text with `--raw-field`. The wrapper
asks for explicit values when it cannot check a typed substitution.
It checks repository creation and publication against the request body.
Only the last `--input` supplies that body. Use `--input -` for stdin.
The wrapper preserves typed stdin references and removes temporary
payloads when the command exits.

For agent-authored `gh pr create` bodies, `bin/gh` checks the
[common opening](ship-it-reference.md#default-pr-body-skeleton) and prints
the template on refusal. Replace each placeholder with a value on the
same line. For an exempt change, replace the whole prediction block with
one line naming the existing gate, for example `Exempt: make lint`.
The wrapper rejects unfilled values such as `...` and `<gate>`.
The hosted prediction check still grades the values where enabled.

`gh pr new` runs the same checks as `gh pr create`. For either command,
use a regular file or pipe the body to `--body-file -`.
The wrapper also reads piped `/dev/stdin` and process substitutions through
`/dev/fd/N`. It scans the body for private references, filters attribution
and checks cross-repo approval before calling `gh`. It refuses named FIFO
paths because opening one can wait indefinitely for a writer.

The Claude Code hooks fire ahead of the dotfiles wrappers — they catch
violations at the `PreToolUse` protocol layer, before the wrapper ever
runs. The wrappers stay because:

- Non-Claude shells (interactive zsh, scripts, manual `gh pr create`) bypass
  Claude Code's hook layer entirely. The dotfiles wrappers catch them.
- The wrapper's MUTATE logic (strip foreign attribution + append canonical
  Fyodor footer) is harder to express as a Claude Code hook (PreToolUse
  can't cleanly rewrite tool_input). The hook WARNS; the wrapper MUTATES.
- The commit footer goes before a trailing git trailer block (`Task:`,
  `Signed-off-by:`), so git still reads those trailers. With no trailer
  block, the footer goes at the end.
  To check trailers like `git log` does, run
  `git interpret-trailers --parse --no-divider`: without the flag, git stops
  at the footer's `---` line and misses them.

`dotfiles/lib/strip-agent-attribution.sh` is the **single source of truth**
for the agent-attribution regex set. Both the dotfiles wrappers and the
agentbrew hooks source the same logic — `agentbrew/hooks/lib/strip-agent-attribution.sh`
is a copy maintained in sync via a CI lint (or manual update on drift).

The 8 deterministic hooks deployed today:
1. `code-no-timestamps` — blocks Write/Edit with `// YYYY-MM-DD` in source
2. `gh-pr-body-attribution` — warns on foreign attribution in PR body
3. `gh-pr-body-requires-rationale` — blocks PR body without Why/ticket
4. `git-commit-conventional` — enforces conventional commits on `-m`
5. `git-strip-agent-attribution` — warns on foreign attribution in `-m`
6. `no-git-add-all` — blocks `git add -A` / `.` / `-u` (multi-agent safety)
7. `no-force-push-protected` — blocks `git push --force` to main/master/develop
8. `no-commit-no-verify` — blocks `git commit --no-verify` (no bypass — iron rule)

See `agentbrew/hooks/manifest.yaml` for the canonical hook source and
`agentbrew/docs/research/deterministic-rules-via-hooks.md` for the
migration architecture.

The managed `git` wrapper enforces Rule 9 on agent commits and pushes.
It rejects any command-local `core.hooksPath` setting, even if a later
setting replaces it. This covers `-c`, `--config-env`, indexed keys under
`GIT_CONFIG_COUNT`, and `GIT_CONFIG_PARAMETERS`. Leave the configured hook
directory in place. Push approval cannot override this check.

The wrapper treats abbreviations such as `--no-verif` like `--no-verify`.
It blocks hook skips on commit (including `-n`). On push, the existing
approval must cover the remote and ref. `git-safe` uses the same checks
when it delegates to the managed wrapper.

When a Claude Code Bash session opts in to Agentbrew's Git script guard,
Dotfiles shell startup keeps that managed guard first on PATH. Allowed
calls still pass through the Dotfiles Git wrapper. If the system Git
probe fails, the fallback skips the Agentbrew guard and looks for Git.
If the Claude command hook rewrites PATH, the session marker lets the
Dotfiles wrapper ask the managed guard for a decision. Dotfiles still
runs each allowed Git operation once.

## One Bash hook: bash-hooks.sh (#921)

For large quoted writes, the local test guard scans for the letters of
`bats` and `make` in order. It accepts gaps for shell escapes. Repeated
partial names no longer multiply the search. The dispatcher regression
times a 60 KB note and checks that a test command after it still blocks.
For long inputs the PATH hook uses Perl for path replacements and JSON
slash normalization. This avoids Bash 3.2 scanning every suffix.

The dotfiles Agentfile registers one `PreToolUse` Bash hook,
`agent-hooks/bash-hooks.sh`, with `timeout: 60`. An agent starts every
registered hook as its own program on every Bash call and waits for the
slowest. Five separate dotfiles hooks took 4 to 24 s each on a loaded,
managed Mac, mostly in program start-up.

The Perl supervisor checks once per second that the dispatcher still exists.
The launcher can exit after starting the dispatcher. A backup process leads
a private group containing the worker, guards, long Git check, timer and
their helpers. When the worker exits, the supervisor drains the buffered
reports without waiting for helpers to close their copies of the pipe.
The backup must acknowledge a release byte before any verdict can pass.
The supervisor then kills the group and verifies the leader's exit.
If the backup dies early, the supervisor kills the group and refuses the
call. If the supervisor dies, the backup sees EOF and kills the group.
Supervised Git checks use GNU timeout's `--foreground` option so that
`gh` stays in this group.

The dispatcher blocks with exit 2 if supervision fails, a signal kills
the worker or an individual check, or the call exceeds 45 seconds.
Standalone and supervised guards call `refuse` from `agent-hooks/refuse.sh`.
It ignores SIGPIPE, uses the shell's printf without temporary storage and
exits 2 even if the diagnostic fails. Call it without arguments to relay
an existing refusal. The dispatcher's final message uses its timed mode.
`make lint` checks for refusal messages and direct refusal exits outside
the helper.

Supervised guards write messages to a private blocking pipe. The supervisor drains
it alongside the separate completion reports, stops the helper group,
then forwards messages if the runner can read them. A full or closed
error pipe can drop a diagnostic. The refusal still returns exit 2
with empty stdout.

The supervisor measures elapsed time with a monotonic clock, including
the last write of the PATH update. A stalled or broken stderr pipe cannot
change the refusal. The final diagnostic gets at most one extra second
of write time and the dispatcher still exits 2 if the write fails.

Each guard and the PATH updater reports its exit code before returning.
The supervisor compares those reports with the statuses Bash observed.
Missing or mismatched reports block the call and discard the PATH update.
An explicit PATH updater exit above 128 still passes through unchanged.

The dispatcher owns the EXIT trap in each guard and updater subshell.
Sourced scripts must leave it in place and keep descriptor 5 open. Use a
nested subshell for a separate cleanup trap. The dispatcher must report
the original exit status exactly once in a `done` record on descriptor 5.

- It reads the hook input once, with bash builtins, and reads the command
  once with `plutil`. Guards read `cwd` from that input in parallel after
  their fast exits. The hook loads the PATH setup once.
- The combined hook clears `DOTFILES_PYTHON3` and `DOTFILES_PYTHON3_13`
  for its process and skips both Python lookups (#1366). No guard, PATH
  updater or dotfiles shim reads either variable. The Git guard calls
  `/usr/bin/python3` directly for document boundaries. Standalone hooks
  and `with-endpoint-path.sh` keep the usual interpreter checks.
- The guards find `jq` and `find` on PATH. The combined hook skips the
  unused `DOTFILES_JQ` and `DOTFILES_FIND` lookups and reuses its hook
  directory when it needs to locate the checkout.
- It runs the four guards side by side, each in a forked subshell of the
  same process: `block-guard-limits-edit.sh`, `block-local-tests.sh`,
  `require-heavy-run.sh` and `block-dangerous-git.sh`. Each guard keeps its
  own fast exit and its own opt-out variable.
- The queue guard passes eligible replacements to `prepend-endpoint-path.sh`.
  Otherwise the dispatcher calls the PATH updater on the original input.
  The updater builds the PATH prefix only for commands that need it.
  Its JSON is the hook output, unless a guard blocks.
- Exit 2 from any guard blocks the call with that guard's message. Other
  explicit guard errors are reported on stderr and do not block.
- Each guard still works as a standalone hook with the same verdicts.
  Inside `bash-hooks.sh`, the Git guard skips the native `git status`
  shortcut: it would start a second program.
- The `Shell` and `Task` PATH hooks and the `Edit`/`Write` guards stay
  separate entries.

Add a new Bash guard to `_dotfiles_guards` in `bash-hooks.sh`, not as a new
Agentfile entry. To time the hooks of one Bash call, started at once:

```bash
scripts/bash-hooks-benchmark.pl --runs 30 agent-hooks/bash-hooks.sh
```

It prints the p50, p95 and longest run time and the CPU time per run.
`tests/agent-hooks-bash-hooks.bats` checks that the Agentfile has one
dotfiles Bash hook and that its p95 stays under half its timeout.

## block-dangerous-git (dotfiles hook)

The guard blocks missing, empty, or malformed command input. It reports a clear
error instead of allowing an unparsed command to proceed.

The guard has its own time limit (#1557). A hook that passes the limit of the
hook runner does not block, so the command would run unchecked. For a command
over 2 KB the guard runs its checks in a child process. After 20 s
(`DOTFILES_GIT_GUARD_LIMIT`, in seconds) it kills the child and refuses the
command. Standalone, it kills the child and timer groups. Under the dispatcher,
both stay in the worker group for cleanup as described above.
A child that dies from a signal also refuses. Both messages name the next step:
save the long text with the Write tool, then run one short command that reads it
(`git commit -F <message-file>` or `gh pr create --body-file <body-file>`). The
`bash-hooks` time-limit refusal names the same step.

The replaced-history check starts `git`. Plain calls share one check per
folder in a command. Calls with explicit Git directory, worktree or history
options use their own check, including the default branch lookup. A folder is
remembered only after a definite answer from `git`: a pass, "not a repository",
an unborn `HEAD` or no default branch. After a timeout, a signal or another error
the next push in the same command asks again. The same holds when the check
finds `origin/main` or `origin/master` after a lookup error. A block is not
remembered.

Guard time grows in line with the command size. Bash 3.2 (macOS) rescans a
whole string for each `${x//y/}` match and walks an array for each `${a[i]}`.
So the guard edits text by word splitting and joining, never indexes a long
word list, and calls no function while one is in `$@`.
Keep new checks to that shape; the `#1557` tests hold the time.

A note body is data (#1538). The guard uses `shfmt` to find each note and cuts
its body out before any check reads the command. The `note_bodies` filter in
`plain-document-write.jq` is the one owner of this decision. A note is a
here-document with a quoted opener, at the top level of the command, read by:

- `cat`, to the terminal or to a `.md`, `.txt` or `.json` file. A literal
  path can be quoted. The guard checks the same destination either way.
- `git commit -F -`
- `gh issue` or `gh pr` with `--body-file -`

The final message of `orca agent send <id>` or `gh pr review --body` (also
`-b`) can also be a double-quoted command substitution containing only
`cat` with a quoted here-document. A shell reader, a second command inside
the substitution or a pipe to a shell keeps the strict check.

The body is data only when every other command in the call is on this closed
list, joined by `;`, a new line, `&&`, `||` or a pipe:

- `cat`, `head`, `tail`, `wc`, `grep`, `ls`, `diff`, `jq`, `echo`, `printf`
  (without `-v`), `true`, `pwd`, `cd`
- `git status`, `add`, `commit`, `log`, `diff`, `show`, `push` (also after
  `-C <dir>`), with a short list of options
- `gh pr` or `gh issue` with `view`, `checks`, `create`, `comment`, `edit`
- `gh pr review`
- `orca agent send`
- `python3 <script>.py`
- `timeout <time>` before any of these

Each word must be taken as written: no expansion, backslash, quote inside a
word, `*`, `?`, `[` or `{`. No listed command may have a redirect, except
`2>&1` and `/dev/null`. Anything else keeps the strict reading of the whole
text, so `bash`, `mv`, `npm`, a loop or a variable beside a note is refused as
before.

The list trusts a `.py` script that takes the note as data.

Beside another command, only a `.md` or `.txt` note file is trusted: a `.json`
file can be the command list of a Git hook tool. A relative note path is refused
when the call contains `cd`.

The branch guard treats the last argument of a standalone
`printf "%s %s\n" "$label" "example"` as text when it is a quoted literal.
It still checks command substitutions and commands after the note.

One loop that only prints each folder's branch passes (#1553):

```bash
ls -d wt/x*; for d in wt/x*; do echo "$d $(git -C $d branch --show-current) $(git -C $d status --porcelain | wc -l)"; done
```

The command may hold only these characters, read in the byte locale: ASCII
letters, digits, space, line feed and `" $ ( ) * . / - ; |`. Plain paths
in listings and loop items may also contain underscores. `shfmt` and the
shells read some other characters differently, such as a backslash, a carriage
return or `#` inside `$( )`. Any other character keeps the strict reading.

The `print-loop` mode of the same filter then holds this closed list:

- At the top level: `ls` with plain words, and `for` loops.
- The loop name is one lowercase letter, `dir`, `repo` or `wt`.
- A loop word is a plain word without `**`.
- The loop body is only `echo` with double-quoted words.
- Inside them: text, `$d`, and `$( )` with one statement: `git -C $d branch
  --show-current` or `git -C $d status --porcelain`, alone or piped to `wc -l`.

The loop can read `$d` without quotes, so the hook also expands each loop word.
A folder name with a space or a leading `-` keeps the strict reading.

A shell reader (`bash <<'EOF'`, `cat <<'EOF' | sh`), an unquoted opener and a
special-file output also keep the conservative checks. The deployment script
links the syntax filter beside the hook. A missing parser or failed proof keeps
the original command. Homebrew installs `shfmt` on both profiles.

For a direct `gh issue create` call, the parser can identify one ordinary
quoted body passed with `--body` or `-b`. The guard omits that body
from its Git command scan. It keeps the full command for shell
substitutions, translated quotes and unrecognized flag layouts.

For one fixed branch, literal Python document, add, and commit sequence, the
guard checks each proven command boundary separately. It still checks the
Python body and commit message. Unknown syntax or a missing checker keeps the
original conservative check.

The guard recognizes one literal comparison between the current branch and a
pull request's head branch. It can stand alone or start an `&&` chain. The
shell parser must prove the first condition's boundary before the branch
scanner omits that comparison. The remaining commands still go through the
guard. If the parser is unavailable or the comparison differs, the existing
decision applies. Separate metadata lookups also work.

A command that only names a branch delete can still be refused when it also
holds a variable, a substitution or a program that may run text. The refusal
says what to do: write the text with the file tool, and read branch names in a
command of their own (#1514).

The guard stays this strict on purpose. A replay of refused calls tried two
looser proofs. The first freed most text-only commands, but real deletes passed
it. The strict allow list that followed freed too few to meet the limit set in
#1514. Neither shipped. Tests pin the common shapes that already pass (a
note, a `grep` search, a loop that reads the current branch) and their
real-delete twins.

For branch checks, the shell parser can set aside the exact current-branch
query inside a quoted print or GitHub CLI argument. A loop can build a
folder from a fixed path and literal names, check it and print the query.
Other substitutions in the same word still count. The parser also
recognizes a literal pattern in a trusted
`rg -n` search piped to `head`, and a standalone `cat` writing a literal
note under a quoted directory variable. A shell reading the note as code,
a substitution in an expanding note, or a parse failure keeps the strict
check. The guard scans the remaining command again before allowing it.

For a quoted document that `cat` writes beside other commands, backticks
around a word can resemble a shell substitution. The branch check keeps
the document when it sees possible destructive flags or ref operations.
For `update-ref` with a literal namespace outside heads and remotes, the
parser can set aside the subcommand alone. A second command, a protected
ref or an input stream still gets the normal check.

The Git-guard suite keeps multiline command samples in fixture files. Hosted CI
also runs the suite as a standalone Bats invocation so its parser and complete
test count are checked independently of the affected-test runner.

### Parsed Git checks (#880)

The guard reads each simple command as words from `shfmt`'s typed tree. Quoted
text stays data: an `echo`, a `jq --arg` value, a commit message or a quoted
heredoc that only names a dangerous command passes. It blocks these Git calls,
each with a fix hint:

| Command | Blocks when | Fix hint |
|---|---|---|
| `git branch`, `git update-ref` | `"$@"` or a plain variable alongside another argument could hide a delete flag | spell out options and put `--` before names |
| `git reset` | `--hard` | ask the user |
| `git clean` | `-f` in any short-flag group, or `--force` | ask the user |
| `git checkout` | a `.` or `./` path (whole tree) | ask the user |
| `git restore` | a `.` path, unless only `--staged` (`-S`) | ask the user |
| `git stash` | no message: bare, `-u`, `push` without `-m`, `save` alone | WIP commit, or `git stash push -u -m "<unique-tag>"` |
| `git stash drop`, `git stash clear` | always: the stash list is shared by every worktree | ask the user |
| `git push` | `--force`, `-f`, or a `+<refspec>` | `--force-with-lease=<branch>:<expected-oid>` |
| `git pull`, `git merge`, `git push` | `git merge-base HEAD origin/<default>` is empty (replaced history) | new branch from the default, cherry-pick |
| `git commit` | `--allow-empty`, except a repo's first commit | read the log, `gh run rerun <run-id> --failed` |
| `git worktree add` | in a repo under `~/apps/tooling`, a path outside `~/apps/tooling/wt/` or `~/orca/workspaces/` | literal path under `wt/` |

The variable check applies to each Git call, even after a branch comparison.
A variable that supplies the folder for `cd` or `git -C` does not turn
a rename or a lowercase delete into a forced operation.
It allows a single branch name (`git branch "$name"`) and read-only queries
such as `git branch --list "$pattern"`. To create a branch from a start point,
use `git branch -- "$name" HEAD`.

How it decides:

1. A text scan runs first, with no new process. It drops quotes, so it sees
   every word the parse sees. Most commands stop here.
2. Only a possible hit pays for the parse (`shfmt` and `jq`, about 20 ms). The
   parsed words decide.
3. Quoted words count as data only in a known inert command: `echo`,
   `printf`, `jq`, `cat`, `gh`, `git` (without a global `-c` or
   `--config-env`, and without a call that runs an argument as a command, listed
   below), `test`, and plain file and text tools
   (`ls`, `grep`, `head`, `diff`, ...). Any other command (`rg --pre`, `awk`, `make`, `npm`,
   a shell, an interpreter, `ssh`), a rewritten command word (`$cmd`), or a
   write to a pipe, device or symlink falls back to the text scan, the old
   conservative check. A failed parse or a missing `shfmt` also falls back.
   The text scan also reads the `git` word after a `=` or `!`, so
   `X='git reset --hard'` and `alias.x='!git ...'` show it.
4. The subcommand is read after every global option, such as `-c name=value`,
   `--config-env`, `--attr-source` or `--exec-path=DIR`. An unknown option may
   take the next word or not, so both readings are checked. An inline alias
   (`-c alias.x=...`) is checked as the command it runs. A quoted or escaped
   option value also reaches the parsed check, because it can hold a separator.
5. The guard follows literal `cd` and `-C` paths from the hook's `cwd`.
   A subshell keeps its own folder. For a branch change, the guard checks
   the named branch or start point in that worktree. A new branch without
   a start point, a file checkout or an unresolved name keeps the current
   tip. Routine fetch, pull, rebase, commit and merge steps can precede a push.
   The guard refuses a push after an orphan checkout, a direct ref write,
   a history filter or replacement, or an unresolved change to Git settings.
   Run `git push` separately from the intended worktree after earlier steps finish.
   When the folder is unknown, the guard skips the ancestry lookup.
   A shallow clone, an unborn `HEAD` or a missing default
   branch also skips it. The default branch is `origin/HEAD`, else
   `origin/main` or `origin/master`. A stale `origin/HEAD` can cause a false
   block; the hint names `git remote set-head origin --auto`.
6. The history and worktree queries run the first real `git` binary, not a
   script wrapper such as dotfiles `bin/git` (about 20 ms less per call).
   `DOTFILES_TOOLING_ROOT` (default `~/apps/tooling`) names the tooling root.

These Git calls run or store an argument as a command, so the whole text gets
the conservative scan too (#1555):

| Call | Argument |
|---|---|
| `rebase`, `difftool` | `-x`, `--exec`, `--extcmd` |
| `submodule foreach`, `bisect run`, `filter-branch`, `send-email` | the command or filter |
| `grep` | `-O`, `--open-files-in-pager=` |
| `for-each-repo` | the subcommand after its options |
| `config` | a Git or shell alias, or a command in `core.editor`, `sequence.editor`, `core.pager` or `core.sshCommand` |
| `fetch`, `pull`, `ls-remote`, `clone` | `--upload-pack` (also `clone -u`, joined or not, and `ls-remote --exec`) |
| `push`, `archive` | `--receive-pack`, `--exec` |
| assignments to `GIT_SEQUENCE_EDITOR`, `GIT_EDITOR`, `GIT_PAGER` or `GIT_SSH_COMMAND` | a command that names `git` or cannot be read, also when exported |

An unreadable word, such as `"$(...)"`, counts as such an argument for `rebase`.
For `difftool`, `grep`, `config` and the transport calls it counts only when the
command text also holds the option it could hide.

A quoted global option value (`-C "a b"`, `-c user.name="a;b"`), an inline alias
(`-c alias.x='branch -D'`) and `for-each-repo` can hide the subcommand from a
word check. Both the Git checks and the branch check also read the command with
these rewritten the way Git reads them. The rewrite only adds refusals. A command
over 8 KB is not rewritten, to stay within the time limit.

For a possible Git alias, the guard reads the alias from the selected
worktree's Git configuration. It checks the value and arguments as text.
It never runs the alias. The guard refuses chains longer than eight aliases
and asks for the full command when `--config-env` supplies an alias.
After a subshell exits, lookups use the parent shell's folder again.

Replaying the hook by hand: set `DOTFILES_NATIVE_GUARD_BYPASS=1`, and run
outside the agent sandbox. In the sandbox, bash here-strings and `mktemp -d`
fail. A fixture script must stop when `mktemp` or `cd` fails; otherwise its
`git init`, `commit` and `update-ref` steps run in your worktree.

`agent-hooks/block-dangerous-git.sh` also blocks the force-delete of a
local branch. A force-delete passes only when every named branch is proven
merged:

1. The branch tip is the head commit of a merged PR (`gh pr list --state merged`).
2. The tip is already an ancestor of the default branch.
3. The whole branch diff is already on the default branch as one commit (same
   stable patch-id), which is the squash-merge case.

Order of proofs: the cheap local ones (ancestor, patch-id) run first; `gh` is
asked only for branches they do not prove. The default branch's last 200 patch
fingerprints are computed once per hook run, however many branches are named.
`gh`'s answer is saved first and then searched, so a long answer (over 64 KB)
still proves a merged PR.

The hook reads the command as words, not as literal text. A `git` call counts
as a force-delete when its subcommand is `branch` and the flags mean delete
without a merge check: `-D`, `-d` with `-f`, `--delete` with `--force`, glued
letters such as `-fd` or `-Dr`, in any order, before or after the branch name.
Global options before the subcommand are understood: `-C <dir>` and
`--git-dir[=]<dir>` move the proof into that repo. `-c`, `--work-tree` and any
other global option block. Only plain delete flags are allowed: a glued extra
letter such as `-Dr` blocks, because `-r` would delete remote-tracking refs.
Git reads any unambiguous prefix of a long option, so `--del` and `--forc` count
as `--delete` and `--force`: any prefix of `delete` (`--d`, `--de`), and 4 letters
or more for `force` (`--fo` and `--for` clash with `--format`). Before matching, the hook drops
quotes and backslashes and strips the path from the `git` word, so `'git'`,
`g''it`, `\git`, `/usr/bin/git`, `git 'branch'` and `-d '-f'` are all seen as a
force-delete; the strict parser then rejects every such form, so they block. An
in-command alias (`git -c alias.b=branch b -D x`, `--config-env`) counts as a
force-delete too and blocks.

Three more commands that destroy a branch are checked with the same proof, in
the repo the command acts on (a branch that does not exist yet has nothing to
lose and passes):

- `git update-ref [-d] refs/heads/<b> [<value>]`: `<b>` must be proven merged.
  Other refs (tags, `refs/stash`, notes) pass. Any `refs/remotes/` ref blocks,
  as does `--stdin`, a command with no `refs/` first word, or a value that is
  not a plain revision.
- `git push . :<b>` (or `:refs/heads/<b>`): `<b>` must be proven merged. Any
  other refspec to `.` (such as `<src>:<b>`) blocks. A push to a remote is not
  looked at.
- `git branch -M <x> <b>` (or `-m` with `-f`): the old tip of `<b>`, the last
  name, must be proven merged.
- For a forced branch move, the first name is the destination. Its old tip
  must be merged or still reachable from another local branch or tag.
  A case-only spelling of the same branch, a symbolic ref and a
  remote-tracking ref do not count as backups. This extra
  proof applies only to moves. If the guard cannot verify the move, create
  a new branch at the desired commit instead.

A command the shell rewrites before git runs (`$'git'`, `$'-D'`, `${x:--D}`,
`$(echo git)`, backticks, or a glob in the path such as `/usr/bin/gi?`) that
also names `branch` or `update-ref` and a delete-like flag counts as a match
and then blocks, because the parser reads only plain words. A rewritten
subcommand (`git $'branch' -D x`, `git $(echo branch) -D x`) with a delete-like
flag after it is a match too. A rewritten word that could expand to a flag
(`${x}`) counts only outside a read-only listing (`--list`, `-l`,
`--show-current`, `--contains`, `--merged`, `--no-merged`, `--points-at`), so
`git branch --list ${x}` passes. A plain `$var` or `$(...)` in an ordinary
`git branch` command is not a match.

The branch scanner can set aside an exact leading comparison of
`$(git branch --show-current)` with a literal branch name, plain or in single
quotes. It also accepts that comparison immediately after a plain `set -e`
line. The shell parser must confirm the complete condition. The scanner still
checks the remaining command and keeps the conservative result for uncertain
forms.

For a literal branch list or containment query, the shell parser can prove
where that invocation ends. The guard reads the other commands separately
from that query. It keeps the conservative result when the parser cannot
prove a boundary.

A repo-scoped `git -C` branch query inside a literal comparison can also
stay separate from later Git commands. The parser can set aside quoted
prose in a direct `echo` call and a quoted value in a direct
`jq -n --arg` call that prints that value. Shell substitutions stay
visible to the guard.

Each branch word must match `^[A-Za-z0-9._/-]+$` and not start with `-`. Braces,
quotes, `$`, globs, `@{}`, `^`, `~` and the like block. The branch must exist as
`refs/heads/<name>` (checked with `git show-ref --verify`). The default branch
is read from `origin/HEAD`; its target must start with `refs/remotes/origin/`,
and it must not have the name of the branch to delete, or the hook blocks. Any
`;`, `&`, `|`, newline or backslash after the flag blocks, so a chained command
never hides a second delete. A command before the flag, or a second flag, also
blocks. `git branch` is matched in any letter case. A trailing `2>&1`,
`2>/dev/null`, or `>/dev/null` is ignored only as its own word. The merged-PR
proof counts only PRs into the default branch (`--base`). `gh` runs under
`gtimeout` or `timeout`: one call gets `DOTFILES_GH_TIMEOUT` (default 10 s) and
all calls together get `DOTFILES_GH_BUDGET` (default 15 s), then the PR proof
fails closed. With neither binary the PR proof is skipped (a perl alarm cannot
stop `gh`). A non-repo folder blocks.

Prose that names the delete passes (#761). Before the checks above, the parser
reads each simple command as words, as in the parsed Git checks (#880). A
quoted argument or a heredoc body is one data word. The hook passes when no
parsed call deletes or overwrites a branch. Examples: a commit message, a
`gh issue create --body` or `--body-file -` heredoc, a `printf` to a note, or a
real `git branch -d x && ls -f`, where the `-f` belongs to `ls`. The parse
falls back to the text check in these cases:

- A command that is not on the #880 inert list, for example `rm`, `make` or a
  shell.
- A runner word, a `$cmd` command word, or a write to a pipe or device.
- A word that the parser cannot read (`$x`, `$'-D'`, `$(...)`, `$"..."`).
- `git config` or `gh alias`, which store text that a later command runs.

Known gaps (the same as before this change; none is newly allowed):
- A real call before a command that is not on the inert list
  (`git branch -d x; rm -rf build`) still uses the text check, so the `-f` of
  `rm` counts and the command blocks.
- A command before the delete (`git checkout main && git branch -D x`) is
  blocked, because a `cd` could change the repo the proof must check. Run the
  delete as its own command.
- Forged default ref: `git update-ref refs/remotes/origin/main <local branch>`
  is blocked (the hook refuses any `refs/remotes/` write), but other ways to
  forge it are not seen: `git symbolic-ref refs/remotes/origin/HEAD
  refs/remotes/origin/<x>`, `git branch -r`, or editing `.git` files directly.
- A shell alias, function or wrapper that runs the command under another name
  never shows the word `git` to the hook.
- Other ways to rewrite a branch are not checked: `git reset` on a checked-out
  branch, `git checkout -B`, `git switch -C`, `git fetch <remote> +<src>:<b>`,
  `git push <path> :<b>` to this repo by path, and `git update-ref --stdin`
  (blocked, but only because it cannot be parsed).
- The shell-rewrite check needs `branch` or `update-ref` and a delete-like flag
  in the same command; a rewritten `push` (for example `$(echo git) push . :b`)
  is not seen.

Tests: `tests/agent-hooks-block-dangerous-git.bats`,
`tests/agent-hooks-block-dangerous-git-merged.bats`.

## block-local-tests (dotfiles hook)

`agent-hooks/block-local-tests.sh` is a `PreToolUse` Bash guard. The dotfiles
Agentfile runs it through `bash-hooks.sh`. Owner decision 2026-11-16: "Lint local, tests on CI". Inside
a dotfiles checkout or worktree it refuses `bats`, `bin/bats-affected`,
`make check`, `make test`, `make test-*` and `make e2e` (also behind `heavy-run`,
`time`, `nice`, `env`, `bash -c`, `cd <checkout> &&` and `make -C <checkout>`). It
exits 2 and tells the agent to run `make lint`, push, and read CI
with [`ci-watch-fail-fast.sh` on the head commit’s CI run](ci-setup.md#tests-run-on-ci-only-owner-decision-2026-11-16).
The watcher reports the first failed job. Use `gh run view <id> --log-failed`
to read its log.

- A checkout is a folder, or a parent of the session folder, that holds both
  `agent-hooks/require-heavy-run.sh` and `bin/dotfiles-doctor`. Other repos are
  not affected.
- Allowed: `make lint*`, `shellcheck`, `bash -n`, `make -n`, `bats --version`,
  and read-only commands such as `rg bats`. Quoted text (a commit message that
  names `make check`) is data.
- It also reads `xargs` (with its flags, including `-I{}`, `--replace`,
  `-R`, `-S` and `--max-chars`), `find ... -exec/-execdir`, `npx`, `bunx`,
  `npm exec`/`npm x` and `pnpm exec`/`pnpm dlx` (also after global flags such
  as `--prefix`), and `eval` as launchers of the command they start. The
  quoted string after `npx -c` or `npm exec -c` is read as a command.
- It is a guardrail against mistakes, not a security boundary. It fails open:
  with no `plutil` or `perl`, malformed input, or a stripped `PATH` it allows
  the command. Known gaps: a command name built at run time (`$(which bats)`)
  and a script piped to a shell (`echo make check | sh`). Known false
  blocks include commands that start
  in a dotfiles checkout and then `cd` elsewhere.
- It applies to Claude Code and Codex, because both run the PreToolUse hooks
  from this Agentfile.
- `DOTFILES_ALLOW_LOCAL_TESTS=1` turns the hook off. It works only when you
  export it before you start Claude or Codex: the hook reads its own
  environment, so an agent that writes the variable inside a command still gets
  blocked. A human's own terminal has no hook, so tests run there as usual.
- CI is not affected: hooks run only inside an agent session, and hosted
  runners start no agent.

Both test hooks use `agent-hooks/test-command.sh`. They recognize quoted and
escaped command names such as `"make"` and `\make`. They check each wrapper
by basename, so `/usr/bin/time`, `arch`, `gtimeout`, `stdbuf`, `taskpolicy`,
`mise exec --` and `direnv exec DIR` can precede the command. They also check
literal commands passed to `eval` or `xargs` and scripts fed directly to a
shell by a here-document. A here-document for `cat` or `bash -n` stays data.
Only the queue hook treats `heavy-run` as an exemption.

Tests: `tests/agent-hooks-block-local-tests.bats`.

## block-tasks-md-edit (dotfiles hook)

`agent-hooks/block-tasks-md-edit.sh` is a `PreToolUse` hook for Claude Code
`Edit`, `Write` and `MultiEdit`. Owner decision 2026-11-29: one repo has one
task source. Parallel sessions that edit a shared `TASKS.md` conflict and lose
work.

- It blocks (exit 2) an edit to a repo's **root** `TASKS.md` when that repo
  declares `github-issues` or `jira` as its task backend. The message gives
  the `gh issue list`, `gh issue create`, claim and close commands.
- The backend comes from the first file that names one, at the repo root:
  `Agentfile.yaml` `task_backend:`, then `.agents/tasks.config.yaml`
  `task_backend:`, then `.tasksmd.json` `backend`. Files that disagree also
  block. The reader is `agent-hooks/task-backend.sh`; `bin/add-task` and
  `make lint-tasks` use the same reader.
- Allowed: every other file, a `TASKS.md` below the repo root (a test
  fixture), and repos that use the file (`tasks-md`, the default, or
  `git-native`). It works in every repo on the machine, not only dotfiles.
- It does not read shell commands. `make lint-tasks` is the backstop in
  dotfiles: it fails when a `TASKS.md` comes back.
- `DOTFILES_ALLOW_TASKS_MD_EDIT=1` turns it off. Export it before Claude Code
  starts.

Tests: `tests/agent-hooks-block-tasks-md-edit.bats`.

## block-guard-limits-edit (dotfiles hook)

`agent-hooks/block-guard-limits-edit.sh` is a `PreToolUse` hook for Claude
Code `Edit`, `Write` and `MultiEdit`, and for `Bash` (through
[`bash-hooks.sh`](#one-bash-hook-bash-hookssh-921)) in every agent that
runs the dotfiles Agentfile hooks. Only the owner approves an
agent-usage-guard limit, with `dotfiles guard-limits set` (dotfiles#905).

- It blocks (exit 2) a tool edit whose file name is `guard-limits.env` or
  `guard-limits.log` in any letter case, or a symlink that points at one.
- It blocks a shell command that names either file and also writes: an
  output redirect to any target but `/dev/null`, `/dev/stdout` or
  `/dev/stderr`, `sed -i`, or a write tool such as `cp`, `mv`, `tee`, `rm`,
  `touch`, `perl`, `python3` or `apply_patch`.
- The message names `dotfiles guard-limits set <KEY> <value>`.
- Allowed: reads (`cat`, `rg`, `jq`, `sed -n`, `stat`) and every
  `dotfiles guard-limits` command, which never names the file.
- A path built from parts is not visible to the hook. The doctor check
  `claude.guard_limits_approved` is the backstop: it warns when the file
  holds a value with no approved log line. See
  [Raising the guard limits](model-configuration.md#raising-the-guard-limits-owner-approval).
- It has no opt-out variable. The owner edits the file in their own shell.

Tests: `tests/agent-hooks-block-guard-limits-edit.bats`.

## require-heavy-run (dotfiles hook)

The heavy-run controller creates private queue records. A wrapped program
receives its caller's file-creation mask, including inside exclusive and
already-held runs. Set the mask explicitly before calling heavy-run when
the program's output must stay private.

`agent-hooks/require-heavy-run.sh` is a `PreToolUse` Bash guard. The dotfiles
Agentfile runs it through `bash-hooks.sh`. It blocks full test suites and builds that do not start
with `heavy-run`: `npm test`, `npm run test*`, `yarn`/`pnpm` test or build
scripts, `vitest`/`jest` with no file argument, `playwright test`, and `bats`
on a folder or wildcard. Bats can run one named file or use `-f` or
`--filter` with named files. It also blocks the other headless-browser entry points:
`e2e*` and `ui*` package scripts, `npm exec`/`pnpm exec`/`yarn playwright test`,
and `make e2e`, `make test-all`, or `make test-force` (`make -n` passes). It checks each part of a `&&`, `||`, `;`, or `|` chain.
Single-file and single-test runs (`npx vitest run one.test.ts`, `bats tests/x.bats`,
`pnpm ui -g login`, `playwright test tests/one.spec.ts`) pass. It also reads
`pnpm --filter <pkg> e2e`, `pnpm dlx`, and `bunx playwright test`.
Rust compilation (`cargo build`, `test`, `check`, `clippy`, `bench`, `run`,
`rustc`, and direct `rustc`) must queue, including filtered Cargo tests.
Unknown Rust tool invocations also refuse. Only the bounded version, help,
metadata, project-location and sysroot inspection forms in the
[caller coverage contract](https://github.com/fyodoriv/dotfiles/blob/293cf8af88f4648020c9c2562d1eb855419a2874/docs/plans/queue-caller-coverage.md) pass unwrapped.
The exact `verify` package script must queue even with a filename argument.
Project gate scripts must queue too: `check.sh` (any mode but `inputs` and
`--help`), `e2e.sh`, and `public-readiness.sh --first-run`, also through
`bash`, `nice`, or `VAR=x` prefixes. `batch-gate.sh` queues itself and passes.
`pytest` (also as `uv run pytest`, `uvx pytest`, or `python -m pytest`) must
queue when it runs in parallel (`-n N` with N above 0) or names no test file
and no `-k` filter. One or more named `.py` files without `-n` pass. Added
after the 2026-11-15 freeze: a gate run under `nice -n 15` outside the queue
beside another heavy job, and the Mac had to be forced off.
Read-only discovery passes unwrapped: `command -v` or `command -V` (also with
`-p`) followed only by literal names and output redirections such as
`>/dev/null 2>&1`, and a lone `bats --version`, `-v`, `--help`, or `-h`.
The guard checks each suite after a probe separately. A native call can
queue the suite if the whole line meets the rules below. A probe with a
command substitution and `command` without a lookup flag get no lookup exemption.
The lookup allowance holds only for a top-level probe whose output feeds
nothing. A probe inside `$(...)`, backticks, `sh -c`, or `eval` text refuses,
and so does any probe when the command has a pipe (`|`, `|&`) or a process
substitution (`<(...)`, `>(...)`), as in `command -v cargo | xargs -I{} {} build`.
One narrow alternative passes: `rg --no-config -- 'term' "$(command -v bats)"`,
optionally with `-n` or `-l` before `--` and an initial `command -v bats &&`.
The term uses only letters, numbers, underscores, dots, or hyphens. Searches
without either safety flag and forms with extra shell syntax still refuse.
The hosted runner-search fixture shows why the original search needs both
flags. A configured ripgrep preprocessor can run a command when it opens
the named file. `--no-config` disables the configured preprocessor and `--`
keeps the search term separate from command options.
Literal quoted Rust executable paths are recognized at a bare command boundary;
inert documentation strings remain ignored. Each hook invocation owns only
its input text and decision. This does not prove queue ownership or cover
commands launched through other channels.

Eligible native Bash calls use the exact retry directly. For example,
`cd app && cargo build` becomes `cd app && heavy-run cargo build`.
Shell keywords, `time`, `exec`, and `command` stay in front.
When a retry needs a new call, the message tells Claude Code agents to
set `run_in_background: true` because a queue wait can exceed the timeout.
The hook prints a suggestion only when it is sure that the suggestion is
correct and safe to echo. It skips the suggestion when:

- the command sets a variable (`FOO=1 npm test`, `env X=1 cargo build`),
  so the message never echoes an environment value;
- the command names `HEAVY_RUN_`, so it never suggests a queue marker;
- the command holds a character that is not printable ASCII, such as a
  terminal escape;
- a heavy part is in quotes, `$(...)`, or `bash -c` text;
- a heavy part shows up more than once;
- the hook itself would still refuse the result;
- `block-local-tests.sh`, installed next to this hook, would refuse it
  (for example, `bats` or `make e2e` in a dotfiles checkout).

For [#1206](https://github.com/fyodoriv/dotfiles/issues/1206), the
[PATH and queue update](#path-hook-output) shares one response. A call
without a recognized host envelope still gets the refusal and any safe
retry on stderr. `HEAVY_RUN_HOOK=off` disables the queue guard alone.
In the Claude Code and isolated Linux Codex controls, the before-tool
observers saw the original command and the executor ran the replacement.
See the [guard matrix and host results](#path-hook-output) for the Linux
checks. Mac Codex execution remains unqualified.

Set `HEAVY_RUN_HOOK=off` to turn it off. Tests:
`tests/agent-hooks-require-heavy-run.bats` and
`tests/agent-hooks-heavy-build-callers.bats`.

The doctor check `resilience.headless_chrome_under_heavy_run` is the safety
net for runs the hook cannot see (a plain `node script.js` that starts
Chrome, or tests that a git hook starts inside `git push`). `bin/headless-chrome-unlocked` counts headless Chrome main
processes with no `heavy-run` parent; the check warns above
`HEADLESS_UNLOCKED_MAX` (default 3). When it warns, it lists each starter:
the command, its pid, the project (the git root of its working directory)
and the git hook (`pre-push`, `pre-commit`, ...) that ran it, if any. Why: the 2026-10-27 checkup found
`chrome-headless-shell` on top of the overload rows. A launcher that starts
Chrome itself must also pass `--use-mock-keychain --password-store=basic`.

The hook strips the prefixes `time`, `timeout`, `env`, `sudo`, `nice`, `nohup`, `caffeinate`,
`command`, and `exec` (with their own flags), reads `if`/`while`/`then`/`do` bodies, `( ... )`
and `{ ...; }` groups, and `$(...)` or backticks inside double quotes. A `-g`, `--grep`, `-t`, or
`--testNamePattern` filter, or a spec path, marks a one-test run; the value of any other flag
(`--output out/res`) does not.

Also read: `npx`/`bunx`/`npm exec`/`pnpm dlx`/`bun x` with flags and version suffixes
(`npx -y playwright@1 test`), program paths (`./node_modules/.bin/playwright test`),
`bun` and `turbo` scripts, `gmake`, the string after `bash -c` or `sh -c`, and a `$(...)` or
backtick sitting inside a word (`make -j$(nproc) e2e`). A string after `bash -c` is read as a
command of its own, so `bash -c "heavy-run make e2e"` passes.

After `exec`, `dlx`, or `x`, the program is read like a plain command (`pnpm exec vitest`,
`bun x vitest`, `pnpm exec turbo run test`). `timeout 600`, `nice -n 5`, `caffeinate -i`, and
shell flags with values (`bash -euo pipefail -c`) may come before `bash -c`.

A second pass reads the `shfmt` syntax tree (#1523). It runs for a command
with `<<`, with a pipe into a shell, or with a part that starts with a
redirection, `-`, `noglob` or `nocorrect`. It only adds refusals. It refuses:

- a command behind a `<<` that is only text, such as a comment or a quoted
  string;
- a command substitution in an unquoted here-document;
- text that a shell reads from stdin: `echo 'cargo test' | sh`,
  `cat <<'EOF' | bash`, `bash <<< 'cargo test'`, or a shell inside a
  redirect target;
- a run behind a leading redirection (`> log make e2e`) or behind the zsh
  words `-`, `noglob` and `nocorrect`. Only this pass skips them, so a
  Markdown bullet in a note is not a command. It gives no retry command.

`sh -n`, `bash script.sh` and `| heavy-run bash` do not count.

Only the text pass decides without `shfmt`, when `shfmt` cannot parse the
command, and for a command longer than 16,384 characters. The second pass also
stops after 100 separate checks (fed shells, and commands with `<<` or a
backslash). Not covered:
`. /dev/stdin <<EOF`, `source <(echo …)`, `bash <(echo …)`,
`eval "$(cat <<EOF …)"`, `… | xargs -0 sh -c`, `… | $SHELL`, `cat file | sh`
and other programs whose output the hook cannot know.

The hook checks `yarn workspace web test` like `yarn test`. See the
[shared wrapper rules](#block-local-tests-dotfiles-hook) for shell input and launchers.
A single spec through `turbo --filter` may still count as a full run. The
hook cannot see a program started inside another script such as `node run.js` or
resolve a command built at runtime.

## kimi-orca-goal-guard (dotfiles hook)

`agent-hooks/kimi-orca-goal-guard.sh` is a `PreToolUse` hook for Kimi Code
(`CreateGoal` and `UpdateGoal`), wired into `~/.kimi-code/config.toml` by
`.chezmoiscripts/run_after_kimi-orca-goal-guard.sh` inside its own
`dotfiles-kimi-orca-goal-guard` block (Orca's `orca-managed-kimi-hooks` block
is left untouched).
A linked `config.toml` stays a link: the script writes to its target. An empty
`hooks = []` line is replaced by the block. Any other inline `hooks` value gives
a warning, the file stays, and the apply goes on.

Inside an Orca chat (`ORCA_STRUCTURED_SESSION=1` or `ORCA_AGENT_SESSION_ID`
is set), Kimi runs as `kimi acp`. When the model calls `CreateGoal` (or
resumes a goal with `UpdateGoal` `active`), Kimi's goal runtime starts
back-to-back `goal_continuation` turns with `origin.kind: "system_trigger"`.
In `kimi acp` (`packages/acp-server/src/session.ts`), `AcpSession.cancel()`
returns without cancelling when no ACP prompt driver owns the turn, and
`AcpSession.driveTurn()` rejects `session/prompt` with `turn.agent_busy`.
Orca's ACP prompt runner retries `turn.agent_busy` every 1–5 s indefinitely
while showing the message as accepted, so every user follow-up is silently
dropped until the goal ends.

- In Orca, the hook exits 2 on `CreateGoal` and on `UpdateGoal` with
  `status: "active"`, telling the model to work in normal turns (which Orca
  can steer) or to point the user to terminal `kimi` for unattended goals.
- `UpdateGoal` with `complete` or `blocked` stays allowed so an active goal
  can still be closed.
- Outside Orca (terminal `kimi`, `kimi -p`, OpenCode), the hook exits 0
  before reading stdin, so goal mode is unchanged.
- Missing `plutil` or malformed JSON fails open (exit 0).
- `local-ai.kimi_orca_goal_guard` in `dotfiles doctor --module local-ai`
  verifies the wiring; `--fix` re-runs the installer. Already-running
  `kimi acp` processes load hooks at startup, so restart the chat's agent
  (or Orca) after installing.

Tests: `tests/kimi-orca-goal-guard.bats`.

## Orca hooks in the shared hook files

The [Orca](https://github.com/stablyai/orca) app adds its own status hooks to
`~/.claude/settings.json` and `~/.codex/hooks.json`. agentbrew owns both files.
Each Orca command names a script in `~/.orca/agent-hooks/` (the Codex command
tries `$ORCA_AGENT_HOOK_ROOT/agent-hooks/` first and names that path as its
fallback), and the check finds Orca hooks by that path. Each Orca entry
counts once, even if its `statusMessage` repeats the script path.
The check fails if a string under `hooks` names that path outside a hook
entry. It ignores paths outside `hooks`, such as those in permission rules.
Orca's command forms differ by event: the
`PostCompact` hook names no `ORCA_AGENT_HOOK_*` variable, so a check on that
name missed it. agentbrew sync keeps hooks it did
not deploy, one hook at a time. A gap remains when the manifest has no hook ID
list: [agentbrew#1586](https://github.com/fyodoriv/agentbrew/issues/1586).

Run `orca-hook-check` to check both files (#926):

- **Ownership**: at most one Orca hook per event. It counts the other hooks too,
  so a before-and-after run around `agentbrew sync` shows that none were lost.
- **Fail open**: it runs each Orca command in a clean environment on every
  event the command is wired to, three times: outside Orca, with Orca quit (no
  endpoint file, a closed port), and after an Orca crash. The `orca-crashed`
  run writes a temporary `endpoint.env` that selects `raw-json-v1` on the
  closed port. The adjacent `endpoint.curl` uses the same dummy token.
  A command that reads
  `$ORCA_AGENT_HOOK_ROOT` (the Codex form) runs twice more, with that root set
  to `~/.orca` (`ORCA_HOOK_CHECK_ROOT` changes it): once with Orca quit
  (`orca-quit-root`) and once after a crash (`orca-crashed-root`, #1043). Each payload carries the
  fields its event sends (`prompt`, `tool_response`, `message`), and
  `SessionStart` is sent as a resumed session (`source: resume`). Each run must
  exit 0, print nothing or `{}`, and finish within `--budget` seconds
  (default 2). The check reads stdout through a pipe, as an agent does: a hook
  that exits but leaves a background child holding stdout open fails at the
  budget. Python 3 starts the hook in a new session. At the deadline the
  check kills that process group, including children that inherited stdout.

Set `CLAUDE_CONFIG_DIR` to check `settings.json` in another directory.
Set `CODEX_HOME` to do the same for `hooks.json`. An empty or unset variable
keeps the default directory. The check skips missing files unless you pass
`--claude FILE` or `--codex FILE`. These flags take precedence and require
the named file to exist.

`--no-probe` checks ownership only. Exit codes: 0 when every check
passes, 1 when one fails, 2 on a usage error.

The probe never reads `orca-runtime.json` and sends no real token. Under heavy
load (load average near 100), the "Orca quit" runs of Orca 1.4.287 took 2–5 s.
Use `--budget 5` to tell a slow Mac apart from a hang.

The [2026-12-12 Orca re-check](https://github.com/fyodoriv/dotfiles/issues/934#issuecomment-7703280499)
used [`e2ef3bf0`](https://github.com/fyodoriv/dotfiles/commit/e2ef3bf05f1c2c93720de97cea0faa9808f36ae9)
plus one unpushed sync commit that changed only `home/gitignore_global`.
Its output omits the crash probe added in [#1013](https://github.com/fyodoriv/dotfiles/pull/1013).

## PATH hook output

Bash rewriter: `agent-hooks/prepend-endpoint-path.sh`. The inventory test
checks each configured command and scans the Agentfile and hook sources
for update fields. The matrix calls the rewriter and four guards directly.
It passes five refused and five allowed strings as data only. Two of the
strings name an explicit tool path that the hook replaces.

Bash rewriter: `agent-hooks/require-heavy-run.sh`. The dispatcher runs
all guards on the original. For an eligible queue update, the PATH
updater returns the final command to the queue guard. It checks that
command against the heavy command rules and the other three guards.
A refusal on either input suppresses the update. Each proposal lasts
only for that hook invocation.

| Form | Result |
| --- | --- |
| Recognized simple commands joined by `&&` or `;` with an exact retry | Queue each heavy part. |
| Optional final `2>&1`, output to a file, or one pipe to head, tail or tee | Keep the ending. |
| Background suite without a fail-fast limit on that suite | Refuse. Suggest a limit when the runner is clear. |
| Assignments, single background separators, escapes, substitutions, groups, ambiguous quotes or other syntax | Refuse a heavy call. |

Both test guards check each job and recognize quoted environment assignments.
Only arguments may contain quoted text in a rewrite. A suite limit belongs
to its own command. The hook never inserts a limit into an automatic update.

Claude Code receives no permission decision. The hook defaults a missing
`run_in_background` to true. Only when it does so, it removes a timeout
below 1,800,000 ms to keep the 30-minute default for queueing and execution.
Explicit background and foreground calls keep their timeouts. A background
task sends a completion notification. Auto mode still skips PATH changes.
Codex receives allow and only the new command. If the wait yields a
session handle, resume that session to get the result.

Separate hook entries have no documented guarantee that both updates
survive. Commands containing `sleep` or `ci-watch-fail-fast.sh` keep the
refusal because Agentbrew can replace the input to adjust a wait.
This conservative check also covers those words in arguments. Tabs and
newlines stay on the printed retry path.

| Host | Version | Case | Observed |
| --- | --- | --- | --- |
| Linux Bats | 43e2007d | Ten inputs including two managed paths | All 40 verdict pairs matched. |
| Claude Code | 2.1.312 | Deny and rewrite one echo | Both hooks saw the original. The host returned the refusal with no execution marker. |
| Codex | 0.167.0 | Deny and rewrite one echo | Both hooks saw the original. The refusal quoted the proposal. No execution marker or command exit appeared. |

The [hosted Linux run](https://github.com/fyodoriv/dotfiles/actions/runs/52358604114/job/161944425733)
used disposable settings and loopback only. Neither host reported a successful
post-tool event. The echo output differs from the quoted command text.

`prepend-endpoint-path.sh` recognizes Codex hook input by its nonempty
`turn_id`. Native Codex `PreToolUse` calls for shell execution use `Bash` and
`tool_input.command`. The hook returns `hookSpecificOutput` with
`hookEventName: PreToolUse`, `permissionDecision: allow`, and an
`updatedInput.command` when it adds PATH or rewrites a managed shim.
Unchanged Codex input gets native allow without an input update. Claude
Code uses its native `updatedInput` response when the envelope includes
the PreToolUse event, permission mode, and a transcript path. The hook
retains Claude's other tool arguments and leaves the approval decision to
Claude. SessionStart writes the managed PATH to the Claude-provided
`CLAUDE_ENV_FILE` for the Mac shell. The write preserves an active
Agentbrew Git guard at the front of PATH. In accept-edits, don't-ask,
and bypass-permissions modes, Bash skips the PATH prefix. Explicit shim
changes and eligible queue updates still apply. Default,
auto, Codex, and legacy PreToolUse replies follow their existing routes.

A shim rewrite changes a path only where the shell starts a program with it.
Heredoc bodies, quoted text, comments, arguments and anything the hook cannot
read stay as written; a `$(...)` program inside double quotes still changes.

The hook preserves explicit `/usr/bin/python3` and `/usr/bin/python3.13`
paths in commands and literal text. Use an explicit path when the
interpreter matters. A bare Python command still uses the managed PATH.
Under endpoint hardening, hook helpers resolve Python from the selected
Apple developer tools and verify its signature. If no matching interpreter
exists, the session hook leaves the prior environment in place. The
`DOTFILES_ALLOW_PUBLISHER_NA_PYTHON=1` exception restores local shim selection.

The response is based on the [Codex hooks protocol](https://learn.chatgpt.com/docs/hooks).
Input detection is scoped to one hook process. One `plutil -convert xml1`
call reads the top-level fields (input with a JSON `null` falls back to one
call per field), and one or two `plutil` calls encode the response. The hook
writes no temporary file (#921).

## heavy-run and Mac freezes

`heavy-run` defaults to 1 slot. Four parallel slots froze the owner's Mac twice
(2026-11-01): suites pass the memory check at start, then grow together. A frozen Mac shows
`force_off` in `/Library/Logs/DiagnosticReports/ResetCounter-*`. With more slots, two limits
apply. One project (a repo and its worktrees) holds at most `heavy_run_project_slots` (3).
While memory pressure is high, the memory guard lets one run go on and stops the rest.
The rest go on when pressure clears.

- Under `warn`, the run with the least known time left goes on. A run without
  history counts as the longest. Ties go to the oldest.
- Under `critical` (or a custom probe), the oldest run goes on.
- Under `warn`, one run with a measured time of 30 seconds or less may start
  beside the one that goes, also past a longer run that waits for memory. At
  most one at a time. Neither of the two pauses the other. An exclusive or
  browser run, a run with no measured time, or a run behind an exclusive waiter
  that holds the queue, waits. Under `critical` no further run starts beside the one that goes, and a
  short run already beside follows the rule above.
- The run that goes on is picked among the runs the real-time rule lets go on.
  So with active runs, no exclusive run in the slot and a real-time allowance of
  1 or more, at least one run is never paused. With an allowance of 0 (the
  default), a real-time app stops them all.
- A paused run names the rule: `(the run with the least time left goes first)`
  under `warn`, else `(older runs go first)`.

### Browser runs (`heavy-run --browser`)

Ten `git push` runs in one repo started browser tests from the pre-push hook
on 2026-12-22 and took the load to 396 on 10 cores (#887). The agent hook
sees only commands an agent types, not tests that start inside `git push`.
`heavy-run --browser <command>` is a normal queued run that also counts toward
`heavy_run_browser_slots` (default 1; env `HEAVY_RUN_BROWSER_SLOTS`): over all
projects, at most that many browser runs go at once.

Put `--browser`, `--exclusive` and `--no-pause` in any order before the
command. Repeating a flag has no effect. For example, `heavy-run --browser
--exclusive make e2e` and `heavy-run --exclusive --browser make e2e` both
run alone by default. The exclusive lock already covers every slot, so
the browser limit adds no wait. Adding `--no-pause` keeps the run exclusive.
After the command name, all arguments go to the command unchanged.

A browser test command counts without the flag, because the agent hook and
people type plain `heavy-run`. These are recognized, also behind `env` or
`timeout N` (without flags). `VAR=x` works only before `heavy-run` or behind
`env`:

- `playwright test`, also through `npx`, `bunx`, or `npm`/`pnpm`/`yarn` `exec`;
- `e2e*` and `ui*` package scripts, and `make e2e`;
- `e2e.sh`, and a `bash -c` or `sh -c` string with `playwright test` or an
  `e2e` package script.

Other names, such as `npm test` or a gate script that starts a browser inside,
need `--browser`. `make e2e` counts also in a repo where it starts no browser;
it then only waits. To let more browser runs go at once, raise
`heavy_run_browser_slots`.

- A browser run that waits only for this limit is skipped, like a project at
  its cap. Later runs that need no browser start while it waits. `--status`
  shows `browser limit: 1/1 browser runs`, and marks running ones `[browser]`.
- Inside a slot (`HEAVY_RUN_HELD` set), a nested `heavy-run` of any kind runs
  at once. It cannot wait for the limit while its parent holds a slot, which
  would deadlock. Start the outer run with `--browser` to count it:
  `heavy-run --browser make e2e` counts once, and the `heavy-run --browser`
  calls inside it add nothing.
- The limit does not change any other limit.

To check that overload comes from outside the queue, run
`skills/tooling-checkup/scripts/machine_metrics.py --hours 24`. The
`load_overload_rows_unheld` line counts load samples over 2 x CPUs that had no
`heavy-run` holder. The load sampler counts owner records with a locked slot
or an exclusive queue lock. A leftover PID after restart cannot count as a run.

A game stream (GeForce NOW 2.0.90) next to heavy runs crashed it 5 times the same day
(WindowServer watchdog panic). By default, `heavy-run` pauses active runs and queues new runs
while a listed app is in front. The list defaults to `GeForceNOW`. Set
`HEAVY_RUN_PAUSE_APPS=""` to disable it. Focus changes take effect within about two seconds.

Set `dotfiles config set heavy_run_realtime_slots 1` to let the oldest run
continue during a hold. The live setting accepts 0–8 and defaults to 0.
`HEAVY_RUN_REALTIME_SLOTS` overrides it for the scheduler that inherited the
variable. The other queue limits still apply. When the real-time slots are
full, `heavy-run --status` shows a reason such as
`real-time app: 1 of 1 real-time slots in use`. A failed app probe still holds
all runs.

Each pause applies to the current job in a slot. If a paused job exits and
another job takes its slot, the same app or memory pressure can pause the
new job. Run `heavy-run --status` to see the reason beside each paused job.

If the caller ignores TERM, INT or HUP, `heavy-run` keeps that signal ignored
while waiting and passes the same setting to the command. For example,
`nohup heavy-run make test` survives a hangup even after the command starts.

When `heavy-run` forwards TERM, INT or HUP to a paused command, it briefly
resumes the process tree so the command can handle the signal. If the command
keeps running and the pause still applies, `heavy-run` stops the tree again.

An idle foreground client holds runs. A background client can still stream, but it releases
the queue when another app is known to be in front. This includes a locked screen when
macOS reports `loginwindow`. Set `HEAVY_RUN_PAUSE_FOCUS=0` to protect background streams
for the entire time the client is open.

The periodic jobs `dotfiles-sync`, `tooling-sync` and `agent-scratch-prune` use the same
list and focus setting through `lib/realtime-hold.sh`. Each job probes `lsappinfo` in its
own launchd session. A job submitted in a logged-in Aqua session could read the front PID
on 2026-12-10. If a job cannot read it, a running listed app holds the job.
A held job prints `skipped: <app> is running` and retries next interval. On 2026-11-15 a `git` process at
about six cores ran beside GeForce NOW and the stream lagged. `DOTFILES_REALTIME_HOLD=0`
turns this skip off; `tooling-sync --force` ignores it. Two differences from
`heavy-run`: if the `pgrep` probe fails, the job runs (heavy-run holds), so a broken probe
never stops syncing; and names are split on commas without trimming, so write
`GeForceNOW,Steam`, not `GeForceNOW, Steam`.

Each controller caches the app check for at most two seconds. A successful
check must return process IDs, or report no matches with no output. A failed,
missing or invalid check holds new runs with `real-time app probe unavailable`.
It also keeps existing real-time pause marks until a valid check reports no
matching app. This applies to the first run, exclusive runs and added parallel
runs. It does not change the configured slot limits.

### Free disk floor

On 2026-12-12 the data volume reached 248 MiB free during a worker sprint, and
worker gates failed with `No space left on device`. So `heavy-run` starts no run
while free disk on the volume of `$HOME` is below `heavy_run_min_free_disk_gb`
(default 15 GB). Unlike the memory checks, the floor holds the first run too: a
full disk fails every run. The ticket shows
`free disk <n> GB below <floor> GB` in `heavy-run --status`, and the run starts
within about a second once space returns.

- `0` turns the floor off. `HEAVY_RUN_MIN_FREE_DISK_GB` wins over the setting.
- With `CI=true` the default is 0: on a hosted runner nothing frees disk while
  a run waits. An explicit setting still applies there.
- Tests set `HEAVY_RUN_DISK_PROBE` (a command that prints free GB). Like the
  free memory check, `HEAVY_RUN_PROBE` alone turns the built-in `df` reading off.

### Load floor

On 2026-12-14 about 22 agent sessions kept the 1-minute load at 45-62 for over
30 minutes, above the cap of 40. One run went, 12 waited, and none started: the
load came from the sessions, not from heavy-run, so waiting did not lower it.
So the load cap holds a run only while `heavy_run_load_floor` runs or more go
(default 2). Below the floor the next run starts whatever the load; the ramp,
memory pressure, free memory, and free disk checks still apply.

- `0` or `1` brings back the old rule: the cap holds every run after the first.
  `HEAVY_RUN_LOAD_FLOOR` wins over the setting.
- When a cap is set and runs go, `heavy-run --status` prints
  `load from heavy-run runs: about <n> cores (<k> running; the cap holds runs from <floor> running)`.
  `<n>` is the CPU use of the running process trees. When it is much smaller
  than the load, waiting will not lower the load.
  Where `ps` is not allowed (some sandboxes), the line says `unknown`.

The load average also counts threads that wait in the kernel. So
`heavy_run_busy_load_rule` (off by default, #1700) can make the cap read the
processor too. On or off, `heavy-run --load-report` shows what it would save in
7 days: the saved seconds are upper bounds, because each start adds load.

### Short runs first and wait reasons

Waiting runs went in arrival order, so a 5-second lint waited behind a
30-minute gate. From 2026-12-20 to 2026-12-24, 82% of runs took 60 seconds or
less, and runs over 5 minutes used 78% of the run time.

- A command is short when its last passed run in the same project took
  `heavy_run_short_seconds` or less (default 60). A new command keeps arrival order.
- Short runs go first, from shortest to longest. Ties keep arrival order.
  Duration sorting stops at an exclusive ticket or a ticket that has waited
  5 times the limit (300 seconds by default). The scheduler can still skip
  an aged ticket when its project or browser has reached its cap.
- While an exclusive ticket waits for running commands, the scheduler takes
  each running command’s last passed time, less the time it has run. The
  estimate excludes both system sleep and queue pauses. Commands started
  by an older version still use wall time until they finish.
  - An end after the exclusive deadline (`heavy_run_exclusive_wait_seconds`):
    the exclusive command holds nobody.
  - 60 seconds or less left: the queue holds, so the exclusive command starts.
  - More time left: a queued command starts if it ends before the running ones.
  - No known end: the queue holds only in the last 120 seconds of the exclusive
    wait. A command has no known end without history, or when it runs 60
    seconds or more over its history.
  - A locked slot with no owner file is a run that is starting or ending, not
    one with no known end. The grant record says what starts there. Without a
    grant record the queue holds until the next look, and `--status` says
    `a run is starting or ending`.
- So new commands can pass an exclusive command until those last 120 seconds.
  Each exclusive command gets that hold once. With a wait limit of 120 seconds
  or less, the hold covers its whole wait.
- An active exclusive command always runs alone.
- `heavy-run --status` shows when a duration is missing, a command does not
  fit, an older waiter disables backfilling, the start is near (`ends soon`) or the
  last part of the wait began (`last 120s of its wait`).
  Slot, project, browser, ramp, load and memory checks still apply.
- The ramp has no pause when the last started command has ended, or when its
  history says 10 seconds or less.
- Only a run that exits 0 counts. A failed or killed run changes nothing.
- While an older `heavy-run` waits in the queue, the arrival order applies.
- `heavy-run` keeps the seconds of each command in
  `~/.local/state/heavy-run/durations.tsv`. The command is stored as an HMAC
  with a random key of this machine (`hmac-key`, mode 600). Without the key
  file, `heavy-run` makes a new key and starts an empty history.
- Set `heavy_run_short_seconds` to `0` to disable both duration sorting
  and starts ahead of an exclusive ticket.

Each start records a best estimate of the run kind. Recognized tools and
tasks map to `build`, `lint` or `tests`. Exclusive runs and `hyperfine` count
as `timing`. Other commands count as `unknown`. The kind field contains no
command, arguments or project name. Wait reasons use seconds.

```text
2026-12-24T17:02:16 waited=95 pid=77480 slot=1 kind=lint why=memory:88,ramp:5 would=0,0,0,0 head=ramp:5 behind=memory.warn:88
```

The reasons are `load`, `slots`, `ramp`, `memory`, `free-memory`, `disk`,
`project-cap`, `browser`, `exclusive`, `realtime` and `other`. A run behind
another run counts the reason that holds that run.

The last two fields split the same seconds by place in the queue (#1726):

- `head=`: the run was held by its own reason.
- `behind=`: the run only stood behind a held run.
- A memory reason names its level: `memory.warn` or `memory.critical`. Linux has
  no level, so it stays `memory`.
- A line without the two fields comes from an older `heavy-run`, or from a run
  that did not wait.
  A wait shorter than half a second for each place has no place field.

`waited=` ends when the run starts. A run that was paused later adds a second
line when it ends, with the seconds it stood stopped:

```text
2026-12-24T17:20:41 paused=522 pid=77480 slot=1
```

The queue goal is that 95 of 100 runs wait 300 seconds or less. To read it,
add both numbers of each run (`waited=` alone is the older reading):

```bash
awk '$2 ~ /^waited=/ { split($2, w, "="); split($3, p, "="); t[NR] = w[2]; open[p[2]] = NR }
  $2 ~ /^paused=/ { split($2, w, "="); split($3, p, "="); if (p[2] in open) t[open[p[2]]] += w[2] }
  END { for (i in t) print t[i] }' ~/.local/state/dotfiles/heavy-run-waits.log |
  sort -n | awk '{ a[NR] = $1 } END { if (NR) print a[int((NR * 95 + 99) / 100)] }'
```

To read the waiting hours for each reason and place for the last N days
(default 7):

```bash
heavy-run --load-report 14
```

The table has the columns `head`, `behind` and `no place` (lines of an older
`heavy-run`). `no reason` is waiting time that no reason covers. The last line
gives the share of waiting seconds that have a place, and a level for memory.

### Idle model unload

On 2026-12-22, 10 runs waited on `memory pressure warn` while one ran and an idle
`llama3.1:8b` held its memory. After `ollama stop`, pressure cleared in 5 seconds
and four runs went together (#1449). So while memory pressure holds or pauses a
run, `heavy-run` unloads idle models. Ollama loads a model again on its next call.

- **Idle:** `heavy-run` reads `GET /api/ps` every 5 seconds. A request moves a
  model's `expires_at`. The model is idle when that value stays the same for 60
  seconds. So an unload comes about a minute after pressure starts to hold a run.
- **Cannot tell:** the model stays. This covers an expiry in the past or one that
  does not parse.
- A request longer than 60 seconds can look idle. Ollama finishes a running
  request before it unloads the model.
- **Pinned:** a model that expires more than a day from now stays (keep-alive
  `Forever` or `9999h`).
- One unload per model in 5 minutes, also when pressure comes and goes.
- **Local only:** nothing happens when `OLLAMA_HOST` names another machine, or
  when `ollama` is not installed.
- `heavy-run` asks the server with `curl` (2-second limit) and never starts it.
  After a failed probe it waits 5 minutes, so a hung server costs the scheduler
  2 seconds in 5 minutes.
- Each unload prints one line and adds `unload model=<name>` to the wait log
  (`~/.local/state/dotfiles/heavy-run-waits.log`). More than 10 an hour for one
  model means a caller keeps loading it: fix the caller.
- `dotfiles config set heavy_run_free_model 0` or `HEAVY_RUN_FREE_MODEL=0` turns it off.

### Hung runs: idle watchdog and time limit

A hung test run can keep the only slot for a long time while agents wait (#741).

- **Idle run.** Its processes used under 1% of one core for
  `heavy_run_idle_seconds` (600) and no new process appeared. `0` turns it off.
- **Report (default).** `heavy-run --status` shows `(idle for 12m)`. The wait
  log gets one `idle` line for each idle period, with the pid, slot, program
  name (no arguments) and project.
  Nothing is stopped: a run that waits for a local server, `ssh` or hosted
  checks looks the same as a hung one.
- **A parent that starts a new short process again and again** never counts as
  idle: `heavy_run_max_seconds` covers it.
- **Stop (opt in).** `heavy_run_idle_action: stop` ends an idle run.
- **Time limit (off).** `heavy_run_max_seconds` stops a run after that much run
  time, for callers that forget `timeout` or `--bail`.
- **How it stops.** The process tree gets `TERM`, then `KILL` 5 seconds later.
  `heavy-run` exits 124 and the slot is free. A process that left the tree
  before the stop, such as `( sleep 60 & )`, stays alive.
- **Where you see why.** `heavy-run: stopping the run: <reason>` on stderr,
  `(stopping: <reason>)` in `heavy-run --status`, and a `stopped` line in the
  wait log.
- **Not counted as idle.** Time while the run is paused (by `heavy-run` or by
  `SIGSTOP` from something else) or the Mac sleeps.
- **Never idle.** A tree with `docker`, `podman`, `bazel`, Gradle, `sccache` or
  `ollama` in it: their work runs outside the tree.
- **One run only.** `HEAVY_RUN_IDLE_SECONDS=0 heavy-run <command>`. Set it on the
  outer run: a nested `heavy-run` does not watch.

### Auto load cap

`heavy_run_max_load: auto` lets heavy-run own the load cap. Goal: run as much
as possible in parallel, but stop before gates fail on wall-clock timeouts.

- **Start:** 8 x cores (80 on a 10-core Mac). The cap stays within 2-16 x cores.
- **Lower 20%:** a run fails (exit not 0, 129, 130 or 143) and the load peaked
  at 75% of the cap or more. At most once a minute, so one overload counts once.
- **Raise 5%:** a run passes while other runs waited on load in the last
  10 minutes. At most once every 5 minutes.
- **Where:** the cap and its reason are in `~/.local/state/heavy-run/load-cap`.
  `heavy-run --status` prints `load cap: <n> auto, load now <l> (<reason>)`.
- **Monitor:** the scheduler appends a line a minute to `monitor.tsv` (time,
  load, busy slots, queued, free memory %, cap). Each run's end goes to
  `runs.tsv` (exit, seconds, load at start and peak, busy slots, cap, project).
  Both files are private (0600) and roll over at 1 MB.

Asymmetric steps (big cut, small rise) follow additive-increase /
multiplicative-decrease (Chiu and Jain 1989). Tests set `HEAVY_RUN_CORES` and
`HEAVY_RUN_LOAD_PROBE`.

One scheduler decides for the whole queue. Every `heavy-run` process tries for the
leader lock `sched.lock`; the holder reads the settings live and writes a grant or a wait
reason per ticket, and the pause marks. So `dotfiles config set heavy_run_slots N` reaches
every waiter within about a second. Waiters from an older `heavy-run` keep their place in
line: new processes hold the gate ticket `queue/0000000000-0`, and the scheduler opens it
for one older waiter at a time when its turn comes. When that ticket disappears, the
scheduler checks the held slots again before granting another ticket. A selected older
exclusive waiter holds later grants while it takes the domain lock. Never kill waiters to
make them pick up new code or settings: their callers get exit 143.

Nested calls check the lock at `HEAVY_RUN_HELD` and match the inherited
`HEAVY_RUN_TOKEN` against the current owner record. The controller sets
a new token for each run before starting the command. If the lock is free
or the token is missing or different, the caller joins the queue. Let
active runs from older versions finish before nesting the new version
inside them. They do not pass a token, so the inner call could wait for
the outer run to release its slot.

If a waiter cannot open `sched.lock` for five consecutive seconds, it
removes its ticket and exits. Each successful open resets the timer.
Check the permissions on the file and its directory. A lock held by
another scheduler is normal and the waiter stays in line.

Each active run has a watcher that sleeps on a private pipe. If the
controller dies, even from SIGKILL, the watcher holds the slot while it
sends TERM and then CONT to the command and its descendants. This lets
paused processes handle TERM even if they changed process groups or no
other scheduler is running. A process that ignores TERM can keep running.
On normal completion the controller dismisses the watcher and returns
the command’s exit status.

On resume, the controller sends CONT to the live command and its current
descendants. It also resumes stopped children that changed parents,
even if the command died. It checks their process IDs and UTC start
times against the list saved for that pause.

Project identity readers accept existing raw project fields and typed
`project_id=sha256:...` fields. Each controller keeps its selected raw project
and normalized identity for that invocation. Running owners, queued tickets
and pending grants use the same normalized key when applying the project cap.
A locked `s<n>` slot stays busy while its owner file is absent at startup
or empty during cleanup. Other slots remain available. The grant counts
toward the project cap until the controller publishes the owner record.
A missing, invalid or duplicate identity in a live ticket, a nonempty owner
record or a legacy slot still holds new grants with
`queue project metadata unavailable` until valid metadata can be read.

Tickets and owners keep the command and working directory on the first
line. `heavy-run --status` shows carriage returns as `\r` and newlines as
`\n`. A line such as `project=x` inside a shell script cannot add a queue
field. The command receives its original arguments and working directory.

Controllers still write `project=` and append `reader=project-id-v1`. The
project name can come from the working directory. Controllers escape its
backslashes before escaping line breaks so a literal `\n` stays distinct
from a newline. Controllers already running older code may count names
with backslashes separately until those runs finish. Owner line three
stays the numeric `start=` used by memory ordering. Tickets keep `kind=v2`.
These records still contain readable commands and paths.

Do not enable opaque writers while strict older controllers can still make
admission decisions or lead the scheduler. A source-file update does not
replace code already loaded in those processes. The reader marker helps a
future rollout guard identify compatibility; it does not itself authorize
that rollout. Existing live records belong to the controller holding their
kernel locks. Never rewrite another controller's live records.

To trace a freeze, start with `dotfiles-load-sampler --report 24`. It counts
kernel stalls (high load with low CPU use) and shows gaps after a forced
power-off. The report omits the process owner column. Older rows in
`~/.local/state/dotfiles/load-samples.tsv` can contain passwords in that
column. Keep raw rows out of transcripts and issues.
