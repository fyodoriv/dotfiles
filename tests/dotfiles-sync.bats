#!/usr/bin/env bats
# Tests for dotfiles-sync — auto-commit, push, and pull dotfiles changes.
# Runs via LaunchAgent; exercises git operations in isolated repos.

load test_helper
load log-trim

# These jobs skip while a real-time app runs (lib/realtime-hold.sh); keep
# them running here even when a game is open on this Mac.
export DOTFILES_REALTIME_HOLD=0
# These tests check stats writes, so they turn the stats log back on.
export DOTFILES_STATS_LOG=1

SYNC_CMD="$BATS_TEST_DIRNAME/../bin/dotfiles-sync"

# Opt in to within-file parallelism — overrides the global
# `--no-parallelize-within-files` set in the Makefile. Each test creates
# its own TEST_DIR via mktemp and only writes inside it. dotfiles-sync.bats
# is the longest single file (~92s serial); within-file parallelism cuts
# its wall time to ~12s under 16-job parallelism, eliminating it as the
# suite's bottleneck.
setup_file() {
  unset BATS_NO_PARALLELIZE_WITHIN_FILE
  # Build the template repo once — each test gets a fast cp -r copy
  export FILE_TMPDIR="$BATS_FILE_TMPDIR"
  local tmpl="$FILE_TMPDIR/template"
  mkdir -p "$tmpl"

  # Create a bare remote repo
  git init --bare --quiet "$tmpl/remote.git"

  # Create a working repo with remote
  git init --quiet "$tmpl/dotfiles"
  mkdir -p "$tmpl/dotfiles/bin" "$tmpl/dotfiles/lib"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-sync" "$tmpl/dotfiles/bin/dotfiles-sync"
  chmod +x "$tmpl/dotfiles/bin/dotfiles-sync"
  cp "$BATS_TEST_DIRNAME/../lib/default-branch.sh" "$tmpl/dotfiles/lib/default-branch.sh"
  cp "$BATS_TEST_DIRNAME/../lib/colors.sh" "$tmpl/dotfiles/lib/colors.sh"
  cp "$BATS_TEST_DIRNAME/../lib/stats.sh" "$tmpl/dotfiles/lib/stats.sh"
  cp "$BATS_TEST_DIRNAME/../lib/errors-log.sh" "$tmpl/dotfiles/lib/errors-log.sh"
  cp "$BATS_TEST_DIRNAME/../lib/lock.sh" "$tmpl/dotfiles/lib/lock.sh"
  cp "$BATS_TEST_DIRNAME/../lib/self-reload.sh" "$tmpl/dotfiles/lib/self-reload.sh"
  cp "$BATS_TEST_DIRNAME/../lib/push-error-classify.sh" "$tmpl/dotfiles/lib/push-error-classify.sh"
  cp "$BATS_TEST_DIRNAME/../lib/zshrc-appends.sh" "$tmpl/dotfiles/lib/zshrc-appends.sh"
  cp "$BATS_TEST_DIRNAME/../lib/apply-state.sh" "$tmpl/dotfiles/lib/apply-state.sh"
  cp "$BATS_TEST_DIRNAME/../lib/realtime-hold.sh" "$tmpl/dotfiles/lib/realtime-hold.sh"
  cp "$BATS_TEST_DIRNAME/../lib/agentbrew-locate.sh" "$tmpl/dotfiles/lib/agentbrew-locate.sh"
  cp "$BATS_TEST_DIRNAME/../lib/oss-readiness.sh" "$tmpl/dotfiles/lib/oss-readiness.sh"
  mkdir -p "$tmpl/dotfiles/config"
  printf '# none\n' > "$tmpl/dotfiles/config/public-push-remotes.txt"

  git -C "$tmpl/dotfiles" add -A
  git -C "$tmpl/dotfiles" commit --no-verify -m "chore: initial" --quiet
  git -C "$tmpl/dotfiles" remote add origin "$tmpl/remote.git"
  git -C "$tmpl/dotfiles" push --quiet -u origin "$(git -C "$tmpl/dotfiles" branch --show-current)" 2>/dev/null
  # Set origin/HEAD so dotfiles-sync's branch-gate can resolve the canonical
  # branch. A real `git clone` sets this automatically; init + push does not.
  git -C "$tmpl/dotfiles" remote set-head origin "$(git -C "$tmpl/dotfiles" branch --show-current)" 2>/dev/null || true
}

setup() {
  TEST_DIR="$(mktemp -d)"

  # Fast copy from template (avoids git init + commit per test)
  cp -r "$FILE_TMPDIR/template/remote.git" "$TEST_DIR/remote.git"
  cp -r "$FILE_TMPDIR/template/dotfiles" "$TEST_DIR/dotfiles"

  REMOTE_REPO="$TEST_DIR/remote.git"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  # Fix remote URL to point to this test's copy
  git -C "$TEST_DOTFILES" remote set-url origin "$REMOTE_REPO"

  # Isolate HOME
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  export XDG_STATE_HOME="$HOME/.local/state"
  export XDG_CONFIG_HOME="$HOME/.config"
  unset DOTFILES_PRIVATE_PUSH_ALLOWLIST
  PRIVATE_LIST="$XDG_CONFIG_HOME/oss-readiness/private-push-remotes.txt"
  mkdir -p "$(dirname "$PRIVATE_LIST")"
  printf '%s\n' "${REMOTE_REPO%.git}" > "$PRIVATE_LIST"
  export DOTFILES_LOCK="$TEST_DIR/dotfiles.lock"
  unset DOTFILES_REPOS_DIR DOTFILES_ORCA_WORKSPACES_DIR
  git config --global user.email "test@test.com"
  git config --global user.name "Test"
  export DOTFILES_STATS_FILE="$TEST_DIR/stats.jsonl"
}

teardown() {
  # The unreadable-Orca-root test sets mode 000; restore it so rm can clean up.
  [ -z "${TEST_DIR:-}" ] || chmod 755 "$TEST_DIR/home/orca/workspaces" 2>/dev/null || true
  rm -rf "$TEST_DIR"
}

# ── Script basics ────────────────────────────────────────────────

load spaced_home

@test "sync leaves a spaced deletion unstaged while committing edits" {
  local file="docs/My Notes.md"
  mkdir -p "$TEST_DOTFILES/docs"
  echo keep > "$TEST_DOTFILES/$file"
  git -C "$TEST_DOTFILES" add -- "$file"
  git -C "$TEST_DOTFILES" commit -qm "docs: add notes"
  git -C "$TEST_DOTFILES" push --quiet
  rm "$TEST_DOTFILES/$file"
  echo '# edit' >> "$TEST_DOTFILES/lib/colors.sh"

  run_in_spaced_home "$TEST_DIR" env GIT_CONFIG_GLOBAL="$HOME/.gitconfig" "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  git -C "$TEST_DOTFILES" cat-file -e "HEAD:$file"
  [ "$(git -C "$TEST_DOTFILES" status --porcelain)" = ' D "docs/My Notes.md"' ]
}

@test "sync script exists and is executable" {
  [ -f "$SYNC_CMD" ]
  [ -x "$SYNC_CMD" ]
}

@test "sync uses set -euo pipefail" {
  grep -q 'set -euo pipefail' "$SYNC_CMD"
}

@test "periodic sync bounds the Netdata log even when no apply is needed" {
  local log="$XDG_STATE_HOME/netdata/log/launchd.log"
  mkdir -p "$(dirname "$log")"
  python3 -c 'import sys; open(sys.argv[1], "wb").truncate(55000000)' "$log"
  "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$(wc -c < "$log")" -eq 55000000 ]
  "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$(wc -c < "$log")" -le 50000000 ]
}

@test "sync sources stats.sh" {
  grep -q 'source.*lib/stats.sh' "$SYNC_CMD"
}

# ── No changes ───────────────────────────────────────────────────

@test "sync with no local changes reports no changes" {
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No changes"* ]]
}

@test "sync with no changes still logs run" {
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ -f "$DOTFILES_STATS_FILE" ]
  grep -q '"task":"sync"' "$DOTFILES_STATS_FILE"
}

# ── Auto-commit and push ────────────────────────────────────────

@test "sync commits local changes" {
  echo "new config" > "$TEST_DOTFILES/some.conf"
  git -C "$TEST_DOTFILES" add some.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]

  # Working tree should be clean after sync
  [ -z "$(git -C "$TEST_DOTFILES" status --porcelain)" ]
}

