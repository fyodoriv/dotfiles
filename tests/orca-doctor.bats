#!/usr/bin/env bats

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" DOTFILES_CI=0 DOTFILES_DOCTOR_NOTIFY=0
  export DOTFILES_ORCA_APP="$HOME/Orca.app"
  unset CLAUDE_CONFIG_DIR CODEX_HOME DOTFILES_ORCA_WORKSPACES_DIR
  repo="$BATS_TEST_DIRNAME/.."
  support="$HOME/Library/Application Support/orca"
  runtime="$support/orca-runtime.json"
  workspace="$HOME/orca/workspaces/example/topic"
  mkdir -p "$workspace/.git"
  mkdir -p "$DOTFILES_ORCA_APP/Contents" "$HOME/bin" "$support" "$workspace" "$HOME/.claude" "$HOME/.codex"
  printf '%s\n' '<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>1.4.287</string></dict></plist>' > "$DOTFILES_ORCA_APP/Contents/Info.plist"
  printf '#!/bin/sh\ntouch "$HOME/executed"\n' > "$HOME/bin/orca"
  chmod +x "$HOME/bin/orca"
  # Doctor also runs chezmoi doctor for a single module. Keep the host out.
  printf '#!/bin/sh\ncase "$1" in doctor) exit 0 ;; *) exit 1 ;; esac\n' > "$HOME/bin/chezmoi"
  chmod +x "$HOME/bin/chezmoi"
  ln -s "$(command -v jq)" "$HOME/bin/jq"
  ln -s "$(command -v python3)" "$HOME/bin/python3"
  export PATH="$HOME/bin:/usr/bin:/bin"
  printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"~/.orca/agent-hooks/status.sh"},{"type":"command","command":"other"}]}]}}' > "$HOME/.claude/settings.json"
  cp "$HOME/.claude/settings.json" "$HOME/.codex/hooks.json"
  printf '%s\n' 'private-fixture-value' > "$runtime"
  chmod 600 "$runtime"
  printf '[projects."%s"]\ntrust_level = "trusted"\n' "$workspace" > "$HOME/.codex/config.toml"
}

doctor() {
  run bash "$repo/bin/dotfiles-doctor" --module orca --json
  [[ "$output" != *private-fixture-value* ]]
  [ ! -e "$HOME/executed" ]
  jq -e 'type == "array"' <<< "$output"
}

repair() {
  doctor
  jq -e --arg id "orca.$1" --arg hint "$2" '
    any(.[]; .id == $id and .status == "warn" and (.fix | contains($hint)))' <<< "$output"
}

@test "Orca reports version, CLI, hooks, runtime and trust without running the CLI" {
  doctor
  jq -e 'map(select(.module == "orca")) |
    (map(.id) | sort == ["orca.cli","orca.hooks","orca.runtime","orca.trust","orca.version"]) and
    all(.[]; .status == "pass") and any(.[]; .message | contains("1.4.287"))' <<< "$output"
}

@test "Orca stays silent when the app is absent" {
  mv "$DOTFILES_ORCA_APP" "$HOME/unused"
  doctor
  jq -e 'all(.[]; .module != "orca")' <<< "$output"
  run bash "$repo/bin/dotfiles-doctor" --module orca
  [ "$status" -eq 0 ]
  [[ "$output" != *"─── orca"* ]]
}

@test "Orca suggests a reinstall for unreadable version metadata" {
  printf 'invalid' > "$DOTFILES_ORCA_APP/Contents/Info.plist"
  repair version "Reinstall"
}

@test "Orca explains missing metadata when Python cannot start" {
  ln -sf /usr/bin/false "$HOME/bin/python3"
  doctor
  jq -e '[.[] | select(.status == "skip" and (.message | contains("Python")))] | length == 3' <<< "$output"
}

@test "Orca explains how to restore the CLI on PATH" {
  rm "$HOME/bin/orca"
  repair cli "PATH"
}

@test "Orca flags duplicate Claude hooks on one event" {
  file="$HOME/.claude/settings.json"
  jq '.hooks.Stop += .hooks.Stop' "$file" > "$file.new"
  mv "$file.new" "$file"
  repair hooks "Orca"
}

@test "Orca flags absent Codex hooks even with healthy Claude hooks" {
  printf '{}\n' > "$HOME/.codex/hooks.json"
  repair hooks "Orca"
}

@test "Orca flags absent Claude hooks even with healthy Codex hooks" {
  printf '{}\n' > "$HOME/.claude/settings.json"
  repair hooks "Orca"
}

@test "Orca warns about a readable runtime file without changing it" {
  chmod 644 "$runtime"
  repair runtime "chmod 600"
  python3 -c 'import os, sys, stat; assert stat.S_IMODE(os.stat(sys.argv[1]).st_mode) == 0o644' "$runtime"
}

@test "Orca gives a reason when there is no live runtime file" {
  rm "$runtime"
  doctor
  jq -e 'any(.[]; .id == "orca.runtime" and .status == "skip" and
    (.message | contains("not checked") and contains("runtime file")))' <<< "$output"
}

@test "Orca detects a worktree without trust even when the root is trusted" {
  printf '[projects."%s"]\ntrust_level = "trusted"\n' "$HOME/orca/workspaces" > "$HOME/.codex/config.toml"
  repair trust "Codex"
  jq -e 'any(.[]; .id == "orca.trust" and (.message | contains("1 workspace lacks")))' <<< "$output"
}

@test "Orca ignores leftover folders alongside trusted checkouts" {
  mkdir -p "$HOME/orca/workspaces/example/leftover"
  doctor
  jq -e 'any(.[]; .id == "orca.trust" and .status == "pass")' <<< "$output"
}

@test "Orca counts only untrusted checkouts without disclosing their paths" {
  mkdir -p "$HOME/orca/workspaces/example/leftover" "$HOME/orca/workspaces/example/private-one/.git"
  mkdir -p "$HOME/orca/workspaces/example/private-two/.git"
  repair trust "Codex"
  jq -e 'any(.[]; .id == "orca.trust" and (.message | contains("2 workspaces lack"))
    and ((.message + .fix) | test("private-|/") | not))' <<< "$output"
}

@test "Orca skips trust when only leftover folders remain" {
  rmdir "$workspace/.git"
  doctor
  jq -e 'any(.[]; .id == "orca.trust" and .status == "skip" and (.message | contains("no checkouts")))' <<< "$output"
}

@test "Orca respects checkout trust and an explicit worktree refusal" {
  rmdir "$workspace/.git"
  printf 'gitdir: %s/.git/worktrees/topic\n' "$HOME/example" > "$workspace/.git"
  printf '[projects."%s"]\ntrust_level = "trusted"\n' "$HOME/example" > "$HOME/.codex/config.toml"
  doctor
  jq -e 'any(.[]; .id == "orca.trust" and .status == "pass")' <<< "$output"
  printf '[projects."%s"]\ntrust_level = "untrusted"\n' "$workspace" >> "$HOME/.codex/config.toml"
  repair trust "Codex"
}

@test "Orca module finishes in under one second without doctor startup" {
  export DOTFILES_DIR="$repo"
  python3 - <<'PY'
import subprocess
import time

start = time.monotonic()
subprocess.run(["bash", "-c", '''
  LIST_MODE=false
  check_advisory() { eval "$3" >/dev/null || exit 1; }
  check_not_checked() { exit 1; }
  source "$DOTFILES_DIR/modules/orca/doctor.sh"
'''], check=True)
elapsed = time.monotonic() - start
assert elapsed < 1, elapsed
PY
}
