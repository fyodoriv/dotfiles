#!/usr/bin/env bats
# bin/agent-scratch-prune removes only safe agent scratch: idle build output,
# clean pushed idle worktrees, and old mktemp/goal scratch folders. These
# tests pin what it must keep: recent work, dirty or unpushed worktrees,
# locked worktrees, evidence files, and anything outside its roots.

load test_helper
load spaced_home

# These jobs skip while a real-time app runs (lib/realtime-hold.sh); keep
# them running here even when a game is open on this Mac.
export DOTFILES_REALTIME_HOLD=0

SCRIPT="$BATS_TEST_DIRNAME/../bin/agent-scratch-prune"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  unset XDG_STATE_HOME XDG_RUNTIME_DIR FNM_MULTISHELL_PATH
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  STATE="$HOME/.local/state"
  WT_ROOT="$HOME/.codex/worktrees"
  mkdir -p "$STATE" "$WT_ROOT"
  TMPD="$TEST_DIR/T"
  mkdir -p "$TMPD"
  # Never let a test reach the real per-user temp folder.
  export AGENT_SCRATCH_STATE_DIR="$STATE" AGENT_SCRATCH_WORKTREE_ROOTS="$WT_ROOT" AGENT_SCRATCH_TMP_DIR="$TMPD"
  # Never let a test reach real repos or the real Claude temp folder.
  CTMP="$TEST_DIR/claude-tmp"
  mkdir -p "$CTMP"
  export AGENT_SCRATCH_REPO_ROOTS="$TEST_DIR/apps" AGENT_SCRATCH_CLAUDE_TMP_DIR="$CTMP"
  stub_lsof 'echo n/nonexistent'
  stub_ps 'echo idle'
  # A fixture can set an old content time, but never an old change time.
  export AGENT_SCRATCH_CTIME_IDLE_DAYS=0
}

@test "automatic scratch cleanup starts only below 150 decimal GB" {
  source "$SCRIPT"
  df() { printf 'header\nvol 0 0 %s 0%% /\n' "$blocks"; }
  blocks=146484374
  run _disk_needs_pruning
  [ "$status" -eq 0 ]
  blocks=146484375
  run _disk_needs_pruning
  [ "$status" -eq 1 ]
  blocks=146484376
  run _disk_needs_pruning
  [ "$status" -eq 1 ]
  blocks=malformed
  run _disk_needs_pruning
  [ "$status" -eq 2 ]
}

@test "the skip message names the 150 GB limit" {
  mkdir -p "$TEST_DIR/stub"
  printf '#!/bin/bash\necho header\necho "vol 0 0 200000000 0%% /"\n' > "$TEST_DIR/stub/df"
  chmod +x "$TEST_DIR/stub/df"
  PATH="$TEST_DIR/stub:$PATH" run "$SCRIPT" --low-space
  [ "$status" -eq 0 ]
  [[ "$output" == *"scratch skipped (free space is at least 150 GB)"* ]]
}

@test "the installed scratch LaunchAgent passes the low-space mode" {
  grep -Fx '        <string>--low-space</string>' \
    "$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.agent-scratch-prune.plist.tmpl"
}

teardown() {
  chmod -R u+rwX "$TEST_DIR" 2>/dev/null || true
  rm -rf "$TEST_DIR"
}

# age PATH DAYS — set every entry under PATH to DAYS days old.
age() {
  local stamp
  stamp="$(date -v-"$2"d +%Y%m%d%H%M)"
  find "$1" -exec touch -h -t "$stamp" {} + 2>/dev/null
}

# A repo with a bare remote, and a worktree at $WT_ROOT/<name>/repo.
make_worktree() {
  local name="$1"
  git init -q --bare "$TEST_DIR/remote.git" 2>/dev/null || true
  if [ ! -d "$TEST_DIR/main" ]; then
    git init -q -b main "$TEST_DIR/main"
    echo a > "$TEST_DIR/main/f"
    git -C "$TEST_DIR/main" add f
    git -C "$TEST_DIR/main" commit -qm init
    git -C "$TEST_DIR/main" remote add origin "$TEST_DIR/remote.git"
    git -C "$TEST_DIR/main" push -q origin main
  fi
  mkdir -p "$WT_ROOT/$name"
  git -C "$TEST_DIR/main" worktree add -q --detach "$WT_ROOT/$name/repo" origin/main
}

@test "removes idle node_modules, .venv and Cargo target, keeps the project files" {
  mkdir -p "$STATE/goal.Ab3xYz/proj/node_modules/x" "$STATE/goal.Ab3xYz/proj/.venv" "$STATE/goal.Ab3xYz/proj/out-target"
  touch "$STATE/goal.Ab3xYz/proj/.venv/pyvenv.cfg" "$STATE/goal.Ab3xYz/proj/out-target/CACHEDIR.TAG" "$STATE/goal.Ab3xYz/proj/out-target/.rustc_info.json"
  echo evidence > "$STATE/goal.Ab3xYz/proj/receipt.md"
  age "$STATE/goal.Ab3xYz" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$STATE/goal.Ab3xYz/proj/node_modules" ]
  [ ! -e "$STATE/goal.Ab3xYz/proj/.venv" ]
  [ ! -e "$STATE/goal.Ab3xYz/proj/out-target" ]
  [ -f "$STATE/goal.Ab3xYz/proj/receipt.md" ]
}

@test "keeps build output when the project changed recently" {
  mkdir -p "$STATE/run.Ab3xYz/proj/node_modules/x"
  age "$STATE/run.Ab3xYz" 3
  echo new > "$STATE/run.Ab3xYz/proj/today.txt"
  run "$SCRIPT"
  [ -d "$STATE/run.Ab3xYz/proj/node_modules" ]
}

@test "keeps a .venv without pyvenv.cfg and a target without CACHEDIR.TAG" {
  mkdir -p "$STATE/run.Ab3xYz/proj/.venv" "$STATE/run.Ab3xYz/proj/target"
  echo x > "$STATE/run.Ab3xYz/proj/notes.md"
  age "$STATE/run.Ab3xYz" 3
  run "$SCRIPT"
  [ -d "$STATE/run.Ab3xYz/proj/.venv" ]
  [ -d "$STATE/run.Ab3xYz/proj/target" ]
}

@test "keeps a CACHEDIR.TAG folder that is not a Cargo target" {
  mkdir -p "$STATE/run.Ab3xYz/tool-state/data"
  touch "$STATE/run.Ab3xYz/tool-state/CACHEDIR.TAG"
  echo x > "$STATE/run.Ab3xYz/tool-state/data/db"
  echo x > "$STATE/run.Ab3xYz/notes.md"
  age "$STATE/run.Ab3xYz" 3
  run "$SCRIPT"
  [ -f "$STATE/run.Ab3xYz/tool-state/data/db" ]
}

@test "keeps build output that is being written now" {
  mkdir -p "$STATE/run.Ab3xYz/proj/node_modules/x"
  echo x > "$STATE/run.Ab3xYz/proj/package.json"
  age "$STATE/run.Ab3xYz" 3
  echo x > "$STATE/run.Ab3xYz/proj/node_modules/x/index.js"
  run "$SCRIPT"
  [ -f "$STATE/run.Ab3xYz/proj/node_modules/x/index.js" ]
}

@test "--dry-run removes nothing and reports the total" {
  mkdir -p "$STATE/run.Ab3xYz/proj/node_modules/x"
  age "$STATE/run.Ab3xYz" 40
  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"would free"* ]]
  [ -d "$STATE/run.Ab3xYz/proj/node_modules" ]
}

@test "deletes a mktemp scratch folder idle past the limit, keeps a younger one" {
  mkdir -p "$STATE/careerbrew-old.Ab3xYz9q" "$STATE/careerbrew-new.Qw7erTy1"
  echo x > "$STATE/careerbrew-old.Ab3xYz9q/log"
  echo x > "$STATE/careerbrew-new.Qw7erTy1/log"
  age "$STATE/careerbrew-old.Ab3xYz9q" 31
  age "$STATE/careerbrew-new.Qw7erTy1" 10
  run "$SCRIPT"
  [ ! -e "$STATE/careerbrew-old.Ab3xYz9q" ]
  [ -d "$STATE/careerbrew-new.Qw7erTy1" ]
}

@test "old scratch and temp clones keep local commits and edits but clean pushed clones go" {
  make_worktree seed
  for root in "$STATE" "$TMPD"; do
    for kind in ahead dirty clean; do
      git clone -q -b main "$TEST_DIR/remote.git" "$root/$kind.Ab3xYz"
    done
    git -C "$root/ahead.Ab3xYz" commit -qm local --allow-empty
    echo edit >> "$root/dirty.Ab3xYz/f"
    age "$root" 40
  done

  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  for root in "$STATE" "$TMPD"; do
    [[ "$output" == *"kept (unpushed work): $root/ahead.Ab3xYz"* ]]
    [[ "$output" != *": $root/ahead.Ab3xYz ("* ]]
    [[ "$output" != *": $root/dirty.Ab3xYz ("* ]]
    [[ "$output" == *": $root/clean.Ab3xYz ("* ]]
  done

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  for root in "$STATE" "$TMPD"; do
    [ "$(git -C "$root/ahead.Ab3xYz" log -1 --format=%s)" = local ]
    grep -q edit "$root/dirty.Ab3xYz/f"
    [ ! -e "$root/clean.Ab3xYz" ]
  done
}

@test "old goal scratch keeps the whole entry if any nested checkout is unsafe" {
  local goal="$STATE/tooling-goal-2026-09-01"
  make_worktree seed
  git clone -q -b main "$TEST_DIR/remote.git" "$goal/run/clean"
  git clone -q -b main "$TEST_DIR/remote.git" "$goal/run/nested repo"
  git -C "$goal/run/nested repo" switch -qc topic
  git -C "$goal/run/nested repo" commit -qm local --allow-empty
  git -C "$goal/run/nested repo" switch -q main
  git -C "$TEST_DIR/main" worktree add -q --detach "$goal/linked" origin/main
  echo edit >> "$goal/linked/f"
  git clone -q -b main "$TEST_DIR/remote.git" "$goal/stashed"
  echo edit >> "$goal/stashed/f"
  git -C "$goal/stashed" stash -q
  mkdir -p "$goal/broken/.git"
  age "$goal" 40
  age "$TEST_DIR/main/.git/worktrees" 40

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$goal/run/clean/f" ]
  [ "$(git -C "$goal/run/nested repo" log -1 --format=%s topic)" = local ]
  grep -q edit "$goal/linked/f"
  [ -d "$goal/broken/.git" ]
  git -C "$goal/stashed" rev-parse --verify refs/stash
}

@test "never deletes non-scratch state folders, however old" {
  mkdir -p "$STATE/agentbrew" "$STATE/tooling-cutover" "$STATE/notes.backup"
  echo x > "$STATE/agentbrew/keep"
  age "$STATE" 400
  run "$SCRIPT"
  [ -f "$STATE/agentbrew/keep" ]
  [ -d "$STATE/tooling-cutover" ]
  [ -d "$STATE/notes.backup" ]
}