@test "sync commit message matches expected format" {
  echo "config" > "$TEST_DOTFILES/test.conf"
  git -C "$TEST_DOTFILES" add test.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]

  last_msg=$(git -C "$TEST_DOTFILES" log -1 --format='%s')
  [[ "$last_msg" == sync:\ auto-update\ * ]]
}

@test "sync pushes changes to remote" {
  echo "pushed" > "$TEST_DOTFILES/pushed.conf"
  git -C "$TEST_DOTFILES" add pushed.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]

  # Verify remote has the commit
  remote_log=$(git -C "$REMOTE_REPO" log --oneline -1)
  [[ "$remote_log" == *"sync: auto-update"* ]]
}

@test "sync reports push to remote(s)" {
  echo "data" > "$TEST_DOTFILES/data.conf"
  git -C "$TEST_DOTFILES" add data.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Synced and pushed"* ]]
  [[ "$output" == *"1 remote(s)"* ]]
}

# ── Pull remote changes ─────────────────────────────────────────

@test "sync pulls remote changes before committing" {
  # Push a commit from a second clone
  CLONE2="$TEST_DIR/clone2"
  git clone --quiet "$REMOTE_REPO" "$CLONE2"
  echo "remote change" > "$CLONE2/remote.conf"
  git -C "$CLONE2" add remote.conf
  git -C "$CLONE2" commit --no-verify -m "chore: remote update" --quiet
  git -C "$CLONE2" push --quiet

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]

  # The remote file should now exist locally
  [ -f "$TEST_DOTFILES/remote.conf" ]
}

# ── Edge cases ───────────────────────────────────────────────────

@test "sync handles not-a-git-repo gracefully" {
  NOT_GIT="$TEST_DIR/not-a-repo"
  mkdir -p "$NOT_GIT/bin" "$NOT_GIT/lib"
  cp "$SYNC_CMD" "$NOT_GIT/bin/dotfiles-sync"
  chmod +x "$NOT_GIT/bin/dotfiles-sync"
  cp "$BATS_TEST_DIRNAME/../lib/colors.sh" "$NOT_GIT/lib/colors.sh"
  cp "$BATS_TEST_DIRNAME/../lib/stats.sh" "$NOT_GIT/lib/stats.sh"
  cp "$BATS_TEST_DIRNAME/../lib/errors-log.sh" "$NOT_GIT/lib/errors-log.sh"
  cp "$BATS_TEST_DIRNAME/../lib/lock.sh" "$NOT_GIT/lib/lock.sh"
  cp "$BATS_TEST_DIRNAME/../lib/self-reload.sh" "$NOT_GIT/lib/self-reload.sh"
  cp "$BATS_TEST_DIRNAME/../lib/push-error-classify.sh" "$NOT_GIT/lib/push-error-classify.sh"
  cp "$BATS_TEST_DIRNAME/../lib/zshrc-appends.sh" "$NOT_GIT/lib/zshrc-appends.sh"
  cp "$BATS_TEST_DIRNAME/../lib/agentbrew-locate.sh" "$NOT_GIT/lib/agentbrew-locate.sh"
  cp "$BATS_TEST_DIRNAME/../lib/apply-state.sh" "$NOT_GIT/lib/apply-state.sh"
  cp "$BATS_TEST_DIRNAME/../lib/realtime-hold.sh" "$NOT_GIT/lib/realtime-hold.sh"

  run "$NOT_GIT/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Not a git repo"* ]]
}

@test "sync handles no remote gracefully" {
  NO_REMOTE="$TEST_DIR/no-remote"
  mkdir -p "$NO_REMOTE/bin" "$NO_REMOTE/lib"
  cp "$SYNC_CMD" "$NO_REMOTE/bin/dotfiles-sync"
  chmod +x "$NO_REMOTE/bin/dotfiles-sync"
  cp "$BATS_TEST_DIRNAME/../lib/colors.sh" "$NO_REMOTE/lib/colors.sh"
  cp "$BATS_TEST_DIRNAME/../lib/stats.sh" "$NO_REMOTE/lib/stats.sh"
  cp "$BATS_TEST_DIRNAME/../lib/errors-log.sh" "$NO_REMOTE/lib/errors-log.sh"
  cp "$BATS_TEST_DIRNAME/../lib/lock.sh" "$NO_REMOTE/lib/lock.sh"
  cp "$BATS_TEST_DIRNAME/../lib/self-reload.sh" "$NO_REMOTE/lib/self-reload.sh"
  cp "$BATS_TEST_DIRNAME/../lib/push-error-classify.sh" "$NO_REMOTE/lib/push-error-classify.sh"
  cp "$BATS_TEST_DIRNAME/../lib/zshrc-appends.sh" "$NO_REMOTE/lib/zshrc-appends.sh"
  cp "$BATS_TEST_DIRNAME/../lib/agentbrew-locate.sh" "$NO_REMOTE/lib/agentbrew-locate.sh"
  cp "$BATS_TEST_DIRNAME/../lib/apply-state.sh" "$NO_REMOTE/lib/apply-state.sh"
  cp "$BATS_TEST_DIRNAME/../lib/realtime-hold.sh" "$NO_REMOTE/lib/realtime-hold.sh"
  git -C "$NO_REMOTE" init --quiet
  git -C "$NO_REMOTE" add -A
  git -C "$NO_REMOTE" commit --no-verify --allow-empty -m "chore: init" --quiet

  run "$NO_REMOTE/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No remote configured"* ]]
}

@test "sync uses git add -u (only tracked files)" {
  grep -q 'git add -u' "$SYNC_CMD"
}

@test "sync recovers from stuck rebase" {
  grep -q 'rebase --abort' "$SYNC_CMD"
  grep -q 'rebase-merge\|rebase-apply' "$SYNC_CMD"
}

# ── Multiple remotes ─────────────────────────────────────────────

@test "sync pushes to all configured remotes" {
  # Add a second remote
  REMOTE2="$TEST_DIR/remote2.git"
  git init --bare --quiet "$REMOTE2"
  git -C "$TEST_DOTFILES" remote add backup "$REMOTE2"
  printf '%s\n' "${REMOTE2%.git}" >> "$PRIVATE_LIST"

  echo "multi" > "$TEST_DOTFILES/multi.conf"
  git -C "$TEST_DOTFILES" add multi.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 remote(s)"* ]]

  # Both remotes should have the commit
  remote1_log=$(git -C "$REMOTE_REPO" log --oneline -1)
  remote2_log=$(git -C "$REMOTE2" log --oneline -1)
  [[ "$remote1_log" == *"sync: auto-update"* ]]
  [[ "$remote2_log" == *"sync: auto-update"* ]]
}

assert_remote_failure() {
  [ "$status" -ne 0 ]
  [[ "$output" != *"Synced and pushed"* ]]
  [ "$(wc -l < "$DOTFILES_STATS_FILE")" -eq 1 ]
  grep -q '"task":"sync".*"ok":false' "$DOTFILES_STATS_FILE"
}

@test "sync stops before committing when the pull fails" {
  git -C "$TEST_DOTFILES" remote set-url origin "$TEST_DIR/missing.git"
  local before
  before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  echo "pending" > "$TEST_DOTFILES/pending.conf"
  git -C "$TEST_DOTFILES" add pending.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [[ "$output" == *"Pull failed"* ]]
  assert_remote_failure
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$TEST_DOTFILES" diff --cached --name-only)" = pending.conf ]
}

@test "sync keeps the review note when the terminal push fails" {
  write_fake_chezmoi "$TEST_DOTFILES"
  git -C "$TEST_DOTFILES" remote set-url --push origin "$TEST_DIR/missing.git"
  local note="$XDG_STATE_HOME/dotfiles/sync-needs-review"
  mkdir -p "$(dirname "$note")"
  echo "review origin" > "$note"
  printf '%s\n' "${REMOTE_REPO%.git}" > "$TEST_DOTFILES/config/public-push-remotes.txt"

  # Give stdin a terminal so sync tries the public push.
  run python3 -c '
import os, subprocess, sys
master, slave = os.openpty()
sys.exit(subprocess.call(sys.argv[1:], stdin=slave))
' "$TEST_DOTFILES/bin/dotfiles-sync"
  [[ "$output" == *"Push to origin failed"* ]]
  assert_remote_failure
  grep -qx 'review origin' "$note"
}

@test "sync counts only successful pushes when one remote fails" {
  write_fake_chezmoi "$TEST_DOTFILES"
  git -C "$TEST_DOTFILES" remote add backup "$TEST_DIR/missing.git"
  printf '%s\n' "$TEST_DIR/missing" >> "$PRIVATE_LIST"
  echo "pending" > "$TEST_DOTFILES/pending.conf"
  git -C "$TEST_DOTFILES" add pending.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [[ "$output" == *"Push to backup failed"* ]]
  assert_remote_failure
  [[ "$output" == *"pushed to 1 remote(s)"* ]]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" ]
}

