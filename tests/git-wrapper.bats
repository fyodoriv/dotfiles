#!/usr/bin/env bats

load test_helper

GIT_WRAPPER="$BATS_TEST_DIRNAME/../bin/git"

setup() {
  TEST_DIR="$(mktemp -d)"
  # Keep probe markers out of the real ~/.cache.
  export XDG_CACHE_HOME="$TEST_DIR/cache"
  GIT_STUB="$TEST_DIR/real-git"
  GIT_ARGS="$TEST_DIR/git-args.txt"
  cat > "$GIT_STUB" <<'STUB'
#!/bin/bash
case " $* " in
  *" remote get-url "*)
    printf '%s\n' "git@git.example.corp:tooling/dotfiles.git"
    ;;
  *)
    printf '%s\n' "$*" > "$GIT_ARGS"
    ;;
esac
exit 0
STUB
  chmod +x "$GIT_STUB"
  POLICY_GIT_STUB="$TEST_DIR/policy-git"
  cat > "$POLICY_GIT_STUB" <<'STUB'
#!/bin/bash
case " $* " in
  *" remote get-url "*)
    printf '%s\n' "${FAKE_REMOTE_URL:-}"
    ;;
  *)
    printf '%s\n' "$*" > "$GIT_ARGS"
    ;;
esac
exit 0
STUB
  chmod +x "$POLICY_GIT_STUB"
  export DOTFILES_REAL_GIT="$GIT_STUB"
  export POLICY_GIT_STUB
  export GIT_ARGS
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "agent commit refuses the long hook-skipping flag before Git runs" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit --no-verify -m 'fixture'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Rule 9"* ]]
  [ ! -e "$GIT_ARGS" ]
}

@test "agent commit refuses the short hook-skipping flag before Git runs" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" -C /tmp commit -m 'fixture' -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"Rule 9"* ]]
  [ ! -e "$GIT_ARGS" ]
}

@test "agent commit refuses the command-local disabled hooks path" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" -c core.hooksPath=/dev/null commit
  [ "$status" -eq 1 ]
  [[ "$output" == *"Rule 9"* ]]
  [ ! -e "$GIT_ARGS" ]
}

@test "agent commit refuses the short flag in a group of commit options" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit -an
  [ "$status" -eq 1 ]
  [[ "$output" == *"Rule 9"* ]]
  [ ! -e "$GIT_ARGS" ]
}

@test "managed git-safe routes commit through the same rule" {
  local bin
  bin="$(dirname "$GIT_WRAPPER")"
  run env PATH="$bin:$PATH" AGENT_PUBLIC_WRITE_GUARD=1 GIT_SAFE_BYPASS=0 \
    "$bin/git-safe" commit -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"Rule 9"* ]]
  [ ! -e "$GIT_ARGS" ]
}

@test "agent commits retain normal flags, message text, and explicit paths" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit --allow-empty -m fixture
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = 'commit --allow-empty -m fixture' ]

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit -m --no-verify
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = 'commit -m --no-verify' ]

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit -- --no-verify
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = 'commit -- --no-verify' ]
}

@test "human commit remains a pass-through" {
  run env AGENT_PUBLIC_WRITE_GUARD= CODEX_AGENT= CLAUDE_CODE_SSE_PORT= \
    DEVIN_SESSION_ID= CURSOR_AGENT= WINDSURF_AGENT= "$GIT_WRAPPER" commit -n
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = 'commit -n' ]
}

assert_rule_9() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"Rule 9"* ]]
  [ ! -e "$GIT_ARGS" ]
}

@test "agent push refuses a disabled hooks path even with push approval" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_PUBLIC_WRITE_APPROVAL="command=git push --no-verify remote=origin ref=feature" \
    "$GIT_WRAPPER" -c core.hooksPath=/dev/null push origin feature
  assert_rule_9
}