@test "goal folders lose only entries idle past the limit" {
  mkdir -p "$STATE/tooling-goal-2026-09-01/old-run" "$STATE/tooling-goal-2026-09-01/new-run"
  echo x > "$STATE/tooling-goal-2026-09-01/old.patch"
  echo x > "$STATE/tooling-goal-2026-09-01/old-run/log"
  echo x > "$STATE/tooling-goal-2026-09-01/new-run/log"
  age "$STATE/tooling-goal-2026-09-01" 45
  touch "$STATE/tooling-goal-2026-09-01/new-run/log"
  run "$SCRIPT"
  [ ! -e "$STATE/tooling-goal-2026-09-01/old-run" ]
  [ ! -e "$STATE/tooling-goal-2026-09-01/old.patch" ]
  [ -f "$STATE/tooling-goal-2026-09-01/new-run/log" ]
}

@test "AGENT_SCRATCH_DIR_IDLE_DAYS changes the folder limit" {
  mkdir -p "$STATE/run.Ab3xYz9q"
  echo x > "$STATE/run.Ab3xYz9q/log"
  age "$STATE/run.Ab3xYz9q" 31
  AGENT_SCRATCH_DIR_IDLE_DAYS=60 run "$SCRIPT"
  [ -d "$STATE/run.Ab3xYz9q" ]
}

@test "removes a clean, pushed, idle worktree through git" {
  make_worktree done
  age "$WT_ROOT/done" 10
  age "$TEST_DIR/main/.git/worktrees" 10
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$WT_ROOT/done" ]
  run git -C "$TEST_DIR/main" worktree list
  [[ "$output" != *"done"* ]]
}

@test "keeps a worktree with uncommitted changes" {
  make_worktree dirty
  echo change >> "$WT_ROOT/dirty/repo/f"
  age "$WT_ROOT/dirty" 10
  age "$TEST_DIR/main/.git/worktrees" 10
  run "$SCRIPT"
  [ -f "$WT_ROOT/dirty/repo/f" ]
}

@test "keeps a worktree with a commit no remote has" {
  make_worktree ahead
  echo b > "$WT_ROOT/ahead/repo/g"
  git -C "$WT_ROOT/ahead/repo" add g
  git -C "$WT_ROOT/ahead/repo" commit -qm local
  age "$WT_ROOT/ahead" 10
  age "$TEST_DIR/main/.git/worktrees" 10
  run "$SCRIPT"
  [ -f "$WT_ROOT/ahead/repo/g" ]
}

@test "keeps a locked worktree and a recently used one" {
  make_worktree locked
  make_worktree recent
  git -C "$TEST_DIR/main" worktree lock "$WT_ROOT/locked/repo"
  age "$WT_ROOT/locked" 10
  age "$TEST_DIR/main/.git/worktrees/locked" 10 2>/dev/null || age "$TEST_DIR/main/.git/worktrees" 10
  run "$SCRIPT"
  [ -d "$WT_ROOT/locked/repo" ]
  [ -d "$WT_ROOT/recent/repo" ]
}

@test "default worktree cleanup stays inside a home with spaces" {
  unset AGENT_SCRATCH_WORKTREE_ROOTS
  local outside="$TEST_DIR/shared/Links"
  local inside="$TEST_DIR/shared accounts/.codex/worktrees/idle"
  mkdir -p "$outside" "$inside"
  ln -s "$STATE" "$outside/keep"
  age "$outside" 10
  age "$inside" 10

  run_in_spaced_home "$TEST_DIR" "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$outside/keep" ]
  [ ! -e "$inside" ]
}

@test "worktree cleanup visits later lines of an explicit root list" {
  export AGENT_SCRATCH_WORKTREE_ROOTS="$WT_ROOT"$'\n'"$TEST_DIR/second"
  mkdir -p "$TEST_DIR/second/idle"
  age "$TEST_DIR/second/idle" 10
  run_in_spaced_home "$TEST_DIR" "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/second/idle" ]
}

@test "removes an empty, idle worktree shell folder" {
  mkdir -p "$WT_ROOT/shell/empty"
  age "$WT_ROOT/shell" 10
  run "$SCRIPT"
  [ ! -e "$WT_ROOT/shell" ]
}

@test "follows no symlink out of its roots" {
  mkdir -p "$TEST_DIR/outside/proj/node_modules/x"
  age "$TEST_DIR/outside" 40
  ln -s "$TEST_DIR/outside" "$STATE/link.Ab3xYz9q"
  run "$SCRIPT"
  [ -d "$TEST_DIR/outside/proj/node_modules" ]
}

@test "rejects an unknown option" {
  run "$SCRIPT" --force
  [ "$status" -eq 2 ]
}

@test "removes temp entries idle 3 days, keeps recent and app entries" {
  mkdir -p "$TMPD/careerbrew-web.Ab3xYz/node_modules" "$TMPD/fresh.Qw7erT" "$TMPD/com.docker.abc" "$TMPD/.com.openai.codex.ab12cd"
  echo x > "$TMPD/.com.openai.codex.ab12cd/lock"
  echo x > "$TMPD/careerbrew-web.Ab3xYz/node_modules/a.js"
  echo x > "$TMPD/fresh.Qw7erT/log"
  echo x > "$TMPD/com.docker.abc/state"
  echo x > "$TMPD/old-file.txt"
  age "$TMPD" 4
  touch "$TMPD/fresh.Qw7erT/log"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$TMPD/careerbrew-web.Ab3xYz" ]
  [ ! -e "$TMPD/old-file.txt" ]
  [ -f "$TMPD/fresh.Qw7erT/log" ]
  [ -f "$TMPD/com.docker.abc/state" ]
  [ -f "$TMPD/.com.openai.codex.ab12cd/lock" ]
}

@test "keeps a temp entry that one file inside still uses" {
  mkdir -p "$TMPD/run.Ab3xYz/deep/er"
  echo x > "$TMPD/run.Ab3xYz/old"
  age "$TMPD" 10
  echo x > "$TMPD/run.Ab3xYz/deep/er/new"
  run "$SCRIPT"
  [ -f "$TMPD/run.Ab3xYz/old" ]
}

@test "trims its log in place, so launchd keeps writing to the same file" {
  log="$HOME/.local/share/dotfiles/logs/agent-scratch-prune.log"
  mkdir -p "$(dirname "$log")"
  seq 1 3000 > "$log"
  before="$(stat -f %i "$log")"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(stat -f %i "$log")" = "$before" ]
  [ "$(wc -l < "$log" | tr -d ' ')" -eq 2000 ]
}

@test "step 5 prunes unreserved Ollama models only when LOCAL_MODELS_PRUNE_DAYS is set" {
  mkdir -p "$HOME/apps/a/.agents" "$TEST_DIR/man/big"
  echo "qwen3:14b" > "$HOME/apps/a/.agents/local-models"
  touch -t "$(date -v-30d +%Y%m%d%H%M)" "$TEST_DIR/man/big/1b"
  printf '#!/bin/bash\n[ "$1" = list ] && printf "NAME ID SIZE MOD\\nqwen3:14b a 9 GB x\\nbig:1b b 1 GB x\\n"\n[ "$1" = ps ] && echo "NAME ID SIZE PROCESSOR UNTIL"\n[ "$1" = rm ] && echo "rm $2" >> "%s/rm.log"\nexit 0\n' "$TEST_DIR" > "$TEST_DIR/ollama"
  chmod +x "$TEST_DIR/ollama"
  export LOCAL_MODELS_ROOTS="$HOME/apps" LOCAL_MODELS_OLLAMA="$TEST_DIR/ollama" LOCAL_MODELS_MANIFESTS="$TEST_DIR/man"
  export LOCAL_MODELS_OPENCODE="$TEST_DIR/none" LOCAL_MODELS_EXTRA="$TEST_DIR/none"
  export LOCAL_MODELS_CURRENT="$TEST_DIR/current"
  touch "$LOCAL_MODELS_CURRENT"
  run "$SCRIPT"
  [ ! -f "$TEST_DIR/rm.log" ]
  LOCAL_MODELS_PRUNE_DAYS=14 run "$SCRIPT"
  [ "$(cat "$TEST_DIR/rm.log")" = "rm big:1b" ]
}

@test "step 5 retires an idle unreserved old family member after verifying the current model" {
  mkdir -p "$HOME/apps/a/.agents" "$TEST_DIR/man/qwen3"
  echo "qwen3:32b" > "$HOME/apps/a/.agents/local-models"
  printf '# Family and current Ollama tag.\nqwen\tqwen3:32b\n' > "$TEST_DIR/current"
  printf '#!/bin/bash\ncase "$1" in\n' > "$TEST_DIR/ollama"
  cat >> "$TEST_DIR/ollama" <<'SH'
  list) printf "NAME ID SIZE MOD\nqwen3:32b a 20 GB x\nqwen2.5:14b b 9 GB x\n" ;;
  ps) echo "NAME ID SIZE PROCESSOR UNTIL" ;;
  run) echo "run $2" >> "$FAKE_OLLAMA_LOG"; echo OK ;;
  rm) echo "rm $2" >> "$FAKE_OLLAMA_LOG" ;;
esac
SH
  chmod +x "$TEST_DIR/ollama"
  export FAKE_OLLAMA_LOG="$TEST_DIR/ollama.log"
  export LOCAL_MODELS_ROOTS="$HOME/apps" LOCAL_MODELS_OLLAMA="$TEST_DIR/ollama" LOCAL_MODELS_MANIFESTS="$TEST_DIR/man"
  export LOCAL_MODELS_OPENCODE="$TEST_DIR/none" LOCAL_MODELS_EXTRA="$TEST_DIR/none"
  export LOCAL_MODELS_CURRENT="$TEST_DIR/current"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -f "$FAKE_OLLAMA_LOG" ]
  LOCAL_MODELS_PRUNE_DAYS=14 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_OLLAMA_LOG")" = $'run qwen3:32b\nrm qwen2.5:14b' ]
}

# A repo at $TEST_DIR/apps/app with a bare remote and a worktree at $1.
make_repo_worktree() {
  git init -q --bare "$TEST_DIR/app-remote.git" 2>/dev/null || true
  if [ ! -d "$TEST_DIR/apps/app" ]; then
    git init -q -b main "$TEST_DIR/apps/app"
    echo a > "$TEST_DIR/apps/app/f"
    git -C "$TEST_DIR/apps/app" add f
    git -C "$TEST_DIR/apps/app" commit -qm init
    git -C "$TEST_DIR/apps/app" remote add origin "$TEST_DIR/app-remote.git"
    git -C "$TEST_DIR/apps/app" push -q origin main
  fi
  git -C "$TEST_DIR/apps/app" worktree add -q --detach "$1" origin/main
}

@test "removes a clean, pushed, idle repo worktree and keeps the main checkout" {
  make_repo_worktree "$TEST_DIR/apps/app/.claude/worktrees/old"
  age "$TEST_DIR/apps/app" 10
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -d "$TEST_DIR/apps/app/.claude/worktrees/old" ]
  [ -f "$TEST_DIR/apps/app/f" ]
  [ "$(git -C "$TEST_DIR/apps/app" worktree list | wc -l | tr -d ' ')" = "1" ]
}

