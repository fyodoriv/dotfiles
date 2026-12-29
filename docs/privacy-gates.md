# Privacy and security gates (full text)

This text moved here from `AGENTS.md` so the always-loaded file stays short. `AGENTS.md` keeps a summary and links here.

## Local Git settings during install

The [installer](what-gets-changed.md#first-install-on-a-mac-you-already-use)
imports signing and credential settings into `~/.gitconfig.local` with mode 0600.
Keep that file and the install backup private. The managed Git template still
sets the hooks path when global hooks are enabled.

If apply cannot load `lib/gitconfig-user-migrate.sh`, it stops before
replacing the Git config, even with `--force`. Restore the library and retry.

Migration reads only direct keys in `[user]`. It leaves named subsections
such as `[user "example"]` alone. If Git cannot read or parse the managed
file, repair it before retrying. The Git doctor reports the failed read.

If Git cannot write a new identity to `~/.gitconfig.local`, even a forced
apply stops before replacing `~/.gitconfig`. Check write access and wait
for other Git writers to finish before retrying.

During apply, a conflicting Git identity stays in `~/.gitconfig` until the
migration saves it in `~/.gitconfig.user-backup`. If that write fails,
apply stops. Check that the backup is a private, writable file and retry
`dotfiles apply`. The identity in `~/.gitconfig.local` still wins.

Uninstall checks the CLI checkout, its physical path and the source reported
by `chezmoi source-path`. It recognizes links to the same files. It removes
matching hooks paths from the regular `~/.gitconfig` and clears the template
editor value when deleting the managed editor link.
Check included files such as `~/.gitconfig.local` for separate overrides
before deleting the checkout.

## Privacy & security gates

This repo enforces a strict no-leak contract on its public history at
`github.com/fyodoriv/dotfiles`. **No @company.example email, no organization
identifier outside the configured private-reference gate, no hardcoded secret ever reaches
github.com.** Nothing rewrites history, so every gate runs before a commit
leaves the machine. The full design lives in [`SECURITY.md`](../SECURITY.md). The
short version every contributor needs:

1. **Choose a public-safe `user.email` and set it from this repo:**
   ```
   git config --local user.email "YOUR PUBLIC EMAIL"
   ```
   Replace the placeholder with your chosen email. The `git` doctor check
   verifies it and does not change it for you. Never commit under an
   @company.example identity. `ALLOW_PRIVATE_EMAIL=1` skips the pre-commit
   email check for one commit, but the pre-push gate still blocks that
   commit. No mapping can make a private email safe, because nothing
   rewrites history.
   Pre-commit, pre-push, and the GitHub write guard match private email
   patterns case-insensitively. The Git hooks omit rejected addresses from
   their diagnostics. Pre-push names the affected commits and tags. To fix
   a tagger match, delete the tag and create it again with a public identity.

   Pre-commit checks Git’s effective author and committer, including overrides,
   and the staged `.mailmap`. Public pushes also check earlier mappings in the
   pushed history. This email check reads added lines directly without
   starting the picture reader. Git hooks hide paths containing `@` in diagnostics. The
   GitHub write guard recognizes quoted local parts in public request text.

2. **The pre-commit hook (`git-hooks/pre-commit`) runs the first check** on
   staged files. It blocks hardcoded secret
   patterns (read from the staged copy, in every file except listed fixtures;
   a fixture line needs `# dotfiles-secret-allowlist: <reason>`) and unsafe
   committer email. The **pre-push hook** repeats the secret scan on every
   commit it pushes, so a token that a later commit removed still blocks. It flags configured private identifiers
   for the allowlist check to verify. Follow the repair step in the rejection
   message, stage the corrected files, and retry the commit. The secret scan
   skips a line that the same file already holds in a public commit: HEAD (or
   the newest commit under it that a remote holds) and, during a merge, a
   merge parent on a remote (any remote-tracking ref) (#1435). A commit that
   no remote holds does not count, and the pre-push hook still checks the
   destination remote. A merge also excuses the deletions and `home/` lines
   that a remote-held merge parent brought, in the mass-deletion, protected
   folder and home path checks.
   In the dotfiles repo
   it also blocks a staged line in `home/` that adds a literal
   `/Users/<name>` path. `~/.zshrc` links to `home/zshrc`, so installers
   that append a `PATH` line edit a tracked file. `dotfiles-sync` and the
   `shell.zshrc_no_appends` doctor fix move a pure append to
   `~/.zshrc.local` before anything is committed.

3. **The pre-push hook (`git-hooks/pre-push`) runs the full privacy check** on
   pushes of dotfiles, agentbrew, and every repo in
   `config/public-push-remotes.txt` to github.com. It blocks any commit
   whose author or committer email matches the private-email pattern. It
   also blocks the push when a file changed in the pushed range (read at
   the pushed commit) matches the private-identifier pattern, including in
   binary files. The hook reads each such file with `git cat-file` and matches
   it with `grep -aiE`, as the history scan does, not with `git grep` (#1594).
   A file that cannot be read blocks the push.

   For a file with either UTF-16 byte order mark, the private-reference
   scan checks both raw bytes and decoded text. The decoder replaces
   malformed characters so a broken final byte cannot hide earlier text.
   A stray NUL does not hide a log entry.

   For PNG, JPEG, WebP and GIF files up to 20 MB, the hook checks the
   signature and walks the container to its end. It skips framed image data
   and checks names, comments, application segments, EXIF, XMP, unknown
   blocks and all bytes after the picture. It unpacks PNG zTXt and compressed
   iTXt. A word split across chunks can evade detection. The reader checks
   framing and PNG compression. It does not decode every pixel or read
   text shown in the picture.

   Larger files, other formats and malformed containers keep the full
   byte scan. The hook retains any text already unpacked. Unreadable
   compressed text or a reader failure blocks the push. If Python 3 or
   its standard zlib module is missing, the hook scans the original bytes
   and a copy without NULs. That fallback cannot unpack compressed text.
   Temporary views are shared by object ID within one ref and removed on
   exit. Refusals identify pictures and hide matching paths.
   A reader error reports a fixed reason and the object ID when known.
   The reader skips submodule commit IDs when a push adds or updates
   a submodule. The usual path checks still apply.

   For the pushed commits, the history, marker and secret scans first read
   what all commits with one parent add as one Git stream each (#1596). They
   read commits one by one only when that stream matches, which names the
   commit, and always for a merge. A Git or matcher error, or a stream that
   lacks a commit or a file, blocks the push. The file scan reads all its files
   in one stream first too. NUL ends a line in the file and history scans, and a
   name with control characters is printed quoted. The programs
   that read pushed bytes run in the C locale, so a file that is not UTF-8 does
   not stop the push. The message
   lists file paths only. In that file check and in the secret scan, a line
   that the same file holds on a commit the destination reports is public
   already and does not block (#1435). It also blocks a pushed commit whose added lines,
   file names, or message match; that message lists commit ids only.
   It also blocks a pushed ref whose local or remote name matches, and an
   annotated tag (including a tag of a tag) whose message, name or tagger
   line matches. Those messages give the ref kind and a short id, never the
   matched text. A tagger email gets the same private-email check as a
   commit author (#1149).
   A push sends the stored objects, so the leak hooks read those. They turn
   off replace refs (`GIT_NO_REPLACE_OBJECTS`) and the graft file
   (`GIT_GRAFT_FILE`). Hooks that run after them inherit both settings.
   Shallow clones work as before.
   Each read of content asks Git for the stored text: no text converter, no
   external diff, no `binary` attribute and no output encoding for messages.
   The per-commit scans skip only what the destination itself says it has
   (#1430, #1439). A local ref alone proves nothing. For a known branch,
   the hook excludes the reported branch tip. When the range has a merge
   and this clone has the destination's default tip, it also excludes all
   advertised branch heads available locally. The same heads establish
   trusted merge parents. This avoids rescanning published trains (#1607).
   An unknown default tip leaves only the reported branch tip excluded.
   A new branch uses the advertised heads available locally.
   The hook asks with one `git ls-remote` on the push URL per push
   (5-second limit); a plain push to a known branch asks nothing. With no
   answer nothing extra is skipped, so a new branch is scanned whole: run
   `git fetch` and push again. For a merge commit, the content, history, marker
   and secret scans read only the lines that no parent holds in the same file,
   counting a parent only when the run scans it or a trusted tip reaches it.
   The hook plans each merge once per ref, from one `git diff-tree` per counted
   parent, so files that a merge takes unchanged cost no extra Git call (#1445).
   Whether a trusted tip reaches a parent is one `git rev-list` call for all
   tips together, so a destination with many branches adds no calls (#1584).
   When that call fails, for example on a tip that Git cannot read, the hook
   blocks the push.
   To skip the lines that the destination already holds in a matching file,
   the scan looks that file up on all trusted tips with one
   `git cat-file --batch-check` call, then reads each distinct version with one
   `git cat-file --batch` call (#1586). A failed call blocks the push.
   An advertised head proves that this destination has the commit. It
   gives no evidence of a previous scan. A public mirror has to advertise
   its own heads. When the commit list is empty, the hook still checks the
   entire pushed tree for private references and the reachable author and
   committer emails. It skips a file only when the destination's default
   branch holds it unchanged at the same path, so a second branch name for a
   public commit is not refused for old pictures (#1614). Another branch does
   not count. The whole tree is scanned when this clone lacks the default
   branch, or when the destination's `HEAD` names no branch (a detached
   `HEAD`, or a server that does not say). A listing that the hook cannot read
   to its end blocks the push. This covers both new tags and existing branches that advance
   directly to an advertised merge. The per-commit history, marker
   and secret scans have no commits to check in this case.
   If the remote tip is missing from this clone, the hook uses the same
   checks as for a new branch. If Git cannot list commits, roots, changed paths
   or email addresses, the hook blocks the push. Fetch the remote, check
   the local history and retry.

   So a new private pattern does not report a file that is already public and
   unchanged: a push does not publish it again. To audit a whole repository,
   run this in it. It prints the number of lines that match in the files of
   `HEAD`:

   ```bash
   bash -c 'source ~/apps/tooling/dotfiles/lib/oss-readiness.sh &&
     oss_readiness_load_private_env dotfiles && oss_readiness_check_private_env >&2 &&
     oss_readiness_count_tree_refs HEAD'
   ```

   It reads one commit. It does not read path names, older commits or
   `.oss-readiness-allow`.

   One normalizer, `oss_readiness_remote_key` in `lib/oss-readiness.sh`,
   turns a remote URL into the `host/owner/repo` key that every list is
   matched against. The pre-push and pre-commit hooks, `bin/git` and
   `dotfiles-sync` all call it. It drops the scheme, user and `:port`,
   maps `ssh.github.com` to `github.com`, collapses repeated slashes,
   strips a leading `/`, `.git` and a trailing `/`, and lowercases. So
   `ssh://git@ssh.github.com:443/o/r.git` and `https://github.com//o/r`
   give the same key as `https://github.com/o/r` (#1148). `bin/git`
   blocks an agent push when it cannot load the library.

   Both patterns come from the local-only `oss-readiness.env`,
   which `lib/oss-readiness.sh` parses as data (never `source`). With an
   overlay installed and no pattern loaded, the hook blocks. For the owner's public repos the
   hook fails closed: a missing, empty, unreadable, or outdated pattern file (version below
   `config/oss-readiness-min-version`) blocks the push. The owner's public
   push and GitHub write gates both require private reference and email
   expressions from the selected file. Both expressions must compile.
   Inherited patterns cannot arm the gate. The GitHub write guard also
   blocks public writes if a generic marker or secret scan fails.
   For public `gh api` writes, `--input` accepts a readable regular file
   or `--input -` for standard input. The guard buffers standard input
   so it can scan the request and pass it to GitHub CLI. Typed fields use
   `@path` for readable regular files or `@-` for standard input. The guard
   can also buffer and replay a piped GraphQL query after checking that it
   is read-only.
   Public issue bodies, release notes and gist files use readable regular
   files or `-` for standard input. For agent pull request bodies, the
   wrapper also checks streams passed as `/dev/stdin` or process substitutions.
   The wrapper reads the contents of release assets too. Upload a UTF-8 text
   file of at most 10 MiB, and name each file. For any other asset, such as
   an archive or an image, the wrapper refuses the upload and a person must
   check the file. It also refuses a glob pattern and a file or folder it
   cannot read. The push hook sets no size limit, so 10 MiB is the wrapper's
   own limit.
   `gh project` writes and `gh workflow run` inputs are checked like other
   public writes: every value and operand except numbers, `true`, `false` and
   ids. Flags may stand before the command word.
   A `gh` alias runs only when it names a read-only command. For a write, a
   shell alias (`!...`), quotes, placeholders, or an alias list it cannot
   read, the wrapper says to write the full `gh` command.
   A matcher or generic marker scan error stops the push without printing
   the expression. The staged and pushed secret scanners also stop on matcher
   errors. If a selected pattern file is unreadable or invalid, hooks and
   public GitHub writes stop even when the overlay is absent. A failed GraphQL
   mutation probe blocks a public write. The tracked-file scan fails when Git
   cannot list the files. Fix the
   local file and run `dotfiles doctor --full --module git` before retrying.
   Generic markers
   (home paths, enterprise hosts, `git@` remotes) run on pushed lines and
   messages with no pattern file. The scan reads `.oss-readiness-allow` from
   the destination's current branch tip, or its advertised default branch
   for a new branch. The base commit must be available locally. An unfetched
   tip, a tag update, a relative URL that also names a remote, or a failed
   lookup grants no exemption. Git replacement refs cannot change the
   stored list. Only globs
   under `tests/` without `**` can exempt a fixture. If the base cannot be
   read, the scan skips no paths. The SSH marker treats an escaped dot inside a
   host like a plain dot before applying the same public host list. See `SECURITY.md` § "Private pattern
   file". The hook then runs the overlay's `hooks/pre-push`, then the
   repo's own `.git/hooks/pre-push`; each gets the per-ref payload on stdin.
   A tracked `hooks/pre-push` (or `hooks/pre-commit`, `hooks/commit-msg`)
   came with the clone, so it runs only after
   `git config --local dotfiles.chainTrackedHooks true` in that repo. A clone
   cannot set local config, so a cloned repo cannot run its own code through
   these hooks (#1136).
   The global `commit-msg` hook skips all checks only when the first line
   starts with `Merge`, `Revert`, `fixup!`, `squash!`, `amend!`, `sync:` or `wip`.
   A body line such as `wipe stale cache files` cannot skip validation or
   either hook below.
   The hook sends only the header to commitlint. It
   resolves the rules and formatter from dotfiles so the clone cannot
   supply executable configuration. See [header rules](security-model.md#commit-msg).
   The global `commit-msg` hook also calls the installed overlay's
   `hooks/commit-msg`, then the repo-local hook. Both receive the message-file
   path. Overlay execution uses the same verified plugin and declared
   `capabilities.hooks` boundary. It runs after the first header check and
   attribution cleanup. If the overlay changes the header, commitlint checks
   it again. The enterprise ticket warning uses the post-overlay header.
   An overlay error or an invalid header stops the commit before the repo hook.
   The gates ignore `OSS_READINESS_ENV_FILE`. The committed public list
   always applies. Only Bats fixtures can add entries through
   `DOTFILES_PUBLIC_PUSH_ALLOWLIST` when `BATS_TEST_FILENAME` is set.

   After reviewing the text, a person can run
   `dotfiles leak allow --once [<commit sha>]` in a terminal. The grant
   lives at `~/.local/state/dotfiles/leak-allow-once` even when
   `XDG_STATE_HOME` is set. It lasts 10 minutes and covers one blocked
   push (with a SHA) or one blocked `gh` write (without one).

4. **`bats tests/no-internal-refs.bats`** + **`bats tests/oss-readiness-lib.bats`**
   lock the private-reference scanner and secret patterns in place.
   Adding a configured private identifier to the base repo fails the
   build. A grep error fails the tracked-file check. A GitHub Actions runner
   without a pattern file reports why it skips that check.

5. **Adding tasks from any machine.** Tasks are GitHub issues with the
   label `tasks.md`. Two valid paths: (a) open an issue in the github.com
   web UI with the template field lines — zero setup, works from a phone;
   (b) use `bin/add-task` from a local clone — it builds the field lines
   and runs `gh issue create` with the `tasks.md` and `priority/P<N>`
   labels.

The local `oss-readiness.env` supplies the patterns. The leak gates keep both
patterns in the loading shell and pass them to the matcher through a pipe.
A pattern with a newline fails closed. Chained repo hooks and overlay hooks
no longer inherit either pattern. Each hook that needs a pattern must load it
from the local file itself.

Count matches in a diff from the repo root:

```bash
bash -c '
  set -o pipefail
  source lib/oss-readiness.sh
  oss_readiness_load_private_env dotfiles && oss_readiness_check_private_env &&
    git diff | {
      status=0
      oss_readiness_with_pattern "$OSS_READINESS_INTERNAL_PATTERN" \
        grep -icE -f /dev/fd/3 2>/dev/null || status=$?
      [ "$status" -le 1 ]
    }
'
```
Adding a new identifier to scrub requires updating the local pattern file, running
`bats tests/no-internal-refs.bats`, and either moving matches to the
overlay or generalizing the base repo text.

**Public-safe tasks:** Base-repo task issues are public. Run the leak
check on the text before you open one.
Use generic project tags like `PROJ-123` — not org ticket prefixes — in
base-repo task issues. Org-specific vendor names, ticket keys, and
hostnames belong in the org overlay or in operator-only docs, not in
tracked base-repo queue text. A failure of that gate after merge means
ship-it is incomplete until the gate passes.

## Local Git identity backup

The [split Git identity script](architecture.md#split-git-identity) backs up
`~/.gitconfig.local` to `~/.gitconfig.local.bak` before changing it. The backup
can contain credentials or private URLs. Keep it out of version control.