@test "agent commit refuses an arbitrary hooks directory and repeated overrides" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" -C /tmp -c "CORE.HOOKSPATH=$TEST_DIR" commit
  assert_rule_9
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" \
    -c core.hooksPath=/dev/null -c CORE.HOOKSPATH=.git/hooks commit --verify
  assert_rule_9
}

@test "agent push refuses abbreviated hook skips without approval" {
  for flag in --no-v --no-ve --no-ver --no-veri --no-verif; do
    run env AGENT_PUBLIC_WRITE_GUARD=1 AGENT_PUBLIC_WRITE_APPROVAL= "$GIT_WRAPPER" push "$flag" origin feature
    assert_rule_9
  done
}

@test "agent commit refuses an abbreviated hook skip" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit --no-verif
  assert_rule_9
}

@test "agent push checks indexed config keys after unrelated settings" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GIT_CONFIG_COUNT=2 \
    GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=false \
    GIT_CONFIG_KEY_1=Core.HooksPath GIT_CONFIG_VALUE_1=/dev/null \
    "$GIT_WRAPPER" push origin feature
  assert_rule_9
}

@test "agent writes refuse both Git parameter encodings" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GIT_CONFIG_PARAMETERS="'color.ui=false' 'core.hooksPath=/dev/null'" \
    "$GIT_WRAPPER" commit
  assert_rule_9
  run env AGENT_PUBLIC_WRITE_GUARD=1 GIT_CONFIG_PARAMETERS="'CORE.HOOKSPATH'='some path'" \
    "$GIT_WRAPPER" push origin feature
  assert_rule_9
}

@test "agent writes refuse both config-env spellings" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 HOOKS=/dev/null "$GIT_WRAPPER" --config-env core.hooksPath=HOOKS commit
  assert_rule_9
  run env AGENT_PUBLIC_WRITE_GUARD=1 HOOKS=/dev/null "$GIT_WRAPPER" --config-env=core.hooksPath=HOOKS push origin feature
  assert_rule_9
}

@test "agent hook guard ignores config values, unused keys and read-only calls" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 GIT_CONFIG_COUNT=0 GIT_CONFIG_KEY_0=core.hooksPath \
    GIT_CONFIG_PARAMETERS="'alias.showhooks'='config core.hooksPath'" \
    "$GIT_WRAPPER" -c alias.example=core.hooksPath commit -m --no-verif
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = '-c alias.example=core.hooksPath commit -m --no-verif' ]

  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" -c core.hooksPath=/dev/null status
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = '-c core.hooksPath=/dev/null status' ]
}

@test "agent push keeps unrelated options and config-env values" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 COLOR=false "$GIT_WRAPPER" \
    --config-env color.ui=COLOR push --no-verbose origin feature
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = '--config-env color.ui=COLOR push --no-verbose origin feature' ]
}

@test "the last verification flag wins when an agent restores commit hooks" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" commit --no-verify --verify
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = 'commit --no-verify --verify' ]
}

@test "agent git push --no-verify is blocked without current-session approval" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" push --no-verify origin feature

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored 'git push --no-verify'"* ]]
}

@test "agent git -C push --no-verify is also blocked" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" -C /tmp push --no-verify origin feature

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored 'git push --no-verify'"* ]]
}

@test "agent git push without --no-verify passes through" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 "$GIT_WRAPPER" push origin feature

  [ "$status" -eq 0 ]
  grep -q "push origin feature" "$GIT_ARGS"
}

@test "agent git push to approved public mirror passes through" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    DOTFILES_REAL_GIT="$POLICY_GIT_STUB" \
    FAKE_REMOTE_URL="https://github.com/fyodoriv/agentbrew.git" \
    "$GIT_WRAPPER" -C /tmp push origin feature

  [ "$status" -eq 0 ]
  grep -q -- "-C /tmp push origin feature" "$GIT_ARGS"
}

@test "agent git push to approved public mirror URL passes through" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    DOTFILES_REAL_GIT="$POLICY_GIT_STUB" \
    "$GIT_WRAPPER" push "git@github.com:fyodoriv/dotfiles.git" feature

  [ "$status" -eq 0 ]
  grep -q -- "push git@github.com:fyodoriv/dotfiles.git feature" "$GIT_ARGS"
}