@test "keeps idle Orca worktrees but prunes a similarly named sibling (#941)" {
  unset DOTFILES_ORCA_WORKSPACES_DIR
  local kept="$HOME/orca/workspaces/app/idle" old="$HOME/orca/workspaces-old/app/idle"
  make_repo_worktree "$kept"
  make_repo_worktree "$old"
  age "$HOME/orca" 10
  age "$TEST_DIR/apps/app/.git/worktrees" 10

  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *"/orca/workspaces/"* ]]
  [[ "$output" == *"/orca/workspaces-old/app/idle"* ]]

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$kept/f" ]
  [ ! -d "$old" ]
}

@test "keeps worktrees under a custom Orca root with a symlink and spaces (#941)" {
  export DOTFILES_ORCA_WORKSPACES_DIR="$HOME/custom root/"
  mkdir "$HOME/real root"
  ln -s "$HOME/real root" "$HOME/custom root"
  make_repo_worktree "$HOME/real root/app/idle"
  age "$HOME/real root" 10
  age "$TEST_DIR/apps/app/.git/worktrees" 10
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$HOME/real root/app/idle/f" ]
}

@test "keeps ignored personal files and removes an ignored build-only checkout" {
  local personal="$TEST_DIR/wt/personal" build="$TEST_DIR/wt/build"
  local notes="$TEST_DIR/wt/notes"
  make_repo_worktree "$personal"
  personal="$(cd "$personal" && pwd -P)"
  make_repo_worktree "$notes"
  make_repo_worktree "$build"
  printf '%s\n' '.env' 'notes/' 'node_modules/' >> "$TEST_DIR/apps/app/.git/info/exclude"
  mkdir -p "$notes/notes" "$build/node_modules"
  echo fixture > "$personal/.env"
  echo plan > "$notes/notes/plan.md"
  echo generated > "$build/node_modules/cache"
  age "$TEST_DIR/wt" 10
  age "$TEST_DIR/apps/app/.git/worktrees" 10

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$personal/.env")" = fixture ]
  [ "$(cat "$notes/notes/plan.md")" = plan ]
  [ ! -d "$build" ]
  [[ "$output" == *"kept (ignored files): $personal"* ]]
}

@test "keeps a dirty repo worktree, an unpushed one, and a recent one" {
  make_repo_worktree "$TEST_DIR/wt/dirty"
  make_repo_worktree "$TEST_DIR/wt/unpushed"
  make_repo_worktree "$TEST_DIR/wt/recent"
  echo x > "$TEST_DIR/wt/dirty/new"
  git -C "$TEST_DIR/wt/unpushed" commit -q --allow-empty -m local
  age "$TEST_DIR/wt/dirty" 10; age "$TEST_DIR/wt/unpushed" 10
  age "$TEST_DIR/apps/app/.git/worktrees/dirty" 10; age "$TEST_DIR/apps/app/.git/worktrees/unpushed" 10
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$TEST_DIR/wt/dirty" ]
  [ -d "$TEST_DIR/wt/unpushed" ]
  [ -d "$TEST_DIR/wt/recent" ]
}

@test "removes idle Cargo target in a Claude scratchpad, keeps notes beside it" {
  mkdir -p "$CTMP/proj/sess/scratchpad/target-x"
  touch "$CTMP/proj/sess/scratchpad/target-x/CACHEDIR.TAG" "$CTMP/proj/sess/scratchpad/target-x/.rustc_info.json"
  echo notes > "$CTMP/proj/sess/scratchpad/notes.md"
  age "$CTMP/proj" 5
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -d "$CTMP/proj/sess/scratchpad/target-x" ]
  [ -f "$CTMP/proj/sess/scratchpad/notes.md" ]
}

# A stub chezmoi whose source-path is $1 ("" makes it fail).
stub_chezmoi() {
  mkdir -p "$TEST_DIR/stub"
  if [ -n "$1" ]; then
    printf '#!/bin/bash\n[ "$1" = source-path ] && echo "%s"\n' "$1" > "$TEST_DIR/stub/chezmoi"
  else
    printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/stub/chezmoi"
  fi
  chmod +x "$TEST_DIR/stub/chezmoi"
  export PATH="$TEST_DIR/stub:$PATH"
}

@test "keeps the applied checkout (chezmoi source) after a quiet week (#1051)" {
  make_repo_worktree "$TEST_DIR/apps/app-applied"
  make_repo_worktree "$TEST_DIR/apps/app/.claude/worktrees/old"
  age "$TEST_DIR/apps" 8
  stub_chezmoi "$TEST_DIR/apps/app-applied"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TEST_DIR/apps/app-applied/f" ]
  [ ! -d "$TEST_DIR/apps/app/.claude/worktrees/old" ]
  [[ "$output" != *"app-applied"* ]]
}

@test "keeps the checkout it runs from, even without chezmoi (#1051)" {
  make_repo_worktree "$TEST_DIR/apps/app/.claude/worktrees/seed"
  mkdir -p "$TEST_DIR/apps/app/bin" "$TEST_DIR/apps/app/lib"
  cp "$SCRIPT" "$TEST_DIR/apps/app/bin/"
  cp "$BATS_TEST_DIRNAME/../lib/scratch-prune.py" "$TEST_DIR/apps/app/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/scratch-mutate.sh" "$TEST_DIR/apps/app/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/repo-worktrees.sh" "$TEST_DIR/apps/app/lib/"
  cp "$BATS_TEST_DIRNAME/../lib/realtime-hold.sh" "$BATS_TEST_DIRNAME/../lib/dotfiles-source-dir.sh" "$TEST_DIR/apps/app/lib/"
  git -C "$TEST_DIR/apps/app" add bin lib
  git -C "$TEST_DIR/apps/app" commit -qm tools
  git -C "$TEST_DIR/apps/app" push -q origin main
  git -C "$TEST_DIR/apps/app" worktree add -q --detach "$TEST_DIR/apps/app-applied" origin/main
  age "$TEST_DIR/apps" 8
  stub_chezmoi ""
  run /bin/bash "$TEST_DIR/apps/app-applied/bin/agent-scratch-prune"
  [ "$status" -eq 0 ]
  [ -x "$TEST_DIR/apps/app-applied/bin/agent-scratch-prune" ]
  [ ! -d "$TEST_DIR/apps/app/.claude/worktrees/seed" ]
}

# A finished (clean, pushed) repo worktree with ignored build output.
make_built_worktree() {
  make_repo_worktree "$1"
  printf '%s\n' 'node_modules/' 'target/' >> "$TEST_DIR/apps/app/.git/info/exclude"
  mkdir -p "$1/node_modules/x" "$1/target"
  touch "$1/target/CACHEDIR.TAG" "$1/target/.rustc_info.json"
  echo built > "$1/node_modules/x/a.js"
}

# Three days old: past the build limit (2), inside the worktree limit (7).
age_built() {
  age "$1" 3
  age "$TEST_DIR/apps/app/.git/worktrees" 3
}

@test "removes idle build output from a finished worktree and keeps the checkout" {
  unset DOTFILES_ORCA_WORKSPACES_DIR
  local plain="$TEST_DIR/wt/plain" orca="$HOME/orca/workspaces/app/done"
  make_built_worktree "$plain"
  make_built_worktree "$orca"
  age_built "$TEST_DIR/wt"
  age_built "$HOME/orca"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  for wt in "$plain" "$orca"; do
    [ -f "$wt/f" ]
    [ ! -e "$wt/node_modules" ]
    [ ! -e "$wt/target" ]
  done
}

@test "keeps build output in a dirty, unpushed, locked or recent worktree" {
  local kind
  for kind in dirty unpushed locked recent; do
    make_built_worktree "$TEST_DIR/wt/$kind"
  done
  echo x > "$TEST_DIR/wt/dirty/new"
  echo y > "$TEST_DIR/wt/unpushed/g"
  git -C "$TEST_DIR/wt/unpushed" add g
  git -C "$TEST_DIR/wt/unpushed" commit -qm local
  git -C "$TEST_DIR/apps/app" worktree lock "$TEST_DIR/wt/locked"
  age_built "$TEST_DIR/wt"
  touch "$TEST_DIR/wt/recent/f"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  for kind in dirty unpushed locked recent; do
    [ -f "$TEST_DIR/wt/$kind/node_modules/x/a.js" ]
    [ -d "$TEST_DIR/wt/$kind/target" ]
  done
}

@test "the Codex build scan keeps a three-day-old edit in tracked node_modules" {
  local wt="$WT_ROOT/a/repo"
  make_worktree a
  mkdir -p "$wt/node_modules/x"
  echo original > "$wt/node_modules/x/a.js"
  git -C "$wt" add -f node_modules/x/a.js
  git -C "$wt" commit -qm vendored
  git -C "$wt" push -q origin HEAD:refs/heads/vendored
  echo edited > "$wt/node_modules/x/a.js"
  age "$wt" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$wt/node_modules/x/a.js")" = edited ]
  [ "$(grep -Fxc 'Kept build output: tracked files present' <<< "$output")" -eq 1 ]
}

@test "the Codex build scan still removes idle untracked node_modules" {
  local wt="$WT_ROOT/a/repo"
  make_worktree a
  mkdir -p "$wt/node_modules/x"
  echo built > "$wt/node_modules/x/a.js"
  age "$wt" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/f" ]
  [ ! -e "$wt/node_modules" ]
  [[ "$output" != *"Kept build output:"* ]]
}

@test "the Codex build scan keeps idle output when the Git file is broken" {
  local wt="$WT_ROOT/a/repo"
  make_worktree a
  mkdir -p "$wt/node_modules/x"
  echo built > "$wt/node_modules/x/a.js"
  echo 'gitdir: missing' > "$wt/.git"
  age "$wt" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/node_modules/x/a.js" ]
  [ "$(grep -Fxc 'Kept build output: Git could not check the folder' <<< "$output")" -eq 1 ]
  [[ "$output" != *"tracked files present"* ]]
}

@test "an idle untracked build in a new repository without refs or index is removed" {
  local repo="$WT_ROOT/a/repo"
  git init -q -b main "$repo"
  mkdir -p "$repo/node_modules/x"
  echo built > "$repo/node_modules/x/a.js"
  age "$repo" 10
  [ ! -e "$repo/.git/index" ]
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$repo/.git" ]
  [ ! -e "$repo/node_modules" ]
  [[ "$output" != *"Kept build output:"* ]]
}

@test "a missing index stays unsafe when Git cannot list refs" {
  local repo="$WT_ROOT/a/repo"
  git init -q -b main "$repo"
  mkdir -p "$repo/node_modules/x"
  age "$repo" 3
  export REAL_GIT
  REAL_GIT="$(command -v git)"
  cat > "$TEST_DIR/stub/git" <<'SH'
#!/bin/bash
if [ "$1" = for-each-ref ]; then exit 1; fi
exec "$REAL_GIT" "$@"
SH
  chmod +x "$TEST_DIR/stub/git"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$repo/node_modules/x" ]
  [ "$(grep -Fxc 'Kept build output: Git could not check the folder' <<< "$output")" -eq 1 ]
}