# ── Stats logging ────────────────────────────────────────────────

@test "sync logs run to stats file on commit" {
  echo "stats-test" > "$TEST_DOTFILES/stats.conf"
  git -C "$TEST_DOTFILES" add stats.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ -f "$DOTFILES_STATS_FILE" ]
  grep -q '"task":"sync"' "$DOTFILES_STATS_FILE"
}

# ── Deletion protection ──────────────────────────────────────────

@test "sync unstages file deletions instead of committing them" {
  # Create and track a file, then delete it from working tree
  echo "important" > "$TEST_DOTFILES/lib/helper.sh"
  git -C "$TEST_DOTFILES" add lib/helper.sh
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: add helper" --quiet
  git -C "$TEST_DOTFILES" push --quiet 2>/dev/null
  rm "$TEST_DOTFILES/lib/helper.sh"

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Unstaged"* ]]
  [[ "$output" == *"deletion"* ]]

  # The deletion should NOT have been committed
  last_msg=$(git -C "$TEST_DOTFILES" log -1 --format='%s')
  [[ "$last_msg" != sync:\ auto-update* ]]
}

@test "sync commits modifications but skips deletions in same batch" {
  # Track an extra file, then modify one and delete another
  echo "keep" > "$TEST_DOTFILES/lib/keep.sh"
  echo "remove" > "$TEST_DOTFILES/lib/remove.sh"
  git -C "$TEST_DOTFILES" add lib/keep.sh lib/remove.sh
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: add files" --quiet
  git -C "$TEST_DOTFILES" push --quiet 2>/dev/null

  # Modify one, delete the other
  echo "modified" > "$TEST_DOTFILES/lib/keep.sh"
  rm "$TEST_DOTFILES/lib/remove.sh"

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Unstaged"* ]]
  [[ "$output" == *"Synced and pushed"* ]]

  # Modification should be committed, deletion should not
  git -C "$TEST_DOTFILES" show --stat HEAD | grep -q "keep.sh"
  ! git -C "$TEST_DOTFILES" show --stat HEAD | grep -q "remove.sh"
}

@test "sync reports no changes when only deletions are present" {
  echo "doomed" > "$TEST_DOTFILES/lib/doomed.sh"
  git -C "$TEST_DOTFILES" add lib/doomed.sh
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: add doomed" --quiet
  git -C "$TEST_DOTFILES" push --quiet 2>/dev/null
  rm "$TEST_DOTFILES/lib/doomed.sh"

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No changes after excluding deletions"* ]]
}

# ── Sync-protect ─────────────────────────────────────────────────

@test "sync skips files listed in .sync-protect" {
  # Create .sync-protect with a protected file
  cat > "$TEST_DOTFILES/.sync-protect" <<'PROTECT'
# Protected files
protected.conf
PROTECT
  git -C "$TEST_DOTFILES" add .sync-protect
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: add sync-protect" --quiet
  git -C "$TEST_DOTFILES" push --quiet 2>/dev/null

  # Create and track protected file, then modify it
  echo "original" > "$TEST_DOTFILES/protected.conf"
  git -C "$TEST_DOTFILES" add protected.conf
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: add protected" --quiet
  git -C "$TEST_DOTFILES" push --quiet 2>/dev/null
  echo "modified" > "$TEST_DOTFILES/protected.conf"

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped protected file"* ]]
  [[ "$output" == *"protected.conf"* ]]

  # Protected file should NOT have been committed
  last_msg=$(git -C "$TEST_DOTFILES" log -1 --format='%s')
  [[ "$last_msg" != sync:\ auto-update* ]]
}

@test "sync commits unprotected files while skipping protected ones" {
  cat > "$TEST_DOTFILES/.sync-protect" <<'PROTECT'
protected.conf
PROTECT
  echo "original" > "$TEST_DOTFILES/protected.conf"
  echo "original" > "$TEST_DOTFILES/unprotected.conf"
  git -C "$TEST_DOTFILES" add .sync-protect protected.conf unprotected.conf
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: add files" --quiet
  git -C "$TEST_DOTFILES" push --quiet 2>/dev/null

  # Modify both files
  echo "modified" > "$TEST_DOTFILES/protected.conf"
  echo "modified" > "$TEST_DOTFILES/unprotected.conf"

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipped protected file"* ]]
  [[ "$output" == *"Synced and pushed"* ]]

  # Only unprotected file should be in the commit
  local names_output
  names_output=$(git -C "$TEST_DOTFILES" diff --stat HEAD~1 HEAD --name-only)
  [[ "$names_output" == *"unprotected.conf"* ]]
  # Use word boundary: "protected.conf" alone (not part of "unprotected.conf")
  run bash -c "echo '$names_output' | grep -qx 'protected.conf'"
  [ "$status" -ne 0 ]
}

# ── Pipefail resilience ──────────────────────────────────────────

@test "sync survives when WebStorm is not installed" {
  # HOME is isolated (no WebStorm), script should not fail
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
}

# ── WebStorm keymap ──────────────────────────────────────────────

# A committed jetbrains/keymap.xml and a regular WebStorm file with $1.
setup_keymap() {
  mkdir -p "$TEST_DOTFILES/jetbrains"
  echo previous > "$TEST_DOTFILES/jetbrains/keymap.xml"
  git -C "$TEST_DOTFILES" add jetbrains/keymap.xml
  git -C "$TEST_DOTFILES" commit --no-verify -qm "chore: keymap"
  git -C "$TEST_DOTFILES" push -q
  local keymaps="$HOME/Library/Application Support/JetBrains/WebStorm2026.1/keymaps"
  mkdir -p "$keymaps"
  WS_KEYMAP="$keymaps/Mac OS X 10_5_ copy.xml"
  echo "$1" > "$WS_KEYMAP"
}

@test "sync keeps both keymaps when the repo keymap has local edits (#1762)" {
  setup_keymap previous
  echo edited > "$TEST_DOTFILES/jetbrains/keymap.xml"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$TEST_DOTFILES/jetbrains/keymap.xml")" = edited ] || { echo "$output"; return 1; }
  [ "$(cat "$WS_KEYMAP")" = previous ]
  [[ "$output" == *"Keymap has local edits. Both copies were kept."* ]] || { echo "$output"; return 1; }
  # The next run sees a committed edit. The old WebStorm copy must not undo it.
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$TEST_DOTFILES/jetbrains/keymap.xml")" = edited ] || { echo "$output"; return 1; }
  [[ "$output" == *"older version. Both copies were kept."* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"To use the WebStorm copy: cp "* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"To use the repo copy in WebStorm: cp "* ]] || { echo "$output"; return 1; }
}

@test "sync still copies a new WebStorm keymap edit into the repo (#1762)" {
  setup_keymap changed-in-webstorm
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(git -C "$TEST_DOTFILES" show HEAD:jetbrains/keymap.xml)" = changed-in-webstorm ] || { echo "$output"; return 1; }
}

# ── Dry-run mode ─────────────────────────────────────────────────

@test "sync runs chezmoi apply after successful pull" {
  grep -q 'chezmoi apply' "$SYNC_CMD"
}

@test "sync --dry-run with no changes reports no changes" {
  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]
  [[ "$output" == *"No changes"* ]]
}

@test "sync --dry-run with changes shows what would be committed without committing" {
  echo "preview" > "$TEST_DOTFILES/preview.conf"
  git -C "$TEST_DOTFILES" add preview.conf

  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]
  [[ "$output" == *"Would commit"* ]]
  [[ "$output" == *"preview.conf"* ]]
  [[ "$output" == *"Would push to"* ]]

  # Verify nothing was actually committed
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain)" ]
}

@test "sync --dry-run with untracked-only changes reports they are ignored" {
  echo "scratch" > "$TEST_DOTFILES/scratch.conf"

  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]
  [[ "$output" == *"No tracked or staged changes to auto-commit"* ]]
  [[ "$output" == *"Ignoring 1 untracked file(s)"* ]]
  [[ "$output" == *"stage them explicitly to include"* ]]
  [[ "$output" != *"Would commit these"* ]]
}

# ── Performance regression tests ────────────────────────────────────

@test "sync completes in under 5 seconds on clean repo" {
  SECONDS=0
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  elapsed=$SECONDS
  if [ "$elapsed" -ge 5 ] && host_is_saturated; then
    skip "took ${elapsed}s on a saturated host; run this file alone to time it"
  fi
  [ "$elapsed" -lt 5 ]
}

