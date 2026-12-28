#!/usr/bin/env bats
# Exercise the command that Topgrade reads after a managed config refresh.
TOPGRADE_CFG="$BATS_TEST_DIRNAME/../dot_config/topgrade.toml.tmpl"

pnpm_step() {
  python3 -c '
import sys, tomllib
with open(sys.argv[1], "rb") as config:
    data = tomllib.load(config)
assert "pnpm" in data["misc"]["disable"]
print(data["commands"]["pnpm globals (skips when none)"])
' "$1"
}

setup() {
  FIXTURE="$(mktemp -d)"
  export HOME="$FIXTURE" XDG_CONFIG_HOME="$FIXTURE/.config"
  mkdir -p "$XDG_CONFIG_HOME" "$FIXTURE/stub" "$FIXTURE/global/5/node_modules"
  config="$XDG_CONFIG_HOME/topgrade.toml"
  chezmoi execute-template --source "$(cd "$BATS_TEST_DIRNAME/.." && pwd)" < "$TOPGRADE_CFG" > "$config"
  step="$(pnpm_step "$config")"
  export PNPM_LOG="$FIXTURE/pnpm.log"
  : > "$PNPM_LOG"
  export STUB_ROOT="$FIXTURE/global/5/node_modules"
  export DOTFILES_PNPM_BIN="$FIXTURE/stub/test pnpm"
  cat > "$DOTFILES_PNPM_BIN" <<'STUB'
#!/bin/sh
echo "$*" >> "$PNPM_LOG"
case "$1 $2" in
  "root -g") echo "$STUB_ROOT"; exit "${STUB_ROOT_RC:-0}" ;;
  "update -g") exit "${STUB_UPDATE_RC:-0}" ;;
esac
STUB
  chmod +x "$DOTFILES_PNPM_BIN"
}

teardown() {
  rm -rf "$FIXTURE"
}

@test "skips the update when no global manifest exists" {
  run /bin/sh -c "$step"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no global packages"* ]]
  [ "$(cat "$PNPM_LOG")" = "root -g" ]
}

@test "updates global packages when the manifest exists" {
  echo '{}' > "$FIXTURE/global/5/package.json"
  run /bin/sh -c "$step"
  [ "$status" -eq 0 ]
  grep -q '^update -g$' "$PNPM_LOG"
}

@test "propagates a failed update" {
  echo '{}' > "$FIXTURE/global/5/package.json"
  export STUB_UPDATE_RC=3
  run /bin/sh -c "$step"
  [ "$status" -eq 3 ]
}

@test "exits 0 when pnpm is not installed" {
  export DOTFILES_PNPM_BIN="$FIXTURE/stub/missing-pnpm"
  run /bin/sh -c "$step"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pnpm not found"* ]]
}

@test "a failed root lookup cannot update a stale global directory" {
  echo '{}' > "$FIXTURE/global/5/package.json"
  export STUB_ROOT_RC=1
  run /bin/sh -c "$step"
  [ "$status" -eq 0 ]
  [ "$(cat "$PNPM_LOG")" = "root -g" ]
}

@test "the rendered step works without the retired source helper" {
  [[ "$step" != *dotfiles-pnpm-global-update* ]]
  [ ! -e "$BATS_TEST_DIRNAME/../bin/dotfiles-pnpm-global-update" ]
  # Model two revisions of the managed file in a disposable source and home.
  local src="$FIXTURE/source" dest="$FIXTURE/destination"
  mkdir -p "$src/dot_config" "$dest"
  local template="$src/dot_config/topgrade.toml.tmpl" installed="$dest/.config/topgrade.toml"
  local -a refresh=(chezmoi apply --source "$src" --destination "$dest" --no-tty --exclude=scripts)
  printf '%s\n' '[commands]' '"pnpm globals (skips when none)" = "{{ .chezmoi.sourceDir }}/bin/dotfiles-pnpm-global-update"' > "$template"
  "${refresh[@]}"
  grep -Fq 'dotfiles-pnpm-global-update' "$installed"
  cp "$TOPGRADE_CFG" "$template"
  "${refresh[@]}"
  if grep -Fq 'dotfiles-pnpm-global-update' "$installed"; then
    return 1
  fi
  grep -Fq 'dotfiles-mas-upgrade' "$installed"
  grep -Fq 'dotfiles-npm-global-scripts' "$installed"
  step="$(pnpm_step "$installed")"
  mv "$DOTFILES_PNPM_BIN" "$FIXTURE/stub/pnpm"
  unset DOTFILES_PNPM_BIN
  export PATH="$FIXTURE/stub:$PATH"
  echo '{}' > "$FIXTURE/global/5/package.json"
  run /bin/sh -c "$step"
  [ "$status" -eq 0 ]
  [ "$(cat "$PNPM_LOG")" = $'root -g\nupdate -g' ]
}