@test "a detached HEAD still protects edits without a named ref or index" {
  local repo="$WT_ROOT/a/repo"
  git init -q -b main "$repo"
  mkdir -p "$repo/node_modules/x"
  echo original > "$repo/node_modules/x/a.js"
  git -C "$repo" add -f node_modules/x/a.js
  git -C "$repo" commit -qm vendored
  git -C "$repo" checkout -q --detach
  git -C "$repo" branch -d main
  mv "$repo/.git/index" "$TEST_DIR/saved-index"
  echo edited > "$repo/node_modules/x/a.js"
  age "$repo" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$repo/node_modules/x/a.js")" = edited ]
  [ "$(grep -Fxc 'Kept build output: Git could not check the folder' <<< "$output")" -eq 1 ]
}

@test "the build scan finds a tracked file after a parent changes case" {
  local wt="$WT_ROOT/a/repo"
  make_worktree a
  mkdir -p "$wt/Pkg/node_modules/x"
  echo saved > "$wt/Pkg/node_modules/x/a.js"
  git -C "$wt" add -f Pkg/node_modules/x/a.js
  mv "$wt/Pkg" "$wt/intermediate"
  mv "$wt/intermediate" "$wt/pkg"
  age "$wt" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/pkg/node_modules/x/a.js" ]
  [ "$(grep -Fxc 'Kept build output: tracked files present' <<< "$output")" -eq 1 ]
}

@test "the Codex build scan checks spaced Cargo folders once each" {
  local wt="$WT_ROOT/a/repo" dir
  make_worktree a
  for dir in "first target" "second target" "free target"; do
    mkdir -p "$wt/$dir"
    touch "$wt/$dir/CACHEDIR.TAG" "$wt/$dir/.rustc_info.json"
  done
  git -C "$wt" add -f "first target" "second target"
  age "$wt" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/first target/CACHEDIR.TAG" ]
  [ -f "$wt/second target/CACHEDIR.TAG" ]
  [ ! -e "$wt/free target" ]
  [ "$(grep -Fxc 'Kept build output: tracked files present' <<< "$output")" -eq 2 ]
}

@test "a relative build scan checks the checkout index even with an alternate index" {
  local wt="$WT_ROOT/a/repo"
  make_worktree a
  mkdir -p "$wt/node_modules/x"
  echo saved > "$wt/node_modules/x/a.js"
  git -C "$wt" add -f node_modules/x/a.js
  GIT_INDEX_FILE="$TEST_DIR/other-index" git -C "$wt" read-tree HEAD
  [ "$(GIT_INDEX_FILE="$TEST_DIR/other-index" git -C "$wt" ls-files)" = f ]
  age "$wt" 3
  cd "$WT_ROOT/a"
  run env AGENT_SCRATCH_WORKTREE_ROOTS=repo GIT_INDEX_FILE="$TEST_DIR/other-index" "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/node_modules/x/a.js" ]
  [ "$(grep -Fxc 'Kept build output: tracked files present' <<< "$output")" -eq 1 ]
}

@test "the Codex build scan keeps an edit if the checkout index is missing" {
  local wt="$WT_ROOT/a/repo" git_dir
  make_worktree a
  mkdir -p "$wt/node_modules/x"
  echo original > "$wt/node_modules/x/a.js"
  git -C "$wt" add -f node_modules/x/a.js
  git -C "$wt" commit -qm vendored
  echo edited > "$wt/node_modules/x/a.js"
  git_dir="$(git -C "$wt" rev-parse --absolute-git-dir)"
  mv "$git_dir/index" "$TEST_DIR/saved-index"
  age "$wt" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$wt/node_modules/x/a.js")" = edited ]
  [ "$(grep -Fxc 'Kept build output: Git could not check the folder' <<< "$output")" -eq 1 ]
  [[ "$output" != *"tracked files present"* ]]
}

@test "keeps tracked folders with build names, and the main checkout" {
  local wt="$TEST_DIR/wt/tracked"
  make_built_worktree "$wt"
  git -C "$wt" add -f node_modules/x/a.js
  git -C "$wt" commit -qm vendored
  git -C "$wt" push -q origin HEAD:refs/heads/vendored
  mkdir -p "$TEST_DIR/apps/app/node_modules/x"
  echo main > "$TEST_DIR/apps/app/node_modules/x/a.js"
  age_built "$wt"
  age "$TEST_DIR/apps/app/node_modules" 30
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/node_modules/x/a.js" ]
  [ ! -e "$wt/target" ]
  [ -f "$TEST_DIR/apps/app/node_modules/x/a.js" ]
}

# Use synthetic process lists on both platforms.
stub_lsof() {
  mkdir -p "$TEST_DIR/stub"
  printf '#!/bin/bash\n%s\n' "$1" > "$TEST_DIR/stub/lsof"
  chmod +x "$TEST_DIR/stub/"*
  export PATH="$TEST_DIR/stub:$PATH"
}

@test "a manual run keeps a worktree with a file held open" {
  local wt="$TEST_DIR/wt/open"
  make_built_worktree "$wt"
  age_built "$wt"
  stub_lsof "echo n$(cd "$wt" && pwd -P)/node_modules/x/a.js"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/node_modules/x/a.js" ]
  [ -d "$wt/target" ]
}

@test "a manual run deletes no scratch when the folders in use cannot be read" {
  local wt="$TEST_DIR/wt/unknown"
  make_built_worktree "$wt"
  age_built "$wt"
  stub_lsof "echo n/nonexistent; exit 2"
  run "$SCRIPT"
  [[ "$output" == *"active working directories could not be checked"* ]]
  [ -f "$wt/node_modules/x/a.js" ]
}

@test "the low-space run clears package caches once a week, a plain run never" {
  mkdir -p "$TEST_DIR/stub"
  printf '#!/bin/bash\necho header\necho "vol 0 0 1000 0%% /"\n' > "$TEST_DIR/stub/df"
  printf '#!/bin/bash\necho "$*" >> "%s/cleanup.log"\n' "$TEST_DIR" > "$TEST_DIR/stub/cleanup-stub"
  chmod +x "$TEST_DIR/stub/"*
  export PATH="$TEST_DIR/stub:$PATH" AGENT_SCRATCH_CLEANUP="$TEST_DIR/stub/cleanup-stub"
  run "$SCRIPT"
  [ ! -e "$TEST_DIR/cleanup.log" ]
  run "$SCRIPT" --low-space
  [ "$status" -eq 0 ]
  run "$SCRIPT" --low-space
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/cleanup.log")" = "--caches" ]
}

# Each test below leaves one guard as the only thing that keeps the folder.
# A second folder that must go shows that the step did run.

@test "an unreadable folder keeps its worktree and does not stop the run" {
  local bad="$TEST_DIR/wt/aaa-unreadable" good="$TEST_DIR/wt/good"
  make_built_worktree "$bad"
  make_built_worktree "$good"
  mkdir "$bad/sealed"
  age_built "$TEST_DIR/wt"
  chmod 000 "$bad/sealed"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"agent-scratch-prune: freed"* ]]
  [ -f "$bad/node_modules/x/a.js" ]
  [ ! -e "$good/node_modules" ]
}

@test "a du error does not fail a size lookup" {
  mkdir -p "$TEST_DIR/stub" "$TEST_DIR/d"
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/stub/du"
  chmod +x "$TEST_DIR/stub/du"
  PATH="$TEST_DIR/stub:$PATH" run /bin/bash -c 'source "$1"; set -euo pipefail; kb="$(_kb "$2")"; echo "kb=$kb"' _ "$SCRIPT" "$TEST_DIR/d"
  [ "$status" -eq 0 ]
  [ "$output" = "kb=0" ]
}

@test "keeps build output in the applied checkout" {
  local applied="$TEST_DIR/apps/app-applied" other="$TEST_DIR/wt/other"
  make_built_worktree "$applied"
  make_built_worktree "$other"
  age_built "$TEST_DIR/wt"
  age "$applied" 3
  stub_chezmoi "$applied"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$applied/node_modules/x/a.js" ]
  [ ! -e "$other/node_modules" ]
}

@test "keeps a build folder that was just written" {
  local wt="$TEST_DIR/wt/building"
  make_built_worktree "$wt"
  age_built "$wt"
  echo new > "$wt/target/new.o"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/target/new.o" ]
  [ ! -e "$wt/node_modules" ]
}

@test "keeps an ignored .venv without pyvenv.cfg and a cache that is not a Cargo target" {
  local wt="$TEST_DIR/wt/markers"
  make_built_worktree "$wt"
  printf '%s\n' '.venv/' 'tool-cache/' >> "$TEST_DIR/apps/app/.git/info/exclude"
  mkdir -p "$wt/.venv" "$wt/tool-cache"
  echo mine > "$wt/.venv/notes"
  touch "$wt/tool-cache/CACHEDIR.TAG"
  age_built "$wt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/.venv/notes" ]
  [ -f "$wt/tool-cache/CACHEDIR.TAG" ]
  [ ! -e "$wt/node_modules" ]
}

@test "an empty lsof answer deletes no scratch" {
  local wt="$TEST_DIR/wt/unknown"
  make_built_worktree "$wt"
  age_built "$wt"
  stub_lsof "exit 1"
  run "$SCRIPT"
  [[ "$output" == *"active working directories could not be checked"* ]]
  [ -f "$wt/node_modules/x/a.js" ]
}

@test "keeps a worktree a program was started from, and never prints the process list" {
  local used="$TEST_DIR/wt/used" other="$TEST_DIR/wt/other"
  make_built_worktree "$used"
  make_built_worktree "$other"
  age_built "$TEST_DIR/wt"
  stub_lsof "echo n/nonexistent"
  printf '#!/bin/bash\necho "%s/.venv/bin/python -m server --token made-up-value"\n' \
    "$(cd "$used" && pwd -P)" > "$TEST_DIR/stub/ps"
  chmod +x "$TEST_DIR/stub/ps"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$used/node_modules/x/a.js" ]
  [ -d "$used/target" ]
  [ ! -e "$other/node_modules" ]
  [[ "$output" != *"made-up-value"* ]]
}

@test "a nested repo keeps its tracked and unfinished files" {
  local wt="$TEST_DIR/wt/outer" nested
  make_built_worktree "$wt"
  printf '%s\n' 'nested/' >> "$TEST_DIR/apps/app/.git/info/exclude"
  git clone -q -b main "$TEST_DIR/app-remote.git" "$wt/nested/tracked"
  mkdir -p "$wt/nested/tracked/node_modules"
  echo vendored > "$wt/nested/tracked/node_modules/v.js"
  git -C "$wt/nested/tracked" add -f node_modules/v.js
  git -C "$wt/nested/tracked" commit -qm vendored
  git -C "$wt/nested/tracked" push -q origin HEAD:refs/heads/nested-vendored
  git clone -q -b main "$TEST_DIR/app-remote.git" "$wt/nested/dirty"
  echo 'node_modules/' >> "$wt/nested/dirty/.git/info/exclude"
  mkdir -p "$wt/nested/dirty/node_modules"
  echo built > "$wt/nested/dirty/node_modules/b.js"
  echo edit >> "$wt/nested/dirty/f"
  age_built "$wt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/nested/tracked/node_modules/v.js" ]
  [ -f "$wt/nested/dirty/node_modules/b.js" ]
  [ ! -e "$wt/node_modules" ]
}