# ── Push error classification ──────────────────────────────────────
# Replaces the legacy "(offline?)" catch-all so the LaunchAgent log is
# actually useful when something goes wrong. Each test sources the helper
# fresh so they stay independent of the main sync script's state.

_load_classifier() {
  # shellcheck disable=SC1090
  source "$BATS_TEST_DIRNAME/../lib/push-error-classify.sh"
}

@test "classifier: empty stderr → 'no stderr captured'" {
  _load_classifier
  run _classify_push_error ""
  [ "$status" -eq 0 ]
  [[ "$output" == *"no stderr captured"* ]]
}

@test "classifier: protected-branch (GH006) message is recognized" {
  _load_classifier
  run _classify_push_error "remote: error: GH006: Protected branch update failed for refs/heads/main."
  [[ "$output" == *"branch protection"* ]]
}

@test "classifier: required-status-check failure is recognized" {
  _load_classifier
  run _classify_push_error "remote: required status check 'Ticket Check' is expected"
  [[ "$output" == *"branch protection"* ]]
}

@test "classifier: non-fast-forward (rejected) is recognized" {
  _load_classifier
  run _classify_push_error " ! [rejected]        feat/chezmoi -> feat/chezmoi (non-fast-forward)"
  [[ "$output" == *"non-fast-forward"* ]]
}

@test "classifier: DNS / offline error is recognized" {
  _load_classifier
  run _classify_push_error "ssh: Could not resolve hostname github.com: nodename nor servname provided"
  [[ "$output" == *"offline or DNS failure"* ]]
}

@test "classifier: auth failure is recognized" {
  _load_classifier
  run _classify_push_error "remote: Permission denied to alice."
  [[ "$output" == *"auth"* ]]
}

@test "classifier: pre-receive hook decline is recognized" {
  _load_classifier
  run _classify_push_error "remote: pre-receive hook declined"
  [[ "$output" == *"pre-receive"* ]]
}

@test "classifier: unknown error returns trimmed first non-blank line" {
  _load_classifier
  run _classify_push_error $'\n\nremote: server caught fire\nremote: more details here'
  [[ "$output" == *"server caught fire"* ]]
}

@test "sync never emits the legacy '(offline?)' fallback" {
  # Guards against regression — this string used to appear for every push
  # error regardless of cause and made the LaunchAgent log misleading.
  ! grep -q '(offline?)' "$SYNC_CMD"
}

# ── Multi-agent branch-gate (auto-sync-pollutes-checked-out-feature-branch) ──

@test "sync skips auto-commit/push on a non-canonical (feature) branch" {
  git -C "$TEST_DOTFILES" checkout -q -b chore/concurrent-agent-work
  local before; before=$(git -C "$TEST_DOTFILES" rev-list --count HEAD)
  # A concurrent session's staged work in the shared tree (would be swept
  # into a sync: auto-update commit on this branch without the gate)
  echo "concurrent work" > "$TEST_DOTFILES/concurrent.conf"
  git -C "$TEST_DOTFILES" add concurrent.conf
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  # No new commit landed on the feature branch
  [ "$before" -eq "$(git -C "$TEST_DOTFILES" rev-list --count HEAD)" ]
  # The work is left for the branch owner (still present, uncommitted)
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain concurrent.conf)" ]
  [[ "$output" == *"Skipping auto-sync"* ]]
}

@test "sync dry-run reports it would skip on a feature branch" {
  git -C "$TEST_DOTFILES" checkout -q -b fix/another-agent
  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would skip auto-sync"* ]]
}

@test "sync still auto-commits on the canonical branch (gate does not over-skip)" {
  # Repo starts on the canonical branch (origin/HEAD set in setup_file).
  local before; before=$(git -C "$TEST_DOTFILES" rev-list --count HEAD)
  echo "trunk work" > "$TEST_DOTFILES/trunk.conf"
  git -C "$TEST_DOTFILES" add trunk.conf
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DOTFILES" rev-list --count HEAD)" -eq "$((before + 1))" ]
  [[ "$(git -C "$TEST_DOTFILES" log --oneline -1)" == *"sync: auto-update"* ]]
}

# ── Fetch only off the default branch (issue #908) ──────────────────
# Without origin/HEAD the gate could not tell a feature branch from the
# default one, so it let every branch through and committed work in progress.

# Like a checkout made with `git init` + `git remote add`.
unset_origin_head() {
  git -C "$TEST_DOTFILES" symbolic-ref --delete refs/remotes/origin/HEAD
}

# A pushed feature branch with one modified tracked file.
setup_feature_branch_edit() {
  git -C "$TEST_DOTFILES" checkout -q -b feat/in-progress
  git -C "$TEST_DOTFILES" push --quiet -u origin feat/in-progress 2>/dev/null
  printf '\n# work in progress\n' >> "$TEST_DOTFILES/lib/colors.sh"
}

@test "sync repairs a stale origin/HEAD without committing the feature branch edit" {
  local canon before
  canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  setup_feature_branch_edit
  git -C "$TEST_DOTFILES" remote set-head origin feat/in-progress
  before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"

  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse feat/in-progress)" = "$before" ]
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain lib/colors.sh)" ]
  [ "$(git -C "$TEST_DOTFILES" symbolic-ref --short refs/remotes/origin/HEAD)" = "origin/$canon" ]
  [[ "$output" == *"Corrected origin/HEAD"*"feat/in-progress"*"$canon"* ]]
}

@test "sync repairs origin/HEAD when the new remote default has not been fetched" {
  git -C "$REMOTE_REPO" branch release/current HEAD
  git -C "$REMOTE_REPO" symbolic-ref HEAD refs/heads/release/current
  printf '\n# pending edit\n' >> "$TEST_DOTFILES/lib/colors.sh"
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$TEST_DOTFILES" symbolic-ref --short refs/remotes/origin/HEAD)" = origin/release/current ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse origin/release/current)" = "$before" ]
}

@test "sync dry-run checks a stale origin/HEAD but leaves it in place" {
  setup_feature_branch_edit
  git -C "$TEST_DOTFILES" remote set-head origin feat/in-progress
  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would skip auto-sync"*"Would fetch only"* ]]
  [ "$(git -C "$TEST_DOTFILES" symbolic-ref --short refs/remotes/origin/HEAD)" = origin/feat/in-progress ]
}

@test "sync keeps a stale origin/HEAD offline without trusting it to commit" {
  setup_feature_branch_edit
  git -C "$TEST_DOTFILES" remote set-head origin feat/in-progress
  git -C "$TEST_DOTFILES" remote set-url origin "$TEST_DIR/gone.git"
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  assert_remote_failure
  [[ "$output" == *"Keeping origin/HEAD at 'feat/in-progress'"* ]]
  [ "$(git -C "$TEST_DOTFILES" symbolic-ref --short refs/remotes/origin/HEAD)" = origin/feat/in-progress ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
}

@test "sync never commits a feature branch's edit when origin/HEAD is unset" {
  local canon; canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  unset_origin_head
  setup_feature_branch_edit
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain lib/colors.sh)" ]
  [[ "$output" == *"Skipping auto-sync"*"not the canonical '$canon'"*"1 uncommitted tracked change(s)"* ]]
  # Record the remote default for offline runs.
  [ "$(git -C "$TEST_DOTFILES" symbolic-ref --short refs/remotes/origin/HEAD)" = "origin/$canon" ]
}

@test "sync still commits on the default branch when origin/HEAD is unset" {
  unset_origin_head
  local before; before=$(git -C "$TEST_DOTFILES" rev-list --count HEAD)
  printf '\n# drift\n' >> "$TEST_DOTFILES/lib/colors.sh"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DOTFILES" rev-list --count HEAD)" -eq "$((before + 1))" ]
  [[ "$(git -C "$TEST_DOTFILES" log --oneline -1)" == *"sync: auto-update"* ]]
}

@test "sync commits nothing and fails when it cannot tell the default branch" {
  unset_origin_head
  git -C "$REMOTE_REPO" symbolic-ref HEAD refs/heads/missing
  setup_feature_branch_edit
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain lib/colors.sh)" ]
  [[ "$output" == *"cannot tell the default branch of 'origin'"*"git remote set-head origin --auto"* ]]
  grep -q '"task":"sync".*"ok":false' "$DOTFILES_STATS_FILE"
}

