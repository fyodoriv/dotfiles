#!/usr/bin/env bats
# Tests for .chezmoiscripts/run_after_uv-python-setup.sh

load test_helper

@test "uv-python-setup: script exists" {
  [ -f "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_uv-python-setup.sh" ]
}

@test "uv-python-setup: script is valid bash" {
  run bash -n "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_uv-python-setup.sh"
  [ "$status" -eq 0 ]
}

@test "uv-python-setup: references uv python install" {
  grep -q "uv python" "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_uv-python-setup.sh"
}

@test "uv-python-setup: strips python.org PATH blocks on every apply, without sudo" {
  local script="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_uv-python-setup.sh"
  grep -q 'dotfiles-remove-framework-python" --profile-only' "$script"
  ! grep -q 'sudo .*--profile-only' "$script"
}

stage_uv_setup() {
  local repo="$BATS_TEST_DIRNAME/.." stubs="$TEST_DIR/stubs" name
  export VIRTUAL_ENV="$HOME/project/.venv" MANAGED="$HOME/managed python"
  export PYTHON_PATH="$MANAGED/cpython-3.13/bin/python3.13"
  mkdir -p "$stubs" "$TEST_DOTFILES"/{bin,.chezmoiscripts} "$VIRTUAL_ENV/bin" "$(dirname "$PYTHON_PATH")"
  cp /bin/echo "$VIRTUAL_ENV/bin/python"
  cp /bin/echo "$PYTHON_PATH"
  cp "$repo/bin/dotfiles-link-python-shim" "$TEST_DOTFILES/bin/"
  # Keep legacy cleanup and Intel links inside the fixture, even on a Mac.
  sed 's|/usr/local/bin|$HOME/legacy|g' "$repo/.chezmoiscripts/run_after_uv-python-setup.sh" > "$TEST_DOTFILES/.chezmoiscripts/setup.sh"
  cat > "$stubs/uv" <<'SH'
#!/bin/sh
case "$*" in
  'python install 3.13') exit 0 ;;
  'python dir') printf '%s\n' "$MANAGED" ;;
  'python find 3.13'|'python find --system 3.13')
    if [ -n "${VIRTUAL_ENV:-}" ]; then
      printf '%s/bin/python\n' "$VIRTUAL_ENV"
    elif [ "$3" = --system ]; then
      printf '%s\n' "$PYTHON_PATH"
    else
      printf '%s/project/.venv/bin/python\n' "$HOME"
    fi ;;
  *) exit 1 ;;