@test "no weekly cache stamp when the cache clearing failed" {
  mkdir -p "$TEST_DIR/stub"
  printf '#!/bin/bash\necho header\necho "vol 0 0 1000 0%% /"\n' > "$TEST_DIR/stub/df"
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/stub/cleanup-stub"
  chmod +x "$TEST_DIR/stub/"*
  export PATH="$TEST_DIR/stub:$PATH" AGENT_SCRATCH_CLEANUP="$TEST_DIR/stub/cleanup-stub"
  run "$SCRIPT" --low-space
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.local/share/dotfiles/package-caches-cleared" ]
}

# A clone inside a finished worktree's .venv, as `pip install -e git+...` makes.
make_clone_in_venv() {
  make_built_worktree "$1"
  echo '.venv/' >> "$TEST_DIR/apps/app/.git/info/exclude"
  mkdir -p "$1/.venv/src"
  touch "$1/.venv/pyvenv.cfg"
  git clone -q -b main "$TEST_DIR/app-remote.git" "$1/.venv/src/foo"
}

@test "keeps a .venv that holds a clone with an uncommitted edit" {
  local wt="$TEST_DIR/wt/editable"
  make_clone_in_venv "$wt"
  echo edit >> "$wt/.venv/src/foo/f"
  age_built "$wt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q edit "$wt/.venv/src/foo/f"
  [ ! -e "$wt/node_modules" ]
}

@test "keeps a .venv that holds a clone with an unpushed commit" {
  local wt="$TEST_DIR/wt/unpushed-inside"
  make_clone_in_venv "$wt"
  echo work > "$wt/.venv/src/foo/g"
  git -C "$wt/.venv/src/foo" add g
  git -C "$wt/.venv/src/foo" commit -qm local
  age_built "$wt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/.venv/src/foo/g" ]
  [ ! -e "$wt/node_modules" ]
}

@test "scratch build output keeps a .venv that holds an edited clone" {
  make_built_worktree "$TEST_DIR/wt/seed"
  local proj="$STATE/run.Ab3xYz/proj"
  mkdir -p "$proj/.venv/src" "$proj/node_modules/x"
  touch "$proj/.venv/pyvenv.cfg"
  git clone -q -b main "$TEST_DIR/app-remote.git" "$proj/.venv/src/foo"
  echo edit >> "$proj/.venv/src/foo/f"
  age "$STATE/run.Ab3xYz" 3
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q edit "$proj/.venv/src/foo/f"
  [ ! -e "$proj/node_modules" ]
}

@test "keeps files the outer repo tracks under a nested git folder" {
  local wt="$TEST_DIR/wt/inner-git"
  make_built_worktree "$wt"
  mkdir -p "$wt/vendor/node_modules"
  echo doc > "$wt/vendor/readme"
  echo vendored > "$wt/vendor/node_modules/v.js"
  git -C "$wt" add vendor/readme
  git -C "$wt" add -f vendor/node_modules/v.js
  git -C "$wt" commit -qm vendor
  git -C "$wt" push -q origin HEAD:refs/heads/outer-vendor
  git init -q -b main "$wt/vendor"
  echo 'node_modules/' >> "$wt/vendor/.git/info/exclude"
  git -C "$wt/vendor" add readme
  git -C "$wt/vendor" commit -qm inner
  git -C "$wt/vendor" remote add origin "$TEST_DIR/app-remote.git"
  git -C "$wt/vendor" push -q origin HEAD:refs/heads/inner
  age_built "$wt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/vendor/node_modules/v.js" ]
  [ ! -e "$wt/node_modules" ]
}

# Replace the process list with a ps that runs the body in $1.
stub_ps() {
  printf '#!/bin/bash\n%s\n' "$1" > "$TEST_DIR/stub/ps"
  chmod +x "$TEST_DIR/stub/ps"
}

# Linux reads the calling worker's environment. macOS gets synthetic ps output.
stub_fnm_ps() {
  stub_ps 'case "$*" in
    *pid=*) echo "$PPID"; echo 99999999; echo hit >> "$HOME/calls" ;;
    *-axEww*) echo "program PATH=${FNM_TEST_PATH:-/bin}:private-marker" ;;
    *) echo idle ;;
  esac'
}