@test "agent git push to another public repository is blocked" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    DOTFILES_REAL_GIT="$POLICY_GIT_STUB" \
    FAKE_REMOTE_URL="https://github.com/fyodoriv/not-approved.git" \
    "$GIT_WRAPPER" -C /tmp push origin feature

  [ "$status" -eq 1 ]
  [[ "$output" == *"unapproved public repository"* ]]
}

@test "agent git push to enterprise remote passes through" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    DOTFILES_REAL_GIT="$POLICY_GIT_STUB" \
    FAKE_REMOTE_URL="git@git.example.corp:tooling/dotfiles.git" \
    "$GIT_WRAPPER" -C /tmp push origin feature

  [ "$status" -eq 0 ]
  grep -q -- "-C /tmp push origin feature" "$GIT_ARGS"
}

@test "agent git push --no-verify passes with exact approval marker" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_PUBLIC_WRITE_APPROVAL="command=git push --no-verify remote=origin ref=feature" \
    "$GIT_WRAPPER" push --no-verify origin feature

  [ "$status" -eq 0 ]
  grep -q "push --no-verify origin feature" "$GIT_ARGS"
}

@test "agent git push --no-verify approval must cover the ref" {
  run env AGENT_PUBLIC_WRITE_GUARD=1 \
    AGENT_PUBLIC_WRITE_APPROVAL="command=git push --no-verify remote=origin ref=other-feature" \
    "$GIT_WRAPPER" push --no-verify origin feature

  [ "$status" -eq 1 ]
  [[ "$output" == *"blocked agent-authored 'git push --no-verify'"* ]]
  [[ "$output" == *"ref=feature"* ]]
}

# ── real-git resolution ─────────────────────────────────────────────────────
#
# An unaccepted Xcode licence leaves /usr/bin/git executable but failing on
# every call. The wrapper must probe each candidate and skip a broken one.
# DOTFILES_SYSTEM_GIT stands in for /usr/bin/git so the tests stay hermetic.

make_git_candidates() {
  BROKEN_SYSTEM_GIT="$TEST_DIR/system/git"
  HEALTHY_SYSTEM_GIT="$TEST_DIR/system-ok/git"
  PATH_GIT_DIR="$TEST_DIR/path-bin"
  mkdir -p "$TEST_DIR/system" "$TEST_DIR/system-ok" "$PATH_GIT_DIR"
  printf '#!/bin/bash\necho "Xcode license not accepted" >&2\nexit 69\n' > "$BROKEN_SYSTEM_GIT"
  printf '#!/bin/bash\necho "system-git $*"\n' > "$HEALTHY_SYSTEM_GIT"
  printf '#!/bin/bash\necho "path-git $*"\n' > "$PATH_GIT_DIR/git"
  chmod +x "$BROKEN_SYSTEM_GIT" "$HEALTHY_SYSTEM_GIT" "$PATH_GIT_DIR/git"
}

@test "real-git resolution skips an executable system git that fails to run" {
  make_git_candidates
  run env -u DOTFILES_REAL_GIT DOTFILES_SYSTEM_GIT="$BROKEN_SYSTEM_GIT" \
    PATH="$PATH_GIT_DIR:/usr/bin:/bin" "$GIT_WRAPPER" --version

  [ "$status" -eq 0 ]
  [[ "$output" == "path-git --version" ]]
}

@test "real-git resolution keeps the system git when it is healthy" {
  make_git_candidates
  run env -u DOTFILES_REAL_GIT DOTFILES_SYSTEM_GIT="$HEALTHY_SYSTEM_GIT" \
    PATH="$PATH_GIT_DIR:/usr/bin:/bin" "$GIT_WRAPPER" status

  [ "$status" -eq 0 ]
  [[ "$output" == "system-git status" ]]
}

