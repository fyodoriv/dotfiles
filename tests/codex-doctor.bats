#!/usr/bin/env bats

load test_helper

MODULE="$BATS_TEST_DIRNAME/../modules/codex/doctor.sh"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home" DOTFILES_DIR="$BATS_TEST_DIRNAME/.."
  export CODEX_HOME="$HOME/.codex"
  export DOTFILES_CODEX_APP_DIR="$TEST_DIR/ChatGPT.app"
  export DOTFILES_DOCTOR_FULL=true
  export XDG_CACHE_HOME="$TEST_DIR/cache"
  export NPM_LATEST=1.2.3
  unset npm_config_offline NPM_CONFIG_OFFLINE
  mkdir -p "$HOME/.local/bin" "$HOME/.codex" "$DOTFILES_CODEX_APP_DIR"
  printf '#!/bin/bash\ncase "$1" in --version) echo codex-cli 1.2.3;; login) exit 0;; esac\n' > "$HOME/.local/bin/codex"
  cat > "$HOME/.local/bin/npm" <<'STUB'
#!/bin/bash
echo "$*" >> "$HOME/npm-calls"
[ "$*" = "view @openai/codex version" ] || exit 1
case "$NPM_LATEST" in
  fail) exit 1 ;;
  stall) exec sleep 10 ;;
  *) echo "$NPM_LATEST" ;;
esac
STUB
  chmod +x "$HOME/.local/bin/codex" "$HOME/.local/bin/npm"
  printf 'model = "example"\nsandbox_mode = "danger-full-access"\napproval_policy = "never"\n[sandbox_workspace_write]\nnetwork_access = true\n[features.network_proxy]\nenabled = true\n' > "$HOME/.codex/config.toml"
  touch "$HOME/.codex/hooks.json"
  export PATH="$HOME/.local/bin:$PATH"
  failed_ids=""
  check() { eval "$3" >/dev/null 2>&1 || failed_ids="$failed_ids $1"; }
  check_advisory() { check "$@"; }
}

@test "doctor passes a working CLI, sign-in, config, hooks and ChatGPT app" {
  source "$MODULE"
  [ -z "$failed_ids" ]
}

@test "full doctor warns about a newer npm Codex release and reuses the result" {
  export NPM_LATEST=1.10.0
  for attempt in 1 2; do
    run bash "$DOTFILES_DIR/bin/dotfiles-doctor" --full --module codex --json
    [ "$status" -eq 0 ]
    jq -e 'any(.[]; .id == "codex.update" and .status == "warn" and .fix == "dotfiles-install-codex --upgrade")' <<< "$output"
  done
  [ "$(cat "$HOME/npm-calls")" = "view @openai/codex version" ]
}

@test "full doctor refreshes expired npm data and accepts an ahead CLI" {
  export NPM_LATEST=1.2.2
  source "$MODULE"
  [ -z "$failed_ids" ]
  touch -t 200001010000 "$XDG_CACHE_HOME/dotfiles/codex-latest"
  export NPM_LATEST=1.2.4
  source "$MODULE"
  [[ "$failed_ids" == *codex.update* ]]
}

@test "full doctor skips npm offline and ignores failed or malformed lookups" {
  export npm_config_offline=true NPM_LATEST=2.0.0
  source "$MODULE"
  [ ! -e "$HOME/npm-calls" ]
  unset npm_config_offline
  for NPM_LATEST in fail invalid; do
    source "$MODULE"
  done
  [ -z "$failed_ids" ]
  export NPM_LATEST=2.0.0
  source "$MODULE"
  [[ "$failed_ids" == *codex.update* ]]
}

@test "a stalled npm lookup does not block the full doctor" {
  export NPM_LATEST=stall
  SECONDS=0
  source "$MODULE"
  [ -z "$failed_ids" ]
  [ -s "$HOME/npm-calls" ]
  [ "$SECONDS" -lt 6 ]
}

@test "doctor reports missing binary even when the config directory exists" {
  rm "$HOME/.local/bin/codex"
  PATH=/usr/bin:/bin
  source "$MODULE"
  [[ "$failed_ids" == *codex.installed* ]]
}