@test "fnm keeps an inherited PATH and links named by both snapshot formats" {
  local dir="$STATE/fnm_multishells"
  mkdir -p "$dir" "$HOME/.claude/shell-snapshots" "$HOME/.codex/shell_snapshots"
  for pid in 71 72 73 74; do ln -s missing "$dir/${pid}_1000"; done
  touch -h -t 202001010000 "$dir"/*
  printf 'export PATH="%s/bin"\n' "$dir/72_1000" > "$HOME/.claude/shell-snapshots/a file"
  printf 'export FNM_MULTISHELL_PATH=%s\n' "$dir/73_1000" > "$HOME/.codex/shell_snapshots/b"
  stub_fnm_ps
  FNM_TEST_PATH="$dir/71_1000/bin" PATH="$PATH:$dir/71_1000/bin:private-marker" run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *private-marker* ]]
  [ -L "$dir/71_1000" ]
  [ -L "$dir/72_1000" ]
  [ -L "$dir/73_1000" ]
  [ ! -L "$dir/74_1000" ]
}

@test "fnm reads macOS environment output in memory and fails closed without PATH" {
  stub_ps 'case "$*" in
    "-axEww -o command=") echo "tool $FIELD=/state/fnm_multishells/71_1000/bin:private-marker" ;;
    *) exit 1 ;;
  esac'
  run python3 - "$BATS_TEST_DIRNAME/../lib/scratch-prune.py" <<'PY'
import os, runpy, sys
references = runpy.run_path(sys.argv[1])["fnm_references"]
sys.platform = "darwin"
os.environ["FIELD"] = "PATH"
assert references({42}) == {"71_1000"}
os.environ["FIELD"] = "MYPATH"
try:
    references({42})
except ValueError:
    pass
else:
    raise AssertionError("accepted an incomplete process snapshot")
PY
  [ "$status" -eq 0 ]
  [[ "$output" != *private-marker* ]]
}

@test "fnm keeps all links when environments lack PATH or a snapshot cannot be read" {
  local dir="$STATE/fnm_multishells"
  mkdir -p "$dir"
  ln -s missing "$dir/71_1000"
  touch -h -t 202001010000 "$dir/71_1000"
  stub_ps 'case "$*" in *pid=*) echo 99999999 ;; *) echo MYPATH=private-marker ;; esac'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$dir/71_1000" ]
  [[ "$output" != *private-marker* ]]
  stub_fnm_ps
  mkdir -p "$HOME/.codex/shell_snapshots"
  ln -s missing "$HOME/.codex/shell_snapshots/unreadable"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$dir/71_1000" ]
}

@test "fnm keeps links younger than 72 hours" {
  local dir="$STATE/fnm_multishells"
  mkdir -p "$dir"
  ln -s missing "$dir/71_1000"
  python3 - "$dir/71_1000" <<'PY'
import os, sys, time
stamp = time.time() - 48 * 3600
os.utime(sys.argv[1], (stamp, stamp), follow_symlinks=False)
PY
  stub_fnm_ps
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$dir/71_1000" ]
}

@test "fnm dry run and cleanup keep live or reused PIDs, fresh links and other entries" {
  local dir="$STATE/fnm_multishells" odd=$'73_1000\n'
  mkdir -p "$dir/74_1000"
  touch "$dir/75_1000" "$HOME/target"
  ln -s "$HOME/target" "$dir/71_1000"
  ln -s missing "$dir/99999999_1000"
  ln -s missing "$dir/$odd"
  ln -s missing "$dir/76_1000.extra"
  touch -h -t 202001010000 "$dir"/*
  ln -s missing "$dir/77_1000"
  stub_fnm_ps
  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] would remove 1 fnm"* ]]
  [ -L "$dir/71_1000" ]
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -L "$dir/71_1000" ]
  [ -f "$HOME/target" ]
  [ -L "$dir/99999999_1000" ]
  [ -L "$dir/$odd" ]
  [ -d "$dir/74_1000" ]
  [ -f "$dir/75_1000" ]
  [ -L "$dir/76_1000.extra" ]
  [ -L "$dir/77_1000" ]
}

@test "fnm uses alternate roots even above the disk threshold and skips unsafe snapshots" {
  export XDG_STATE_HOME="$HOME/custom state" XDG_RUNTIME_DIR="$HOME/run"
  export FNM_MULTISHELL_PATH="$HOME/other/fnm_multishells/42_1000"
  local root
  for root in "$XDG_STATE_HOME" "$XDG_RUNTIME_DIR" "$HOME/other"; do
    mkdir -p "$root/fnm_multishells"
    ln -s missing "$root/fnm_multishells/71_1000"
    touch -h -t 202001010000 "$root/fnm_multishells/71_1000"
  done
  printf '#!/bin/bash\necho header\necho "vol 0 0 200000000 0%% /"\n' > "$TEST_DIR/stub/df"
  chmod +x "$TEST_DIR/stub/df"
  stub_ps 'echo 42; echo broken'
  run "$SCRIPT" --low-space
  [ "$status" -eq 0 ]
  [ -L "$HOME/other/fnm_multishells/71_1000" ]
  stub_fnm_ps
  run "$SCRIPT" --low-space
  [ "$status" -eq 0 ]
  for root in "$XDG_STATE_HOME" "$XDG_RUNTIME_DIR" "$HOME/other"; do
    [ ! -L "$root/fnm_multishells/71_1000" ]
  done
}

@test "fnm never follows a linked root or prunes an unrelated parent" {
  mkdir "$HOME/other"
  ln -s "$HOME/other" "$STATE/fnm_multishells"
  export FNM_MULTISHELL_PATH="$HOME/other/42_1000"
  ln -s missing "$HOME/other/71_1000"
  touch -h -t 202001010000 "$HOME/other/71_1000"
  stub_ps 'echo 42'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$HOME/other/71_1000" ]
}

make_fnm_links() {
  python3 - "$STATE/fnm_multishells" "$1" <<'PY'
import os, sys
os.mkdir(sys.argv[1])
os.chdir(sys.argv[1])
for i in range(int(sys.argv[2])):
    name = f"71_{1000000000000 + i}"
    os.symlink("missing", name)
    os.utime(name, (1, 1), follow_symlinks=False)
PY
}

@test "fnm resumes after the caller stops between batches" {
  make_fnm_links 10000
  stub_fnm_ps
  python3 - "$SCRIPT" "$STATE/fnm_multishells" <<'PY'
import os, subprocess, sys, time
with subprocess.Popen([sys.argv[1], "--weekly"]) as job:
    deadline = time.monotonic() + 15
    try:
        while len(os.listdir(sys.argv[2])) == 10000 and time.monotonic() < deadline:
            time.sleep(0.01)
    finally:
        job.terminate()
        job.wait(timeout=10)
assert 0 < len(os.listdir(sys.argv[2])) < 10000
PY
  run "$SCRIPT" --weekly
  [ "$status" -eq 0 ]
  rmdir "$STATE/fnm_multishells"
}

@test "fnm streams 50000 links with one PID snapshot in under 60 seconds" {
  make_fnm_links 50000
  stub_fnm_ps
  local start=$SECONDS
  run "$SCRIPT" --weekly
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed 50000 fnm"* ]]
  [ "$(cat "$HOME/calls")" = hit ]
  rmdir "$STATE/fnm_multishells"
  [ "$((SECONDS - start))" -lt 60 ]
}

@test "deletes no scratch when ps fails" {
  local wt="$TEST_DIR/wt/ps-fails"
  make_built_worktree "$wt"
  age_built "$wt"
  stub_lsof "echo n/nonexistent"
  stub_ps "echo something; exit 1"
  run "$SCRIPT"
  [[ "$output" == *"active working directories could not be checked"* ]]
  [ -f "$wt/node_modules/x/a.js" ]
}

@test "deletes no scratch when ps returns nothing" {
  local wt="$TEST_DIR/wt/ps-empty"
  make_built_worktree "$wt"
  age_built "$wt"
  stub_lsof "echo n/nonexistent"
  stub_ps "exit 0"
  run "$SCRIPT"
  [[ "$output" == *"active working directories could not be checked"* ]]
  [ -f "$wt/node_modules/x/a.js" ]
}

@test "a command line with the path through the wt symlink keeps the worktree" {
  local used="$TEST_DIR/wt.noindex/used" other="$TEST_DIR/wt.noindex/other"
  make_built_worktree "$used"
  make_built_worktree "$other"
  age_built "$TEST_DIR/wt.noindex"
  stub_lsof "echo n/nonexistent"
  stub_ps "echo node $(cd "$TEST_DIR" && pwd -P)/wt/used/server.js"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$used/node_modules/x/a.js" ]
  [ ! -e "$other/node_modules" ]
}

# A temp folder reached through a symlink, with two old entries.
make_linked_tmp() {
  mkdir -p "$TMPD/used" "$TMPD/other"
  echo x > "$TMPD/used/f"
  echo x > "$TMPD/other/f"
  age "$TMPD" 5
  ln -s "$TMPD" "$TEST_DIR/tmp-link"
  export AGENT_SCRATCH_TMP_DIR="$TEST_DIR/tmp-link"
  stub_lsof "echo n/nonexistent"
}

@test "a command line with the unresolved path keeps a temp entry" {
  make_linked_tmp
  stub_ps "echo $TEST_DIR/tmp-link/used/bin/run"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TMPD/used/f" ]
  [ ! -e "$TMPD/other" ]
}

@test "a command line with the resolved path keeps a temp entry" {
  # A .noindex name, so the wt symlink rewrite cannot also match this path.
  TMPD="$TEST_DIR/T.noindex"
  make_linked_tmp
  stub_ps "echo $(cd "$TMPD" && pwd -P)/used/bin/run"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TMPD/used/f" ]
  [ ! -e "$TMPD/other" ]
}

@test "an unreadable folder in a Codex worktree root does not stop the run" {
  mkdir -p "$WT_ROOT/aaa/sealed"
  chmod 000 "$WT_ROOT/aaa/sealed"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"agent-scratch-prune: freed"* ]]
}

@test "keeps a folder git does not ignore, even where status hides it" {
  local wt="$TEST_DIR/wt/hidden"
  make_built_worktree "$wt"
  git -C "$TEST_DIR/apps/app" config status.showUntrackedFiles no
  mkdir -p "$wt/sub/node_modules"
  echo mine > "$wt/sub/node_modules/keep.js"
  printf '%s\n' '!sub/node_modules/' >> "$TEST_DIR/apps/app/.git/info/exclude"
  age_built "$wt"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/sub/node_modules/keep.js" ]
  [ ! -e "$wt/node_modules" ]
}

# A worktree with a clone inside .venv, next to one without. Both are 10 days
# old, so only the clone's own work can keep the first one.
make_old_worktrees_with_clone() {
  local work="$1" wt="$2" plain="$3"
  make_clone_in_venv "$wt"
  make_built_worktree "$plain"
  if [ "$work" = edit ]; then
    echo edit >> "$wt/.venv/src/foo/f"
  else
    echo work > "$wt/.venv/src/foo/g"
    git -C "$wt/.venv/src/foo" add g
    git -C "$wt/.venv/src/foo" commit -qm local
  fi
  age "$wt" 10
  age "$plain" 10
  age "$TEST_DIR/apps/app" 10
}

@test "keeps an agent worktree whose .venv holds an edited clone" {
  export AGENT_SCRATCH_REPO_ROOTS=""
  local wt="$WT_ROOT/held/repo" plain="$WT_ROOT/plain/repo"
  make_old_worktrees_with_clone edit "$wt" "$plain"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q edit "$wt/.venv/src/foo/f"
  [ ! -e "$plain" ]
}

@test "keeps an agent worktree whose .venv holds an unpushed clone" {
  export AGENT_SCRATCH_REPO_ROOTS=""
  local wt="$WT_ROOT/held/repo" plain="$WT_ROOT/plain/repo"
  make_old_worktrees_with_clone commit "$wt" "$plain"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/.venv/src/foo/g" ]
  [ ! -e "$plain" ]
}

@test "keeps a repo worktree whose .venv holds an edited clone" {
  local wt="$TEST_DIR/wt/held" plain="$TEST_DIR/wt/plain"
  make_old_worktrees_with_clone edit "$wt" "$plain"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -q edit "$wt/.venv/src/foo/f"
  [ ! -e "$plain" ]
}

@test "keeps a repo worktree whose .venv holds an unpushed clone" {
  local wt="$TEST_DIR/wt/held" plain="$TEST_DIR/wt/plain"
  make_old_worktrees_with_clone commit "$wt" "$plain"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$wt/.venv/src/foo/g" ]
  [ ! -e "$plain" ]
}

@test "bulk dry run matches the old scan and starts at most 50 processes per thousand entries" {
  [ "$OSTYPE" = linux-gnu ] || skip "Linux strace"
  # Freeze the two functions from 79db76a9 for a small reference sample.
  cat > "$TEST_DIR/reference" <<'SH'
source "$1"
_settings
DRY_RUN=true
_read_active_paths
_tmp_scan() {
  # Marker paths end in /.git, distinct from the two numeric stat fields.
  find "$1" \( ! -name .git -o -print \) \
    \( -type f -o -type l \) -exec stat -f '%m %b' {} + 2>/dev/null \
    | awk -v cut="$2" '/\/\.git$/ { prefix = "git:"; next }
        { n++; if ($1 > cut) r = 1; b += $2 }
        END { if (r) print "recent"; else if (n == 0) print "empty"; else print prefix int(b / 2) }'
}

prune_old_tmp() {
  local entry scan cutoff
  [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ] || return 0
  cutoff=$(($(date +%s) - TMP_IDLE_DAYS * 86400))
  for entry in "$TMP_DIR"/* "$TMP_DIR"/.[!.]*; do
    [ -e "$entry" ] && [ ! -L "$entry" ] || continue
    [ -f "$entry" ] || [ -d "$entry" ] || continue
    case "${entry##*/}" in
      com.* | .com.* | TemporaryItems) continue ;;
    esac
    scan="$(_tmp_scan "$entry" "$cutoff")" || continue
    # "empty": a folder with no files may be a tool's fresh work area.
    case "$scan" in
      recent | empty | "") continue ;;
      git:*)
        _scratch_safe_to_remove "$entry" "$TMP_IDLE_DAYS" || continue
        scan="${scan#git:}"
        ;;
    esac
    _remove "old temp entry" "$entry" "$scan"
  done
}

prune_old_tmp
SH
  stub_lsof 'cat "$HOME/open"'
  python3 - "$SCRIPT" "$TEST_DIR" 2>&3 <<'PY'
import os, pathlib, re, subprocess, sys
script, base = sys.argv[1], pathlib.Path(sys.argv[2])
root = base / "T"
def populate(start, stop):
    with (base / "home/open").open("a") as opened:
        for i in range(start, stop):
            for name in ("old", "recent", "held", "com.app", ".com.app", "dir"):
                path = root / f"{name}-{i}"
                if name in ("dir", "held"):
                    path.mkdir()
                    path /= "nested"
                path.touch()
                if name == "held":
                    print("n" + str(path.resolve()), file=opened)
                if name != "recent":
                    os.utime(path, (1, 1))
            (root / f"empty-{i}").mkdir()
            (root / f"link-{i}").symlink_to(root / f"old-{i}")

def measure(args):
    log = base / "forks"
    text = subprocess.check_output(["strace", "-f", "-qq", "-e", "trace=clone,clone3,fork,vfork",
                                    "-o", str(log), *args], text=True, timeout=100)
    count = len(re.findall(r"= [1-9]\d*\s*$", log.read_text(), re.M))
    names = re.findall(r"old temp entry: .*/([^/]+) \(", text)
    return sorted(names), count

populate(0, 1)
sample, before = measure(["/bin/bash", str(base / "reference"), script])
assert sample == ["dir-0", "old-0"] and before > 8 * 0.05, (sample, before)
populate(1, 5000)
names, after = measure([script, "--dry-run"])
assert names == sorted(name[:-1] + str(i) for i in range(5000) for name in sample)
print(f"# reference {before} starts for 8 entries, grouped {after} for 40000", file=sys.stderr)
assert 0 < after <= 2000, after
PY
}

@test "a refresh keeps newly open entries and fails closed on an incomplete list" {
  touch "$TMPD/held" "$TMPD/other"
  age "$TMPD" 5
  stub_lsof 'if [ -e "$HOME/seen" ]; then
    echo "n$AGENT_SCRATCH_TMP_DIR/held"
    exit "${REFRESH_STATUS:-0}"
  fi
  touch "$HOME/seen"
  echo n/nonexistent'
  REFRESH_STATUS=1 run "$SCRIPT"
  [ -f "$TMPD/other" ]
  rm -f "$HOME/seen"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TMPD/held" ]
  [ ! -e "$TMPD/other" ]
}

@test "a nested write during refresh and a reserved temp folder both stay" {
  mkdir -p "$TMPD/dir/deep" "$TMPD/TemporaryItems"
  touch "$TMPD/dir/deep/file" "$TMPD/TemporaryItems/state" "$TMPD/old"
  age "$TMPD" 5
  stub_lsof 'if [ -f "$HOME/seen" ]; then
    echo new >> "$AGENT_SCRATCH_TMP_DIR/dir/deep/file"
  fi
  touch "$HOME/seen"
  echo n/nonexistent'
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -Fx new "$TMPD/dir/deep/file"
  [ -f "$TMPD/TemporaryItems/state" ]
  [ ! -e "$TMPD/old" ]
  [[ "$output" == *"2 temp entries left"* ]]
}

