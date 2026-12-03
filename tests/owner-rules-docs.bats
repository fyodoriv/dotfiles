#!/usr/bin/env bats
# owner_rules_docs_install copies config/owner-rules/*.md to the agentbrew
# owner-rules folder on an owner machine only (lib/agentfile-layers.sh).

setup() {
  DOTFILES_DIR="$BATS_TEST_DIRNAME/.."
  TEST_HOME="$(mktemp -d)"
  export AGENTBREW_DIR="$TEST_HOME/agentbrew"
  # shellcheck source=../lib/agentfile-layers.sh
  source "$DOTFILES_DIR/lib/agentfile-layers.sh"
}

teardown() {
  rm -rf "$TEST_HOME"
}

@test "owner machine gets every owner rule doc" {
  DOTFILES_OWNER_MACHINE=true owner_rules_docs_install "$DOTFILES_DIR"
  cmp -s "$DOTFILES_DIR/config/owner-rules/status-lines.md" "$AGENTBREW_DIR/owner-rules/status-lines.md"
}

@test "a new user's machine gets none" {
  DOTFILES_OWNER_MACHINE=false owner_rules_docs_install "$DOTFILES_DIR"
  [ ! -e "$AGENTBREW_DIR/owner-rules" ]
}

@test "the owner layer points at each doc it moved out" {
  grep -Fq '~/.config/agentbrew/owner-rules/status-lines.md' "$DOTFILES_DIR/config/agentfile-owner-rules.yaml"
  [ -f "$DOTFILES_DIR/config/owner-rules/status-lines.md" ]
}

@test "apply runs the rule-ownership check without failing the apply" {
  grep -Fq 'owner_rules_docs_install "$DOTFILES_DIR"' "$DOTFILES_DIR/.chezmoiscripts/run_after_agentbrew-sync.sh"
  grep -Fq 'lint --rules-only' "$DOTFILES_DIR/.chezmoiscripts/run_after_agentbrew-sync.sh"
}