@test "doctor reports malformed TOML and a stale configured CLI path" {
  printf 'model = [\n' > "$HOME/.codex/config.toml"
  source "$MODULE"
  [[ "$failed_ids" == *codex.config_valid* ]]
  printf '[mcp_servers.example.env]\nCODEX_CLI_PATH = "/missing/codex"\n' > "$HOME/.codex/config.toml"
  failed_ids=""
  source "$MODULE"
  [[ "$failed_ids" == *codex.cli_paths* ]]
}

@test "doctor reports signed-out CLI and missing ChatGPT app" {
  printf '#!/bin/bash\n[ "$1" = "--version" ]\n' > "$HOME/.local/bin/codex"
  rmdir "$DOTFILES_CODEX_APP_DIR"
  source "$MODULE"
  [[ "$failed_ids" == *codex.login* ]]
  [[ "$failed_ids" == *codex.app* ]]
}

@test "doctor bounds a stalled login check" {
  cat > "$HOME/.local/bin/codex" <<'STUB'
#!/bin/bash
case "$1" in
  --version) echo codex-cli 1.2.3 ;;
  login) exec sleep 10 ;;
esac
STUB
  source "$MODULE"
  [[ "$failed_ids" == *codex.login* ]]
}

@test "full profile skips absent Codex when AI tools are explicitly off" {
  export DOTFILES_PROFILE=full
  rm "$HOME/.local/bin/codex"
  rm -rf "$HOME/.codex"
  mkdir -p "$TEST_DIR/bin"
  printf '#!/bin/bash\necho false\n' > "$TEST_DIR/bin/chezmoi"
  chmod +x "$TEST_DIR/bin/chezmoi"
  PATH="$TEST_DIR/bin:/usr/bin:/bin"
  source "$MODULE"
  [ -z "$failed_ids" ]
}

@test "core profile diagnoses a synced Codex config whose enabled CLI is missing" {
  export DOTFILES_PROFILE=core
  rm "$HOME/.local/bin/codex"
  mkdir -p "$TEST_DIR/bin"
  printf '#!/bin/bash\necho true\n' > "$TEST_DIR/bin/chezmoi"
  chmod +x "$TEST_DIR/bin/chezmoi"
  PATH="$TEST_DIR/bin:/usr/bin:/bin"
  source "$MODULE"
  [[ "$failed_ids" == *codex.installed* ]]
}

@test "doctor rejects a directory used as CODEX_CLI_PATH" {
  printf 'CODEX_CLI_PATH = "%s"\n' "$HOME/.codex" > "$HOME/.codex/config.toml"
  source "$MODULE"
  [[ "$failed_ids" == *codex.cli_paths* ]]
}

@test "routine Codex checks do not start the CLI" {
  export DOTFILES_DOCTOR_FULL=false
  printf '#!/bin/bash\necho called >> "%s/calls"\nexit 1\n' "$TEST_DIR" > "$HOME/.local/bin/codex"
  source "$MODULE"
  [ ! -e "$TEST_DIR/calls" ]
  [ ! -e "$HOME/npm-calls" ]
  [ -z "$failed_ids" ]
}

@test "full doctor flag enables Codex runtime checks" {
  cat > "$HOME/.local/bin/codex" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$TEST_DIR/calls"
exit 0
STUB
  run bash "$DOTFILES_DIR/bin/dotfiles-doctor" --full --module codex --json
  rg -qx -- --version "$TEST_DIR/calls"
  rg -qx 'login status' "$TEST_DIR/calls"
  [[ "$output" == *codex.version* ]]
  [[ "$output" == *codex.login* ]]
  [[ "$output" == *codex.update* ]]
  [ ! -e "$HOME/npm-calls" ]
}

@test "doctor list includes full-only Codex checks without enabling probes" {
  run bash "$DOTFILES_DIR/bin/dotfiles-doctor" --module codex --list
  [ "$status" -eq 0 ]
  [[ "$output" == *codex.version* ]]
  [[ "$output" == *codex.login* ]]
  [[ "$output" == *codex.update* ]]
  [ ! -e "$HOME/npm-calls" ]
}