@test "real-git resolution prefers DOTFILES_REAL_GIT when it is executable" {
  make_git_candidates
  run env DOTFILES_REAL_GIT="$PATH_GIT_DIR/git" \
    DOTFILES_SYSTEM_GIT="$HEALTHY_SYSTEM_GIT" "$GIT_WRAPPER" status

  [ "$status" -eq 0 ]
  [[ "$output" == "path-git status" ]]
}

prepare_session_git_path() {
  SESSION_HOME="$TEST_DIR/session-home"
  SESSION_GUARD="$SESSION_HOME/.claude/codeassist/hooks-scripts/lib"
  SESSION_STARTUP="$TEST_DIR/bash-env.sh"
  mkdir -p "$SESSION_GUARD" "$SESSION_HOME/checkout/bin"
  printf '#!/bin/bash\nprintf "agentbrew-git %%s\\n" "$*"\n' > "$SESSION_GUARD/git"
  printf '#!/bin/bash\nexit 0\n' > "$SESSION_HOME/checkout/bin/git"
  chmod +x "$SESSION_GUARD/git" "$SESSION_HOME/checkout/bin/git"
  sed -e "s|{{ .chezmoi.homeDir }}|$SESSION_HOME|g" -e 's|{{ .dotfiles_dir }}|checkout|g' \
    "$BATS_TEST_DIRNAME/../dot_config/dotfiles/bash-env.sh.tmpl" > "$SESSION_STARTUP"
}

@test "shell startup keeps the opted-in Agentbrew Git guard first" {
  prepare_session_git_path
  run env -u BASH_ENV -u ENV HOME="$SESSION_HOME" PATH="$SESSION_GUARD:/usr/bin:/bin" \
    /bin/bash -c 'source "$1"; command -v git' bash "$SESSION_STARTUP"

  [ "$status" -eq 0 ]
  [ "$output" = "$SESSION_GUARD/git" ]
}

@test "shell startup keeps the Dotfiles Git wrapper first during regular use" {
  prepare_session_git_path
  run env -u BASH_ENV -u ENV HOME="$SESSION_HOME" PATH="/usr/bin:/bin" \
    /bin/bash -c 'source "$1"; command -v git' bash "$SESSION_STARTUP"

  [ "$status" -eq 0 ]
  [ "$output" = "$SESSION_HOME/checkout/bin/git" ]
}

@test "fallback Git search skips the opted-in Agentbrew guard" {
  prepare_session_git_path
  make_git_candidates
  export GUARD_CALLS="$TEST_DIR/guard-calls"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "$GUARD_CALLS"\n' > "$SESSION_GUARD/git"
  run env -u DOTFILES_REAL_GIT -u BASH_ENV -u ENV HOME="$SESSION_HOME" \
    DOTFILES_SYSTEM_GIT="$BROKEN_SYSTEM_GIT" PATH="$SESSION_GUARD:$PATH_GIT_DIR:/usr/bin:/bin" \
    "$GIT_WRAPPER" status

  [ "$status" -eq 0 ]
  [ "$output" = "path-git status" ]
  [ ! -e "$GUARD_CALLS" ]
}

