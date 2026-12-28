#!/usr/bin/env bats
# An apply after the scope cut (#956) takes the removed parts' leftovers out of
# a home folder that an earlier version set up, and keeps the person's files.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../.chezmoiscripts/run_after_remove-cut-features.sh"
  export HOME="$BATS_TEST_TMPDIR/home"
  unset XDG_CONFIG_HOME CHEZMOI_CONFIG_FILE
  CONFIG="$HOME/.config/chezmoi/chezmoi.yaml"
  SENTINEL="$HOME/.config/dotfiles/.local-llm-bootstrap-confirmed"
  mkdir -p "$HOME/.config/chezmoi" "$HOME/.config/dotfiles" \
    "$HOME/notes/.obsidian" "$HOME/.local/bin" "$HOME/.cache/huggingface/hub"
  cat > "$CONFIG" <<'YAML'
sourceDir: "~/dotfiles"
data:
  obsidian: true
  use_local_ai: true
  shell_mlx_autostart: true
YAML
  chmod 600 "$CONFIG"
  : > "$SENTINEL"
  echo note > "$HOME/notes/today.md"
  echo tool > "$HOME/.local/bin/aider"
}

@test "upgrade: the saved obsidian setting goes, the other settings stay" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(yq '.data | has("obsidian")' "$CONFIG")" = false ]
  [ "$(yq '.data.use_local_ai' "$CONFIG")" = true ]
  [ "$(yq '.data.shell_mlx_autostart' "$CONFIG")" = true ]
  [ "$(yq '.sourceDir' "$CONFIG")" = "~/dotfiles" ]
  [ -n "$(find "$CONFIG" -perm 600)" ]
}

@test "upgrade: the empty model download marker goes" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$SENTINEL" ]
}

@test "upgrade: a marker file with the person's own text stays" {
  echo "my note" > "$SENTINEL"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$SENTINEL")" = "my note" ]
}

@test "upgrade: notes, the vault, aider and the model cache stay" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -f "$HOME/notes/today.md" ]
  [ -d "$HOME/notes/.obsidian" ]
  [ -f "$HOME/.local/bin/aider" ]
  [ -d "$HOME/.cache/huggingface/hub" ]
}

@test "upgrade: a second apply changes nothing and prints nothing" {
  bash "$SCRIPT"
  before="$(cat "$CONFIG")"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$CONFIG")" = "$before" ]
}

@test "upgrade: a home folder with no settings file is left alone" {
  rm -f "$CONFIG" "$SENTINEL"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$CONFIG" ]
}

@test "upgrade: a settings file that cannot be read stays as it was" {
  printf 'data: [obsidian\n' > "$CONFIG"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$CONFIG")" = "data: [obsidian" ]
}

@test "upgrade: a symlinked settings file stays a link and keeps its content" {
  mv "$CONFIG" "$HOME/my-chezmoi.yaml"
  ln -s "$HOME/my-chezmoi.yaml" "$CONFIG"
  cp "$HOME/my-chezmoi.yaml" "$HOME/before.yaml"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$CONFIG" ]
  cmp "$HOME/before.yaml" "$HOME/my-chezmoi.yaml"
  [[ "$output" == *"is a link"* ]]
}
