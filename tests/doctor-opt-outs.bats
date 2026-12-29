#!/usr/bin/env bats
# Check the real modules in read-only mode. A skipped check cannot run a fix.
load test_helper

setup() {
  TEST_DIR="$BATS_TEST_TMPDIR/home"
  export HOME="$BATS_TEST_TMPDIR/home" DOTFILES_CI=false
  export XDG_CONFIG_HOME="$HOME/.config" XDG_STATE_HOME="$HOME/.local/state" XDG_DATA_HOME="$HOME/.local/share"
  mkdir -p "$HOME/bin"
  cat > "$HOME/bin/chezmoi" <<'SH'
#!/bin/bash
case "$*" in
  *global_git_hooks*) echo false ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$HOME/bin/chezmoi"
  export PATH="$HOME/bin:$PATH"
}

doctor_status() {
  jq -r --arg id "$1" '.[] | select(.id == $id) | .status' <<< "$output"
}

@test "disabled shared hooks leave both Git hook paths alone" {
  run "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module git --json
  [ "$(doctor_status git.hooks_path)" = skip ]
  [ "$(doctor_status git.hooks_path_no_local_override)" = skip ]
}

@test "declining macOS preferences skips all three Chrome defaults" {
  export DOTFILES_MACOS_PREFERENCES=false
  run "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module chrome --json
  [ "$(doctor_status chrome.devtools)" = skip ]
  [ "$(doctor_status chrome.full_urls)" = skip ]
  [ "$(doctor_status chrome.swipe_nav)" = skip ]
}

@test "excluding core defaults leaves KeyRepeat alone and still checks power" {
  export DOTFILES_MACOS_PREFERENCES=true DOTFILES_MACOS_GROUPS_OFF=defaults-core
  printf '#!/bin/bash\necho 6\n' > "$HOME/bin/defaults"
  chmod +x "$HOME/bin/defaults"
  run "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module macos --json
  [ "$(doctor_status macos.key_repeat)" = skip ]
  [[ "$(doctor_status macos.pmset_display_sleep_15)" =~ ^(pass|fail)$ ]]
}

@test "saved preference groups skip only their own doctor checks" {
  export DOTFILES_MACOS_PREFERENCES=true
  unset DOTFILES_MACOS_GROUPS_OFF
  printf '#!/bin/bash\ncase "$*" in *macos_groups_off*) echo defaults-apps,power,defaults-visual,trackpad ;; *) exit 1 ;; esac\n' > "$HOME/bin/chezmoi"
  run "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module chrome --json
  [ "$(doctor_status chrome.swipe_nav)" = skip ]
  run "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor" --module macos --json
  [ "$(doctor_status macos.pmset_display_sleep_15)" = skip ]
  [ "$(doctor_status macos.dock_no_static_only)" = skip ]
  [ "$(doctor_status macos.three_finger_drag)" = skip ]
  [[ "$(doctor_status macos.key_repeat)" =~ ^(pass|fail)$ ]]
}