@test "Claude Bash rewrite still checks opted-in Git before delegation" {
  prepare_session_git_path
  export GUARD_CALLS="$TEST_DIR/guard-calls"
  cat > "$SESSION_GUARD/git" <<'GUARD'
#!/bin/bash
printf '%s\n' "$*" >> "$GUARD_CALLS"
[[ "$1" == --agentbrew-check-only && "$2" == "$DOTFILES_REAL_GIT" ]] || exit 91
[[ "$3" != reset ]] || exit 2
GUARD
  local source_root input updated rewritten
  source_root="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  input=$(jq -nc --arg log "$TEST_DIR/session.jsonl" '{
    hook_event_name:"PreToolUse", permission_mode:"default", tool_name:"Bash",
    transcript_path:$log, tool_input:{command:"git reset --hard"}
  }')
  updated=$(env -u BASH_ENV -u ENV HOME="$SESSION_HOME" PATH="/usr/bin:/bin" \
    DOTFILES_DIR="$source_root" "$source_root/agent-hooks/prepend-endpoint-path.sh" <<<"$input")
  rewritten=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$updated")

  run env -u BASH_ENV -u ENV HOME="$SESSION_HOME" PATH="$SESSION_GUARD:/usr/bin:/bin" \
    AGENTBREW_SESSION_GIT_GUARD="$SESSION_GUARD/git" /bin/bash -c "$rewritten"
  [ "$status" -eq 2 ]
  [ ! -e "$GIT_ARGS" ]
  [ "$(wc -l < "$GUARD_CALLS")" -eq 1 ]

  rewritten="${rewritten%;*}; git status --short"
  run env -u BASH_ENV -u ENV HOME="$SESSION_HOME" PATH="$SESSION_GUARD:/usr/bin:/bin" \
    AGENTBREW_SESSION_GIT_GUARD="$SESSION_GUARD/git" /bin/bash -c "$rewritten"
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_ARGS")" = 'status --short' ]
  [ "$(wc -l < "$GUARD_CALLS")" -eq 2 ]

  run env -u BASH_ENV -u ENV -u AGENTBREW_SESSION_GIT_GUARD HOME="$SESSION_HOME" \
    PATH="/usr/bin:/bin" /bin/bash -c "$rewritten"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$GUARD_CALLS")" -eq 2 ]
}

# Probe cache (#483): a passing probe leaves a marker; the marker must not
# outlive an Xcode or CLT update, which replaces the developer-dir git.

counting_system_git() {
  COUNT_FILE="$TEST_DIR/probe-count"
  mkdir -p "$TEST_DIR/sys"
  CACHED_SYSTEM_GIT="$TEST_DIR/sys/git"
  printf '#!/bin/bash\n[ "$1" = --version ] && echo x >> "%s"\necho "system-git $*"\n' "$COUNT_FILE" > "$CACHED_SYSTEM_GIT"
  chmod +x "$CACHED_SYSTEM_GIT"
  touch -t 202001010000 "$CACHED_SYSTEM_GIT"
  # Stands in for the Xcode or CLT usr/bin directory.
  DEV_GIT="$TEST_DIR/dev-bin"
  mkdir -p "$DEV_GIT"
  touch -t 202001010000 "$DEV_GIT"
}

@test "probe cache: a healthy system git is probed once, then skipped" {
  counting_system_git
  for _ in 1 2 3; do
    run env -u DOTFILES_REAL_GIT DOTFILES_SYSTEM_GIT="$CACHED_SYSTEM_GIT" \
      DOTFILES_GIT_PROBE_DEPS="$DEV_GIT" PATH="/usr/bin:/bin" "$GIT_WRAPPER" status
    [ "$status" -eq 0 ]
    [[ "$output" == "system-git status" ]]
  done
  [ "$(wc -l < "$COUNT_FILE" | tr -d ' ')" -eq 1 ]
}

@test "probe cache: an Xcode or CLT bin dir newer than the marker forces a new probe" {
  counting_system_git
  make_git_candidates
  run env -u DOTFILES_REAL_GIT DOTFILES_SYSTEM_GIT="$CACHED_SYSTEM_GIT" \
    DOTFILES_GIT_PROBE_DEPS="$DEV_GIT" PATH="$PATH_GIT_DIR:/usr/bin:/bin" "$GIT_WRAPPER" status
  [[ "$output" == "system-git status" ]]
  # Simulate an Xcode update: the shim keeps its old mtime but now fails.
  # The installer writes a git with an old build-time mtime into the bin
  # directory; only the directory's mtime moves (to the install time).
  printf '#!/bin/bash\necho "Xcode license not accepted" >&2\nexit 69\n' > "$CACHED_SYSTEM_GIT"
  touch -t 202001010000 "$CACHED_SYSTEM_GIT"
  : > "$DEV_GIT/git"
  touch -t 202001010000 "$DEV_GIT/git"
  touch -t 203001010000 "$DEV_GIT"
  run env -u DOTFILES_REAL_GIT DOTFILES_SYSTEM_GIT="$CACHED_SYSTEM_GIT" \
    DOTFILES_GIT_PROBE_DEPS="$DEV_GIT" PATH="$PATH_GIT_DIR:/usr/bin:/bin" "$GIT_WRAPPER" status
  [ "$status" -eq 0 ]
  [[ "$output" == "path-git status" ]]
}