@test "sync dry-run with origin/HEAD unset fetches and records nothing" {
  local canon; canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  unset_origin_head
  setup_feature_branch_edit
  local remote_before; remote_before="$(git -C "$TEST_DOTFILES" rev-parse "origin/$canon")"
  push_remote_commit >/dev/null
  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would skip auto-sync"*"not the canonical '$canon'"*"Would fetch only"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse "origin/$canon")" = "$remote_before" ]
  run git -C "$TEST_DOTFILES" symbolic-ref --quiet refs/remotes/origin/HEAD
  [ "$status" -ne 0 ]
}

@test "sync fetches on a feature branch and leaves the branch and its edit alone" {
  local canon; canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  setup_feature_branch_edit
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  local remote_head; remote_head="$(push_remote_commit)"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Fetched origin only"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse "origin/$canon")" = "$remote_head" ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain lib/colors.sh)" ]
}

@test "sync reports a failed fetch on a feature branch and commits nothing" {
  setup_feature_branch_edit
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  git -C "$TEST_DOTFILES" remote set-url origin "$TEST_DIR/gone.git"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Fetch failed"*"Nothing was fetched"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain lib/colors.sh)" ]
}

@test "sync skips a default-named branch that tracks another upstream branch" {
  local canon; canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  git -C "$TEST_DOTFILES" push --quiet origin "$canon:other" 2>/dev/null
  git -C "$TEST_DOTFILES" fetch --quiet origin
  git -C "$TEST_DOTFILES" branch --quiet --set-upstream-to=origin/other
  printf '\n# work in progress\n' >> "$TEST_DOTFILES/lib/colors.sh"
  local before; before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping auto-sync"*"'$canon' tracks 'other', not the canonical '$canon'"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$before" ]
  [ -n "$(git -C "$TEST_DOTFILES" status --porcelain lib/colors.sh)" ]
}

# ── Linked worktrees and the applied checkout ───────────────────────

# Add a linked worktree on its own branch that tracks the canonical branch,
# plus a fake chezmoi (write_fake_chezmoi) whose source-path is $1 (default:
# the worktree).
setup_applied_worktree() {
  local canon
  export DOTFILES_ERRORS_LOG=1 DOTFILES_ERRORS_FILE="$TEST_DIR/errors.jsonl"
  canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  APPLIED="$TEST_DIR/applied"
  git -C "$TEST_DOTFILES" worktree add --quiet -b "applied/$canon" "$APPLIED" "origin/$canon"
  git -C "$APPLIED" branch --quiet --set-upstream-to="origin/$canon"
  write_fake_chezmoi "${1:-$APPLIED}"
}

# A fake chezmoi whose source-path is $1 and that records apply calls. Like
# chezmoi v2, the fake rejects apply flags it does not know. Set
# FAKE_CHEZMOI_APPLY_ERROR to make apply fail, and FAKE_CHEZMOI_STATUS to the
# lines `chezmoi status` prints (default: none, no drift).
write_fake_chezmoi() {
  local source_dir="$1"
  mkdir -p "$TEST_DIR/fakebin"
  cat > "$TEST_DIR/fakebin/chezmoi" <<FAKE
#!/bin/bash
case "\$1" in
  source-path) printf '%s\n' "$source_dir" ;;
  status) [ -z "\${FAKE_CHEZMOI_STATUS:-}" ] || printf '%s\n' "\$FAKE_CHEZMOI_STATUS" ;;
  apply)
    args="\$*"
    shift
    while [ \$# -gt 0 ]; do
      case "\$1" in
        --source) shift ;;
        --force|--no-tty|--verbose|--dry-run) ;;
        -*) echo "chezmoi: unknown flag: \$1" >&2; exit 1 ;;
      esac
      shift
    done
    if [ -n "\${FAKE_CHEZMOI_APPLY_ERROR:-}" ]; then
      echo "chezmoi: \$FAKE_CHEZMOI_APPLY_ERROR" >&2
      exit 1
    fi
    printf '%s\n' "\$args" >> "$TEST_DIR/chezmoi-apply.log"
    ;;
esac
FAKE
  chmod +x "$TEST_DIR/fakebin/chezmoi"
  export PATH="$TEST_DIR/fakebin:$PATH"
}

# Push one commit to the remote from a second clone; print the new remote HEAD.
push_remote_commit() {
  local clone="$TEST_DIR/clone2"
  git clone --quiet "$REMOTE_REPO" "$clone"
  echo "remote change" > "$clone/remote.conf"
  git -C "$clone" add remote.conf
  git -C "$clone" commit --no-verify -m "chore: remote update" --quiet
  git -C "$clone" push --quiet
  git -C "$REMOTE_REPO" rev-parse HEAD
}

@test "sync runs in a linked worktree (.git is a file)" {
  git -C "$TEST_DOTFILES" worktree add --quiet -b chore/worktree-agent "$TEST_DIR/wt"
  [ -f "$TEST_DIR/wt/.git" ]
  run "$TEST_DIR/wt/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Not a git repo"* ]]
  [[ "$output" == *"Skipping auto-sync"* ]]
}

# An Orca worktree that holds the canonical branch passes the branch gate, so
# only the Orca guard keeps its edits out of a `sync: auto-update` commit.
# $1 overrides the worktree path (default: under the default Orca root).
setup_orca_worktree() {
  local canon
  canon="$(git -C "$TEST_DOTFILES" branch --show-current)"
  git -C "$TEST_DOTFILES" checkout --quiet -b chore/live-elsewhere
  ORCA_WT="${1:-$HOME/orca/workspaces/dotfiles/orca-1}"
  mkdir -p "$(dirname "$ORCA_WT")"
  git -C "$TEST_DOTFILES" worktree add --quiet "$ORCA_WT" "$canon"
  printf '\n# agent edit in progress\n' >> "$ORCA_WT/lib/colors.sh"
}

@test "sync never commits in an Orca worktree, even on the canonical branch" {
  setup_orca_worktree
  local head_before; head_before="$(git -C "$ORCA_WT" rev-parse HEAD)"
  run "$ORCA_WT/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping auto-sync"*"is an Orca worktree"* ]]
  [ "$(git -C "$ORCA_WT" rev-parse HEAD)" = "$head_before" ]
  [ -n "$(git -C "$ORCA_WT" status --porcelain)" ]
}

@test "sync still runs in the live checkout when the Orca root cannot be entered" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores chmod 000"
  mkdir -p "$HOME/orca/workspaces"
  chmod 000 "$HOME/orca/workspaces"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  chmod 755 "$HOME/orca/workspaces"
  [ "$status" -eq 0 ]
  [[ "$output" == *"No changes"* ]]
}

@test "sync --dry-run reports an Orca worktree as skipped" {
  setup_orca_worktree
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] Would skip auto-sync"*"is an Orca worktree"* ]]
  [[ "$output" != *"Would commit"* ]]
}

# The guard matches the Orca root as a path prefix plus "/", so a sibling
# folder whose name only starts with the root's name is not an Orca worktree.
@test "sync --dry-run does not skip a sibling of the Orca root" {
  # The guard runs only when the root exists; without it this passes vacuously.
  mkdir -p "$HOME/orca/workspaces"
  setup_orca_worktree "$HOME/orca/workspaces-old/dotfiles"
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *"Orca worktree"* ]]
  [[ "$output" == *"[dry-run] Would commit"* ]]
}

# The guard compares physical paths, so a root reached through a symlink still
# matches a worktree whose cwd resolves to the real folder.
@test "sync --dry-run skips a worktree when the Orca root is a symlink" {
  mkdir -p "$TEST_DIR/real-root"
  ln -s "$TEST_DIR/real-root" "$TEST_DIR/link-root"
  export DOTFILES_ORCA_WORKSPACES_DIR="$TEST_DIR/link-root"
  setup_orca_worktree "$TEST_DIR/real-root/dotfiles/w1"
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] Would skip auto-sync"*"is an Orca worktree"* ]]
  [[ "$output" != *"Would commit"* ]]
}

@test "sync --dry-run skips a worktree under DOTFILES_ORCA_WORKSPACES_DIR" {
  export DOTFILES_ORCA_WORKSPACES_DIR="$TEST_DIR/orca-root"
  setup_orca_worktree "$DOTFILES_ORCA_WORKSPACES_DIR/dotfiles/w1"
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] Would skip auto-sync"*"is an Orca worktree"* ]]
  [[ "$output" != *"Would commit"* ]]
}