@test "one lock covers dry runs and scheduled jobs and a timeout leaves work for next time" {
  touch "$TMPD/old"
  age "$TMPD" 5
  stub_lsof 'touch "$HOME/started"; exec sleep 30'
  AGENT_SCRATCH_TIMEOUT_SECONDS=3 "$SCRIPT" --dry-run > "$TEST_DIR/log" &
  local job=$!
  for _ in {1..50}; do [ ! -f "$HOME/started" ] || break; sleep 0.04; done
  run "$SCRIPT" --weekly
  [[ "$output" == *"already running"* ]]
  wait "$job"
  grep -F '1 temp entries left' "$TEST_DIR/log"
  stub_lsof 'echo n/nonexistent'
  run "$SCRIPT" --dry-run
  [[ "$output" == *"would remove old temp entry"* ]]
}

@test "lsof warnings at startup or refresh and partial filtering keep the batch" {
  touch "$TMPD/old"
  age "$TMPD" 5
  stub_lsof 'echo n/nonexistent
  if [ -f "$HOME/seen" ] || [ "$WHEN" = start ]; then
    echo "WARNING: Output information may be incomplete." >&2
  fi
  touch "$HOME/seen"'
  for when in start refresh; do
    rm -f "$HOME/seen"
    WHEN="$when" run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -e "$TMPD/old" ]
  done
  stub_lsof 'echo n/nonexistent'
  printf '#!/bin/bash\ncat\nexit 1\n' > "$TEST_DIR/stub/sort"
  chmod +x "$TEST_DIR/stub/sort"
  run "$SCRIPT"
  [[ "$output" == *"active working directories could not be checked"* ]]
  [ -e "$TMPD/old" ]
}

@test "a command through the alias of a temp root ending in .noindex keeps its entry" {
  TMPD="$TEST_DIR/T.noindex"
  make_linked_tmp
  stub_ps "echo $TEST_DIR/T/used/bin/run"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TMPD/used/f" ]
  [ ! -e "$TMPD/other" ]
}

@test "a nonzero offset visits the tail first and wraps around" {
  touch "$TMPD/a" "$TMPD/b" "$TMPD/c"
  age "$TMPD" 5
  printf '%020d' 2 > "$HOME/.dotfiles-scratch-prune.flock"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"/c ("*"/a ("*"/b ("* ]]
  [ ! -s "$HOME/.dotfiles-scratch-prune.flock" ]
}

@test "an interruption after .git disappears leaves recognizable private trash" {
  make_worktree seed
  git clone -q -b main "$TEST_DIR/remote.git" "$TMPD/clone"
  age "$TMPD" 40
  cat > "$TEST_DIR/sitecustomize.py" <<'PY'
import os, pathlib, shutil
original = shutil.rmtree
def interrupted(path, *args, **kwargs):
    marker = pathlib.Path(path) / ".git"
    if marker.is_dir():
        original(marker)
        os._exit(9)
    return original(path, *args, **kwargs)
shutil.rmtree = interrupted
PY
  PYTHONPATH="$TEST_DIR" run "$SCRIPT"
  [ "$status" -ne 0 ]
  [ ! -e "$TMPD/clone" ]
  local trash=("$TMPD"/.agent-scratch-trash-*)
  [ -f "${trash[0]}/entry/f" ]
  [ ! -e "${trash[0]}/entry/.git" ]
  touch "$TMPD/other"
  age "$TMPD" 40
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "${trash[0]}/entry/f" ]
  [ ! -e "$TMPD/other" ]
}

@test "a deletion crossing the deadline finishes and the next one waits" {
  mkdir "$TMPD/a" "$TMPD/b"
  touch "$TMPD/a/file" "$TMPD/b/file"
  age "$TMPD" 5
  cat > "$TEST_DIR/sitecustomize.py" <<'PY'
import shutil, time
original = shutil.rmtree
def slow(*args, **kwargs):
    time.sleep(4)
    return original(*args, **kwargs)
shutil.rmtree = slow
PY
  PYTHONPATH="$TEST_DIR" AGENT_SCRATCH_TIMEOUT_SECONDS=3 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$TMPD/a" ]
  [ -f "$TMPD/b/file" ]
  [[ "$output" == *"1 temp entries left"* ]]
}

@test "a replacement during the last scan and foreign owners at either depth stay" {
  mkdir "$TMPD/race" "$TMPD/foreign" "$TMPD/mixed" "$TEST_DIR/new"
  touch "$TMPD/race/file" "$TMPD/foreign/file" "$TMPD/mixed/file" "$TMPD/old" "$TEST_DIR/new/file"
  age "$TMPD" 5
  age "$TEST_DIR/new" 5
  cat > "$TEST_DIR/sitecustomize.py" <<'PY'
import os, types
original = os.lstat
seen = 0
root = os.path.realpath(os.environ["AGENT_SCRATCH_TMP_DIR"])
def inspect(path, *args, **kwargs):
    global seen
    info = original(path, *args, **kwargs)
    if path in (root + "/foreign", root + "/mixed/file"):
        attrs = {k: getattr(info, k) for k in dir(info) if k.startswith("st_")}
        attrs["st_uid"] += 1
        return types.SimpleNamespace(**attrs)
    if path == root + "/race/file":
        seen += 1
        if seen == 2:
            os.rename(root + "/race", root + "/../original")
            os.rename(root + "/../new", root + "/race")
    return info
os.lstat = inspect
PY
  PYTHONPATH="$TEST_DIR" run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TEST_DIR/original/file" ]
  [ -f "$TMPD/race/file" ]
  [ -f "$TMPD/foreign/file" ]
  [ -f "$TMPD/mixed/file" ]
  [ ! -e "$TMPD/old" ]
}

@test "a swap at rename preserves the changed entry and the reopened name" {
  echo checked > "$TMPD/item"
  age "$TMPD" 5
  cat > "$TEST_DIR/sitecustomize.py" <<'PY'
import os, pathlib
root = pathlib.Path(os.environ["AGENT_SCRATCH_TMP_DIR"])
rename = os.rename
def swap(src, dst, **kwargs):
    if src != "item":
        return rename(src, dst, **kwargs)
    rename(root / "item", root.parent / "checked")
    (root / "item").write_text("replacement")
    rename(src, dst, **kwargs)
    (root / "item").write_text("reopened")
os.rename = swap
PY
  PYTHONPATH="$TEST_DIR" run "$SCRIPT"
  [ "$status" -eq 0 ]
  grep -Fx checked "$TEST_DIR/checked"
  grep -Fx reopened "$TMPD/item"
  local trash=("$TMPD"/.agent-scratch-trash-*)
  grep -Fx replacement "${trash[0]}/entry"
}

@test "a late worker inherits only the unused time despite a process-local clock origin" {
  # Run just the supervisor and a delayed budget probe. Simulate the old
  # Mac interpreter starting its monotonic counter at worker startup.
  export PRUNE_LIB="$BATS_TEST_DIRNAME/../lib/scratch-prune.py"
  cat > "$TEST_DIR/delayed" <<'SH'
agent_scratch_prune_main() {
  sleep 1
  python3 - <<'PY'
import os, runpy, time
worker = runpy.run_path(os.environ["PRUNE_LIB"])
time.monotonic = lambda: 0.0
left = worker["remaining"]()
assert 0 < left < 9.5, left
print("shared deadline")
PY
}
SH
  AGENT_SCRATCH_TIMEOUT_SECONDS=10 run python3 "$PRUNE_LIB" run "$TEST_DIR/delayed"
  [ "$status" -eq 0 ]
  [[ "$output" == *"shared deadline"* ]]
}

@test "a hung checkout status releases the lock and a second run can prune" {
  make_worktree seed
  git clone -q -b main "$TEST_DIR/remote.git" "$TMPD/clone"
  age "$TMPD" 40
  export REAL_GIT
  REAL_GIT="$(command -v git)"
  cat > "$TEST_DIR/stub/git" <<'SH'
#!/bin/bash
case " $* " in
  *" status "*)
    touch "$HOME/check-started"
    sleep 12
    touch "$HOME/check-finished"
    exit 1 ;;
esac
exec "$REAL_GIT" "$@"
SH
  chmod +x "$TEST_DIR/stub/git"
  SECONDS=0
  AGENT_SCRATCH_TIMEOUT_SECONDS=3 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$SECONDS" -lt 9 ]
  [[ "$output" == *"time limit reached"* ]]
  [ -f "$HOME/check-started" ]
  [ ! -e "$HOME/check-finished" ]
  [ -d "$TMPD/clone/.git" ]
  rm "$TEST_DIR/stub/git"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$TMPD/clone" ]
}

@test "a valid path plus an unresolved lsof cwd keeps the batch at startup and refresh" {
  touch "$TMPD/old"
  age "$TMPD" 5
  stub_lsof 'echo n/nonexistent
  if [ -f "$HOME/seen" ] || [ "$WHEN" = start ]; then
    printf "fcwd\\nn(readlink: Permission denied)\\n"
  fi
  touch "$HOME/seen"
  exit 0'
  for when in start refresh; do
    rm -f "$HOME/seen"
    WHEN="$when" run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -f "$TMPD/old" ]
    if [ "$when" = start ]; then
      [[ "$output" == *"active working directories could not be checked"* ]]
    else
      [[ "$output" == *"open paths unknown"* ]]
    fi
  done
}

@test "weekly timeout stops a stalled Git read and the next run takes the lock" {
  make_worktree seed
  git clone -q -b main "$TEST_DIR/remote.git" "$TMPD/clone"
  age "$TMPD" 40
  export REAL_GIT
  REAL_GIT="$(command -v git)"
  cat > "$TEST_DIR/stub/git" <<'SH'
#!/bin/bash
case " $* " in
  *" status "*)
    exec python3 -c 'import fcntl, os, time
f = open(os.path.expanduser("~/reading"), "w")
fcntl.flock(f, fcntl.LOCK_EX)
f.write("started")
f.flush()
time.sleep(15)' ;;
esac
exec "$REAL_GIT" "$@"
SH
  chmod +x "$TEST_DIR/stub/git"
  python3 - "$SCRIPT" "$BATS_TEST_DIRNAME/../lib/work-session-maintenance.py" <<'PY'
import fcntl, pathlib, runpy, sys
weekly = runpy.run_path(sys.argv[2])
try:
    weekly["command"]([sys.argv[1], "--weekly"], 3)
except weekly["StepError"] as error:
    assert str(error) == "time limit reached"
else:
    raise AssertionError("the weekly caller did not time out")
with (pathlib.Path.home() / "reading").open() as probe:
    assert probe.read() == "started"
    fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
PY
  [ -d "$TMPD/clone/.git" ]
  rm "$TEST_DIR/stub/git"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$TMPD/clone" ]
}

setup_model_prune() {
  mkdir -p "$HOME/apps/a/.agents" "$TEST_DIR/man/big"
  echo "keep:1b" > "$HOME/apps/a/.agents/local-models"
  touch "$TEST_DIR/man/big/1b" "$TEST_DIR/current"
  age "$TEST_DIR/man" 40
  cat > "$TEST_DIR/ollama" <<'SH'
#!/bin/bash
if [ "$1" = "${STALL:-}" ]; then
  touch "$HOME/stalled-$1"
  if [ "$1" = rm ]; then sleep 4; else exec sleep 15; fi
fi
case "$1" in
  list)
    printf 'NAME ID SIZE MOD\nbig:1b a 1 GB x\n'
    if [ "${INTERRUPT:-}" = prompt ]; then echo 'big:2b b 2 GB x'; fi ;;
  run) exit 1 ;;
  ps) echo "NAME ID SIZE PROCESSOR UNTIL" ;;
  rm)
    case "${INTERRUPT:-}" in
      signal)
        touch "$HOME/removing"
        kill -KILL "$PPID"
        # Keep the inherited control socket open after the sender dies.
        exec sleep 12 ;;
      error) exit 1 ;;
    esac
    echo "$2" >> "$HOME/removed" ;;
