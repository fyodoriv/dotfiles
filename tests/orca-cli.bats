#!/usr/bin/env bats
# Tests for .chezmoiscripts/run_after_orca-cli.sh: apply links the CLI in the
# Orca app bundle to ~/.local/bin/orca. DOTFILES_ORCA_CLI points the script at
# a fake CLI in a temp dir, so no test reads /Applications.

load test_helper

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/.chezmoiscripts/run_after_orca-cli.sh"
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export DOTFILES_ORCA_CLI="$TEST_DIR/Orca.app/Contents/Resources/bin/orca"
  mkdir -p "$HOME"
}

teardown() {
  rm -rf "$TEST_DIR"
}

make_cli() {
  mkdir -p "$(dirname "$DOTFILES_ORCA_CLI")"
  printf '#!/bin/bash\necho fake orca\n' > "$DOTFILES_ORCA_CLI"
  chmod +x "$DOTFILES_ORCA_CLI"
}

@test "orca-cli: app missing exits 0 and creates no link" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.local/bin/orca" ]
  [ ! -L "$HOME/.local/bin/orca" ]
}

@test "orca-cli: app present links ~/.local/bin/orca to the bundled CLI" {
  make_cli
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$HOME/.local/bin/orca" ]
  [ "$(readlink "$HOME/.local/bin/orca")" = "$DOTFILES_ORCA_CLI" ]
  run "$HOME/.local/bin/orca"
  [ "$output" = "fake orca" ]
}

@test "orca-cli: an existing ~/.local/bin/orca is left unchanged" {
  make_cli
  mkdir -p "$HOME/.local/bin"
  printf 'user file\n' > "$HOME/.local/bin/orca"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.local/bin/orca" ]
  [ "$(cat "$HOME/.local/bin/orca")" = "user file" ]
}