# On a case-insensitive file system (macOS APFS) the bash builtin `pwd -P`
# keeps the typed letter case, so the guard must compare the real case (#1046).
@test "sync --dry-run skips an Orca worktree reached through a path in another case" {
  setup_orca_worktree
  local upper; upper="$(printf '%s' "$ORCA_WT" | tr '[:lower:]' '[:upper:]')"
  [ -d "$upper" ] || skip "file system is case-sensitive"
  run "$upper/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] Would skip auto-sync"*"is an Orca worktree"* ]]
  [[ "$output" != *"Would commit"* ]]
}

@test "sync --dry-run skips a worktree when DOTFILES_ORCA_WORKSPACES_DIR is in another case" {
  setup_orca_worktree "$TEST_DIR/orca-root/dotfiles/w1"
  export DOTFILES_ORCA_WORKSPACES_DIR="$TEST_DIR/ORCA-ROOT"
  [ -d "$DOTFILES_ORCA_WORKSPACES_DIR" ] || skip "file system is case-sensitive"
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] Would skip auto-sync"*"is an Orca worktree"* ]]
  [[ "$output" != *"Would commit"* ]]
}

# With no Orca root on disk there is nothing to guard, so the run goes on.
@test "sync --dry-run passes through when the Orca root does not exist" {
  [ ! -e "$HOME/orca/workspaces" ]
  setup_orca_worktree "$TEST_DIR/plain-wt/dotfiles"
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *"Would skip"* ]]
  [[ "$output" == *"[dry-run] Would commit"* ]]
}

# The override replaces the default root; it does not add a second one.
@test "sync --dry-run does not skip the default root when the override points elsewhere" {
  export DOTFILES_ORCA_WORKSPACES_DIR="$TEST_DIR/orca-root"
  # The guard runs only when the root exists; without it this passes vacuously.
  mkdir -p "$DOTFILES_ORCA_WORKSPACES_DIR"
  setup_orca_worktree
  run "$ORCA_WT/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *"Would skip"* ]]
  [[ "$output" == *"[dry-run] Would commit"* ]]
}

@test "sync fast-forwards the applied checkout and re-applies chezmoi" {
  setup_applied_worktree
  local remote_head; remote_head="$(push_remote_commit)"
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Applied checkout at"*"chezmoi re-applied"* ]]
  [[ "$output" != *"chezmoi apply failed"* ]]
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$remote_head" ]
  grep -q -- "--source $APPLIED" "$TEST_DIR/chezmoi-apply.log"
  # Nothing was committed or pushed from the applied checkout
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$remote_head" ]
  grep -q '"task":"sync"' "$DOTFILES_STATS_FILE"
}

@test "sync reports chezmoi's error when the applied re-apply fails" {
  setup_applied_worktree
  push_remote_commit >/dev/null
  FAKE_CHEZMOI_APPLY_ERROR="could not open a new TTY" run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [[ "$output" == *"chezmoi apply failed: chezmoi: could not open a new TTY"* ]]
  [[ "$output" != *"chezmoi re-applied"* ]]
  [[ "$output" != *"skipped chezmoi apply"* ]]
  [ "$(wc -l < "$DOTFILES_STATS_FILE")" -eq 1 ]
  grep -q '"ok":false' "$DOTFILES_STATS_FILE"
  [ ! -e "$DOTFILES_LOCK" ]
}

@test "a successful sync re-apply records the source for dotfiles apply --if-changed" {
  setup_applied_worktree
  push_remote_commit >/dev/null
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  grep -q "^head $(git -C "$APPLIED" rev-parse HEAD)$" "$HOME/.local/state/dotfiles/last-apply"
}

@test "a failed sync re-apply removes the apply record" {
  setup_applied_worktree
  push_remote_commit >/dev/null
  mkdir -p "$HOME/.local/state/dotfiles"
  echo "head stale" > "$HOME/.local/state/dotfiles/last-apply"
  FAKE_CHEZMOI_APPLY_ERROR="could not open a new TTY" run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.local/state/dotfiles/last-apply" ]
}

@test "canonical sync stops before commit and push when chezmoi apply fails" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  local head_before; head_before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  echo "keep local change" > "$TEST_DOTFILES/pending.conf"
  git -C "$TEST_DOTFILES" add pending.conf

  FAKE_CHEZMOI_APPLY_ERROR="synthetic apply failure" run "$TEST_DOTFILES/bin/dotfiles-sync"

  [ "$status" -eq 1 ]
  [[ "$output" == *"chezmoi apply failed: chezmoi: synthetic apply failure"* ]]
  [[ "$output" != *"No changes"* ]]
  [[ "$output" != *"Synced and pushed"* ]]
  [[ "$output" != *"skipped chezmoi apply"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$head_before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$head_before" ]
  [ "$(git -C "$TEST_DOTFILES" diff --cached --name-only)" = "pending.conf" ]
  [ "$(wc -l < "$DOTFILES_STATS_FILE")" -eq 1 ]
  grep -q '"ok":false' "$DOTFILES_STATS_FILE"
  [ ! -e "$HOME/.local/state/dotfiles/last-apply" ]
  [ ! -e "$DOTFILES_LOCK" ]
}

# ── Unresolved tree (issue #1100) ────────────────────────────────

# Commit shared.conf, push it, and push a remote edit of it from a clone.
push_conflicting_remote_edit() {
  echo "base" > "$TEST_DOTFILES/shared.conf"
  git -C "$TEST_DOTFILES" add shared.conf
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: base" --quiet
  git -C "$TEST_DOTFILES" push --quiet origin HEAD 2>/dev/null
  git clone --quiet "$REMOTE_REPO" "$TEST_DIR/clone2"
  echo "REMOTE" > "$TEST_DIR/clone2/shared.conf"
  git -C "$TEST_DIR/clone2" commit --no-verify -am "chore: remote edit" --quiet
  git -C "$TEST_DIR/clone2" push --quiet
}

@test "sync never applies, commits or pushes conflict markers after an autostash conflict" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  push_conflicting_remote_edit
  echo "LOCAL" > "$TEST_DOTFILES/shared.conf"
  local remote_head; remote_head="$(git -C "$REMOTE_REPO" rev-parse HEAD)"

  run "$TEST_DOTFILES/bin/dotfiles-sync"

  [ "$status" -eq 1 ]
  [[ "$output" == *"unmerged paths (shared.conf)"* ]]
  [[ "$output" != *"Synced and pushed"* ]]
  # The rebase moved HEAD to the remote commit; no sync commit on top of it.
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$remote_head" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$remote_head" ]
  [[ "$(git -C "$TEST_DOTFILES" show HEAD:shared.conf)" != *"<<<<<<<"* ]]
  [[ "$(git -C "$REMOTE_REPO" show HEAD:shared.conf)" != *"<<<<<<<"* ]]
  # The conflict and the autostash stay for a person.
  [ -n "$(git -C "$TEST_DOTFILES" ls-files -u)" ]
  git -C "$TEST_DOTFILES" stash list | grep -q autostash
  [ ! -e "$TEST_DIR/chezmoi-apply.log" ]
  grep -q '"ok":false' "$DOTFILES_STATS_FILE"
  [ ! -e "$DOTFILES_LOCK" ]
}

@test "sync stops on a conflicted merge before pulling, committing or pushing" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  push_conflicting_remote_edit
  local canonical; canonical="$(git -C "$TEST_DOTFILES" branch --show-current)"
  git -C "$TEST_DOTFILES" checkout --quiet -b side
  echo "SIDE" > "$TEST_DOTFILES/shared.conf"
  git -C "$TEST_DOTFILES" commit --no-verify -am "chore: side" --quiet
  git -C "$TEST_DOTFILES" checkout --quiet "$canonical"
  echo "MAIN" > "$TEST_DOTFILES/shared.conf"
  git -C "$TEST_DOTFILES" commit --no-verify -am "chore: main" --quiet
  git -C "$TEST_DOTFILES" merge --no-edit side >/dev/null 2>&1 || true
  [ -n "$(git -C "$TEST_DOTFILES" ls-files -u)" ]
  local head_before remote_before
  head_before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  remote_before="$(git -C "$REMOTE_REPO" rev-parse HEAD)"

  run "$TEST_DOTFILES/bin/dotfiles-sync"

  [ "$status" -eq 1 ]
  [[ "$output" == *"unmerged paths (shared.conf)"* ]]
  [[ "$output" != *"Pulling remote changes"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$head_before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$remote_before" ]
  [ -e "$TEST_DOTFILES/.git/MERGE_HEAD" ]
  [ ! -e "$TEST_DIR/chezmoi-apply.log" ]
}

@test "sync stops on an unfinished merge with no conflicts" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  local canonical; canonical="$(git -C "$TEST_DOTFILES" branch --show-current)"
  git -C "$TEST_DOTFILES" checkout --quiet -b side
  echo "side" > "$TEST_DOTFILES/side.conf"
  git -C "$TEST_DOTFILES" add side.conf
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: side" --quiet
  git -C "$TEST_DOTFILES" checkout --quiet "$canonical"
  echo "main" > "$TEST_DOTFILES/main.conf"
  git -C "$TEST_DOTFILES" add main.conf
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: main" --quiet
  git -C "$TEST_DOTFILES" merge --no-commit --no-ff side >/dev/null 2>&1
  local head_before; head_before="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"

  run "$TEST_DOTFILES/bin/dotfiles-sync"

  [ "$status" -eq 1 ]
  [[ "$output" == *"unfinished git operation (MERGE_HEAD)"* ]]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" = "$head_before" ]
  [ -e "$TEST_DOTFILES/.git/MERGE_HEAD" ]
}