esac
SH
  chmod +x "$TEST_DIR/ollama"
  export LOCAL_MODELS_ROOTS="$HOME/apps" LOCAL_MODELS_OLLAMA="$TEST_DIR/ollama"
  export LOCAL_MODELS_MANIFESTS="$TEST_DIR/man" LOCAL_MODELS_CURRENT="$TEST_DIR/current"
  export LOCAL_MODELS_OPENCODE="$TEST_DIR/none" LOCAL_MODELS_EXTRA="$TEST_DIR/none"
  export LOCAL_MODELS_PRUNE_DAYS=14
}

@test "low space clears due caches before model failure and releases the lock" {
  setup_model_prune
  printf '#!/bin/bash\necho header\necho "vol 0 0 1000 0%% /"\n' > "$TEST_DIR/stub/df"
  export AGENT_SCRATCH_CLEANUP="$TEST_DIR/stub/cleanup-stub"
  printf '#!/bin/bash\necho "$*" >> "$HOME/packages"\n' > "$AGENT_SCRATCH_CLEANUP"
  chmod +x "$TEST_DIR/stub/df" "$AGENT_SCRATCH_CLEANUP"
  local stamp="$HOME/.local/share/dotfiles/package-caches-cleared"
  for failure in signal error prompt; do
    rm -f "$stamp" "$HOME/packages"
    if [ "$failure" = prompt ]; then echo 'big big:2b' > "$LOCAL_MODELS_CURRENT"; fi
    SECONDS=0
    INTERRUPT="$failure" AGENT_SCRATCH_TIMEOUT_SECONDS=4 run gtimeout --kill-after=2 9 "$SCRIPT" --low-space
    [ "$status" -eq 1 ]
    [ "$SECONDS" -lt 8 ]
    [[ "$output" == *"agent-scratch-prune: model cleanup failed"* ]]
    if [ "$failure" = prompt ]; then [[ "$output" == *"test prompt failed"* ]]; fi
    [ "$(cat "$HOME/packages")" = "--caches" ]
    [ -f "$stamp" ]
  done
  [ -e "$HOME/removing" ]
  : > "$LOCAL_MODELS_CURRENT"
  run "$SCRIPT" --low-space
  [ "$status" -eq 0 ]
  grep -Fx big:1b "$HOME/removed"
  [ "$(cat "$HOME/packages")" = "--caches" ]
}

@test "stalled Ollama list and ps release the lock before a working model prune" {
  setup_model_prune
  for stalled in list ps; do
    SECONDS=0
    STALL="$stalled" AGENT_SCRATCH_TIMEOUT_SECONDS=3 run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$SECONDS" -lt 9 ]
    [ -f "$HOME/stalled-$stalled" ]
    [[ "$output" == *"time limit reached"* ]]
    [ ! -e "$HOME/removed" ]
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -Fx big:1b "$HOME/removed"
    rm "$HOME/removed"
  done
  # The same caller timeout must let an actual model removal finish.
  STALL=rm python3 - "$SCRIPT" "$BATS_TEST_DIRNAME/../lib/work-session-maintenance.py" <<'PY'
import runpy, sys
weekly = runpy.run_path(sys.argv[2])
try:
    weekly["command"]([sys.argv[1], "--weekly"], 3)
except weekly["StepError"] as error:
    assert str(error) == "time limit reached"
else:
    raise AssertionError("the weekly caller did not time out")
PY
  grep -Fx big:1b "$HOME/removed"
}

@test "a stalled test prompt ends before the pass limit and counts the models left" {
  setup_model_prune
  echo 'big big:2b' > "$LOCAL_MODELS_CURRENT"
  INTERRUPT=prompt STALL=run AGENT_SCRATCH_TIMEOUT_SECONDS=10 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"time limit reached; 1 model(s) not looked at"* ]]
  [ ! -e "$HOME/removed" ]
}

@test "a command through a nested .noindex alias protects its enclosing temp folder" {
  make_worktree seed
  git clone -q -b main "$TEST_DIR/remote.git" "$TMPD/box.noindex/clone"
  touch "$TMPD/other"
  age "$TMPD" 40
  stub_ps "echo node $TMPD/box/clone/tool"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$TMPD/box.noindex/clone/.git" ]
  [ ! -e "$TMPD/other" ]
}

@test "keeps build output while a program works in its project" {
  local used="$STATE/run.Ab3xYz/used" other="$STATE/run.Ab3xYz/other"
  mkdir -p "$used/node_modules/x" "$other/node_modules/x"
  age "$STATE/run.Ab3xYz" 3
  stub_lsof "echo n$(cd "$used" && pwd -P)"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -d "$used/node_modules/x" ]
  [ ! -e "$other/node_modules" ]
}

@test "keeps what a session entered after the run started" {
  local scratch="$STATE/run.Ab3xYz" wt="$TEST_DIR/apps/app/.claude/worktrees/late"
  make_worktree late
  make_repo_worktree "$wt"
  mkdir -p "$scratch" "$STATE/free.Ab3xYz"
  touch "$scratch/f" "$STATE/free.Ab3xYz/f"
  age "$STATE" 40
  age "$WT_ROOT" 10
  age "$TEST_DIR/main" 10
  age "$TEST_DIR/apps/app" 10
  # Free at the first read; in use at every later one.
  stub_lsof "if [ -e \"\$HOME/seen\" ]; then
    printf 'n%s\\n' '$(cd "$scratch" && pwd -P)' '$(cd "$wt" && pwd -P)' '$(cd "$WT_ROOT/late/repo" && pwd -P)'
  else
    touch \"\$HOME/seen\"
    echo n/nonexistent
  fi"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$scratch/f" ]
  [ -f "$wt/f" ]
  [ -f "$WT_ROOT/late/repo/f" ]
  [ ! -e "$STATE/free.Ab3xYz" ]
}

@test "keeps a temp folder that was unpacked or moved in today" {
  unset AGENT_SCRATCH_CTIME_IDLE_DAYS
  mkdir -p "$TMPD/unpacked"
  echo x > "$TMPD/unpacked/f"
  echo x > "$TMPD/moved.txt"
  age "$TMPD" 10
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$TMPD/unpacked/f" ]
  [ -f "$TMPD/moved.txt" ]
}

@test "temp cleanup keeps an old edit under tracked node_modules" {
  export CLEANUP_TMP_DIR="$TEST_DIR/slash-tmp"
  local repo="$CLEANUP_TMP_DIR/repo"
  git init -q -b main "$repo"
  mkdir -p "$repo/node_modules/x"
  echo original > "$repo/node_modules/x/a.js"
  git -C "$repo" add -f node_modules/x/a.js
  git -C "$repo" commit -qm vendored
  echo edited > "$repo/node_modules/x/a.js"
  age "$repo" 10
  run "$SCRIPT" --tmp-node-modules
  [ "$status" -eq 0 ]
  [ "$(cat "$repo/node_modules/x/a.js")" = edited ]
  [ "$(grep -Fxc 'Kept build output: tracked files present' <<< "$output")" -eq 1 ]
}

@test "cleanup removes /tmp node_modules only when idle and unused" {
  export CLEANUP_TMP_DIR="$TEST_DIR/slash-tmp"
  local idle="$CLEANUP_TMP_DIR/idle" fresh="$CLEANUP_TMP_DIR/fresh" used="$CLEANUP_TMP_DIR/used"
  mkdir -p "$idle/node_modules/x" "$fresh/node_modules/x" "$used/node_modules/x" "$TEST_DIR/stub"
  age "$CLEANUP_TMP_DIR" 10
  echo new > "$fresh/node_modules/x/a.js"
  stub_lsof "echo n$(cd "$used" && pwd -P)"
  local tool
  for tool in brew npm pnpm yarn uv docker fd; do
    printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/stub/$tool"
  done
  chmod +x "$TEST_DIR/stub/"*
  run "$BATS_TEST_DIRNAME/../bin/cleanup"
  [ "$status" -eq 0 ]
  [ ! -e "$idle/node_modules" ]
  [ -d "$fresh/node_modules/x" ]
  [ -d "$used/node_modules/x" ]
}

@test "/tmp node_modules unpacked today stay" {
  unset AGENT_SCRATCH_CTIME_IDLE_DAYS
  export CLEANUP_TMP_DIR="$TEST_DIR/slash-tmp"
  mkdir -p "$CLEANUP_TMP_DIR/app/node_modules/x"
  age "$CLEANUP_TMP_DIR" 10
  run "$SCRIPT" --tmp-node-modules
  [ "$status" -eq 0 ]
  [ -d "$CLEANUP_TMP_DIR/app/node_modules/x" ]
}

@test "a line end in a /tmp name never selects another folder" {
  export CLEANUP_TMP_DIR="$TEST_DIR/slash-tmp"
  local odd="$CLEANUP_TMP_DIR/"$'proj\nz'
  mkdir -p "$CLEANUP_TMP_DIR/proj" "$odd/node_modules/x"
  echo data > "$CLEANUP_TMP_DIR/proj/data"
  age "$CLEANUP_TMP_DIR" 10
  run "$SCRIPT" --tmp-node-modules
  [ "$status" -eq 0 ]
  [ -f "$CLEANUP_TMP_DIR/proj/data" ]
  [ ! -e "$odd/node_modules" ]
}

# The second read of the open paths comes just before the removal. $1 runs then.
change_before_removal() {
  stub_lsof "if [ -e \"\$HOME/seen\" ]; then $1; else touch \"\$HOME/seen\"; fi
  echo n/nonexistent"
}

@test "keeps a /tmp folder that was replaced after the scan" {
  export CLEANUP_TMP_DIR="$TEST_DIR/slash-tmp"
  local nm="$CLEANUP_TMP_DIR/app/node_modules"
  mkdir -p "$nm/x"
  age "$CLEANUP_TMP_DIR" 10
  change_before_removal "[ -e '$TEST_DIR/aside' ] || { mv '$nm' '$TEST_DIR/aside'; mkdir -p '$nm/new'; touch -t 202001010000 '$nm/new' '$nm'; }"
  run "$SCRIPT" --tmp-node-modules
  [ "$status" -eq 0 ]
  [ -d "$nm/new" ]
}

@test "keeps a /tmp folder that was written to after the scan" {
  export CLEANUP_TMP_DIR="$TEST_DIR/slash-tmp"
  local nm="$CLEANUP_TMP_DIR/app/node_modules"
  mkdir -p "$nm/x"
  age "$CLEANUP_TMP_DIR" 10
  change_before_removal "echo new > '$nm/x/late.js'"
  run "$SCRIPT" --tmp-node-modules
  [ "$status" -eq 0 ]
  [ -f "$nm/x/late.js" ]
}