@test "full-only Codex check IDs can be skipped without the full flag" {
  local repo="$TEST_DIR/repo"
  mkdir -p "$repo/bin" "$repo/modules/codex"
  cp -R "$DOTFILES_DIR/lib" "$repo/lib"
  cp "$DOTFILES_DIR/bin/dotfiles-doctor" "$repo/bin/dotfiles-doctor"
  cp "$MODULE" "$repo/modules/codex/doctor.sh"
  run bash "$repo/bin/dotfiles-doctor" --skip codex.version
  [ "$status" -eq 0 ]
  rg -qx codex.version "$HOME/.config/dotfiles/overrides"
}

@test "watch forwards full mode to each Codex audit" {
  WATCH_MAX_ITERATIONS=1 run bash "$DOTFILES_DIR/bin/dotfiles-doctor" --watch --full --module codex
  [ "$status" -eq 0 ]
  [[ "$output" == *"Codex CLI runs (codex --version)"* ]]
}

@test "doctor flags a missing proxy even when the sandbox has network access" {
  printf 'model = "example"\n[sandbox_workspace_write]\nnetwork_access = true\n' > "$HOME/.codex/config.toml"
  source "$MODULE"
  [[ "$failed_ids" == *codex.network_proxy* ]]
  [[ "$failed_ids" != *codex.agent_access* ]]
}

@test "passing Codex network config checks point to the Work command probe" {
  run bash "$DOTFILES_DIR/bin/dotfiles-doctor" --module codex --json
  [ "$status" -eq 0 ]
  jq -e '
    any(.[]; .id == "codex.agent_access" and .status == "pass"
      and (.message | contains("config only")))
    and any(.[]; .id == "codex.network_proxy" and .status == "pass"
      and (.message | contains("config only") and contains("Work commands")
        and contains("docs/module-reference.md#codex")))
  ' <<< "$output"
}

@test "codex proxy advisory does not write the configuration" {
  local config="$HOME/.codex/config.toml"
  printf 'sandbox_mode = "workspace-write"\napproval_policy = "on-request"\n[features]\njs_repl = false\n' > "$config"
  cp "$config" "$TEST_DIR/before.toml"
  printf '#!/bin/bash\n[ "$1" = source-path ] && { (cd "%s" && pwd -P); exit 0; }\nexit 0\n' "$DOTFILES_DIR" > "$HOME/.local/bin/chezmoi"
  chmod +x "$HOME/.local/bin/chezmoi"
  run bash "$DOTFILES_DIR/bin/dotfiles-doctor" --fix --module codex --json
  [ "$status" -eq 0 ]
  [[ "$output" != *'report-only'* ]]
  jq -e 'any(.[]; .id == "codex.network_proxy" and .status == "warn"
    and (.fix | contains("CODEX_SANDBOX_NETWORK_DISABLED") and contains("https://github.com/")))' <<< "$output"
  cmp "$config" "$TEST_DIR/before.toml"
  [ -z "$(find "$HOME/.codex" -name 'config.toml.bak-*' -print)" ]
}

@test "codex proxy advisory accepts an explicit inline disabled setting" {
  printf 'features = { network_proxy = { enabled = false } }\n' > "$HOME/.codex/config.toml"
  source "$MODULE"
  [[ "$failed_ids" != *codex.network_proxy* ]]
}

@test "codex proxy advisory accepts an explicit enabled flag" {
  printf '[features]\nnetwork_proxy = true\n' > "$HOME/.codex/config.toml"
  source "$MODULE"
  [[ "$failed_ids" != *codex.network_proxy* ]]
}

@test "codex proxy advisory respects a custom Codex home and proxy table" {
  export CODEX_HOME="$TEST_DIR/alternate-codex"
  mkdir -p "$CODEX_HOME"
  printf '[features.network_proxy]\nproxy_url = "https://proxy.example.com"\n' > "$CODEX_HOME/config.toml"
  printf 'model = "example"\n' > "$HOME/.codex/config.toml"
  source "$MODULE"
  [[ "$failed_ids" != *codex.network_proxy* ]]
}