esac
SH
  printf '#!/bin/sh\necho arm64\n' > "$stubs/uname"
  printf '#!/bin/sh\necho 0\n' > "$stubs/sysctl"
  for name in brew chezmoi launchctl; do
    printf '#!/bin/sh\nexit 0\n' > "$stubs/$name"
  done
  chmod +x "$stubs"/*
  export PATH="$stubs:/usr/bin:/bin"
  unset DOTFILES_UV_PYTHON CHEZMOI_SOURCE_DIR
}

@test "uv-python-setup: links and cache survive removal of the active venv" {
  stage_uv_setup
  run /bin/bash "$TEST_DOTFILES/.chezmoiscripts/setup.sh"
  [ "$status" -eq 0 ]
  rm -rf "$VIRTUAL_ENV"
  local link broken=0
  for link in "$HOME/.local/bin/"{python,python3,python3.13} "$TEST_DOTFILES/bin/"{python3,python3.13}; do
    assert_symlink "$link" "$PYTHON_PATH" && [ -x "$link" ] || broken=$((broken + 1))
  done
  [ "$(cat "$HOME/.cache/dotfiles/uv-python3-path")" = "$PYTHON_PATH" ] || broken=$((broken + 1))
  echo "$broken of 6 paths broken"
  [ "$broken" -eq 0 ]
}

@test "uv-python-setup: reject a sibling of the managed directory without replacing links or cache" {
  stage_uv_setup
  mkdir -p "$HOME/.local/bin" "$HOME/.cache/dotfiles"
  ln -s "$PYTHON_PATH" "$HOME/.local/bin/python3"
  echo "$PYTHON_PATH" > "$HOME/.cache/dotfiles/uv-python3-path"
  local previous="$PYTHON_PATH"
  PYTHON_PATH="$MANAGED-other/python"
  mkdir -p "$MANAGED-other"
  cp /bin/echo "$PYTHON_PATH"
  run /bin/bash "$TEST_DOTFILES/.chezmoiscripts/setup.sh"
  [ "$status" -eq 0 ]
  assert_symlink "$HOME/.local/bin/python3" "$previous"
  [ "$(cat "$HOME/.cache/dotfiles/uv-python3-path")" = "$previous" ]
  [ ! -L "$TEST_DOTFILES/bin/python3" ]
}

@test "uv-python-setup: reject a managed path that resolves outside the directory" {
  stage_uv_setup
  ln -sf "$VIRTUAL_ENV/bin/python" "$PYTHON_PATH"
  run /bin/bash "$TEST_DOTFILES/.chezmoiscripts/setup.sh"
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.local/bin/python3" ]
  [ ! -e "$HOME/.cache/dotfiles/uv-python3-path" ]
}

stage_detached_uv_setup() {
  stage_uv_setup
  setup_distinct_dotfiles_checkouts "$HOME/apps/tooling/dotfiles" "$TEST_DIR/custom source"
  export CHEZMOI_SOURCE_DIR="$TEST_APPLIED_DOTFILES" CALLS="$TEST_DIR/calls"
  local root helper
  for root in "$TEST_DEV_DOTFILES" "$TEST_APPLIED_DOTFILES"; do
    mkdir -p "$root/bin"
    for helper in dotfiles-adhoc-sign-uv-pythons dotfiles-link-python-shim dotfiles-remove-framework-python; do
      printf '%s\n' '#!/bin/sh' 'echo "$0" >> "$CALLS"' > "$root/bin/$helper"
      chmod +x "$root/bin/$helper"
    done
  done
  mkdir "$TEST_DIR/tmp"
  cp "$TEST_DOTFILES/.chezmoiscripts/setup.sh" "$TEST_DIR/tmp/setup.sh"
}

@test "uv-python-setup: detached apply uses only the selected checkout for all three helpers" {
  stage_detached_uv_setup
  run /bin/bash "$TEST_DIR/tmp/setup.sh"
  [ "$status" -eq 0 ]
  cat "$CALLS"
  [ "$(cat "$CALLS")" = "$CHEZMOI_SOURCE_DIR/bin/dotfiles-adhoc-sign-uv-pythons
$CHEZMOI_SOURCE_DIR/bin/dotfiles-link-python-shim
$CHEZMOI_SOURCE_DIR/bin/dotfiles-remove-framework-python" ]
}

@test "uv-python-setup: only standalone runs search another checkout for missing helpers" {
  stage_detached_uv_setup
  CHEZMOI_SOURCE_DIR="$TEST_DIR/empty"
  mkdir "$CHEZMOI_SOURCE_DIR"
  run /bin/bash "$TEST_DIR/tmp/setup.sh"
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]

  unset CHEZMOI_SOURCE_DIR
  run /bin/bash "$TEST_DIR/tmp/setup.sh"
  [ "$status" -eq 0 ]
  grep -Fx "$TEST_DEV_DOTFILES/bin/dotfiles-remove-framework-python" "$CALLS"
}

@test "uv-python-setup: a plain pip3 of the person stays" {
  stage_uv_setup
  cp /bin/echo "$(dirname "$PYTHON_PATH")/pip3.13"
  mkdir -p "$HOME/.local/bin"
  echo 'my own pip3' > "$HOME/.local/bin/pip3"
  run /bin/bash "$TEST_DOTFILES/.chezmoiscripts/setup.sh"
  [ "$status" -eq 0 ]
  [ ! -L "$HOME/.local/bin/pip3" ]
  [ "$(cat "$HOME/.local/bin/pip3")" = 'my own pip3' ]
}