@test "probe cache: an unwritable cache dir still runs git" {
  counting_system_git
  mkdir -p "$TEST_DIR/ro"
  chmod 500 "$TEST_DIR/ro"
  run env -u DOTFILES_REAL_GIT XDG_CACHE_HOME="$TEST_DIR/ro" DOTFILES_SYSTEM_GIT="$CACHED_SYSTEM_GIT" \
    DOTFILES_GIT_PROBE_DEPS="$DEV_GIT" PATH="/usr/bin:/bin" "$GIT_WRAPPER" status
  chmod 700 "$TEST_DIR/ro"
  [ "$status" -eq 0 ]
  [[ "$output" == "system-git status" ]]
}

@test "probe cache: marker names stay distinct for a_b/git and a/b/git" {
  mkdir -p "$TEST_DIR/a_b" "$TEST_DIR/a/b"
  printf '#!/bin/bash\necho ok\n' > "$TEST_DIR/a_b/git"
  printf '#!/bin/bash\necho ok\n' > "$TEST_DIR/a/b/git"
  chmod +x "$TEST_DIR/a_b/git" "$TEST_DIR/a/b/git"
  for d in a_b a/b; do
    env -u DOTFILES_REAL_GIT DOTFILES_SYSTEM_GIT="$TEST_DIR/$d/git" DOTFILES_GIT_PROBE_DEPS= \
      PATH="/usr/bin:/bin" "$GIT_WRAPPER" status >/dev/null
  done
  [ "$(ls "$XDG_CACHE_HOME/dotfiles/git-probe" | wc -l | tr -d ' ')" -eq 2 ]
}

@test "probe cache: a caller-set HOME gets no marker" {
  # A tool that runs git with HOME inside a repo must not find a new
  # file there (agentbrew verify-changed.test.ts saw .home/.cache/...).
  counting_system_git
  mkdir -p "$TEST_DIR/fake-home"
  run env -u DOTFILES_REAL_GIT -u XDG_CACHE_HOME HOME="$TEST_DIR/fake-home" USER=no-such-user-dotfiles \
    DOTFILES_SYSTEM_GIT="$CACHED_SYSTEM_GIT" DOTFILES_GIT_PROBE_DEPS="$DEV_GIT" PATH="/usr/bin:/bin" "$GIT_WRAPPER" status
  [ "$status" -eq 0 ]
  [[ "$output" == "system-git status" ]]
  [ ! -e "$TEST_DIR/fake-home/.cache" ]
}

@test "probe cache: a numeric USER never puts a marker in the current dir" {
  # In bash, ~0 and ~-0 are directory-stack forms that expand to $PWD.
  counting_system_git
  mkdir -p "$TEST_DIR/cwd"
  cd "$TEST_DIR/cwd"
  for u in 0 -0; do
    run env -u DOTFILES_REAL_GIT -u XDG_CACHE_HOME HOME="$TEST_DIR/cwd/.home" USER="$u" \
      DOTFILES_SYSTEM_GIT="$CACHED_SYSTEM_GIT" DOTFILES_GIT_PROBE_DEPS="$DEV_GIT" PATH="/usr/bin:/bin" "$GIT_WRAPPER" status
    [ "$status" -eq 0 ]
    [[ "$output" == "system-git status" ]]
  done
  [ ! -e "$TEST_DIR/cwd/.cache" ]
  [ ! -e "$TEST_DIR/cwd/.home" ]
}