@test "sync --dry-run reports it would stop on unmerged paths" {
  echo "base" > "$TEST_DOTFILES/shared.conf"
  git -C "$TEST_DOTFILES" add shared.conf
  git -C "$TEST_DOTFILES" commit --no-verify -m "chore: base" --quiet
  echo "LOCAL" > "$TEST_DOTFILES/shared.conf"
  git -C "$TEST_DOTFILES" stash push --quiet
  echo "OTHER" > "$TEST_DOTFILES/shared.conf"
  git -C "$TEST_DOTFILES" commit --no-verify -am "chore: other" --quiet
  git -C "$TEST_DOTFILES" stash pop >/dev/null 2>&1 || true
  [ -n "$(git -C "$TEST_DOTFILES" ls-files -u)" ]

  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run

  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] Would stop"*"unmerged paths (shared.conf)"* ]]
}

@test "sync with no new commits skips chezmoi apply after a recorded apply" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 1 ]
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipped chezmoi apply"* ]]
  [[ "$output" == *"No changes"* ]]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 1 ]
}

@test "sync applies when the pull brings new commits" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  "$TEST_DOTFILES/bin/dotfiles-sync"
  push_remote_commit >/dev/null
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" != *"skipped chezmoi apply"* ]]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 2 ]
}

@test "sync applies when chezmoi status shows drift, and names it" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  "$TEST_DOTFILES/bin/dotfiles-sync"
  FAKE_CHEZMOI_STATUS="MM .gitconfig" run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Drift since the last apply"*".gitconfig"* ]]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 2 ]
}

@test "sync applies again after a failed apply with no new commits" {
  write_fake_chezmoi "$TEST_DIR/elsewhere"
  FAKE_CHEZMOI_APPLY_ERROR="could not open a new TTY" run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [[ "$output" == *"chezmoi apply failed"* ]]
  [[ "$output" != *"No changes"* ]]
  run "$TEST_DOTFILES/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 1 ]
}

@test "applied checkout with no new commits skips chezmoi apply after a recorded apply" {
  setup_applied_worktree
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"chezmoi re-applied"* ]]
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Applied checkout at"*"skipped chezmoi apply"* ]]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 1 ]
  # A fast-forward still re-applies.
  push_remote_commit >/dev/null
  run "$APPLIED/bin/dotfiles-sync"
  [[ "$output" == *"chezmoi re-applied"* ]]
  [ "$(wc -l < "$TEST_DIR/chezmoi-apply.log")" -eq 2 ]
}

@test "sync --dry-run preserves the live log byte for byte" {
  local log="$HOME/.local/share/dotfiles/logs/dotfiles-sync.log"
  mkdir -p "$(dirname "$log")"
  seq 1 600 > "$log"
  cp "$log" "$TEST_DIR/log.before"

  run "$TEST_DOTFILES/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  cmp "$TEST_DIR/log.before" "$log"
}

@test "sync output reaches the log after trimming" {
  git -C "$TEST_DOTFILES" worktree add --quiet -b chore/log-agent "$TEST_DIR/wt"
  check_log_trim dotfiles-sync "Skipping auto-sync" "$TEST_DIR/wt/bin/dotfiles-sync"
}

@test "sync leaves a dirty applied checkout untouched" {
  setup_applied_worktree
  local before; before="$(git -C "$APPLIED" rev-parse HEAD)"
  local remote_head; remote_head="$(push_remote_commit)"
  printf '\n# stray edit\n' >> "$APPLIED/lib/colors.sh"
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"uncommitted changes"* ]]
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$remote_head" ]
  [ -n "$(git -C "$APPLIED" status --porcelain lib/colors.sh)" ]
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
}

@test "sync refuses to apply unpublished commits ahead of upstream" {
  setup_applied_worktree
  local remote_head before
  remote_head="$(git -C "$REMOTE_REPO" rev-parse HEAD)"
  echo "local only" > "$APPLIED/local.conf"
  git -C "$APPLIED" add local.conf
  git -C "$APPLIED" commit --quiet -m "chore: local only"
  before="$(git -C "$APPLIED" rev-parse HEAD)"
  run "$APPLIED/bin/dotfiles-sync"
  echo "$output"
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
  [ "$status" -ne 0 ]
  [[ "$output" == *"Local commits found. Review them before syncing."* ]]
  grep -q '"source":"sync","code":"local_commits"' "$DOTFILES_ERRORS_FILE"
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$remote_head" ]
  grep -q '"task":"sync".*"ok":false' "$DOTFILES_STATS_FILE"
}

@test "sync reports a failed source lookup even when fetch succeeds" {
  setup_applied_worktree
  local before
  before="$(git -C "$APPLIED" rev-parse HEAD)"
  push_remote_commit >/dev/null
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/fakebin/chezmoi"
  run "$APPLIED/bin/dotfiles-sync"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Cannot identify the applied checkout"*"chezmoi source-path"*"dotfiles sync"* ]]
  grep -q '"source":"sync","code":"source_unknown"' "$DOTFILES_ERRORS_FILE"
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
  grep -q '"task":"sync".*"ok":false' "$DOTFILES_STATS_FILE"
}

@test "sync records a failed applied checkout fetch without applying" {
  setup_applied_worktree
  git -C "$APPLIED" remote set-url origin "$TEST_DIR/gone.git"
  run "$APPLIED/bin/dotfiles-sync"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Fetch failed"*"retry dotfiles sync"* ]]
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
  grep -q '"source":"sync","code":"fetch_failed"' "$DOTFILES_ERRORS_FILE"
  grep -q '"task":"sync".*"ok":false' "$DOTFILES_STATS_FILE"
}

@test "sync names an untracked file blocking the applied fast-forward" {
  setup_applied_worktree
  push_remote_commit
  echo "local only" > "$APPLIED/remote.conf"
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [[ "$output" == *"remote.conf"* ]]
  [[ "$output" == *[Mm]ove* ]]
  [[ "$output" != *"diverged"* ]]
  [ "$(cat "$APPLIED/remote.conf")" = "local only" ]
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
}

@test "sync keeps the index.lock error without logging the applied checkout or home path" {
  local checkout="$HOME/applied" canon
  git clone --quiet "$REMOTE_REPO" "$checkout"
  canon="$(git -C "$checkout" branch --show-current)"
  git -C "$checkout" branch -m "applied/$canon"
  write_fake_chezmoi "$checkout"
  push_remote_commit
  touch "$checkout/.git/index.lock"
  run "$checkout/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [[ "$output" == *"./.git/index.lock"*"File exists"* ]]
  [[ "$output" != *"$HOME"* && "$output" != *"~/applied/"* ]]
  [ -f "$checkout/.git/index.lock" ]
}

@test "sync reports an ancestry check error without claiming divergence" {
  setup_applied_worktree
  export REAL_GIT="$(command -v git)"
  cat > "$TEST_DIR/fakebin/git" <<'SH'
#!/bin/bash
case "$1" in
  merge) echo "cannot merge fixture" >&2; exit 128 ;;
  merge-base) echo "cannot read fixture commit $HOME/cache from $PWD/refs" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "$@"
SH
  chmod +x "$TEST_DIR/fakebin/git"
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot merge fixture"* && "$output" == *"cannot read fixture commit ~/cache from ./refs"* ]]
  [[ "$output" != *"$HOME"* && "$output" != *"$APPLIED"* ]]
  [[ "$output" != *"diverged"* ]]
  grep -q '"source":"sync","code":"pull_failed"' "$DOTFILES_ERRORS_FILE"
}

