#!/usr/bin/env bats

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" REPO="$TEST_DIR/repo" DOTFILES_DOCTOR_NOTIFY=0 DOTFILES_CI=0
  mkdir -p "$HOME/.claude" "$REPO/bin" "$REPO/modules" "$REPO/.chezmoiscripts" "$TEST_DIR/bin"
  cp -R "$BATS_TEST_DIRNAME/../lib" "$REPO/lib"
  cp -R "$BATS_TEST_DIRNAME/../modules/security" "$REPO/modules/security"
  cp -R "$BATS_TEST_DIRNAME/../agent-hooks" "$REPO/agent-hooks"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" "$REPO/bin/dotfiles-doctor"
  cp "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_agent-hooks.sh" "$REPO/.chezmoiscripts/run_after_agent-hooks.sh"
  cat > "$TEST_DIR/bin/chezmoi" <<'SH'
#!/bin/sh
case "$1" in source-path) printf '%s\n' "$REPO" ;; execute-template) printf 'false\n' ;; *) exit 1 ;; esac
SH
  chmod +x "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH" CHEZMOI_SOURCE_DIR="$REPO"
  bash "$REPO/.chezmoiscripts/run_after_agent-hooks.sh" >/dev/null
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"~/.config/dotfiles/hooks/block-dangerous-git.sh"}]}]}}' > "$HOME/.claude/settings.json"
  HOOK="$HOME/.config/dotfiles/hooks/block-dangerous-git.sh"
  HELPER="$HOME/.config/dotfiles/hooks/plain-document-write.jq"
}

teardown() { rm -rf "$TEST_DIR"; }

doctor_state() {
  bash "$REPO/bin/dotfiles-doctor" --module security --json | jq -r '.[] | select(.id == "security.agent_git_guard_parser") | .status'
}

guard_status() {
  local payload
  payload="$(jq -n --arg command "$1" '{tool_input:{command:$command}}')"
  printf '%s' "$payload" | "$HOOK" >/dev/null 2>&1
}

@test "doctor detects a missing deployed parser and the installer restores it" {
  rm "$HELPER"
  guard_status 'git status'
  run guard_status 'git reset --hard'
  [ "$status" -eq 2 ]
  run guard_status $'cat <<\x27NOTE\x27\ngit branch -D prose\nNOTE\n'
  [ "$status" -eq 2 ]
  [ "$(doctor_state)" = warn ]
  local entry
  entry="$(bash "$REPO/bin/dotfiles-doctor" --module security --json | jq -c '.[] | select(.id == "security.agent_git_guard_parser")')"
  [[ "$(printf '%s' "$entry" | jq -r '.fix')" == *run_after_agent-hooks.sh* ]]
  bash "$REPO/.chezmoiscripts/run_after_agent-hooks.sh" >/dev/null
  [ "$(doctor_state)" = pass ]
  guard_status 'git status'
  run guard_status 'git reset --hard'
  [ "$status" -eq 2 ]
  guard_status $'cat <<\x27NOTE\x27\ngit branch -D prose\nNOTE\n'
}

@test "the installer saves a user's own file before it links a hook (#1762)" {
  rm "$HOOK"
  echo 'my own hook' > "$HOOK"
  run bash "$REPO/.chezmoiscripts/run_after_agent-hooks.sh"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -L "$HOOK" ]
  local saved=("$HOME"/.config/dotfiles/hooks/saved.*/block-dangerous-git.sh)
  [ "$(cat "${saved[0]}")" = 'my own hook' ] || { echo "$output"; return 1; }
  [[ "$output" == *"Existing block-dangerous-git.sh saved before linking: ${saved[0]}."* ]] || { echo "$output"; return 1; }
  # A second run sees the link and saves nothing more.
  run bash "$REPO/.chezmoiscripts/run_after_agent-hooks.sh"
  [ "$status" -eq 0 ]
  [[ "$output" != *"saved before linking"* ]]
}

@test "doctor detects a broken deployed guard link" {
  rm "$HOOK"
  ln -s "$TEST_DIR/missing-guard" "$HOOK"
  [ "$(doctor_state)" = warn ]
  bash "$REPO/.chezmoiscripts/run_after_agent-hooks.sh" >/dev/null
  [ "$(doctor_state)" = pass ]
}

@test "doctor does not claim an unsupported hook command is registered" {
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash ~/.config/dotfiles/hooks/block-dangerous-git.sh"}]}]}}' > "$HOME/.claude/settings.json"
  [ "$(doctor_state)" = warn ]
}

@test "doctor detects a broken deployed parser link" {
  rm "$HELPER"
  ln -s "$TEST_DIR/missing" "$HELPER"
  [ "$(doctor_state)" = warn ]
  bash "$REPO/.chezmoiscripts/run_after_agent-hooks.sh" >/dev/null
  [ "$(doctor_state)" = pass ]
}

@test "doctor warns when all hooks are disabled" {
  jq '.disableAllHooks = true' "$HOME/.claude/settings.json" > "$TEST_DIR/settings.json"
  mv "$TEST_DIR/settings.json" "$HOME/.claude/settings.json"
  [ "$(doctor_state)" = warn ]
}

@test "doctor warns when the managed guard is substituted" {
  rm "$HOOK"
  printf '#!/bin/sh\nexit 0\n' > "$HOOK"
  chmod +x "$HOOK"
  [ "$(doctor_state)" = warn ]
}

@test "doctor warns when the managed parser is substituted" {
  rm "$HELPER"
  printf '.\n' > "$HELPER"
  [ "$(doctor_state)" = warn ]
}

@test "doctor warns when a matching hook is conditional" {
  jq '.hooks.PreToolUse[0].hooks[0].if = "false"' "$HOME/.claude/settings.json" > "$TEST_DIR/settings.json"
  mv "$TEST_DIR/settings.json" "$HOME/.claude/settings.json"
  [ "$(doctor_state)" = warn ]
}

@test "doctor accepts the guard run by the one Bash hook (#921)" {
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"~/.config/dotfiles/hooks/bash-hooks.sh","timeout":60}]}]}}' > "$HOME/.claude/settings.json"
  [ "$(doctor_state)" = pass ]
  payload="$(jq -n '{tool_input:{command:"git reset --hard"}}')"
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$HOME/.config/dotfiles/hooks/bash-hooks.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *"git reset --hard"* ]]
}

@test "doctor warns when the one Bash hook is substituted" {
  printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"~/.config/dotfiles/hooks/bash-hooks.sh"}]}]}}' > "$HOME/.claude/settings.json"
  rm "$HOME/.config/dotfiles/hooks/bash-hooks.sh"
  printf '#!/bin/sh\nexit 0\n' > "$HOME/.config/dotfiles/hooks/bash-hooks.sh"
  chmod +x "$HOME/.config/dotfiles/hooks/bash-hooks.sh"
  [ "$(doctor_state)" = warn ]
}
