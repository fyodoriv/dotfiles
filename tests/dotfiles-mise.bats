#!/usr/bin/env bats
# Tests for bin/dotfiles-mise and the mise/hooks/* adapter scripts.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  export XDG_STATE_HOME="$HOME/.local/state" XDG_CACHE_HOME="$HOME/.cache"
  mkdir -p "$HOME" "$TEST_DIR/bin" "$TEST_DIR/checkout/bin" "$TEST_DIR/checkout/mise/hooks"
  export REPO_ROOT="$BATS_TEST_DIRNAME/.."
  export DOTFILES_DIR="$REPO_ROOT"
  export CALLS="$TEST_DIR/calls"
  : > "$CALLS"
  unset MISE_ENV DOTFILES_MISE_ENV

  cp "$REPO_ROOT/mise/config.toml" "$REPO_ROOT/mise/config.full.toml" "$TEST_DIR/checkout/mise/"
  cp "$REPO_ROOT"/mise/hooks/*.sh "$TEST_DIR/checkout/mise/hooks/"
  cp "$REPO_ROOT/bin/dotfiles-mise" "$TEST_DIR/checkout/bin/"
  cp "$REPO_ROOT/snapshot.sh" "$TEST_DIR/checkout/"
  mkdir -p "$TEST_DIR/checkout/data"
  cp "$REPO_ROOT/data/macos-defaults.json" "$TEST_DIR/checkout/data/"
  chmod +x "$TEST_DIR/checkout/bin/dotfiles-mise" "$TEST_DIR/checkout"/mise/hooks/*.sh

  cat > "$TEST_DIR/bin/mise" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$CALLS"
case "$1" in
  --version) echo "2026.12.2 macos-arm64 (2026-12-03)" ;;
  dot)
    case "$2" in
      status) echo '{"files":[{"target":"~/.zshrc","mode":"symlink","state":"differs"},{"target":"~/.missing","mode":"copy","state":"missing"}]}' ;;
      capture)
        shift 2
        [ "$1" = --label ] && shift 2
        [ "$1" = -- ] && shift
        DOTFILES_MISE_BIN="$0" bash "$MISE_HOOK_DIR/track-targets.sh"
        "$@" ;;
    esac ;;
  bootstrap)
    [ "${2:-}" = settings ] && exit "${MISE_GIT_STATUS_RC:-0}"
    [ "${2:-}" = status ] && exit "${MISE_STATUS_RC:-0}"
    ;;
esac
exit 0
SH
  chmod +x "$TEST_DIR/bin/mise"
  export DOTFILES_MISE_BIN="$TEST_DIR/bin/mise"
  export MISE_HOOK_DIR="$TEST_DIR/checkout/mise/hooks"
  export PATH="$TEST_DIR/bin:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "dotfiles-mise version prints the pinned engine version and --help lists commands" {
  run "$TEST_DIR/checkout/bin/dotfiles-mise" version
  [ "$status" -eq 0 ]
  [ "$output" = "2026.12.2" ]

  run "$TEST_DIR/checkout/bin/dotfiles-mise" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles-mise heal"* ]]
  [[ "$output" == *"dotfiles-mise undo"* ]]
}

@test "dotfiles-mise rejects unknown commands and flags with exit 2" {
  run "$TEST_DIR/checkout/bin/dotfiles-mise" frobnicate
  [ "$status" -eq 2 ]
  run "$TEST_DIR/checkout/bin/dotfiles-mise" status --bogus
  [ "$status" -eq 2 ]
  run "$TEST_DIR/checkout/bin/dotfiles-mise" -E
  [ "$status" -eq 2 ]
}

@test "dotfiles-mise status checks both bootstrap status --missing and git settings" {
  run "$TEST_DIR/checkout/bin/dotfiles-mise" -E full status
  [ "$status" -eq 0 ]
  grep -qx -- "-E full bootstrap status --missing" "$CALLS"
  grep -qx -- "-E full bootstrap settings status git --missing" "$CALLS"
}

@test "dotfiles-mise status returns 1 when either bootstrap or git state differs" {
  export MISE_STATUS_RC=1
  run "$TEST_DIR/checkout/bin/dotfiles-mise" status
  [ "$status" -eq 1 ]

  export MISE_STATUS_RC=0 MISE_GIT_STATUS_RC=1
  run "$TEST_DIR/checkout/bin/dotfiles-mise" status
  [ "$status" -eq 1 ]
}

@test "dotfiles-mise apply tracks existing targets inside a capture before forcing dotfiles" {
  echo "hand edit" > "$HOME/.zshrc"
  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply -E full --only dotfiles
  [ "$status" -eq 0 ]
  grep -q "dot track ~/.zshrc" "$CALLS"
  grep -q "dot capture --label dotfiles-mise apply -- .* bootstrap --yes --force-dotfiles --only dotfiles" "$CALLS"
}

@test "dotfiles-mise heal runs bootstrap with --update --upgrade --self-update" {
  run "$TEST_DIR/checkout/bin/dotfiles-mise" heal --dry-run
  [ "$status" -eq 0 ]
  grep -q -- "--update --upgrade --self-update --dry-run" "$CALLS"
}

@test "track-targets hook skips missing targets and refuses agentbrew-owned paths" {
  cat > "$TEST_DIR/bin/mise" <<'SH'
#!/bin/bash
if [ "$1" = dot ] && [ "$2" = status ]; then
  echo '{"files":[{"target":"~/.zshrc","mode":"symlink","state":"differs"},{"target":"~/.claude","mode":"copy","state":"differs"}]}'
fi
exit 0
SH
  chmod +x "$TEST_DIR/bin/mise"
  echo "existing" > "$HOME/.zshrc"
  run bash "$TEST_DIR/checkout/mise/hooks/track-targets.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing agentbrew-owned path ~/.claude"* ]]

  cat > "$TEST_DIR/bin/mise" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$CALLS"
if [ "$1" = dot ] && [ "$2" = status ]; then
  echo '{"files":[{"target":"~/.zshrc","mode":"symlink","state":"differs"},{"target":"~/.missing","mode":"copy","state":"missing"}]}'
fi
exit 0
SH
  chmod +x "$TEST_DIR/bin/mise"
  : > "$CALLS"
  run bash "$TEST_DIR/checkout/mise/hooks/track-targets.sh"
  [ "$status" -eq 0 ]
  grep -qx "dot track ~/.zshrc" "$CALLS"
  ! grep -q "missing" "$CALLS"
}

@test "pre-defaults hook snapshots once per stamp and honors the preferences opt-out" {
  mkdir -p "$TEST_DIR/checkout/lib"
  cp "$REPO_ROOT/lib/colors.sh" "$TEST_DIR/checkout/lib/"
  cat > "$TEST_DIR/bin/defaults" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$TEST_DIR/bin/defaults"
  export DOTFILES_MISE_SNAPSHOT_STAMP="$TEST_DIR/stamp"

  run bash "$TEST_DIR/checkout/mise/hooks/pre-defaults.sh"
  [ "$status" -eq 0 ]
  [ -f "$DOTFILES_MISE_SNAPSHOT_STAMP" ]
  count="$(fd . "$HOME/.dotfiles-snapshots" -t f | wc -l | tr -d ' ')"
  [ "$count" -eq 1 ]

  run bash "$TEST_DIR/checkout/mise/hooks/pre-defaults.sh"
  [ "$status" -eq 0 ]
  [ "$(fd . "$HOME/.dotfiles-snapshots" -t f | wc -l | tr -d ' ')" -eq 1 ]

  rm -f "$DOTFILES_MISE_SNAPSHOT_STAMP"
  DOTFILES_MACOS_PREFERENCES=false run bash "$TEST_DIR/checkout/mise/hooks/pre-defaults.sh"
  [ "$status" -eq 0 ]
  [ ! -f "$DOTFILES_MISE_SNAPSHOT_STAMP" ]
}

@test "post-defaults hook writes float32 drift, expands HOME, and reconciles container-gap keys" {
  mkdir -p "$HOME/Library/Containers/com.apple.Siri" "$HOME/Library/Containers/com.apple.appstore"
  export DEFAULTS_STORE="$TEST_DIR/defaults-store"
  mkdir -p "$DEFAULTS_STORE"
  printf '0.5' > "$DEFAULTS_STORE/com.apple.dock__autohide-time-modifier"
  printf '0.10000000149011612' > "$DEFAULTS_STORE/NSGlobalDomain__com.apple.springing.delay"
  printf '0' > "$DEFAULTS_STORE/com.apple.Siri__StatusMenuVisible"
  printf '1' > "$DEFAULTS_STORE/com.apple.appstore__ShowDebugMenu"
  cat > "$TEST_DIR/bin/defaults" <<'SH'
#!/bin/bash
if [ "$1" = read ]; then
  f="$DEFAULTS_STORE/$2__$3"
  [ -f "$f" ] && { cat "$f"; exit 0; }
  exit 1
fi
if [ "$1" = write ]; then
  printf '%s' "$5" > "$DEFAULTS_STORE/$2__$3"
  exit 0
fi
exit 1
SH
  chmod +x "$TEST_DIR/bin/defaults"

  run bash "$TEST_DIR/checkout/mise/hooks/post-defaults.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$DEFAULTS_STORE/com.apple.dock__autohide-time-modifier")" = "0.12" ]
  [ "$(cat "$DEFAULTS_STORE/com.apple.dock__expose-animation-duration")" = "0.1" ]
  # Already within float32 tolerance: left alone, never rewritten.
  [ "$(cat "$DEFAULTS_STORE/NSGlobalDomain__com.apple.springing.delay")" = "0.10000000149011612" ]
  [ "$(cat "$DEFAULTS_STORE/com.apple.screencapture__location")" = "$HOME/Desktop" ]
  [ "$(cat "$DEFAULTS_STORE/com.apple.Siri__UserHasDeclinedEnable")" = "true" ]
  [ "$(cat "$DEFAULTS_STORE/com.apple.appstore__WebKitDeveloperExtras")" = "true" ]
}

@test "real pinned mise rehearses adopt, drift, heal, and undo end to end when provided" {
  [ -n "${DOTFILES_TEST_REAL_MISE:-}" ] || skip "set DOTFILES_TEST_REAL_MISE to the pinned mise binary"
  export DOTFILES_MISE_BIN="$DOTFILES_TEST_REAL_MISE"
  unset GIT_CONFIG_GLOBAL
  # /var and /tmp on macOS are symlinks; mise history matches canonical paths.
  export HOME="$(cd "$HOME" && pwd -P)"
  export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  export XDG_STATE_HOME="$HOME/.local/state" XDG_CACHE_HOME="$HOME/.cache"
  cp -R "$REPO_ROOT/home" "$TEST_DIR/checkout/"
  git -C "$TEST_DIR/checkout" init -q -b main
  git -C "$TEST_DIR/checkout" remote add origin https://github.com/fyodoriv/dotfiles.git
  git -C "$TEST_DIR/checkout" -c user.email=f@example.com -c user.name=f add .
  git -C "$TEST_DIR/checkout" -c user.email=f@example.com -c user.name=f commit -qm init
  printf '#!/bin/bash\n[ "$1" = source-path ] && echo "%s"\n' "$TEST_DIR/checkout" > "$TEST_DIR/bin/chezmoi"
  chmod +x "$TEST_DIR/bin/chezmoi"
  echo "hand edit zshrc" > "$HOME/.zshrc"
  cd "$HOME"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" adopt --only final-hook
  [ "$status" -eq 0 ]
  run "$TEST_DIR/checkout/bin/dotfiles-mise" -E full status
  [ "$status" -eq 1 ]

  run "$TEST_DIR/checkout/bin/dotfiles-mise" -E full apply --only dotfiles,settings
  [ "$status" -eq 0 ]
  [ -L "$HOME/.zshrc" ]

  rm "$HOME/.zshrc"
  echo "hand edit v2" > "$HOME/.zshrc"
  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply -E full --only dotfiles
  [ "$status" -eq 0 ]
  [ -L "$HOME/.zshrc" ]

  run "$TEST_DIR/checkout/bin/dotfiles-mise" undo
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.zshrc" ]
  [ "$(cat "$HOME/.zshrc")" = "hand edit v2" ]
}

@test "dotfiles-mise apply removes the old fetch.pruneTags and keeps other git lines (#1766)" {
  unset GIT_CONFIG_GLOBAL
  mkdir -p "$XDG_CONFIG_HOME/git"
  printf '# mine\n[fetch]\n\tprune = true\n\tpruneTags = true\n[user]\n\tname = Test\n' > "$HOME/.gitconfig"
  printf '[fetch]\n\tpruneTags = true\n\tparallel = 0\n' > "$XDG_CONFIG_HOME/git/config"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply --dry-run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q pruneTags "$HOME/.gitconfig"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.gitconfig")" = "$(printf '# mine\n[fetch]\n\tprune = true\n[user]\n\tname = Test')" ] || { cat "$HOME/.gitconfig"; return 1; }
  [ "$(cat "$XDG_CONFIG_HOME/git/config")" = "$(printf '[fetch]\n\tparallel = 0')" ] || { cat "$XDG_CONFIG_HOME/git/config"; return 1; }
}

@test "dotfiles-mise apply keeps fetch.pruneTags when Git settings are left out (#1766)" {
  unset GIT_CONFIG_GLOBAL
  printf '[fetch]\n\tpruneTags = true\n' > "$HOME/.gitconfig"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply --only dotfiles
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q pruneTags "$HOME/.gitconfig"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply --skip tools,settings
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q pruneTags "$HOME/.gitconfig"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply --only dotfiles --only settings
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  if grep -q pruneTags "$HOME/.gitconfig"; then return 1; fi
}

@test "dotfiles-mise removes fetch.pruneTags inside the capture and undo puts it back (#1766)" {
  unset GIT_CONFIG_GLOBAL
  printf '[fetch]\n\tpruneTags = true\n\tprune = true\n' > "$HOME/.gitconfig"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q "dot capture --label dotfiles-mise apply -- bash .*dotfiles-mise __remove-prune-tags .* bootstrap" "$CALLS"
  if grep -q pruneTags "$HOME/.gitconfig"; then return 1; fi

  run "$TEST_DIR/checkout/bin/dotfiles-mise" undo
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(git config -f "$HOME/.gitconfig" fetch.pruneTags)" = true ] || { cat "$HOME/.gitconfig"; return 1; }
}

@test "dotfiles-mise apply fails when it cannot remove fetch.pruneTags (#1766)" {
  unset GIT_CONFIG_GLOBAL
  printf '[fetch]\n\tpruneTags = true\n' > "$HOME/.gitconfig"
  : > "$HOME/.gitconfig.lock"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"could not remove fetch.pruneTags"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"then run this command again"* ]] || { echo "$output"; return 1; }
  grep -q pruneTags "$HOME/.gitconfig"
  grep -q "^bootstrap --yes" "$CALLS"
}

@test "dotfiles-mise undo puts fetch.pruneTags back after a second apply (#1766)" {
  unset GIT_CONFIG_GLOBAL
  printf '[fetch]\n\tpruneTags = true\n\tprune = true\n' > "$HOME/.gitconfig"

  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run "$TEST_DIR/checkout/bin/dotfiles-mise" apply
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run "$TEST_DIR/checkout/bin/dotfiles-mise" undo
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(git config -f "$HOME/.gitconfig" fetch.pruneTags)" = true ] || { echo "$output"; return 1; }
}