@test "sync leaves a diverged applied checkout untouched" {
  setup_applied_worktree
  echo "local only" > "$APPLIED/local.conf"
  git -C "$APPLIED" add local.conf
  git -C "$APPLIED" commit --no-verify -m "chore: local only" --quiet
  local before; before="$(git -C "$APPLIED" rev-parse HEAD)"
  local remote_head; remote_head="$(push_remote_commit)"
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 1 ]
  [[ "$output" == *"diverged"*"Review"* ]]
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
  grep -q '"source":"sync","code":"local_commits"' "$DOTFILES_ERRORS_FILE"
  grep -q '"task":"sync".*"ok":false' "$DOTFILES_STATS_FILE"
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$remote_head" ]
}

@test "sync still skips a feature worktree that tracks the canonical branch" {
  mkdir -p "$TEST_DIR/elsewhere"
  setup_applied_worktree "$TEST_DIR/elsewhere"
  local before; before="$(git -C "$APPLIED" rev-parse HEAD)"
  push_remote_commit >/dev/null
  run "$APPLIED/bin/dotfiles-sync"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping auto-sync"* ]]
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
}

@test "sync dry-run reports the applied fast-forward without changing anything" {
  setup_applied_worktree
  local before; before="$(git -C "$APPLIED" rev-parse HEAD)"
  push_remote_commit >/dev/null
  run "$APPLIED/bin/dotfiles-sync" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"Applied checkout: would fast-forward"* ]]
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
}

@test "an unattended sync never pushes to a public remote and leaves a review note (issue #145 step 9)" {
  echo "data" > "$TEST_DOTFILES/data.conf"
  git -C "$TEST_DOTFILES" add data.conf
  before="$(git -C "$REMOTE_REPO" rev-parse HEAD)"
  printf '%s\n' "${REMOTE_REPO%.git}" | tr '[:upper:]' '[:lower:]' > "$TEST_DOTFILES/config/public-push-remotes.txt"
  XDG_STATE_HOME="$TEST_DIR/state" DOTFILES_PUBLIC_PUSH_ALLOWLIST=/dev/null \
    run "$TEST_DOTFILES/bin/dotfiles-sync" < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping origin without a terminal"* ]]
  [[ "$output" != *"Synced and pushed"* ]]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$before" ]
  grep -q " origin " "$TEST_DIR/state/dotfiles/sync-needs-review"
}

@test "unattended sync skips unlisted HTTPS and SSH forks but pushes to the private origin" {
  git -C "$TEST_DOTFILES" remote add fork https://github.com/alex/dotfiles.git
  git -C "$TEST_DOTFILES" remote add sshfork git@github.com:alex/dotfiles.git
  write_fake_chezmoi "$TEST_DOTFILES"
  echo "# edit" >> "$TEST_DOTFILES/lib/colors.sh"

  # Keep the fixture offline even if sync tries to push to a fork.
  GIT_ALLOW_PROTOCOL=file GIT_TRACE="$TEST_DIR/trace" run "$TEST_DOTFILES/bin/dotfiles-sync" < /dev/null
  [ "$status" -eq 0 ]
  local head short review
  head="$(git -C "$TEST_DOTFILES" rev-parse HEAD)"
  short="$(git -C "$TEST_DOTFILES" rev-parse --short HEAD)"
  review="$XDG_STATE_HOME/dotfiles/sync-needs-review"
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$head" ]
  run grep -E 'git push (fork|sshfork) ' "$TEST_DIR/trace"
  [ "$status" -eq 1 ]
  [ "$(wc -l < "$review")" -eq 2 ]
  grep -q " fork $short$" "$review"
  grep -q " sshfork $short$" "$review"
}

@test "unattended sync skips the whole remote when a second push URL is unlisted" {
  git -C "$TEST_DOTFILES" remote set-url --add --push origin "$REMOTE_REPO"
  git -C "$TEST_DOTFILES" remote set-url --add --push origin https://github.com/alex/dotfiles.git
  before="$(git -C "$REMOTE_REPO" rev-parse HEAD)"
  write_fake_chezmoi "$TEST_DOTFILES"
  echo "# edit" >> "$TEST_DOTFILES/lib/colors.sh"

  GIT_ALLOW_PROTOCOL=file run "$TEST_DOTFILES/bin/dotfiles-sync" < /dev/null
  [ "$status" -eq 0 ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$before" ]
  grep -q " origin " "$XDG_STATE_HOME/dotfiles/sync-needs-review"
}

@test "unattended sync keeps the commit local when the private list is missing" {
  rm "$PRIVATE_LIST"
  before="$(git -C "$REMOTE_REPO" rev-parse HEAD)"
  write_fake_chezmoi "$TEST_DOTFILES"
  echo "# edit" >> "$TEST_DOTFILES/lib/colors.sh"

  run "$TEST_DOTFILES/bin/dotfiles-sync" < /dev/null
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" != "$before" ]
  [ "$(git -C "$REMOTE_REPO" rev-parse HEAD)" = "$before" ]
  grep -q " origin " "$XDG_STATE_HOME/dotfiles/sync-needs-review"
}

@test "unattended sync checks the push URL against the operator's private list override" {
  write_fake_chezmoi "$TEST_DOTFILES"
  git init --bare --quiet "$TEST_DIR/private.git"
  git -C "$TEST_DOTFILES" remote set-url --push origin "file://$TEST_DIR/private.git"
  export DOTFILES_PRIVATE_PUSH_ALLOWLIST="$TEST_DIR/approved"
  printf '  %s/private  # backup\n' "$TEST_DIR" > "$DOTFILES_PRIVATE_PUSH_ALLOWLIST"
  echo "# edit" >> "$TEST_DOTFILES/lib/colors.sh"

  run "$TEST_DOTFILES/bin/dotfiles-sync" < /dev/null
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DIR/private.git" rev-parse HEAD)" = "$(git -C "$TEST_DOTFILES" rev-parse HEAD)" ]
  [ ! -e "$XDG_STATE_HOME/dotfiles/sync-needs-review" ]
}

@test "a git error that sync reports shows no local path (#1766)" {
  source "$BATS_TEST_DIRNAME/../lib/push-error-classify.sh"
  run _classify_push_error "fatal: '$HOME/remote.git' does not appear to be a git repository"
  [ "$output" = "fatal: '~/remote.git' does not appear to be a git repository" ] || { echo "$output"; return 1; }
  run _classify_push_error "fatal: '/Volumes/My Disk/remote.git' does not appear to be a git repository"
  [ "$output" = "fatal: '<path>' does not appear to be a git repository" ] || { echo "$output"; return 1; }
  run _classify_push_error "error: cannot lock ref /srv/repo/refs/x in https://example.com/a/b.git"
  [ "$output" = "error: cannot lock ref <path> in https://example.com/a/b.git" ] || { echo "$output"; return 1; }
}

@test "a path without quotes does not take the cause of the error with it (#1766)" {
  source "$BATS_TEST_DIRNAME/../lib/push-error-classify.sh"
  run _classify_push_error "/etc/ssh/ssh_config line 5: Bad configuration option"
  [ "$output" = "<path> line 5: Bad configuration option" ] || { echo "$output"; return 1; }
  run _classify_push_error "error: object file /Volumes/x/cd is empty"
  [ "$output" = "error: object file <path> is empty" ] || { echo "$output"; return 1; }
  run _classify_push_error "fatal: loose object (stored in /Volumes/x) is corrupt"
  [ "$output" = "fatal: loose object (stored in <path>) is corrupt" ] || { echo "$output"; return 1; }
  run _classify_push_error "fatal: bad line in /srv/repo/config:12"
  [ "$output" = "fatal: bad line in <path>:12" ] || { echo "$output"; return 1; }
  run _classify_push_error "fatal: cannot read /srv/v:2/Users/bob/x"
  [ "$output" = "fatal: cannot read <path>" ] || { echo "$output"; return 1; }
  run _classify_push_error "error: could not open '/Volumes/Work Disk/repo': Input/output error"
  [ "$output" = "error: could not open '<path>': Input/output error" ] || { echo "$output"; return 1; }
}

@test "applied sync preserves ignored files and skips apply on collision (#1782)" {
  setup_applied_worktree
  local before
  before=$(git -C "$APPLIED" rev-parse HEAD)
  echo /remote.conf >> "$TEST_DOTFILES/.git/info/exclude"
  echo personal > "$APPLIED/remote.conf"
  push_remote_commit

  run "$APPLIED/bin/dotfiles-sync"
  [ "$(cat "$APPLIED/remote.conf")" = personal ]
  [ "$(git -C "$APPLIED" rev-parse HEAD)" = "$before" ]
  [ "$status" -eq 1 ]
  [ ! -f "$TEST_DIR/chezmoi-apply.log" ]
}
