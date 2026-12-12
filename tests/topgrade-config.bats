#!/usr/bin/env bats

@test "rendered configuration supports headless Topgrade upgrades" {
  export HOME="$BATS_TEST_TMPDIR"
  export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  mkdir -p "$XDG_CONFIG_HOME"
  config="$XDG_CONFIG_HOME/topgrade.toml"
  chezmoi execute-template < "$BATS_TEST_DIRNAME/../dot_config/topgrade.toml.tmpl" > "$config"
  grep -Eq '^ask_retry[[:space:]]*=[[:space:]]*false' "$config"
  ! grep -Eq '^(no_retry|no_self_update)[[:space:]]*=' "$config" || return 1
  command -v topgrade >/dev/null || skip "Topgrade binary unavailable"
  run env TOPGRADE_SKIP_BRKC_NOTIFY=true topgrade --config "$config" --dry-run --only brew_formula </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"unknown field"* && "$output" != *"Continue?"* ]]
}
